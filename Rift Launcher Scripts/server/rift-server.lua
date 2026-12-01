local PROTOCOL = "rift_jobs_v1"
local ACCOUNT_PROTOCOL = "rift_account_v1"
local SERVER_DOMAIN = "rift.local"
local MARKET_PROTOCOL = "order_system_v1"
local MAIL_PROTOCOL = "rift_mail_v1"
local CASINO_PROTOCOL = "rift_casino_wallet_v1"
local DATA_FILE = "jobs.db"
local BACKUP_FILE = "jobs.db.bak"
local TEMP_FILE = "jobs.db.tmp"
local ACCOUNTS_FILE = "accounts.db"
local ACCOUNTS_BACKUP_FILE = "accounts.db.bak"
local ACCOUNTS_TEMP_FILE = "accounts.db.tmp"
local WEB_SESSIONS_FILE = "web-sessions.db"
local WEB_SESSIONS_BACKUP_FILE = "web-sessions.db.bak"
local WEB_SESSIONS_TEMP_FILE = "web-sessions.db.tmp"
local state
local sessions = {}
local webSessions = {}
local webSessionsStorageFault = false
local handleJobsRequest
local cleanupJobs
local handleMarketRequest
local getMarketDashboardStats
local cleanupMarketOrders
local handleMailRequest
local getMailStats
local handleCasinoRequest
local getCasinoStats
local serverWifi
local senderRoutes = {}

local function logValue(value)
    if type(value) ~= "string" then return "<invalid>" end
    return value:gsub("%c", "?"):sub(1, 80)
end

local function logEvent(event, details)
    local timestamp = os.date("!%Y-%m-%d %H:%M:%S", math.floor(os.epoch("utc") / 1000))
    print("[" .. timestamp .. " UTC] " .. event .. (details and " | " .. details or ""))
end

local function validWanAddress(address)
    if type(address) ~= "string" then return false end
    local first, second, third, fourth = address:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not first then return false end
    for _, octet in ipairs({ first, second, third, fourth }) do
        local value = tonumber(octet)
        if #octet > 3 or not value or value > 255 or tostring(value) ~= octet then
            return false
        end
    end
    return true
end

local function networkSend(recipient, message, protocol)
    if not serverWifi then
        logEvent("REPLY FAILED", "Wi-Fi is not connected")
        return false, "The Rift Wi-Fi transport is not connected."
    end
    local route = senderRoutes[recipient]
    if not route then
        logEvent("REPLY FAILED", "No Wi-Fi reply route")
        return false, "No Wi-Fi reply route."
    end
    message.riftService = protocol
    message.riftSession = route.session
    route.response = message
    return true
end

local function networkReceive(request)
    if type(request) ~= "table" or type(request.body) ~= "table" then
        logEvent("PACKET IGNORED", "Invalid packet or message")
        return nil
    end
    local service, session = request.body.riftService, request.body.riftSession
    if service ~= ACCOUNT_PROTOCOL and service ~= PROTOCOL and service ~= MARKET_PROTOCOL
        and service ~= MAIL_PROTOCOL and service ~= CASINO_PROTOCOL then
        logEvent("PACKET IGNORED", "Unknown service: " .. logValue(service))
        return nil
    end
    if type(session) ~= "string" or #session < 1 or #session > 64
        or not session:match("^[%w%-]+$") then
        logEvent("PACKET IGNORED", "Invalid session")
        return nil
    end
    local lan = request.fromLan
    if type(lan) ~= "string" or lan == "" then
        logEvent("PACKET IGNORED", "Missing sender address")
        return nil
    end
    local wan = request.fromWan
    if not validWanAddress(wan) then
        logEvent("PACKET IGNORED", "Invalid sender WAN address")
        return nil
    end
    if wan == serverWifi.getWanIP() then wan = nil end
    local address = wan and (wan .. "/" .. lan) or lan
    local senderId = address .. "/" .. session
    senderRoutes[senderId] = {
        wan = wan, lan = lan, address = address, session = session,
    }
    logEvent("REQUEST", logValue(service) .. " " .. logValue(request.body.type)
        .. " from " .. logValue(address))
    return senderId, request.body, service
end

local function setupServerWifi()
    logEvent("STARTUP", "Loading Wi-Fi module")
    local ok, wifi = pcall(require, "wifi")
    if not ok or type(wifi) ~= "table" then
        return false, "The wifi Lua module is not available."
    end
    local router = peripheral and peripheral.find and peripheral.find("wifi_router")
    local ssid, password = "Rift", ""
    local configPath = "/rift/network.json"
    if fs.exists(configPath) then
        if fs.isDir(configPath) then return false, "Wi-Fi settings path is a directory." end
        local file, openError = fs.open(configPath, "r")
        if not file then return false, "Could not read Wi-Fi settings: " .. tostring(openError) end
        local contents = file.readAll()
        file.close()
        local parsed, saved = pcall(textutils.unserialize, contents)
        if not parsed or type(saved) ~= "table" then
            return false, "Wi-Fi settings are not valid JSON."
        end
        if type(saved.ssid) == "string" and saved.ssid ~= "" then ssid = saved.ssid end
        if type(saved.password) == "string" then password = saved.password end
        logEvent("WIFI", "Loaded saved network configuration")
    end
    if router then
        if type(wifi.configureWifi) == "function" then
            logEvent("WIFI", "Configuring attached router")
            local configured, configureError = wifi.configureWifi(ssid, password)
            if configured == false then
                return false, "Could not configure the Wi-Fi router: "
                    .. tostring(configureError or "unknown error")
            end
        end
    end
    logEvent("WIFI", "Connecting to " .. logValue(ssid))
    local connected, connectWarning = wifi.connect(ssid, password)
    if not connected then
        return false, connectWarning or "Could not connect to the Rift Wi-Fi network."
    end
    if connectWarning then
        logEvent("WIFI WARNING", logValue(tostring(connectWarning)))
    end
    if type(wifi.registerDomain) ~= "function" then
        return false, "The wifi module cannot register a server domain."
    end

    local lanIP = type(wifi.getIP) == "function" and wifi.getIP() or nil
    local wanIP = type(wifi.getWanIP) == "function" and wifi.getWanIP() or nil
    logEvent("WIFI", "Connected | LAN " .. logValue(lanIP) .. " | WAN " .. logValue(wanIP))
    logEvent("WIFI", "Registering domain " .. SERVER_DOMAIN)
    local registered, registerResult, registerError = pcall(wifi.registerDomain, SERVER_DOMAIN)
    if not registered or registerResult == false then
        return false, "Could not register " .. SERVER_DOMAIN .. ": "
            .. tostring(registerResult == false and registerError or registerResult)
    end
    if registerError then
        logEvent("WIFI WARNING", logValue(tostring(registerError)))
    end
    serverWifi = wifi
    logEvent("WIFI", "Domain registered")
    return true
end

local function openModems()
    logEvent("STARTUP", "Checking for a modem")
    local found = false
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            found = true
        end
    end
    if not found then
        logEvent("STARTUP FAILED", "No modem attached")
        error("Attach a modem before starting the combined Rift server.")
    end

    local connected, networkError = setupServerWifi()
    if not connected then
        logEvent("STARTUP FAILED", "Wi-Fi connection failed: " .. logValue(tostring(networkError)))
        error("Wi-Fi server connection failed: " .. tostring(networkError or "unknown error"), 0)
    end
end

