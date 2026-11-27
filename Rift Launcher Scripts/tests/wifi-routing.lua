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

local source = readSource("Rift Launcher Scripts/server/rift-server.lua")
local finish = assert(source:find("local function openModems()", 1, true))
local incoming, sent, configured
local router = {
    configureWifi = function(ssid, password)
        configured = { ssid, password }
        return true
    end,
    connect = function(ssid, password)
        assert(ssid == "Custom" and password == "password")
        return true
    end,
    registerDomain = function(domain)
        assert(domain == "rift.local")
        return true
    end,
    getIP = function() return "192.168.1.1" end,
    getWanIP = function() return "1.2.3.4" end,
    receive = function() return incoming end,
    send = function(recipient, message)
        sent = { recipient = recipient, message = message }
        return true
    end,
    sendWAN = function(wan, lan, message)
        sent = { wan = wan, lan = lan, message = message }
        return true
    end,
}
local env = setmetatable({
    require = function(name) assert(name == "wifi"); return router end,
    os = { date = function() return "time" end, epoch = function() return 0 end },
    peripheral = { find = function() return {} end },
    fs = {
        exists = function() return true end,
        isDir = function() return false end,
        open = function()
            return { readAll = function() return '{"ssid":"Custom","password":"password"}' end,
                close = function() end }
        end,
    },
    textutils = {
        unserialize = function(contents)
            assert(contents:find('"ssid"', 1, true))
            return { ssid = "Custom", password = "password" }
        end,
    },
}, { __index = _G })
local setup, receive, send, routes = assert(load(source:sub(1, finish - 1)
    .. "\nreturn setupServerWifi, networkReceive, networkSend, senderRoutes", "@rift-routing", "t", env))()
assert(setup())
assert(configured[1] == "Custom" and configured[2] == "password")
local parse = env.textutils.unserialize
env.textutils.unserialize = function() return nil end
local connected, reason = setup()
assert(not connected and reason == "Wi-Fi settings are not valid JSON.")
env.textutils.unserialize = parse

local function request(wan)
    incoming = {
        fromLan = "192.168.1.2", fromWan = wan, thread = string.rep("a", 64),
        body = { riftService = "rift_account_v1", riftSession = "test", type = "login" },
    }
    local id = assert(receive(incoming))
    assert(send(id, { type = "authenticated" }, "rift_account_v1"))
    return id
end
assert(request("1.2.3.4") == "192.168.1.2/test")
assert(request("5.6.7.8") == "5.6.7.8/192.168.1.2/test")
local dispatchStart = assert(source:find("local function handleHttpRequest(request)", 1, true))
local dispatchEnd = assert(source:find("local function serveRequests()", dispatchStart, true))
local dispatchEnv = setmetatable({
    networkReceive = receive, networkSend = send, senderRoutes = routes,
    ACCOUNT_PROTOCOL = "rift_account_v1", PROTOCOL = "rift_jobs_v1",
    MARKET_PROTOCOL = "order_system_v1", MAIL_PROTOCOL = "rift_mail_v1",
    CASINO_PROTOCOL = "rift_casino_wallet_v1", sessions = {},
    requestLimits = {}, requestsByService = { login = 0, jobs = 0, market = 0, mail = 0, casino = 0 },
    rateLimited = function() return false end, recordRate = function() return true end,
    handleAccountRequest = function(id, message, protocol)
        send(id, { type = "authenticated", username = message.username }, protocol)
    end,
    logEvent = function() end, logValue = tostring,
}, { __index = _G })
local dispatch = assert(load(source:sub(dispatchStart, dispatchEnd - 1) .. "\nreturn handleHttpRequest",
    "@rift-http", "t", dispatchEnv))()
local status, response = dispatch({
    fromWan = "5.6.7.8", fromLan = "192.168.1.2",
    body = { riftService = "rift_account_v1", riftSession = "test", type = "login", username = "alice" },
})
assert(status == 200 and response.type == "authenticated" and response.username == "alice"
    and response.riftService == "rift_account_v1" and response.riftSession == "test")
assert(routes["5.6.7.8/192.168.1.2/test"] == nil)
assert(dispatch({ body = {} }) == 400)
dispatchEnv.handleAccountRequest = function() error("service error") end
assert(dispatch({
    fromWan = "5.6.7.8", fromLan = "192.168.1.2",
    body = { riftService = "rift_account_v1", riftSession = "test" },
}) == 500)
assert(routes["5.6.7.8/192.168.1.2/test"] == nil)

local server = readSource("Power/Server.lua")
local configStart = assert(server:find('local CONFIG_PATH = "/zerofusion-server.cfg"', 1, true))
local configEnd = assert(server:find("local function peripheralTypes", configStart, true))
local configEnv = setmetatable({
    fs = { exists = function() return false end },
    require = function() error("module missing") end,
    read = function() error("Rednet-only servers should not prompt for Wi-Fi") end,
}, { __index = _G })
local loadConfig = assert(load(server:sub(configStart, configEnd - 1) .. "\nreturn hasWifi",
    "@power-config", "t", configEnv))
