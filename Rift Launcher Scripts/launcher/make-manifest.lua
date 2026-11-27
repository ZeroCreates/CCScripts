local directory = fs.getDir(shell.getRunningProgram())
local names = { "network.lua", "tasks.lua", "system.lua", "apps.lua", "boot.lua" }
local entries = {}

for _, name in ipairs(names) do
    local path = fs.combine(directory, name)
    local file, err = fs.open(path, "r")
    if not file then error("Cannot read " .. path .. ": " .. tostring(err), 0) end
    local contents = file.readAll()
    file.close()
    contents = contents:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local a, b = 1, 0
    for index = 1, #contents do
        a = (a + contents:byte(index)) % 65521
        b = (b + a) % 65521
    end
    entries[#entries + 1] = string.format("%s %d %08x", name, #contents, b * 65536 + a)
end

local path = fs.combine(directory, "manifest.txt")
local file, err = fs.open(path, "w")
if not file then error("Cannot write " .. path .. ": " .. tostring(err), 0) end
file.write(table.concat(entries, "\n") .. "\n")
file.close()
print("Updated " .. path)
