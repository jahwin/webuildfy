# Webuildfy for iPhone

Open `WebuildfyRemote.xcodeproj` in Xcode 16 or later and run the
**WebuildfyRemote** scheme on an iPhone simulator running iOS 17 or later.

The app opens to Spaces. A space opens its Projects list, and a project opens
its workspace with a remote preview area, Start Voice, and the chat composer.

Use the desktop icon on **Spaces** to connect to the relay and browse the
Mac’s saved catalog. See the [server setup](../server/README.md#browse-the-mac-catalog-on-iphone)
for the URL and token instructions. The iPhone saves the connection in Keychain
and reconnects when reopened. Use **Forget Connection** to change the pairing.
Xcode previews use a local sample catalog.
Opening a project opens it on the Mac and streams its active web tab via
WebRTC. Use the preview's expand button for landscape fullscreen.

Type a task in the workspace and tap **Send** to run it with the Mac’s
configured coding agent. **Agent Progress** shows the run and its steps. The
red stop icon stops the displayed running task, and the document icon opens the
latest finished result. Respond to any approval or question on the Mac.

Tap **Start Voice** to use the Mac’s saved **Voice AI** settings on iPhone.
Voice connects directly from iPhone to the configured provider using the same
transport as the Mac. GPT-Live uses WebRTC audio and a WebSocket for session
events. Realtime uses a WebSocket for audio and events. Tool calls run
in the open Mac workspace, with encrypted requests and results through the
relay. GPT-Live also needs a reachable HTTPS backend configured on the Mac.
Pairings saved before mobile voice need to be forgotten and paired again once.

Use **Close Project** in the top ribbon to end the Mac workspace session and
return to Projects on iPhone.
