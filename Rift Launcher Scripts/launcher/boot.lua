local bootFlow = {}

bootFlow.handleRecovery = function()
    bootLog("---- BOOT launcher " .. tostring(fs.exists(LAUNCHER_PATH) and fs.getSize(LAUNCHER_PATH))
        .. " bytes; free=" .. tostring(fs.getFreeSpace("/")) .. "; http=" .. tostring(http ~= nil)
        .. "; pending=" .. tostring(fs.exists(PENDING_BOOT_PATH)) .. "; good=" .. tostring(fs.exists(GOOD_LAUNCHER_PATH))
        .. "; bad=" .. tostring(fs.exists(BAD_LAUNCHER_PATH)))
    local recoveryRequested = bootRecoveryRequested()
    if recoveryRequested then bootLog("Recovery menu opened (R held)") end
    if recoveryRequested then
        local choice = recoveryMenu()
        skipLauncherUpdate = choice == "continue" or choice == "recovery"
        recoveryLoginRequested = choice == "recovery"
    end
    startBootPhase()
end

bootFlow.loadSettings = function()
    local migrateLegacySettings = not fs.exists(SETTINGS_PATH) and fs.exists(LEGACY_SETTINGS_PATH)
    local keyReady, keyError = ensureEncryptionKey()
    if not keyReady then error(keyError, 0) end
    loadSettings()
    if settingsProtectionError then error(settingsProtectionError, 0) end
    applyTheme()
    local _, startupError = ensureStartupProgram()
    if migrateLegacySettings or settingsNeedEncryption then
        if not saveSettings() then
            error("Could not encrypt existing launcher settings: " .. message, 0)
        end
        if migrateLegacySettings then fs.delete(LEGACY_SETTINGS_PATH) end
    end
    return startupError
end

bootFlow.prepareLauncherUpdate = function()
    local downloaderReady, downloaderError = installDownloader()
    bootLog("Downloader ready=" .. tostring(downloaderReady) .. (downloaderError and (" error=" .. tostring(downloaderError)) or ""))
    if fs.exists(LEGACY_CLOUD_PATH) then pcall(fs.delete, LEGACY_CLOUD_PATH) end
    startBootPhase()
    autoUpdateLauncher()

    startBootPhase()
    return downloaderReady, downloaderError
end

bootFlow.signIn = function()
    if recoveryLoginRequested then
        local passwords, passwordError = loadProfilePasswords()
        if not passwords then error(passwordError, 0) end
        profilePasswords = passwords
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.cyan)
        print("RECOVERY ACCOUNT")
        term.setTextColor(colors.white)
        local existingPassword = passwords.default
        local authenticated
        if existingPassword == nil then
            print("Set a password for the recovery account.")
            write("New password: ")
            local newPassword = readPassword()
            if newPassword == "" then
                message = "Recovery password cannot be empty."
            else
                write("Confirm password: ")
                if readPassword() ~= newPassword then
                    message = "Recovery passwords did not match."
                else
                    passwords.default = newPassword
                    local saved, saveError = saveProfilePasswords(passwords)
                    if saved then
                        profilePasswords = passwords
                        authenticated = true
                    else
                        passwords.default = nil
                        message = "Could not save recovery password: " .. tostring(saveError)
                    end
                end
            end
        elseif existingPassword ~= "" then
            write("Password: ")
            authenticated = readPassword() == existingPassword
            if not authenticated then message = "Recovery authentication failed. Sign in with a user account." end
        else
            message = "The recovery password is invalid. Sign in with a user account."
        end
        if authenticated then
            local admins, adminError = loadProfileAdmins()
            if not admins then error(adminError, 0) end
            profileAdmins = admins
            profileAdmins.default = true
            currentUser = "default"
            homeDirectory = fs.combine(USER_ROOT, currentUser)
            local made, makeError = pcall(fs.makeDir, homeDirectory)
            if not made then error("Could not prepare the recovery profile: " .. tostring(makeError), 0) end
            local recoveryAppsDirectory = fs.combine(homeDirectory, "apps")
            local appsMade = pcall(fs.makeDir, recoveryAppsDirectory)
            local recoveryConsole = fs.combine(recoveryAppsDirectory, "lua-console.lua")
            if appsMade and not fs.exists(recoveryConsole) and fs.exists(LUA_CONSOLE_PATH) then
                pcall(fs.copy, LUA_CONSOLE_PATH, recoveryConsole)
            end
            authorizedProfiles = {}
            for _, username in ipairs(fs.list(USER_ROOT)) do
                if username ~= "default" and username:match("^[%w_-]+$")
                    and fs.isDir(fs.combine(USER_ROOT, username)) then
                    authorizedProfiles[username] = true
                end
            end
            recoverySession = true
            bgServices.clearUserServices(currentUser)
            bootLog("Signed in: default (recovery)")
            return
        end
    end
    chooseUser()
    bootLog("Signed in: " .. tostring(currentUser))
