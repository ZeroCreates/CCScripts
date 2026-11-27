local BASE_URL = "https://rift.zerocreates.org/computercraft/launcher/"
local DIRECTORY = "/.launcher/launcher"
local CURRENT = DIRECTORY .. "/manifest.txt"
local GOOD = DIRECTORY .. "/manifest.good"
local BAD = DIRECTORY .. "/manifest.bad"
local MARKER = "/.launcher/system/boot.pending"
local LEGACY_GOOD = "/.launcher/system/launcher.good"
local skipUpdate = false

local function normalize(contents)
    return (contents:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n"))
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local file, err = fs.open(path, "r")
    if not file then error("Cannot read " .. path .. ": " .. tostring(err), 0) end
    local ok, contents = pcall(file.readAll)
    local closed, closeError = pcall(file.close)
    if not ok or not closed then error("Cannot read " .. path .. ": " .. tostring(ok and closeError or contents), 0) end
    return contents
end

local function writeFile(path, contents)
    local file, err = fs.open(path, "w")
    if not file then error("Cannot write " .. path .. ": " .. tostring(err), 0) end
    local ok, writeError = pcall(file.write, contents)
    local closed, closeError = pcall(file.close)
    if not ok or not closed then error("Cannot write " .. path .. ": " .. tostring(ok and closeError or writeError), 0) end
end

local function replaceFile(path, contents)
    local temporary, backup = path .. ".tmp", path .. ".bak"
    if fs.exists(temporary) then fs.delete(temporary) end
    if fs.exists(backup) then
        if not fs.exists(path) then fs.move(backup, path) else fs.delete(backup) end
    end
    writeFile(temporary, contents)
    if fs.exists(path) then fs.move(path, backup) end
    local ok, err = pcall(fs.move, temporary, path)
    if not ok then
        if fs.exists(backup) and not fs.exists(path) then fs.move(backup, path) end
        error("Cannot install " .. path .. ": " .. tostring(err), 0)
    end
    if fs.exists(backup) then fs.delete(backup) end
end

local function recoverFile(path)
    if not fs.exists(path) and fs.exists(path .. ".bak") then fs.move(path .. ".bak", path) end
end

local function fetch(url)
    if not http or type(http.get) ~= "function" then error("HTTP is disabled.", 0) end
    local ok, response, reason, failedResponse = pcall(http.get, url)
    if not ok then error("Download failed: " .. tostring(response), 0) end
    if not response then
        if failedResponse then failedResponse.close() end
        error("Download failed: " .. tostring(reason), 0)
    end
    local code = response.getResponseCode and response.getResponseCode()
    local readOk, contents = pcall(response.readAll)
    local closed, closeError = pcall(response.close)
    if code and code ~= 200 then error("Download failed: HTTP " .. tostring(code), 0) end
    if not readOk or not closed then
        error("Download failed: " .. tostring(readOk and closeError or contents), 0)
    end
    if type(contents) ~= "string" or contents == "" then error("Download was empty: " .. url, 0) end
    return normalize(contents)
end

local function checksum(contents)
    local a, b = 1, 0
    for index = 1, #contents do
        a = (a + contents:byte(index)) % 65521
        b = (b + a) % 65521
    end
    return string.format("%08x", b * 65536 + a)
end

local function parseManifest(contents)
    contents = normalize(contents)
    local parts, seen = {}, {}
    for line in (contents .. "\n"):gmatch("(.-)\n") do
        if line ~= "" then
            local name, size, hash = line:match("^([a-z][a-z0-9-]*%.lua) (%d+) ([0-9a-f]+)$")
            size = tonumber(size)
            if not name or not size or size < 1 or size > 1048576 or #hash ~= 8 or seen[name] then
                error("Invalid launcher manifest entry: " .. line, 0)
            end
            seen[name] = true
            parts[#parts + 1] = { name = name, size = size, hash = hash }
        end
    end
    if #parts == 0 or #parts > 32 then error("Invalid launcher manifest part count.", 0) end
    return parts
end

local function partPath(part)
    return DIRECTORY .. "/" .. part.name .. "." .. part.size .. "." .. part.hash
end

local function validPart(contents, part)
    return type(contents) == "string" and #contents == part.size and checksum(contents) == part.hash
end

local function assemble(manifest, allowDownload)
    local source = {}
    for _, part in ipairs(parseManifest(manifest)) do
        local path = partPath(part)
        local contents = readFile(path)
        if not validPart(contents, part) then
            if not allowDownload then error("Missing or damaged launcher part: " .. part.name, 0) end
            contents = fetch(BASE_URL .. part.name)
            if not validPart(contents, part) then error("Launcher part does not match manifest: " .. part.name, 0) end
            replaceFile(path, contents)
        end
        source[#source + 1] = contents
    end
    local program, err = load(table.concat(source), "@rift-launcher", "t", _ENV)
    if not program then error("Launcher parts do not compile: " .. tostring(err), 0) end
    return program
end

local function restore()
    local good = readFile(GOOD)
    if not good then return false, "No previous launcher parts are available." end
    assemble(good, false)
    local current = readFile(CURRENT)
    if current then replaceFile(BAD, current) end
    replaceFile(CURRENT, good)
    return true
end

local function update()
    if skipUpdate then return nil, "the previous update failed; use recovery to retry" end
    local manifest = fetch(BASE_URL .. "manifest.txt")
    parseManifest(manifest)
    local current = readFile(CURRENT)
    local bad = readFile(BAD)
    if manifest ~= current and manifest == bad then
        return nil, "host version previously failed"
    end
    assemble(manifest, true)
    if manifest == current then return false end
    if current then
        assemble(current, false)
        replaceFile(GOOD, current)
        fs.makeDir("/.launcher/system")
        replaceFile(MARKER, "pending")
    end
    replaceFile(CURRENT, manifest)
    return current ~= nil
end

local function cleanCache()
    local keep = {}
    local current = readFile(CURRENT)
    if not current then error("Cannot clean launcher cache without an active manifest.", 0) end
    for _, manifest in ipairs({ current, readFile(GOOD) }) do
        for _, part in ipairs(parseManifest(manifest)) do keep[partPath(part)] = true end
    end
    for _, name in ipairs(fs.list(DIRECTORY)) do
        local hash = name:match("^[a-z][a-z0-9-]*%.lua%.%d+%.([0-9a-f]+)$")
        local path = DIRECTORY .. "/" .. name
        if hash and #hash == 8 and not keep[path] and not fs.isDir(path) then fs.delete(path) end
    end
end

local updater = {
    currentManifest = function() return readFile(CURRENT) end,
    update = function()
        local ok, result, reason = pcall(update)
        if not ok then return nil, tostring(result) end
        return result, reason
    end,
    restore = function()
        local ok, result, reason = pcall(restore)
        if not ok then return false, tostring(result) end
        return result, reason
    end,
    retry = function()
        if fs.exists(BAD) then fs.delete(BAD) end
        skipUpdate = false
    end,
    cleanCache = function()
        local ok, err = pcall(cleanCache)
        if not ok then return false, tostring(err) end
        return true
    end,
}

fs.makeDir(DIRECTORY)
recoverFile(CURRENT)
recoverFile(GOOD)
recoverFile(MARKER)
if readFile(MARKER) == "booting" then
    local restored, reason = updater.restore()
    if restored then
        fs.delete(MARKER)
        skipUpdate = true
        printError("Previous launcher update failed; restored the last good version.")
    elseif fs.exists(LEGACY_GOOD) then
        local legacy = readFile(LEGACY_GOOD)
        local starter = readFile("/launcher.lua")
        if starter then replaceFile("/.launcher/system/launcher.bad", starter) end
        replaceFile("/launcher.lua", legacy)
        fs.delete(MARKER)
        printError("Previous launcher update failed; restored the legacy launcher.")
        os.reboot()
        return
    else
        error("Previous launcher update failed and could not be restored: " .. tostring(reason), 0)
    end
elseif fs.exists(MARKER) then
    replaceFile(MARKER, "booting")
end

local manifest = readFile(CURRENT)
if not manifest then
    local _, err = updater.update()
    if err then error("Cannot install launcher: " .. err, 0) end
    manifest = readFile(CURRENT)
end
local ok, program = pcall(assemble, manifest, false)
if not ok then
    local _, err = updater.update()
    if err then error("Cannot load cached launcher: " .. tostring(program) .. "; " .. err, 0) end
    manifest = readFile(CURRENT)
    program = assemble(manifest, false)
end
program(updater)
