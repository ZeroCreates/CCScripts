local USER_ROOT = "/users"
local SYSTEM_DIRECTORY = "/.launcher"
local SETTINGS_PATH = SYSTEM_DIRECTORY .. "/settings.json"
local PROFILE_PASSWORDS_PATH = SYSTEM_DIRECTORY .. "/profile-passwords.json"
local PROFILE_ADMINS_PATH = SYSTEM_DIRECTORY .. "/profile-admins.json"
local ENCRYPTION_KEY_PATH = SYSTEM_DIRECTORY .. "/.data-key"
local LEGACY_SETTINGS_PATH = "/.launcher-settings.json"
local STARTUP_PATH = "/startup.lua"
local STARTUP_TEMPORARY_PATH = SYSTEM_DIRECTORY .. "/startup.lua.tmp"

local function displayLauncherPath(path)
    local normalizedPath = tostring(path):gsub("^/+", "")
    local systemProgramsPath = SYSTEM_APP_DIRECTORY:gsub("^/+", "")
    if normalizedPath == systemProgramsPath then return "S://" end
    if normalizedPath:sub(1, #systemProgramsPath + 1) == systemProgramsPath .. "/" then
        return "S://" .. normalizedPath:sub(#systemProgramsPath + 1)
    end
    local launcherPath = LAUNCHER_PATH:gsub("^/+", "")
    if normalizedPath == launcherPath then return "S://" .. launcherPath end
    if normalizedPath:sub(1, #launcherPath + 1) == launcherPath .. "." then
        return "S://" .. normalizedPath
    end
    if homeDirectory then
        local normalizedHome = homeDirectory:gsub("^/+", ""):gsub("/+$", "")
        if normalizedPath == normalizedHome then return "H://" end
        if normalizedPath:sub(1, #normalizedHome + 1) == normalizedHome .. "/" then
            return "H://" .. normalizedPath:sub(#normalizedHome + 2)
        end
    end
    return tostring(path)
end

local function displayLauncherMessage(text)
    text = tostring(text)
    local systemProgramsPattern = SYSTEM_APP_DIRECTORY:gsub("^/+", ""):gsub("([^%w])", "%%%1")
    text = text:gsub("/" .. systemProgramsPattern .. "/", "S://")
        :gsub("/" .. systemProgramsPattern .. "%f[%W]", "S://")
    local launcherPattern = LAUNCHER_PATH:gsub("^/+", ""):gsub("([^%w])", "%%%1")
    text = text:gsub("/" .. launcherPattern .. "([%p%s])", "S://" .. LAUNCHER_PATH:gsub("^/+", "") .. "%1")
        :gsub("/" .. launcherPattern .. "$", "S://" .. LAUNCHER_PATH:gsub("^/+", ""))
    if homeDirectory then
        local homePattern = homeDirectory:gsub("^/+", ""):gsub("([^%w])", "%%%1")
        text = text:gsub("/" .. homePattern .. "/", "H://")
            :gsub("/" .. homePattern .. "%f[%W]", "H://")
    end
    text = text:gsub("/users/([%w_-]+)/", "H@%1://")
        :gsub("/users/([%w_-]+)%f[%W]", "H@%1://")
    return text
end

local THEMES = {
    { name = "Ocean", accent = colors.cyan, highlight = colors.blue },
    { name = "Forest", accent = colors.lime, highlight = colors.green },
    { name = "Sunset", accent = colors.orange, highlight = colors.red },
    { name = "Violet", accent = colors.purple, highlight = colors.magenta },
    { name = "Custom", accent = colors.cyan, highlight = colors.blue },
}
local DEFAULT_CYAN = { 0.298, 0.600, 0.698 }
local DEFAULT_BLUE = { 0.200, 0.400, 0.800 }

local bootStatus

local function drawBootScreen()
    if not bootLogoEnabled() and not bootStatus then
        term.setBackgroundColor(colors.black)
        term.clear()
        return
    end
    local width, height = term.getSize()
    local accent = term.isColor() and colors.cyan or colors.white
    local centerRow = math.max(1, math.floor(height / 2))
    local logo = {
        " RRRR   III  FFFF  TTTTT",
        "R   R   I   F       T",
        "RRRR    I   FFF     T",
        "R R     I   F       T",
        "R  RR  III  F       T",
    }
    local function writeCentered(row, text, color)
        text = tostring(text):sub(1, width)
        term.setCursorPos(math.max(1, math.floor((width - #text) / 2) + 1), row)
        term.setTextColor(color)
        term.write(text)
    end

    term.setBackgroundColor(colors.black)
    term.clear()
    if width >= 24 and height >= 12 then
        for index, line in ipairs(logo) do
            writeCentered(centerRow - 4 + index, line, accent)
        end
        writeCentered(math.min(height, centerRow + 1), "LAUNCHER", colors.lightGray)
    else
        writeCentered(math.max(1, centerRow - 1), "RIFT", accent)
        writeCentered(math.min(height, centerRow + 1), "LAUNCHER", colors.lightGray)
    end
    if bootStatus then writeCentered(height, bootStatus, colors.orange) end
end

local RECOVERY_DIRECTORY = "/.launcher/system"
local GOOD_LAUNCHER_PATH = RECOVERY_DIRECTORY .. "/launcher.good"
local BAD_LAUNCHER_PATH = RECOVERY_DIRECTORY .. "/launcher.bad"
local PENDING_BOOT_PATH = RECOVERY_DIRECTORY .. "/boot.pending"
local function viewBootLog()
    local contents = ""
    for _, path in ipairs({ BOOT_LOG_OLD_PATH, BOOT_LOG_PATH }) do
        if fs.exists(path) then
            local handle = fs.open(path, "r")
            if handle then contents = contents .. (handle.readAll() or ""); handle.close() end
        end
    end
    if contents == "" then contents = "The boot log is empty.\n" end
    local lines = {}
    for line in contents:gmatch("(.-)\n") do lines[#lines + 1] = line end
    local _, startHeight = term.getSize()
    local top = math.max(1, #lines - (startHeight - 3))
    while true do
        local width, height = term.getSize()
        local page = height - 2
        top = math.max(1, math.min(top, math.max(1, #lines - page + 1)))
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setTextColor(term.isColor() and colors.cyan or colors.white)
        term.setCursorPos(1, 1)
        term.write(("Black box " .. top .. "-" .. math.min(#lines, top + page - 1) .. "/" .. #lines
            .. " Up/Dn PgUp/PgDn End C=clear"):sub(1, width))
        term.setTextColor(colors.white)
        for row = 1, page do
            local line = lines[top + row - 1]
            if not line then break end
            term.setCursorPos(1, row + 1)
            term.write(line:sub(1, width))
        end
        local event, key = unfilteredPullEventRaw()
        if event == "key" then
            if key == keys.up then
                top = top - 1
            elseif key == keys.down then
                top = top + 1
            elseif key == keys.pageUp then
                top = top - page
            elseif key == keys.pageDown then
                top = top + page
            elseif key == keys.home then
                top = 1
            elseif key == keys["end"] then
                top = #lines
            elseif key == keys.c then
                pcall(fs.delete, BOOT_LOG_PATH)
                pcall(fs.delete, BOOT_LOG_OLD_PATH)
                lines, top = { "The boot log is empty." }, 1
            else
                return
            end
        elseif event == "mouse_scroll" then
            top = top + key * 3
        end
    end
end
local function startBootPhase()
    drawBootScreen()
    sleep(0.7)
end

-- Shows the boot logo and reports whether R was held while it was up.
local function bootRecoveryRequested()
    drawBootScreen()
    local timer = nativeOs.startTimer(0.7)
    local requested = false
    while true do
        local event, value = unfilteredPullEventRaw()
        if event == "timer" and value == timer then break end
        if event == "key" and value == keys.r then requested = true end
    end
    return requested
end

local function restoreGoodLauncher()
    local restored, reason = launcherUpdater.restore()
    if restored then return true end
    bootLog("Could not restore launcher parts: " .. tostring(reason))
    if not fs.exists(GOOD_LAUNCHER_PATH) then return false end
    if fs.exists(LAUNCHER_PATH) then
        if fs.exists(BAD_LAUNCHER_PATH) then fs.delete(BAD_LAUNCHER_PATH) end
        pcall(fs.copy, LAUNCHER_PATH, BAD_LAUNCHER_PATH)
        fs.delete(LAUNCHER_PATH)
    end
    local ok = pcall(fs.copy, GOOD_LAUNCHER_PATH, LAUNCHER_PATH)
    return ok and fs.exists(LAUNCHER_PATH)
end

local function recoveryMenu()
    local options = {
        { "Continue boot (skip update)", "continue" },
        { "Sign in as Recovery Account", "recovery" },
        { "Retry update", "retry" },
        { "View boot log", "log" },
        { "Restore last good launcher", "restore" },
        { "Reboot", "reboot" },
    }
    local choice, note = 1, ""
    while true do
        local width = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setTextColor(term.isColor() and colors.cyan or colors.white)
        term.setCursorPos(2, 2)
        term.write("Rift Launcher Recovery")
        for index, option in ipairs(options) do
            term.setCursorPos(2, 3 + index)
            term.setTextColor(index == choice and colors.white or colors.lightGray)
            term.write((index == choice and "> " or "  ") .. option[1])
        end
        term.setCursorPos(2, 4 + #options + 1)
        term.setTextColor(colors.lightGray)
        term.write(note:sub(1, width - 2))
        local event, key = unfilteredPullEventRaw()
        if event == "key" then
            if key == keys.up then
                choice = math.max(1, choice - 1)
            elseif key == keys.down then
                choice = math.min(#options, choice + 1)
            elseif key == keys.enter then
                local action = options[choice][2]
                if action == "retry" then
                    launcherUpdater.retry()
                    if fs.exists(BAD_LAUNCHER_PATH) then fs.delete(BAD_LAUNCHER_PATH) end
                end
                if action == "continue" or action == "retry" then
                    bootLog("Recovery menu: " .. action)
                    return action
                elseif action == "recovery" then
                    bootLog("Recovery menu: recovery account selected")
                    return action
                elseif action == "log" then
                    viewBootLog()
                elseif action == "restore" then
                    if restoreGoodLauncher() then
                        bootLog("Recovery menu: restored last good launcher")
                        nativeOs.reboot()
                        while true do sleep(1) end
                    end
                    note = "No backup is available."
                else
                    nativeOs.reboot()
                    while true do sleep(1) end
                end
            end
        end
    end
end

local skipLauncherUpdate = false
local recoveryLoginRequested = false

local function autoUpdateLauncher()
    drawBootScreen()
    if skipLauncherUpdate then
        bootStatus = "Update skipped: recovery mode"
        drawBootScreen()
        sleep(2.5)
        bootStatus = nil
        return
    end
    local function fail(reason)
        bootLog("Launcher update skipped: " .. tostring(reason))
        bootStatus = "Update skipped: " .. tostring(reason)
        drawBootScreen()
        sleep(2.5)
        bootStatus = nil
    end
    local updated, reason = launcherUpdater.update()
    if updated == nil then return fail(reason) end
    if updated then
        bootLog("Launcher parts updated; rebooting")
        drawBootScreen()
        if type(nativeOs.reboot) == "function" then nativeOs.reboot() end
    else
        bootLog("Launcher is up to date")
        bootStatus = "Launcher is up to date"
        drawBootScreen()
        sleep(1)
        bootStatus = nil
    end
end

local function validHexColor(value)
    return type(value) == "string" and value:match("^#?%x%x%x%x%x%x$") ~= nil
end

local function hexToRgb(value)
    value = value:gsub("^#", "")
    return tonumber(value:sub(1, 2), 16) / 255,
        tonumber(value:sub(3, 4), 16) / 255,
        tonumber(value:sub(5, 6), 16) / 255
end

local settings = {
    theme = 1,
    customAccent = "#4C99B2",
    customHighlight = "#3366CC",
    alphabetical = true,
    autoLoginUser = nil,
    autoLaunchPath = nil,
    rift = {},
}
local encryptionKey
local settingsNeedEncryption = false
local settingsProtectionError

local function xorByte(first, second)
    local result, bit = 0, 1
    while first > 0 or second > 0 do
        if first % 2 ~= second % 2 then result = result + bit end
        first = math.floor(first / 2)
        second = math.floor(second / 2)
        bit = bit * 2
    end
    return result
end

local function cryptData(contents)
    if type(encryptionKey) ~= "string" then
        return nil, "The local data key has not been loaded."
    end
    local keyBytes = {}
    for index = 1, #encryptionKey, 2 do
        keyBytes[#keyBytes + 1] = tonumber(encryptionKey:sub(index, index + 1), 16)
    end
    local state = 1
    for _, value in ipairs(keyBytes) do
        state = (state * 257 + value) % 2147483647
    end
    local output = {}
    for index = 1, #contents do
        state = (state * 48271) % 2147483647
        local mask = (state % 256 + keyBytes[(index - 1) % #keyBytes + 1]) % 256
        output[index] = string.char(xorByte(contents:byte(index), mask))
    end
    return table.concat(output)
end

local function encryptData(contents)
    local encrypted, encryptError = cryptData(contents)
    if not encrypted then return nil, encryptError end
    local encoded = {}
    for index = 1, #encrypted do
        encoded[index] = string.format("%02X", encrypted:byte(index))
    end
    return "CCLOCAL1:" .. table.concat(encoded)
end

local function decryptData(contents)
    local prefix = "CCLOCAL1:"
    if contents:sub(1, #prefix) ~= prefix then return contents, false end
    local encoded = contents:sub(#prefix + 1)
    if #encoded % 2 ~= 0 or encoded:find("[^%x]") then
        return nil, true, "Encrypted data is malformed."
    end
    local encrypted = {}
    for index = 1, #encoded, 2 do
        encrypted[#encrypted + 1] = string.char(tonumber(encoded:sub(index, index + 1), 16))
    end
    local plaintext, decryptError = cryptData(table.concat(encrypted))
    if not plaintext then return nil, true, decryptError end
    return plaintext, true
end

local function ensureEncryptionKey()
    if fs.exists(ENCRYPTION_KEY_PATH) then
        if fs.isDir(ENCRYPTION_KEY_PATH) then
            return false, "The local data key path is a directory."
        end
        local file = fs.open(ENCRYPTION_KEY_PATH, "r")
        if not file then return false, "Could not read the local data key." end
        local savedKey = file.readAll()
        file.close()
        if type(savedKey) ~= "string" or #savedKey ~= 64 or savedKey:find("[^%x]") then
            return false, "The local data key is invalid; refusing to overwrite it."
        end
        encryptionKey = savedKey:upper()
        return true
    end

    local function containsEncryptedData(path)
        if not fs.exists(path) then return false end
        if fs.isDir(path) then
            for _, name in ipairs(fs.list(path)) do
                if containsEncryptedData(fs.combine(path, name)) then return true end
            end
            return false
        end
        local file = fs.open(path, "r")
        if not file then return false end
        local contents = file.readAll()
        file.close()
        return type(contents) == "string" and contents:sub(1, 9) == "CCLOCAL1:"
    end
    if containsEncryptedData(SETTINGS_PATH)
        or containsEncryptedData(PROFILE_PASSWORDS_PATH)
        or containsEncryptedData("/.launcher/user-data") then
        return false, "Encrypted data exists but the local data key is missing. Restore /.launcher/.data-key."
    end

    local made, makeError = pcall(fs.makeDir, SYSTEM_DIRECTORY)
    if not made then return false, "Could not create the local data folder: " .. tostring(makeError) end
    local seedSource
    if type(nativeOs.epoch) == "function" then
        local ok, epoch = pcall(nativeOs.epoch, "utc")
        if ok and type(epoch) == "number" then seedSource = epoch end
    end
    if not seedSource then
        seedSource = (nativeOs.time() or 0) * 1000 + (nativeOs.clock() or 0) * 1000
    end
    local computerId = type(nativeOs.getComputerID) == "function" and nativeOs.getComputerID() or 0
    local state = (math.floor(seedSource) + computerId * 104729) % 2147483647
    if state < 1 then state = 1 end
    local generated = {}
    for index = 1, 32 do
        state = (state * 48271) % 2147483647
        generated[index] = string.format("%02X", state % 256)
    end
    local newKey = table.concat(generated)
    local temporary = ENCRYPTION_KEY_PATH .. ".tmp"
    if fs.exists(temporary) then
        if fs.isDir(temporary) then
            return false, "Cannot create the local data key: temporary path is a directory."
        end
        fs.delete(temporary)
    end
    local file = fs.open(temporary, "w")
    if not file then return false, "Could not create the temporary local data key." end
    local wrote, writeError = pcall(file.write, newKey)
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        if fs.exists(temporary) then fs.delete(temporary) end
        return false, "Could not save the local data key: "
            .. tostring(not wrote and writeError or closeError)
    end
    if fs.exists(ENCRYPTION_KEY_PATH) then
        fs.delete(temporary)
        return ensureEncryptionKey()
    end
    local moved, moveError = pcall(fs.move, temporary, ENCRYPTION_KEY_PATH)
    if not moved then
        if fs.exists(temporary) then fs.delete(temporary) end
        return false, "Could not install the local data key: " .. tostring(moveError)
    end
    encryptionKey = newKey
    return true
end

local function applyTheme()
    if not term.isColor() then return true end
    if settings.theme == #THEMES then
        if type(term.setPaletteColor) ~= "function" then
            message = "Custom themes require a color terminal with palette support."
            return false
        end
        local accentRed, accentGreen, accentBlue = hexToRgb(settings.customAccent)
        local highlightRed, highlightGreen, highlightBlue = hexToRgb(settings.customHighlight)
        term.setPaletteColor(colors.cyan, accentRed, accentGreen, accentBlue)
        term.setPaletteColor(colors.blue, highlightRed, highlightGreen, highlightBlue)
    elseif type(term.setPaletteColor) == "function" then
        term.setPaletteColor(colors.cyan, table.unpack(DEFAULT_CYAN))
        term.setPaletteColor(colors.blue, table.unpack(DEFAULT_BLUE))
    end
    return true
end

local function getThemeInfo()
    local theme = THEMES[settings.theme] or THEMES[1]
    return {
        index = settings.theme,
        accent = theme.accent,
        highlight = theme.highlight,
        accentHex = settings.customAccent,
        highlightHex = settings.customHighlight,
    }
end

local function createSystemEnvironment()
    local environment = {}
    for name, value in pairs(_ENV) do environment[name] = value end
    environment.launcherTheme = getThemeInfo()
    environment.wifi = riftWifiState.module()
    environment.wifi_http = riftWifiState.httpModule()
    return environment
end

local function readPassword()
    local originalPullEvent = nativeOs.pullEvent
    local originalPullEventRaw = nativeOs.pullEventRaw
    local function pullEventWithoutTerminate(filter)
        while true do
            local event = { originalPullEventRaw(filter) }
            if event[1] ~= "terminate" then return table.unpack(event) end
        end
    end
    nativeOs.pullEvent = pullEventWithoutTerminate
    nativeOs.pullEventRaw = pullEventWithoutTerminate
    local ok, password = pcall(read, "*")
    nativeOs.pullEvent = originalPullEvent
    nativeOs.pullEventRaw = originalPullEventRaw
    if not ok then error(password, 0) end
    return password
end

local function isLuaFile(path)
    return not fs.isDir(path) and path:lower():match("%.lua$") ~= nil
end

local function loadSettings()
    local path = fs.exists(SETTINGS_PATH) and SETTINGS_PATH or LEGACY_SETTINGS_PATH
    if not fs.exists(path) then return end
    local file = fs.open(path, "r")
    if not file then
        message = "Could not read launcher settings."
        return
    end
    local contents = file.readAll()
    file.close()
    local decrypted, wasEncrypted, decryptError = decryptData(contents)
    if not decrypted then
        message = "Could not decrypt launcher settings: " .. tostring(decryptError)
        settingsProtectionError = message
        return
    end
    contents = decrypted
    if path == SETTINGS_PATH and not wasEncrypted then
        settingsNeedEncryption = true
    end
    local ok, saved = pcall(textutils.unserializeJSON, contents)
    if not ok or type(saved) ~= "table" then
        message = "Launcher settings are invalid; using defaults."
        if wasEncrypted then settingsProtectionError = "Encrypted launcher settings could not be decoded." end
        return
    end
    if type(saved.theme) == "number" and THEMES[saved.theme] then
        settings.theme = saved.theme
    end
    if validHexColor(saved.customAccent) then
        settings.customAccent = "#" .. saved.customAccent:gsub("^#", ""):upper()
    end
    if validHexColor(saved.customHighlight) then
        settings.customHighlight = "#" .. saved.customHighlight:gsub("^#", ""):upper()
    end
    if type(saved.alphabetical) == "boolean" then settings.alphabetical = saved.alphabetical end
    settings.autoLoginUser = nil
    settings.autoLaunchPath = nil
    if type(saved.autoLoginUser) == "string" and saved.autoLoginUser:match("^[%w_-]+$") then
        settings.autoLoginUser = saved.autoLoginUser
    end
    if type(saved.autoLaunchPath) == "string" and #saved.autoLaunchPath <= 256
        and not saved.autoLaunchPath:find("..", 1, true) then
        settings.autoLaunchPath = saved.autoLaunchPath
    end
    if type(saved.rift) == "table" then
        settings.rift = {}
        for key, value in pairs(saved.rift) do
            local valueType = type(value)
            if type(key) == "string" and #key <= 64
                and (valueType == "string" or valueType == "number" or valueType == "boolean") then
                settings.rift[key] = value
            end
        end
    end
    applyTheme()
end

local function saveSettings()
    fs.makeDir(SYSTEM_DIRECTORY)
    local temporary = SETTINGS_PATH .. ".tmp"
    local backup = SETTINGS_PATH .. ".bak"
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then fs.delete(backup) end
    local file = fs.open(temporary, "w")
    if not file then
        message = "Could not save launcher settings."
        return false
    end
    local serialized, json = pcall(textutils.serializeJSON, settings)
    if not serialized or type(json) ~= "string" then
        file.close()
        fs.delete(temporary)
        message = "Could not serialize launcher settings."
        return false
    end
    local protected, protectError = encryptData(json)
    if not protected then
        file.close()
        fs.delete(temporary)
        message = "Could not encrypt launcher settings: " .. tostring(protectError)
        return false
    end
    local wrote, writeError = pcall(file.write, protected)
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        if fs.exists(temporary) then fs.delete(temporary) end
        message = "Could not write launcher settings: "
            .. tostring(not wrote and writeError or closeError)
        return false
    end
    if fs.exists(SETTINGS_PATH) then
        local backedUp, backupError = pcall(fs.move, SETTINGS_PATH, backup)
        if not backedUp then
            fs.delete(temporary)
            message = "Could not back up launcher settings: " .. tostring(backupError)
            return false
        end
    end
    local ok, err = pcall(fs.move, temporary, SETTINGS_PATH)
    if not ok then
        if fs.exists(temporary) then fs.delete(temporary) end
        if fs.exists(backup) then fs.move(backup, SETTINGS_PATH) end
        message = "Could not save launcher settings: " .. tostring(err)
        return false
    end
    if fs.exists(backup) then fs.delete(backup) end
    settingsNeedEncryption = false
    message = "Settings saved."
    return true
end

local riftApi = {
    version = "1",
    notify = notifyUser,
    user = function() return currentUser end,
    notifications = function()
        local copy = {}
        for index, entry in ipairs(notificationHistory) do copy[index] = entry.text end
        return copy
    end,
    settings = {
        get = function(key, default)
            if type(key) ~= "string" then error("Setting name must be a string.", 2) end
            local value = settings.rift[key]
            if value == nil then return default end
            return value
        end,
        set = function(key, value)
            if type(key) ~= "string" or #key > 64 then error("Invalid setting name.", 2) end
            local valueType = type(value)
            if value ~= nil and valueType ~= "string" and valueType ~= "number"
                and valueType ~= "boolean" then
                error("Setting values must be strings, numbers or booleans.", 2)
            end
            settings.rift[key] = value
            local previousMessage = message
            local saved = saveSettings()
            message = previousMessage
            return saved
        end,
    },
}
rawset(_ENV, "rift", riftApi)
rawset(_G, "rift", riftApi)

idleLockMinutes = function()
    local minutes = tonumber(settings.rift.idleLockMinutes)
    return minutes and minutes > 0 and minutes or 0
end
bootLogoEnabled = function() return settings.rift.bootLogo ~= false end
clockTime = function()
    local offset = tonumber(settings.rift.timeZone)
    if offset then
        return textutils.formatTime((nativeOs.time("utc") + offset) % 24, true)
    end
    return textutils.formatTime(nativeOs.time("local"), true)
end

local function ensureStartupProgram()
    if fs.exists(STARTUP_PATH) then
        if fs.isDir(STARTUP_PATH) then
            return false, "Cannot create startup program: /startup.lua is a directory."
        end
        return true
    end

    local made, makeError = pcall(fs.makeDir, SYSTEM_DIRECTORY)
    if not made then
        return false, "Could not create startup folder: " .. tostring(makeError)
    end
    if fs.exists(STARTUP_TEMPORARY_PATH) then
        if fs.isDir(STARTUP_TEMPORARY_PATH) then
            return false, "Cannot create startup program: temporary path is a directory."
        end
        fs.delete(STARTUP_TEMPORARY_PATH)
    end

    local file = fs.open(STARTUP_TEMPORARY_PATH, "w")
    if not file then
        return false, "Could not create the temporary startup program."
    end
    local wrote, writeError = pcall(file.write,
        'if not shell.run("/launcher.lua") then\n'
            .. '    printError("Could not start /launcher.lua.")\n'
            .. "end\n"
    )
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        if fs.exists(STARTUP_TEMPORARY_PATH) then fs.delete(STARTUP_TEMPORARY_PATH) end
        return false, "Could not write the startup program: "
            .. tostring(not wrote and writeError or closeError)
    end
    if fs.exists(STARTUP_PATH) then
        fs.delete(STARTUP_TEMPORARY_PATH)
        return true
    end

    local moved, moveError = pcall(fs.move, STARTUP_TEMPORARY_PATH, STARTUP_PATH)
    if not moved then
        if fs.exists(STARTUP_TEMPORARY_PATH) then fs.delete(STARTUP_TEMPORARY_PATH) end
        return false, "Could not install the startup program: " .. tostring(moveError)
    end
    return true
end

local function loadProfilePasswords()
    if not fs.exists(PROFILE_PASSWORDS_PATH) then return {}, nil, true end
    local file = fs.open(PROFILE_PASSWORDS_PATH, "r")
    if not file then
        return nil, "Could not read profile passwords from " .. PROFILE_PASSWORDS_PATH .. "."
    end
    local contents = file.readAll()
    file.close()
    local decrypted, wasEncrypted, decryptError = decryptData(contents)
    if not decrypted then
        return nil, "Could not decrypt profile passwords: " .. tostring(decryptError)
    end
    contents = decrypted
    local ok, passwords = pcall(textutils.unserializeJSON, contents)
    if not ok or type(passwords) ~= "table" then
        return nil, "Profile password data is invalid. Refusing to bypass profile passwords."
    end
    for username, password in pairs(passwords) do
        if type(username) ~= "string" or not username:match("^[%w_-]+$")
            or type(password) ~= "string" then
            return nil, "Profile password data is invalid. Refusing to bypass profile passwords."
        end
    end
    return passwords, nil, wasEncrypted
end

local function saveProfilePasswords(passwords)
    fs.makeDir(SYSTEM_DIRECTORY)
    local temporary = PROFILE_PASSWORDS_PATH .. ".tmp"
    local backup = PROFILE_PASSWORDS_PATH .. ".bak"
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then fs.delete(backup) end
    local file = fs.open(temporary, "w")
    if not file then return false, "Could not create " .. temporary .. "." end
    local serialized, json = pcall(textutils.serializeJSON, passwords)
    if not serialized or type(json) ~= "string" then
        file.close()
        fs.delete(temporary)
        return false, "Could not serialize profile passwords."
    end
    local protected, protectError = encryptData(json)
    if not protected then
        file.close()
        fs.delete(temporary)
        return false, "Could not encrypt profile passwords: " .. tostring(protectError)
    end
    local wrote, writeError = pcall(file.write, protected)
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        if fs.exists(temporary) then fs.delete(temporary) end
        return false, "Could not write profile passwords: "
            .. tostring(not wrote and writeError or closeError)
    end

    if fs.exists(PROFILE_PASSWORDS_PATH) then
        local backedUp, backupError = pcall(fs.move, PROFILE_PASSWORDS_PATH, backup)
        if not backedUp then
            fs.delete(temporary)
            return false, "Could not back up profile passwords: " .. tostring(backupError)
        end
    end
    local moved, moveError = pcall(fs.move, temporary, PROFILE_PASSWORDS_PATH)
    if not moved then
        if fs.exists(temporary) then fs.delete(temporary) end
        if fs.exists(backup) then fs.move(backup, PROFILE_PASSWORDS_PATH) end
        return false, "Could not save profile passwords: " .. tostring(moveError)
    end
    if fs.exists(backup) then fs.delete(backup) end
    return true
end

local function loadProfileAdmins()
    if not fs.exists(PROFILE_ADMINS_PATH) then return {} end
    local file = fs.open(PROFILE_ADMINS_PATH, "r")
    if not file then
        return nil, "Could not read profile admins from " .. PROFILE_ADMINS_PATH .. "."
    end
    local contents = file.readAll()
    file.close()
    local ok, admins = pcall(textutils.unserializeJSON, contents)
    if not ok or type(admins) ~= "table" then
        return nil, "Profile admin data is invalid. Refusing to grant sudo access."
    end
    for username, isAdmin in pairs(admins) do
        if type(username) ~= "string" or not username:match("^[%w_-]+$")
            or isAdmin ~= true then
            return nil, "Profile admin data is invalid. Refusing to grant sudo access."
        end
    end
    return admins
end

local function saveProfileAdmins(admins)
    fs.makeDir(SYSTEM_DIRECTORY)
    local temporary = PROFILE_ADMINS_PATH .. ".tmp"
    local backup = PROFILE_ADMINS_PATH .. ".bak"
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then fs.delete(backup) end
    local file = fs.open(temporary, "w")
    if not file then return false, "Could not create " .. temporary .. "." end
    file.write(textutils.serializeJSON(admins))
    file.close()

    if fs.exists(PROFILE_ADMINS_PATH) then
        local backedUp, backupError = pcall(fs.move, PROFILE_ADMINS_PATH, backup)
        if not backedUp then
            fs.delete(temporary)
            return false, "Could not back up profile admins: " .. tostring(backupError)
        end
    end
    local moved, moveError = pcall(fs.move, temporary, PROFILE_ADMINS_PATH)
    if not moved then
        if fs.exists(temporary) then fs.delete(temporary) end
        if fs.exists(backup) then fs.move(backup, PROFILE_ADMINS_PATH) end
        return false, "Could not save profile admins: " .. tostring(moveError)
    end
    if fs.exists(backup) then fs.delete(backup) end
    return true
end

local function installDownloader()
    if fs.exists(DOWNLOADER_PATH) and fs.exists(SYSTEM_FILE_BROWSER_PATH) then return true end
    if not http or not http.get then
        return false, "Enable the ComputerCraft HTTP API to download the app downloader."
    end

    local ok, response, requestError = pcall(
        http.get, HOST_BASE_URL .. "computercraft/system/app-downloader.lua"
    )
    if not ok then return false, "Downloader request failed: " .. tostring(response) end
    if not response then
        return false, "Downloader request failed: " .. tostring(requestError or "HTTP request failed.")
    end

    local responseCode = response.getResponseCode and response.getResponseCode()
    if responseCode and responseCode ~= 200 then
        response.close()
        return false, "Downloader request failed: host returned HTTP " .. responseCode .. "."
    end

    local contents = response.readAll()
    response.close()
    if not contents or contents == "" then
        return false, "Downloader download failed: the file was empty."
    end

    local temporary = DOWNLOADER_PATH .. ".download-tmp"
    local backup = DOWNLOADER_PATH .. ".download-bak"
    fs.makeDir(SYSTEM_APP_DIRECTORY)
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then fs.delete(backup) end
    local file = fs.open(temporary, "w")
    if not file then return false, "Could not create " .. temporary .. "." end
    file.write(contents)
    file.close()

    if fs.exists(DOWNLOADER_PATH) then
        local backedUp, backupError = pcall(fs.move, DOWNLOADER_PATH, backup)
        if not backedUp then
            fs.delete(temporary)
            return false, "Could not back up the app downloader: " .. tostring(backupError)
        end
    end
    local moved, moveError = pcall(fs.move, temporary, DOWNLOADER_PATH)
    if not moved then
        if fs.exists(temporary) then fs.delete(temporary) end
        if fs.exists(backup) then fs.move(backup, DOWNLOADER_PATH) end
        return false, "Could not install the app downloader: " .. tostring(moveError)
    end
    if fs.exists(backup) then fs.delete(backup) end
    return true
end

local function displayName(path)
    local name = path:gsub("%.lua$", ""):gsub("[_%-]", " ")
    return name:gsub("(%a)([%w']*)", function(first, rest)
        return first:upper() .. rest
    end)
end

local function chooseUserPrompt(skipAutoLogin)
    fs.makeDir(USER_ROOT)
    local loadedPasswords, passwordError, passwordsEncrypted = loadProfilePasswords()
    if not loadedPasswords then error(passwordError, 0) end
    profilePasswords = loadedPasswords
    if not passwordsEncrypted then
        local migrated, migrationError = saveProfilePasswords(profilePasswords)
        if not migrated then
            error("Could not encrypt existing profile passwords: " .. tostring(migrationError), 0)
        end
    end
    local loadedAdmins, adminError = loadProfileAdmins()
    if not loadedAdmins then error(adminError, 0) end
    profileAdmins = loadedAdmins
    if not skipAutoLogin and settings.autoLoginUser ~= "default" and type(settings.autoLoginUser) == "string"
        and fs.isDir(fs.combine(USER_ROOT, settings.autoLoginUser)) then
        currentUser = settings.autoLoginUser
        homeDirectory = fs.combine(USER_ROOT, currentUser)
        authorizedProfiles = {}
        return true
    end
    local userSelected = 1
    local userFirstVisible = 1
    local profileMessage = ""

    local function authenticate(username)
        local expected = profilePasswords[username]
        if not expected or expected == "" then return true end
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.cyan)
        print("PROFILE LOCKED")
        term.setTextColor(colors.white)
        write("Password for " .. username .. ": ")
        local entered = readPassword()
        if entered == expected then return true end
        profileMessage = "Incorrect password. Try again."
        return false
    end

    local function createInitialAccount()
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.cyan)
        print("CREATE YOUR ADMIN ACCOUNT")
        term.setTextColor(colors.white)
        print("This is the first account on this computer.")
        print("Leave the password blank for passwordless sign-in.")
        print("Anyone at the computer can access a passwordless profile.")
        print("Private data is obfuscated with a key stored on this computer.")
        if profileMessage ~= "" then
            term.setTextColor(colors.yellow)
            print(profileMessage)
            term.setTextColor(colors.white)
            profileMessage = ""
        end
        print("")
        write("New username: ")
        local username = read()
        if not username or not username:match("^[%w_-]+$") then
            profileMessage = "Use only letters, numbers, underscores, and hyphens."
            return false
        end
        local path = fs.combine(USER_ROOT, username)
        if fs.exists(path) then
            profileMessage = "That profile already exists. Choose another username."
            return false
        end
        write("Password: ")
        local password = readPassword()
        if password ~= "" then
            write("Confirm password: ")
            if readPassword() ~= password then
                profileMessage = "Passwords did not match."
                return false
            end
        end

        local created, createError = pcall(fs.makeDir, path)
        if not created then
            profileMessage = "Could not create profile: " .. tostring(createError)
            return false
        end
        profilePasswords[username] = password ~= "" and password or nil
        local saved, saveError = saveProfilePasswords(profilePasswords)
        if not saved then
            profilePasswords[username] = nil
            pcall(fs.delete, path)
            profileMessage = saveError
            return false
        end
        profileAdmins[username] = true
        local adminsSaved, adminsError = saveProfileAdmins(profileAdmins)
        if not adminsSaved then
            profilePasswords[username] = nil
            profileAdmins[username] = nil
            local rollbackSaved, rollbackError = saveProfilePasswords(profilePasswords)
            local rollbackAdminsSaved, rollbackAdminsError = saveProfileAdmins(profileAdmins)
            pcall(fs.delete, path)
            profileMessage = adminsError
            if not rollbackSaved then
                profileMessage = profileMessage .. " Password rollback also failed: " .. tostring(rollbackError)
            end
            if not rollbackAdminsSaved then
                profileMessage = profileMessage .. " Admin rollback also failed: "
                    .. tostring(rollbackAdminsError)
            end
            return false
        end
        currentUser = username
        homeDirectory = path
        authorizedProfiles = {}
        return true
    end

    while true do
        local users = {}
        for _, entry in ipairs(fs.list(USER_ROOT)) do
            if entry ~= "default" and fs.isDir(fs.combine(USER_ROOT, entry))
                and entry:match("^[%w_-]+$") then
                table.insert(users, entry)
            end
        end
        table.sort(users, function(first, second) return first:lower() < second:lower() end)
        if #users == 0 then
            if createInitialAccount() then return true end
        else
        local width, height = term.getSize()
        local visibleRows = math.max(1, height - 9)
        if userSelected < 1 or userSelected > #users then userSelected = 1 end
        if userSelected < userFirstVisible then userFirstVisible = userSelected end
        if userSelected >= userFirstVisible + visibleRows then
            userFirstVisible = userSelected - visibleRows + 1
        end

        local theme = THEMES[settings.theme]
        local accent = term.isColor() and theme.accent or colors.gray
        local highlight = term.isColor() and theme.highlight or colors.gray
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(accent)
        term.write((" " .. "PROFILE SELECTOR"):sub(1, width))
        term.setBackgroundColor(colors.black)
        term.setCursorPos(2, 2)
        term.setTextColor(colors.lightGray)
        term.setCursorPos(2, 3)
        term.setTextColor(accent)
        term.write((#users .. (#users == 1 and " PROFILE" or " PROFILES")):sub(1, math.max(0, width - 2)))

        local lastVisible = math.min(#users, userFirstVisible + visibleRows - 1)
        for index = userFirstVisible, lastVisible do
            local row = index - userFirstVisible + 5
            term.setCursorPos(2, row)
            if index == userSelected then
                term.setBackgroundColor(highlight)
                term.setTextColor(colors.white)
                term.write(("  > " .. users[index]):sub(1, math.max(0, width - 2)))
                term.setBackgroundColor(colors.black)
            else
                term.setTextColor(colors.white)
                term.write(("    " .. users[index]):sub(1, math.max(0, width - 2)))
            end
        end
        if profileMessage ~= "" then
            term.setCursorPos(2, height - 3)
            term.setTextColor(colors.yellow)
            term.write(profileMessage:sub(1, math.max(0, width - 2)))
        end
        term.setCursorPos(2, height - 2)
        term.setTextColor(colors.yellow)
        term.write(("Launcher sandbox is best-effort; cross-profile access needs a password or admin authorization."):sub(1, math.max(0, width - 2)))

        local buttons = {}
        if currentUser then
            buttons = { { label = "CANCEL", action = "cancel" } }
        end
        if #buttons > 0 then
            local slotWidth = math.max(1, math.floor(width / #buttons))
            for index, profileButton in ipairs(buttons) do
                local left = (index - 1) * slotWidth + 1
                local buttonWidth = index == #buttons and width - left + 1 or slotWidth
                term.setCursorPos(left, height)
                term.setBackgroundColor(term.isColor() and colors.gray or colors.black)
                term.setTextColor(colors.white)
                term.write(("[" .. profileButton.label .. "]"):sub(1, buttonWidth))
                profileButton.left = left
                profileButton.right = left + buttonWidth - 1
            end
        end
        term.setBackgroundColor(colors.black)

        local event, button, x, y = os.pullEventRaw()
        if event == "key" and (button == keys.n or button == keys.v) then
            userSelected = math.max(1, math.min(#users,
                userSelected + (button == keys.n and visibleRows or -visibleRows)))
        elseif event == "mouse_scroll" and y >= 5 and y < 5 + visibleRows then
            userSelected = math.max(1, math.min(#users, userSelected + button))
        elseif event == "mouse_click" and button == 1 then
            local index = userFirstVisible + y - 5
            if y >= 5 and y < 5 + visibleRows and index >= userFirstVisible and index <= #users then
                local wasSelected = userSelected == index
                userSelected = index
                if wasSelected then
                    local username = users[userSelected]
                    if authenticate(username) then
                        currentUser = username
                        homeDirectory = fs.combine(USER_ROOT, currentUser)
                        authorizedProfiles = {}
                        return true
                    end
                end
            elseif y == height then
                for _, profileButton in ipairs(buttons) do
                    if x >= profileButton.left and x <= profileButton.right then
                        return false
                    end
                end
            end
        end
        end
    end
end

local function chooseUser(skipAutoLogin)
    local previous = sessionMenuAllowed
    sessionMenuAllowed = false
    local result = table.pack(pcall(chooseUserPrompt, skipAutoLogin))
    sessionMenuAllowed = previous
    if not result[1] then error(result[2], 0) end
    return table.unpack(result, 2, result.n)
end

local function authorizeProfileAccess(username, profileContext)
    local accessingUser = profileContext and profileContext.user or currentUser
    local passwords = profileContext and profileContext.passwords or profilePasswords
    local admins = profileContext and profileContext.admins or profileAdmins
    local authorized = profileContext and profileContext.authorized or authorizedProfiles
    if type(username) ~= "string" or not username:match("^[%w_-]+$") then
        return false, "Invalid profile name."
    end
    if username == accessingUser or authorized[username] then return true end

    local profilePath = fs.combine(USER_ROOT, username)
    if not fs.isDir(profilePath) then return false, "That profile does not exist." end

    local expected = passwords[username]
    local hasPassword = type(expected) == "string" and expected ~= ""

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.cyan)
    print("PROFILE ACCESS REQUIRED")
    term.setTextColor(colors.white)
    if hasPassword then
        print("Enter " .. username .. "'s password, or type sudo as an admin.")
    else
        print("This profile has no password. Type sudo as an admin to continue.")
    end
    write("Password: ")
    local entered = readPassword()
    if hasPassword and entered == expected then
        authorized[username] = true
        return true
    elseif entered == "sudo" and admins[accessingUser] == true then
        authorized[username] = true
        return true
    elseif entered == "sudo" then
        return false, "The current profile is not an admin."
    else
        term.setTextColor(colors.yellow)
        print("Incorrect password. Access denied.")
        sleep(1)
        return false, "Incorrect password for " .. username .. "."
    end
end

local function listOtherProfiles(excludingUser)
    excludingUser = excludingUser or currentUser
    local profiles = {}
    for _, username in ipairs(fs.list(USER_ROOT)) do
        if username ~= excludingUser and username ~= "default" and username:match("^[%w_-]+$")
            and fs.isDir(fs.combine(USER_ROOT, username)) then
            table.insert(profiles, username)
        end
    end
    table.sort(profiles, function(first, second) return first:lower() < second:lower() end)
    return profiles
end

local function loadCatalogNames()
    local path = SYSTEM_DIRECTORY .. "/app-catalog-names.json"
    local names = {}
    if fs.exists(path) then
        local file = fs.open(path, "r")
        if not file then
            message = "Could not read the system app catalog names."
            return names
        end
        local contents = file.readAll()
        file.close()
        local ok, saved = pcall(textutils.unserializeJSON, contents)
        if not ok or type(saved) ~= "table" then
            message = "System app catalog names are invalid."
            return names
        end
        names = saved
    end

    local legacyPath = fs.combine(homeDirectory, ".app-catalog-names.json")
    if fs.exists(legacyPath) then
        local file = fs.open(legacyPath, "r")
        if file then
            local contents = file.readAll()
            file.close()
            local ok, legacyNames = pcall(textutils.unserializeJSON, contents)
            if ok and type(legacyNames) == "table" then
                for fileName, appName in pairs(legacyNames) do
                    if type(fileName) == "string" and type(appName) == "string"
                        and names[fileName] == nil then
                        names[fileName] = appName
                    end
                end
                fs.makeDir(SYSTEM_DIRECTORY)
                local temporary = path .. ".tmp"
                local backup = path .. ".bak"
                if fs.exists(temporary) then fs.delete(temporary) end
                if fs.exists(backup) then fs.delete(backup) end
                local output = fs.open(temporary, "w")
                if output then
                    output.write(textutils.serializeJSON(names))
                    output.close()
                    if fs.exists(path) then
                        local backedUp = pcall(fs.move, path, backup)
                        if not backedUp then
                            fs.delete(temporary)
                            message = "Could not migrate old app catalog names."
                            return names
                        end
                    end
                    local moved = pcall(fs.move, temporary, path)
                    if moved then
                        if fs.exists(backup) then fs.delete(backup) end
                        fs.delete(legacyPath)
                    else
                        if fs.exists(backup) then fs.move(backup, path) end
                        message = "Could not migrate old app catalog names."
                    end
                else
                    message = "Could not create system app catalog names."
                end
            else
                message = "Old app catalog names could not be parsed."
            end
        end
    end

    local validNames = {}
    for fileName, appName in pairs(names) do
        if type(fileName) == "string" and type(appName) == "string" and appName ~= "" then
            validNames[fileName] = appName
        end
    end
    return validNames
end

local function refreshApps()
    local userFilesDirectory = fs.combine(homeDirectory, "Files")
    fs.makeDir(userFilesDirectory)
    local function moveProfileFolder(source, destination)
        if not fs.exists(source) then return true end
        if not fs.exists(destination) then return pcall(fs.move, source, destination) end
        if not fs.isDir(source) or not fs.isDir(destination) then
            return false, "the destination is not a folder"
        end
        for _, name in ipairs(fs.list(source)) do
            local base, extension = name:match("^(.*)(%.[^%.]+)$")
            if not base then base, extension = name, "" end
            local destinationName = name
            local suffix = 2
            while fs.exists(fs.combine(destination, destinationName)) do
                destinationName = base .. " (" .. suffix .. ")" .. extension
                suffix = suffix + 1
            end
            local moved, moveError = pcall(fs.move,
                fs.combine(source, name), fs.combine(destination, destinationName))
            if not moved then return false, moveError end
        end
        fs.delete(source)
        return true
    end
    for _, directory in ipairs({ "desktop", "Documents", "Downloads", "Audio" }) do
        local legacyDirectory = fs.combine(homeDirectory, directory)
        local destination = fs.combine(userFilesDirectory,
            directory == "desktop" and "Desktop" or directory)
        local moved, moveError = moveProfileFolder(legacyDirectory, destination)
        if not moved then
            message = "Could not move the old " .. directory .. " folder: " .. tostring(moveError)
        end
        if not fs.exists(destination) then fs.makeDir(destination) end
    end

    if recoverySession then
        apps = {}
        if fs.exists(SYSTEM_FILE_BROWSER_PATH) and not fs.isDir(SYSTEM_FILE_BROWSER_PATH) then
            apps[#apps + 1] = { path = SYSTEM_FILE_BROWSER_PATH, name = "File Browser" }
        end
        local recoveryConsole = fs.combine(homeDirectory, "apps", "lua-console.lua")
        if fs.exists(recoveryConsole) and not fs.isDir(recoveryConsole) then
            apps[#apps + 1] = { path = recoveryConsole, name = "Lua Console" }
        end
        apps[#apps + 1] = { path = RECOVERY_PROFILE_INSPECTOR_PATH, name = "Profile Inspector" }
        selected, firstVisible = 1, 1
        if #apps == 0 then message = "System File Browser is not installed." end
        return
    end

    local available = {}
    local catalogNames = loadCatalogNames()

    fs.makeDir(SYSTEM_APP_DIRECTORY)
    for _, name in ipairs(fs.list(SYSTEM_APP_DIRECTORY)) do
        local path = fs.combine(SYSTEM_APP_DIRECTORY, name)
        if isLuaFile(path) and not available[path] then
            table.insert(available, {
                path = path,
                name = catalogNames[name] or displayName(name),
            })
            available[path] = true
        end
    end

    local appDirectory = fs.combine(homeDirectory, "apps")
    fs.makeDir(appDirectory)
    local desktopDirectory = fs.combine(userFilesDirectory, "Desktop")

    local migrationErrors = {}
    for _, name in ipairs(fs.list(homeDirectory)) do
        local legacyPath = fs.combine(homeDirectory, name)
        if name ~= "apps" and name ~= "launcher.lua" and name ~= "app-downloader.lua"
            and isLuaFile(legacyPath) then
            local destination = fs.combine(appDirectory, name)
            if not fs.exists(destination) then
                local moved, moveError = pcall(fs.move, legacyPath, destination)
                if not moved then
                    table.insert(migrationErrors, name .. ": " .. tostring(moveError))
                end
            end
        end
    end

    local otherPaths = {}
    local function addAppsFrom(directory, includeLegacyRoot)
        for _, name in ipairs(fs.list(directory)) do
            local fullPath = fs.combine(directory, name)
            if isLuaFile(fullPath)
                and not available[fullPath]
                and (not includeLegacyRoot or name ~= "launcher.lua" and name ~= "app-downloader.lua"
                    and not fs.exists(fs.combine(appDirectory, name))) then
                table.insert(otherPaths, fullPath)
                available[fullPath] = true
            end
        end
    end
    addAppsFrom(appDirectory, false)
    addAppsFrom(desktopDirectory, false)
    addAppsFrom(homeDirectory, true)
    if settings.alphabetical then
        table.sort(otherPaths, function(first, second)
            return fs.getName(first):lower() < fs.getName(second):lower()
        end)
    end
    for _, path in ipairs(otherPaths) do
        local name = fs.getName(path)
        table.insert(available, {
            path = path,
            name = catalogNames[name] or displayName(name),
        })
    end
    if #migrationErrors > 0 then
        message = "Some old apps could not be moved: " .. table.concat(migrationErrors, "; ")
    end
    apps = available
    if #apps == 0 then
        selected = 1
        firstVisible = 1
        message = "No Lua programs found in " .. displayLauncherPath(homeDirectory) .. "."
        return
    end
    selected = math.min(selected, #apps)
end

local function drawButtons(buttons, row, width, isColor)
    local slotWidth = math.max(1, math.floor(width / #buttons))
    for index, button in ipairs(buttons) do
        local x = (index - 1) * slotWidth + 1
        local buttonWidth = index == #buttons and width - x + 1 or slotWidth
        term.setCursorPos(x, row)
        term.setBackgroundColor(isColor and colors.gray or colors.black)
        term.setTextColor(colors.white)
        term.write(("[" .. button.label .. "]"):sub(1, buttonWidth))
        button.left = x
        button.right = x + buttonWidth - 1
    end
end

local function buttonAt(buttons, x)
    for _, button in ipairs(buttons) do
        if x >= button.left and x <= button.right then return button.action end
    end
end

local function draw()
    local width, height = term.getSize()
    local isColor = term.isColor()
    local textColor = colors.white
    local backgroundColor = colors.black
    local theme = THEMES[settings.theme]
    local highlightColor = isColor and theme.highlight or colors.gray
    local mutedColor = isColor and colors.lightGray or colors.white
    local titleColor = isColor and theme.accent or colors.gray
    local visibleRows = math.max(1, height - 12)
    local firstButtons, secondButtons

    if selected < firstVisible then firstVisible = selected end
    if selected >= firstVisible + visibleRows then
        firstVisible = selected - visibleRows + 1
    end

    term.setBackgroundColor(backgroundColor)
    term.setTextColor(textColor)
    term.clear()
    term.setCursorPos(1, 1)
    term.setBackgroundColor(titleColor)
    term.setTextColor(isColor and colors.black or colors.white)
    term.write(string.rep(" ", width))
    term.setCursorPos(2, 1)
    term.write(("RIFT LAUNCHER"):sub(1, width - 1))
    local rightText = tostring(currentUser) .. "  " .. clockTime()
    if #rightText + 17 <= width then
        term.setCursorPos(width - #rightText, 1)
        term.write(rightText)
    end
    term.setBackgroundColor(backgroundColor)
    term.setCursorPos(2, 2)
    term.setTextColor(mutedColor)
    local countText = "  (" .. #apps .. ")"
    term.write(("YOUR PROGRAMS" .. countText):sub(1, math.max(0, width - 2)))
    term.setCursorPos(1, 3)
    term.setTextColor(isColor and theme.accent or colors.gray)
    term.write(string.rep("-", width))

    local lastVisible = math.min(#apps, firstVisible + visibleRows - 1)
    for index = firstVisible, lastVisible do
        local row = index - firstVisible + 4
        term.setCursorPos(1, row)
        if index == selected then
            term.setBackgroundColor(highlightColor)
            term.setTextColor(textColor)
            term.write((" > " .. apps[index].name .. string.rep(" ", width)):sub(1, width))
            term.setBackgroundColor(backgroundColor)
        else
            term.setTextColor(textColor)
            term.write(("   " .. apps[index].name):sub(1, width))
        end
    end
    if #apps == 0 then
        term.setCursorPos(3, 4)
        term.setTextColor(mutedColor)
        term.write(("No programs yet. Open the App Downloader."):sub(1, math.max(0, width - 2)))
    end
    term.setTextColor(mutedColor)
    if firstVisible > 1 then
        term.setCursorPos(width, 4)
        term.write("^")
    end
    if lastVisible < #apps then
        term.setCursorPos(width, 3 + visibleRows)
        term.write("v")
    end
    if recoverySession then
        firstButtons = { { label = "OPEN FILES", action = "open" } }
        secondButtons = {
            { label = "RECOVERY TOOLS", action = "recovery-tools" },
            { label = "EXIT RECOVERY", action = "exit-recovery" },
        }
    else
        firstButtons = {
            { label = "UPDATE", action = "update" },
            { label = "SETTINGS", action = "settings" },
        }
        secondButtons = {
            { label = "REFRESH", action = "refresh" },
            { label = "ALERTS (" .. #notificationHistory .. ")", action = "alerts" },
        }
        if #tasks > 0 then
            table.insert(secondButtons, { label = "TASKS (" .. #tasks .. ")", action = "tasks" })
        end
    end
    term.setCursorPos(1, height - 5)
    term.setTextColor(isColor and theme.accent or colors.gray)
    term.write(string.rep("-", width))
    drawButtons(firstButtons, height - 2, width, isColor)
    drawButtons(secondButtons, height - 1, width, isColor)

    term.setCursorPos(2, height - 4)
    term.setTextColor(mutedColor)
    local footer = displayLauncherMessage(message)
    if footer == "" then footer = "Click twice or press Enter to open. Ctrl+T for the menu." end
    term.write(footer:sub(1, math.max(0, width - 2)))
    term.setBackgroundColor(backgroundColor)
    term.setTextColor(textColor)
    return firstButtons, secondButtons
end

local function showNotifications()
    local scroll = 0
    while true do
        local width, height = term.getSize()
        local isColor = term.isColor()
        local theme = THEMES[settings.theme]
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(isColor and theme.accent or colors.gray)
        term.setTextColor(isColor and colors.black or colors.white)
        term.write((" NOTIFICATIONS" .. string.rep(" ", width)):sub(1, width))
        term.setBackgroundColor(colors.black)
        local rows = math.max(1, height - 3)
        local total = #notificationHistory
        scroll = math.max(0, math.min(scroll, math.max(0, total - rows)))
        if total == 0 then
            term.setCursorPos(2, 3)
            term.setTextColor(colors.lightGray)
            term.write("Nothing yet.")
        end
        for row = 1, math.min(rows, total) do
            local entry = notificationHistory[total - scroll - row + 1]
            if not entry then break end
            term.setCursorPos(2, row + 2)
            term.setTextColor(colors.lightGray)
            term.write(textutils.formatTime(entry.time, true) .. " ")
            term.setTextColor(colors.white)
            local used = #textutils.formatTime(entry.time, true) + 2
            term.write(entry.text:sub(1, math.max(0, width - used - 1)))
        end
        term.setCursorPos(2, height)
        term.setTextColor(colors.lightGray)
        term.write(("Up/Down scroll   C clear   any other key closes"):sub(1, width - 2))
        local event, button = os.pullEventRaw()
        if event == "key" then
            if button == keys.up then
                scroll = scroll + 1
            elseif button == keys.down then
                scroll = scroll - 1
            elseif button == keys.c then
                for index = #notificationHistory, 1, -1 do notificationHistory[index] = nil end
            else
                return
            end
        elseif event == "mouse_scroll" then
            scroll = scroll - button
        elseif event == "mouse_click" then
            return
        end
    end
end

local function waitForReturn(waitForKey)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.lightGray)
    if waitForKey then
        print("")
        print("Press any key to return to Rift Launcher.")
        while true do
            local event = os.pullEventRaw()
            if event == "key" or event == "mouse_click" then return end
        end
    end
    sleep(.5)
end

local function updateSelected()
    local app = apps[selected]
    if not app then
        message = "Select an available program first."
        return
    end

    if not fs.exists(DOWNLOADER_PATH) then
        local downloaded, downloadError = installDownloader()
        if not downloaded then
            message = downloadError
            return
        end
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    nextTaskName = "Update"
    local ok, result = runClosable(os.run, _ENV, DOWNLOADER_PATH, "update", fs.getName(app.path), homeDirectory)
    if not ok then
        printError("Could not run the app downloader: " .. tostring(result))
    elseif result == false then
        printError("The app downloader did not complete successfully.")
    end
    waitForReturn(not ok or result == false)
    refreshApps()
    message = ""
end

local function isInHomeDirectory(path)
    local normalizedPath = path:gsub("^/+", ""):gsub("/+$", "")
    local normalizedHome = homeDirectory:gsub("^/+", ""):gsub("/+$", "")
    return normalizedPath == normalizedHome
        or normalizedPath:sub(1, #normalizedHome + 1) == normalizedHome .. "/"
end

-- os.run reports failures through the real global printError, so hook both it and ours.
local function capturePrintError(sink)
    local previousGlobal = _G.printError
    local previousLocal = printError
    local function hook(text)
        sink(tostring(text))
        previousGlobal(text)
    end
    _G.printError = hook
    printError = hook
    return function()
        _G.printError = previousGlobal
        printError = previousLocal
    end
end

