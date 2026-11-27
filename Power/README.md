# ZeroFusion networking

The server and displays support rednet and the Wi-Fi Router mod. See the [Wi-Fi API reference](https://github.com/Zero-Creates-Devlopment/CC-Tweaked-Wifi/wiki/API-Reference) for setup and API documentation. For Wi-Fi, connect each computer to a router; wireless clients need a wireless modem and a running local router bridge. Loaded routers route domain messages across dimensions.

Download CC:T WiFi from [Modrinth](https://modrinth.com/mod/cc-t-wifi) or [CurseForge](https://www.curseforge.com/minecraft/mc-mods/cc-t-wifi).

The server saves its SSID, password, and domain in `/zerofusion-server.cfg`. The default domain is `zerofusion.local`. Standalone displays save their SSID, password, and domain in `/zerofusion-client.cfg`; change the domain there if the server uses a different one. A display run inside Rift uses the launcher's Wi-Fi connection and the domain from that file, if present.

Displays request telemetry using `wifi_http.get` at `/telemetry`, including across routers. HTTP responses are broadcast to clients on the requester's router; telemetry is not private. Rednet telemetry remains available independently. Update the mod, server, and displays together; older Wi-Fi telemetry clients are incompatible.

The server also provides a read-only Wi-Fi Browser page at `zerofusion.local`
(or the configured server domain). It shows reactor mode, alert status, energy,
temperature, and fuel. Select **Refresh readings** or enter `reload` in the
browser to request a new snapshot; the page does not update automatically.
The page uses the in-game Wi-Fi network, not the public internet.
