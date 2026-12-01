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

local source = readSource("Rift Launcher Scripts/server/web-search.lua")
local startup = assert(source:find("local domain = (...) or", 1, true))
local files, serialized, sequence, failWrite = {}, {}, 0, false
local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, entry in pairs(value) do result[key] = copy(entry) end
    return result
end
local fakeFs = {
    exists = function(path) return files[path] ~= nil end,
    open = function(path, mode)
        if mode == "w" then
            if failWrite then return nil, "disk full" end
            local contents
            return { write = function(value) contents = value end, close = function() files[path] = contents end }
        end
        if not files[path] then return nil, "missing" end
        return { readAll = function() return files[path] end, close = function() end }
    end,
    delete = function(path) files[path] = nil end,
    move = function(from, to)
        assert(files[from] ~= nil and files[to] == nil)
        files[to], files[from] = files[from], nil
    end,
}
local env = setmetatable({
    fs = fakeFs, printError = function() end,
    os = { clock = function() return 0 end },
    textutils = {
        serialize = function(value)
            sequence = sequence + 1
            local key = tostring(sequence)
            serialized[key] = copy(value)
            return key
        end,
        unserialize = function(value) return copy(serialized[value]) end,
    },
}, { __index = _G })
local createDirectory, createWebsite = assert(load(source:sub(1, startup - 1)
    .. "\nreturn createDirectory, createSearchWebsite", "@web-search", "t", env))()
local function start()
    local routes = {}
    createWebsite(createDirectory())({
        get = function(_, path, handler) routes["GET " .. path] = handler end,
        post = function(_, path, handler) routes["POST " .. path] = handler end,
    })
    return routes
end
local routes = start()
local function call(method, path, body)
    local base, query = path:match("^([^?]*)%??(.*)$")
    return assert(routes[method .. " " .. base])({
        rawQuery = query, body = body, fromWan = "1.2.3.4", fromLan = "192.168.1.2",
    })
end
local token = "example-secret-token"
local path = "/manage?address=demo.local%2F"
local code, html = call("GET", path)
assert(code == 200 and html:find("Add website", 1, true))
code, html = call("POST", path,
    "action=save&address=demo.local%2F&title=Demo&description=Nice+site&token=" .. token)
assert(code == 200 and html:find("Website added.", 1, true) and not html:find(token, 1, true))
assert(files["web-directory.db"])
code, html = call("GET", "/?q=nice")
assert(code == 200 and html:find("Demo", 1, true) and html:find("wifi://demo.local/", 1, true)
    and not html:find(token, 1, true))
assert(not select(2, call("GET", "/?q=unmatched")):find("Demo", 1, true))
routes = start()
assert(select(2, call("GET", "/?q=demo")):find("Nice site", 1, true), "Listings must survive restart")
code, html = call("POST", path,
    "action=save&address=demo.local%2F&title=Hacked&description=x&token=incorrect-token-123")
assert(code == 400 and html:find("Address or token is incorrect.", 1, true))
assert(not select(2, call("GET", "/")):find("Hacked", 1, true))
assert(call("POST", path, "action=remove&address=demo.local%2F&token=incorrect-token-123") == 400)
assert(call("POST", path,
    "action=save&address=other.local%2F&title=Other&description=x&token=" .. token) == 400)
failWrite = true
assert(call("POST", path,
    "action=save&address=demo.local%2F&title=Broken&description=x&token=" .. token) == 400)
failWrite = false
assert(not select(2, call("GET", "/")):find("Broken", 1, true), "Failed writes must roll back")
code, html = call("POST", path,
    "action=save&address=demo.local%2F&title=%3CUpdated%3E&description=New&token=" .. token)
assert(code == 200 and html:find("Website updated.", 1, true))
assert(select(2, call("GET", "/")):find("&lt;Updated&gt;", 1, true))
assert(call("POST", path, "action=remove&address=demo.local%2F&token=" .. token) == 200)
routes = start()
assert(not select(2, call("GET", "/")):find("Updated", 1, true), "Deletion must survive restart")
assert(call("GET", "/manage?address=https%3A%2F%2Fexample.com") == 400)
assert(call("POST", path, "action=save&action=save") == 400)

for index = 1, 12 do
    local address = "site" .. index .. ".local%2F"
    assert(call("POST", "/manage?address=" .. address,
        "action=save&address=" .. address .. "&title=Site" .. index
            .. "&description=Directory&token=" .. token) == 200)
