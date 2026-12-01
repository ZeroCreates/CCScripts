# Rift Launcher app API

This reference describes the APIs exposed to **profile apps** by the launcher
in this development version. Install an app as a Lua file under
`/users/<username>/apps/` and launch it from Rift Launcher. System programs
run in a different environment and should not assume the profile-only APIs
below exist.

The global `rift` is also available as `require("rift")`. Call its functions
with dot syntax, for example `rift.ui.notice("Hello")`, not method syntax.
Check for optional APIs if your app must also run on older launcher versions or
outside the launcher.

## Profile environment

- `rift.version` is currently the string `"1"`; `rift.user()` returns the
  signed-in launcher profile name, which is not necessarily the Rift account
  username.
- `launcherTheme` is a table with `index`, `accent`, `highlight`, `accentHex`,
  and `highlightHex`. `accent` and `highlight` are ComputerCraft color values.
  `rift.ui.theme()` returns the current theme information.
- `rift.storage`, the global `storage`, and `require("storage")` refer to the
  same profile storage API.
- `wifi` and `wifi_http` are available when the Wi-Fi Router mod supplies them;
  `require("wifi_http")` reports an error if unavailable. The connection and
  receive queue are shared with the launcher and other programs. See the
  [Wi-Fi API reference](https://github.com/Zero-Creates-Devlopment/CC-Tweaked-Wifi/wiki/API-Reference).
- Profile `require` supports preloaded modules, `rift`, `storage`, `wifi_http`,
  and `cc.pretty`; it does not load arbitrary files as modules. `loadfile`,
  `dofile`, `io`, `debug`, and several other unrestricted APIs are unavailable.
  `shell.run` and `os.run` can run programs within the profile.
- `fs` is a virtualized ComputerCraft filesystem. `/` and `H://` refer to the
  active profile home in normal profile sessions. Relative paths start at the
  virtual working directory. `%desktop%`, `%documents%`, `%downloads%`, and
  `%audio%` expand to folders under `Files/`. For example,
  `fs.open("%documents%/notes.txt", "w")` writes to the profile's Documents
  folder. `fs.chooseSaveLocation()` lets the user choose home or an available
  permitted disk or hard drive, returning an alias such as `H://` or `D1://`,
  or `nil` on cancellation or denial.
- `peripheral.wrap`, `peripheral.find`, and `peripheral.call` request permission
  by peripheral type, except for modems. A denied `wrap` or `find` returns
  `nil`; a denied `call` raises an error. Permissions and drive aliases are
  subject to user choices and device availability.

Recovery mode and authorized cross-profile access have different filesystem
rules. Do not rely on physical paths or bypass the virtual filesystem.

## Local profile storage

Storage persists JSON-serializable values per launcher profile, not per app.
Use an app-specific path prefix to avoid collisions. Stored files are encrypted
with a local launcher key; this is not a substitute for protecting the computer
or the network.

Paths are relative names, 1-160 characters long, with slash-separated segments
containing only letters, digits, `_`, `-`, and `.`. Empty segments, `.` and
`..`, leading/trailing slashes, and backslashes are rejected.

| Function | Returns |
| --- | --- |
| `rift.storage.read(path)` | Value, or `nil, error` if missing or unreadable. |
| `rift.storage.write(path, value)` | `true`, or `false, error`; value must be JSON-serializable. Parent folders are created as needed. |
| `rift.storage.delete(path)` | `true`, or `false, error`, including when the file is absent. |
| `rift.storage.list([path])` | Array of immediate names; an absent directory returns `{}`. Invalid paths and non-directories return `nil, error`. |

```lua
local ok, err = rift.storage.write("example/preferences", { greeting = "Hello" })
if not ok then
    printError("Could not save preferences: " .. tostring(err))
    return
end
local preferences, readError = rift.storage.read("example/preferences")
if not preferences then
    printError("Could not read preferences: " .. tostring(readError))
    return
end
print(preferences.greeting)
```

## Settings and notifications

- `rift.settings.get(key, default)` returns a shared launcher setting, or the
  supplied default when absent.
- `rift.settings.set(key, value)` saves a shared setting and returns a boolean.
  Keys must be strings of at most 64 characters. Values must be strings,
  numbers, booleans, or `nil` to remove the key. Invalid arguments raise errors.
  Use an app-specific key prefix and avoid modifying launcher-owned settings.
- `rift.notify(text, options)` posts a notification and returns `true` if
  accepted, or `false` if muted or deduplicated. Options include `title`,
  `key`, and `priority` (`"low"`, `"normal"`, or `"high"`). A repeated key
  with identical text is skipped; changed text replaces the previous entry.
  Profile apps are automatically associated with their app name.
- `rift.notifications()` returns an array of the retained notification texts
  (at most 20).

Notification text is logged by the launcher; do not put secrets in it.

## Dialogs and theme

Dialogs draw on the current terminal and queue `term_resize` when finished so
the app can redraw. Use them from an interactive app, not as background input.

| Function | Behavior |
| --- | --- |
| `rift.ui.notice(message [, title])` | Shows a notice until a key or mouse click. |
| `rift.ui.confirm(message [, title])` | Returns `true` for Y/Enter, `false` for N/Escape. |
| `rift.ui.menu(title, items)` | Returns the selected 1-based index, or `nil` on Escape or an empty list. |
| `rift.ui.input(prompt [, options])` | Returns entered text. Options: `title`, `default`, and `hidden` for masked input. |
| `rift.ui.theme()` | Returns the current theme table. |

## Permissions

Permissions are associated with the launcher profile and capability, not a
specific app. A user can allow once for the current session, allow always,
deny once, or deny persistently. Background work cannot prompt and is denied
when no decision is available.

- `rift.permissions.has(capability)` returns whether a saved or session grant
  exists; it does not prompt.
- `rift.permissions.request(capability [, label])` prompts if necessary and
  returns a boolean. Peripheral capabilities use names such as
  `peripheral:speaker`.
- `rift.permissions.revoke(capability)` clears the stored decision and session
  grant.
- `rift.permissions.list()` returns saved decisions as sorted
  `{ capability = ..., allowed = boolean }` entries. Session-only grants are
  not included.

## In-memory cache

`rift.cache(ttl)` creates an independent cache with a positive lifetime in
seconds; invalid lifetimes raise an error. It is not persisted.

- `cache.get(key, loader)` returns a fresh cached value or invokes `loader()`
  and returns its `value, error`. `nil` values are not cached.
- `cache.invalidate(key)` removes one entry; `cache.clear()` removes all.
  Either prevents already-running loads from populating the cache.
- A shared Rift account change or logout invalidates cache entries, including
  in-flight loads.

```lua
local cache = rift.cache(60)
local value, err = cache.get("example", function()
    return rift.networkRequest("example_service_v1", { type = "list" })
end)
if not value then printError(tostring(err)) end
```

The example assumes the server implements `example_service_v1`; the launcher
does not provide that service.

## Rift server requests

`rift.networkRequest(service, message [, timeout])` sends a request table to
`rift.local` at `/rift` using Wi-Fi HTTP POST. The default timeout is five
seconds. It **mutates** `message` by setting `riftService` and `riftSession`.
It returns a response table, or `nil, error` for a connection failure, HTTP
failure, invalid/mismatched response, or server error response. Services and
their payloads must be implemented by the server; this helper is not a general
internet HTTP client.

`rift.networkSession` is the current launcher network-session identifier. It
helps match responses but is not a secret or authentication mechanism. HTTP
responses are broadcast to clients on the requester's router. Password-protected
wireless links are encrypted, but open wireless traffic is readable and the
HTTP exchange is not end-to-end private. Do not send sensitive data over
untrusted networks.

## Rift accounts

These APIs use the Rift account server, not the local launcher profile. Each
app's account client tracks its own authenticated user; the launcher also
tracks a shared session username. Network operations return errors when the
server or Wi-Fi is unavailable.

| Function | Returns |
| --- | --- |
| `rift.account.saved()` | Locally saved account username, or `nil`. |
| `rift.account.current()` | Username authenticated by this app's account client, or `nil`. |
| `rift.account.sessionUser()` | Shared launcher session username, or `nil`. |
| `rift.account.login(username, password)` | `true, username` or `false, error`. |
| `rift.account.register(username, password)` | `true, username` or `false, error`. |
| `rift.account.auto()` | Attempts login with saved credentials; `true, username` or `false, error`. |
| `rift.account.signIn([options])` | Tries saved credentials, then displays sign-in/registration UI; returns username or `nil` on cancellation. Options include `app` and `reason`. |
| `rift.account.logout()` | Clears local session state and saved password even if the server request fails; returns `true` or `false, error`. |
| `rift.account.lookup(identifier)` | Signed-in lookup returning `{ username, uuid }`, or `nil, error`. |
| `rift.account.get(key, subkey [, default])` | Signed-in server data value, supplied default if absent, or `nil, error`. |
| `rift.account.set(key, subkey, value)` | Saves server data; `true` or `false, error`. `nil` removes the value. |

Successful authentication attempts to save the username and password in local
profile storage for automatic login. `signIn` masks passwords on screen but
does not secure Wi-Fi traffic. The server requires data keys and subkeys to be
1-64 characters without colons or control characters; `system` is reserved,
with read-only `username` and `uuid` subkeys. Server-side limits also apply to
the amount and shape of account data.

## Background services

Services run headlessly alongside the foreground app and stop on profile
sign-out. They cannot receive raw keyboard or mouse input and cannot prompt
for an unstored permission in the background. Background services are disabled
in recovery mode. Handle errors from these calls instead of assuming a service
started.

Service names use letters, digits, `_`, `.`, and `-`, with a maximum length of
32. Invalid names or argument types can raise errors.

### Functions registered by an app

- `rift.service.spawn(name, fn [, options])` requests permission and starts
  `fn` as a headless service. Returns `true` or `false, error`. The optional
  `options.displayName` is shown to the user.
- `rift.service.persistInit(name, fn [, options])` registers an endpoint but
  does not start it during a normal app run. Call
  `rift.service.spawn(name [, options])` to start the registered function.
  With permission, the launcher reopens the app hidden after a later sign-in
  to restore the service. Put `persistInit` near the top: the hidden restore
  run is discarded at that call and code following it does not run.
- `rift.service.stop(name)` stops a running service; `rift.service.forget(name)`
  removes its persistent restore record but does not stop it. Both return a
  boolean; `stop` also returns an error if it was not running.

### Installed service programs

- `rift.service.install(name, path [, options])` registers an existing program
  in the profile. Options: `displayName`, `description`, `startType`
  (`"automatic"`, `"manual"` by default, or `"disabled"`), and `recovery`
  (`"restart"` or `"none"`). Returns a boolean and sometimes an error.
- `rift.service.start(name)`, `stop(name)`, `restart(name)`, and
  `uninstall(name)` manage installed services. `start` and `restart` operate on
  installed entries; they are not substitutes for `spawn`.
- `rift.service.setStartType(name, startType)` updates an installed entry;
  disabling it also stops it.
- `rift.service.status(name)` returns `"Running"`, `"Stopped"`,
  `"Failed: reason"`, or `nil` for an unknown service.
- `rift.service.list()` returns installed entries with `name`, `displayName`,
  `description`, `path`, `startType`, `recovery`, and `status`. Spawned-only
  services are not listed as installed entries.

Installed services configured with restart recovery are retried after failure
with increasing delays, up to five failures. Automatic entries start when the
profile session starts.

```lua
local ok, err = rift.service.spawn("example-ticker", function()
    while true do
        sleep(60)
        rift.notify("Example tick", { key = "example-ticker", priority = "low" })
    end
end, { displayName = "Example ticker" })
if not ok then printError("Could not start service: " .. tostring(err)) end
```

## Related documentation

For authoring sites consumed by the launcher browser, see the
[Wi-Fi browser website API](apps/web-browser-api.md).