assert(not loadConfig(), "Rednet-only server must not require Wi-Fi configuration")
local first = assert(server:find("local function serveWifiTelemetry()", 1, true))
local last = assert(server:find('\nprint("Loading Visual And Background Processes")', first, true))
local telemetry = {
    energy = 42, cap = 100, percent = 42,
    netenergy = 60, netcap = 200, netpercent = 30,
    plasmaTemp = 200, DeuteriumAmt = 123, TritiumAmt = 456,
    SleepMode = false, OverclockMode = false, AlertMode = false,
}
local packets = { { message = { type = "http_request" } } }
local powerRoutes = {}
local powerEnv = setmetatable({
    wifiAvailable = true,
    REDNET_PROTOCOL = "zerofusion",
    buildTelemetry = function() return telemetry end,
    prettyEnergy = function(value) return tostring(value) .. " FE" end,
    prettyTemp = function(value) return tostring(value) .. " K" end,
    wifi = {
        receive = function()
            if #packets == 0 then error("done") end
            return table.remove(packets, 1)
        end,
    },
    require = function(name)
        assert(name == "wifi_http")
        return { server = function()
            return {
                get = function(_, path, fn) powerRoutes[path] = fn end,
                respond = function(_, packet)
                    assert(packet.message.type == "http_request")
                    local status, body = powerRoutes["/telemetry"]()
                    assert(status == 200 and body == telemetry)
                    sent = true
                    return true
                end,
            }
        end }
    end,
}, { __index = _G })
sent = false
local serve = assert(load(server:sub(first, last - 1) .. "\nreturn serveWifiTelemetry",
    "@power-routing", "t", powerEnv))()
local ok, err = pcall(serve)
assert(not ok and tostring(err):find("done", 1, true) and sent)
local statusCode, page, headers = assert(powerRoutes["/"])()
assert(statusCode == 200 and headers["Content-Type"] == "text/html")
for _, text in ipairs({
    "ZeroFusion", "Alert: Normal", "Reactor mode: Normal", "42.00%", "42 FE / 100 FE",
    "30.00%", "60 FE / 200 FE", "200 K", "123 mB", "456 mB", 'href="/"',
}) do
    assert(page:find(text, 1, true), "Power page is missing " .. text)
end
telemetry.AlertMode, telemetry.SleepMode = true, true
telemetry.energy, telemetry.percent = 20, 20
local _, updatedPage = powerRoutes["/"]()
assert(updatedPage:find("Alert: ACTIVE", 1, true)
    and updatedPage:find("Reactor mode: Sleep", 1, true)
    and updatedPage:find("20.00%", 1, true), "Power page must use a fresh snapshot")
telemetry.SleepMode, telemetry.OverclockMode = false, true
assert(select(2, powerRoutes["/"]()):find("Reactor mode: Overclock", 1, true))

local browserSource = readSource("Rift Launcher Scripts/apps/web-browser.lua")
local browserInput, browserOutput, browserCalls = { "zerofusion.local", "reload", "quit" }, {}, 0
local browserEnv = setmetatable({
    colors = { cyan = 1, white = 2, black = 3, lightGray = 4 },
    term = {
        isColor = function() return true end,
        getSize = function() return 51, 19 end,
        setBackgroundColor = function() end,
        setTextColor = function() end,
        clear = function() end,
        clearLine = function() end,
        setCursorPos = function() end,
        write = function(text) browserOutput[#browserOutput + 1] = text end,
    },
    write = function() end,
    read = function() return assert(table.remove(browserInput, 1)) end,
    wifi = { getIP = function() return "192.168.1.2" end },
    wifi_http = { get = function(host, path)
        assert(host == "zerofusion.local" and path == "/")
        browserCalls = browserCalls + 1
        if browserCalls == 2 then telemetry.energy, telemetry.percent = 10, 10 end
        local code, body, responseHeaders = powerRoutes["/"]()
        return { status = code, ok = true, body = body, headers = responseHeaders }
    end },
}, { __index = _G })
assert(load(browserSource, "@web-browser.lua", "t", browserEnv))()
local shown = table.concat(browserOutput, "\n")
assert(browserCalls == 2 and shown:find("20.00%", 1, true) and shown:find("10.00%", 1, true))

for _, path in ipairs({ "Power/Terminal.lua", "Power/InStore.lua" }) do
    local client = readSource(path)
    local initEnd = path:find("Terminal", 1, true) and "local energy = 0"
        or 'local monitor = peripheral.find("monitor")'
    local initEnv = setmetatable({
        peripheral = { find = function() return nil end },
        require = function() error("module missing") end,
        fs = { exists = function() error("Wi-Fi configuration should not be read") end },
        read = function() error("Rednet-only clients should not prompt for Wi-Fi") end,
    }, { __index = _G })
    local init = assert(load(client:sub(1, assert(client:find(initEnd, 1, true)) - 1),
        "@power-init", "t", initEnv))
    assert(pcall(init), path .. " must start without the Wi-Fi module")
    first = assert(client:find("local function receiveWifiData()", 1, true))
    last = assert(client:find("\nlocal function ", first + 1, true))
    local received
    local clientEnv = setmetatable({
        WIFI_DOMAIN = "zerofusion.local", REDNET_PROTOCOL = "zerofusion",
        wifi = {},
        require = function(name)
            assert(name == "wifi_http")
            return { get = function(domain, path, options)
                assert(domain == "zerofusion.local" and path == "/telemetry" and options.timeout == 2)
                return { ok = true, status = 200, body = telemetry }
            end }
        end,
        applyTelemetry = function(message) received = message; return true end,
        updateConnected = function() end,
        sleep = function() error("done") end,
    }, { __index = _G })
    local run = assert(load(client:sub(first, last - 1) .. "\nreturn receiveWifiData",
        "@power-client", "t", clientEnv))()
    ok, err = pcall(run)
    assert(not ok and tostring(err):find("done", 1, true) and received == telemetry, path)
end
print("Wi-Fi routing tests passed")
