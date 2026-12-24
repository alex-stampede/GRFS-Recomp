package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"time"

	"github.com/coder/websocket"
	"github.com/quic-go/quic-go"
)

const endpointPath = "/grfs-room"

type webPeer struct {
	socket *websocket.Conn
	ctx    context.Context
	cancel context.CancelFunc
	queue  chan []byte
}

func newWebPeer(socket *websocket.Conn) *webPeer {
	ctx, cancel := context.WithCancel(context.Background())
	peer := &webPeer{socket: socket, ctx: ctx, cancel: cancel, queue: make(chan []byte, 32)}
	socket.SetReadLimit(headerSize + maxPayload)
	go peer.writePackets()
	return peer
}

func (p *webPeer) Context() context.Context { return p.ctx }

func (p *webPeer) CloseWithError(_ quic.ApplicationErrorCode, _ string) error {
	p.cancel()
	return p.socket.CloseNow()
}

func (p *webPeer) SendDatagram(data []byte) error {
	select {
	case <-p.ctx.Done():
		return p.ctx.Err()
	case p.queue <- bytes.Clone(data):
		return nil
	default:
		return errors.New("WebSocket send queue full")
	}
}

func (p *webPeer) ReceiveDatagram(ctx context.Context) ([]byte, error) {
	kind, data, err := p.socket.Read(ctx)
	if err != nil {
		return nil, err
	}
	if kind != websocket.MessageBinary {
		return nil, errors.New("expected a binary room message")
	}
	return data, nil
}

func (p *webPeer) writePackets() {
	defer p.CloseWithError(0, "writer stopped")
	ping := time.NewTicker(15 * time.Second)
	defer ping.Stop()
	for {
		select {
		case <-p.ctx.Done():
			return
		case data := <-p.queue:
			ctx, cancel := context.WithTimeout(p.ctx, 2*time.Second)
			err := p.socket.Write(ctx, websocket.MessageBinary, data)
			cancel()
			if err != nil {
				return
			}
		case <-ping.C:
			ctx, cancel := context.WithTimeout(p.ctx, 3*time.Second)
			err := p.socket.Ping(ctx)
			cancel()
			if err != nil {
				return
			}
		}
	}
}

func (r *relay) webHandler(w http.ResponseWriter, request *http.Request) {
	if request.URL.Path == directoryPath {
		r.serveDirectory(w, request)
		return
	}
	if request.URL.Path != endpointPath {
		http.NotFound(w, request)
		return
	}
	select {
	case r.maxOpen <- struct{}{}:
		defer func() { <-r.maxOpen }()
	default:
		http.Error(w, "relay busy", http.StatusServiceUnavailable)
		return
	}
	conn, err := websocket.Accept(w, request, &websocket.AcceptOptions{Subprotocols: []string{protocol}})
	if err != nil {
		return
	}
	p := newWebPeer(conn)
	defer p.CloseWithError(0, "room ended")
	if conn.Subprotocol() != protocol {
		return
	}
	ctx, cancel := context.WithTimeout(p.Context(), 5*time.Second)
	defer cancel()
	data, err := p.ReceiveDatagram(ctx)
	if err != nil || len(data) < 2 {
		return
	}
	action, body := data[1], data[2:]
	status := statusBadRequest
	var joined *room
	var slot byte
	if data[0] == wireVersion {
		joined, slot, status = r.admit(p, action, body)
	}
	if status != statusOK {
		_ = conn.Write(ctx, websocket.MessageBinary, []byte{status})
		_ = conn.Close(websocket.StatusPolicyViolation, "room request rejected")
		return
	}
	defer r.leave(joined, slot)
	if err := conn.Write(ctx, websocket.MessageBinary, append([]byte{statusOK, slot}, joined.code...)); err != nil {
		return
	}
	cancel()
	r.transfer(p, joined, slot)
}

func openWebRoom(ctx context.Context, address string, tlsConfig *tls.Config, action byte, data []byte) (packetConn, byte, string, error) {
	link, err := url.Parse(address)
	if err != nil || link.Hostname() == "" || link.User != nil || link.RawQuery != "" ||
		link.Fragment != "" || (link.Path != "" && link.Path != "/" && link.Path != endpointPath) {
		return nil, 0, "", errors.New("invalid relay URL")
	}
	localIP := net.ParseIP(link.Hostname())
	if link.Scheme != "wss" && (link.Scheme != "ws" || !localIP.IsLoopback()) {
		return nil, 0, "", errors.New("use wss:// for an Internet relay")
	}
	link.Path = endpointPath
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.TLSClientConfig = tlsConfig.Clone()
	transport.TLSClientConfig.NextProtos = []string{"http/1.1"}
	transport.ForceAttemptHTTP2 = false
	defer transport.CloseIdleConnections()
	socket, _, err := websocket.Dial(ctx, link.String(), &websocket.DialOptions{
		Subprotocols: []string{protocol}, HTTPClient: &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	})
	if err != nil {
		return nil, 0, "", err
	}
	connected := false
	defer func() {
		if !connected {
			_ = socket.CloseNow()
		}
	}()
	if socket.Subprotocol() != protocol {
		return nil, 0, "", errors.New("relay does not support the room protocol")
	}
	if err := socket.Write(ctx, websocket.MessageBinary, append([]byte{wireVersion, action}, data...)); err != nil {
		return nil, 0, "", err
	}
	kind, reply, err := socket.Read(ctx)
	if err != nil || kind != websocket.MessageBinary || len(reply) == 0 {
		return nil, 0, "", errors.New("no valid room response")
	}
	switch reply[0] {
	case statusMissing:
		return nil, 0, "", errors.New("room code not found")
	case statusDenied:
		return nil, 0, "", errors.New("room creation denied")
	case statusFull:
		return nil, 0, "", errors.New("room or relay is full")
	}
	if reply[0] != statusOK || len(reply) != 2+codeSize || reply[1] == 0 || reply[1] > maxSlot {
		return nil, 0, "", errors.New("relay rejected the room request")
	}
	connected = true
	return newWebPeer(socket), reply[1], string(reply[2:]), nil
}

func runWebRelay(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("web-relay", flag.ContinueOnError)
	bind := flags.String("listen", "127.0.0.1:34881", "loopback HTTP listen address")
	key := flags.String("create-key-file", "", "key required to create rooms")
	if err := flags.Parse(args); err != nil {
		return err
	}
	host, _, err := net.SplitHostPort(*bind)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		return errors.New("web relay requires a loopback address behind an HTTPS proxy")
	}
	permission, err := readCreateKey(*key)
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp", *bind)
	if err != nil {
		return err
	}
	relay := newRelay(permission)
	server := &http.Server{
		Handler: http.HandlerFunc(relay.webHandler), ReadHeaderTimeout: 5 * time.Second,
		MaxHeaderBytes: 4096,
	}
	stop := context.AfterFunc(ctx, func() { _ = server.Close() })
	defer stop()
	fmt.Println(listener.Addr())
	err = server.Serve(listener)
	if errors.Is(err, http.ErrServerClosed) {
		return ctx.Err()
	}
	return err
}
