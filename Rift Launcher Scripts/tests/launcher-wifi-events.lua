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
local source = ""
for _, name in ipairs({ "network.lua", "tasks.lua", "system.lua", "apps.lua", "boot.lua" }) do
    source = source .. readSource("Rift Launcher Scripts/launcher/" .. name)
end
assert(load(source, "@launcher.lua", "t"))

local start = assert(source:find("local sessionMenuAllowed = false", 1, true))
local finish = assert(source:find("local apps = {}", start, true))
local eventCode = source:sub(start, finish - 1)
local realRaw = function(filter) return coroutine.yield(filter) end
local environment = setmetatable({
    os = { pullEventRaw = realRaw },
    keys = { leftAlt = 1, rightAlt = 2 },
    textutils = {},
}, { __index = _G })
local routing, setAppChain
local menus = 0
local launcher = coroutine.create(function()
    local code = [[
        local nativeOs = os
        local nativePullEventRaw = os.pullEventRaw
        local launcherThread = coroutine.running()
    ]] .. eventCode .. [[
        return function(menu)
            sessionMenuAllowed = true
            showSessionMenu = menu
        end, function(value) inAppChain = value end
    ]]
    routing, setAppChain = assert(load(code, "@launcher-events", "t", environment))()
    routing(function()
        menus = menus + 1
        local event, value = environment.os.pullEvent("rednet_message")
        assert(event == "rednet_message" and value == "router reply")
        return "exit"
    end)
    assert(environment.os.pullEventRaw() == "menu_closed")
end)
local ok, filter = coroutine.resume(launcher)
assert(ok and filter == nil, filter)

local scheduler = coroutine.create(function()
    assert(environment.os.pullEventRaw() == "terminate")
end)
assert(coroutine.resume(scheduler))
assert(coroutine.resume(scheduler, "terminate"))
assert(coroutine.status(scheduler) == "dead" and menus == 0,
    "The host scheduler must not open the launcher session menu")

local daemon = coroutine.create(function()
    assert(environment.os.pullEventRaw() == "terminate")
    assert(environment.os.pullEventRaw() == "modem_message")
end)
assert(coroutine.resume(daemon))
assert(coroutine.resume(daemon, "terminate"))
assert(coroutine.status(daemon) == "suspended" and menus == 0,
    "The rednet daemon must not open the launcher session menu")

ok, filter = coroutine.resume(launcher, "terminate")
assert(ok and filter == "rednet_message" and menus == 1, filter)
assert(coroutine.resume(daemon, "modem_message"))
assert(coroutine.status(daemon) == "dead")
assert(coroutine.resume(launcher, "rednet_message", "router reply"))
assert(coroutine.status(launcher) == "dead",
    "The session menu must receive a reply while the rednet daemon runs")

local app = coroutine.create(function()
    assert(environment.os.pullEventRaw() == "menu_closed")
end)
setAppChain(true)
assert(coroutine.resume(app))
ok, filter = coroutine.resume(app, "terminate")
assert(ok and filter == "rednet_message" and menus == 2, filter)
assert(coroutine.resume(app, "rednet_message", "router reply"))
setAppChain(false)
assert(coroutine.status(app) == "dead", "Managed apps must still open the session menu")

local stateStart = assert(source:find("local riftWifiState = {", 1, true))
local stateEnd = assert(source:find("riftWifiState.disconnect = function()", stateStart, true))
local address
local wifi = { getIP = function() return address end }
local httpApi = {
    get = function(host, path)
        assert(host == "site.local" and path == "/")
        return { status = 200, ok = true, body = "Connected" }
    end,
}
local stateEnv = setmetatable({
    os = { getComputerID = function() return 1 end, epoch = function() return 1 end },
    wifi_http = false,
    nativeRequire = function(name)
        if name == "wifi" then return wifi end
        if name == "wifi_http" then return httpApi end
        error("Unknown module: " .. name)
    end,
}, { __index = _G })
local state = assert(load(source:sub(stateStart, stateEnd - 1) ..
    "\nreturn riftWifiState", "@launcher-wifi", "t", stateEnv))()
assert(not state.isConnected())
address = ""
assert(not state.isConnected(), "An empty router IP means disconnected")
address = "192.168.1.100"
assert(state.isConnected())

