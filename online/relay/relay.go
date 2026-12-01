package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"crypto/tls"
	"encoding/base32"
	"encoding/hex"
	"errors"
	"io"
	"sync"
	"time"

	"github.com/quic-go/quic-go"
)

const (
	protocol           = "grfs-system-link/1"
	wireVersion        = 1
	actionCreate       = 1
	actionJoin         = 2
	actionCreatePublic = 3
	actionJoinPublic   = 4
	modeActionOffset   = 4
	createSize         = 32
	codeSize           = 16
	maxRooms           = 64
	maxClients         = 16
	maxSlot            = 253
	discovery          = 1
	headerSize         = 3 // Destination (or source from relay), source port, destination port.
	maxPayload         = 1000
)

const (
	statusOK byte = iota
	statusBadRequest
	statusDenied
	statusMissing
	statusFull
)

var roomCodeEncoding = base32.StdEncoding.WithPadding(base32.NoPadding)

type packetConn interface {
	Context() context.Context
	ReceiveDatagram(context.Context) ([]byte, error)
	SendDatagram([]byte) error
	CloseWithError(quic.ApplicationErrorCode, string) error
}

type relay struct {
	mu      sync.Mutex
	rooms   map[string]*room
	create  [createSize]byte
	maxOpen chan struct{}
}

type roomMode byte

const (
	modePvP roomMode = iota
	modeCampaign
	modeGuerrilla
)

func (mode roomMode) capacity() int {
	if mode == modePvP {
		return maxClients
	}
	return 4
}

type room struct {
	mode     roomMode
	code     string
	publicID string
	name     string
	members  map[byte]packetConn
	next     int
}

func newRelay(key [createSize]byte) *relay {
	return &relay{
		rooms: make(map[string]*room), create: key, maxOpen: make(chan struct{}, 256),
	}
}

func quicConfig() *quic.Config {
	return &quic.Config{
		EnableDatagrams:       true,
		MaxIncomingStreams:    1,
		MaxIncomingUniStreams: -1,
		HandshakeIdleTimeout:  8 * time.Second,
		MaxIdleTimeout:        30 * time.Second,
		KeepAlivePeriod:       8 * time.Second,
	}
}

func (r *relay) serve(ctx context.Context, listener *quic.Listener) error {
	defer listener.Close()
	for {
		peer, err := listener.Accept(ctx)
		if err != nil {
			return err
		}
		select {
		case r.maxOpen <- struct{}{}:
			go func() {
				defer func() { <-r.maxOpen }()
				r.servePeer(peer)
			}()
		default:
			_ = peer.CloseWithError(1, "relay busy")
		}
	}
}

func (r *relay) servePeer(peer *quic.Conn) {
	defer peer.CloseWithError(0, "session closed")
	if !peer.ConnectionState().SupportsDatagrams.Remote {
		return
	}
	ctx, cancel := context.WithTimeout(peer.Context(), 5*time.Second)
	stream, err := peer.AcceptStream(ctx)
	cancel()
	if err != nil {
		return
	}
	deadline := time.Now().Add(5 * time.Second)
	_ = stream.SetDeadline(deadline)
	var header [2]byte
	if _, err := io.ReadFull(stream, header[:]); err != nil {
		return
	}
	var request [createSize]byte
	size := codeSize
	if header[1] == actionCreate {
		size = createSize
	}
	if header[0] != wireVersion || (header[1] != actionJoin && header[1] != actionCreate) {
		_, _ = stream.Write([]byte{statusBadRequest})
		_ = stream.Close()
		waitForClose(peer)
		return
	}
	if _, err := io.ReadFull(stream, request[:size]); err != nil {
		return
	}
	room, slot, status := r.admit(peer, header[1], request[:size])
	if status != statusOK {
		_, _ = stream.Write([]byte{status})
		_ = stream.Close()
		waitForClose(peer)
		return
	}
	defer r.leave(room, slot)
	reply := append([]byte{statusOK, slot}, room.code...)
	if _, err := stream.Write(reply); err != nil {
		return
	}
	if err := stream.Close(); err != nil {
		return
	}

	r.transfer(peer, room, slot)
}

func (r *relay) transfer(peer packetConn, room *room, slot byte) {
	budget := 512
	window := time.Now()
	for {
		data, err := peer.ReceiveDatagram(peer.Context())
		if err != nil {
			return
		}
		if now := time.Now(); now.Sub(window) >= time.Second {
			window, budget = now, 512
		}
		if budget == 0 {
			continue
		}
		budget--
		if len(data) <= headerSize || len(data) > headerSize+maxPayload ||
			data[1] > discovery || data[2] > discovery {
			continue
		}
		dest := data[0]
		if dest == 0 && data[2] != discovery {
			continue
		}
		data[0] = slot // Sender identity is assigned by this connection.
		for _, receiver := range r.recipients(room, slot, dest) {
			_ = receiver.SendDatagram(data)
		}
	}
}

func waitForClose(conn *quic.Conn) {
	select {
	case <-conn.Context().Done():
	case <-time.After(time.Second):
	}
}

func validRoomAction(action byte, body []byte) bool {
	switch action {
	case actionCreate:
		return len(body) == createSize
	case actionJoin:
		return len(body) == codeSize
	case actionCreatePublic:
		return len(body) > 0 && len(body) <= maxRoomNameBytes
	case actionJoinPublic:
		return len(body) == publicIDSize
	default:
		return false
	}
}

