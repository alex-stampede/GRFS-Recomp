package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"
)

type testGuest struct {
	bridge *bridge
	slots  [2]*net.UDPConn
	id     byte
}

func testTLS(t *testing.T) (tls.Certificate, *tls.Config) {
	t.Helper()
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(1), DNSNames: []string{"localhost"},
		NotBefore: time.Now().Add(-time.Minute), NotAfter: time.Now().Add(time.Hour),
		KeyUsage:    x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IsCA:        true, BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, public, private)
	if err != nil {
		t.Fatal(err)
	}
	signed, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(signed)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: private},
		&tls.Config{RootCAs: roots, ServerName: "localhost", NextProtos: []string{protocol}}
}

func guestWrite(t *testing.T, guest *testGuest, command, dst, sourcePort, destPort byte, payload []byte) {
	t.Helper()
	packet := bytes.Clone(guest.bridge.cookie[:])
	packet = append(packet, command, dst, sourcePort, destPort)
	packet = append(packet, payload...)
	if _, err := guest.slots[sourcePort].WriteToUDPAddrPort(packet, guest.bridge.address()); err != nil {
		t.Fatal(err)
	}
}

func guestRead(t *testing.T, guest *testGuest, from, sourcePort, destPort byte, want []byte) {
	t.Helper()
	socket := guest.slots[destPort]
	_ = socket.SetReadDeadline(time.Now().Add(2 * time.Second))
	packet := make([]byte, localHeader+maxGamePacket)
	n, source, err := socket.ReadFromUDPAddrPort(packet)
	if err != nil {
		t.Fatal(err)
	}
	if source != guest.bridge.address() || n != localHeader+len(want) ||
		!bytes.Equal(packet[:cookieSize], guest.bridge.cookie[:]) ||
		!bytes.Equal(packet[cookieSize:localHeader], []byte{recvMessage, from, sourcePort, destPort}) ||
		!bytes.Equal(packet[localHeader:n], want) {
		t.Fatalf("incorrect UDP delivery to slot %d: %d bytes from %v", guest.id, n, source)
	}
}

func guestSilent(t *testing.T, guest *testGuest, port byte) {
	t.Helper()
	socket := guest.slots[port]
	_ = socket.SetReadDeadline(time.Now().Add(120 * time.Millisecond))
	var packet [localHeader + 16]byte
	if _, _, err := socket.ReadFromUDPAddrPort(packet[:]); err == nil {
		t.Fatalf("unexpected packet at slot %d, port %d", guest.id, port)
	} else if e, ok := err.(net.Error); !ok || !e.Timeout() {
		t.Fatal(err)
	}
}

func startGuest(t *testing.T, ctx context.Context, conn packetConn, slot byte) *testGuest {
	t.Helper()
	b, err := newBridge(conn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = conn.CloseWithError(0, "test ended")
		_ = b.udp.Close()
	})
	go func() { _ = b.run(ctx) }()
	guest := &testGuest{id: slot, bridge: b}
	for i := range guest.slots {
		socket, err := net.ListenUDP("udp4", net.UDPAddrFromAddrPort(netip.MustParseAddrPort("127.0.0.1:0")))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = socket.Close() })
		guest.slots[i] = socket
		guestWrite(t, guest, bindMessage, 0, byte(i), 0, nil)
	}
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		b.mu.RLock()
		ready := b.game[0].IsValid() && b.game[1].IsValid()
		b.mu.RUnlock()
		if ready {
			return guest
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("loopback socket registration timed out")
	return nil
}

func TestFourPlayersAndRoomIsolation(t *testing.T) {
	t.Run("QUIC", func(t *testing.T) { testFourPlayers(t, false) })
	t.Run("WebSocket", func(t *testing.T) { testFourPlayers(t, true) })
}

