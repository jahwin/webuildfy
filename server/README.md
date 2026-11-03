# Webuildfy server

Use Node.js 22.22.3 or newer and the pnpm version pinned in `package.json`.

```sh
cd server
pnpm install --frozen-lockfile
pnpm start:dev
```

The server listens on `127.0.0.1:3000` by default. Set `PORT` to choose another
local port. Check that it is running with:

```sh
curl --fail http://127.0.0.1:3000/health
```

The response is `{"status":"ok"}`. To run the compiled server, use
`pnpm build` followed by `pnpm start`.

## Connection plan

1. Run the local NestJS server and verify its health endpoint.
2. Share the Mac catalog with the iPhone over an authenticated WebSocket.
   The same paired connection carries coding tasks and progress.
3. Open projects from the iPhone and stream the active Mac preview over WebRTC.
   WebSocket carries project selection and signaling.
4. Send text tasks to the Mac coding agent, follow progress, stop the running
   task, and view its result. Voice runs on the iPhone and calls workspace tools
   on the Mac over the paired connection.

## Browse the Mac catalog on iPhone

Start the relay with `pnpm start:dev`.

1. On the Mac, open **Settings → General → iPhone Connection**. Enter the server
   URL, click **Generate Token** and **Copy Token**, then click **Share Catalog**.
2. On iPhone, tap the desktop icon on **Spaces**. Enter the server URL and the
   same pairing token, then tap **Connect**.
3. Tap a space to see its projects. Keep the Mac app and relay running while
   browsing. Catalog changes typically appear within three seconds.

The apps derive a room key from the pairing token and use it to join the same
relay room. The relay needs no pairing token configuration. Keep the token
private because anyone who has it can join that room.

When the relay runs on the same Mac as the simulator, use
`ws://127.0.0.1:3000` on both. For a physical iPhone, put the relay behind an HTTPS
reverse proxy that forwards WebSocket upgrades for `/catalog/iphone`,
`/catalog/mac`, `/preview/iphone`, and `/preview/mac`. Use the proxy's `wss://` address with a certificate trusted by the
phone. The Mac can still use loopback when the relay runs locally. If the proxy
runs on a different host, set `HOST` to the relay's private bind address and
restrict access to the proxy.

Each room accepts one publishing Mac and up to eight read-only iPhone
connections. The catalog contains IDs, names, space membership, and compact
space cover and project icon thumbnails when available. It stays in
memory and is cleared when the Mac disconnects. The iPhone saves its server URL
and pairing in Keychain and reconnects when reopened. Use **Forget Connection**
to pair it again. The Mac remembers the URL and stores the pairing token in its
local settings database. The saved token is available after a restart or
reinstall that preserves app data. Click **Share Catalog** once to enable
automatic reconnection when the Mac app opens. **Disconnect** turns it off.

## Watch a Mac preview

Restart the updated relay and both apps, then enable **Share Catalog** on the
Mac. Open a project on iPhone to open its workspace on the Mac. The active
web tab streams as video, including in the iPhone's landscape fullscreen view.
For a new workspace with a blank preview, open a page on the Mac first.
Leaving the workspace on iPhone ends the stream and keeps the Mac project open.
One iPhone can watch at a time per room.

Start on the same network to test a direct WebRTC connection. If the devices
are on different networks or a firewall blocks direct media, configure a TURN
server. Set these variables when launching the Mac app. The Mac shares the ICE
configuration with the paired phone through the signaling connection.

Manage the list in **Mac Settings → General → Preview STUN and TURN**. The
settings database takes precedence, including an explicitly saved empty list.
On first opening the settings, the Mac imports existing configuration from
`STUDIO_WEBRTC_ICE_SERVERS`, `preview-ice.json`, or the single-server variables
below. Use secure signaling for remote connections.

```sh
WEBUILDFY_PREVIEW_ICE_URL='turns:turn.example.com:5349?transport=tcp' \
WEBUILDFY_PREVIEW_ICE_USERNAME='<TURN username>' \
WEBUILDFY_PREVIEW_ICE_CREDENTIAL='<TURN password>' \
./scripts/run-macos-app.sh
```

Run that command from the repository root. A `stun:` URL can also be set without
credentials for networks that support a direct media path. Use a trusted
`wss://` signaling endpoint outside the simulator.