func (r *relay) admit(peer packetConn, action byte, request []byte) (*room, byte, byte) {
	mode := modePvP
	if action > modeActionOffset {
		if len(request) == 0 || (roomMode(request[0]) != modeCampaign && roomMode(request[0]) != modeGuerrilla) {
			return nil, 0, statusBadRequest
		}
		mode, request, action = roomMode(request[0]), request[1:], action-modeActionOffset
	}
	if !validRoomAction(action, request) {
		return nil, 0, statusBadRequest
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if action == actionCreate || action == actionCreatePublic {
		if action == actionCreate && subtle.ConstantTimeCompare(request, r.create[:]) != 1 {
			return nil, 0, statusDenied
		}
		name := ""
		if action == actionCreatePublic {
			var valid bool
			name, valid = publicName(request)
			if !valid {
				return nil, 0, statusBadRequest
			}
			publicCount := 0
			for _, entry := range r.rooms {
				if entry.publicID != "" {
					publicCount++
				}
			}
			if publicCount >= maxPublicRooms {
				return nil, 0, statusFull
			}
		}
		if len(r.rooms) >= maxRooms {
			return nil, 0, statusFull
		}
		var random [10]byte
		var code string
		for {
			rand.Read(random[:])
			code = roomCodeEncoding.EncodeToString(random[:])
			if r.rooms[code] == nil {
				break
			}
		}
		joined := &room{mode: mode, code: code, members: map[byte]packetConn{1: peer}, next: 2}
		if name != "" {
			var id [16]byte
			rand.Read(id[:])
			joined.publicID = hex.EncodeToString(id[:])
			joined.name = name
		}
		r.rooms[code] = joined
		return joined, 1, statusOK
	}
	var joined *room
	switch action {
	case actionJoin:
		joined = r.rooms[string(request)]
	case actionJoinPublic:
		for _, entry := range r.rooms {
			if entry.publicID != "" && entry.publicID == string(request) {
				joined = entry
				break
			}
		}
	}
	if joined == nil || joined.mode != mode {
		return nil, 0, statusMissing
	}
	if len(joined.members) >= joined.mode.capacity() || joined.next > maxSlot {
		return nil, 0, statusFull
	}
	slot := byte(joined.next)
	joined.next++
	joined.members[slot] = peer
	return joined, slot, statusOK
}

func (r *relay) recipients(joined *room, source, dest byte) []packetConn {
	r.mu.Lock()
	defer r.mu.Unlock()
	if dest != 0 {
		if peer := joined.members[dest]; peer != nil {
			return []packetConn{peer}
		}
		return nil
	}
	peers := make([]packetConn, 0, len(joined.members))
	for slot, member := range joined.members {
		if slot != source {
			peers = append(peers, member)
		}
	}
	return peers
}

func (r *relay) leave(joined *room, slot byte) {
	r.mu.Lock()
	delete(joined.members, slot)
	if slot != 1 {
		r.mu.Unlock()
		return
	}
	delete(r.rooms, joined.code)
	var guests []packetConn
	for _, guest := range joined.members {
		guests = append(guests, guest)
	}
	clear(joined.members)
	r.mu.Unlock()
	for _, guest := range guests {
		_ = guest.CloseWithError(2, "room host left")
	}
}

func listen(address string, certificate tls.Certificate) (*quic.Listener, error) {
	return quic.ListenAddr(address, &tls.Config{
		Certificates: []tls.Certificate{certificate}, NextProtos: []string{protocol},
		MinVersion: tls.VersionTLS13,
	}, quicConfig())
}

func openRoom(ctx context.Context, addr string, config *tls.Config, action byte, body []byte) (*quic.Conn, byte, string, error) {
	conn, err := quic.DialAddr(ctx, addr, config, quicConfig())
	if err != nil {
		return nil, 0, "", err
	}
	slot, code, err := joinRoom(ctx, conn, action, body)
	if err != nil {
		_ = conn.CloseWithError(0, "join failed")
		return nil, 0, "", err
	}
	return conn, slot, code, nil
}

func joinRoom(ctx context.Context, conn *quic.Conn, action byte, body []byte) (byte, string, error) {
	if !conn.ConnectionState().SupportsDatagrams.Remote {
		return 0, "", errors.New("relay does not accept QUIC datagrams")
	}
	s, err := conn.OpenStreamSync(ctx)
	if err != nil {
		return 0, "", err
	}
	defer s.CancelRead(0)
	_ = s.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := s.Write(append([]byte{wireVersion, action}, body...)); err != nil {
		return 0, "", err
	}
	if err := s.Close(); err != nil {
		return 0, "", err
	}
	var status [1]byte
	if _, err := io.ReadFull(s, status[:]); err != nil {
		return 0, "", err
	}
	switch status[0] {
	case statusOK:
		var response [1 + codeSize]byte
		if _, err := io.ReadFull(s, response[:]); err != nil {
			return 0, "", err
		}
		if response[0] == 0 || response[0] > maxSlot {
			return 0, "", errors.New("relay sent an invalid player number")
		}
		return response[0], string(response[1:]), nil
	case statusDenied:
		return 0, "", errors.New("room creation denied")
	case statusMissing:
		return 0, "", errors.New("room code not found")
	case statusFull:
		return 0, "", errors.New("room or relay is full")
	default:
		return 0, "", errors.New("relay rejected the request")
	}
}
