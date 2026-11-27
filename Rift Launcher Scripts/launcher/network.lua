
local launcherUpdater = ...
local SYSTEM_APP_DIRECTORY = "/.launcher/apps"
local DOWNLOADER_PATH = SYSTEM_APP_DIRECTORY .. "/app-downloader.lua"
local SYSTEM_FILE_BROWSER_PATH = SYSTEM_APP_DIRECTORY .. "/file-browser.lua"
local LUA_CONSOLE_PATH = "/.launcher/recovery/apps/lua-console.lua"
local RECOVERY_PROFILE_INSPECTOR_PATH = "recovery://profile-inspector"
local LEGACY_CLOUD_PATH = SYSTEM_APP_DIRECTORY .. "/cloud.lua"
local SETTINGS_PROGRAM_PATH = SYSTEM_APP_DIRECTORY .. "/settings.lua"
local HOST_BASE_URL = "https://rift.zerocreates.org/"
local LAUNCHER_PATH = "/launcher.lua"
local nativeFs = fs
local nativeOs = os
local nativeRequire = require
local nativePullEvent = nativeOs.pullEvent
local nativePullEventRaw = nativeOs.pullEventRaw
local launcherThread = coroutine.running()
local message = ""
local recoverySession = false

local riftWifiState = {
    config = { ssid = "Rift", password = "" },
    configPath = "/rift/network.json",
    session = tostring(os.getComputerID()) .. "-" .. tostring(os.epoch("utc")),
}
local riftModules = { muted = {} }

riftWifiState.saveConfig = function()
    local serialized, contents = pcall(textutils.serializeJSON, riftWifiState.config)
    if not serialized or type(contents) ~= "string" then return false, "Could not serialize Wi-Fi settings." end
    local made, makeError = pcall(fs.makeDir, "/rift")
    if not made then return false, "Could not create the Rift network folder: " .. tostring(makeError) end

    local temporary, backup = riftWifiState.configPath .. ".tmp", riftWifiState.configPath .. ".bak"
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then fs.delete(backup) end
    local file, openError = fs.open(temporary, "w")
    if not file then return false, "Could not create the Wi-Fi settings file: " .. tostring(openError) end
    local wrote, writeError = pcall(file.write, contents)
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        fs.delete(temporary)
        return false, "Could not save Wi-Fi settings: "
            .. tostring(not wrote and writeError or closeError)
    end
    if fs.exists(riftWifiState.configPath) then
        local backedUp, backupError = pcall(fs.move, riftWifiState.configPath, backup)
        if not backedUp then
            fs.delete(temporary)
            return false, "Could not back up Wi-Fi settings: " .. tostring(backupError)
        end
    end
    local moved, moveError = pcall(fs.move, temporary, riftWifiState.configPath)
    if not moved then
        fs.delete(temporary)
        if fs.exists(backup) then pcall(fs.move, backup, riftWifiState.configPath) end
        return false, "Could not save Wi-Fi settings: " .. tostring(moveError)
    end
    if fs.exists(backup) then fs.delete(backup) end
    return true
end

riftWifiState.setup = function(options)
    options = type(options) == "table" and options or {}
    local ok, loaded = pcall(require, "wifi")
    if not ok or type(loaded) ~= "table" then return false, "The wifi Lua module is not available." end
    riftWifiState.api = loaded

    local path = riftWifiState.configPath
    if fs.exists(path) and not fs.isDir(path) then
        local file = fs.open(path, "r")
        if file then
            local contents = file.readAll()
            file.close()
            local parsed, saved = pcall(textutils.unserializeJSON, contents)
            if parsed and type(saved) == "table" then
                if type(saved.ssid) == "string" and saved.ssid ~= "" then riftWifiState.config.ssid = saved.ssid end
                if type(saved.password) == "string" then riftWifiState.config.password = saved.password end
            end
        end
    end
    if type(options.ssid) == "string" and options.ssid ~= "" then riftWifiState.config.ssid = options.ssid end
    if type(options.password) == "string" then riftWifiState.config.password = options.password end

    local connected, reason = riftWifiState.api.connect(
        riftWifiState.config.ssid, riftWifiState.config.password)
    if not connected then return false, reason or "Could not connect to the Rift Wi-Fi router." end
    return true
end

riftWifiState.module = function()
    if riftWifiState.api then return riftWifiState.api end
    local ok, api = pcall(nativeRequire, "wifi")
    if ok and type(api) == "table" then
        riftWifiState.api = api
        return api
    end
end

riftWifiState.httpModule = function()
    if riftWifiState.httpApi then return riftWifiState.httpApi end
    if type(wifi_http) == "table" then
        riftWifiState.httpApi = wifi_http
        return wifi_http
    end
    local ok, api = pcall(nativeRequire, "wifi_http")
    if ok and type(api) == "table" then
        riftWifiState.httpApi = api
        return api
    end
    return nil, "The wifi_http module is not available: " .. tostring(api)
end

riftWifiState.isConnected = function()
    local api = riftWifiState.module()
    if not api then return false end
    local address = api.getIP()
    return type(address) == "string" and address ~= ""
end

