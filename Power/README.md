# ZeroFusion networking

The server and displays support rednet and the [Wi-Fi Router mod](https://github.com/Zero-Creates-Devlopment/CC-Tweaked-Wifi/tree/1.21.1-main/wiki). For Wi-Fi, connect each computer to a router; wireless clients need a wireless modem and a running local router bridge. Loaded routers route domain messages across dimensions.

The server saves its SSID, password, and domain in `/zerofusion-server.cfg`. The default domain is `zerofusion.local`. Standalone displays save their SSID, password, and domain in `/zerofusion-client.cfg`; change the domain there if the server uses a different one. A display run inside Rift uses the launcher's Wi-Fi connection and the domain from that file, if present.

Displays request telemetry from the server domain, including across routers. Replies use targeted `sendWAN` packets, which do not have thread tokens, so Wi-Fi programs on the same computer share the receive queue. Rednet telemetry remains available independently. Update the server and displays together for Wi-Fi telemetry.