local function readState(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    if not file then return nil end
    local contents = file.readAll()
    file.close()
    local ok, saved = pcall(textutils.unserialize, contents)
    if ok and type(saved) == "table" and type(saved.jobs) == "table" then
        return saved
    end
end

local function readAccounts(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    if not file then return nil end
    local contents = file.readAll()
    file.close()
    local ok, saved = pcall(textutils.unserialize, contents)
    if ok and type(saved) == "table" and type(saved.accounts) == "table" then
        return saved.accounts
    end
end

local function validateAccounts(accounts)
    if type(accounts) ~= "table" then
        error("Saved Rift account data is invalid; refusing to overwrite it.")
    end
    for username, account in pairs(accounts) do
        if type(username) ~= "string" or type(account) ~= "table"
            or type(account.username) ~= "string" or account.username:lower() ~= username
            or #account.username < 3 or #account.username > 24
            or not account.username:match("^[%w_-]+$") or type(account.password) ~= "string"
            or #account.password < 1 or #account.password > 128 then
            error("Saved Rift account data is invalid; refusing to overwrite it.")
        end
    end
    return accounts
end

local function loadState()
    local loaded
    if fs.exists(DATA_FILE) or fs.exists(BACKUP_FILE) then
        loaded = readState(DATA_FILE) or readState(BACKUP_FILE)
        if not loaded then error("Could not read saved Jobs data; refusing to overwrite it.") end
    else
        loaded = { nextId = 1, jobs = {} }
    end
    loaded.nextId = type(loaded.nextId) == "number" and loaded.nextId or 1
    loaded.jobs = type(loaded.jobs) == "table" and loaded.jobs or {}

    local hasEmbeddedAccounts = loaded.accounts ~= nil
    local accountFileExists = fs.exists(ACCOUNTS_FILE) or fs.exists(ACCOUNTS_BACKUP_FILE)
    if accountFileExists then
        local accounts = readAccounts(ACCOUNTS_FILE) or readAccounts(ACCOUNTS_BACKUP_FILE)
        if not accounts then
            error("Could not read saved Rift account data; refusing to overwrite it.")
        end
        loaded.accounts = validateAccounts(accounts)
    else
        local legacyAccounts = loaded.accounts
        if legacyAccounts == nil then legacyAccounts = {} end
        loaded.accounts = validateAccounts(legacyAccounts)
    end
    for _, job in ipairs(loaded.jobs) do
        if type(job.id) == "number" then loaded.nextId = math.max(loaded.nextId, job.id + 1) end
    end
    return loaded, hasEmbeddedAccounts
end

local previousJobsSaveError
local function logJobsSaveError(message)
    if message ~= previousJobsSaveError then logEvent("STATE FAILED", message) end
    previousJobsSaveError = message
end

local function saveState()
    local file = fs.open(TEMP_FILE, "w")
    if not file then
        logJobsSaveError("Could not create the temporary Jobs data file")
        return false, "Could not create the temporary Jobs data file."
    end
    file.write(textutils.serialize({
        nextId = state.nextId,
        jobs = state.jobs,
    }))
    file.close()

    if fs.exists(BACKUP_FILE) then fs.delete(BACKUP_FILE) end
    if fs.exists(DATA_FILE) then fs.move(DATA_FILE, BACKUP_FILE) end
    local ok, saveError = pcall(fs.move, TEMP_FILE, DATA_FILE)
    if not ok then
        if fs.exists(BACKUP_FILE) and not fs.exists(DATA_FILE) then fs.move(BACKUP_FILE, DATA_FILE) end
        logJobsSaveError("Could not save Jobs data: " .. logValue(tostring(saveError)))
        return false, "Could not save Jobs data: " .. tostring(saveError)
    end
    if fs.exists(BACKUP_FILE) then fs.delete(BACKUP_FILE) end
    previousJobsSaveError = nil
    logEvent("STATE SAVED", "Jobs")
    return true
end

local function saveAccounts()
    local file = fs.open(ACCOUNTS_TEMP_FILE, "w")
    if not file then
        logEvent("STATE FAILED", "Could not create the temporary Rift account data file")
        return false, "Could not create the temporary Rift account data file."
    end
    file.write(textutils.serialize({ accounts = state.accounts }))
    file.close()

    if fs.exists(ACCOUNTS_BACKUP_FILE) then fs.delete(ACCOUNTS_BACKUP_FILE) end
    if fs.exists(ACCOUNTS_FILE) then fs.move(ACCOUNTS_FILE, ACCOUNTS_BACKUP_FILE) end
    local ok, saveError = pcall(fs.move, ACCOUNTS_TEMP_FILE, ACCOUNTS_FILE)
    if not ok then
        if fs.exists(ACCOUNTS_BACKUP_FILE) and not fs.exists(ACCOUNTS_FILE) then
            fs.move(ACCOUNTS_BACKUP_FILE, ACCOUNTS_FILE)
        end
        logEvent("STATE FAILED", "Could not save account data: " .. logValue(tostring(saveError)))
        return false, "Could not save Rift account data: " .. tostring(saveError)
    end
    if fs.exists(ACCOUNTS_BACKUP_FILE) then fs.delete(ACCOUNTS_BACKUP_FILE) end
    logEvent("STATE SAVED", "Accounts")
    return true
end

local function loadWebSessions()
    local path = WEB_SESSIONS_FILE
    if not fs.exists(path) then
        if not fs.exists(WEB_SESSIONS_BACKUP_FILE) then return end
        path = WEB_SESSIONS_BACKUP_FILE
    end
    local file, openError = fs.open(path, "r")
    if not file then error("Could not read web sessions: " .. tostring(openError), 0) end
    local contents = file.readAll()
    file.close()
    local ok, saved = pcall(textutils.unserialize, contents)
    if not ok or type(saved) ~= "table" or saved.version ~= 1 or type(saved.sessions) ~= "table" then
        error("Saved web sessions are invalid; refusing to overwrite them.", 0)
    end
    local count = 0
    for id, username in pairs(saved.sessions) do
        count = count + 1
        if count > 4096 or type(id) ~= "string" or #id < 3 or #id > 320 or id:find("%c")
            or type(username) ~= "string" or #username > 24
            or not state.accounts[username:lower()]
            or state.accounts[username:lower()].username ~= username then
            error("Saved web sessions are invalid; refusing to overwrite them.", 0)
        end
    end
    webSessions = saved.sessions
    for id, username in pairs(webSessions) do sessions[id] = username end
    if path == WEB_SESSIONS_BACKUP_FILE then
        fs.move(WEB_SESSIONS_BACKUP_FILE, WEB_SESSIONS_FILE)
    elseif fs.exists(WEB_SESSIONS_BACKUP_FILE) then
        fs.delete(WEB_SESSIONS_BACKUP_FILE)
    end
end

local function saveWebSessions()
    if webSessionsStorageFault then
        return false, "Web session storage needs server restart and recovery."
    end
    local ok, err = pcall(function()
        local file, openError = fs.open(WEB_SESSIONS_TEMP_FILE, "w")
        if not file then error("Could not create temporary file: " .. tostring(openError), 0) end
        file.write(textutils.serialize({ version = 1, sessions = webSessions }))
        file.close()
        if fs.exists(WEB_SESSIONS_BACKUP_FILE) then fs.delete(WEB_SESSIONS_BACKUP_FILE) end
        if fs.exists(WEB_SESSIONS_FILE) then fs.move(WEB_SESSIONS_FILE, WEB_SESSIONS_BACKUP_FILE) end
        local moved, moveError = pcall(fs.move, WEB_SESSIONS_TEMP_FILE, WEB_SESSIONS_FILE)
        if not moved then
            if fs.exists(WEB_SESSIONS_BACKUP_FILE) then
                local restored, restoreError = pcall(fs.move, WEB_SESSIONS_BACKUP_FILE, WEB_SESSIONS_FILE)
                if not restored then
                    webSessionsStorageFault = true
                    error("Could not restore web session backup: " .. tostring(restoreError), 0)
                end
            end
            error(moveError, 0)
        end
    end)
    if not ok then
        logEvent("STATE FAILED", "Could not save web sessions: " .. logValue(tostring(err)))
        return false, "Could not save the web session."
    end
    local cleaned, cleanupError = pcall(function()
        if fs.exists(WEB_SESSIONS_BACKUP_FILE) then fs.delete(WEB_SESSIONS_BACKUP_FILE) end
    end)
    if not cleaned then
        logEvent("STATE WARNING", "Could not remove web session backup: " .. logValue(tostring(cleanupError)))
    end
    return true
end

local function setSession(senderId, username)
    local route = senderRoutes[senderId]
    if (route and route.web) or webSessions[senderId] then
        if #senderId > 320 or senderId:find("%c") then
            return false, "The web session address is invalid."
        end
        if username and not webSessions[senderId] then
            local count = 0
            for _ in pairs(webSessions) do count = count + 1 end
            if count >= 4096 then return false, "Web session storage is full." end
        end
        local previous = webSessions[senderId]
        webSessions[senderId] = username
        local saved, saveError = saveWebSessions()
        if not saved then
            webSessions[senderId] = previous
            return false, saveError
        end
    end
    sessions[senderId] = username
    return true
end

local function sendError(senderId, message, protocol)
    networkSend(senderId, { type = "error", message = message }, protocol or ACCOUNT_PROTOCOL)
end

local requestLimits = {}
local loginSenderLimits = {}
local loginAccountLimits = {}

local function rateBucket(buckets, key, window, create)
    local now = os.clock()
    local bucket = buckets[key]
    if bucket and now - bucket.started >= window then
        buckets[key] = nil
        bucket = nil
    end
    if not bucket and create then
        local count = 0
        for existingKey, existing in pairs(buckets) do
            if now - existing.started >= window then
                buckets[existingKey] = nil
            else
                count = count + 1
            end
        end
        if count >= 4096 then return nil end
        bucket = { started = now, count = 0 }
        buckets[key] = bucket
    end
    return bucket
end

local function rateLimited(buckets, key, limit, window)
    local bucket = rateBucket(buckets, key, window, false)
    return bucket and bucket.count >= limit
end

local function recordRate(buckets, key, window)
    local bucket = rateBucket(buckets, key, window, true)
    if not bucket then return false end
    bucket.count = bucket.count + 1
    return true
end

local function accountKey(username)
    if type(username) ~= "string" or #username > 128 then return nil end
    local cleaned = username:match("^%s*(.-)%s*$")
    if #cleaned < 3 or #cleaned > 24 or cleaned:find("%c") then return nil end
    if not cleaned or not cleaned:match("^[%w_-]+$") then return nil end
    return cleaned:lower(), cleaned
end

local function findAccount(identifier)
    if type(identifier) ~= "string" or #identifier > 128 then return nil end
    local cleaned = identifier:match("^%s*(.-)%s*$")
    local key = accountKey(cleaned)
    if key then return state.accounts[key] end
    if #cleaned ~= 36 then return nil end
    cleaned = cleaned:lower()
    for _, account in pairs(state.accounts) do
        local uuid = account.uuid
        if type(uuid) == "string" and uuid:lower() == cleaned then return account end
    end
end

local function newAccountUuid(used)
    while true do
        local parts = {}
        for index = 1, 32 do
            local digit = index == 13 and 4 or (index == 17 and math.random(8, 11) or math.random(0, 15))
            parts[index] = string.format("%x", digit)
        end
        local uuid = table.concat(parts, "", 1, 8) .. "-" .. table.concat(parts, "", 9, 12)
            .. "-" .. table.concat(parts, "", 13, 16) .. "-" .. table.concat(parts, "", 17, 20)
            .. "-" .. table.concat(parts, "", 21, 32)
        if not used[uuid] then return uuid end
    end
end

local function accountUuids()
    local used = {}
    for _, account in pairs(state.accounts) do
        if account.data ~= nil and type(account.data) ~= "table" then
            error("Saved Rift account data is invalid; refusing to overwrite it.")
        end
        local legacyUuid = account.data and account.data["system:uuid"]
        local uuid = account.uuid
        if uuid == nil then uuid = legacyUuid end
        if account.uuid ~= nil and legacyUuid ~= nil
            and (type(account.uuid) ~= "string" or type(legacyUuid) ~= "string"
                or account.uuid:lower() ~= legacyUuid:lower()) then
            error("Saved Rift account UUIDs conflict; refusing to overwrite them.")
        end
        if uuid ~= nil then
            if type(uuid) ~= "string" or #uuid ~= 36
                or not uuid:lower():match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")
                or used[uuid:lower()] then
                error("Saved Rift account UUID is invalid or duplicated; refusing to overwrite it.")
            end
            used[uuid:lower()] = true
        end
    end
    return used
end

local function registerAccount(senderId, message, protocol)
    local key, username = accountKey(message.username)
    local password = message.password
    if not key then
        return sendError(senderId, "Username must be 3-24 letters, numbers, underscores, or dashes.", protocol)
    end
    if type(password) ~= "string" or #password < 1 or #password > 128 then
        return sendError(senderId, "Password must be 1 to 128 characters.", protocol)
    end
    if state.accounts[key] then
        return sendError(senderId, "That Rift username is already registered.", protocol)
    end

    state.accounts[key] = { username = username, password = password, uuid = newAccountUuid(accountUuids()) }
    local saved, saveError = saveAccounts()
    if not saved then
        state.accounts[key] = nil
        return sendError(senderId, saveError, protocol)
    end
    local sessionSaved, sessionError = setSession(senderId, username)
    if not sessionSaved then
        return sendError(senderId, "Account created, but sign-in failed: " .. sessionError, protocol)
    end
    networkSend(senderId, { type = "authenticated", username = username }, protocol or ACCOUNT_PROTOCOL)
end

local function persistAccountMigration(legacyAccountsEmbedded)
    local accountsFileExists = fs.exists(ACCOUNTS_FILE) or fs.exists(ACCOUNTS_BACKUP_FILE)
    local changed = false
    local used = accountUuids()
    for _, account in pairs(state.accounts) do
        if not account.data then account.data = {}; changed = true end
        local data = account.data
        if account.uuid == nil and data["system:uuid"] ~= nil then
            account.uuid = data["system:uuid"]
            changed = true
        end
        if account.uuid == nil then
            local uuid = newAccountUuid(used)
            account.uuid = uuid
            used[uuid] = true
            changed = true
        end
        if data["system:uuid"] ~= nil or data["system:username"] ~= nil then
            data["system:uuid"] = nil
            data["system:username"] = nil
            changed = true
        end
        local oldSystemKeys = {}
        for dataKey in pairs(data) do
            if type(dataKey) == "string" and dataKey:sub(1, 7):lower() == "system:"
                and dataKey ~= "system:uuid" and dataKey ~= "system:username" then
                oldSystemKeys[#oldSystemKeys + 1] = dataKey
            end
        end
        for _, dataKey in ipairs(oldSystemKeys) do
            local subkey = dataKey:sub(8)
            if subkey ~= "" then
                local prefix = (subkey == "deliveryAddresses" or subkey == "providerAddress")
                    and "market:" or "legacy-system:"
                local target = prefix .. subkey
                if data[target] ~= nil then
                    error("Cannot migrate account data: both " .. dataKey .. " and " .. target .. " exist.")
                end
                data[target] = data[dataKey]
                data[dataKey] = nil
                changed = true
            end
        end
    end
    if not accountsFileExists or changed then
        local saved, saveError = saveAccounts()
        if not saved then error(saveError, 0) end
    end
    if not accountsFileExists or legacyAccountsEmbedded then
        local saved, saveError = saveState()
        if not saved then error(saveError, 0) end
    end
end

local function loginAccount(senderId, message, protocol)
    local account = findAccount(message.username)
    local accountId = account and account.username:lower()
    if rateLimited(loginSenderLimits, senderRoutes[senderId].address, 5, 60)
        or (accountId and rateLimited(loginAccountLimits, accountId, 10, 60)) then
        return sendError(senderId, "Too many sign-in attempts. Try again later.", protocol)
    end
    if not account or type(message.password) ~= "string"
        or account.password ~= message.password then
        local recorded = recordRate(loginSenderLimits, senderRoutes[senderId].address, 60)
        if accountId then recorded = recordRate(loginAccountLimits, accountId, 60) and recorded end
        if not recorded then
            return sendError(senderId, "Too many sign-in attempts. Try again later.", protocol)
        end
        return sendError(senderId, "Username or password is incorrect.", protocol)
    end
    local sessionSaved, sessionError = setSession(senderId, account.username)
    if not sessionSaved then return sendError(senderId, sessionError, protocol) end
    networkSend(senderId, { type = "authenticated", username = account.username }, protocol or ACCOUNT_PROTOCOL)
end

local function lookupAccount(senderId, message, protocol)
    if not sessions[senderId] then
        return sendError(senderId, "Sign in to your Rift account first.", protocol)
    end
    if type(message.identifier) ~= "string" or #message.identifier > 128 then
        return sendError(senderId, "Enter a valid username or UUID.", protocol)
    end
    local account = findAccount(message.identifier)
    if not account then return sendError(senderId, "Rift account not found.", protocol) end
    networkSend(senderId, {
        type = "account_lookup", username = account.username, uuid = account.uuid,
    }, protocol or ACCOUNT_PROTOCOL)
end

local function accountDataWithinLimits(data)
    local remainingBytes, remainingValues = 131072, 4096
    local active = {}
    local function inspect(value, depth)
        remainingValues = remainingValues - 1
        if remainingValues < 0 or depth > 16 then return false end
        local valueType = type(value)
        if valueType == "string" then
            remainingBytes = remainingBytes - (#value * 4 + 8)
        elseif valueType == "number" then
            if value ~= value or value == math.huge or value == -math.huge then return false end
            remainingBytes = remainingBytes - 32
        elseif valueType == "boolean" then
            remainingBytes = remainingBytes - 8
        elseif valueType == "table" then
            if active[value] then return false end
            active[value] = true
            remainingBytes = remainingBytes - 8
            for key, item in pairs(value) do
                local keyType = type(key)
                if keyType ~= "string" and keyType ~= "number" and keyType ~= "boolean" then return false end
                if not inspect(key, depth + 1) or not inspect(item, depth + 1) then return false end
            end
            active[value] = nil
        else
            return false
        end
        return remainingBytes >= 0
    end
    local entries = 0
    for key, value in pairs(data) do
        entries = entries + 1
        if entries > 128 or type(key) ~= "string"
            or not inspect(key, 0) or not inspect(value, 0) then return false end
    end
    return true
end

local function handleAccountData(senderId, message, protocol)
    local username = sessions[senderId]
    local account = username and state.accounts[username:lower()]
    if not account then return sendError(senderId, "Sign in to your Rift account first.", protocol) end
    if type(message.key) ~= "string" or #message.key < 1 or #message.key > 64
        or message.key:find("[:%c]") or type(message.subkey) ~= "string"
        or #message.subkey < 1 or #message.subkey > 64 or message.subkey:find("[:%c]") then
        return sendError(senderId, "Key and subkey must be 1-64 characters without colons or control characters.", protocol)
    end
    if message.key:lower() == "system" then
        if message.key ~= "system" or message.type ~= "get_data"
            or (message.subkey ~= "username" and message.subkey ~= "uuid") then
            return sendError(senderId, "The system account data namespace is read-only and reserved.", protocol)
        end
    end

    local dataKey = message.key .. ":" .. message.subkey
    if message.type == "get_data" then
        local value
        if message.key == "system" then
            value = account[message.subkey]
        else
            value = account.data and account.data[dataKey]
        end
        return networkSend(senderId, {
            type = "account_data", key = message.key, subkey = message.subkey,
            value = value, found = value ~= nil,
        }, protocol or ACCOUNT_PROTOCOL)
    end

    local valueType = type(message.value)
    if valueType ~= "nil" and valueType ~= "string" and valueType ~= "number"
        and valueType ~= "boolean" and valueType ~= "table" then
        return sendError(senderId, "Unsupported account data value.", protocol)
    end
    local previousData = account.data
    account.data = account.data or {}
    local previousValue = account.data[dataKey]
    account.data[dataKey] = message.value
    if message.value ~= nil and not accountDataWithinLimits(account.data) then
        account.data[dataKey] = previousValue
        account.data = previousData
        return sendError(senderId, "Account data is invalid or exceeds storage limits.", protocol)
    end
    local ok, saved, saveError = pcall(saveAccounts)
    if not ok or not saved then
        account.data[dataKey] = previousValue
        account.data = previousData
        return sendError(senderId, ok and saveError or tostring(saved), protocol)
    end
    networkSend(senderId, { type = "account_data_saved", key = message.key, subkey = message.subkey },
        protocol or ACCOUNT_PROTOCOL)
end

local function handleAccountRequest(senderId, message, protocol)
    if type(message) ~= "table" or type(message.type) ~= "string" then
        return sendError(senderId, "Invalid Rift account request.", protocol)
    end
    if message.type == "register" then return registerAccount(senderId, message, protocol) end
    if message.type == "login" then return loginAccount(senderId, message, protocol) end
    if message.type == "lookup" then return lookupAccount(senderId, message, protocol) end
    if message.type == "get_data" or message.type == "set_data" then
        return handleAccountData(senderId, message, protocol)
    end
    if message.type == "logout" then
        local saved, saveError = setSession(senderId, nil)
        if not saved then return sendError(senderId, saveError, protocol) end
        return networkSend(senderId, { type = "logged_out" }, protocol or ACCOUNT_PROTOCOL)
    end
    sendError(senderId, "The Rift account endpoint only accepts account requests.", protocol)
end

local startedAt = os.clock()
local requestsByService = { login = 0, jobs = 0, market = 0, mail = 0, casino = 0 }
local lastRequest = "Waiting for network requests"
local monitorErrors = {}

local function drawServerStatus()
    local width, height = term.getSize()
    local text = "SERVER ONLINE"
    term.setBackgroundColor(colors.black)
    term.setTextColor(term.isColor() and colors.lime or colors.white)
    term.clear()
    term.setCursorPos(math.max(1, math.floor((width - #text) / 2) + 1),
        math.max(1, math.floor((height + 1) / 2)))
    term.write(text)
    term.setBackgroundColor(colors.black)
end

local function drawDashboard()
    local width, height = term.getSize()
    local color = term.isColor()
    local background = colors.black
    local foreground = colors.white
    local accent = color and colors.cyan or colors.white
    local panel = color and colors.blue or colors.gray
    local muted = color and colors.lightGray or colors.white
    local good = color and colors.lime or colors.white
    local warning = color and colors.yellow or colors.white

    local function lineAt(column, row, text, textColor, fill, cellWidth)
        if row < 1 or row > height then return end
        local available = math.min(cellWidth or (width - column + 1), width - column + 1)
        if available < 1 then return end
        term.setCursorPos(column, row)
        term.setBackgroundColor(fill or background)
        term.setTextColor(textColor or foreground)
        local content = tostring(text):sub(1, available)
        term.write(content .. string.rep(" ", math.max(0, available - #content)))
    end

    local function line(row, text, textColor, fill)
        lineAt(1, row, text, textColor, fill)
    end

    local function section(column, row, title, cellWidth)
        lineAt(column, row, " " .. title, foreground, panel, cellWidth)
    end

    local market = getMarketDashboardStats()
    local casino = getCasinoStats()
    local openCount, activeCount, completedCount = 0, 0, 0
    for _, job in ipairs(state.jobs) do
        if job.status == "open" then
            openCount = openCount + 1
        elseif job.status == "claimed" or job.status == "review" then
            activeCount = activeCount + 1
        elseif job.status == "completed" then
            completedCount = completedCount + 1
        end
    end

    local sessionCount = 0
    for _ in pairs(sessions) do sessionCount = sessionCount + 1 end

    term.setBackgroundColor(background)
    term.setTextColor(foreground)
    term.clear()
    line(1, " RIFT SERVER  /  JOBS + MARKET + MAIL + CASINO", foreground, accent)
    line(2, " ONLINE  |  COMPUTER #" .. os.getComputerID()
        .. "  |  UP " .. string.format("%02d:%02d", math.floor((os.clock() - startedAt) / 60),
            math.floor((os.clock() - startedAt) % 60)), muted)

    if width < 40 or height < 15 then
        if height <= 7 then
            line(3, "Jobs " .. openCount .. " open / " .. activeCount .. " active", good)
            line(4, "Market " .. market.activeOrders .. " orders / "
                .. market.liveProducts .. " products", good)
            if height >= 5 then
                line(5, "Users " .. sessionCount .. " / chips " .. casino.totalChips, muted)
            end
            if height >= 6 then
                line(6, "Last: " .. lastRequest, muted)
            end
            if height >= 7 then
                line(7, "RIFT SERVER  |  Ctrl+T to stop", muted)
            end
            term.setBackgroundColor(background)
            return
        end
        section(1, 4, "JOBS", width)
        line(5, " Open " .. openCount .. "  |  Active " .. activeCount
            .. "  |  Done " .. completedCount, good)
        section(1, 6, "MARKET", width)
        line(7, " Orders " .. market.activeOrders .. "  |  Products "
            .. market.liveProducts .. "/" .. market.totalProducts, good)
        line(8, " Done " .. market.completedOrders .. "  |  Cancelled "
            .. market.cancelledOrders, muted)
        section(1, 9, "RIFT ACCOUNTS + CASINO", width)
        line(10, " Signed in " .. sessionCount .. "  |  Wallets " .. casino.wallets, good)
        line(11, " Chips in play " .. casino.totalChips, muted)
        if height >= 13 then
            line(12, " Last: " .. lastRequest, muted)
        end
        if height >= 14 then
            section(1, 13, "RECENT ACTIVITY", width)
            local row = 14
            local jobIndex, orderIndex = #state.jobs, 1
            while row < height and (jobIndex > 0 or orderIndex <= #market.recentOrders) do
                if jobIndex > 0 then
                    local job = state.jobs[jobIndex]
                    line(row, "J #" .. job.id .. " " .. job.status:upper() .. " " .. job.title,
                        job.status == "open" and good or warning)
                    jobIndex = jobIndex - 1
                    row = row + 1
                end
                if orderIndex <= #market.recentOrders and row < height then
                    local order = market.recentOrders[orderIndex]
                    line(row, "M #" .. order.id .. " " .. order.status:upper(), muted)
                    orderIndex = orderIndex + 1
                    row = row + 1
                end
            end
        end
        if height >= 14 then
            for name, monitorError in pairs(monitorErrors) do
                line(height - 1, " Monitor " .. name .. " error: " .. monitorError, warning)
                break
            end
        end
        if height >= 13 then
            line(height, " RIFT SERVER  |  Ctrl+T to stop", muted)
        end
        term.setBackgroundColor(background)
        return
    end

    local jobsColumnWidth = math.max(1, math.floor(width / 2))
    local marketColumn = jobsColumnWidth + 1
    local marketColumnWidth = width - jobsColumnWidth
    if width >= 40 then
        section(1, 4, "JOBS", jobsColumnWidth)
        section(marketColumn, 4, "MARKET", marketColumnWidth)
        lineAt(1, 5, " Open " .. openCount .. "  |  Active " .. activeCount
            .. "  |  Done " .. completedCount, good, nil, jobsColumnWidth)
        lineAt(marketColumn, 5, " Orders " .. market.activeOrders
            .. " active  |  Products " .. market.liveProducts .. "/" .. market.totalProducts,
            good, nil, marketColumnWidth)
        lineAt(1, 6, " Signed in: " .. sessionCount, muted, nil, jobsColumnWidth)
        lineAt(marketColumn, 6, " Done " .. market.completedOrders
            .. "  |  Cancelled " .. market.cancelledOrders, muted, nil, marketColumnWidth)
        lineAt(1, 7, " Casino wallets " .. casino.wallets
            .. "  |  Chips " .. casino.totalChips, good, nil, jobsColumnWidth)
    else
        section(1, 4, "JOBS", width)
        line(5, " Open " .. openCount .. "  Active " .. activeCount
            .. "  Done " .. completedCount, good)
        line(6, " Signed in: " .. sessionCount, muted)
        section(1, 7, "MARKET", width)
        line(8, " Active orders: " .. market.activeOrders
            .. "  Products: " .. market.liveProducts .. "/" .. market.totalProducts, good)
        line(9, " Completed: " .. market.completedOrders
            .. "  Cancelled: " .. market.cancelledOrders, muted)
        line(10, "Casino: " .. casino.wallets .. " wallets / " .. casino.totalChips .. " chips", good)
    end

    local endpointRow = width >= 40 and 9 or 12
    section(1, endpointRow, "NETWORK ENDPOINTS", width)
    line(endpointRow + 1, " Server domain: " .. SERVER_DOMAIN, muted)
    line(endpointRow + 2, " Services use separate protocols", muted)

    local activityRow = endpointRow + 5
    section(1, activityRow, "TRAFFIC", width)
    line(activityRow + 1, " Login " .. requestsByService.login
        .. "  |  Jobs " .. requestsByService.jobs
        .. "  |  Market " .. requestsByService.market
        .. "  |  Mail " .. requestsByService.mail
        .. "  |  Casino " .. requestsByService.casino, good)
    line(activityRow + 2, " Last: " .. lastRequest, muted)

    local recentHeaderRow = activityRow + 4
    if width >= 40 then
        section(1, recentHeaderRow, "RECENT JOBS", jobsColumnWidth)
        section(marketColumn, recentHeaderRow, "RECENT ORDERS", marketColumnWidth)
        local row = recentHeaderRow + 1
        local availableRows = math.max(0, height - row)
        local recentJobCount = math.min(#state.jobs, availableRows)
        for index = 1, recentJobCount do
            local job = state.jobs[#state.jobs - index + 1]
            local statusColor = job.status == "open" and good
                or (job.status == "completed" and muted or warning)
            lineAt(1, row, "#" .. job.id .. " " .. job.status:upper() .. " " .. job.title,
                statusColor, nil, jobsColumnWidth)
            row = row + 1
        end
        if #state.jobs == 0 and row <= height then
            lineAt(1, row, " No jobs posted", muted, nil, jobsColumnWidth)
        end

        row = recentHeaderRow + 1
        local recentOrderCount = math.min(#market.recentOrders, math.max(0, height - row))
        for index = 1, recentOrderCount do
            local order = market.recentOrders[index]
            local statusColor = order.status == "preparing" and warning or muted
            lineAt(marketColumn, row, "#" .. order.id .. " " .. order.status:upper()
                .. " $" .. string.format("%.2f", order.total / 100),
                statusColor, nil, marketColumnWidth)
            row = row + 1
        end
        if #market.recentOrders == 0 and row <= height then
            lineAt(marketColumn, row, " No active orders", muted, nil, marketColumnWidth)
        end
    else
        section(1, recentHeaderRow, "LATEST JOBS / ORDERS", width)
        local row = recentHeaderRow + 1
        local jobIndex, orderIndex = #state.jobs, 1
        while row < height and (jobIndex > 0 or orderIndex <= #market.recentOrders) do
            if jobIndex > 0 then
                local job = state.jobs[jobIndex]
                line(row, "J #" .. job.id .. " " .. job.status:upper() .. " " .. job.title, warning)
                jobIndex = jobIndex - 1
                row = row + 1
            end
            if orderIndex <= #market.recentOrders and row < height then
                local order = market.recentOrders[orderIndex]
                line(row, "M #" .. order.id .. " " .. order.status:upper(), good)
                orderIndex = orderIndex + 1
                row = row + 1
            end
        end
        if #state.jobs == 0 and #market.recentOrders == 0 and row < height then
            line(row, " No recent activity", muted)
        end
    end

    if height >= 2 then
        term.setCursorPos(1, height)
        term.setBackgroundColor(background)
        term.setTextColor(muted)
        term.write((" Ctrl+T / terminate  |  Computer #%s"):format(os.getComputerID()):sub(1, width))
    end
    for name, monitorError in pairs(monitorErrors) do
        line(height, " Monitor " .. name .. " error: " .. monitorError, warning)
        break
    end
    term.setBackgroundColor(background)
end

local function monitorPages(height, market)
    local bodyStart = height >= 6 and 5 or 3
    local bodyEnd = math.max(bodyStart, height - 1)
    local rowsPerPage = math.max(1, bodyEnd - bodyStart + 1)
    local pages = { { type = "overview", title = "SERVER OVERVIEW" } }

    local function addListPages(pageType, title, count)
        local pageCount = math.max(1, math.ceil(count / rowsPerPage))
        for page = 1, pageCount do
            table.insert(pages, {
                type = pageType,
                title = title,
                offset = (page - 1) * rowsPerPage + 1,
                count = count,
            })
        end
    end

    addListPages("jobs", "JOBS", #state.jobs)
    addListPages("orders", "MARKET ORDERS", #market.orders)
    addListPages("products", "MARKET PRODUCTS", #market.products)
    table.insert(pages, { type = "services", title = "SERVICES AND TRAFFIC" })
    local sessionCount = 0
    for _ in pairs(sessions) do sessionCount = sessionCount + 1 end
    addListPages("sessions", "SIGNED-IN USERS", sessionCount)
    return pages, rowsPerPage, bodyStart, bodyEnd
end

local function drawMonitorDashboard(page, pageNumber, pageCount, rowsPerPage, bodyStart, bodyEnd)
    local width, height = term.getSize()
    local color = term.isColor()
    local background = colors.black
    local foreground = colors.white
    local accent = color and colors.cyan or colors.white
    local panel = color and colors.blue or colors.gray
    local muted = color and colors.lightGray or colors.white
    local good = color and colors.lime or colors.white
    local warning = color and colors.yellow or colors.white
    local rows = {}

    local function add(text, foregroundColor)
        table.insert(rows, { text = text, color = foregroundColor or foreground })
    end

    local market = getMarketDashboardStats()
    local casino = getCasinoStats()
    local openJobs, activeJobs, completedJobs = 0, 0, 0
    for _, job in ipairs(state.jobs) do
        if job.status == "open" then
            openJobs = openJobs + 1
        elseif job.status == "claimed" or job.status == "review" then
            activeJobs = activeJobs + 1
        elseif job.status == "completed" then
            completedJobs = completedJobs + 1
        end
    end
    local accountCount, sessionCount = 0, 0
    for _ in pairs(state.accounts) do accountCount = accountCount + 1 end
    for _ in pairs(sessions) do sessionCount = sessionCount + 1 end

    if page.type == "overview" then
        add("JOBS  |  " .. openJobs .. " open  /  " .. activeJobs .. " active  /  "
            .. completedJobs .. " completed", good)
        add("MARKET  |  " .. market.activeOrders .. " active orders  /  "
            .. market.completedOrders .. " completed  /  " .. market.cancelledOrders .. " cancelled", good)
        add("CATALOG  |  " .. market.liveProducts .. " live  /  "
            .. market.totalProducts .. " total products", muted)
        add("RIFT ACCOUNTS  |  " .. accountCount .. " registered  /  "
            .. sessionCount .. " currently signed in", good)
        local mail = getMailStats()
        add("RIFT MAIL  |  " .. mail.mailboxes .. " mailboxes  /  "
            .. mail.messages .. " messages  /  " .. mail.categories .. " categories", good)
        add("CASINO  |  " .. casino.wallets .. " player wallets  /  "
            .. casino.totalChips .. " chips", good)
        add("UPTIME  |  " .. string.format("%02d:%02d:%02d",
            math.floor((os.clock() - startedAt) / 3600),
            math.floor((os.clock() - startedAt) / 60) % 60,
            math.floor((os.clock() - startedAt) % 60)), muted)
        add("LAST REQUEST  |  " .. lastRequest, warning)
    elseif page.type == "jobs" then
        local last = math.min(page.offset + rowsPerPage - 1, page.count)
        local counted = 0
        for _, job in pairs(state.jobs) do
            counted = counted + 1
            local statusColor = job.status == "open" and good
                or (job.status == "completed" and muted or warning)
            if counted <= rowsPerPage then
                add("#" .. job.id .. "  " .. job.status:upper() .. "  |  "
                    .. tostring(job.title or "untitled"), statusColor)
            end
        end
    elseif page.type == "orders" then
        local last = math.min(page.offset + rowsPerPage - 1, page.count)
        for index = page.offset, last do
            local order = market.orders[index]
            local total = type(order.total) == "number"
                and ("$" .. string.format("%.2f", order.total / 100)) or "total n/a"
            add(tostring(order.reference or ("#" .. tostring(order.id))) .. "  "
                .. tostring(order.status):upper() .. "  " .. total .. "  |  "
                .. tostring(order.customerUser or "unknown") .. " -> "
                .. tostring(order.providerUser or "unknown"),
                order.status == "preparing" and warning or muted)
        end
    elseif page.type == "products" then
        local last = math.min(page.offset + rowsPerPage - 1, page.count)
        for index = page.offset, last do
            local product = market.products[index]
            local price = type(product.price) == "number"
                and ("$" .. string.format("%.2f", product.price / 100)) or "price n/a"
            add((product.available and "LIVE" or "PAUSED") .. "  "
                .. tostring(product.name or "unnamed") .. "  |  " .. price .. "  by "
                .. tostring(product.providerName or product.providerUser or "unknown"),
                product.available and good or muted)
        end
    elseif page.type == "services" then
        add("RIFT ACCOUNTS  |  " .. ACCOUNT_PROTOCOL .. " @ " .. SERVER_DOMAIN, good)
        add("RIFT JOBS  |  " .. PROTOCOL .. " @ " .. SERVER_DOMAIN, good)
        add("RIFT MARKET  |  " .. MARKET_PROTOCOL .. " @ " .. SERVER_DOMAIN, good)
        add("RIFT MAIL  |  " .. MAIL_PROTOCOL .. " @ " .. SERVER_DOMAIN, good)
        add("RIFT CASINO  |  " .. CASINO_PROTOCOL .. " @ " .. SERVER_DOMAIN, good)
        add("REQUESTS  |  Login " .. requestsByService.login .. "  /  Jobs "
            .. requestsByService.jobs .. "  /  Market " .. requestsByService.market, muted)
        add("REQUESTS  |  Mail " .. requestsByService.mail .. "  /  Casino "
            .. requestsByService.casino, muted)
        add("MAIL  |  " .. getMailStats().mailboxes .. " mailboxes  /  "
            .. getMailStats().messages .. " messages", muted)
        add("DATA  |  jobs.db  /  accounts.db  /  market data  /  Rift Mail data  /  casino wallets", muted)
    elseif page.type == "sessions" then
        local activeSessions = {}
        for computerId, username in pairs(sessions) do
            local address = computerId:match("^(.*)/[^/]+$") or "<invalid>"
            table.insert(activeSessions, { computerId = address, username = username })
        end
        table.sort(activeSessions, function(first, second)
            return first.username:lower() < second.username:lower()
        end)
        local last = math.min(page.offset + rowsPerPage - 1, #activeSessions)
        for index = page.offset, last do
            local session = activeSessions[index]
            add(session.username .. "  |  computer #" .. session.computerId, good)
        end
    end

    term.setBackgroundColor(background)
    term.setTextColor(foreground)
    term.clear()
    local function drawLine(row, text, textColor, fill)
        if row < 1 or row > height then return end
        term.setCursorPos(1, row)
        term.setBackgroundColor(fill or background)
        term.setTextColor(textColor or foreground)
        local content = tostring(text):sub(1, width)
        term.write(content .. string.rep(" ", math.max(0, width - #content)))
    end

    drawLine(1, " RIFT SERVER  /  " .. page.title .. "  [" .. pageNumber .. "/" .. pageCount .. "]",
        foreground, accent)
    drawLine(2, " ONLINE  |  COMPUTER #" .. os.getComputerID()
        .. "  |  UP " .. string.format("%02d:%02d",
            math.floor((os.clock() - startedAt) / 60), math.floor((os.clock() - startedAt) % 60)), muted)
    if height >= 6 then
        drawLine(4, " PAGE DETAILS", foreground, panel)
    end
    local row = bodyStart
    for index = 1, #rows do
        if row > bodyEnd then break end
        drawLine(row, rows[index].text, rows[index].color)
        row = row + 1
    end
    if height >= 3 then
        drawLine(height, " AUTO-PAGES  |  updates every 5s  |  Ctrl+T stops server", muted)
    end
    term.setBackgroundColor(background)
end

local function drawMonitorDashboards()
    local attachedMonitors = {}
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "monitor" then
            attachedMonitors[name] = true
            local ok, monitorOrError = pcall(peripheral.wrap, name)
            if ok and monitorOrError then
                local previous = term.current()
                local redirected, redirectError = pcall(term.redirect, monitorOrError)
                if redirected then
                    local market = getMarketDashboardStats()
                    local pages, rowsPerPage, bodyStart, bodyEnd =
                        monitorPages(select(2, term.getSize()), market)
                    local pageNumber = math.floor(os.clock() / 5) % #pages + 1
                    local drawn, drawError = pcall(
                        drawMonitorDashboard, pages[pageNumber], pageNumber, #pages,
                        rowsPerPage, bodyStart, bodyEnd
                    )
                    term.redirect(previous)
                    if drawn then
                        monitorErrors[name] = nil
                    else
                        monitorErrors[name] = tostring(drawError)
                    end
                else
                    monitorErrors[name] = tostring(redirectError)
                end
            else
                monitorErrors[name] = tostring(monitorOrError)
            end
        end
    end
    for name in pairs(monitorErrors) do
        if not attachedMonitors[name] then monitorErrors[name] = nil end
    end
end

logEvent("STARTUP", "Starting Rift server")
openModems()

logEvent("STARTUP", "Loading Market service")
local marketServerPath = fs.combine(fs.getDir(shell.getRunningProgram()), "rift-server-market.lua")
local marketServerChunk, marketLoadError = loadfile(marketServerPath)
if not marketServerChunk then
    error("Could not load the Market server module at " .. marketServerPath .. ": "
        .. tostring(marketLoadError), 0)
end
local moduleLoaded, createMarketServer = pcall(marketServerChunk)
if not moduleLoaded or type(createMarketServer) ~= "function" then
    error("The Market server module is invalid: " .. tostring(createMarketServer), 0)
end
handleMarketRequest, getMarketDashboardStats, cleanupMarketOrders = createMarketServer(function(senderId)
    return sessions[senderId]
end, networkSend)
if type(handleMarketRequest) ~= "function" then
    error("The Market server module did not provide a request handler.", 0)
end
if type(getMarketDashboardStats) ~= "function" then
    error("The Market server module did not provide dashboard statistics.", 0)
end
if type(cleanupMarketOrders) ~= "function" then
    error("The Market server module did not provide an order cleanup handler.", 0)
end
logEvent("SERVICE READY", "Market")

logEvent("STARTUP", "Loading Jobs and account state")
local legacyAccountsEmbedded
state, legacyAccountsEmbedded = loadState()
persistAccountMigration(legacyAccountsEmbedded)
loadWebSessions()
logEvent("STARTUP", "Loading Jobs service")
local jobsServerPath = fs.combine(fs.getDir(shell.getRunningProgram()), "rift-server-jobs.lua")
local jobsServerChunk, jobsLoadError = loadfile(jobsServerPath)
if not jobsServerChunk then
    error("Could not load the Jobs module at " .. jobsServerPath .. ": "
        .. tostring(jobsLoadError), 0)
end
local jobsModuleLoaded, createJobsServer = pcall(jobsServerChunk)
if not jobsModuleLoaded or type(createJobsServer) ~= "function" then
    error("The Jobs module is invalid: " .. tostring(createJobsServer), 0)
end
handleJobsRequest, cleanupJobs = createJobsServer(state, saveState)
if type(handleJobsRequest) ~= "function" then
    error("The Jobs module did not provide a request handler.", 0)
end
if type(cleanupJobs) ~= "function" then
    error("The Jobs module did not provide a cleanup handler.", 0)
end
logEvent("SERVICE READY", "Jobs and accounts")
logEvent("STARTUP", "Loading Mail service")
local mailServerPath = fs.combine(fs.getDir(shell.getRunningProgram()), "rift-server-email.lua")
local mailServerChunk, mailLoadError = loadfile(mailServerPath)
if not mailServerChunk then
    error("Could not load the Rift Mail server module at " .. mailServerPath .. ": "
        .. tostring(mailLoadError), 0)
end
local mailModuleLoaded, createMailServer = pcall(mailServerChunk)
if not mailModuleLoaded or type(createMailServer) ~= "function" then
    error("The Rift Mail server module is invalid: " .. tostring(createMailServer), 0)
end
handleMailRequest, getMailStats = createMailServer(function(username)
    local key = accountKey(username)
    return key ~= nil and state.accounts[key] ~= nil
end)
if type(handleMailRequest) ~= "function" or type(getMailStats) ~= "function" then
    error("The Rift Mail server module did not provide its required handlers.", 0)
end
logEvent("SERVICE READY", "Mail")
logEvent("STARTUP", "Loading Casino service")
local casinoServerPath = fs.combine(fs.getDir(shell.getRunningProgram()), "rift-server-casino.lua")
local casinoServerChunk, casinoLoadError = loadfile(casinoServerPath)
if not casinoServerChunk then
    error("Could not load the Rift Casino server module at " .. casinoServerPath .. ": "
        .. tostring(casinoLoadError), 0)
end
local casinoModuleLoaded, createCasinoServer = pcall(casinoServerChunk)
if not casinoModuleLoaded or type(createCasinoServer) ~= "function" then
    error("The Rift Casino server module is invalid: " .. tostring(createCasinoServer), 0)
end
handleCasinoRequest, getCasinoStats = createCasinoServer()
if type(handleCasinoRequest) ~= "function" or type(getCasinoStats) ~= "function" then
    error("The Rift Casino server module did not provide its required handlers.", 0)
end
logEvent("SERVICE READY", "Casino")
local previousCleanupError
local function maintainServices()
    local jobsCleaned, cleanupError = cleanupJobs()
    if not jobsCleaned then
        lastRequest = "Jobs cleanup failed: " .. tostring(cleanupError)
        local currentError = tostring(cleanupError)
        if currentError ~= previousCleanupError then
            logEvent("CLEANUP FAILED", "Jobs: " .. logValue(currentError))
        end
        previousCleanupError = currentError
    elseif previousCleanupError then
        logEvent("CLEANUP RECOVERED", "Jobs")
        previousCleanupError = nil
    end
    if cleanupMarketOrders() then logEvent("CLEANUP", "Removed expired Market orders") end
end

local function handleHttpRequest(request, isWebsite)
    local senderId, message, receivedProtocol = networkReceive(request)
    if not senderId then return 400, "Invalid Rift request" end
    senderRoutes[senderId].web = isWebsite == true
    local dispatched, dispatchError = pcall(function()
    local knownProtocol = receivedProtocol == ACCOUNT_PROTOCOL or receivedProtocol == PROTOCOL
        or receivedProtocol == MARKET_PROTOCOL or receivedProtocol == MAIL_PROTOCOL
        or receivedProtocol == CASINO_PROTOCOL
    if senderId and knownProtocol and (rateLimited(requestLimits, senderRoutes[senderId].address, 60, 10)
        or not recordRate(requestLimits, senderRoutes[senderId].address, 10)) then
        logEvent("RATE LIMITED", logValue(senderRoutes[senderId].address))
        sendError(senderId, "Too many requests. Try again later.", receivedProtocol)
    elseif senderId and receivedProtocol == ACCOUNT_PROTOCOL then
        requestsByService.login = requestsByService.login + 1
        lastRequest = "Login from #" .. senderRoutes[senderId].address .. "  /  "
            .. tostring(type(message) == "table" and message.type or "invalid request")
        handleAccountRequest(senderId, message, ACCOUNT_PROTOCOL)
    elseif senderId and receivedProtocol == PROTOCOL then
        local requestType = type(message) == "table" and message.type
        if requestType == "login" or requestType == "register" or requestType == "logout" or requestType == "lookup"
            or requestType == "get_data" or requestType == "set_data" then
            requestsByService.login = requestsByService.login + 1
            lastRequest = "Legacy login from #" .. senderRoutes[senderId].address .. "  /  " .. requestType
            handleAccountRequest(senderId, message, PROTOCOL)
        else
            requestsByService.jobs = requestsByService.jobs + 1
            lastRequest = "Jobs from #" .. senderRoutes[senderId].address .. "  /  "
                .. tostring(requestType or "invalid request")
            local username = sessions[senderId]
            local response
            if not username then
                response = { type = "error", message = "Sign in to your Rift account first." }
            else
                response = handleJobsRequest(senderId, username, message)
            end
            networkSend(senderId, response, PROTOCOL)
        end
    elseif senderId and receivedProtocol == MARKET_PROTOCOL then
        requestsByService.market = requestsByService.market + 1
        lastRequest = "Market from #" .. senderRoutes[senderId].address .. "  /  "
            .. tostring(type(message) == "table" and message.type or "invalid request")
        handleMarketRequest(senderId, message)
    elseif senderId and receivedProtocol == MAIL_PROTOCOL then
        requestsByService.mail = requestsByService.mail + 1
        lastRequest = "Rift Mail from #" .. senderRoutes[senderId].address .. "  /  "
            .. tostring(type(message) == "table" and message.type or "invalid request")
        local username = sessions[senderId]
        local response
        if not username then
            response = { type = "error", message = "Sign in to your Rift account first." }
        else
            response = handleMailRequest(username, message)
        end
        networkSend(senderId, response, MAIL_PROTOCOL)
    elseif senderId and receivedProtocol == CASINO_PROTOCOL then
        requestsByService.casino = requestsByService.casino + 1
        lastRequest = "Rift Casino from #" .. senderRoutes[senderId].address .. "  /  "
            .. tostring(type(message) == "table" and message.type or "invalid request")
        local username = sessions[senderId]
        local response
        if not username then
            response = { type = "error", message = "Sign in to your Rift account first." }
        else
            response = handleCasinoRequest(username, message)
        end
        networkSend(senderId, response, CASINO_PROTOCOL)
    end
    end)
    local response = senderRoutes[senderId].response
    senderRoutes[senderId] = nil
    if not dispatched then
        logEvent("SERVICE FAILED", logValue(tostring(dispatchError)))
        return 500, "Rift service failed"
    end
    if not response then
        logEvent("REPLY FAILED", "Service returned no response")
        return 500, "Rift service returned no response"
    end
    return 200, response
end

local function serveRequests()
    local httpOk, wifiHttp = pcall(require, "wifi_http")
    if not httpOk or type(wifiHttp) ~= "table" then
        error("The wifi_http module is not available: " .. tostring(wifiHttp), 0)
    end
    local server = wifiHttp.server()
    server:post("/rift", handleHttpRequest)
    local webPath = fs.combine(fs.getDir(shell.getRunningProgram()), "rift-server-web.lua")
    local webChunk, webError = loadfile(webPath)
    if not webChunk then error("Could not load the Rift website at " .. webPath .. ": " .. tostring(webError), 0) end
    local createWebsite = webChunk()
    if type(createWebsite) ~= "function" then error("The Rift website module is invalid.", 0) end
    createWebsite(function(request) return handleHttpRequest(request, true) end)(server)
    local previousReceiveError
    while true do
        local packet, receiveError = serverWifi.receive(1)
        if receiveError then
            if receiveError ~= previousReceiveError then
                logEvent("RECEIVE FAILED", logValue(tostring(receiveError)))
            end
            previousReceiveError = receiveError
            sleep(1)
        else
            if previousReceiveError then logEvent("RECEIVE RECOVERED") end
            previousReceiveError = nil
            if packet then
                local sent, sendError = server:respond(packet)
                if not sent then logEvent("REPLY FAILED", logValue(tostring(sendError or "Invalid HTTP request"))) end
            end
        end
        maintainServices()
    end
end

local ok, serverError = pcall(function()
    if peripheral.find("wifi_router") then
        if type(serverWifi.run) ~= "function" then error("The Wi-Fi module cannot run a router bridge.", 0) end
        logEvent("SERVER READY", "Listening for requests with router bridge")
        parallel.waitForAny(serveRequests, serverWifi.run)
    else
        logEvent("SERVER READY", "Listening for requests")
        serveRequests()
    end
end)
if not ok then
    logEvent("SERVER STOPPED", logValue(tostring(serverError)))
    error(serverError, 0)
end
logEvent("SERVER STOPPED", "Router bridge stopped")