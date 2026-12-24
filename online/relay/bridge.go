package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"sync"
	"time"
)

const (
	cookieSize     = 16
	localHeader    = cookieSize + 4
	bindMessage    = 1
	sendMessage    = 2
	recvMessage    = 3
	fragmentHeader = 10
	fragmentBytes  = maxPayload - fragmentHeader
	maxGamePacket  = 8192
	maxFragments   = (maxGamePacket + fragmentBytes - 1) / fragmentBytes
)

type bridge struct {
	mu       sync.RWMutex
	udp      *net.UDPConn
	conn     packetConn
	cookie   [cookieSize]byte
	game     [2]netip.AddrPort
	packetID uint64 // Only the local receive loop writes this field.
}

func newBridge(conn packetConn) (*bridge, error) {
	udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return nil, err
	}
	b := &bridge{udp: udp, conn: conn}
	rand.Read(b.cookie[:])
	return b, nil
}

func (b *bridge) address() netip.AddrPort {
	return b.udp.LocalAddr().(*net.UDPAddr).AddrPort()
}

func (b *bridge) cookieHex() string {
	return hex.EncodeToString(b.cookie[:])
}

func (b *bridge) run(ctx context.Context) error {
	defer b.udp.Close()
	stop := context.AfterFunc(ctx, func() {
		_ = b.udp.Close()
		_ = b.conn.CloseWithError(0, "bridge stopped")
	})
	defer stop()
	localDone := make(chan error, 1)
	go func() {
		localDone <- b.fromGame()
		_ = b.conn.CloseWithError(0, "local socket stopped")
	}()
	err := b.fromRelay(ctx)
	_ = b.udp.Close()
	localErr := <-localDone
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if localErr != nil && !errors.Is(localErr, net.ErrClosed) {
		return localErr
	}
	return err
}

func (b *bridge) fromGame() error {
	buffer := make([]byte, localHeader+maxGamePacket+1)
	for {
		n, from, err := b.udp.ReadFromUDPAddrPort(buffer)
		if err != nil {
			return err
		}
		if n < localHeader || n > localHeader+maxGamePacket || !bytes.Equal(buffer[:cookieSize], b.cookie[:]) {
			continue
		}
		command, dest := buffer[cookieSize], buffer[cookieSize+1]
		sourcePort, destPort := buffer[cookieSize+2], buffer[cookieSize+3]
		if sourcePort > discovery || destPort > discovery {
			continue
		}
		if command == bindMessage && n == localHeader {
			b.mu.Lock()
			b.game[sourcePort] = from
			b.mu.Unlock()
		} else if command == sendMessage && n > localHeader {
			b.mu.RLock()
			registered := b.game[sourcePort] == from
			b.mu.RUnlock()
			if registered && (dest != 0 || destPort == discovery) {
				b.send(dest, sourcePort, destPort, buffer[localHeader:n])
			}
		}
	}
}

func (b *bridge) send(dest, sourcePort, destPort byte, payload []byte) {
	b.packetID++
	count := (len(payload) + fragmentBytes - 1) / fragmentBytes
	for index := 0; index < count; index++ {
		start := index * fragmentBytes
		end := min(start+fragmentBytes, len(payload))
		fragment := make([]byte, headerSize+fragmentHeader+end-start)
		fragment[0], fragment[1], fragment[2] = dest, sourcePort, destPort
		binary.BigEndian.PutUint64(fragment[headerSize:], b.packetID)
		fragment[headerSize+8], fragment[headerSize+9] = byte(index), byte(count)
		copy(fragment[headerSize+fragmentHeader:], payload[start:end])
		_ = b.conn.SendDatagram(fragment)
	}
}

type fragmentKey struct {
	source, srcPort, dstPort byte
	id                       uint64
}

type assembly struct {
	created time.Time
	count   int
	parts   [maxFragments][]byte
}

func (b *bridge) fromRelay(ctx context.Context) error {
	pending := make(map[fragmentKey]*assembly)
	for {
		msg, err := b.conn.ReceiveDatagram(ctx)
		if err != nil {
			return err
		}
		if len(msg) <= headerSize+fragmentHeader || len(msg) > headerSize+maxPayload ||
			msg[0] == 0 || msg[0] > maxSlot || msg[1] > discovery || msg[2] > discovery {
			continue
		}
		index, count := int(msg[headerSize+8]), int(msg[headerSize+9])
		part := msg[headerSize+fragmentHeader:]
		if count < 1 || count > maxFragments || index >= count || (index < count-1 && len(part) != fragmentBytes) {
			continue
		}
		if count == 1 {
			b.deliver(msg[0], msg[1], msg[2], part)
			continue
		}
		now := time.Now()
		for key, item := range pending {
			if now.Sub(item.created) > 350*time.Millisecond {
				delete(pending, key)
			}
		}
		key := fragmentKey{msg[0], msg[1], msg[2], binary.BigEndian.Uint64(msg[headerSize:])}
		item := pending[key]
		if item == nil {
			if len(pending) >= 64 {
				continue
			}
			item = &assembly{created: now, count: count}
			pending[key] = item
		}
		if item.count != count {
			continue
		}
		item.parts[index] = part
		total := 0
		for _, part := range item.parts[:count] {
			if part == nil {
				break
			}
			total += len(part)
		}
		if item.parts[count-1] == nil || total != (count-1)*fragmentBytes+len(item.parts[count-1]) {
			continue
		}
		delete(pending, key)
		if total > maxGamePacket {
			continue
		}
		payload := make([]byte, 0, total)
		for _, part := range item.parts[:count] {
			payload = append(payload, part...)
		}
		b.deliver(msg[0], msg[1], msg[2], payload)
	}
}

func (b *bridge) deliver(slot, sourcePort, destPort byte, payload []byte) {
	b.mu.RLock()
	address := b.game[destPort]
	b.mu.RUnlock()
	if !address.IsValid() {
		return
	}
	wire := make([]byte, localHeader+len(payload))
	copy(wire, b.cookie[:])
	wire[cookieSize], wire[cookieSize+1] = recvMessage, slot
	wire[cookieSize+2], wire[cookieSize+3] = sourcePort, destPort
	copy(wire[localHeader:], payload)
	_, _ = b.udp.WriteToUDPAddrPort(wire, address)
}