end
html = select(2, call("GET", "/?q=Directory"))
assert(html:find("12 results", 1, true) and html:find("Next", 1, true))
html = select(2, call("GET", "/?q=Directory&page=2"))
assert(html:find("Previous", 1, true) and not html:find("Next", 1, true))

local browserSource = readSource("Rift Launcher Scripts/apps/web-browser.lua")
local stored, posts = {}, {}
local function runBrowser(inputs)
    local index = 0
    local browserEnv = setmetatable({
        colors = { cyan = 1, white = 2, black = 3, lightGray = 4 },
        term = {
            isColor = function() return false end, getSize = function() return 51, 19 end,
            setBackgroundColor = function() end, setTextColor = function() end,
            clear = function() end, clearLine = function() end, setCursorPos = function() end,
            write = function() end,
        },
        write = function() end, print = function() end,
        read = function(mask, _, _, default)
            index = index + 1
            local value = assert(inputs[index], "Unexpected browser input")
            if value == "@address" then assert(default == "owner.local/"); return default end
            if value == "@token" then assert(mask == "*" and default == token); return default end
            return value
        end,
        os = setmetatable({ getComputerID = function() return 7 end, epoch = function() return 1000 end },
            { __index = os }),
        rift = { storage = {
            read = function(key)
                if not stored[key] then return nil, "Stored data was not found." end
                return copy(stored[key])
            end,
            write = function(key, value) stored[key] = copy(value); return true end,
        } },
        wifi = { getIP = function() return "192.168.1.2" end },
        wifi_http = {
            get = function(host, url)
                assert(host == "search.local")
                local status, body, headers = call("GET", url)
                return { status = status, ok = status >= 200 and status < 300, body = body, headers = headers }
            end,
            post = function(host, url, body)
                assert(host == "search.local")
                posts[#posts + 1] = body
                local status, response, headers = call("POST", url, body)
                return { status = status, ok = status >= 200 and status < 300, body = response, headers = headers }
            end,
        },
    }, { __index = _G })
    assert(load(browserSource, "@web-browser.lua", "t", browserEnv))()
    assert(index == #inputs, "Unused browser input")
end
runBrowser({ "search.local/manage?address=owner.local%2F", "form 1", "owner.local/",
    "Owner", "My site", token, "y", "quit" })
local login = assert(stored["web-browser/site-data"].logins[1])
assert(login.username == "owner.local/" and login.password == token)
routes = start()
runBrowser({ "search.local/manage?address=owner.local%2F", "form 1", "@address",
    "Owner updated", "My site", "@token", "1", "quit" })
assert(posts[#posts]:find("token=" .. token, 1, true), "Saved token must autofill after restart")
assert(select(2, call("GET", "/")):find("Owner updated", 1, true))
runBrowser({ "search.local/manage?address=owner.local%2F", "form 1", "@address",
    "Owner updated", "My site", "@token", "2", "quit" })
assert(not select(2, call("GET", "/")):find("Owner updated", 1, true),
    "The saved token must also work when removing a listing")

local first = assert(browserSource:find("local function decodeEntities", 1, true))
local last = assert(browserSource:find("local current, body, links", first, true))
for _, rich in ipairs({ true, false }) do
    local renderEnv = setmetatable({
        rich = rich, colors = { white = 1, cyan = 2, lightGray = 3, yellow = 4 },
    }, { __index = _G })
    local render, layout = assert(load(browserSource:sub(first, last - 1)
        .. "\nreturn renderBody, layout", "@browser-render", "t", renderEnv))()
    for _, url in ipairs({ "/", "/list", "/manage?address=site1.local%2F" }) do
        local _, page = call("GET", url)
        local body, _, forms, _, styles = render(page, "text/html")
        for _, form in ipairs(forms) do assert(not form.error, tostring(form.error)) end
        for _, width in ipairs({ 25, 50 }) do
            for _, line in ipairs(layout(body, forms, width, styles)) do
                assert(#line <= width, "Search pages must fit the terminal")
            end
        end
    end
end

routes = start()
for _ = 1, 30 do
    assert(call("POST", path, "action=remove&address=demo.local%2F&token=incorrect-token-123") == 400)
end
assert(call("POST", path, "action=remove&address=demo.local%2F&token=incorrect-token-123") == 429)

files["web-directory.db.bak"] = files["web-directory.db"]
files["web-directory.db"] = nil
start()
assert(files["web-directory.db"] and not files["web-directory.db.bak"], "Interrupted writes must recover")
files["web-directory.db.bak"] = files["web-directory.db"]
files["web-directory.db"] = "corrupt"
local ok, err = pcall(start)
assert(not ok and tostring(err):find("Saved website directory is invalid", 1, true))
assert(files["web-directory.db"] == "corrupt")

files["web-directory.db"] = files["web-directory.db.bak"]
files["web-directory.db.bak"] = nil
local startupRoutes, registered, responded, received = {}, nil, false, false
local wifi = {
    getStatus = function() return { connected = false } end,
    connect = function(ssid, password) assert(ssid == "Rift" and password == ""); return true end,
    registerDomain = function(domain) registered = domain; return true end,
    receive = function()
        if received then error("stop server") end
        received = true
        return { message = "request" }
    end,
}
env.require = function(name)
    if name == "wifi" then return wifi end
    assert(name == "wifi_http")
    return { server = function() return {
        get = function(_, route, handler) startupRoutes["GET " .. route] = handler end,
        post = function(_, route, handler) startupRoutes["POST " .. route] = handler end,
        respond = function(_, packet) assert(packet.message == "request"); responded = true; return true end,
    } end }
end
env.peripheral = { find = function() return nil end }
env.print = function() end
ok, err = pcall(assert(load(source, "@web-search-server", "t", env)), "find.local")
assert(not ok and tostring(err):find("stop server", 1, true))
assert(registered == "find.local" and responded and startupRoutes["GET /"]
    and startupRoutes["POST /manage"], "Standalone server must register and serve its routes")

local calls = {}
fakeFs.isDir = function() return false end
files["/rift/network.json"] = "router-config"
serialized["router-config"] = { ssid = "Workshop", password = "network-password" }
wifi.getStatus = function() return { connected = true } end
wifi.configureWifi = function(ssid, password)
    calls[#calls + 1] = "configure"
    assert(ssid == "Workshop" and password == "network-password")
    return true
end
wifi.connect = function(ssid, password)
    calls[#calls + 1] = "connect"
    assert(ssid == "Workshop" and password == "network-password")
    return true
end
wifi.run = function() end
env.peripheral.find = function(kind) assert(kind == "wifi_router"); return {} end
env.parallel = { waitForAny = function(serve, bridge) assert(bridge == wifi.run); serve() end }
received = false
ok, err = pcall(assert(load(source, "@web-search-server", "t", env)), "find.local")
assert(not ok and tostring(err):find("stop server", 1, true))
assert(table.concat(calls, ",") == "configure,connect", "Attached router must be configured and reconnected")

calls = {}
wifi.configureWifi = function() calls[#calls + 1] = "configure"; return false, "bad credentials" end
ok, err = pcall(assert(load(source, "@web-search-server", "t", env)), "find.local")
assert(not ok and tostring(err):find("Could not configure the Wi-Fi router: bad credentials", 1, true))
assert(table.concat(calls, ",") == "configure", "Configuration failure must prevent connecting")

files["/rift/network.json"] = nil
local prompts = 0
env.write = function() end
env.read = function(mask)
    prompts = prompts + 1
    if prompts == 1 then assert(mask == nil); return "" end
    assert(mask == "*"); return "new-password"
end
wifi.configureWifi = function(ssid, password)
    calls[#calls + 1] = "configure"
    assert(ssid == "Rift" and password == "new-password")
    return true
end
wifi.connect = function(ssid, password)
    calls[#calls + 1] = "connect"
    assert(ssid == "Rift" and password == "new-password")
    return true
end
calls, received = {}, false
ok, err = pcall(assert(load(source, "@web-search-server", "t", env)), "find.local")
assert(not ok and tostring(err):find("stop server", 1, true))
assert(prompts == 2 and table.concat(calls, ",") == "configure,connect")
assert(not files["/rift/network.json"], "Prompted credentials must not be written to disk")

env.peripheral.find = function() return nil end
wifi.connect = function() error("Already-connected wireless clients must not reconnect") end
wifi.configureWifi = function() error("Wireless clients must not configure the router") end
received = false
ok, err = pcall(assert(load(source, "@web-search-server", "t", env)), "find.local")
assert(not ok and tostring(err):find("stop server", 1, true))
print("Standalone web search tests passed")