local systemStart = assert(source:find("local function createSystemEnvironment()", 1, true))
local systemEnd = assert(source:find("\nlocal function readPassword()", systemStart, true))
local systemEnv = setmetatable({
    riftWifiState = state, getThemeInfo = function() return {} end,
}, { __index = _G })
local createSystem = assert(load(source:sub(systemStart, systemEnd - 1) ..
    "\nreturn createSystemEnvironment", "@system-environment", "t", systemEnv))()
local system = createSystem()
assert(system.wifi == wifi and system.wifi_http == httpApi)

local appStart = assert(source:find("        environment.peripheral = riftModules.peripheral()", 1, true))
local appEnd = assert(source:find("        environment.loadfile = nil", appStart, true))
local appEnv = setmetatable({
    riftWifiState = state,
    riftModules = { peripheral = function() return {} end },
    sandboxRift = {}, storageModule = {}, nativeRequire = stateEnv.nativeRequire,
}, { __index = _G })
local createProfile = assert(load([[
    local environment = {}
    local packageState = { loaded = {}, preload = {} }
]] .. source:sub(appStart, appEnd - 1) .. "\nreturn environment",
    "@profile-environment", "t", appEnv))
local profile = createProfile()
assert(profile.wifi == wifi and profile.wifi_http == httpApi)
assert(profile.require("wifi_http") == httpApi and profile.package.loaded.wifi_http == httpApi)
assert(not pcall(profile.require, "io"), "Unrelated modules must remain restricted")

local browserOutput, browserInputs = {}, { "site.local", "quit" }
profile.colors = { cyan = 1, white = 2, black = 3, lightGray = 4 }
profile.term = {
    isColor = function() return true end,
    getSize = function() return 51, 19 end,
    setBackgroundColor = function() end,
    setTextColor = function() end,
    clear = function() end,
    clearLine = function() end,
    setCursorPos = function() end,
    write = function(text) browserOutput[#browserOutput + 1] = text end,
}
profile.write = function() end
profile.read = function() return assert(table.remove(browserInputs, 1)) end
setmetatable(profile, { __index = _G })
local browserSource = readSource("Rift Launcher Scripts/apps/web-browser.lua")
assert(load(browserSource, "@web-browser.lua", "t", profile))()
assert(table.concat(browserOutput, "\n"):find("Connected", 1, true))

state.httpApi = nil
stateEnv.wifi_http = httpApi
stateEnv.nativeRequire = function() error("module unavailable") end
assert(state.httpModule() == httpApi, "The global Wi-Fi HTTP API must work without require")
assert(createSystem().wifi_http == httpApi and createProfile().require("wifi_http") == httpApi)
state.httpApi = nil
stateEnv.wifi_http = false
assert(createSystem().wifi_http == nil, "System apps must not see an unavailable API")
local missing = createProfile()
assert(missing.wifi_http == nil, "A missing Wi-Fi HTTP module must not appear in the app")
local loaded, loadError = pcall(missing.require, "wifi_http")
assert(not loaded and tostring(loadError):find("wifi_http module is not available", 1, true))

for _, name in ipairs({ "jobs", "email-client", "market-client", "market-provider", "casino" }) do
    local appSource = readSource("Rift Launcher Scripts/apps/" .. name .. ".lua")
    assert(load(appSource, "@" .. name .. ".lua", "t"))
    local appStart = assert(appSource:find("local function openModems()", 1, true))
    local appEnd = assert(appSource:find("\nlocal function ", appStart + 1, true))
    local appEnv = setmetatable({
        wifi = wifi,
        peripheral = { getNames = function() return {} end },
        term = { isColor = function() return true end },
    }, { __index = _G })
    local check = assert(load(appSource:sub(appStart, appEnd - 1) ..
        "\nreturn openModems", "@" .. name .. "-wifi", "t", appEnv))()
    address = ""
    local opened, result = pcall(check)
    if name == "casino" then
        assert(opened and result == false, "Casino must reject an empty IP")
    else
        assert(not opened and tostring(result):find("Connect the launcher", 1, true),
            name .. " must reject an empty IP")
    end
    address = "192.168.1.100"
    assert(pcall(check), name .. " must accept a connected IP")
end
print("Launcher Wi-Fi event routing and connection-state tests passed")
