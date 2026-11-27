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

local bootstrap = readSource("Rift Launcher Scripts/launcher.lua")
local files, directories, downloads = {}, {}, {}
local host, offline = {}, false
local marker = "/.launcher/system/boot.pending"
local current = "/.launcher/launcher/manifest.txt"
local api
local failBoot = false
local messages = {}
local mockFs = {}

function mockFs.exists(path) return files[path] ~= nil or directories[path] == true end
function mockFs.isDir(path) return directories[path] == true end
function mockFs.list(path)
    local entries, prefix = {}, path .. "/"
    for name in pairs(files) do
        if name:sub(1, #prefix) == prefix then
            local entry = name:sub(#prefix + 1)
            if not entry:find("/", 1, true) then entries[#entries + 1] = entry end
        end
    end
    return entries
end
function mockFs.makeDir(path) directories[path] = true end
function mockFs.delete(path) files[path], directories[path] = nil, nil end
function mockFs.move(from, to)
    assert(files[from] ~= nil and not mockFs.exists(to), "Invalid move: " .. from .. " to " .. to)
    files[to], files[from] = files[from], nil
end
function mockFs.copy(from, to)
    assert(files[from] ~= nil and not mockFs.exists(to))
    files[to] = files[from]
end
function mockFs.open(path, mode)
    if mode == "r" then
        if not files[path] then return nil, "missing" end
        return { readAll = function() return files[path] end, close = function() end }
    end
    if mode == "w" then
        files[path] = ""
        return {
            write = function(value) files[path] = files[path] .. value end,
            close = function() end,
        }
    end
    error("Unexpected open mode")
end

local env = setmetatable({
    fs = mockFs,
    os = { reboot = function() error("Unexpected reboot") end },
    printError = function(text) messages[#messages + 1] = text end,
    boot = function(updater)
        api = updater
        if failBoot then error("simulated boot failure") end
    end,
    http = {
        get = function(url)
            local name = url:match("([^/]+)$")
            downloads[name] = (downloads[name] or 0) + 1
            if offline then return nil, "offline" end
            local contents = host[name]
            if not contents then return nil, "not found" end
            return { readAll = function() return contents end, close = function() end,
                getResponseCode = function() return 200 end }
        end,
    },
}, { __index = _G })

local function checksum(contents)
    local a, b = 1, 0
    for i = 1, #contents do
        a = (a + contents:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return string.format("%08x", b * 65536 + a)
end
local actualManifest = readSource("Rift Launcher Scripts/launcher/manifest.txt")
local actualSource = {}
for line in actualManifest:gmatch("[^\r\n]+") do
    local name, size, hash = line:match("^([%w-]+%.lua) (%d+) ([0-9a-f]+)$")
    assert(name, "Invalid committed manifest entry")
    local contents = readSource("Rift Launcher Scripts/launcher/" .. name)
        :gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    assert(#contents == tonumber(size) and checksum(contents) == hash,
        "Regenerate the launcher manifest after editing " .. name)
    actualSource[#actualSource + 1] = contents
end
assert(#actualSource > 0 and load(table.concat(actualSource), "@split-launcher", "t"))

local function publish(first, second)
    host["first.lua"], host["second.lua"] = first, second
    host["manifest.txt"] = string.format("first.lua %d %s\nsecond.lua %d %s\n",
        #first, checksum(first), #second, checksum(second))
end
local function start()
    return pcall(assert(load(bootstrap, "@launcher.lua", "t", env)))
end

local first = "local updater = ...\n"
local second = "boot(updater)\n"
publish(first, second)
assert(start())
assert(files[current] == host["manifest.txt"] and api)
assert(downloads["first.lua"] == 1 and downloads["second.lua"] == 1)
assert(api.update() == false)
assert(downloads["first.lua"] == 1 and downloads["second.lua"] == 1,
    "Unchanged parts must not be downloaded again")

local oldManifest = files[current]
publish(first, second .. "-- changed\n")
assert(api.update() == true)
assert(downloads["first.lua"] == 1 and downloads["second.lua"] == 2,
    "Only the changed part must be downloaded")
assert(files[marker] == "pending")
failBoot = true
local ok = start()
assert(not ok and files[marker] == "booting")
failBoot = false
assert(start())
assert(files[current] == oldManifest and not files[marker] and #messages == 1,
    "A failed boot must restore the previous complete version")
local updated, reason = api.update()
assert(updated == nil and reason:find("previous update failed", 1, true))
api.retry()
assert(api.update() == true)
assert(start())
mockFs.delete(marker)
local obsoletePath = "/.launcher/launcher/old.lua.3.00000001"
files[obsoletePath] = "old"
assert(api.cleanCache() and not files[obsoletePath])
assert(files["/.launcher/launcher/second.lua." .. #second .. "." .. checksum(second)],
    "Cache cleanup must retain the previous version for recovery")

offline = true
assert(start(), "The cached launcher must start offline")
updated, reason = api.update()
assert(updated == nil and reason:find("offline", 1, true))
offline = false

local firstPath = "/.launcher/launcher/first.lua." .. #first .. "." .. checksum(first)
files[firstPath] = "damaged"
local previousDownloads = downloads["first.lua"]
assert(start(), "A damaged cached part must be repaired when online")
assert(files[firstPath] == first and downloads["first.lua"] == previousDownloads + 1)

local saved = files[current]
publish(first, "boot(updater)\n-- another change\n")
host["second.lua"] = "damaged"
updated, reason = api.update()
assert(updated == nil and reason:find("does not match", 1, true) and files[current] == saved,
    "A damaged download must not replace the active version")
publish(first, "this is not valid lua\n")
updated, reason = api.update()
assert(updated == nil and reason:find("do not compile", 1, true) and files[current] == saved,
    "A syntactically invalid update must not replace the active version")
host["manifest.txt"] = "../bad.lua 1 00000001\n"
updated, reason = api.update()
assert(updated == nil and reason:find("Invalid launcher manifest", 1, true) and files[current] == saved)

offline = true
files[current] = nil
ok, reason = start()
assert(not ok and reason:find("Cannot install launcher", 1, true),
    "A first install must report an offline failure")
print("Launcher updater tests passed.")
