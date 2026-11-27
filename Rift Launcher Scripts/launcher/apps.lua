local function runHomeProgram(programPath, profileContext, ...)
    local homeDirectory = profileContext.homeDirectory
    local currentUser = profileContext.user
    local recoveryRootAccess = profileContext.recovery == true
    local recoveryProtectedPaths = {
        ".launcher/profile-password.json",
        ".launcher/profile-passwords.json",
        ".launcher/.data-key",
    }
    local function isRecoveryProtectedPath(path)
        if not recoveryRootAccess then return false end
        local normalizedPath = tostring(path):gsub("^/+", ""):lower()
        for _, protectedPath in ipairs(recoveryProtectedPaths) do
            if normalizedPath == protectedPath
                or normalizedPath:sub(1, #protectedPath + 1) == protectedPath .. "."
                or normalizedPath:sub(1, #protectedPath + 1) == protectedPath .. "/" then
                return true
            end
        end
        return false
    end
    local function containsRecoveryProtectedPath(path)
        if not recoveryRootAccess then return false end
        local normalizedPath = tostring(path):gsub("^/+", ""):gsub("/+$", ""):lower()
        if normalizedPath == "" then return true end
        for _, protectedPath in ipairs(recoveryProtectedPaths) do
            if protectedPath:sub(1, #normalizedPath + 1) == normalizedPath .. "/" then
                return true
            end
        end
        return false
    end
    local function getDriveMounts()
        local mounts, driveNames = {}, {}
        if type(peripheral) ~= "table" or type(peripheral.getNames) ~= "function" then
            return mounts
        end
        for _, name in ipairs(peripheral.getNames()) do
            local typeOk, peripheralType = pcall(peripheral.getType, name)
            local mountKind
            local function hasType(expected)
                if peripheralType == expected then return true end
                if type(peripheralType) == "table" then
                    for _, attachedType in ipairs(peripheralType) do
                        if attachedType == expected then return true end
                    end
                end
                return false
            end
            if typeOk and hasType("hard_drive") then
                mountKind = "hard_drive"
            elseif typeOk and hasType("drive") then
                mountKind = "disk"
            end
            if mountKind then
                driveNames[#driveNames + 1] = { name = name, kind = mountKind }
            end
        end
        if #driveNames == 0 then return mounts end

        local access = {}
        for _, drive in ipairs(driveNames) do
            if access[drive.kind] == nil then
                local permissionType = drive.kind == "hard_drive" and "hard_drive" or "drive"
                local permissionLabel = drive.kind == "hard_drive" and "hard drive" or "drive"
                access[drive.kind] = riftModules.check(
                    "peripheral:" .. permissionType,
                    "your " .. permissionLabel,
                    riftModules.appName()
                )
            end
        end
        local hasAccess = false
        for _, granted in pairs(access) do
            if granted then
                hasAccess = true
                break
            end
        end
        if not hasAccess then return mounts, "Drive access was denied." end

        local mounted = {}
        for _, attachedDrive in ipairs(driveNames) do
            if access[attachedDrive.kind] then
                local wrapOk, drive = pcall(peripheral.wrap, attachedDrive.name)
                if wrapOk and drive and type(drive.getMountPath) == "function" then
                    local mountOk, mountPath = pcall(drive.getMountPath)
                    if mountOk and type(mountPath) == "string" then
                        mountPath = mountPath:gsub("^/+", ""):gsub("/+$", "")
                        if mountPath:match("^[%w_%-]+$") then
                            mounted[mountPath] = {
                                path = mountPath,
                                kind = attachedDrive.kind,
                                peripheral = attachedDrive.name,
                            }
                        end
                    end
                end
            end
        end
        for _, mount in pairs(mounted) do
            mounts[#mounts + 1] = mount
        end
        table.sort(mounts, function(first, second)
            return first.path:lower() < second.path:lower()
        end)
        local aliases, counts = { hard_drive = "HD", disk = "D" }, { hard_drive = 0, disk = 0 }
        for _, mount in ipairs(mounts) do
            counts[mount.kind] = counts[mount.kind] + 1
            mount.alias = aliases[mount.kind] .. counts[mount.kind] .. "://"
        end
        return mounts
    end

    local function resolveProfilePath(username, profilePath)
        if username == currentUser then
            return nativeFs.combine(homeDirectory, profilePath)
        end
        if not recoveryRootAccess
            and (type(profileContext.admins) ~= "table" or profileContext.admins[currentUser] ~= true) then
            return nil
        end
        if not recoveryRootAccess then
            local authorized, accessError = authorizeProfileAccess(username, profileContext)
            if not authorized then return nil, accessError end
        end
        return nativeFs.combine(USER_ROOT, username, profilePath)
    end

    local normalizedHome = homeDirectory:gsub("^/+", ""):gsub("/+$", "")
    local normalizedProgram = programPath:gsub("^/+", ""):gsub("/+$", "")
    local virtualProgram
    if normalizedProgram == normalizedHome then
        virtualProgram = ""
    elseif normalizedProgram:sub(1, #normalizedHome + 1) == normalizedHome .. "/" then
        virtualProgram = normalizedProgram:sub(#normalizedHome + 2)
    else
        error("The program is outside the active profile home.", 0)
    end

    local virtualDirectory = ""
    local locationDirectories = {
        desktop = "Files/Desktop",
        documents = "Files/Documents",
        downloads = "Files/Downloads",
        audio = "Files/Audio",
    }
    local function normalizeSegments(path, initialDirectory)
        local segments = {}
        for segment in (initialDirectory or ""):gmatch("[^/]+") do
            table.insert(segments, segment)
        end
        for segment in path:gmatch("[^/]+") do
            if segment == ".." then
                if #segments > 0 then table.remove(segments) end
            elseif segment ~= "." then
                table.insert(segments, segment)
            end
        end
        return table.concat(segments, "/")
    end

    local function normalizeVirtualPath(path)
        if type(path) ~= "string" then
            error("Filesystem paths must be strings.", 0)
        end
        path = path:gsub("%%([%w_]+)%%", function(location)
            local directory = locationDirectories[location:lower()]
            return directory and ("/" .. directory) or ("%" .. location .. "%")
        end)
        local alias, aliasPath = path:match("^([%w@#?]+://)(.*)$")
        if alias then return alias .. normalizeSegments(aliasPath) end
        local initialDirectory = path:sub(1, 1) ~= "/" and virtualDirectory or ""
        return normalizeSegments(path, initialDirectory)
    end

    local function physicalPath(path)
        local normalizedPath = normalizeVirtualPath(path)
        local alias, aliasPath = normalizedPath:match("^([%w@#?]+://)(.*)$")
        if alias == "H://" then
            return nativeFs.combine(homeDirectory, aliasPath)
        elseif alias == "ROOT://" then
            if not recoveryRootAccess then return nil end
            local target = aliasPath == "" and "/" or nativeFs.combine("/", aliasPath)
            if isRecoveryProtectedPath(target) then error("This path is unavailable in recovery mode.", 0) end
            return target
        elseif alias == "S://" then
            if not recoveryRootAccess then return nil end
            local target = nativeFs.combine(SYSTEM_APP_DIRECTORY, aliasPath)
            if isRecoveryProtectedPath(target) then error("This path is unavailable in recovery mode.", 0) end
            return target
        elseif alias then
            local otherUsername = alias:match("^H@([%w_-]+)://$")
            if otherUsername then
                return resolveProfilePath(otherUsername, aliasPath)
            end
            if alias:match("^D%d+://$") or alias:match("^HD%d+://$")
                or alias:match("^%?%?%d+://$") then
                for _, mount in ipairs(getDriveMounts()) do
                    if mount.alias == alias then
                        return nativeFs.combine("/", mount.path, aliasPath)
                    end
                end
            end
            return nil
        end
        if recoveryRootAccess then
            if type(path) == "string" and path:sub(1, 1) == "/"
                and (normalizedPath == "apps" or normalizedPath:sub(1, 5) == "apps/") then
                return nativeFs.combine(homeDirectory, normalizedPath)
            end
            local target = normalizedPath == "" and "/" or nativeFs.combine("/", normalizedPath)
            if isRecoveryProtectedPath(target) then
                error("This path is unavailable in recovery mode.", 0)
            end
            return target
        end
        if type(path) == "string" and path:sub(1, 1) == "/" then
            local username, profilePath = normalizedPath:match("^users/([%w_-]+)/*(.*)$")
            if username then
                return resolveProfilePath(username, profilePath)
            end
        end
        return nativeFs.combine(homeDirectory, normalizedPath)
    end

    local function virtualAbsolute(path)
        local normalized = normalizeVirtualPath(path)
        if normalized:match("^[%w@#?]+://") then return normalized end
        return normalized == "" and "/" or "/" .. normalized
    end

    local function createStorageModule()
        local storageRoot = nativeFs.combine("/.launcher/user-data", currentUser)

        local function resolvePath(path)
            if type(path) ~= "string" or #path < 1 or #path > 160
                or path:sub(1, 1) == "/" or path:sub(-1) == "/"
                or path:find("//", 1, true) or path:find("\\", 1, true) then
                return nil, "Storage paths must be relative names."
            end
            local segments = {}
            for segment in path:gmatch("[^/]+") do
                if segment == "." or segment == ".." or not segment:match("^[%w_.%-]+$") then
                    return nil, "Storage paths may contain only letters, numbers, dots, underscores, and dashes."
                end
                table.insert(segments, segment)
            end
            if #segments == 0 then return nil, "A storage name is required." end
            return nativeFs.combine(storageRoot, table.concat(segments, "/"))
        end

        local api = {}
        function api.read(path)
            local target, pathError = resolvePath(path)
            if not target then return nil, pathError end
            if not nativeFs.exists(target) then return nil, "Stored data was not found." end
            if nativeFs.isDir(target) then return nil, "Stored data name refers to a folder." end
            local file = nativeFs.open(target, "r")
            if not file then return nil, "Could not open stored data." end
            local contents = file.readAll()
            file.close()
            local decrypted, wasEncrypted, decryptError = decryptData(contents)
            if not decrypted then
                return nil, "Could not decrypt stored data: " .. tostring(decryptError)
            end
            contents = decrypted
            local ok, value = pcall(textutils.unserializeJSON, contents)
            if not ok then return nil, "Stored data is not valid JSON." end
            if not wasEncrypted then
                local saved, saveError = api.write(path, value)
                if not saved then
                    return nil, "Stored data was read, but could not be encrypted: "
                        .. tostring(saveError)
                end
            end
            return value
        end

        function api.write(path, value)
            local target, pathError = resolvePath(path)
            if not target then return false, pathError end
            local serialized, contents = pcall(textutils.serializeJSON, value)
            if not serialized or type(contents) ~= "string" then
                return false, "Value must be serializable as JSON."
            end
            local protected, protectError = encryptData(contents)
            if not protected then
                return false, "Could not encrypt stored data: " .. tostring(protectError)
            end
            contents = protected
            if nativeFs.exists(target) and nativeFs.isDir(target) then
                return false, "Stored data name refers to a folder."
            end

            local directory = nativeFs.getDir(target)
            if directory ~= "" then
                local made, makeError = pcall(nativeFs.makeDir, directory)
                if not made then return false, "Could not create storage folder: " .. tostring(makeError) end
            end
            local temporary = target .. ".tmp"
            local backup = target .. ".bak"
            local file = nativeFs.open(temporary, "w")
            if not file then return false, "Could not create the storage staging file." end
            file.write(contents)
            file.close()

            if nativeFs.exists(backup) then nativeFs.delete(backup) end
            if nativeFs.exists(target) then
                local backedUp, backupError = pcall(nativeFs.move, target, backup)
                if not backedUp then
                    nativeFs.delete(temporary)
                    return false, "Could not back up stored data: " .. tostring(backupError)
                end
            end
            local moved, moveError = pcall(nativeFs.move, temporary, target)
            if not moved then
                if nativeFs.exists(temporary) then nativeFs.delete(temporary) end
                if nativeFs.exists(backup) then nativeFs.move(backup, target) end
                return false, "Could not save stored data: " .. tostring(moveError)
            end
            if nativeFs.exists(backup) then nativeFs.delete(backup) end
            return true
        end

        function api.delete(path)
            local target, pathError = resolvePath(path)
            if not target then return false, pathError end
            if not nativeFs.exists(target) then return false, "Stored data was not found." end
            if nativeFs.isDir(target) then return false, "Stored data name refers to a folder." end
            local ok, deleteError = pcall(nativeFs.delete, target)
            if not ok then return false, "Could not delete stored data: " .. tostring(deleteError) end
            return true
        end

        function api.list(path)
            local target = storageRoot
            if path ~= nil and path ~= "" then
                local pathError
                target, pathError = resolvePath(path)
                if not target then return nil, pathError end
            end
            if not nativeFs.exists(target) then return {} end
            if not nativeFs.isDir(target) then return nil, "Storage path is not a folder." end
            return nativeFs.list(target)
        end

        local function migrateLegacyDirectory(directory, relativeDirectory)
            local migration = {}
            if not nativeFs.exists(directory) then return end
            for _, name in ipairs(nativeFs.list(directory)) do
                local path = nativeFs.combine(directory, name)
                local relativePath = relativeDirectory == ""
                    and name or relativeDirectory .. "/" .. name
                if nativeFs.isDir(path) then
                    migrateLegacyDirectory(path, relativePath)
                else
                    local file = nativeFs.open(path, "r")
                    if not file then
                        error("Could not read existing private storage file " .. relativePath .. ".", 0)
                    end
                    local contents = file.readAll()
                    file.close()
                    local plaintext, wasEncrypted, decryptError = decryptData(contents)
                    if not plaintext then
                        error("Could not decrypt private storage file " .. relativePath .. ": "
                            .. tostring(decryptError), 0)
                    end
                    if not wasEncrypted then
                        local protected, protectError = encryptData(plaintext)
                        if not protected then
                            error("Could not encrypt private storage file " .. relativePath
                                .. ": " .. tostring(protectError), 0)
                        end
                        migration.temporary, migration.backup = path .. ".enc-tmp", path .. ".enc-bak"
                        if nativeFs.exists(migration.temporary) or nativeFs.exists(migration.backup) then
                            error("Could not encrypt private storage file " .. relativePath
                                .. ": an encryption recovery file already exists.", 0)
                        end
                        local output = nativeFs.open(migration.temporary, "w")
                        if not output then
                            error("Could not create encryption staging file for " .. relativePath .. ".", 0)
                        end
                        migration.wrote, migration.writeError = pcall(output.write, protected)
                        migration.closed, migration.closeError = pcall(output.close)
                        if not migration.wrote or not migration.closed then
                            if nativeFs.exists(migration.temporary) then nativeFs.delete(migration.temporary) end
                            error("Could not write encrypted storage file " .. relativePath .. ": "
                                .. tostring(not migration.wrote and migration.writeError or migration.closeError), 0)
                        end
                        migration.backedUp, migration.backupError = pcall(nativeFs.move, path, migration.backup)
                        if not migration.backedUp then
                            nativeFs.delete(migration.temporary)
                            error("Could not back up private storage file " .. relativePath .. ": "
                                .. tostring(migration.backupError), 0)
                        end
                        migration.moved, migration.moveError = pcall(
                            nativeFs.move, migration.temporary, path)
                        if not migration.moved then
                            if nativeFs.exists(migration.temporary) then nativeFs.delete(migration.temporary) end
                            migration.restored, migration.restoreError = pcall(
                                nativeFs.move, migration.backup, path)
                            error("Could not install encrypted storage file " .. relativePath .. ": "
                                .. tostring(migration.moveError)
                                .. (migration.restored and "" or "; restoring the backup also failed: "
                                    .. tostring(migration.restoreError)), 0)
                        end
                        nativeFs.delete(migration.backup)
                    end
                end
            end
        end

        local migrated, migrationError = pcall(migrateLegacyDirectory, storageRoot, "")
        if not migrated then
            error("Could not migrate private storage: " .. tostring(migrationError), 0)
        end

        return api
    end

    local packageState = {
        loaded = {},
        preload = {},
    }

    local function createEnvironment(parent, runningProgram)
        term.clear()
        term.setCursorPos(1, 1)
        local environment = {}
        for name, value in pairs(_ENV) do environment[name] = value end
        if type(parent) == "table" then
            for name, value in pairs(parent) do environment[name] = value end
        end

        local sandboxFs = {}
        sandboxFs.chooseSaveLocation = function()
            local mounts, mountError = getDriveMounts()
            if mountError then return nil, mountError end
            if #mounts == 0 then return "H://" end

            local options = { "Home directory (H://)" }
            for _, mount in ipairs(mounts) do
                options[#options + 1] = (mount.kind == "hard_drive" and "Hard drive" or "Disk")
                    .. " (" .. mount.alias .. ")"
            end
            local choice = riftModules.ui().menu("Choose save location", options)
            if not choice then return nil end
            if choice == 1 then return "H://" end
            return mounts[choice - 1].alias
        end
        sandboxFs.combine = function(...)
            local parts = { ... }
            local joined = ""
            for index, part in ipairs(parts) do
                if type(part) ~= "string" then
                    error("Filesystem paths must be strings.", 0)
                end
                if index == 1 then
                    joined = part
                elseif joined == "" then
                    joined = part
                else
                    joined = joined .. "/" .. part
                end
            end
            return virtualAbsolute(joined)
        end
        sandboxFs.getName = function(path)
            if isRecoveryProtectedPath(path) then error("This path is unavailable in recovery mode.", 0) end
            local target = physicalPath(path)
            if not target then return nil end
            return nativeFs.getName(target)
        end
        sandboxFs.getDir = function(path)
            if isRecoveryProtectedPath(path) then error("This path is unavailable in recovery mode.", 0) end
            local normalized = normalizeVirtualPath(path)
            local alias, aliasPath = normalized:match("^([%w@#?]+://)(.*)$")
            local target = physicalPath(path)
            if not target then return nil end
            if alias then return alias .. nativeFs.getDir(aliasPath) end
            local directory = nativeFs.getDir(normalized)
            return directory == "" and "/" or "/" .. directory
        end

        local pathFunctions = {
            "exists", "isDir", "list", "makeDir", "delete", "getSize",
            "getFreeSpace", "getDrive", "isDriveRoot", "isReadOnly",
            "getCapacity", "attributes", "open",
        }
        for _, name in ipairs(pathFunctions) do
            if type(nativeFs[name]) == "function" then
                local nativeFunction = nativeFs[name]
                if name == "list" then
                    sandboxFs[name] = function(path, ...)
                        local target = physicalPath(path)
                        if not target then return nil end
                        local entries = nativeFunction(target, ...)
                        if not recoveryRootAccess then return entries end
                        local visible = {}
                        for _, entry in ipairs(entries) do
                            if not isRecoveryProtectedPath(nativeFs.combine(target, entry)) then
                                visible[#visible + 1] = entry
                            end
                        end
                        return visible
                    end
                elseif name == "delete" then
                    sandboxFs[name] = function(path, ...)
                        local target = physicalPath(path)
                        if not target then return nil end
                        if containsRecoveryProtectedPath(target) then
                            error("This location is unavailable in recovery mode.", 0)
                        end
                        return nativeFunction(target, ...)
                    end
                else
                    sandboxFs[name] = function(path, ...)
                        local target = physicalPath(path)
                        if not target then return nil end
                        return nativeFunction(target, ...)
                    end
                end
            end
        end
        for _, name in ipairs({ "move", "copy" }) do
            if type(nativeFs[name]) == "function" then
                local nativeFunction = nativeFs[name]
                sandboxFs[name] = function(source, destination, ...)
                    local sourcePath = physicalPath(source)
                    local destinationPath = physicalPath(destination)
                    if not sourcePath or not destinationPath then return nil end
                    if containsRecoveryProtectedPath(sourcePath)
                        or containsRecoveryProtectedPath(destinationPath) then
                        error("This location is unavailable in recovery mode.", 0)
                    end
                    return nativeFunction(sourcePath, destinationPath, ...)
                end
            end
        end
        if type(nativeFs.find) == "function" then
            sandboxFs.find = function(pattern)
                local results = {}
                local physicalHome = nativeFs.combine(homeDirectory, "")
                local normalizedPattern = normalizeVirtualPath(pattern)
                local alias = normalizedPattern:match("^([%w@#?]+://)")
                if alias then
                    local base = physicalPath(alias)
                    local target = physicalPath(pattern)
                    if not base or not target then return nil end
                    local normalizedBase = base:gsub("^/+", ""):gsub("/+$", "")
                    for _, found in ipairs(nativeFs.find(target)) do
                        local normalizedFound = found:gsub("^/+", "")
                        if not isRecoveryProtectedPath(found)
                            and (normalizedFound == normalizedBase
                                or normalizedFound:sub(1, #normalizedBase + 1) == normalizedBase .. "/") then
                            local suffix = normalizedFound == normalizedBase and ""
                                or normalizedFound:sub(#normalizedBase + 2)
                            results[#results + 1] = alias .. suffix
                        end
                    end
                    return results
                end
                if recoveryRootAccess then
                    local target = physicalPath(pattern)
                    if not target then return nil end
                    for _, found in ipairs(nativeFs.find(target)) do
                        if not isRecoveryProtectedPath(found) then
                            results[#results + 1] = "/" .. found:gsub("^/+", "")
                        end
                    end
                    return results
                end
                local match = {}
                match.username = normalizedPattern:match("^users/([%w_-]+)/")
                    or normalizedPattern:match("^users/([%w_-]+)$")
                match.profileRoot = match.username and nativeFs.combine(USER_ROOT, match.username)
                match.target = physicalPath(pattern)
                if not match.target then return nil end
                for _, found in ipairs(nativeFs.find(match.target)) do
                    match.normalizedFound = found:gsub("^/+", "")
                    if match.normalizedFound == physicalHome then
                        table.insert(results, "/")
                    elseif match.normalizedFound:sub(1, #physicalHome + 1) == physicalHome .. "/" then
                        table.insert(results, "/" .. match.normalizedFound:sub(#physicalHome + 2))
                    elseif match.profileRoot
                        and (match.normalizedFound == match.profileRoot
                            or match.normalizedFound:sub(1, #match.profileRoot + 1)
                                == match.profileRoot .. "/") then
                        table.insert(results, "/" .. match.normalizedFound)
                    end
                end
                return results
            end
        end
        if type(nativeFs.complete) == "function" then
            sandboxFs.complete = function(path, location, includeFiles, includeDirs)
                local completion = { normalized = normalizeVirtualPath(path) }
                local alias, aliasPath = completion.normalized:match("^([%w@#?]+://)(.*)$")
                local pathForParts = alias and aliasPath or path
                local pathDirectory = nativeFs.getDir(pathForParts)
                local name = nativeFs.getName(pathForParts)
                local baseDirectory
                if alias then
                    baseDirectory = alias .. pathDirectory
                else
                    baseDirectory = path:sub(1, 1) == "/" and "/" or (location or virtualDirectory)
                    baseDirectory = normalizeVirtualPath(
                        baseDirectory .. (pathDirectory ~= "" and "/" .. pathDirectory or "")
                    )
                end
                completion.directory = physicalPath(baseDirectory)
                if not completion.directory then return nil end
                completion.items = nativeFs.complete(
                    name,
                    completion.directory,
                    includeFiles,
                    includeDirs
                )
                completion.prefix = pathDirectory ~= "" and pathDirectory .. "/" or ""
                completion.result = {}
                for _, item in ipairs(completion.items) do
                    completion.physical = nativeFs.combine(completion.directory, item)
                    if not isRecoveryProtectedPath(completion.physical) then
                        table.insert(completion.result, (alias or "") .. completion.prefix .. item)
                    end
                end
                return completion.result
            end
        end

        local sandboxOs = {}
        for name, value in pairs(nativeOs) do sandboxOs[name] = value end
        sandboxOs.loadAPI = nil
        sandboxOs.unloadAPI = nil
        local currentEnvironment = environment
        sandboxOs.run = function(parent, path, ...)
            local virtualPath = normalizeVirtualPath(path)
            local target = nativeFs.combine(homeDirectory, virtualPath)
            if not nativeFs.exists(target) or nativeFs.isDir(target) then return false end
            local parentEnvironment = type(parent) == "table" and parent or currentEnvironment
            local child = createEnvironment(parentEnvironment, virtualPath)
            return nativeOs.run(child, target, ...)
        end

        local sandboxShell
        sandboxShell = {
            dir = function() return virtualDirectory end,
            setDir = function(path)
                local target = physicalPath(path)
                if not nativeFs.isDir(target) then return false end
                virtualDirectory = normalizeVirtualPath(path)
                return true
            end,
            getRunningProgram = function() return virtualAbsolute(runningProgram) end,
            resolveProgram = function(path)
                if type(path) ~= "string" then return nil end
                local target = normalizeVirtualPath(path)
                local candidates = { target }
                if not path:find("/", 1, true) then
                    table.insert(candidates, normalizeVirtualPath("apps/" .. path))
                end
                for _, candidate in ipairs(candidates) do
                    local resolved = nativeFs.combine(homeDirectory, candidate)
                    if nativeFs.exists(resolved) and not nativeFs.isDir(resolved) then
                        return candidate == "" and "/" or "/" .. candidate
                    end
                end
                return nil
            end,
            run = function(path, ...)
                local resolved = sandboxShell.resolveProgram(path)
                if not resolved then return false end
                return sandboxOs.run(currentEnvironment, resolved, ...)
            end,
            execute = function(path, ...)
                return sandboxShell.run(path, ...)
            end,
            path = function() return "." end,
        }

        environment.fs = sandboxFs
        environment.os = sandboxOs
        environment.shell = sandboxShell
        environment.launcherTheme = getThemeInfo()
        local storageModule = createStorageModule()
        -- Each sandbox gets its own rift table so rift.storage is bound to this profile.
        local sandboxRift = {}
        for name, value in pairs(riftApi) do sandboxRift[name] = value end
        sandboxRift.storage = storageModule
        sandboxRift.notify = function(text, options)
            local merged = {}
            if type(options) == "table" then
                for key, value in pairs(options) do merged[key] = value end
            end
            merged.app = riftModules.appName()
            return notifyUser(text, merged)
        end
        sandboxRift.ui = riftModules.ui()
        sandboxRift.account = riftModules.account(storageModule, sandboxRift.ui)
        sandboxRift.cache = riftModules.cache
        sandboxRift.networkSession = riftWifiState.session
        sandboxRift.networkRequest = riftModules.networkRequest
        sandboxRift.permissions = {
            has = function(capability)
                local key = tostring(currentUser) .. ":cap:" .. tostring(capability)
                local saved = bgServices.permissions()[key]
                return saved == true or riftModules.sessionGrants[key] == true
            end,
            request = function(capability, label)
                return riftModules.check(tostring(capability), label, riftModules.appName())
            end,
            revoke = function(capability) riftModules.revoke(tostring(capability)) end,
            list = riftModules.list,
        }
        environment.peripheral = riftModules.peripheral()
        environment.rift = sandboxRift
        environment.storage = sandboxRift.storage
        environment.wifi = riftWifiState.module()
        environment.wifi_http = riftWifiState.httpModule()
        environment._G = environment
        environment.debug = nil
        environment.package = packageState
        environment.commands = nil
        environment.require = function(moduleName)
            if type(moduleName) ~= "string" then
                error("Module name must be a string.", 2)
            end
            local loaded = packageState.loaded[moduleName]
            if loaded ~= nil then return loaded end

            local loader = packageState.preload[moduleName]
            if loader ~= nil then
                if type(loader) ~= "function" then
                    error("Preloaded module '" .. moduleName .. "' must be a function.", 2)
                end
                packageState.loaded[moduleName] = true
                local ok, result = pcall(loader, moduleName)
                if not ok then
                    packageState.loaded[moduleName] = nil
                    error(result, 2)
                end
                if result ~= nil and packageState.loaded[moduleName] == true then
                    packageState.loaded[moduleName] = result
                end
                return packageState.loaded[moduleName]
            end

            if moduleName == "package" then return packageState end
            if moduleName == "storage" or moduleName == "rift" then
                if moduleName == "rift" then
                    packageState.loaded.rift = sandboxRift
                    return sandboxRift
                end
                packageState.loaded.storage = storageModule
                return storageModule
            end
            if moduleName == "wifi_http" then
                local api, reason = riftWifiState.httpModule()
                if not api then error(reason, 2) end
                packageState.loaded.wifi_http = api
                return api
            end
            if moduleName == "cc.pretty" and type(nativeRequire) == "function" then
                local ok, result = pcall(nativeRequire, moduleName)
                if not ok then error(result, 2) end
                packageState.loaded[moduleName] = result
                return result
            end
            error("Only preloaded modules, storage, rift, wifi_http, and cc.pretty are available to profile apps.", 2)
        end
        environment.loadfile = nil
        environment.dofile = nil
        environment.loadstring = nil
        environment.getfenv = nil
        environment.setfenv = nil
        environment.io = nil
        environment.help = nil
        environment.settings = nil
        environment.multishell = nil
        if type(environment.paintutils) == "table" then
            local safePaintutils = {}
            for name, value in pairs(environment.paintutils) do safePaintutils[name] = value end
            if type(environment.paintutils.loadImage) == "function" then
                local nativeLoadImage = environment.paintutils.loadImage
                safePaintutils.loadImage = function(path)
                    return nativeLoadImage(physicalPath(path))
                end
            end
            environment.paintutils = safePaintutils
        end
        if type(environment.cc) == "table" then
            local safeCc = {}
            for name, value in pairs(environment.cc) do
                if name ~= "require" and name ~= "internal" then safeCc[name] = value end
            end
            environment.cc = safeCc
        end
        if type(load) == "function" then
            local nativeLoad = load
            environment.load = function(chunk, chunkName, mode, chunkEnvironment)
                return nativeLoad(chunk, chunkName, mode, chunkEnvironment or environment)
            end
        end
        return environment
    end

    local environment = createEnvironment(_ENV, virtualProgram)
    local target = nativeFs.combine(homeDirectory, virtualProgram)
    return nativeOs.run(environment, target, ...)
end

-- Background services, modelled on Windows services: each is installed with a display name,
-- a startup type (automatic, manual or disabled) and a recovery action, then started and
-- stopped by name. They run headless with no window, focus or input events.
local START_TYPES = { automatic = true, manual = true, disabled = true }

bgServices.configPath = function()
    return homeDirectory and (homeDirectory .. "/.services.json")
end

bgServices.load = function()
    local path = bgServices.configPath()
    if not path or not fs.exists(path) then return {} end
    local handle = fs.open(path, "r")
    if not handle then return {} end
    local contents = handle.readAll()
    handle.close()
    local ok, data = pcall(textutils.unserializeJSON, contents)
    return ok and type(data) == "table" and data or {}
end

bgServices.save = function(config)
    local path = bgServices.configPath()
    if not path then return false end
    local handle = fs.open(path, "w")
    if not handle then return false end
    handle.write(textutils.serializeJSON(config))
    handle.close()
    return true
end

bgServices.find = function(name)
    for _, service in ipairs(bgServices.list) do
        if service.name == name then return service end
    end
end

bgServices.remove = function(service)
    for index, candidate in ipairs(bgServices.list) do
        if candidate == service then
            table.remove(bgServices.list, index)
            return
        end
    end
end

bgServices.resume = function(service, event)
    local previousTerm = term.current()
    local previousChain = inAppChain
    inAppChain = true
    term.redirect(service.window)
    local previousQuiet = bgServices.quiet
    local previousHosting = bgServices.hosting
    local previousApp = bgServices.currentApp
    bgServices.hosting = service.isHost and service or nil
    bgServices.currentApp = service.appPath or previousApp
    bgServices.quiet = true
    local packed = table.pack(coroutine.resume(service.co, table.unpack(event, 1, event.n)))
    bgServices.currentApp = previousApp
    bgServices.hosting = previousHosting
    bgServices.quiet = previousQuiet
    term.redirect(previousTerm)
    inAppChain = previousChain
    service.filter = packed[2]
    if coroutine.status(service.co) == "dead" then
        service.finished = true
        service.packed = packed
    end
end

-- Last non-blank line the service printed; its only way to say why it failed.
bgServices.lastOutput = function(service)
    local _, height = service.window.getSize()
    for row = height, 1, -1 do
        local ok, line = pcall(service.window.getLine, row)
        if ok and type(line) == "string" and line:match("%S") then
            return (line:gsub("%s+$", ""))
        end
    end
end

bgServices.finish = function(service)
    bgServices.remove(service)
    if service.stopping then return end
    local failed = service.packed[1] == false or service.packed[2] == false
    if not failed then
        bgServices.status[service.name] = "Stopped"
        bootLog("SERVICE " .. service.name .. " stopped by itself")
        return
    end
    local detail = tostring(service.packed[1] == false and service.packed[2] or bgServices.lastOutput(service) or "unknown error")
    bgServices.status[service.name] = "Failed: " .. detail
    bootLog("SERVICE " .. service.name .. " failed: " .. detail)
    notifyUser(service.display .. " service failed: " .. detail)
    local entry = bgServices.load()[service.name]
    local crashes = (bgServices.crashes[service.name] or 0) + 1
    bgServices.crashes[service.name] = crashes
    -- Recovery action "restart" retries with a growing delay, giving up after five failures.
    if entry and entry.recovery == "restart" and entry.startType ~= "disabled" and crashes <= 5 then
        local timer = nativeOs.startTimer(5 * 2 ^ (crashes - 1))
        bgServices.restarts[timer] = service.name
    end
end

bgServices.launch = function(name, entry)
    if bgServices.find(name) then return false, "Service is already running." end
    if not homeDirectory then return false, "Nobody is signed in." end
    if not window or not window.create then return false, "Windows are unavailable." end
    local physical = fs.combine(homeDirectory, entry.path)
    if not fs.exists(physical) or fs.isDir(physical) then
        bgServices.status[name] = "Failed: program not found"
        return false, "Program not found: " .. tostring(entry.path)
    end
    local width, height = term.native().getSize()
    local service = {
        name = name,
        display = entry.displayName or name,
        co = coroutine.create(runHomeProgram),
        window = window.create(term.native(), 1, 1, width, height, false),
    }
    local context = {
        user = currentUser,
        homeDirectory = homeDirectory,
        passwords = profilePasswords,
        admins = profileAdmins,
        authorized = authorizedProfiles,
        recovery = recoverySession,
    }
    bgServices.list[#bgServices.list + 1] = service
    bgServices.status[name] = "Running"
    bootLog("SERVICE " .. name .. " starting (" .. tostring(entry.path) .. ")")
    bgServices.resume(service, table.pack(physical, context, homeDirectory))
    if service.finished then bgServices.finish(service) end
    return true
end

-- Runs a Lua function as a headless service. It lives until it ends, is stopped, or the user signs out.
bgServices.spawn = function(name, fn, displayName)
    if bgServices.find(name) then return false, "Service is already running." end
    if not window or not window.create then return false, "Windows are unavailable." end
    local width, height = term.native().getSize()
    local service = {
        name = name,
        display = displayName or name,
        co = coroutine.create(fn),
        window = window.create(term.native(), 1, 1, width, height, false),
        spawned = true,
    }
    bgServices.list[#bgServices.list + 1] = service
    bgServices.status[name] = "Running"
    bootLog("SERVICE " .. name .. " spawned from function")
    bgServices.resume(service, table.pack())
    if service.finished then bgServices.finish(service) end
    return true
end

bgServices.stop = function(name, quiet)
    local service = bgServices.find(name)
    for timer, pendingName in pairs(bgServices.restarts) do
        if pendingName == name then bgServices.restarts[timer] = nil end
    end
    if not service then return false, "Service is not running." end
    service.stopping = true
    service.finished = true
    bgServices.remove(service)
    bgServices.status[name] = "Stopped"
    if not quiet then bootLog("SERVICE " .. name .. " stopped") end
    return true
end

bgServices.stopAll = function()
    for index = #bgServices.list, 1, -1 do
        bgServices.stop(bgServices.list[index].name, true)
    end
    bgServices.list = {}
    bgServices.restarts = {}
    bgServices.crashes = {}
    bgServices.status = {}
    bgServices.endpoints = {}
end

-- Persisted services cannot save their function, so the app that spawned them is re-run hidden
-- after sign-in. Once it spawns the service again, the hidden host is discarded.
bgServices.persistPrefix = function()
    return "persist:" .. tostring(currentUser) .. ":"
end

bgServices.launchHost = function(name, record)
    if bgServices.find(name) or bgServices.find("host:" .. name) then return end
    local path = type(record) == "table" and record.path
    if type(path) ~= "string" or not isInHomeDirectory(path) or not fs.exists(path) or fs.isDir(path) then
        bootLog("SERVICE " .. name .. " persisted app is missing; not restored")
        return
    end
    local width, height = term.native().getSize()
    local service = {
        name = "host:" .. name,
        hostFor = name,
        display = tostring(record.displayName or name),
        isHost = true,
        appPath = path,
        deadline = nativeOs.clock() + 30,
        co = coroutine.create(runHomeProgram),
        window = window.create(term.native(), 1, 1, width, height, false),
    }
    local context = {
        user = currentUser,
        homeDirectory = homeDirectory,
        passwords = profilePasswords,
        admins = profileAdmins,
        authorized = authorizedProfiles,
    }
    bgServices.list[#bgServices.list + 1] = service
    bootLog("SERVICE " .. name .. " restoring via " .. path)
    bgServices.resume(service, table.pack(path, context, homeDirectory))
    if service.finished then bgServices.finish(service) end
end

bgServices.startAutomatic = function()
    if not homeDirectory then return end
    local names = {}
    for name, entry in pairs(bgServices.load()) do
        if entry.startType == "automatic" then names[#names + 1] = name end
    end
    table.sort(names)
    local config = bgServices.load()
    for _, name in ipairs(names) do
        local ok, reason = bgServices.launch(name, config[name])
        if not ok then bootLog("SERVICE " .. name .. " did not start: " .. tostring(reason)) end
    end
    local prefix = bgServices.persistPrefix()
    local persisted = {}
    for key, value in pairs(bgServices.permissions()) do
        if key:sub(1, #prefix) == prefix and type(value) == "table" then
            persisted[#persisted + 1] = key:sub(#prefix + 1)
        end
    end
    table.sort(persisted)
    local permissions = bgServices.permissions()
    for _, name in ipairs(persisted) do
        bgServices.launchHost(name, permissions[prefix .. name])
    end
end

bgServices.pump = function(event)
    local name = event[1]
    if rawInputEvents[name] or (type(name) == "string" and (name:sub(1, 5) == "rift_"
        or name == "session_action" or name == "menu_closed")) then
        return
    end
    for _, service in ipairs({ table.unpack(bgServices.list) }) do
        if service.isHost and not service.finished and nativeOs.clock() > service.deadline then
            bootLog("SERVICE " .. tostring(service.hostFor) .. " restore timed out")
            bgServices.stop(service.name, true)
        end
    end
    if name == "timer" and bgServices.restarts[event[2]] then
        local serviceName = bgServices.restarts[event[2]]
        bgServices.restarts[event[2]] = nil
        local entry = bgServices.load()[serviceName]
        if entry and entry.startType ~= "disabled" then bgServices.launch(serviceName, entry) end
        return
    end
    for _, service in ipairs({ table.unpack(bgServices.list) }) do
        if not service.finished and (service.filter == nil or service.filter == name) then
            bgServices.resume(service, event)
            if service.finished then bgServices.finish(service) end
        end
    end
end

bgServices.permissionPath = SYSTEM_DIRECTORY .. "/system/service-permissions.json"

-- Permissions live outside the profile so apps cannot grant themselves access.
bgServices.permissions = function()
    if not fs.exists(bgServices.permissionPath) then return {} end
    local handle = fs.open(bgServices.permissionPath, "r")
    if not handle then return {} end
    local contents = handle.readAll()
    handle.close()
    local ok, data = pcall(textutils.unserializeJSON, contents)
    return ok and type(data) == "table" and data or {}
end

bgServices.remember = function(key, allowed)
    local data = bgServices.permissions()
    data[key] = allowed
    pcall(fs.makeDir, SYSTEM_DIRECTORY .. "/system")
    local handle = fs.open(bgServices.permissionPath, "w")
    if handle then
        handle.write(textutils.serializeJSON(data))
        handle.close()
    end
end

bgServices.clearUserServices = function(username)
    bgServices.stopAll()
    local serviceConfig = fs.combine(USER_ROOT, username, ".services.json")
    if fs.exists(serviceConfig) then pcall(fs.delete, serviceConfig) end

    local permissions = bgServices.permissions()
    local servicePrefix = username .. ":"
    local capabilityPrefix = servicePrefix .. "cap:"
    local persistPrefix = "persist:" .. username .. ":"
    local changed = false
    for key in pairs(permissions) do
        if key:sub(1, #persistPrefix) == persistPrefix
            or key:sub(1, #servicePrefix) == servicePrefix
                and key:sub(1, #capabilityPrefix) ~= capabilityPrefix then
            permissions[key] = nil
            changed = true
        end
    end
    if changed then
        pcall(fs.makeDir, SYSTEM_DIRECTORY .. "/system")
        local handle = fs.open(bgServices.permissionPath, "w")
        if handle then
            handle.write(textutils.serializeJSON(permissions))
            handle.close()
        end
    end
end

-- Draws a Y/A/N/D permission box over the screen and returns "once", "always", "no" or "never".
bgServices.prompt = function(lines)
    local screen = term.native()
    local deferred, answer = {}, nil
    local previousBlink = term.getCursorBlink()
    local function render()
        local width, height = screen.getSize()
        local boxWidth = math.min(width, 28)
        local boxHeight = math.min(height, #lines + 2)
        local left = math.floor((width - boxWidth) / 2) + 1
        local top = math.max(1, math.floor((height - boxHeight) / 2) + 1)
        screen.setCursorBlink(false)
        for row = 0, boxHeight - 1 do
            screen.setCursorPos(left, top + row)
            screen.setBackgroundColor(colors.gray)
            screen.setTextColor(colors.white)
            screen.write(string.rep(" ", boxWidth))
        end
        for index, text in ipairs(lines) do
            if top + index <= top + boxHeight - 1 then
                screen.setCursorPos(left + 1, top + index)
                screen.setTextColor(index == 1 and colors.yellow or colors.white)
                screen.write(text:sub(1, boxWidth - 2))
            end
        end
    end
    while answer == nil do
        render()
        local event = table.pack(unfilteredPullEventRaw())
        if event[1] == "key" then
            local code = event[2]
            if code == keys.y then answer = "once"
            elseif code == keys.a then answer = "always"
            elseif code == keys.n or code == keys.escape then answer = "no"
            elseif code == keys.d then answer = "never" end
        elseif event[1] == "terminate" then
            answer = "no"
        elseif not rawInputEvents[event[1]] and #deferred < 200 then
            deferred[#deferred + 1] = event
        end
    end
    screen.setCursorBlink(previousBlink)
    for _, event in ipairs(deferred) do
        nativeOs.queueEvent(table.unpack(event, 1, event.n))
    end
    nativeOs.queueEvent("term_resize")
    return answer
end

-- Asks the user to allow a background service. Returns true or false.
bgServices.ask = function(name, displayName, persist)
    if recoverySession then return false end
    local key = tostring(currentUser) .. ":" .. name
    local saved = bgServices.permissions()[key]
    if saved ~= nil then return saved == true end
    -- Background code has no input focus, so it can only use a stored decision.
    if bgServices.quiet or screenLocked or not sessionMenuAllowed then
        bootLog("SERVICE " .. name .. " denied: no stored permission and cannot ask")
        return false
    end
    local answer = bgServices.prompt({
        "BACKGROUND SERVICE",
        "",
        "An app wants to run",
        tostring(displayName),
        persist and "in the background, and" or "in the background.",
        persist and "restart it after reboot." or "",
        "Y Allow once   A Always",
        "N Deny         D Never",
    })
    bootLog("SERVICE permission for " .. name .. ": " .. answer)
    -- A persistent service only works after reboot with a stored decision, so "once" becomes "always".
    if persist and answer == "once" then answer = "always" end
    if answer == "always" then bgServices.remember(key, true) end
    if answer == "never" then bgServices.remember(key, false) end
    return answer == "once" or answer == "always"
end

-- Capability permissions (peripherals, notifications): stored per user, outside the profile.
riftModules.sessionGrants = {}
riftModules.check = function(capability, label, appName)
    local key = tostring(currentUser) .. ":cap:" .. capability
    local saved = bgServices.permissions()[key]
    if saved ~= nil then return saved == true end
    if riftModules.sessionGrants[key] ~= nil then return riftModules.sessionGrants[key] end
    if bgServices.quiet or screenLocked or not sessionMenuAllowed then
        bootLog("PERMISSION " .. capability .. " denied: no stored decision and cannot ask")
        return false
    end
    local answer = bgServices.prompt({
        "PERMISSION REQUEST",
        "",
        tostring(appName or "An app") .. " wants to use",
        tostring(label or capability),
        "",
        "Y Allow once   A Always",
        "N Deny         D Never",
    })
    bootLog("PERMISSION " .. capability .. " for " .. tostring(appName) .. ": " .. answer)
    if answer == "always" then bgServices.remember(key, true) end
    if answer == "never" then bgServices.remember(key, false) end
    local allowed = answer == "once" or answer == "always"
    -- "Once" lasts for the session so an app is not asked again on every call; "no" is asked again later.
    if allowed then riftModules.sessionGrants[key] = true end
    return allowed
end

riftModules.revoke = function(capability)
    local key = tostring(currentUser) .. ":cap:" .. capability
    riftModules.sessionGrants[key] = nil
    bgServices.remember(key, nil)
end

riftModules.list = function()
    local result, prefix = {}, tostring(currentUser) .. ":cap:"
    for key, value in pairs(bgServices.permissions()) do
        if key:sub(1, #prefix) == prefix then
            result[#result + 1] = { capability = key:sub(#prefix + 1), allowed = value == true }
        end
    end
    table.sort(result, function(a, b) return a.capability < b.capability end)
    return result
end

-- Per-app, in-memory cache. Failed loads and invalidated in-flight loads are not cached.
riftModules.cache = function(ttl)
    if type(ttl) ~= "number" or ttl <= 0 then error("Cache lifetime must be positive.", 2) end
    local entries, generation = {}, 0
    local accountRevision = riftModules.accountRevision or 0
    local function checkAccount()
        local current = riftModules.accountRevision or 0
        if current ~= accountRevision then
            entries, generation, accountRevision = {}, generation + 1, current
        end
    end
    return {
        get = function(key, load)
            checkAccount()
            local entry = entries[key]
            local now = os.clock()
            if entry and now >= entry.time and now - entry.time < ttl then return entry.value end
            entries[key] = nil
            local started = generation
            local value, err = load()
            checkAccount()
            if value ~= nil and generation == started then
                entries[key] = { value = value, time = os.clock() }
            end
            return value, err
        end,
        invalidate = function(key)
            generation = generation + 1
            entries[key] = nil
        end,
        clear = function()
            generation = generation + 1
            entries = {}
        end,
    }
end

riftModules.networkRequest = function(service, message, timeout)
    if not riftWifiState.isConnected() then
        return nil, "Connect the launcher to Rift Wi-Fi before contacting the server."
    end
    local loaded, wifiHttp = pcall(nativeRequire, "wifi_http")
    if not loaded or type(wifiHttp) ~= "table" then
        return nil, "The wifi_http module is not available: " .. tostring(wifiHttp)
    end
    message.riftService = service
    message.riftSession = riftWifiState.session
    local reply, reason = wifiHttp.post("rift.local", "/rift", message, { timeout = timeout or 5 })
    if not reply then return nil, reason or "No response from the Rift server." end
    if not reply.ok then return nil, "Rift HTTP error " .. tostring(reply.status) .. ": " .. tostring(reply.body) end
    local response = reply.body
    if type(response) ~= "table" or response.riftService ~= service
        or response.riftSession ~= riftWifiState.session then
        return nil, "Invalid response from the Rift server."
    end
    if response.type == "error" then return nil, response.message or "The request failed." end
    return response
end

-- Shared Rift account client: one sign-in used by every app (per profile storage).
riftModules.account = function(store, ui)
    local ACCOUNT_FILE, LEGACY_FILE = "rift/account.json", "rift-jobs/login.json"
    local state = { user = nil }
    local api = {}
    local marketFields = { deliveryAddresses = true, providerAddress = true }

    local function load()
        for _, path in ipairs({ ACCOUNT_FILE, LEGACY_FILE }) do
            local ok, data = pcall(store.read, path)
            if ok and type(data) == "table" and type(data.username) == "string" then return data end
        end
        return nil
    end
    local function save(data)
        local ok, saved = pcall(store.write, ACCOUNT_FILE, data)
        return ok and saved and true or false
    end
    local function request(message)
        return riftModules.networkRequest("rift_account_v1", message, 5)
    end
    local function authenticate(action, username, password)
        if type(username) ~= "string" or username == "" or type(password) ~= "string" or password == "" then
            return false, "Enter a username and password."
        end
        local response, err = request({ type = action, username = username, password = password })
        if not response then return false, err end
        if response.type ~= "authenticated" or type(response.username) ~= "string" then
            return false, "Unexpected response from the Rift account server."
        end
        local data = load()
        if not data or data.username:lower() ~= response.username:lower() then data = {} end
        data.username = response.username
        data.password = password
        save(data)
        state.user = response.username
        if riftModules.accountUser ~= response.username then
            riftModules.accountUser = response.username
            riftModules.accountRevision = (riftModules.accountRevision or 0) + 1
        end
        return true, response.username
    end

    api.saved = function()
        local data = load()
        return data and data.username or nil
    end
    api.current = function() return state.user end
    api.sessionUser = function() return riftModules.accountUser end
    api.login = function(username, password) return authenticate("login", username, password) end
    api.register = function(username, password) return authenticate("register", username, password) end
    api.lookup = function(identifier)
        if not state.user then return nil, "Sign in to your Rift account first." end
        local response, err = request({ type = "lookup", identifier = identifier })
        if not response then return nil, err end
        if response.type ~= "account_lookup" or type(response.username) ~= "string"
            or type(response.uuid) ~= "string" then
            return nil, "Unexpected response from the Rift account server."
        end
        return { username = response.username, uuid = response.uuid }
    end
    api.auto = function()
        local data = load()
        if not data or type(data.password) ~= "string" then return false, "No saved Rift account." end
        return authenticate("login", data.username, data.password)
    end
    api.logout = function()
        local response, err = request({ type = "logout" })
        local data = load()
        if data then
            data.password = nil
            save(data)
        end
        state.user = nil
        riftModules.accountUser = nil
        riftModules.accountRevision = (riftModules.accountRevision or 0) + 1
        if not response then return false, err end
        return true
    end
    -- Launcher-drawn account page shared by every app. Returns the username, or nil if cancelled.
    api.signIn = function(options)
        options = type(options) == "table" and options or {}
        options.app = options.app or riftModules.appName()
        if state.user then return state.user end
        local ok, result = api.auto()
        if ok then return result end
        local saved = api.saved()
        local status = saved and result ~= "No saved Rift account." and tostring(result) or nil
        local theme = getThemeInfo()
        local accent = term.isColor() and theme.accent or colors.gray
        local function page(title, hint)
            local screen = term.current()
            local width, height = screen.getSize()
            screen.setBackgroundColor(colors.black)
            screen.clear()
            screen.setCursorPos(1, 1)
            screen.setBackgroundColor(accent)
            screen.setTextColor(colors.white)
            screen.write(string.rep(" ", width))
            screen.setCursorPos(2, 1)
            screen.write("RIFT ACCOUNT" .. (options.app and ("  /  " .. tostring(options.app):upper()) or ""))
            screen.setBackgroundColor(colors.black)
            screen.setCursorPos(2, 3)
            screen.setTextColor(colors.white)
            screen.write(title)
            if hint then
                screen.setCursorPos(2, 4)
                screen.setTextColor(colors.lightGray)
                screen.write(hint:sub(1, width - 2))
            end
            if status then
                screen.setCursorPos(2, height)
                screen.setTextColor(colors.yellow)
                screen.write(status:sub(1, width - 2))
            end
            screen.setTextColor(colors.white)
        end
        local function field(label, hidden, default)
            page(label, "Enter to confirm, leave blank to go back")
            local _, height = term.getSize()
            local screen = term.current()
            screen.setCursorPos(2, 6)
            screen.setTextColor(accent)
            screen.write("> ")
            screen.setTextColor(colors.white)
            local value = read(hidden and "*" or nil, nil, nil, default)
            if value == nil or value == "" then return nil end
            return value
        end
        local function choose()
            local labels = { "Sign in", "Create account", "Cancel" }
            local selected = 1
            while true do
                page("Sign in with your Rift account", options.reason)
                local screen = term.current()
                for index, label in ipairs(labels) do
                    screen.setCursorPos(3, 5 + index)
                    screen.setBackgroundColor(index == selected and accent or colors.black)
                    screen.setTextColor(colors.white)
                    screen.write(" " .. label .. " ")
                end
                screen.setBackgroundColor(colors.black)
                local event, a, b, c = os.pullEvent()
                if event == "key" then
                    if a == keys.up and selected > 1 then selected = selected - 1
                    elseif a == keys.down and selected < #labels then selected = selected + 1
                    elseif a == keys.enter then return selected
                    elseif a == keys.escape then return 3 end
                elseif event == "mouse_click" then
                    local index = c - 5
                    if index >= 1 and index <= #labels and b >= 3 then return index end
                end
            end
        end
        while true do
            local choice = choose()
            if choice == 3 then
                os.queueEvent("term_resize")
                return nil
            end
            status = nil
            local username = field(choice == 1 and "Username or UUID" or "Username", false, saved)
            local password = username and field("Password", true)
            local confirmed = password
            if password and choice == 2 then
                confirmed = field("Confirm password", true)
                if confirmed ~= password then
                    status = "The passwords do not match."
                    password = nil
                end
            end
            if username and password and confirmed then
                local success, message = authenticate(choice == 2 and "register" or "login", username, password)
                if success then
                    os.queueEvent("term_resize")
                    return message
                end
                status = tostring(message)
            end
        end
    end
    api.get = function(key, subkey, ...)
        local default = ...
        if marketFields[key] and select("#", ...) == 0 then
            default, subkey, key = subkey, key, "market"
        end
        if not state.user then return nil, "Sign in to your Rift account first." end
        local response, err = request({ type = "get_data", key = key, subkey = subkey })
        if not response then return nil, err end
        if response.type ~= "account_data" then return nil, "Unexpected response from the Rift account server." end
        if response.found then return response.value end
        if key == "market" and marketFields[subkey] then
            local data = load()
            if data and data.username:lower() == state.user:lower() and data[subkey] ~= nil then
                local saved, saveError = request({ type = "set_data", key = key, subkey = subkey, value = data[subkey] })
                if not saved then return nil, saveError end
                if saved.type ~= "account_data_saved" then
                    return nil, "Unexpected response from the Rift account server."
                end
                local value = data[subkey]
                data[subkey] = nil
                if not save(data) then return nil, "Could not update local Rift account data." end
                return value
            end
        end
        return default
    end
    api.set = function(key, subkey, ...)
        local value = ...
        if marketFields[key] and select("#", ...) == 0 then
            value, subkey, key = subkey, key, "market"
        end
        if not state.user then return false, "Sign in to your Rift account first." end
        local response, err = request({ type = "set_data", key = key, subkey = subkey, value = value })
        if not response then return false, err end
        if response.type ~= "account_data_saved" then return false, "Unexpected response from the Rift account server." end
        if key == "market" and marketFields[subkey] then
            local data = load()
            if data and data.username:lower() == state.user:lower() and data[subkey] ~= nil then
                data[subkey] = nil
                if not save(data) then return false, "Could not update local Rift account data." end
            end
        end
        return true
    end
    return api
end

riftModules.appName = function()
    local path = bgServices.currentApp
    if type(path) ~= "string" then return "An app" end
    return (fs.getName(path):gsub("%.lua$", ""))
end

-- Peripherals are blocked until the user allows each type; modems always pass.
riftModules.peripheral = function()
    local real = peripheral
    local filtered = {}
    for name, value in pairs(real) do filtered[name] = value end
    local function typeOf(name)
        if type(name) ~= "string" then return nil end
        return (real.getType(name))
    end
    local function allowed(kind)
        if kind == "modem" then return true end
        return riftModules.check("peripheral:" .. kind, "your " .. kind, riftModules.appName())
    end
    filtered.wrap = function(name)
        local kind = typeOf(name)
        if not kind or not allowed(kind) then return nil end
        return real.wrap(name)
    end
    filtered.find = function(kind, filter)
        if type(kind) ~= "string" or not allowed(kind) then return nil end
        return real.find(kind, filter)
    end
    filtered.call = function(name, ...)
        local kind = typeOf(name)
        if kind and not allowed(kind) then
            error("Access to the " .. kind .. " peripheral was denied.", 2)
        end
        return real.call(name, ...)
    end
    return filtered
end

-- Themed dialogs drawn on the app's current terminal.
riftModules.ui = function()
    local ui = {}
    local function accent()
        local theme = getThemeInfo()
        return theme.accent or colors.blue
    end
    local function wrapText(text, width)
        local lines = {}
        for paragraph in (tostring(text) .. "\n"):gmatch("(.-)\n") do
            local line = ""
            for word in paragraph:gmatch("%S+") do
                if #line + #word + 1 > width and #line > 0 then
                    lines[#lines + 1] = line
                    line = word
                else
                    line = (#line > 0 and line .. " " or "") .. word
                end
            end
            lines[#lines + 1] = line
        end
        return lines
    end
    local function box(title, lines, footer, selected)
        local screen = term.current()
        local width, height = screen.getSize()
        local boxWidth = math.min(width, 34)
        local body = {}
        for _, line in ipairs(lines) do
            for _, part in ipairs(wrapText(line, boxWidth - 2)) do body[#body + 1] = part end
        end
        local boxHeight = math.min(height, #body + 4)
        local left = math.floor((width - boxWidth) / 2) + 1
        local top = math.max(1, math.floor((height - boxHeight) / 2) + 1)
        for row = 0, boxHeight - 1 do
            screen.setCursorPos(left, top + row)
            screen.setBackgroundColor(row == 0 and accent() or colors.gray)
            screen.setTextColor(colors.white)
            screen.write(string.rep(" ", boxWidth))
        end
        screen.setCursorPos(left + 1, top)
        screen.setBackgroundColor(accent())
        screen.write(tostring(title or ""):sub(1, boxWidth - 2))
        screen.setBackgroundColor(colors.gray)
        for index, line in ipairs(body) do
            if index + 1 <= boxHeight - 2 then
                screen.setCursorPos(left + 1, top + index)
                screen.setBackgroundColor(selected == index and accent() or colors.gray)
                screen.write(line:sub(1, boxWidth - 2))
            end
        end
        screen.setBackgroundColor(colors.gray)
        screen.setTextColor(colors.lightGray)
        screen.setCursorPos(left + 1, top + boxHeight - 1)
        screen.write((footer or ""):sub(1, boxWidth - 2))
        return { left = left, top = top, width = boxWidth, height = boxHeight, count = #body }
    end
    local function finish()
        os.queueEvent("term_resize")
    end

    ui.notice = function(message, title)
        box(title or "Notice", { tostring(message) }, "Press any key")
        while true do
            local event = os.pullEvent()
            if event == "key" or event == "mouse_click" then break end
        end
        finish()
    end

    ui.confirm = function(message, title)
        box(title or "Confirm", { tostring(message) }, "Y Yes   N No")
        local answer
        while answer == nil do
            local event, code = os.pullEvent()
            if event == "key" then
                if code == keys.y or code == keys.enter then answer = true
                elseif code == keys.n or code == keys.escape then answer = false end
            end
        end
        finish()
        return answer
    end

    ui.menu = function(title, items)
        if type(items) ~= "table" or #items == 0 then return nil end
        local selected = 1
        while true do
            local labels = {}
            for index, item in ipairs(items) do labels[index] = tostring(item) end
            local area = box(title or "Choose", labels, "Up/Down Enter Esc", selected)
            local event, a, b, c = os.pullEvent()
            if event == "key" then
                if a == keys.up and selected > 1 then selected = selected - 1
                elseif a == keys.down and selected < #items then selected = selected + 1
                elseif a == keys.enter then finish() return selected
                elseif a == keys.escape then finish() return nil end
            elseif event == "mouse_click" then
                local index = c - area.top
                if b >= area.left and b < area.left + area.width and index >= 1 and items[index] then
                    finish()
                    return index
                end
            end
        end
    end

    ui.input = function(prompt, options)
        options = type(options) == "table" and options or {}
        local area = box(options.title or "Input", { tostring(prompt), "" }, "Enter to confirm")
        local screen = term.current()
        screen.setCursorPos(area.left + 1, area.top + area.height - 2)
        screen.setBackgroundColor(colors.black)
        screen.setTextColor(colors.white)
        local value = read(options.hidden and "*" or nil, nil, nil, options.default)
        finish()
        return value
    end

    ui.theme = function()
        return getThemeInfo()
    end
    return ui
end

bgServices.endpoints = {}

bgServices.api = {
    -- persistInit("name", function() ... end): declare the persistent endpoint at the top of the app.
    -- It only registers the function. It starts nothing in a normal run (spawn does that). After a
    -- reboot the launcher runs the app hidden; when the run reaches this call the launcher starts the
    -- registered function as the service and discards the hidden run, so the rest never executes.
    persistInit = function(name, fn, options)
        if recoverySession then return false, "Background services are disabled in recovery mode." end
        if type(name) ~= "string" or not name:match("^[%w_.-]+$") or #name > 32 then
            error("Service names use letters, digits, _ . - and at most 32 characters.", 2)
        end
        if type(fn) ~= "function" then error("Service body must be a function.", 2) end
        if not currentUser then return false, "Nobody is signed in." end
        local displayName = type(options) == "table" and options.displayName and tostring(options.displayName):sub(1, 40)
        local appPath = bgServices.currentApp
        if not appPath then return false, "persistInit must be called from an app in the profile." end
        bgServices.endpoints[name] = { fn = fn, displayName = displayName or name, path = appPath }
        local host = bgServices.hosting
        if host and host.hostFor == name then
            if bgServices.permissions()[tostring(currentUser) .. ":" .. name] == true then
                bgServices.spawn(name, fn, displayName)
            end
            host.stopping = true
            host.finished = true
            bgServices.remove(host)
            -- The host is discarded here, so nothing after this call runs after a reboot.
            while true do coroutine.yield("rift_service_host_done") end
        end
        return true
    end,
    -- spawn("name" [, function() ... end] [, options]): the app registers and starts the service.
    -- With a persistInit endpoint for this name the service is also restored after every reboot.
    spawn = function(name, fn, options)
        if recoverySession then return false, "Background services are disabled in recovery mode." end
        if type(name) ~= "string" or not name:match("^[%w_.-]+$") or #name > 32 then
            error("Service names use letters, digits, _ . - and at most 32 characters.", 2)
        end
        if type(fn) ~= "function" then
            if options == nil then options = fn end
            fn = nil
        end
        local endpoint = bgServices.endpoints[name]
        fn = fn or (endpoint and endpoint.fn)
        if not fn then error("Service body must be a function, or declare it with persistInit first.", 2) end
        if not currentUser then return false, "Nobody is signed in." end
        if bgServices.find(name) then return false, "Service is already running." end
        local displayName = type(options) == "table" and options.displayName and tostring(options.displayName):sub(1, 40)
            or (endpoint and endpoint.displayName)
        local persist = endpoint ~= nil
        if not bgServices.ask(name, displayName or name, persist) then return false, "Permission denied." end
        local ok, reason = bgServices.spawn(name, fn, displayName)
        if ok and persist then
            bgServices.remember(bgServices.persistPrefix() .. name,
                { path = endpoint.path, displayName = displayName or name })
        end
        return ok, reason
    end,
    -- forget("name"): stops a persistent service from coming back after reboot.
    forget = function(name)
        if type(name) ~= "string" then error("Service name must be a string.", 2) end
        bgServices.remember(bgServices.persistPrefix() .. name, nil)
        return true
    end,
    -- install("name", "/apps/sync.lua", { displayName, description, startType, recovery })
    install = function(name, path, options)
        if recoverySession then return false, "Background services are disabled in recovery mode." end
        options = type(options) == "table" and options or {}
        if type(name) ~= "string" or not name:match("^[%w_.-]+$") or #name > 32 then
            error("Service names use letters, digits, _ . - and at most 32 characters.", 2)
        end
        if type(path) ~= "string" then error("Service path must be a string.", 2) end
        local segments = {}
        for segment in path:gmatch("[^/]+") do
            if segment == ".." then error("Service path cannot leave the profile.", 2) end
            if segment ~= "." then segments[#segments + 1] = segment end
        end
        local cleanPath = table.concat(segments, "/")
        if not homeDirectory then return false, "Nobody is signed in." end
        local physical = fs.combine(homeDirectory, cleanPath)
        if not fs.exists(physical) or fs.isDir(physical) then return false, "Program not found." end
        local startType = options.startType or "manual"
        if not START_TYPES[startType] then error("startType must be automatic, manual or disabled.", 2) end
        local recovery = options.recovery == "restart" and "restart" or "none"
        local config = bgServices.load()
        config[name] = {
            path = cleanPath,
            displayName = tostring(options.displayName or name):sub(1, 40),
            description = tostring(options.description or ""):sub(1, 200),
            startType = startType,
            recovery = recovery,
        }
        return bgServices.save(config)
    end,
    uninstall = function(name)
        bgServices.stop(name)
        local config = bgServices.load()
        if not config[name] then return false, "No such service." end
        config[name] = nil
        bgServices.status[name] = nil
        bgServices.crashes[name] = nil
        return bgServices.save(config)
    end,
    start = function(name)
        if recoverySession then return false, "Background services are disabled in recovery mode." end
        local entry = bgServices.load()[name]
        if not entry then return false, "No such service." end
        if entry.startType == "disabled" then return false, "Service is disabled." end
        bgServices.crashes[name] = 0
        return bgServices.launch(name, entry)
    end,
    stop = function(name) return bgServices.stop(name) end,
    restart = function(name)
        bgServices.stop(name)
        return bgServices.api.start(name)
    end,
    setStartType = function(name, startType)
        if not START_TYPES[startType] then error("startType must be automatic, manual or disabled.", 2) end
        local config = bgServices.load()
        if not config[name] then return false, "No such service." end
        config[name].startType = startType
        if startType == "disabled" then bgServices.stop(name) end
        return bgServices.save(config)
    end,
    -- Returns "Running", "Stopped" or "Failed: reason".
    status = function(name)
        if recoverySession then return nil end
        if bgServices.find(name) then return "Running" end
        if not bgServices.load()[name] and not bgServices.status[name] then return nil end
        return bgServices.status[name] or "Stopped"
    end,
    list = function()
        if recoverySession then return {} end
        local result = {}
        for name, entry in pairs(bgServices.load()) do
            result[#result + 1] = {
                name = name,
                displayName = entry.displayName or name,
                description = entry.description or "",
                path = entry.path,
                startType = entry.startType or "manual",
                recovery = entry.recovery or "none",
                status = bgServices.find(name) and "Running" or (bgServices.status[name] or "Stopped"),
            }
        end
        table.sort(result, function(a, b) return a.name < b.name end)
        return result
    end,
}
riftApi.service = bgServices.api

local inputEvents = {
    key = true, key_up = true, char = true, paste = true, terminate = true,
    mouse_click = true, mouse_up = true, mouse_drag = true, mouse_scroll = true,
}

lockScreen = function()
    local expected = currentUser and profilePasswords[currentUser]
    if not expected or expected == "" or screenLocked then return false end
    screenLocked = true
    bootLog("LOCK screen engaged for " .. tostring(currentUser))
    local screen = term.native()
    local accent = screen.isColor() and colors.cyan or colors.white
    local previousBlink = term.getCursorBlink()
    local typed, status, deferred = "", "", {}

    local function render()
        local width, height = screen.getSize()
        screen.setBackgroundColor(colors.black)
        screen.clear()
        local function center(row, text, color)
            text = tostring(text):sub(1, width)
            screen.setCursorPos(math.max(1, math.floor((width - #text) / 2) + 1), row)
            screen.setTextColor(color)
            screen.write(text)
        end
        local row = math.max(1, math.floor(height / 2) - 2)
        center(row, "LOCKED", accent)
        center(row + 1, currentUser, colors.lightGray)
        local field = "Password: " .. string.rep("*", math.min(#typed, 24))
        center(row + 3, field, colors.white)
        center(row + 5, status, colors.red)
        screen.setCursorPos(math.max(1, math.floor((width - #field) / 2) + 1) + #field, row + 3)
        screen.setCursorBlink(true)
    end

    while screenLocked do
        render()
        local event = table.pack(unfilteredPullEventRaw())
        local name = event[1]
        bgServices.pump(event)
        if name == "char" or name == "paste" then
            typed = typed .. tostring(event[2])
            status = ""
        elseif name == "key" then
            if event[2] == keys.backspace then
                typed = typed:sub(1, -2)
            elseif event[2] == keys.enter or event[2] == keys.numPadEnter then
                if typed == expected then
                    screenLocked = false
                    bootLog("LOCK unlocked by " .. tostring(currentUser))
                else
                    bootLog("LOCK wrong password for " .. tostring(currentUser))
                    status = "Incorrect password."
                    typed = ""
                end
            end
        elseif not inputEvents[name] and name ~= "terminate" and #deferred < 200 then
            deferred[#deferred + 1] = event
        end
    end

    screen.setCursorBlink(previousBlink)
    lastActivity = nativeOs.clock()
    for _, event in ipairs(deferred) do
        nativeOs.queueEvent(table.unpack(event, 1, event.n))
    end
    nativeOs.queueEvent("term_resize")
    return true
end

showSessionMenu = function(inProgram)
    local level = "main"
    local options
    -- Services appear while Alt is held; see the event loop below.
    local showServices = altState.left or altState.right
    local function buildOptions()
        options = {}
        if level == "main" then
            for _, task in ipairs(tasks) do
                local label = task.name .. (task == foregroundTask and " (current)" or "")
                options[#options + 1] = { label, "task", task = task }
            end
            options[#options + 1] = { "Session  >", "session_menu" }
            if showServices and not recoverySession then
                options[#options + 1] = { "Services  >", "services_menu" }
            end
            options[#options + 1] = { "Exit Menu", "exit" }
        elseif level == "services" then
            local list = bgServices.api.list()
            local running = {}
            for _, service in ipairs(list) do running[service.name] = true end
            for _, service in ipairs(bgServices.list) do
                if not running[service.name] and not service.isHost then
                    list[#list + 1] = { name = service.name, displayName = service.display, status = "Running" }
                end
            end
            for _, service in ipairs(list) do
                local mark = service.status == "Running" and "[on] " or "[off] "
                options[#options + 1] = { mark .. service.displayName, "service", service = service }
            end
            if #list == 0 then options[#options + 1] = { "(no services)", "none" } end
            options[#options + 1] = { "< Back", "back" }
        else
            if not recoverySession then
                options[#options + 1] = {
                    riftWifiState.isConnected() and "Wi-Fi: Disconnect" or "Wi-Fi: Connect",
                    "wifi_toggle",
                }
            end
            options[#options + 1] = { "Lock", "lock" }
            options[#options + 1] = { "Switch User", "switch_user" }
            options[#options + 1] = { "Logout", "logout" }
            options[#options + 1] = { "Reboot", "reboot" }
            options[#options + 1] = { "Shutdown", "shutdown" }
            options[#options + 1] = { "< Back", "back" }
        end
    end
    buildOptions()

    local width, height = term.getSize()
    local boxWidth = math.min(width, 30)
    local boxHeight = math.min(height, math.max(#tasks, #bgServices.list, 6) + 6)
    local left = math.floor((width - boxWidth) / 2) + 1
    local top = math.max(1, math.floor((height - boxHeight) / 2) + 1)
    local previousBackground, previousText = term.getBackgroundColor(), term.getTextColor()
    local previousX, previousY = term.getCursorPos()
    local previousBlink = term.getCursorBlink()
    term.setCursorBlink(false)

    local highlighted = 1
    local scrollTop = 0
    local deferred = {}
    local choice

    local function render()
        local visibleRows = boxHeight - 1
        if highlighted <= scrollTop then scrollTop = highlighted - 1 end
        if highlighted > scrollTop + visibleRows then scrollTop = highlighted - visibleRows end
        scrollTop = math.max(0, math.min(scrollTop, math.max(0, #options - visibleRows)))
        for row = 0, boxHeight - 1 do
            term.setCursorPos(left, top + row)
            term.setBackgroundColor(colors.gray)
            term.setTextColor(colors.white)
            term.write(string.rep(" ", boxWidth))
        end
        local title = level == "main" and "RIFT LAUNCHER" or (level == "services" and "SERVICES" or "SESSION")
        term.setCursorPos(left + math.floor((boxWidth - #title) / 2), top)
        term.write(title)
        for row = 1, visibleRows do
            local index = scrollTop + row
            local option = options[index]
            if not option then break end
            term.setCursorPos(left, top + row)
            if index == highlighted then
                term.setBackgroundColor(colors.white)
                term.setTextColor(colors.black)
            else
                term.setBackgroundColor(colors.gray)
                term.setTextColor(colors.white)
            end
            local labelWidth = option.task and boxWidth - 3 or boxWidth
            term.write((" " .. option[1] .. string.rep(" ", boxWidth)):sub(1, labelWidth))
            if option.task then
                term.setBackgroundColor(colors.red)
                term.setTextColor(colors.white)
                term.write(" X ")
            end
        end
        term.setBackgroundColor(colors.gray)
        term.setTextColor(colors.lightGray)
        if scrollTop > 0 then
            term.setCursorPos(left + boxWidth - 1, top)
            term.write("^")
        end
        if scrollTop + visibleRows < #options then
            term.setCursorPos(left + boxWidth - 1, top + boxHeight - 1)
            term.write("v")
        end
    end

    -- Closes a task from the list. Closing the current app ends the menu so the driver can drop it.
    local function closeTask(option)
        bootLog("TASK close " .. tostring(option.task and option.task.name))
        if option.task == foregroundTask then
            choice = "close_app"
            return
        end
        removeTask(option.task)
        buildOptions()
        highlighted = math.min(highlighted, #options)
    end

    local function chooseOption(option)
        if option[2] == "task" then
            if option.task == foregroundTask then
                choice = "exit"
            else
                pendingSwitchTask = option.task.id
                choice = "switch_task"
            end
        elseif option[2] == "session_menu" then
            level = "session"
            buildOptions()
            highlighted = 1
        elseif option[2] == "services_menu" then
            level = "services"
            buildOptions()
            highlighted = 1
        elseif option[2] == "service" then
            -- Selecting a service toggles it: running services stop, stopped installed ones start.
            local service = option.service
            if service.status == "Running" then
                bgServices.stop(service.name)
            elseif service.path then
                bgServices.api.start(service.name)
            end
            local keep = highlighted
            buildOptions()
            highlighted = math.min(keep, #options)
        elseif option[2] == "wifi_toggle" then
            riftWifiState.toggle()
            local keep = highlighted
            buildOptions()
            highlighted = math.min(keep, #options)
        elseif option[2] == "none" then
            return
        elseif option[2] == "back" then
            level = "main"
            buildOptions()
            highlighted = 1
        else
            choice = option[2]
        end
    end

    while not choice do
        render()
        local event = table.pack(unfilteredPullEventRaw())
        local name = event[1]
        -- Holding Alt reveals Services; once inside the submenu it stays until you go back.
        local altHeld = altState.left or altState.right
        if altHeld ~= showServices then
            showServices = altHeld
            if level == "main" then
                buildOptions()
                highlighted = math.min(highlighted, #options)
            end
        end
        if name == "key" then
            if event[2] == keys.up then
                highlighted = highlighted == 1 and #options or highlighted - 1
            elseif event[2] == keys.down then
                highlighted = highlighted == #options and 1 or highlighted + 1
            elseif event[2] == keys.enter or event[2] == keys.numPadEnter then
                chooseOption(options[highlighted])
            elseif (event[2] == keys.delete or event[2] == keys.x) and options[highlighted].task then
                closeTask(options[highlighted])
            elseif event[2] == keys.escape then
                if level == "main" then
                    choice = "exit"
                else
                    level = "main"
                    buildOptions()
                    highlighted = 1
                end
            end
        elseif name == "mouse_click" then
            -- Events from the driver or pump are absolute; events inside the app chain were already shifted.
            local rowOffset = (statusBarActive and not inAppChain) and 1 or 0
            local option = options[event[4] - rowOffset - top + scrollTop]
            if option and event[4] - rowOffset > top and event[3] >= left and event[3] < left + boxWidth then
                if option.task and event[3] >= left + boxWidth - 3 then
                    closeTask(option)
                else
                    chooseOption(option)
                end
            end
        elseif name == "mouse_scroll" then
            highlighted = math.max(1, math.min(#options, highlighted + event[2]))
        elseif not inputEvents[name] then
            deferred[#deferred + 1] = event
        end
    end

    term.setBackgroundColor(previousBackground)
    term.setTextColor(previousText)
    term.setCursorPos(previousX, previousY)
    term.setCursorBlink(previousBlink)
    for _, event in ipairs(deferred) do
        nativeOs.queueEvent(table.unpack(event, 1, event.n))
    end

    if choice == "lock" then
        nativeOs.queueEvent("rift_lock")
        choice = "exit"
    end
    bootLog("SESSION menu choice: " .. tostring(choice))
    if choice == "shutdown" then
        nativeOs.shutdown()
    elseif choice == "reboot" then
        nativeOs.reboot()
    end
    if choice == "exit" then nativeOs.queueEvent("term_resize") end
    return choice
end

local function launchSelected()
    local app = apps[selected]
    if not app then
        message = "Select an available program first."
        return
    end
    local profileContext = {
        user = currentUser,
        homeDirectory = homeDirectory,
        passwords = profilePasswords,
        admins = profileAdmins,
        authorized = authorizedProfiles,
    }
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    local previousDirectory = shell.dir()
    shell.setDir(homeDirectory)
    local ok, result
    local profileProgramError
    local programErrors = {}
    local restorePrintError = capturePrintError(function(text)
        programErrors[#programErrors + 1] = text
    end)
    local function protectedRun(fn, ...)
        nextTaskName = app.name
        bgServices.nextPath = app.path
        bootLog("APP start " .. tostring(app.name) .. " (" .. tostring(app.path) .. ") user=" .. tostring(currentUser))
        local results = table.pack(pcall(runClosable, fn, ...))
        if not results[1] then
            bootLog("APP crash " .. tostring(app.name) .. ": " .. tostring(results[2]))
            error(results[2], 0)
        end
        bootLog("APP end " .. tostring(app.name) .. " ok=" .. tostring(results[2]) .. " result=" .. tostring(results[3]))
        return table.unpack(results, 2, results.n)
    end
    if app.path == RECOVERY_PROFILE_INSPECTOR_PATH then
        ok, result = protectedRun(showRecoveryProfileInspector)
    elseif isInHomeDirectory(app.path) then
        ok, result = protectedRun(runHomeProgram, app.path, profileContext, profileContext.homeDirectory)
    elseif app.path:gsub("^/+", "") == SYSTEM_FILE_BROWSER_PATH:gsub("^/+", "") then
        local function runProfileProgram(path, ...)
            local normalizedPath = type(path) == "string" and path:gsub("^/+", ""):gsub("/+$", "")
            local normalizedHome = profileContext.homeDirectory:gsub("^/+", ""):gsub("/+$", "")
            if not normalizedPath or (normalizedPath ~= normalizedHome
                and normalizedPath:sub(1, #normalizedHome + 1) ~= normalizedHome .. "/") then
                error("Only programs in the active profile home can be run here.", 0)
            end
            local runtimeError
            local restoreRuntimePrint = capturePrintError(function(text)
                runtimeError = text
            end)
            local ran, result = runClosable(runHomeProgram, path, profileContext, ...)
            restoreRuntimePrint()
            if not ran then
                profileProgramError = tostring(result)
                error(result, 0)
            end
            if result == false and runtimeError then
                profileProgramError = runtimeError
                return false, runtimeError
            end
            return result
        end
        local function listLaunchProfiles()
            return listOtherProfiles(profileContext.user)
        end
        local function authorizeLaunchProfile(username)
            return authorizeProfileAccess(username, profileContext)
        end
        ok, result = protectedRun(nativeOs.run, createSystemEnvironment(), app.path, profileContext.homeDirectory,
            runProfileProgram, listLaunchProfiles, authorizeLaunchProfile, recoverySession)
    elseif app.path:gsub("^/+", "") == SETTINGS_PROGRAM_PATH:gsub("^/+", "") then
        local environment = createSystemEnvironment()
        environment.profileHomeDirectory = homeDirectory
        ok, result = protectedRun(nativeOs.run, environment, app.path, homeDirectory, currentUser, getThemeInfo())
    else
        ok, result = protectedRun(nativeOs.run, createSystemEnvironment(), app.path, homeDirectory)
    end
    restorePrintError()
    shell.setDir(previousDirectory)
    term.clear()
    term.setCursorPos(1, 1)
    if not ok then
        bootLog("APP error " .. tostring(app.name) .. ": " .. tostring(result))
        printError("Program error: " .. tostring(result))
    elseif profileProgramError and #programErrors == 0 then
        bootLog("APP profile error " .. tostring(app.name) .. ": " .. profileProgramError)
        printError("Profile program error: " .. profileProgramError)
    elseif result == false and #programErrors == 0 then
        bootLog("APP " .. tostring(app.name) .. " reported failure")
        printError("The program reported that it did not complete successfully.")
    end
    for _, programError in ipairs(programErrors) do
        bootLog("APP printed error " .. tostring(app.name) .. ": " .. tostring(programError))
        printError("Program error: " .. programError)
    end
    local programFailed = not ok or result == false or profileProgramError ~= nil or #programErrors > 0
    if programFailed then waitForReturn(true) end
    if autoLaunchSession then
        autoLaunchSession = false
        currentUser = nil
        homeDirectory = nil
        authorizedProfiles = {}
        bgServices.stopAll()
        chooseUser(true)
        selected = 1
        firstVisible = 1
        refreshApps()
        bgServices.startAutomatic()
        if not ok then
            message = "Signed out after " .. app.name .. " exited with an error: " .. tostring(result)
        elseif result == false then
            message = "Signed out after " .. app.name .. " did not complete successfully."
        else
            message = ""
        end
        return
    end
    if not programFailed then waitForReturn(false) end
    message = ""
    if app.path:gsub("^/+", "") == SETTINGS_PROGRAM_PATH:gsub("^/+", "") then
        loadSettings()
    end
    refreshApps()
end

local function openSystemSettings()
    if not fs.exists(SETTINGS_PROGRAM_PATH) then
        message = "System Settings is not installed. Refresh system apps and try again."
        return
    end

    local previousDirectory = shell.dir()
    shell.setDir(homeDirectory)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    local environment = createSystemEnvironment()
    environment.profileHomeDirectory = homeDirectory
    nextTaskName = "Settings"
    local ok, result = runClosable(nativeOs.run, environment, SETTINGS_PROGRAM_PATH,
        homeDirectory, currentUser, getThemeInfo())
    shell.setDir(previousDirectory)
    loadSettings()
    local reloadedPasswords = loadProfilePasswords()
    if reloadedPasswords then profilePasswords = reloadedPasswords end
    refreshApps()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    if not ok then
        message = "System Settings error: " .. tostring(result)
    elseif result == false then
        message = "System Settings did not complete successfully."
    end
end

local function killAllTasks()
    bgServices.stopAll()
    for index = #tasks, 1, -1 do table.remove(tasks, index) end
end

local function applySessionAction(action)
    bootLog("SESSION action " .. tostring(action) .. " user=" .. tostring(currentUser))
    if action == "switch_task" then
        local task = pendingSwitchTask and findTask(pendingSwitchTask)
        pendingSwitchTask = nil
        if task and not task.finished then
            local ok, result = runForeground(task, term.current())
            if ok == false then message = "Program error: " .. tostring(result) end
        end
    elseif action == "switch_user" then
        if chooseUser() then
            recoverySession = false
            killAllTasks()
            selected = 1
            firstVisible = 1
            refreshApps()
            bgServices.startAutomatic()
            message = ""
        end
    elseif action == "logout" then
        killAllTasks()
        recoverySession = false
        currentUser = nil
        homeDirectory = nil
        authorizedProfiles = {}
        chooseUser(true)
        selected = 1
        firstVisible = 1
        refreshApps()
        bgServices.startAutomatic()
        message = ""
    end
end