func testFourPlayers(t *testing.T, web bool) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	var key [createSize]byte
	rand.Read(key[:])
	server := newRelay(key)
	var tryOpen func(byte, []byte) (packetConn, byte, string, error)
	endpoint := os.Getenv("GRFS_ROOM_TEST_ENDPOINT")
	if web && endpoint != "" {
		loadedKey, err := readCreateKey(os.Getenv("GRFS_ROOM_TEST_CREATE_KEY_FILE"))
		if err != nil {
			t.Fatal(err)
		}
		key = loadedKey
		tryOpen = func(action byte, data []byte) (packetConn, byte, string, error) {
			return openWebRoom(ctx, endpoint, &tls.Config{}, action, data)
		}
	} else if web {
		webServer := httptest.NewServer(http.HandlerFunc(server.webHandler))
		t.Cleanup(webServer.Close)
		endpoint := "ws" + strings.TrimPrefix(webServer.URL, "http")
		tryOpen = func(action byte, data []byte) (packetConn, byte, string, error) {
			return openWebRoom(ctx, endpoint, &tls.Config{}, action, data)
		}
	} else {
		identity, trust := testTLS(t)
		listener, err := listen("127.0.0.1:0", identity)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = listener.Close() })
		go func() { _ = server.serve(ctx, listener) }()
		tryOpen = func(action byte, data []byte) (packetConn, byte, string, error) {
			return openRoom(ctx, listener.Addr().String(), trust, action, data)
		}
	}
	open := func(action byte, payload []byte) (packetConn, byte, string) {
		t.Helper()
		conn, player, code, err := tryOpen(action, payload)
		if err != nil {
			t.Fatal(err)
		}
		return conn, player, code
	}
	wrongKey := make([]byte, createSize)
	if _, _, _, err := tryOpen(actionCreate, wrongKey); err == nil ||
		!strings.Contains(err.Error(), "denied") {
		t.Fatalf("expected create authorization failure, got %v", err)
	}
	if _, _, _, err := tryOpen(actionJoin, []byte(strings.Repeat("0", codeSize))); err == nil ||
		!strings.Contains(err.Error(), "not found") {
		t.Fatalf("expected room rejection, got %v", err)
	}

	hostConn, hostSlot, code := open(actionCreate, key[:])
	host := startGuest(t, ctx, hostConn, hostSlot)
	players := []*testGuest{host}
	for i := 0; i < 3; i++ {
		conn, slot, returnedCode := open(actionJoin, []byte(code))
		if slot != byte(i+2) || returnedCode != code {
			t.Fatalf("incorrect room identity %d, %q", slot, returnedCode)
		}
		players = append(players, startGuest(t, ctx, conn, slot))
	}
	otherConn, otherSlot, otherCode := open(actionCreate, key[:])
	other := startGuest(t, ctx, otherConn, otherSlot)
	if otherCode == code {
		t.Fatal("second room reused first room code")
	}

	discover := []byte("search from player 3")
	guestWrite(t, players[2], sendMessage, 0, 1, 1, discover)
	for _, i := range []int{0, 1, 3} {
		guestRead(t, players[i], players[2].id, 1, 1, discover)
	}
	guestSilent(t, other, 1)
	guestSilent(t, players[2], 1)

	payload := bytes.Repeat([]byte{8, 7, 6, 5}, 1900)
	guestWrite(t, players[3], sendMessage, players[1].id, 0, 0, payload)
	guestRead(t, players[1], players[3].id, 0, 0, payload)
	guestSilent(t, players[0], 0)
	guestSilent(t, players[2], 0)
	guestSilent(t, other, 0)

	reply := []byte("host's announcement")
	guestWrite(t, host, sendMessage, players[2].id, 1, 1, reply)
	guestRead(t, players[2], host.id, 1, 1, reply)
	guestWrite(t, host, sendMessage, 0, 0, 0, []byte("bad gameplay broadcast"))
	guestSilent(t, players[1], 0)

	_ = hostConn.CloseWithError(0, "host ended session")
	select {
	case <-players[1].bridge.conn.Context().Done():
	case <-time.After(time.Second):
		t.Fatal("guests remained connected after the room host left")
	}
	select {
	case <-otherConn.Context().Done():
		t.Fatal("closing one room disconnected the other")
	default:
	}
}
