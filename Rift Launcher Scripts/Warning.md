# Rift Launcher Warning

These Rift Launcher scripts are from the development branch and may be unstable or incomplete.

Please use the official release location instead:
https://rift.zerocreates.org/

Do not rely on these development scripts for normal use unless you are specifically testing or debugging them.

For profile app development, see the [Rift Launcher app API](launcher-api.md).

## Launcher updates

`launcher.lua` is the small starter installed at `/launcher.lua`. On first boot it
downloads the launcher parts; subsequent boots and background update checks fetch
the small manifest, and download only parts whose contents changed. A complete
cached version starts without HTTP, with an update failure shown during boot.
The first install requires HTTP and a reachable host. The last complete version is
kept for recovery if an updated launcher fails before reaching the home screen.
Cached part files are stored under `/.launcher/launcher`.

To publish this version, place `launcher.lua` at
`https://rift.zerocreates.org/launcher.lua` and the five files listed in
`launcher/manifest.txt` at `https://rift.zerocreates.org/computercraft/launcher/`.
Publish the matching manifest there **after** the parts. Regenerate it after
editing a part by running `launcher/make-manifest.lua` in ComputerCraft, then
publish the changed parts and manifest together. The parts are source fragments
assembled in manifest order, not standalone programs. The manifest's Adler-32
checksums detect accidental mismatches, not malicious modifications. The starter
itself is not automatically updated by the manifest; replace it separately if it
changes.

## Wi-Fi

The Wi-Fi Router mod supplies the `wifi` module described in its
[API reference](https://github.com/Zero-Creates-Devlopment/CC-Tweaked-Wifi/wiki/API-Reference).
Download the mod from [Modrinth](https://modrinth.com/mod/cc-t-wifi) or
[CurseForge](https://www.curseforge.com/minecraft/mc-mods/cc-t-wifi).
Launcher programs can access that same module as the global `wifi`, including its
connection, discovery, send, and receive functions. It is absent when the mod is
not installed. Connections made or changed by a program are shared with the launcher.
Programs also share the Wi-Fi receive queue, so `wifi.receive()` can consume packets
intended for another program.

When available, launcher programs can also use `wifi_http` as a global or with
`require("wifi_http")`. Profile apps cannot require arbitrary modules; if the
Wi-Fi HTTP module is unavailable, requiring it reports an error.

Rift apps and the combined server use `wifi_http` POST requests to `/rift`. Their request tables
include `riftService` and the launcher's `rift.networkSession`; replies include both
fields. The session identifier prevents accidental reuse of a previous launcher's
account session after an address is reassigned; it is not an authentication secret.
HTTP replies are broadcast to every connected client on the requester's router.
Other clients can read responses, including account data and mail; thread tokens and
session identifiers do not provide confidentiality or authentication. Do not use this
system for sensitive information on untrusted networks. Open wireless LAN traffic is
readable. Update the mod, launcher, apps, and server together: this protocol is not
compatible with the earlier Rift Wi-Fi or rednet protocols.

The combined server prints timestamped UTC status logs to its terminal for startup,
service readiness, requests, replies, rejected packets, state saves, cleanup, and
shutdown or failures. These logs are not saved to a file and do not include request
payloads, passwords, or session identifiers.

## Wi-Fi browser

Copy `apps/web-browser.lua` to `/users/<username>/apps/web-browser.lua` on the
launcher computer, then select Web Browser from the launcher. Connect to Wi-Fi
in the launcher first. On advanced (colour) computers it works like a desktop
browser: a toolbar offers Back (`<`), Forward (`>`), Reload (`R`), Home (`H`,
`rift.local`), Bookmark (`*`, yellow when the page is saved), Bookmarks (`B`),
and Quit (`X`); the page title is shown beside it. Click the address bar to type
a domain or WAN address such as `site.local/news` or `wifi://site.local/news`.
Links are coloured and clickable, headings and bold text are coloured, and form
controls are drawn on the page: click a text box to type into it, tick
checkboxes and radio buttons, click a drop-down to cycle its options, and click a
button to submit (after a confirmation). Drag the scrollbar or use the mouse
wheel to scroll. Bookmarks are saved in private launcher storage when available.
There is no always-on prompt on colour computers: press any key (or click the address bar) to type an address or a command such as `next`, `prev`, `back`,
`forward`, `reload`, `home`, `bookmark`, `bookmarks`, `quit`, and `#N` for the
Nth link. On computers without colour, links show `[N]` and forms show
`[form N]` instead, and there is no mouse support.

The browser uses `wifi_http`, not the public internet or ComputerCraft's HTTP
API. It displays plain text and a terminal-friendly subset of HTML served with a
`text/html` content type, including headings, links, lists, simple tables, and
a limited CSS subset for terminal colors, emphasis indicators, and alignment.
Scripts, images, CSS layout, and full HTML rendering are not supported. Page
contents are never executed. Wi-Fi traffic is not private or authenticated, so
do not enter sensitive information.

Forms are filled in on the page on colour computers. Elsewhere they appear as `[form N]`; enter `form N`, fill in the fields, choose a submit
button if needed, and confirm the destination. The browser supports GET and POST
with URL-encoded fields, text, password, hidden, checkbox, radio, single-select,
and single-line textarea controls. Enter `:cancel` at any form prompt to cancel;
that exact value cannot be entered into a field. Form, textarea, select, option, and button
tags need closing tags. It supports required and disabled fields, and readonly
text fields; unsupported controls, constraints, or encodings are reported rather
than submitted. GET values appear in the address and navigation history. POST
responses are not resubmitted by `reload` or `back`, which use GET instead.
Password masking does not protect data on the network.

The combined Rift server hosts a built-in site at `rift.local` with links to
information about Jobs, Market, Mail, and Casino. Start the server and open
`rift.local` in the browser. The site is informational; use the corresponding
launcher apps to access the services.

For example, after connecting a server computer to the router and registering
`site.local` with `wifi.registerDomain`, you can host a separate site by running:

```lua
local server = wifi_http.server()
server:get("/", function()
    return 200, '<h1>Welcome</h1><a href="/news">News</a>'
        .. '<form method="post" action="/echo">'
        .. '<p>Message: <input name="message" required></p>'
        .. '<button type="submit">Send</button></form>',
        { ["Content-Type"] = "text/html" }
end)
server:get("/news", function()
    return 200, "Hello from the Wi-Fi network!", { ["Content-Type"] = "text/plain" }
end)
server:post("/echo", function(request)
    return 200, "URL-encoded form: " .. request.body, { ["Content-Type"] = "text/plain" }
end)
server:run()
```

The domain must be unique and online, and wireless clients need a running
router bridge. See the Wi-Fi API reference above for connection and server setup.
For website authors, see the [Wi-Fi browser website API](apps/web-browser-api.md)
for supported markup, form requests, and download responses.

## App caching

Market, Market Provider, Mail, and Jobs keep list data in memory for up to five
minutes. Navigation reuses cached data, while refresh actions fetch it again and
local changes invalidate affected lists. Market and Mail notification services
check approximately every five minutes; provider orders refresh at that interval
while the orders screen is open. Other lists fetch fresh data when revisited after
the cache expires, or immediately when refreshed; an open list may otherwise stay
unchanged. Caches are not saved across app restarts.
Update the launcher along with these apps to use the cache API.
