package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestPublicDirectory(t *testing.T) {
	var key [createSize]byte
	key[0] = 42
	r := newRelay(key)
	server := httptest.NewServer(http.HandlerFunc(r.webHandler))
	defer server.Close()
	url := strings.Replace(server.URL, "http:", "ws:", 1)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	open := func(action byte, request []byte) (packetConn, string) {
		t.Helper()
		conn, _, code, err := openWebRoom(ctx, url, &tls.Config{}, action, request)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.CloseWithError(0, "") })
		return conn, code
	}
	list := func() []publicRoom {
		t.Helper()
		response, err := server.Client().Get(server.URL + directoryPath)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		var entries []publicRoom
		if err = json.NewDecoder(response.Body).Decode(&entries); err != nil {
			t.Fatal(err)
		}
		return entries
	}

	_, privateCode := open(actionCreate, key[:])
	_, _ = open(actionJoin, []byte(privateCode))
	if entries := list(); len(entries) != 0 {
		t.Fatalf("private room listed: %v", entries)
	}

	host, publicCode := open(actionCreatePublic, []byte("Pipeline · México"))
	entries := list()
	if len(entries) != 1 || entries[0].ID == publicCode || entries[0].Name != "Pipeline · México" || entries[0].Players != 1 {
		t.Fatalf("unexpected directory: %v", entries)
	}
	guest, _ := open(actionJoinPublic, []byte(entries[0].ID))
	if entries = list(); len(entries) != 1 || entries[0].Players != 2 {
		t.Fatalf("join not reflected: %v", entries)
	}
	packet := []byte{2, 0, 0, 99}
	if err := host.SendDatagram(packet); err != nil {
		t.Fatal(err)
	}
	received, err := guest.ReceiveDatagram(ctx)
	if err != nil || len(received) != 4 || received[0] != 1 || received[3] != 99 {
		t.Fatalf("game packet: %v, %v", received, err)
	}
	if err := host.CloseWithError(0, ""); err != nil {
		t.Fatal(err)
	}
	for entries = list(); len(entries) != 0 && ctx.Err() == nil; entries = list() {
		time.Sleep(10 * time.Millisecond)
	}
	if len(entries) != 0 {
		t.Fatalf("ended room still listed: %v", entries)
	}
}

func TestCoopDirectoryModeIsolation(t *testing.T) {
	var key [createSize]byte
	r := newRelay(key)
	server := httptest.NewServer(http.HandlerFunc(r.webHandler))
	defer server.Close()
	endpoint := strings.Replace(server.URL, "http:", "ws:", 1)
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	tlsConfig := &tls.Config{}
	request := func(action byte, mode roomMode, value []byte, wantError bool) string {
		t.Helper()
		conn, _, code, err := openWebRoom(ctx, endpoint, tlsConfig, action+modeActionOffset,
			append([]byte{byte(mode)}, value...))
		if (err != nil) != wantError {
			t.Fatalf("mode %d, action %d: %v", mode, action, err)
		}
		if conn != nil {
			t.Cleanup(func() { _ = conn.CloseWithError(0, "") })
		}
		return code
	}
	list := func(mode string) []publicRoom {
		t.Helper()
		resp, err := server.Client().Get(server.URL + directoryPath + "?mode=" + mode)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var rooms []publicRoom
		if err := json.NewDecoder(resp.Body).Decode(&rooms); err != nil {
			t.Fatal(err)
		}
		return rooms
	}
	request(actionCreatePublic, modeCampaign, []byte("Campaign mission"), false)
	request(actionCreatePublic, modeGuerrilla, []byte("Guerrilla map"), false)
	privateCode := request(actionCreate, modeGuerrilla, key[:], false)
	campaign, guerrilla := list("campaign"), list("guerrilla")
	if len(campaign) != 1 || campaign[0].Name != "Campaign mission" || campaign[0].Capacity != 4 ||
		len(guerrilla) != 1 || guerrilla[0].Name != "Guerrilla map" || len(list("pvp")) != 0 {
		t.Fatalf("incorrect directory isolation: campaign=%v guerrilla=%v", campaign, guerrilla)
	}
	request(actionJoinPublic, modeCampaign, []byte(guerrilla[0].ID), true)
	request(actionJoin, modeCampaign, []byte(privateCode), true)
	request(actionJoin, modeGuerrilla, []byte(privateCode), false)
	for i := 0; i < 3; i++ {
		request(actionJoinPublic, modeCampaign, []byte(campaign[0].ID), false)
	}
	request(actionJoinPublic, modeCampaign, []byte(campaign[0].ID), true)
	if got := list("campaign")[0].Players; got != 4 {
		t.Fatalf("campaign count = %d", got)
	}
}
