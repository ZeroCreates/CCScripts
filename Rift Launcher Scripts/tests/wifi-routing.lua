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
        unserializeJSON = function(contents)
            assert(contents:find('"ssid"', 1, true))
            return { ssid = "Custom", password = "password" }
        end,
    },
}, { __index = _G })
local setup, receive, send = assert(load(source:sub(1, finish - 1)
    .. "\nreturn setupServerWifi, networkReceive, networkSend", "@rift-routing", "t", env))()
assert(setup())
assert(configured[1] == "Custom" and configured[2] == "password")
local parse = env.textutils.unserializeJSON
env.textutils.unserializeJSON = function() return nil end
local connected, reason = setup()
assert(not connected and reason == "Wi-Fi settings are not valid JSON.")
env.textutils.unserializeJSON = parse

local function request(wan)
    incoming = {
        fromLan = "192.168.1.2", fromWan = wan, thread = string.rep("a", 64),
        message = { riftService = "rift_account_v1", riftSession = "test", type = "login" },
    }
    local id = assert(receive(1))
    assert(send(id, { type = "authenticated" }, "rift_account_v1"))
end
request("1.2.3.4")
assert(sent.wan == "1.2.3.4" and sent.lan == "192.168.1.2", "Local replies must be targeted")
request("5.6.7.8")
assert(sent.wan == "5.6.7.8" and sent.lan == "192.168.1.2",
    "Remote replies must use a targeted WAN and LAN address")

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
local telemetry = { energy = 42 }
local packets = {
    { fromWan = "5.6.7.8", fromLan = "192.168.1.2",
        message = { protocol = "zerofusion", type = "telemetry" } },
}
local powerEnv = setmetatable({
    wifiAvailable = true,
    REDNET_PROTOCOL = "zerofusion",
    buildTelemetry = function() return telemetry end,
    wifi = {
        receive = function()
            if #packets == 0 then error("done") end
            return table.remove(packets, 1)
        end,
        sendWAN = function(wan, lan, message)
            assert(wan == "5.6.7.8" and lan == "192.168.1.2" and message == telemetry)
            sent = true
            return true
        end,
    },
}, { __index = _G })
sent = false
local serve = assert(load(server:sub(first, last - 1) .. "\nreturn serveWifiTelemetry",
    "@power-routing", "t", powerEnv))()
local ok, err = pcall(serve)
assert(not ok and tostring(err):find("done", 1, true) and sent)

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
        wifi = {
            send = function(domain, message)
                assert(domain == "zerofusion.local" and message.type == "telemetry"
                    and message.protocol == "zerofusion")
                return true, string.rep("b", 64)
            end,
            receive = function(timeout)
                assert(timeout == 2)
                return { domain = "zerofusion.local", message = telemetry }
            end,
        },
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
