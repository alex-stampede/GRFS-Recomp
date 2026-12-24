package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if len(os.Args) < 2 {
		log.Fatal("usage: grfs-room relay|web-relay|bridge [flags]")
	}
	var err error
	switch os.Args[1] {
	case "relay":
		err = runRelay(ctx, os.Args[2:])
	case "web-relay":
		err = runWebRelay(ctx, os.Args[2:])
	case "bridge":
		err = runBridge(ctx, os.Args[2:])
	default:
		err = errors.New("expected relay, web-relay or bridge")
	}
	if err != nil && !errors.Is(err, context.Canceled) {
		log.Fatal(err)
	}
}

func readCreateKey(path string) ([createSize]byte, error) {
	var key [createSize]byte
	raw, err := os.ReadFile(path)
	if err != nil {
		return key, err
	}
	decoded, err := hex.DecodeString(strings.TrimSpace(string(raw)))
	if err != nil || len(decoded) != len(key) {
		return key, errors.New("creation key file must contain 32 random bytes encoded as 64 hex characters")
	}
	copy(key[:], decoded)
	return key, nil
}

func runRelay(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("relay", flag.ContinueOnError)
	bind := flags.String("listen", "127.0.0.1:34880", "QUIC UDP listen address")
	cert := flags.String("cert", "", "TLS certificate PEM")
	key := flags.String("tls-key", "", "TLS private key PEM")
	create := flags.String("create-key-file", "", "key required to create rooms")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *cert == "" || *key == "" || *create == "" {
		return errors.New("relay requires -cert, -tls-key and -create-key-file")
	}
	permission, err := readCreateKey(*create)
	if err != nil {
		return err
	}
	identity, err := tls.LoadX509KeyPair(*cert, *key)
	if err != nil {
		return err
	}
	listener, err := listen(*bind, identity)
	if err != nil {
		return err
	}
	fmt.Println(listener.Addr())
	return newRelay(permission).serve(ctx, listener)
}

func runBridge(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("bridge", flag.ContinueOnError)
	relayAddr := flags.String("relay", "127.0.0.1:34880", "relay host:UDP-port or WSS URL")
	serverName := flags.String("server-name", "", "expected TLS hostname, when different from the relay address")
	rootCertificate := flags.String("ca", "", "trusted CA PEM for development; defaults to system trust")
	create := flags.String("create-key-file", "", "create a room with this key file")
	code := flags.String("join", "", "join a room by invitation code")
	publicNameFlag := flags.String("public-name", "", "host a publicly listed room")
	modeFlag := flags.String("mode", "pvp", "room mode: pvp, campaign or guerrilla")
	publicIDFlag := flags.String("public-id", "", "join a room from the public directory")
	supervised := flags.Bool("supervised", false, "close the bridge when launcher stdin closes")
	if err := flags.Parse(args); err != nil {
		return err
	}
	count := 0
	for _, value := range []string{*create, *code, *publicNameFlag, *publicIDFlag} {
		if value != "" {
			count++
		}
	}
	if count != 1 {
		return errors.New("choose exactly one of -create-key-file, -join, -public-name or -public-id")
	}
	if *supervised {
		supervisedCtx, cancel := context.WithCancel(ctx)
		defer cancel()
		go func() {
			_, _ = io.Copy(io.Discard, os.Stdin)
			cancel()
		}()
		ctx = supervisedCtx
	}
	tlsConfig := &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{protocol}, ServerName: *serverName}
	if *rootCertificate != "" {
		pem, err := os.ReadFile(*rootCertificate)
		if err != nil {
			return err
		}
		tlsConfig.RootCAs = x509.NewCertPool()
		if !tlsConfig.RootCAs.AppendCertsFromPEM(pem) {
			return errors.New("invalid CA certificate")
		}
	}
	action := byte(actionJoin)
	request := []byte(strings.ToUpper(strings.TrimSpace(*code)))
	if *publicNameFlag != "" {
		name, valid := publicName([]byte(*publicNameFlag))
		if !valid {
			return errors.New("invalid public room name")
		}
		action, request = actionCreatePublic, []byte(name)
	} else if *publicIDFlag != "" {
		if len(*publicIDFlag) != publicIDSize {
			return errors.New("invalid public room ID")
		}
		action, request = actionJoinPublic, []byte(*publicIDFlag)
	} else if *create != "" {
		key, err := readCreateKey(*create)
		if err != nil {
			return err
		}
		action, request = actionCreate, key[:]
	} else if len(request) != codeSize {
		return errors.New("expected a 16-character room code")
	}
	mode := modePvP
	switch *modeFlag {
	case "pvp":
	case "campaign":
		mode = modeCampaign
	case "guerrilla":
		mode = modeGuerrilla
	default:
		return errors.New("unknown room mode")
	}
	if mode != modePvP {
		action += modeActionOffset
		request = append([]byte{byte(mode)}, request...)
	}
	connectCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	var conn packetConn
	var slot byte
	var roomCode string
	var err error
	if strings.HasPrefix(*relayAddr, "wss://") || strings.HasPrefix(*relayAddr, "ws://") {
		conn, slot, roomCode, err = openWebRoom(connectCtx, *relayAddr, tlsConfig, action, request)
	} else if mode != modePvP || action == actionCreatePublic || action == actionJoinPublic {
		err = errors.New("public rooms require a web relay")
	} else {
		conn, slot, roomCode, err = openRoom(connectCtx, *relayAddr, tlsConfig, action, request)
	}
	cancel()
	if err != nil {
		return err
	}
	defer conn.CloseWithError(0, "bridge stopped")
	bridge, err := newBridge(conn)
	if err != nil {
		return err
	}
	defer bridge.udp.Close()
	if err := json.NewEncoder(os.Stdout).Encode(map[string]any{
		"code": roomCode, "slot": slot, "port": bridge.address().Port(), "cookie": bridge.cookieHex(),
	}); err != nil {
		return err
	}
	return bridge.run(ctx)
}
