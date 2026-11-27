local sessionMenuAllowed = false
local showSessionMenu
local lockScreen
local screenLocked = false
local lastActivity = 0
-- Replaced once settings load; defaults keep early boot and status-bar code safe.
local idleLockMinutes = function() return 0 end
local bootLogoEnabled = function() return true end
local clockTime = function() return textutils.formatTime(nativeOs.time("local"), true) end
local activeApps = 0
local driverThreads = {}
local closeAppRequested = false
local inAppChain = false
local pendingSessionAction
-- Tracks Alt so the terminate menu can reveal the hidden Services list (Alt + Ctrl+T).
local altState = { left = false, right = false }
local rawPullEventRaw = nativePullEventRaw
local function unfilteredPullEventRaw(filter)
    local event = table.pack(rawPullEventRaw(filter))
    if event[1] == "key" and event[2] == keys.leftAlt then altState.left = true
    elseif event[1] == "key" and event[2] == keys.rightAlt then altState.right = true
    elseif event[1] == "key_up" and event[2] == keys.leftAlt then altState.left = false
    elseif event[1] == "key_up" and event[2] == keys.rightAlt then altState.right = false end
    return table.unpack(event, 1, event.n)
end
-- Terminate never reaches the launcher; it opens the session menu instead.
nativePullEventRaw = function(filter)
    -- Leave the host event scheduler and rednet daemon free to process events.
    if coroutine.running() ~= launcherThread and not inAppChain then
        return rawPullEventRaw(filter)
    end
    -- Inside the app's coroutine chain, yielding hands control back to the launcher's driver.
    -- Outside it (ComputerCraft's event pump), yielding would stall everything.
    local function abandonApp()
        while true do coroutine.yield("rift_close_app") end
    end
    while true do
        if closeAppRequested and activeApps > 0 and inAppChain then abandonApp() end
        local event = table.pack(unfilteredPullEventRaw(filter))
        if closeAppRequested and activeApps > 0 then
            if inAppChain then abandonApp() end
            return "rift_close_app"
        end
        if event[1] ~= "terminate" then
            return table.unpack(event, 1, event.n)
        end
        if sessionMenuAllowed and showSessionMenu then
            local inApp = activeApps > 0
            local action = showSessionMenu(inApp)
            if inApp then
                if action == "close_app" or action == "switch_user" or action == "logout" then
                    if action ~= "close_app" then pendingSessionAction = action end
                    closeAppRequested = true
                    if inAppChain then abandonApp() end
                    -- The event pump returns an event so every coroutine, including the driver, wakes.
                    return "rift_close_app"
                elseif action == "switch_task" and not inAppChain then
                    -- Wake the driver, which performs the switch without dropping the running app.
                    nativeOs.queueEvent("rift_switch")
                    return "rift_switch"
                end
            elseif action == "switch_user" or action == "logout" or action == "switch_task" then
                return "session_action", action
            end
            if filter == nil then return "menu_closed" end
        end
    end
end
nativeOs.pullEventRaw = nativePullEventRaw
nativeOs.pullEvent = function(filter)
    local event = table.pack(nativePullEventRaw(filter))
    if event[1] == "terminate" then error("Terminated", 0) end
    return table.unpack(event, 1, event.n)
end
local apps = {}
local selected = 1
local firstVisible = 1
local currentUser
local homeDirectory
local showRecoveryProfileInspector
local profilePasswords = {}
local profileAdmins = {}
local authorizedProfiles = {}
local autoLaunchSession = false
local driverDepth = setmetatable({}, { __mode = "k" })

local statusBarActive = false
local statusBarRedraw
local notificationHistory = {}
local currentToast

local function playNotificationSound()
    if type(peripheral) ~= "table" then return end
    local ok, speaker = pcall(peripheral.find, "speaker")
    if ok and speaker and type(speaker.playNote) == "function" then
        pcall(speaker.playNote, "bell", 1, 18)
        pcall(speaker.playNote, "bell", 1, 22)
    end
end

-- Shared state for rift.permissions, rift.account and notification muting; one table keeps top-level locals low.
local function notifyUser(text, options)
    options = type(options) == "table" and options or {}
    text = tostring(text):gsub("[%c]", " ")
    if options.title ~= nil then
        text = tostring(options.title):gsub("[%c]", " "):sub(1, 30) .. ": " .. text
    end
    text = text:sub(1, 120)
    if options.app and riftModules.muted[tostring(options.app)] then return false end
    -- A key makes a notification unique: identical text is skipped, new text replaces the old entry.
    local key = type(options.key) == "string" and options.key:sub(1, 64) or nil
    if key then
        for index, entry in ipairs(notificationHistory) do
            if entry.key == key then
                if entry.text == text then return false end
                table.remove(notificationHistory, index)
                break
            end
        end
    end
    local priority = options.priority == "low" and "low" or options.priority == "high" and "high" or "normal"
    notificationHistory[#notificationHistory + 1] = {
        text = text, time = nativeOs.time("local"), key = key, app = options.app, priority = priority,
    }
    if #notificationHistory > 20 then table.remove(notificationHistory, 1) end
    local seconds = priority == "high" and 10 or priority == "low" and 3 or 5
    currentToast = { text = text, expires = nativeOs.clock() + seconds }
    bootLog("NOTIFY " .. (priority ~= "normal" and ("[" .. priority .. "] ") or "") .. text)
    if priority ~= "low" then playNotificationSound() end
    if statusBarRedraw then
        pcall(statusBarRedraw)
    else
        message = text
    end
    return true
end

local serviceTick = { timer = nil, deadline = 0 }
local updateCheck = { pending = false, notifiedFor = nil }
local UPDATE_CHECK_URL = HOST_BASE_URL .. "computercraft/launcher/manifest.txt"

local function normalizeSource(text)
    text = text:gsub("^\239\187\191", "")
    text = text:gsub("\r\n", "\n")
    return (text:gsub("\r", "\n"))
end

local function startUpdateCheck()
    if updateCheck.pending or not http or type(http.request) ~= "function" then return end
    if pcall(http.request, UPDATE_CHECK_URL) then updateCheck.pending = true end
end

local function finishUpdateCheck(event)
    updateCheck.pending = false
    if event[1] ~= "http_success" or type(event[3]) ~= "table" then return end
    local response = event[3]
    local code = response.getResponseCode and response.getResponseCode()
    local ok, contents = pcall(response.readAll)
    pcall(response.close)
    if (code and code ~= 200) or not ok or type(contents) ~= "string" or contents == "" then
        bootLog("UPDATE-CHECK failed code=" .. tostring(code))
        return
    end
    contents = normalizeSource(contents)
    if updateCheck.notifiedFor == contents then return end
    local current = launcherUpdater.currentManifest()
    if current then current = normalizeSource(current) end
    if current == contents then
        bootLog("UPDATE-CHECK up to date")
        return
    end
    updateCheck.notifiedFor = contents
    bootLog("UPDATE-CHECK new launcher available (" .. #contents .. " bytes)")
    notifyUser("Launcher update available. Reboot to apply it.")
end

-- Background services: interval jobs and event hooks that run alongside any app.
local services = {
    {
        name = "update-check", interval = 1800, nextRun = nativeOs.clock() + 1800,
        run = startUpdateCheck,
        onEvent = function(event)
            if updateCheck.pending and (event[1] == "http_success" or event[1] == "http_failure")
                and event[2] == UPDATE_CHECK_URL then
                finishUpdateCheck(event)
                return true
            end
        end,
    },
    {
        name = "disk-watch",
        onEvent = function(event)
            if event[1] == "disk" then
                bootLog("DISK inserted " .. tostring(event[2]))
                notifyUser("Disk inserted (" .. tostring(event[2]) .. ").")
            elseif event[1] == "disk_eject" then
                bootLog("DISK removed " .. tostring(event[2]))
                notifyUser("Disk removed (" .. tostring(event[2]) .. ").")
            elseif event[1] == "peripheral" or event[1] == "peripheral_detach" then
                bootLog("PERIPHERAL " .. event[1] .. " " .. tostring(event[2]))
            elseif event[1] == "monitor_resize" or event[1] == "term_resize" then
                bootLog("DISPLAY " .. event[1])
            end
        end,
    },
}

-- Returns true when the event belonged to a service and should not reach apps.
local function serviceHandle(event)
    local now = nativeOs.clock()
    local name = event[1]
    local consumed = false
    if name == "key" or name == "char" or name == "mouse_click" or name == "mouse_scroll"
        or name == "mouse_drag" or name == "paste" then
        lastActivity = now
    end
    if name == "timer" and event[2] == serviceTick.timer then
        serviceTick.timer = nil
        consumed = true
    end
    if not serviceTick.timer or now > serviceTick.deadline + 5 then
        serviceTick.timer = nativeOs.startTimer(15)
        serviceTick.deadline = now + 15
    end
    if name == "rift_lock" then
        consumed = true
        bootLog("LOCK requested by " .. tostring(currentUser))
        if lockScreen and not lockScreen() then
            notifyUser("Set a password for this account to use the lock screen.")
        end
    elseif sessionMenuAllowed and currentUser and not screenLocked then
        local minutes = idleLockMinutes()
        if minutes > 0 and now - lastActivity >= minutes * 60 then
            if not (lockScreen and lockScreen()) then lastActivity = now end
        end
    end
    for _, service in ipairs(services) do
        if service.interval and now >= service.nextRun then
            service.nextRun = now + service.interval
            pcall(service.run)
        end
        if service.onEvent then
            local ok, result = pcall(service.onEvent, event)
            if ok and result then consumed = true end
        end
    end
    return consumed
end

local function drawStatusBar(target, statusWindow)
    local width = target.getSize()
    local isColor = target.isColor()
    if currentToast and nativeOs.clock() >= currentToast.expires then currentToast = nil end
    local clock = clockTime()
    local label = currentToast and currentToast.text
        or ("Rift Launcher" .. (currentUser and ("  " .. currentUser) or ""))
    local rightText = clock .. " "
    local available = math.max(0, width - 6 - #rightText)
    label = (" " .. label):sub(1, available)
    local line = label .. string.rep(" ", available - #label) .. rightText
    local previousBackground, previousText = target.getBackgroundColor(), target.getTextColor()
    target.setCursorPos(1, 1)
    target.setBackgroundColor(isColor and colors.gray or colors.black)
    target.setTextColor(colors.white)
    target.write(line)
    target.setBackgroundColor(isColor and colors.lightGray or colors.white)
    target.setTextColor(colors.black)
    target.write(" _ ")
    target.setBackgroundColor(isColor and colors.red or colors.white)
    target.setTextColor(isColor and colors.white or colors.black)
    target.write(" X ")
    target.setBackgroundColor(previousBackground)
    target.setTextColor(previousText)
    if statusWindow and statusWindow.restoreCursor then statusWindow.restoreCursor() end
end

local rawInputEvents = {
    key = true, key_up = true, char = true, paste = true, terminate = true,
    mouse_click = true, mouse_up = true, mouse_drag = true, mouse_scroll = true,
}
local tasks = {}
-- Headless background services (see the "Background services" section); state lives in one table.
local bgServices = { list = {}, restarts = {}, crashes = {}, status = {} }
local nextTaskId = 1
local foregroundTask
local pendingSwitchTask
local nextTaskName
local statusTimerId

local function removeTask(task)
    for index, candidate in ipairs(tasks) do
        if candidate == task then
            table.remove(tasks, index)
            return
        end
    end
end

local function findTask(id)
    for _, task in ipairs(tasks) do
        if task.id == id then return task end
    end
end

local function resumeTask(task, event, background)
    local previousTerm = term.current()
    local previousChain = inAppChain
    inAppChain = true
    term.redirect(task.term)
    local previousQuiet = bgServices.quiet
    local previousApp = bgServices.currentApp
    bgServices.currentApp = task.appPath or previousApp
    bgServices.quiet = background == true
    local packed = table.pack(coroutine.resume(task.co, table.unpack(event, 1, event.n)))
    bgServices.currentApp = previousApp
    bgServices.quiet = previousQuiet
    task.term = term.current()
    term.redirect(previousTerm)
    inAppChain = previousChain
    task.packed = packed
    task.filter = packed[2]
    if coroutine.status(task.co) == "dead" then task.finished = true end
end

-- Gives every background task the non-input events a foreground app would see.
local function pumpBackground(event)
    local name = event[1]
    if serviceHandle(event) then return true end
    if name == "term_resize" then
        local width, height = term.native().getSize()
        for _, task in ipairs(tasks) do
            pcall(task.window.reposition, 1, 2, width, height - 1)
        end
    end
    if rawInputEvents[name] or closeAppRequested or pendingSessionAction then return end
    if type(name) == "string" and (name:sub(1, 5) == "rift_" or name == "session_action"
        or name == "menu_closed") then
        return
    end
    if bgServices.pump then bgServices.pump(event) end
    for _, task in ipairs({ table.unpack(tasks) }) do
        if task ~= foregroundTask and not task.finished
            and (task.filter == nil or task.filter == name) then
            resumeTask(task, event, true)
            if task.finished then
                removeTask(task)
                if task.packed[1] == false then
                    notifyUser(task.name .. " crashed: " .. tostring(task.packed[2]))
                else
                    notifyUser(task.name .. " finished.")
                end
            end
        end
    end
end

local function showTask(task, savedTerm)
    foregroundTask = task
    local width, height = savedTerm.getSize()
    task.window.reposition(1, 2, width, height - 1, savedTerm)
    task.window.setVisible(true)
    term.redirect(task.term)
    statusBarRedraw = function() drawStatusBar(savedTerm, task.window) end
    statusBarRedraw()
end

local function runForeground(task, savedTerm)
    local parent = coroutine.running() or "main"
    driverDepth[parent] = (driverDepth[parent] or 0) + 1
    local previousDriver = driverThreads[parent]
    driverThreads[parent] = true
    closeAppRequested = false
    activeApps = activeApps + 1
    statusBarActive = true
    showTask(task, savedTerm)
    statusTimerId = nativeOs.startTimer(1)
    if not task.started then
        task.started = true
        resumeTask(task, task.startArgs)
    end

    local outcome
    while true do
        if pendingSwitchTask then
            local target = findTask(pendingSwitchTask)
            pendingSwitchTask = nil
            if target and target ~= task and not target.finished then
                task.window.setVisible(false)
                task = target
                showTask(task, savedTerm)
            end
        end
        if task.finished then
            outcome = "done"
            break
        end
        if pendingSessionAction or closeAppRequested then
            outcome = "killed"
            break
        end
        local event = table.pack(unfilteredPullEventRaw())
        local name = event[1]
        local deliver = true
        local width = savedTerm.getSize()
        if name == "rift_switch" then
            deliver = false
        elseif name == "timer" and event[2] == statusTimerId then
            statusBarRedraw()
            statusTimerId = nativeOs.startTimer(1)
            deliver = false
        elseif name == "term_resize" then
            task.window.reposition(1, 2, width, select(2, savedTerm.getSize()) - 1)
            statusBarRedraw()
        elseif name == "mouse_click" or name == "mouse_up" or name == "mouse_drag"
            or name == "mouse_scroll" then
            if event[4] == 1 then
                if name == "mouse_click" then
                    if event[3] > width - 3 then
                        outcome = "killed"
                        break
                    elseif event[3] > width - 6 then
                        outcome = "minimized"
                        break
                    end
                end
                deliver = false
            else
                event[4] = event[4] - 1
            end
        end
        if name == "terminate" and (driverDepth[task.co] or 0) == 0 then
            local menuOk, action = pcall(showSessionMenu, true)
            if not menuOk then action = "exit" end
            if action == "close_app" then
                outcome = "killed"
                break
            elseif action == "switch_user" or action == "logout" then
                pendingSessionAction = action
                outcome = "killed"
                break
            end
        else
            if pumpBackground(event) then deliver = false end
            if deliver and not task.finished
                and (task.filter == nil or task.filter == name or name == "terminate") then
                resumeTask(task, event)
            end
        end
    end

    driverDepth[parent] = driverDepth[parent] - 1
    activeApps = activeApps - 1
    driverThreads[parent] = previousDriver
    statusBarActive = false
    statusBarRedraw = nil
    foregroundTask = nil
    if closeAppRequested or pendingSessionAction then outcome = "killed" end
    term.redirect(savedTerm)
    if outcome == "minimized" then
        task.window.setVisible(false)
    else
        removeTask(task)
    end
    if outcome == "done" then
        return table.unpack(task.packed, 1, task.packed.n)
    end
    closeAppRequested = false
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.setCursorBlink(false)
    term.clear()
    term.setCursorPos(1, 1)
    return true, true
end

-- Nested programs (apps launched from inside an app) run in the parent's window.
local function runNested(fn, ...)
    local parent = coroutine.running() or "main"
    driverDepth[parent] = (driverDepth[parent] or 0) + 1
    local previousDriver = driverThreads[parent]
    driverThreads[parent] = true
    local savedTerm = term.current()
    closeAppRequested = false
    activeApps = activeApps + 1
    local co = coroutine.create(fn)
    local previousChain = inAppChain
    inAppChain = true
    local packed = table.pack(coroutine.resume(co, ...))
    inAppChain = previousChain
    local closed = false
    while coroutine.status(co) ~= "dead" do
        if pendingSessionAction or closeAppRequested then
            closed = true
            break
        end
        local event = table.pack(unfilteredPullEventRaw())
        local name = event[1]
        if name == "timer" and statusBarRedraw and event[2] == statusTimerId then
            statusBarRedraw()
            statusTimerId = nativeOs.startTimer(1)
        elseif name == "terminate" and (driverDepth[co] or 0) == 0 then
            local menuOk, action = pcall(showSessionMenu, true)
            if not menuOk then action = "exit" end
            if action == "close_app" then
                closed = true
                break
            elseif action == "switch_user" or action == "logout" then
                pendingSessionAction = action
                closed = true
                break
            end
        elseif name ~= "rift_switch" then
            pumpBackground(event)
            if packed[2] == nil or name == packed[2] or name == "terminate" then
                local resumeChain = inAppChain
                inAppChain = true
                packed = table.pack(coroutine.resume(co, table.unpack(event, 1, event.n)))
                inAppChain = resumeChain
            end
        end
    end
    driverDepth[parent] = driverDepth[parent] - 1
    activeApps = activeApps - 1
    driverThreads[parent] = previousDriver
    if closeAppRequested or pendingSessionAction then closed = true end
    if closed then
        closeAppRequested = false
        term.redirect(savedTerm)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.setCursorBlink(false)
        term.clear()
        term.setCursorPos(1, 1)
        return true, true
    end
    return table.unpack(packed, 1, packed.n)
end

-- Top-level programs become tasks: each has its own window under the status bar and can run in the background.
local function runClosable(fn, ...)
    local savedTerm = term.current()
    local width, height = savedTerm.getSize()
    if statusBarActive or height < 8 or not window or not window.create then
        return runNested(fn, ...)
    end
    local task = {
        id = nextTaskId,
        name = nextTaskName or "App",
        co = coroutine.create(fn),
        startArgs = table.pack(...),
        appPath = bgServices.nextPath,
    }
    bgServices.nextPath = nil
    nextTaskId = nextTaskId + 1
    nextTaskName = nil
    task.window = window.create(savedTerm, 1, 2, width, height - 1, false)
    if type(savedTerm.getPaletteColor) == "function" and type(task.window.setPaletteColor) == "function" then
        for index = 0, 15 do
            local color = 2 ^ index
            pcall(task.window.setPaletteColor, color, savedTerm.getPaletteColor(color))
        end
    end
    task.window.setBackgroundColor(colors.black)
    task.window.setTextColor(colors.white)
    task.window.clear()
    task.window.setCursorPos(1, 1)
    task.term = task.window
    tasks[#tasks + 1] = task
    return runForeground(task, savedTerm)
end

