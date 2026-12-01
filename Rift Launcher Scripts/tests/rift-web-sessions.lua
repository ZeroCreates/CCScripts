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
local startup = assert(source:find('logEvent("STARTUP", "Starting Rift server")', 1, true))
local dispatchStart = assert(source:find("local function handleHttpRequest(request", startup, true))
local dispatchEnd = assert(source:find("local function serveRequests()", dispatchStart, true))
local websiteSource = readSource("Rift Launcher Scripts/server/rift-server-web.lua")
local createWebsite = assert(load(websiteSource, "@rift-server-web.lua", "t", _G))()

local files, serialized, sequence = {}, {}, 0
local failOpen, failMove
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
            if failOpen == true or failOpen == path then return nil, "disk full" end
            local contents
            return {
                write = function(value) contents = value end,
                close = function() files[path] = contents end,
            }
        end
        if not files[path] then return nil, "missing" end
        return { readAll = function() return files[path] end, close = function() end }
    end,
    delete = function(path) files[path] = nil end,
    move = function(from, to)
        if failMove == from then failMove = nil; error("move failed") end
        assert(files[from] ~= nil and files[to] == nil)
        files[to], files[from] = files[from], nil
    end,
}
local env = setmetatable({
    fs = fakeFs,
    os = { date = function() return "time" end, epoch = function() return 0 end, clock = function() return 0 end },
    textutils = {
        serialize = function(value)
            sequence = sequence + 1
            local key = tostring(sequence)
            serialized[key] = copy(value)
            return key
        end,
        unserialize = function(value) return copy(serialized[value]) end,
    },
    print = function() end,
}, { __index = _G })

local function start()
    local chunk = source:sub(1, startup - 1) .. source:sub(dispatchStart, dispatchEnd - 1) .. [[
        return function()
            state = { accounts = { alice = { username = "alice", password = "secret" } } }
            serverWifi = { getWanIP = function() return "1.2.3.4" end }
            handleJobsRequest = function() return { jobs = {} } end
            loadWebSessions()
            return handleHttpRequest
        end
    ]]
    return assert(load(chunk, "@rift-server-session-test", "t", env))()()
end

local function website(dispatch)
    local routes = {}
    createWebsite(function(request) return dispatch(request, true) end)({
        get = function(_, path, handler) routes["GET " .. path] = handler end,
        post = function(_, path, handler) routes["POST " .. path] = handler end,
    })
    return routes
end

local request = {
    fromWan = "1.2.3.4", fromLan = "192.168.1.2",
    headers = { ["X-Rift-Web-Session"] = "web-test" },
    body = "action=login&username=alice&password=secret",
}
local dispatch = start()
local routes = website(dispatch)
assert(select(2, routes["POST /"](request)):find("Signed in as alice", 1, true))
assert(files["web-sessions.db"] and not files["web-sessions.db.bak"])
dispatch = start()
routes = website(dispatch)
assert(not select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true),
    "Website sign-in must survive restart")
request.headers["X-Rift-Web-Session"] = "web-other"
assert(select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true))
request.headers["X-Rift-Web-Session"] = "web-test"
request.fromLan = "192.168.1.3"
assert(select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true))
request.fromLan = "192.168.1.2"

failOpen = true
request.body = "action=logout"
assert(select(2, routes["POST /"](request)):find("Could not save the web session.", 1, true))
failOpen = false
assert(not select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true),
    "Failed sign-out must leave the session active")
failMove = "web-sessions.db.tmp"
assert(select(2, routes["POST /"](request)):find("Could not save the web session.", 1, true))
assert(files["web-sessions.db"] and not files["web-sessions.db.bak"], "Failed move must restore the old file")
assert(select(2, routes["POST /"](request)):find("Signed out.", 1, true))
dispatch = start()
routes = website(dispatch)
assert(select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true),
    "Sign-out must survive restart")

failOpen = true
request.body = "action=login&username=alice&password=secret"
assert(select(2, routes["POST /"](request)):find("Could not save the web session.", 1, true))
failOpen = false
assert(select(2, routes["GET /jobs"](request)):find("Sign in to your Rift account first.", 1, true))

failOpen = "web-sessions.db.tmp"
request.body = "action=register&username=bob&password=secret"
assert(select(2, routes["POST /"](request)):find("Account created, but sign-in failed", 1, true))
failOpen = false
request.body = "action=login&username=bob&password=secret"
assert(select(2, routes["POST /"](request)):find("Signed in as bob", 1, true),
    "Account creation must remain available when session saving fails")
request.body = "action=logout"
assert(select(2, routes["POST /"](request)):find("Signed out.", 1, true))

local native = {
    fromWan = request.fromWan, fromLan = request.fromLan,
    body = { riftService = "rift_account_v1", riftSession = "native", type = "login",
        username = "alice", password = "secret" },
}
assert(select(2, dispatch(native)).type == "authenticated")
dispatch = start()
native.body.type = "get_data"
assert(select(2, dispatch(native)).type == "error", "Launcher app sessions must remain temporary")

files["web-sessions.db.bak"] = files["web-sessions.db"]
files["web-sessions.db"] = nil
start()
assert(files["web-sessions.db"] and not files["web-sessions.db.bak"], "Interrupted writes must recover")
files["web-sessions.db.bak"] = files["web-sessions.db"]
files["web-sessions.db"] = "corrupt"
local ok, err = pcall(start)
assert(not ok and tostring(err):find("Saved web sessions are invalid", 1, true))
assert(files["web-sessions.db"] == "corrupt", "Corrupt session data must not be overwritten")
print("Rift persistent web session tests passed")