end

bootFlow.installSystemApps = function(downloaderReady, downloaderError)
    local systemAppInstallMessage
    if downloaderReady then
        local installer, loadError = loadfile(DOWNLOADER_PATH, "t", _ENV)
        if not installer then
            systemAppInstallMessage = "System app installer is broken: " .. tostring(loadError)
        else
            local ok, result = pcall(installer, "install-system")
            if not ok then
                systemAppInstallMessage = "System app install failed: " .. tostring(result)
            end
        end
    else
        systemAppInstallMessage = "Could not prepare the system app installer: " .. tostring(downloaderError)
    end
    return systemAppInstallMessage
end

bootFlow.completeBoot = function(systemAppInstallMessage)
    if fs.exists(PENDING_BOOT_PATH) then fs.delete(PENDING_BOOT_PATH) end
    bootLog("Boot complete; update marker cleared")
    local cleaned, cleanError = launcherUpdater.cleanCache()
    if not cleaned then
        bootLog("Launcher cache cleanup failed: " .. tostring(cleanError))
        notifyUser("Launcher cache cleanup failed: " .. tostring(cleanError))
    end
    if not recoverySession then bgServices.startAutomatic() end
    if systemAppInstallMessage then bootLog(systemAppInstallMessage) end
end

showRecoveryProfileInspector = function()
    if not recoverySession then error("Profile Inspector is only available to the recovery account.", 0) end
    local selectedProfile = 1
    local status = ""

    local function listProfiles()
        local profiles = {}
        for _, name in ipairs(fs.list(USER_ROOT)) do
            if name ~= "default" and name:match("^[%w_-]+$")
                and fs.isDir(fs.combine(USER_ROOT, name)) then
                profiles[#profiles + 1] = name
            end
        end
        table.sort(profiles, function(first, second) return first:lower() < second:lower() end)
        return profiles
    end

    local function countProfileAdmins()
        local count = 0
        for name, isAdmin in pairs(profileAdmins) do
            if name ~= "default" and isAdmin == true and fs.isDir(fs.combine(USER_ROOT, name)) then
                count = count + 1
            end
        end
        return count
    end

    local function copyMap(source)
        local result = {}
        for key, value in pairs(source) do result[key] = value end
        return result
    end

    local function drawInspector(profiles)
        local width, height = term.getSize()
        local visibleRows = math.max(1, height - 8)
        selectedProfile = math.max(1, math.min(selectedProfile, math.max(1, #profiles)))
        local first = math.max(1, math.min(selectedProfile, math.max(1, #profiles - visibleRows + 1)))
        local last = math.min(#profiles, first + visibleRows - 1)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(term.isColor() and colors.cyan or colors.gray)
        term.write((" PROFILE INSPECTOR" .. string.rep(" ", width)):sub(1, width))
        term.setBackgroundColor(colors.black)
        term.setCursorPos(2, 2)
        term.setTextColor(colors.lightGray)
        term.write((#profiles .. (#profiles == 1 and " profile" or " profiles")):sub(1, width - 2))

        for index = first, last do
            local name = profiles[index]
            local role = profileAdmins[name] and "ADMIN" or "STANDARD"
            local password = profilePasswords[name] and profilePasswords[name] ~= ""
                and "PASSWORD SET" or "NO PASSWORD"
            local row = index - first + 4
            term.setCursorPos(2, row)
            if index == selectedProfile then
                term.setBackgroundColor(colors.blue)
                term.setTextColor(colors.white)
            else
                term.setTextColor(colors.white)
            end
            term.write(("  " .. name .. "  [" .. role .. "]  [" .. password .. "]")
                :sub(1, math.max(0, width - 2)))
            term.setBackgroundColor(colors.black)
        end
        if #profiles == 0 then
            term.setCursorPos(2, 4)
            term.setTextColor(colors.lightGray)
            term.write("No user profiles found.")
        end

        local selectedName = profiles[selectedProfile]
        if selectedName then
            term.setCursorPos(2, height - 3)
            term.setTextColor(colors.lightGray)
            term.write(("Home: H@" .. selectedName .. "://")
                :sub(1, math.max(0, width - 2)))
        end
        term.setCursorPos(2, height - 2)
        term.setTextColor(colors.yellow)
        term.write(tostring(status):sub(1, math.max(0, width - 2)))
        local buttons = {
            { label = "RESET PW", action = "password" },
            { label = "ROLE", action = "role" },
            { label = "DELETE", action = "delete" },
            { label = "BACK", action = "back" },
        }
        local buttonRow = height
        drawButtons(buttons, buttonRow, width, term.isColor())
        return buttons, first, last, visibleRows, buttonRow
    end

    local function resetPassword(username)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        print("RESET PASSWORD FOR " .. username)
        write("New password (leave blank to remove): ")
        local password = readPassword()
        if password ~= "" then
            write("Confirm password: ")
            if readPassword() ~= password then
                status = "Passwords did not match."
                return
            end
        end
        local passwords = copyMap(profilePasswords)
        passwords[username] = password ~= "" and password or nil
        local ok, saved, saveError = pcall(saveProfilePasswords, passwords)
        if not ok or not saved then
            status = "Could not save the new password: " .. tostring(ok and saveError or saved)
            return
        end
        profilePasswords = passwords
        status = password == "" and "Password removed for " .. username .. "."
            or "Password reset for " .. username .. "."
    end

    local function toggleRole(username)
        local admins = copyMap(profileAdmins)
        if admins[username] then
            if countProfileAdmins() <= 1 then
                status = "The last regular admin cannot be demoted."
                return
            end
            admins[username] = nil
        else
            admins[username] = true
        end
        local ok, saved, saveError = pcall(saveProfileAdmins, admins)
        if not ok or not saved then
            status = "Could not save the role change: " .. tostring(ok and saveError or saved)
            return
        end
        profileAdmins = admins
        status = username .. " is now " .. (admins[username] and "an admin." or "a standard user.")
    end

    local function confirmDelete(username)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.red)
        print("DELETE PROFILE")
        term.setTextColor(colors.white)
        print("This permanently removes " .. username .. " and their private data.")
        print("Type the username to confirm: ")
        return read() == username
    end

    local function deleteProfile(username)
        if profileAdmins[username] and countProfileAdmins() <= 1 then
            status = "The last regular admin cannot be deleted."
            return
        end
        if not confirmDelete(username) then
            status = "Profile deletion cancelled."
            return
        end

        local trashDirectory = SYSTEM_DIRECTORY .. "/account-trash"
        local profilePath = fs.combine(USER_ROOT, username)
        local privatePath = fs.combine(SYSTEM_DIRECTORY, "user-data", username)
        local trashedProfile = fs.combine(trashDirectory, username)
        local trashedPrivate = fs.combine(trashDirectory, username .. "-private")
        if fs.exists(trashedProfile) or fs.exists(trashedPrivate) then
            status = "A previous deletion archive exists; profile was not changed."
            return
        end
        local made, makeError = pcall(fs.makeDir, trashDirectory)
        if not made then
            status = "Could not prepare profile deletion: " .. tostring(makeError)
            return
        end

        local movedProfile, profileError = pcall(fs.move, profilePath, trashedProfile)
        if not movedProfile then
            status = "Could not stage profile: " .. tostring(profileError)
            return
        end
        local hasPrivateData = fs.exists(privatePath)
        if hasPrivateData then
            local movedPrivate, privateError = pcall(fs.move, privatePath, trashedPrivate)
            if not movedPrivate then
                local restored, restoreError = pcall(fs.move, trashedProfile, profilePath)
                status = "Could not stage private data: " .. tostring(privateError)
                    .. (restored and "" or "; profile restore failed: " .. tostring(restoreError))
                return
            end
        end

        local passwords, admins = copyMap(profilePasswords), copyMap(profileAdmins)
        passwords[username], admins[username] = nil, nil
        local passwordsSaved, passwordError = saveProfilePasswords(passwords)
        if not passwordsSaved then
            local rollbackErrors = {}
            local restoredProfile, restoreProfileError = pcall(fs.move, trashedProfile, profilePath)
            if not restoredProfile then rollbackErrors[#rollbackErrors + 1] = tostring(restoreProfileError) end
            if hasPrivateData then
                local restoredPrivate, restorePrivateError = pcall(fs.move, trashedPrivate, privatePath)
                if not restoredPrivate then rollbackErrors[#rollbackErrors + 1] = tostring(restorePrivateError) end
            end
            status = tostring(passwordError)
                .. (#rollbackErrors > 0 and ("; rollback failed: " .. table.concat(rollbackErrors, "; ")) or "")
            return
        end

        local adminsCallOk, adminsSaved, adminError = pcall(saveProfileAdmins, admins)
        if not adminsCallOk or not adminsSaved then
            local restoredPasswords, restorePasswordError = saveProfilePasswords(profilePasswords)
            local rollbackErrors = {}
            if not restoredPasswords then rollbackErrors[#rollbackErrors + 1] = tostring(restorePasswordError) end
            local restoredProfile, restoreProfileError = pcall(fs.move, trashedProfile, profilePath)
            if not restoredProfile then rollbackErrors[#rollbackErrors + 1] = tostring(restoreProfileError) end
            if hasPrivateData then
                local restoredPrivate, restorePrivateError = pcall(fs.move, trashedPrivate, privatePath)
                if not restoredPrivate then rollbackErrors[#rollbackErrors + 1] = tostring(restorePrivateError) end
            end
            status = "Could not save account roles: " .. tostring(adminsCallOk and adminError or adminsSaved)
                .. (#rollbackErrors > 0 and ("; rollback failed: " .. table.concat(rollbackErrors, "; ")) or "")
            return
        end

        profilePasswords, profileAdmins = passwords, admins
        authorizedProfiles[username] = nil
        bgServices.clearUserServices(username)
        local cleanupErrors = {}
        for _, path in ipairs({ trashedProfile, trashedPrivate }) do
            if fs.exists(path) then
                local removed, removeError = pcall(fs.delete, path)
                if not removed or fs.exists(path) then
                    cleanupErrors[#cleanupErrors + 1] = path .. ": " .. tostring(removeError or "could not remove")
                end
            end
        end
        local preferencesChanged = false
        if settings.autoLoginUser == username then
            settings.autoLoginUser = nil
            preferencesChanged = true
        end
        local profilePrefix = fs.combine(USER_ROOT, username) .. "/"
        if type(settings.autoLaunchPath) == "string"
            and settings.autoLaunchPath:sub(1, #profilePrefix) == profilePrefix then
            settings.autoLaunchPath = nil
            preferencesChanged = true
        end
        if preferencesChanged and not saveSettings() then
            status = "Profile deleted, but automatic login/launch preferences could not be cleared."
        elseif #cleanupErrors > 0 then
            status = "Profile deleted, but staged data remains: " .. table.concat(cleanupErrors, "; ")
        else
            status = "Deleted profile " .. username .. "."
        end
    end

    while true do
        local profiles = listProfiles()
        if selectedProfile > #profiles then selectedProfile = math.max(1, #profiles) end
        local buttons, firstVisible, lastVisible, visibleRows, buttonRow = drawInspector(profiles)
        local event, key, x, y = os.pullEventRaw()
        if event == "key" then
            if key == keys.up then
                selectedProfile = math.max(1, selectedProfile - 1)
            elseif key == keys.down then
                selectedProfile = math.min(#profiles, selectedProfile + 1)
            elseif key == keys.enter and profiles[selectedProfile] then
                resetPassword(profiles[selectedProfile])
            elseif key == keys.p and profiles[selectedProfile] then
                resetPassword(profiles[selectedProfile])
            elseif key == keys.r and profiles[selectedProfile] then
                toggleRole(profiles[selectedProfile])
            elseif key == keys.delete and profiles[selectedProfile] then
                deleteProfile(profiles[selectedProfile])
            elseif key == keys.escape then
                return true
            end
        elseif event == "mouse_scroll" then
            selectedProfile = math.max(1, math.min(#profiles, selectedProfile + key))
        elseif event == "mouse_click" and key == 1 then
            local clickedProfile = firstVisible + y - 4
            if y >= 4 and y <= 3 + visibleRows and clickedProfile <= lastVisible then
                selectedProfile = clickedProfile
            elseif y == buttonRow then
                local action = buttonAt(buttons, x)
                local username = profiles[selectedProfile]
                if action == "back" then return true end
                if username and action == "password" then resetPassword(username) end
                if username and action == "role" then toggleRole(username) end
                if username and action == "delete" then deleteProfile(username) end
            end
        end
    end
end

local function recoveryToolsMenu()
    local options = {
        { label = "Update launcher", action = "update" },
        { label = "Wipe computer", action = "wipe" },
        { label = "Back", action = "back" },
    }
    local selected = 1
    while true do
        local width, height = term.getSize()
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        term.setCursorPos(2, 2)
        term.setTextColor(term.isColor() and colors.cyan or colors.white)
        term.write("RECOVERY TOOLS")
        for index, option in ipairs(options) do
            term.setCursorPos(2, index + 4)
            term.setTextColor(index == selected and colors.white or colors.lightGray)
            term.write((index == selected and "> " or "  ") .. option.label)
        end
        term.setCursorPos(2, height)
        term.setTextColor(colors.lightGray)
        term.write("Up/Down Enter   Esc Back")
        local event, button, x, y = nativePullEventRaw()
        if event == "key" then
            if button == keys.up then
                selected = selected == 1 and #options or selected - 1
            elseif button == keys.down then
                selected = selected == #options and 1 or selected + 1
            elseif button == keys.enter or button == keys.numPadEnter then
                return options[selected].action
            elseif button == keys.escape then
                return "back"
            end
        elseif event == "mouse_click" and button == 1 then
            local index = y - 4
            if x >= 2 and x <= math.min(width, 30) and options[index] then
                return options[index].action
            end
        end
    end
end

local function wipeRecoveryComputer()
    local width, height = term.getSize()
    local buttons = {
        { label = "CANCEL", action = false },
        { label = "WIPE COMPUTER", action = true },
    }
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.red)
    print("WIPE COMPUTER")
    term.setTextColor(colors.white)
    print("This permanently deletes every file and folder")
    print("on this computer, except the ROM folder.")
    print("Confirm only if you intend to erase this computer.")
    drawButtons(buttons, height - 1, width, term.isColor())

    local confirmed
    while confirmed == nil do
        local event, key, x, y = nativePullEventRaw()
        if event == "key" and (key == keys.escape or key == keys.n) then
            confirmed = false
        elseif event == "key" and key == keys.y then
            confirmed = true
        elseif event == "mouse_click" and key == 1 and y == height - 1 then
            confirmed = buttonAt(buttons, x)
        end
    end
    if not confirmed then
        message = "Computer wipe cancelled."
        return
    end

    local failures = {}
    for _, entry in ipairs(fs.list("/")) do
        if entry:lower() ~= "rom" then
            local path = fs.combine("/", entry)
            local removed, removeError = pcall(fs.delete, path)
            if not removed or fs.exists(path) then
                failures[#failures + 1] = path .. ": " .. tostring(removeError or "could not remove")
            end
        end
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    if #failures > 0 then
        term.setTextColor(colors.red)
        print("Computer wipe was incomplete:")
        for _, failure in ipairs(failures) do print(failure) end
        print("Press any key to return to recovery.")
        nativePullEventRaw()
        message = "Computer wipe was incomplete; see the error list."
        return
    end

    term.setTextColor(colors.lime)
    print("Computer filesystem wiped.")
    print("The ROM folder was preserved. Turn off or reboot the computer.")
    while true do nativePullEventRaw() end
end

local function launcherMain()
bootFlow.handleRecovery()
local startupError = bootFlow.loadSettings()
local downloaderReady, downloaderError = bootFlow.prepareLauncherUpdate()
local systemAppInstallMessage = bootFlow.installSystemApps(downloaderReady, downloaderError)
bootFlow.signIn()
riftWifiState.start()
bootFlow.completeBoot(systemAppInstallMessage)

refreshApps()
if startupError and systemAppInstallMessage then
    message = startupError .. " " .. systemAppInstallMessage
elseif startupError then
    message = startupError
elseif systemAppInstallMessage then
    message = systemAppInstallMessage
end

if settings.autoLaunchPath and not recoverySession then
    local autoLaunchIndex
    for index, app in ipairs(apps) do
        if app.path == settings.autoLaunchPath then
            autoLaunchIndex = index
            break
        end
    end
    if autoLaunchIndex then
        selected = autoLaunchIndex
        firstVisible = math.max(1, selected - math.max(1, select(2, term.getSize()) - 12) + 1)
        autoLaunchSession = true
        launchSelected()
    else
        message = "The automatic launch program is unavailable. Choose another in System Settings."
    end
end

sessionMenuAllowed = true
lastActivity = nativeOs.clock()
while true do
    if pendingSessionAction then
        local action = pendingSessionAction
        pendingSessionAction = nil
        applySessionAction(action)
    end
    local firstButtons, secondButtons = draw()
    local pulled = table.pack(os.pullEventRaw())
    pumpBackground(pulled)
    local event, button, x, y = table.unpack(pulled, 1, pulled.n)
    if event == "session_action" then
        applySessionAction(button)
    elseif event == "key" and (button == keys.n or button == keys.v) then
        local _, height = term.getSize()
        local visibleRows = math.max(1, height - 12)
        selected = math.max(1, math.min(#apps,
            selected + (button == keys.n and visibleRows or -visibleRows)))
    elseif event == "mouse_scroll" then
        local _, height = term.getSize()
        if y >= 4 and y < 4 + math.max(1, height - 12) then
            selected = math.max(1, math.min(#apps, selected + button))
        end
    elseif event == "mouse_click" and button == 1 then
        local _, height = term.getSize()
        local visibleRows = math.max(1, height - 12)
        local clickedIndex = firstVisible + y - 4
        if y >= 4 and y < 4 + visibleRows
            and clickedIndex >= firstVisible and clickedIndex <= #apps then
            local wasSelected = selected == clickedIndex
            selected = clickedIndex
            if wasSelected then launchSelected() end
        elseif y == height - 2 then
            local action = buttonAt(firstButtons, x)
            if action == "open" then
                launchSelected()
            elseif action == "update" then
                updateSelected()
            elseif action == "settings" then
                openSystemSettings()
            end
        elseif y == height - 1 then
            local action = buttonAt(secondButtons, x)
            if action == "refresh" then
                refreshApps()
                message = ""
            elseif action == "alerts" then
                showNotifications()
            elseif action == "tasks" then
                local choice = showSessionMenu(false)
                if choice == "switch_task" or choice == "switch_user" or choice == "logout" then
                    applySessionAction(choice)
                end
            elseif action == "exit-recovery" then
                killAllTasks()
                recoverySession = false
                currentUser = nil
                homeDirectory = nil
                authorizedProfiles = {}
                chooseUser(true)
                selected, firstVisible = 1, 1
                refreshApps()
            elseif action == "recovery-tools" then
                local choice = recoveryToolsMenu()
                if choice == "update" then
                    local previousSkip = skipLauncherUpdate
                    skipLauncherUpdate = false
                    autoUpdateLauncher()
                    skipLauncherUpdate = previousSkip
                elseif choice == "wipe" then
                    wipeRecoveryComputer()
                end
            end
        end
    end
end

end

local crashed, crashError = xpcall(launcherMain, function(err)
    local trace = type(debug) == "table" and type(debug.traceback) == "function"
        and debug.traceback(tostring(err), 2) or tostring(err)
    bootLog("CRASH " .. tostring(err))
    for line in tostring(trace):gmatch("[^\n]+") do bootLog("  " .. line) end
    return err
end)
if not crashed then error(crashError, 0) end