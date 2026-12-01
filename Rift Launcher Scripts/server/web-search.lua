local DATA_FILE = "web-directory.db"
local BACKUP_FILE = "web-directory.db.bak"
local TEMP_FILE = "web-directory.db.tmp"
local MAX_LISTINGS = 1000
local PAGE_SIZE = 10

local function cleanText(value, minimum, maximum)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    if #value < minimum or #value > maximum or value:find("%c") then return nil end
    return value
end

local function normalizeAddress(value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    value = value:gsub("^[Ww][Ii][Ff][Ii]://", "")
    if #value > 256 or value:find("[%s%c#]") then return nil end
    local host, path = value:match("^([^/?]+)(.*)$")
    if not host or #host > 253 or not host:match("^[%w.-]+$")
        or host:sub(1, 1) == "." or host:sub(-1) == "." or host:find("..", 1, true) then
        return nil
    end
    for label in host:gmatch("[^.]+") do
        if #label > 63 or not label:match("^[%w][%w-]*$") or label:sub(-1) == "-" then
            return nil
        end
    end
    if path == "" then path = "/" end
    if path:sub(1, 1) == "?" then path = "/" .. path end
    local pathname = path:match("^[^?]*")
    if pathname:find("//", 1, true) then return nil end
    for part in pathname:gmatch("[^/]+") do
        if part == "." or part == ".." then return nil end
    end
    local address = host:lower() .. path
    if #address > 256 then return nil end
    return address
end

local function validToken(value)
    return type(value) == "string" and #value >= 16 and #value <= 128 and not value:find("%c")
end

local function createDirectory()
    local listings = {}
    local storageFault = false
    local path = DATA_FILE
    if not fs.exists(path) then
        if fs.exists(BACKUP_FILE) then path = BACKUP_FILE else path = nil end
    end

    if path then
        local file, err = fs.open(path, "r")
        if not file then error("Could not read website directory: " .. tostring(err), 0) end
        local contents = file.readAll()
        file.close()
        local ok, saved = pcall(textutils.unserialize, contents)
        if not ok or type(saved) ~= "table" or saved.version ~= 1 or type(saved.listings) ~= "table" then
            error("Saved website directory is invalid; refusing to overwrite it.", 0)
        end
        local count = 0
        for address, listing in pairs(saved.listings) do
            count = count + 1
            if count > MAX_LISTINGS or type(address) ~= "string" or normalizeAddress(address) ~= address
                or type(listing) ~= "table" or cleanText(listing.title, 1, 60) ~= listing.title
                or cleanText(listing.description, 1, 180) ~= listing.description or not validToken(listing.token) then
                error("Saved website directory is invalid; refusing to overwrite it.", 0)
            end
        end
        listings = saved.listings
        if path == BACKUP_FILE then
            fs.move(BACKUP_FILE, DATA_FILE)
        elseif fs.exists(BACKUP_FILE) then
            fs.delete(BACKUP_FILE)
        end
    end

    local function save()
        if storageFault then return false, "Directory storage needs server restart and recovery." end
        local ok, err = pcall(function()
            local file, openError = fs.open(TEMP_FILE, "w")
            if not file then error("Could not create temporary file: " .. tostring(openError), 0) end
            file.write(textutils.serialize({ version = 1, listings = listings }))
            file.close()
            if fs.exists(BACKUP_FILE) then fs.delete(BACKUP_FILE) end
            if fs.exists(DATA_FILE) then fs.move(DATA_FILE, BACKUP_FILE) end
            local moved, moveError = pcall(fs.move, TEMP_FILE, DATA_FILE)
            if not moved then
                if fs.exists(BACKUP_FILE) then
                    local restored, restoreError = pcall(fs.move, BACKUP_FILE, DATA_FILE)
                    if not restored then
                        storageFault = true
                        error("Could not restore directory backup: " .. tostring(restoreError), 0)
                    end
                end
                error(moveError, 0)
            end
        end)
        if not ok then
            printError("Website directory save failed: " .. tostring(err))
            return false, "Could not save the website directory."
        end
        local cleaned, cleanupError = pcall(function()
            if fs.exists(BACKUP_FILE) then fs.delete(BACKUP_FILE) end
        end)
        if not cleaned then printError("Could not remove directory backup: " .. tostring(cleanupError)) end
        return true
    end

    return function(action, fields)
        if action == "get" then
            local address = normalizeAddress(fields.address)
            if not address then return nil, "Enter a valid Wi-Fi website address." end
            local listing = listings[address]
            return { address = address, title = listing and listing.title, description = listing and listing.description }
        end
        if action == "search" then
            local query = cleanText(fields.q or "", 0, 100)
            if not query then return nil, "Search must be at most 100 characters." end
            local page = tonumber(fields.page or "1")
            if not page or page ~= math.floor(page) or page < 1 or page > 10000 then
                return nil, "Invalid results page."
            end
            local matches, needle = {}, query:lower()
            for address, listing in pairs(listings) do
                if (listing.title .. " " .. listing.description .. " " .. address):lower():find(needle, 1, true) then
                    matches[#matches + 1] = {
                        address = address, title = listing.title, description = listing.description,
                    }
                end
            end
            table.sort(matches, function(a, b)
                local left, right = a.title:lower(), b.title:lower()
                if left == right then return a.address < b.address end
                return left < right
            end)
            local results = {}
            for index = (page - 1) * PAGE_SIZE + 1, math.min(page * PAGE_SIZE, #matches) do
                results[#results + 1] = matches[index]
            end
            return { results = results, total = #matches, page = page, pages = math.ceil(#matches / PAGE_SIZE) }
        end
        if action ~= "add" and action ~= "update" and action ~= "remove" then
            return nil, "Unknown directory action."
        end
        local address = normalizeAddress(fields.address)
        if not address then return nil, "Enter a valid Wi-Fi website address." end
        if not validToken(fields.token) then return nil, "Token must be 16-128 characters." end
        local previous = listings[address]
        if action == "add" then
            if previous then return nil, "This address is already listed." end
            local count = 0
            for _ in pairs(listings) do count = count + 1 end
            if count >= MAX_LISTINGS then return nil, "The website directory is full." end
        elseif not previous or previous.token ~= fields.token then
            return nil, "Address or token is incorrect."
        end
        if action == "remove" then
            listings[address] = nil
        else
            local title = cleanText(fields.title, 1, 60)
            local description = cleanText(fields.description, 1, 180)
            if not title or not description then
                return nil, "Enter a title (1-60 characters) and description (1-180 characters)."
            end
            listings[address] = { title = title, description = description, token = fields.token }
        end
        local saved, err = save()
        if not saved then listings[address] = previous; return nil, err end
        return { message = action == "add" and "Website added."
            or action == "update" and "Website updated." or "Website removed." }
    end
end

local function escape(value)
    return tostring(value or ""):gsub("&", "&amp;"):gsub("<", "&lt;")
        :gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&#39;")
end

local function encode(value)
    return (value:gsub("[^%w%-_%.~]", function(char)
        if char == " " then return "+" end
        return string.format("%%%02X", char:byte())
    end))
end

local function decodeForm(body)
    if type(body) ~= "string" or #body > 8192 then return nil end
    local fields = {}
    for pair in (body .. "&"):gmatch("(.-)&") do
        if pair ~= "" then
            local key, value = pair:match("^([^=]*)=(.*)$")
            if not key then return nil end
            local function decode(part)
                part = part:gsub("+", " ")
                local position = 1
                while true do
                    local percent = part:find("%", position, true)
                    if not percent then break end
                    if not part:sub(percent + 1, percent + 2):match("^%x%x$") then return nil end
                    position = percent + 3
                end
                return (part:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
            end
            key, value = decode(key), decode(value)
            if not key or not value or key == "" or fields[key] ~= nil then return nil end
            fields[key] = value
        end
    end
    return fields
end

local function createSearchWebsite(directory)
    local headers = { ["Content-Type"] = "text/html" }
    local limits = {}
    local function page(title, content)
        return "<head><title>" .. escape(title) .. "</title></head>"
            .. "<style>.brand { color: cyan; } .muted { color: lightGray; }"
            .. ".notice { color: yellow; }</style>"
            .. '<h1 class="brand">Rift Search</h1>'
            .. '<div><a href="/">Search</a> | <a href="/list">List your website</a></div>'
            .. content
    end

    local function input(name, label, value, extra)
        return "<div>" .. escape(label) .. ': <input name="' .. name .. '" value="'
            .. escape(value) .. '"' .. (extra or "") .. "></div>"
    end

    local function showError(text)
        return '<p class="notice">' .. escape(text) .. "</p>"
    end

    local function limited(request)
        if type(request.fromWan) ~= "string" or type(request.fromLan) ~= "string"
            or #request.fromWan > 64 or #request.fromLan > 64
            or request.fromWan == "" or request.fromLan == ""
            or request.fromWan:find("%c") or request.fromLan:find("%c") then
            return true
        end
        local now = os.clock()
        local key = request.fromWan .. "/" .. request.fromLan
        local bucket, count = limits[key], 0
        for id, item in pairs(limits) do
            if now - item.started >= 60 then limits[id] = nil else count = count + 1 end
        end
        if bucket and now - bucket.started >= 60 then bucket = nil end
        if not bucket then
            if count >= 4096 then return true end
            bucket = { started = now, count = 0 }
            limits[key] = bucket
        end
        if bucket.count >= 30 then return true end
        bucket.count = bucket.count + 1
        return false
    end

    local function search(request)
        local query = decodeForm(request.rawQuery or "")
        if not query then return 400, page("Search", showError("Invalid search query.")), headers end
        local result, err = directory("search", query)
        if not result then return 400, page("Search", showError(err)), headers end
        local content = '<form method="get" action="/">' .. input("q", "Search", query.q)
            .. "<div><button>Search</button></div></form>"
            .. '<p class="muted">' .. result.total .. " results</p>"
        for _, entry in ipairs(result.results) do
            content = content .. '<div><a href="wifi://' .. escape(entry.address) .. '">'
                .. escape(entry.title) .. "</a></div>"
                .. '<div class="muted">' .. escape(entry.address) .. "</div><p>"
                .. escape(entry.description) .. '</p><div><a href="/manage?address='
                .. escape(encode(entry.address)) .. '">Manage listing</a></div>'
        end
        local links = {}
        if result.page > 1 then
            links[#links + 1] = '<a href="/?q=' .. escape(encode(query.q or ""))
                .. "&amp;page=" .. (result.page - 1) .. '">Previous</a>'
        end
        if result.page < result.pages then
            links[#links + 1] = '<a href="/?q=' .. escape(encode(query.q or ""))
                .. "&amp;page=" .. (result.page + 1) .. '">Next</a>'
        end
        if #links > 0 then content = content .. "<div>" .. table.concat(links, " | ") .. "</div>" end
        return 200, page("Search", content), headers
    end

    local function list()
        return 200, page("List your website",
            "<h2>List your website</h2><p>Enter a Wi-Fi address to add or manage its listing.</p>"
            .. '<form method="get" action="/manage">' .. input("address", "Website address", "")
            .. "<div><button>Continue</button></div></form>"), headers
    end

    local function manage(request, fields)
        local query = decodeForm(request.rawQuery or "")
        if not query then return 400, page("Manage listing", showError("Invalid address.")), headers end
        local entry, err = directory("get", query)
        if not entry then return 400, page("Manage listing", showError(err)), headers end
        if query.address ~= entry.address then
            return 200, page("Manage listing", '<p><a href="/manage?address='
                .. escape(encode(entry.address)) .. '">Continue to ' .. escape(entry.address) .. "</a></p>"), headers
        end
        local notice, status = nil, 200
        if fields then
            if limited(request) then return 429, page("Manage listing", showError("Too many requests. Try again later.")), headers end
            if fields.address ~= entry.address then
                notice, status = "The website address must match this page.", 400
            elseif fields.action ~= "save" and fields.action ~= "remove" then
                notice, status = "Unknown directory action.", 400
            else
                local action = fields.action == "remove" and "remove" or (entry.title and "update" or "add")
                local result
                result, notice = directory(action, fields)
                if result then
                    notice = result.message
                    entry = assert(directory("get", query))
                else
                    status = 400
                end
            end
        end
        local content = "<h2>" .. (entry.title and "Manage listing" or "Add website") .. "</h2>"
            .. (notice and showError(notice) or "")
            .. '<p class="muted">Choose a unique token of 16-128 characters and keep it safe.</p>'
            .. '<form method="post" action="">'
            .. input("address", "Website address", entry.address, ' autocomplete="username"')
            .. input("title", "Title", entry.title or (fields and fields.title))
            .. input("description", "Description", entry.description or (fields and fields.description))
            .. input("token", "Owner token", "", ' type="password"')
            .. '<div><button name="action" value="save">Save listing</button>'
        if entry.title then
            content = content .. ' <button name="action" value="remove">Remove listing</button>'
        end
        content = content .. "</div></form>"
        return status, page("Manage listing", content), headers
    end

    return function(server)
        server:get("/", search)
        server:get("/list", list)
        server:get("/manage", function(request) return manage(request) end)
        server:post("/manage", function(request)
            local fields = decodeForm(request.body)
            if not fields then return 400, page("Manage listing", showError("Invalid form.")), headers end
            return manage(request, fields)
        end)
    end
end

local domain = (...) or "search.local"
local wifi = require("wifi")
local wifiHttp = require("wifi_http")
local router = peripheral.find("wifi_router")
local status = wifi.getStatus()
if router or not status or not status.connected then
    local ssid, password = "Rift", ""
    local configPath = "/rift/network.json"
    if fs.exists(configPath) then
        if fs.isDir(configPath) then error("Wi-Fi settings path is a directory.", 0) end
        local file, err = fs.open(configPath, "r")
        if not file then error("Could not read Wi-Fi settings: " .. tostring(err), 0) end
        local contents = file.readAll()
        file.close()
        local ok, config = pcall(textutils.unserialize, contents)
        if not ok or type(config) ~= "table" then error("Wi-Fi settings are invalid.", 0) end
        if type(config.ssid) == "string" and config.ssid ~= "" then ssid = config.ssid end
        if type(config.password) == "string" then password = config.password end
    elseif router then
        write("Router SSID [Rift]: ")
        local enteredSsid = read()
        if type(enteredSsid) ~= "string" then error("Could not read router SSID.", 0) end
        if enteredSsid ~= "" then ssid = enteredSsid end
        write("Router password (blank for open): ")
        password = read("*")
        if type(password) ~= "string" then error("Could not read router password.", 0) end
    end
    if router then
        if type(wifi.configureWifi) ~= "function" then
            error("The Wi-Fi module cannot configure the router.", 0)
        end
        local configured, configureError = wifi.configureWifi(ssid, password)
        if not configured then
            error("Could not configure the Wi-Fi router: " .. tostring(configureError or "unknown error"), 0)
        end
    end
    local connected, err = wifi.connect(ssid, password)
    if not connected then error("Could not connect to Wi-Fi: " .. tostring(err), 0) end
    if err then printError("Wi-Fi warning: " .. tostring(err)) end
end
local registered, registerWarning = wifi.registerDomain(domain)
if not registered then error("Could not register " .. domain .. ": " .. tostring(registerWarning), 0) end
if registerWarning then printError("Domain warning: " .. tostring(registerWarning)) end
local server = wifiHttp.server()
createSearchWebsite(createDirectory())(server)
print("Rift Search is available at wifi://" .. domain .. "/")
local function serve()
    while true do
        local packet, err = wifi.receive(1)
        if err then
            printError("Wi-Fi receive failed: " .. tostring(err))
            sleep(1)
        elseif packet then
            local sent, sendError = server:respond(packet)
            if not sent then printError("Could not send response: " .. tostring(sendError)) end
        end
    end
end
if router then
    if type(wifi.run) ~= "function" then error("The Wi-Fi module cannot run a router bridge.", 0) end
    parallel.waitForAny(serve, wifi.run)
else
    serve()
end
