local function readSource(path)
    if fs then
        local file = assert(fs.open(path, "r"))
        local contents = file.readAll()
        file.close()
        return contents
    end
    local file = assert(io.open(path, "r"))
    local contents = file:read("*a")
    file:close()
    return contents
end

local source = readSource("Rift Launcher Scripts/apps/web-browser.lua")
local stored, calls, output = {}, {}, {}
local now, failWrite = 1000000, false
local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, entry in pairs(value) do result[key] = copy(entry) end
    return result
end
local loginPage = '<form method="post" action="/login"><input name="username">'
    .. '<input type="password" name="password"><button>Sign in</button></form>'
local function run(inputs)
    local index = 0
    local env = setmetatable({
        colors = { cyan = 1, white = 2, black = 3, lightGray = 4 },
        term = {
            isColor = function() return false end, getSize = function() return 51, 19 end,
            setBackgroundColor = function() end, setTextColor = function() end,
            clear = function() end, clearLine = function() end, setCursorPos = function() end,
            write = function(text) output[#output + 1] = text end,
        },
        write = function(text) output[#output + 1] = text end,
        print = function(text) output[#output + 1] = tostring(text) end,
        read = function(mask, _, _, default)
            index = index + 1
            local value = assert(inputs[index], "Unexpected input request")
            if value == "@username" then assert(default == "alice"); return default end
            if value == "@password" then assert(mask == "*" and default == "secret"); return default end
            if value == "@otheruser" then assert(default == ""); return "bob" end
            if value == "@otherpassword" then assert(mask == "*" and default == ""); return "wrong" end
            return value
        end,
        os = setmetatable({ getComputerID = function() return 7 end, epoch = function() return now end },
            { __index = os }),
        rift = { storage = {
            read = function(path)
                if stored[path] == nil then return nil, "Stored data was not found." end
                return copy(stored[path])
            end,
            write = function(path, value)
                if failWrite then return false, "disk full" end
                stored[path] = copy(value)
                return true
            end,
        } },
        wifi = { getIP = function() return "192.168.1.2" end },
        wifi_http = {
            get = function(host, path, options)
                calls[#calls + 1] = { method = "GET", host = host, path = path, headers = options.headers }
                local headers = { ["Content-Type"] = "text/html" }
                local body = "<p>Done</p>"
                if host == "site.local" and path == "/set" then
                    headers["Set-Cookie"] = {
                        "sid=abc; Path=/private; Max-Age=60; HttpOnly",
                        "strict=xyz; Path=/; SameSite=Strict",
                        "bad=1; Secure",
                        "other=1; Domain=evil.local",
                    }
                elseif host == "site.local" and path == "/dates" then
                    headers["Set-Cookie"] = "date=ok; Path=/; Expires=Thu, 01 Jan 1970 00:17:10 GMT"
                elseif host == "site.local" and path == "/delete" then
                    headers["Set-Cookie"] = "sid=; Path=/private; Max-Age=0"
                elseif host == "evil.local" and path == "/cross" then
                    body = '<form method="post" action="wifi://site.local/private/post">'
                        .. '<input type="hidden" name="x" value="1"><button>Send</button></form>'
                elseif host == "evil.local" and path == "/cross-login" then
                    body = '<form method="post" action="wifi://site.local/login">'
                        .. '<input name="username"><input type="password" name="password">'
                        .. '<button>Sign in</button></form>'
                elseif path == "/fail" then
                    body = loginPage:gsub('action="/login"', 'action="/fail"')
                elseif path == "/login" or path == "/other" then
                    body = loginPage
                end
                return { status = 200, ok = true, body = body, headers = headers }
            end,
            post = function(host, path, body, options)
                calls[#calls + 1] = { method = "POST", host = host, path = path,
                    body = body, headers = options.headers }
                if path == "/fail" then return { status = 401, ok = false, body = "Sign-in failed" } end
                return { status = 200, ok = true, body = "Done" }
            end,
        },
    }, { __index = _G })
    assert(load(source, "@web-browser.lua", "t", env))()
    assert(index == #inputs, "Unused browser input")
end

run({ "site.local/set", "site.local/login", "form 1", "alice", "secret", "y", "quit" })
local data = assert(stored["web-browser/site-data"])
assert(#data.cookies == 2 and #data.logins == 1)
assert(data.logins[1].username == "alice" and data.logins[1].password == "secret")
local session = data.session

calls = {}
run({ "rift.local", "site.local/private", "site.local/privateer", "evil.local/private",
    "site.local/private", "site.local/login", "form 1", "@username", "@password", "quit" })
assert(calls[1].headers["X-Rift-Web-Session"] == session, "Rift session must survive browser restarts")
assert(calls[2].headers.Cookie == "sid=abc", "Strict cookies must not cross site navigations")
assert(calls[3].headers.Cookie == "strict=xyz", "Cookie paths must respect directory boundaries")
assert(calls[4].headers.Cookie == nil, "Cookies must not leak to another host")
assert(calls[5].headers.Cookie == "sid=abc")
assert(calls[6].headers.Cookie == "strict=xyz")
assert(calls[7].body == "username=alice&password=secret",
    "Saved credentials must autofill without submitting automatically")

run({ "site.local/other", "form 1", "@otheruser", "@otherpassword", "n", "quit" })
assert(#stored["web-browser/site-data"].logins == 1, "Saved logins must be scoped to the form page")
local originalLoginPage = loginPage
loginPage = loginPage:gsub("<form ", '<form autocomplete="off" ', 1)
run({ "site.local/login", "form 1", "@otheruser", "@otherpassword", "quit" })
loginPage = originalLoginPage
assert(#stored["web-browser/site-data"].logins == 1, "Autocomplete off must prevent filling and saving")
run({ "site.local/fail", "form 1", "bob", "wrong", "quit" })
assert(#stored["web-browser/site-data"].logins == 1, "Failed HTTP responses must not offer to save logins")

calls = {}
run({ "evil.local/cross", "form 1", "quit" })
assert(calls[2].headers.Cookie == nil, "Cross-site forms must not carry cookies")
calls = {}
run({ "evil.local/cross-login", "form 1", "@otheruser", "@otherpassword", "quit" })
assert(calls[2].headers.Cookie == nil and #stored["web-browser/site-data"].logins == 1,
    "Cross-site login forms must not receive or save site credentials")
run({ "site.local/delete", "quit" })
assert(#stored["web-browser/site-data"].cookies == 1, "Max-Age=0 must remove the matching cookie")
run({ "site.local/set", "quit" })

calls = {}
run({ "site.local/dates", "site.local/private", "quit" })
assert(calls[2].headers.Cookie:find("date=ok", 1, true), "Expires cookies must be sent before expiry")
now = now + 31000
calls = {}
run({ "site.local/private", "quit" })
assert(not calls[1].headers.Cookie:find("date=ok", 1, true), "Expires cookies must expire")

now = now + 30000
calls = {}
run({ "site.local/private", "quit" })
assert(calls[1].headers.Cookie == "strict=xyz", "Expired cookies must not be sent")
assert(#stored["web-browser/site-data"].cookies == 1)

calls = {}
run({ "evil.local/login", "form 1", "@otheruser", "@otherpassword", "n", "quit" })
assert(#stored["web-browser/site-data"].logins == 1,
    "Declining a save must not overwrite another site's login")

run({ "clear site data", "quit" })
data = stored["web-browser/site-data"]
assert(#data.cookies == 0 and #data.logins == 0 and data.session ~= session)

failWrite = true
output = {}
run({ "site.local/set", "quit" })
assert(table.concat(output, "\n"):find("Could not save private site data: disk full", 1, true))
assert(#stored["web-browser/site-data"].cookies == 0, "Failed writes must not appear persisted")
output = {}
run({ "site.local/login", "form 1", "alice", "secret", "y", "back",
    "form 1", "alice", "secret", "y", "quit" })
local _, savePrompts = table.concat(output, "\n"):gsub("Save login for site%.local%?", "")
assert(savePrompts == 2 and #stored["web-browser/site-data"].logins == 0,
    "A failed login save must be reported and remain retryable")
failWrite = false
stored["web-browser/site-data"] = { version = 9 }
output = {}
run({ "site.local/set", "quit" })
assert(stored["web-browser/site-data"].version == 9, "Invalid stored data must not be overwritten")
assert(table.concat(output, "\n"):find("Private site data is invalid;", 1, true))
print("Wi-Fi browser private cache tests passed")
