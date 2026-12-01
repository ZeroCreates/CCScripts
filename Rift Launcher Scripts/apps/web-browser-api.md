# Wi-Fi browser website API

This reference is for authors of sites served to the Rift Launcher Wi-Fi
browser. The browser is an application, not a Lua module: it does not export a
programmatic browser API. Sites communicate with it through `wifi_http` requests
and responses. For the underlying network and server API, see the
[Wi-Fi API reference](https://github.com/Zero-Creates-Devlopment/CC-Tweaked-Wifi/wiki/API-Reference).

## Connecting and addressing

The browser requires the Wi-Fi Router mod, `wifi_http`, and an active Wi-Fi
connection. It uses Wi-Fi addresses, not public internet HTTP or HTTPS addresses.
The host can be a registered domain or WAN address:

```text
site.local/news
wifi://site.local/news?topic=jobs
```

Hosts contain letters, digits, dots, and hyphens; ports and other URL schemes
are not supported. Hosts are normalized to lowercase, `.` and `..` path
segments are resolved, and fragments (`#...`) are discarded. Links and form
actions may use a root-relative path (`/news`), a path relative to the current
page (`news`), a query (`?topic=jobs`), or an absolute Wi-Fi address
(`wifi://other.local/news` or `//other.local/news`). An empty form action uses
the current address.

## Requests and responses

Navigating to a page sends a GET request with a five-second timeout. Form
submissions use GET or POST; POST uses the same timeout and sends
`Content-Type: application/x-www-form-urlencoded`. Reloading and navigating
through history always use GET, even for a page originally returned by POST.

The browser expects a response with a string `body`, a `status`, an `ok` flag,
and optionally a `headers` table. Header names are matched case-insensitively.
The `wifi_http.server()` handlers shown below return the status, body, and
headers; `wifi_http` constructs the response for the client. A failed request
or non-string body is reported as an error. Non-success responses with string
bodies are displayed with their HTTP status instead of being offered as
downloads.

| Response header | Browser behavior |
| --- | --- |
| `Content-Type: text/html` | Render the supported HTML subset. A charset parameter is allowed. |
| Other `text/*` types or no content type | Display the body as plain text. |
| `application/xhtml+xml`, `application/json`, `application/xml`, `application/javascript`, `application/rss+xml`, or `application/atom+xml` | Display as plain text, not HTML. |
| Other non-text types, such as `application/octet-stream` | Offer a download on a successful response. |
| `Content-Disposition: attachment` | Offer a download on a successful response, even for text or HTML. |

These are browser-specific rules, not a complete implementation of HTTP content
negotiation or HTML.

## HTML subset

Send `Content-Type: text/html` to enable HTML parsing. The browser supports
`title`, `h1`-`h6`, `p`, `div`, `br`, `hr`, `b`, `strong`, `em`, `i`, `u`, links,
`ul`/`ol`/`li`, and simple `table`/`tr`/`th`/`td` markup. Links require a
quoted `href`, for example `<a href="/news">News</a>`. The browser supports
`amp`, `lt`, `gt`, `quot`, `apos`, `nbsp`, and decimal or hexadecimal numeric
entities.

This is a simple terminal-oriented parser, not a full HTML engine. Scripts,
images, CSS layout, and JavaScript are not supported; page content is not
executed. Keep markup simple and provide closing tags.

## Styling

The browser supports a small CSS subset in `<style>` blocks and `style`
attributes. Rules may use a tag name, `.class`, `#id`, or `*`; comma-separated
selectors are allowed. Class and ID names are case-sensitive. Compound and
descendant selectors, external stylesheets, `!important`, and other CSS
features are not supported. ID rules override classes, classes override tags,
and inline declarations override stylesheet rules. Later rules of equal
specificity win. Styles propagate to nested content in this renderer.

| Property | Supported values |
| --- | --- |
| `color`, `background-color` | ComputerCraft color names such as `red`, `lightBlue`, `gray`, and `cyan`, or `#rgb` and `#rrggbb`. Hex colors use the nearest standard terminal palette color. |
| `text-align` | `left`, `center`, `right` |
| `font-weight` | `normal`, `bold`, or `100`-`900`; 600 and above are bold. |
| `font-style` | `normal`, `italic`, `oblique` |
| `text-decoration` | `none`, `underline` |

Unsupported properties and values are ignored. Background colors cover text
cells, not the entire block. Alignment applies to each wrapped line based on
its first non-space character; use it on a block element such as `p` or `div`.
Controls retain their browser-defined colors. On monochrome terminals, colors
and emphasis colors are ignored, but alignment still applies.

ComputerCraft terminals cannot render bold, italic, or underline fonts. Without
an explicit text color, the browser indicates bold in orange, italic in light
blue, and underline in yellow; underline takes precedence over italic, then
bold. An explicit or inherited text color takes precedence over these
indicators. The `u` tag uses the underline indicator; existing `b`, `strong`,
`em`, and `i` tags use orange. Existing heading and link colors remain in use
when no CSS color or emphasis indicator overrides them.

```html
<style>
  .notice { color: yellow; background-color: blue; }
  #title { text-align: center; font-weight: bold; }
</style>
<h1 id="title">Welcome</h1>
<p class="notice">Read the <span style="color: white">latest news</span>.</p>
```

## Forms

Forms must have closing `</form>` tags. The default method is GET. The browser
supports:

- `input` types `text`, `password`, `hidden`, `checkbox`, `radio`, and
  `submit`; text is the default.
- `textarea`, `select` with `option` elements, and submit `button` elements.
  These elements require closing tags. Textareas are single-line, including
  their default values; selects are single-choice.
- Named fields, default values, `checked`, `selected`, `required`, `disabled`,
  and `readonly` for text, password, and textarea fields. Unnamed fields are
  not submitted. Disabled fields and unchecked checkboxes are omitted.

Only `application/x-www-form-urlencoded` and UTF-8 form encoding are supported.
File inputs, fieldsets, option groups, multiple selects, `novalidate`, and
validation constraints such as `pattern`, `min`, and `maxlength` are not
supported. Unsupported form controls or constraints are reported instead of
submitting the form. The exact input `:cancel` cancels a form prompt.

Names and values are URL-encoded and joined with `&`; spaces become `+`.
For GET, the encoded fields replace the action's existing query string. For
POST, the action's query is retained and fields are sent in the request body.
The selected submit button's name and value are included when it has a name.
Forms are submitted without a destination confirmation. On color terminals,
finishing the only editable text field also submits the form.

## Private site data

The browser stores cookies, saved logins, and its Rift website session in the
launcher's per-profile private storage. This storage uses a local encryption
key; it does not protect against access to the computer or change the network's
security. Without private storage, cookies and the
Rift session last only for the current browser run, and logins cannot be saved.
Storage errors are displayed.

The browser accepts `Set-Cookie` headers as a string or an array of strings and
sends matching cookies in `Cookie` headers. Cookies are restricted to the
exact host that set them; `Domain` is accepted only when it names that host.
`Path`, `Max-Age`, RFC 1123 GMT `Expires`, and `SameSite=Lax` or `Strict` are
supported. `Max-Age` is capped at 400 days. Session cookies are kept across
browser restarts. Expired cookies are removed. `Secure`, `__Secure-`, `__Host-`,
and `SameSite=None` cookies are rejected because the browser cannot verify
end-to-end secure transport.
Cookies are not sent on cross-site form submissions, and strict cookies are not
sent on cross-site navigation. This is a deliberately limited cookie
implementation, not a full HTTP browser cookie jar.
The browser stores at most 100 cookies, with at most 8192 bytes of cookie
names and values per host, and at most 50 saved logins.

After a same-host POST form with one username and one password receives a
successful HTTP response, the browser asks whether to save the entered login.
HTTP success does not prove that the site accepted the credentials. Username
fields must be named `username`, `user`, `email`, or `login`, or use
`autocomplete="username"`. Forms and fields with `autocomplete="off"` and
password fields with `autocomplete="new-password"` are not saved or filled.
Saved credentials are filled only on the same host, page address, form action,
and field names; they are never submitted automatically. The browser does not
independently authenticate website identities.

Enter `clear site data` in the address/command prompt to remove all browser
cookies and saved logins and rotate the Rift session identifier. This clears
local data, not sessions held by remote servers. Bookmarks are retained.

## Downloads

**Current limitation:** the download branch calls `promptLine` before its
local declaration, so the current script attempts to call a global
`promptLine` instead. Unless the environment happens to provide that global,
opening a response that triggers a download raises an error rather than showing
the prompt. The response rules and save behavior below describe the implemented
download path once that issue is corrected.

For a successful attachment or non-text response, the intended prompt accepts
`y` or `yes`; any other answer declines. Accepted data is written as bytes to
the profile's `Files/Downloads` directory, without overwriting existing files:
a numeric suffix such as ` (2)` is added before the extension. Save errors are
reported in the browser.

The suggested name comes from `filename*`, then `filename` in
`Content-Disposition`, then the final URL path segment, or `download` if none
is available. A `filename*` in the form `UTF-8''file%20name.txt` is
percent-decoded. Slashes, backslashes, colons, and control characters are
replaced with underscores; trailing dots and spaces are removed. Prefer a simple
quoted filename without semicolons.

## Example site

Connect the server computer to the Wi-Fi network and register `site.local`
with `wifi.registerDomain`; a router bridge must be running for wireless
clients. Then run a server such as:

```lua
local wifiHttp = require("wifi_http")
local server = wifiHttp.server()

server:get("/", function()
    return 200, [[
        <title>Example site</title>
        <h1>Welcome</h1>
        <p><a href="/readme">Download readme</a></p>
        <form action="/echo" method="post">
            <p>Message: <input name="message" required></p>
            <button type="submit">Send</button>
        </form>
    ]], { ["Content-Type"] = "text/html; charset=utf-8" }
end)

server:get("/readme", function()
    return 200, "Hello from the Wi-Fi network!\n", {
        ["Content-Type"] = "text/plain",
        ["Content-Disposition"] = 'attachment; filename="readme.txt"',
    }
end)

server:post("/echo", function(request)
    return 200, "URL-encoded form: " .. request.body,
        { ["Content-Type"] = "text/plain" }
end)

server:run()
```

The `/readme` route demonstrates the download response format, subject to the
current limitation above. Decode and validate form data on the server before
using it; the example displays the encoded body only.

Password-protected wireless links are encrypted; open wireless traffic is
readable. `wifi_http` responses are broadcast to clients on the requester's
router, so the exchange is not end-to-end private. Password masking only
hides input on the screen.

## Rift Network

The browser sends an `X-Rift-Web-Session` header only to `rift.local` so its
website can keep a separate sign-in. The session identifier persists in private
profile storage, and the server saves website sign-ins in `web-sessions.db` so
they survive server restarts. An address change may require signing in again.
Sign out on the home page to revoke that session. Clearing browser site data
rotates the identifier but does not revoke the server-side session. Server
administrators can revoke all website sessions by stopping the server and
removing both `web-sessions.db` and `web-sessions.db.bak`. These files contain
session identifiers and must be protected. The server stores up to 4096 website sessions; launcher app
sessions remain temporary. Sign in on the home page. The website provides
Jobs, Market, and Mail actions and the Casino wallet. Blackjack and Texas
Hold'em still require the Casino app. Service navigation separates the board,
forms, orders, and provider tools into smaller views. Select a job or product
to prefill its ID; select a message and use Read to open it. For a
multi-product Market order, enter matching comma-separated product IDs and
quantities. The server requires `rift-server-web.lua` beside `rift-server.lua`;
the server updater installs it.
