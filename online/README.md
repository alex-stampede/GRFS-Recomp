# GRFS online relay

The Go helper carries the game's System Link packets over WebSocket connections. The public directory keeps separate lists for PvP, Campaign and Guerrilla. Sessions exist in memory while the host is connected.

Build and test from `online/relay` with Go 1.26.

```sh
go test ./...
go build -o grfs-room .
```

Run the WebSocket relay on a loopback address behind an HTTPS reverse proxy. Forward `/grfs-room` with WebSocket support and `/grfs-servers` for discovery. Keep the creation key private and distribute access to it only to hosts allowed to create private rooms.

```sh
umask 077
openssl rand -hex 32 > room-creation.key
./grfs-room web-relay -listen 127.0.0.1:34881 -create-key-file room-creation.key
```

When running the launcher executable from a shell, set `GRFS_ROOM_RELAY` to your relay's `wss://` URL. A private host can also set `GRFS_ROOM_HOST_KEY` to the path of its local key. The bundled default URL points to the preview relay.

The Swift files in `online/native` implement the in-game room controls. The network shim uses the bundled version of the ReXGlue runtime. `online/native/compile.py` takes the path of the exact `librexruntime.dylib` used for a build, generates the offsets from it and builds `libLANProbe.dylib`. Set the SDK path inside the script first. The TU3 guest entry point and screen integration are in `online/native/grfs_main.cpp` and [game-src](../game-src). The versioned release source archive contains the native Metal command processor.