riftWifiState.disconnect = function()
    local api = riftWifiState.api
    if not api then
        local ok, loaded = pcall(require, "wifi")
        if not ok or type(loaded) ~= "table" then
            return false, "The wifi Lua module is not available."
        end
        api = loaded
    end
    local disconnect = api.disconnect
    if type(disconnect) ~= "function" then
        return false, "This Wi-Fi module does not support disconnecting."
    end
    local ok, result, reason = pcall(disconnect)
    if not ok then return false, tostring(result) end
    if result == false then return false, tostring(reason or "Could not disconnect from Wi-Fi.") end
    for _, path in ipairs({
        riftWifiState.configPath,
        riftWifiState.configPath .. ".tmp",
        riftWifiState.configPath .. ".bak",
    }) do
        if fs.exists(path) then
            if fs.isDir(path) then
                return false, "Disconnected, but could not delete saved Wi-Fi settings because "
                    .. path .. " is a directory."
            end
            local deleted, deleteError = pcall(fs.delete, path)
            if not deleted then
                return false, "Disconnected, but could not delete saved Wi-Fi settings: "
                    .. tostring(deleteError)
            end
        end
    end
    riftWifiState.config.ssid = "Rift"
    riftWifiState.config.password = ""
    return true
end

riftWifiState.toggle = function()
    local changed, reason
    if riftWifiState.isConnected() then
        changed, reason = riftWifiState.disconnect()
    elseif fs.exists(riftWifiState.configPath) then
        changed, reason = riftWifiState.setup()
        if not changed then
            riftModules.ui().notice(
                "Saved Wi-Fi connection failed: " .. tostring(reason or "unknown error"), "Wi-Fi")
            return riftWifiState.prompt(true)
        end
    else
        return riftWifiState.prompt(true)
    end
    if changed then
        message = riftWifiState.isConnected() and "Wi-Fi connected: " .. riftWifiState.config.ssid
            or "Wi-Fi disconnected."
    else
        message = tostring(reason or "Could not change the Wi-Fi connection.")
    end
    riftModules.ui().notice(message, "Wi-Fi")
    return changed
end

riftWifiState.prompt = function(skipConfirmation)
    if recoverySession then return false end
    local wifiOk = pcall(require, "wifi")
    if not wifiOk then return false end

    local ui = riftModules.ui()
    if riftWifiState.isConnected() then
        return true
    end
    if not skipConfirmation and not ui.confirm("Connect this launcher to a Wi-Fi Router?", "Wi-Fi") then
        message = "Wi-Fi connection skipped."
        return false
    end

    local ssid = ui.input("Network SSID", {
        title = "Wi-Fi",
        default = riftWifiState.config.ssid,
    })
    if ssid == nil then
        message = "Wi-Fi setup cancelled."
        return false
    end
    ssid = ssid:gsub("^%s*(.-)%s*$", "%1")
    if ssid == "" then
        ui.notice("Enter a network SSID.", "Wi-Fi")
        return false
    end

    local password = ui.input("Password (leave blank for an open network)", {
        title = "Wi-Fi",
        hidden = true,
        default = riftWifiState.config.password,
    })
    if password == nil then
        message = "Wi-Fi setup cancelled."
        return false
    end
    if password ~= "" and (#password < 8 or #password > 63) then
        ui.notice("Wi-Fi passwords must contain 8-63 characters.", "Wi-Fi")
        return false
    end

    riftWifiState.config.ssid = ssid
    riftWifiState.config.password = password
    local saved, saveError = riftWifiState.saveConfig()
    if not saved then
        ui.notice(saveError or "Could not save Wi-Fi settings.", "Wi-Fi")
        return false
    end

    local connected, connectError = riftWifiState.setup({
        ssid = ssid,
        password = password,
    })
    if connected then
        ui.notice("Connected to Wi-Fi network \"" .. ssid .. "\".", "Wi-Fi")
        message = "Wi-Fi connected: " .. ssid
        return true
    end
    ui.notice(tostring(connectError or "Could not connect to the Wi-Fi router."), "Wi-Fi")
    message = "Wi-Fi connection failed."
    return false
end

riftWifiState.start = function()
    if recoverySession then return false end
    if not fs.exists(riftWifiState.configPath) or fs.isDir(riftWifiState.configPath) then
        return riftWifiState.prompt()
    end
    local connected, connectError = riftWifiState.setup()
    if connected then
        message = "Wi-Fi connected: " .. riftWifiState.config.ssid
        return true
    end
    riftModules.ui().notice(
        "Saved Wi-Fi connection failed: " .. tostring(connectError or "unknown error"), "Wi-Fi")
    return riftWifiState.prompt()
end

-- Black box recorder: every entry is appended and closed at once, so it survives crashes and reboots.
local BOOT_LOG_PATH = "/.launcher/system/boot.log"
local BOOT_LOG_OLD_PATH = BOOT_LOG_PATH .. ".old"
local BOOT_LOG_LIMIT = 16384

local function bootLog(text)
    pcall(function()
        if fs.getFreeSpace("/") < 4096 then return end
        if fs.exists(BOOT_LOG_PATH) and fs.getSize(BOOT_LOG_PATH) > BOOT_LOG_LIMIT then
            if fs.exists(BOOT_LOG_OLD_PATH) then fs.delete(BOOT_LOG_OLD_PATH) end
            fs.move(BOOT_LOG_PATH, BOOT_LOG_OLD_PATH)
        end
        local handle = fs.open(BOOT_LOG_PATH, "a")
        if not handle then return end
        handle.write(string.format("[d%d %s +%ds] %s\n", nativeOs.day("local"),
            textutils.formatTime(nativeOs.time("local"), true), math.floor(nativeOs.clock()),
            tostring(text):gsub("[%c]", " "):sub(1, 300)))
        handle.close()
    end)
end
