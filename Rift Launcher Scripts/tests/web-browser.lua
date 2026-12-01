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

local source = readSource("Rift Launcher Scripts/apps/web-browser.lua")
local requests, output = {}, {}
local inputs = {
    "site.local/a/index", "#1", "back", "#2", "#3",
    "reload", "offline.local", "table.local", "quit",
}
local index = 0
local env = setmetatable({
    colors = { cyan = 1, white = 2, black = 3, lightGray = 4 },
    term = {
        isColor = function() return false end,
        getSize = function() return 51, 19 end,
        setBackgroundColor = function() end,
        setTextColor = function() end,
        clear = function() end,
        clearLine = function() end,
        setCursorPos = function() end,
        write = function(text) output[#output + 1] = text end,
    },
    write = function() end,
    read = function()
        index = index + 1
        return assert(inputs[index], "Unexpected input request")
    end,
    wifi = { getIP = function() return "192.168.1.2" end },
    wifi_http = {
        get = function(host, path, options)
            requests[#requests + 1] = host .. path
            assert(options.timeout == 5)
            if host == "offline.local" then return nil, "offline" end
            if host == "table.local" then return { status = 200, ok = true, body = {} } end
            if host == "site.local" and path == "/a/index" then
                return {
                    status = 200, ok = true, headers = { ["Content-Type"] = "text/html; charset=utf-8" },
                    body = '<h1>Home</h1><a href="page.html?x=1">Next</a>'
                        .. '<a href="https://example.com/">External</a>'
                        .. '<a href="wifi://other.local/">Other</a>'
                        .. '<script>hidden</script>',
                }
            end
            return { status = 200, ok = true, body = "Plain text" }
        end,
    },
}, { __index = _G })
assert(load(source, "@web-browser.lua", "t", env))()
assert(table.concat(requests, ",") ==
    "site.local/a/index,site.local/a/page.html?x=1,site.local/a/index,other.local/,other.local/,offline.local/,table.local/")
local displayed = table.concat(output, "\n")
assert(displayed:find("Next %[1%]"))
assert(displayed:find("Only Wi%-Fi addresses are supported"))
assert(displayed:find("Request failed: offline", 1, true))
assert(displayed:find("response is not a text page", 1, true))
assert(not displayed:find("hidden", 1, true))

local downloadInputs = { "files.local/archive", "yes", "files.local/declined", "n", "quit" }
local downloadIndex, downloadedFiles = 0, { ["Files/Downloads/archive (2).zip"] = "existing" }
index, output = 0, {}
env.read = function()
    downloadIndex = downloadIndex + 1
    return assert(downloadInputs[downloadIndex], "Unexpected download prompt")
end
env.fs = {
    combine = function(directory, filename) return directory .. "/" .. filename end,
    exists = function(path) return downloadedFiles[path] ~= nil or path == "Files/Downloads" end,
    isDir = function(path) return path == "Files/Downloads" end,
    makeDir = function(path) assert(path == "Files/Downloads") end,
    open = function(path, mode)
        assert(mode == "wb")
        return {
            write = function(contents) downloadedFiles[path] = contents end,
            close = function() end,
        }
    end,
}
env.wifi_http = {
    get = function(_, path)
        local headers = { ["Content-Type"] = "application/octet-stream" }
        if path == "/archive" then
            headers["Content-Disposition"] = 'attachment; filename="archive (2).zip"'
        else
            headers["Content-Type"] = "application/pdf"
        end
        return {
            status = 200, ok = true, body = "\0file\255",
            headers = headers,
        }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(downloadedFiles["Files/Downloads/archive (2) (2).zip"] == "\0file\255",
    "Accepted downloads must preserve binary contents and avoid overwriting existing files")
assert(downloadedFiles["Files/Downloads/declined"] == nil,
    "Declined downloads must not be written")
displayed = table.concat(output, "\n")
assert(displayed:find("Download archive (2).zip to Files/Downloads?", 1, true))
assert(displayed:find("Download declined to Files/Downloads?", 1, true))
assert(displayed:find("Download complete.", 1, true))
assert(displayed:find("Download declined.", 1, true))

local errors = {}
env.wifi_http = false
env.printError = function(text) errors[#errors + 1] = text end
assert(load(source, "@web-browser.lua", "t", env))()
assert(errors[1]:find("Wi%-Fi HTTP is unavailable"))

local connected, calls = false, 0
local scenario = { "site.local", "site.local", "next", "next", "missing.local", "back", "back", "quit" }
index, output = 0, {}
env.wifi.getIP = function() return connected and "192.168.1.2" or "" end
env.read = function()
    index = index + 1
    if index == 2 then connected = true end
    return assert(scenario[index], "Unexpected input request")
end
env.wifi_http = {
    get = function(host)
        calls = calls + 1
        if host == "missing.local" then
            return { status = 404, ok = false, body = "Not found" }
        end
        if calls == 3 then return nil, "temporary failure" end
        return { status = 200, ok = true, body = string.rep("Line\n", 30) .. "Last line" }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(calls == 4, "Failed back navigation must retain history")
displayed = table.concat(output, "\n")
assert(displayed:find("Connect to Wi%-Fi in the launcher first"))
assert(displayed:find("Last line", 1, true))
assert(displayed:find("HTTP 404", 1, true))
assert(displayed:find("temporary failure", 1, true))

local serverSource = readSource("Rift Launcher Scripts/server/rift-server.lua")
local first = assert(serverSource:find("local function serveRequests()", 1, true))
local last = assert(serverSource:find("\nlocal ok, serverError = pcall", first, true))
local getRoutes, postRoutes = {}, {}
local apiHandler = function(request)
    local body = request.body
    if body.type == "login" or body.type == "register" then
        return 200, { type = "authenticated", username = body.username }
    elseif body.type == "list_jobs" or body.type == "my_jobs" then
        return 200, { jobs = { { id = 42, title = "<unsafe>", status = "open" } } }
    elseif body.type == "get_catalog" or body.type == "get_provider_products" then
        return 200, { products = {} }
    elseif body.type == "my_orders" or body.type == "provider_list" then
        return 200, { orders = {} }
    elseif body.type == "list_categories" then
        return 200, { categories = { "Inbox", "Fun & Games" } }
    elseif body.type == "list" then
        return 200, { messages = {} }
    elseif body.type == "balance" then
        return 200, { balance = 100 }
    end
    return 200, { type = "success" }
end
local websiteSource = readSource("Rift Launcher Scripts/server/rift-server-web.lua")
local serverEnv = setmetatable({
    require = function(name)
        assert(name == "wifi_http")
        return { server = function()
            return {
                get = function(_, path, handler) getRoutes[path] = handler end,
                post = function(_, path, handler) postRoutes[path] = handler end,
            }
        end }
    end,
    fs = { combine = function(a, b) return a .. "/" .. b end, getDir = function() return "server" end },
    shell = { getRunningProgram = function() return "server/rift-server.lua" end },
    loadfile = function(path)
        assert(path == "server/rift-server-web.lua")
        return assert(load(websiteSource, "@rift-server-web.lua", "t", _G))
    end,
    handleHttpRequest = apiHandler,
    serverWifi = { receive = function() error("stop test") end },
}, { __index = _G })
local serve = assert(load(serverSource:sub(first, last - 1) .. "\nreturn serveRequests",
    "@server-routes", "t", serverEnv))()
local started, reason = pcall(serve)
assert(not started and tostring(reason):find("stop test", 1, true))
assert(postRoutes["/rift"] == apiHandler, "The Rift API must keep its POST route")
for _, path in ipairs({ "/", "/jobs", "/market", "/mail", "/casino" }) do
    local code, page, headers = assert(getRoutes[path], "Missing page: " .. path)({
        headers = { ["X-Rift-Web-Session"] = "web-test" }, fromLan = "192.168.1.2", fromWan = "1.2.3.4",
    })
    assert(code == 200 and headers["Content-Type"] == "text/html")
    for _, target in ipairs({ "/", "/jobs", "/market", "/mail", "/casino" }) do
        assert(page:find('href="' .. target .. '"', 1, true), path .. " is missing " .. target)
    end
end
assert(not getRoutes["/rift"], "Website must not replace the Rift API")
local paths, browserSession = {}, nil
scenario = { "rift.local", "#2", "#3", "back", "quit" }
index, output = 0, {}
env.read = function()
    index = index + 1
    return assert(scenario[index], "Unexpected input request")
end
env.wifi_http = {
    get = function(host, path, options)
        assert(host == "rift.local")
        paths[#paths + 1] = path
        local session = options.headers["X-Rift-Web-Session"]
        assert(type(session) == "string" and session ~= "")
        browserSession = browserSession or session
        assert(browserSession == session, "The website session must remain stable during navigation")
        local code, page, headers = assert(getRoutes[path])({
            headers = options.headers, fromLan = "192.168.1.2", fromWan = "1.2.3.4",
        })
        return { status = code, ok = true, body = page, headers = headers }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(table.concat(paths, ",") == "/,/jobs,/market,/jobs")
displayed = table.concat(output, "\n")
assert(displayed:find("Rift Jobs", 1, true) and displayed:find("Rift Market", 1, true))

local originInputs = { "evil.local", "form 1", "rift.local", "form 1", "quit" }
local originPosts = {}
index = 0
env.read = function()
    index = index + 1
    return assert(originInputs[index], "Unexpected origin test input")
end
env.wifi_http = {
    get = function()
        return { status = 200, ok = true, headers = { ["Content-Type"] = "text/html" },
            body = '<form method="post" action="wifi://rift.local/"><input type="hidden" name="action" value="logout"><button>Submit</button></form>' }
    end,
    post = function(_, _, _, options)
        originPosts[#originPosts + 1] = options.headers["X-Rift-Web-Session"] or false
        return { status = 200, ok = true, body = "Done" }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(originPosts[1] == false and type(originPosts[2]) == "string",
    "Cross-site forms must not carry the Rift website session")

local formHtml = [[
<form action="/search?old=1" method="GET">
  <input name="q" required><input type="hidden" name="token" value="a&amp;b">
  <input type="checkbox" name="flag">
  <select name="lang"><option value="en">English</option><option value="x y">Other</option></select>
  <textarea name="note">default</textarea><button name="go" value="Go">Search</button>
</form>
<form action="wifi://other.local/submit?x=1" method="post">
  <input name="user"><input type="password" name="password">
  <input type="submit" name="send" value="Send">
</form>
<form><input type="file" name="upload"></form>
<form action="https://example.com/"><input name="q"></form>
]]
local formInputs = {
    "site.local/forms", "form 1", "", "hello &+=", "y", "2", "Line 1",
    "back", "form 2", "alice", "secret", "reload", "back",
    "form 3", "form 4", "form 2", "bob", ":cancel", "form 1", ":cancel", "quit",
}
local formRequests, masks, defaults = {}, {}, {}
index, output = 0, {}
env.print = function(text) output[#output + 1] = tostring(text) end
env.write = function(text) output[#output + 1] = tostring(text) end
env.read = function(mask, history, _, default)
    index = index + 1
    local value = assert(formInputs[index], "Unexpected form input")
    if history then
        for _, entry in ipairs(history) do
            assert(entry ~= "secret" and entry ~= "secret2", "Secrets must not enter input history")
        end
    end
    masks[index], defaults[index] = mask, default
    return value
end
env.wifi_http = {
    get = function(host, path)
        formRequests[#formRequests + 1] = { method = "GET", host = host, path = path }
        if host == "site.local" and path == "/forms" then
            return { status = 200, ok = true, body = formHtml, headers = { ["Content-Type"] = "text/html" } }
        end
        return { status = 200, ok = true, body = "Done" }
    end,
    post = function(host, path, body, options)
        formRequests[#formRequests + 1] = { method = "POST", host = host, path = path, body = body }
        assert(options.headers["Content-Type"] == "application/x-www-form-urlencoded")
        return { status = 200, ok = true, body = "Submitted" }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(#formRequests == 6)
assert(formRequests[2].path ==
    "/search?q=hello+%26%2B%3D&token=a%26b&flag=on&lang=x+y&note=Line+1&go=Go")
assert(formRequests[4].method == "POST" and formRequests[4].host == "other.local"
    and formRequests[4].path == "/submit?x=1"
    and formRequests[4].body == "user=alice&password=secret&send=Send")
assert(formRequests[5].method == "GET" and formRequests[5].path == "/submit?x=1")
assert(masks[11] == "*" and masks[18] == "*" and defaults[7] == "default")
displayed = table.concat(output, "\n")
assert(displayed:find("[form 1]", 1, true) and displayed:find("[form 2]", 1, true))
assert(not displayed:find("Wi-Fi traffic is not private", 1, true))
assert(displayed:find("Unsupported form control: file", 1, true))
assert(displayed:find("Only Wi-Fi addresses are supported", 1, true))
assert(displayed:find("Form cancelled.", 1, true))

local markup = [[
<head><title>Hidden title</title></head><!-- Hidden comment -->
<h1>Overview</h1><ul><li>First</li><li>Second</li></ul>
<ol start="3"><li>Third</li><li>Fourth</li></ol>
<table><tr><th>Name</th><th>Value</th></tr><tr><td>A</td><td>12</td></tr></table>
<form method="post">
  <input type="hidden" name="entity" value="&#x26;&#61;&#xE9;">
  <input type="radio" name="choice" value="a" required>
  <input type="radio" name="choice" value="b" checked>
  <button name="action" value="one">First action</button>
  <button name="action" value="two">Second action</button>
</form>
<form><fieldset disabled><input name="skip"></fieldset></form>
]]
local moreInputs = { "site.local/markup", "next", "form 1", "", "2", "back", "form 2", "quit" }
local sentBody
index, output = 0, {}
env.read = function()
    index = index + 1
    return assert(moreInputs[index], "Unexpected markup input")
end
env.wifi_http = {
    get = function() return {
        status = 200, ok = true, body = markup, headers = { ["Content-Type"] = "text/html" },
    } end,
    post = function(host, path, body)
        assert(host == "site.local" and path == "/markup")
        sentBody = body
        return { status = 200, ok = true, body = "Done" }
    end,
}
assert(load(source, "@web-browser.lua", "t", env))()
assert(sentBody == "entity=%26%3D%C3%A9&choice=b&action=two")
displayed = table.concat(output, "\n")
for _, text in ipairs({
    "== Overview ==", "- First", "- Second", "3. Third", "4. Fourth",
    "Name | Value", "A | 12", "Second action", "Fieldsets are not supported.",
}) do
    assert(displayed:find(text, 1, true), "Markup output is missing " .. text)
end
assert(not displayed:find("Hidden comment", 1, true))
local screen, foregrounds, backgrounds, cursorX, cursorY
local foreground, background
local function clearScreen()
    screen, foregrounds, backgrounds = {}, {}, {}
    for row = 1, 19 do
        screen[row], foregrounds[row], backgrounds[row] = {}, {}, {}
        for column = 1, 51 do screen[row][column] = " " end
    end
end
clearScreen()
local function find(text)
    for row = 1, 19 do
        local column = table.concat(screen[row]):find(text, 1, true)
        if column then return column, row end
    end
end
local richTerm = {
    isColor = function() return true end, getSize = function() return 51, 19 end,
    setBackgroundColor = function(color) background = color end,
    setTextColor = function(color) foreground = color end, clear = clearScreen,
    clearLine = function() for column = 1, 51 do screen[cursorY][column] = " " end end,
    setCursorPos = function(x, y) cursorX, cursorY = x, y end,
    write = function(text)
        for index = 1, #text do
            if screen[cursorY] and cursorX >= 1 and cursorX <= 51 then
                screen[cursorY][cursorX] = text:sub(index, index)
                foregrounds[cursorY][cursorX], backgrounds[cursorY][cursorX] = foreground, background
            end
            cursorX = cursorX + 1
        end
    end,
}
local function pos(x, y, button)
    return { kind = "event", fn = function() return { button or "mouse_click", 1, x, y } end }
end
local function click(text, offsetX)
    return { kind = "event", fn = function()
        local x, y = find(text)
        assert(x, "Missing on screen: " .. text)
        return { "mouse_click", 1, x + (offsetX or 0), y }
    end }
end
local function typed(value) return { kind = "read", value = value } end
local function key(char) return { kind = "event", fn = function() return { "char", char } end } end

local function runRich(script, pages, saved)
    local step, requests, writes = 0, {}, {}
    local function nextStep(kind)
        local entry = assert(script[step + 1], "Script ended early")
        assert(entry.kind == kind, "Expected " .. kind .. " at step " .. (step + 1))
        step = step + 1
        return entry
    end
    local richEnv = setmetatable({
        term = richTerm,
        colors = {
            cyan = 1, white = 2, black = 3, lightGray = 4, gray = 5, yellow = 6, lightBlue = 7,
            orange = 8, red = 9,
        },
        read = function() return nextStep("read").value end,
        os = setmetatable({ pullEvent = function() return table.unpack(nextStep("event").fn()) end },
            { __index = os }),
        rift = { storage = {
            read = function() return saved end,
            write = function(_, value) writes[#writes + 1] = table.concat(value, ",") return true end,
        } },
        wifi_http = {
            get = function(host, path)
                requests[#requests + 1] = host .. path
                return pages(host, path)
            end,
            post = function(host, path, postBody)
                requests[#requests + 1] = "POST " .. host .. path .. " " .. postBody
                return { status = 200, ok = true, body = "Done" }
            end,
        },
    }, { __index = env })
    assert(load(source, "@web-browser.lua", "t", richEnv))()
    assert(step == #script, "Unused script steps")
    return requests, writes
end

local function html(body)
    return { status = 200, ok = true, headers = { ["Content-Type"] = "text/html" }, body = body }
end

local requestsMade, bookmarkWrites = runRich({
    key("s"), typed("site.local/"),
    { kind = "event", fn = function()
        assert(find("Test Page") and find("Head") and not find("== ") and not find("[1]"))
        local x, y = find("there")
        return { "mouse_click", 1, x + 1, y }
    end },
    pos(2, 1), pos(6, 1), pos(2, 1), pos(18, 1), pos(22, 1), pos(5, 3),
    pos(10, 2), typed("other.local/page"), pos(5, 5, "mouse_scroll"), pos(50, 1),
}, function(host, path)
    if host == "site.local" and path == "/" then
        return html('<title>Test Page</title><h1>Head</h1><p>Go <a href="/x">there</a> now</p>')
    end
    return html("<p>Other</p>")
end, { "saved.local/", "bad address!" })
assert(table.concat(requestsMade, ",") ==
    "site.local/,site.local/x,site.local/,site.local/x,site.local/,saved.local/,other.local/page",
    "Toolbar, link, bookmark and address bar clicks must navigate")
assert(bookmarkWrites[1] == "saved.local/,site.local/")

requestsMade = runRich({
    key("s"), typed("site.local/f"),
    click("User:", 7), typed("alice"),
    click("Note:", 7), typed("hi there"),
    click("Agree:", 7),
    { kind = "event", fn = function()
        assert(find("[x]"))
        local x, y = find("Color:")
        return { "mouse_click", 1, x + 7, y }
    end },
    { kind = "event", fn = function()
        assert(find("B v") and not find("A v"))
        local x, y = find("Send")
        return { "mouse_click", 1, x, y }
    end },
    pos(50, 1),
}, function()
    return html([[<form action="/post" method="post">
User: <input name="user"><br>Note: <input name="note"><br>
Agree: <input type="checkbox" name="agree"><br>
Color: <select name="color"><option value="a">A</option><option value="b">B</option></select><br>
<input type="submit" name="go" value="Send"></form>]])
end)
assert(requestsMade[2] == "POST site.local/post user=alice&note=hi+there&agree=on&color=b&go=Send",
    "Clicking inline form widgets must edit and submit the form")

requestsMade = runRich({
    key("s"), typed("site.local/search"),
    click("Query:", 7), typed(""),
    { kind = "event", fn = function()
        assert(find("q is required."), "Required fields must still be validated")
        local x, y = find("Query:")
        return { "mouse_click", 1, x + 7, y }
    end },
    typed("hello"),
    pos(50, 1),
}, function(_, path)
    if path == "/search" then
        return html('<form action="/find"><div>Query: <input name="q" required></div>'
            .. '<button name="go" value="search">Search</button></form>')
    end
    return html("Results")
end)
assert(requestsMade[2] == "site.local/find?q=hello&go=search",
    "A valid single-field form must submit without confirmation")

requestsMade = runRich({
    key("s"), typed("site.local/long"),
    pos(51, 17),
    { kind = "event", fn = function()
        assert(find("Last line"))
        return { "mouse_up", 1, 51, 17 }
    end },
    pos(5, 5, "mouse_scroll"), pos(50, 1),
}, function()
    return html(string.rep("Line 1 <br>", 40) .. "Last line")
end)
assert(#requestsMade == 1)

requestsMade = runRich({
    key("s"), typed("site.local/styled"),
    { kind = "event", fn = function()
        local x, y = find("ABC Link")
        assert(x == 22, "Centered text must be positioned within the content width")
        assert(foregrounds[y][x] == 6 and foregrounds[y][x + 1] == 9
            and foregrounds[y][x + 2] == 6, "Styles must cascade, inherit, and restore after nested elements")
        assert(backgrounds[y][x] == 3 and backgrounds[y][x + 1] == 3)
        assert(foregrounds[y][x + 4] == 1, "Link CSS must override its inherited text color")
        local boldX, boldY = find("Bold")
        assert(boldX == 47 and foregrounds[boldY][boldX] == 8,
            "Right alignment and bold fallback must be applied")
        local italicX, italicY = find("Italic")
        local underlineX, underlineY = find("Under")
        assert(foregrounds[italicY][italicX] == 7 and foregrounds[underlineY][underlineX] == 6)
        local resetX, resetY = find("XY")
        assert(foregrounds[resetY][resetX] == 8 and foregrounds[resetY][resetX + 1] == 2,
            "Normal font weight must override inherited bold")
        local orderX, orderY = find("Order")
        assert(foregrounds[orderY][orderX] == 9,
            "Later matching rules must win and invalid declarations must be ignored")
        return { "mouse_click", 1, x + 5, y }
    end },
    { kind = "event", fn = function()
        local x, y = find("Destination")
        assert(x and foregrounds[y][x] == 2, "Styles must not leak into the next page")
        return { "mouse_click", 1, 50, 1 }
    end },
}, function(_, path)
    if path == "/next" then return html("Destination") end
    return html([[<head><style>
        .notice { color: red; }
        #special { color: yellow; }
        .notice { color: white; }
        .link { color: cyan; }
        .inline { color: white; }
        .order { color: white; }
        .order { color: red; color: invalid; }
        </style></head><p class="notice" id="special"
        style="text-align: center; background-color: #000">A<span class="inline" style="color: #cc4c4c">B</span>C
        <a class="link" href="/next"><span>Link</span></a></p><p style="text-align: right; font-weight: bold">Bold</p>
        <p style="font-style: italic">Italic</p><p style="text-decoration: underline">Under</p>
        <p style="font-weight: bold">X<span style="font-weight: normal">Y</span></p>
        <p class="order">Order</p>]])
end)
assert(requestsMade[2] == "site.local/next", "A centered styled link must remain clickable")

runRich({
    key("s"), typed("site.local/wrapped"),
    { kind = "event", fn = function()
        local x, y = find(string.rep("A", 50))
        assert(x == 1 and screen[y + 1][49] == "A" and screen[y + 1][50] == "A",
            "Each wrapped line must be independently aligned")
        return { "mouse_click", 1, 50, 1 }
    end },
}, function()
    return html('<style>p, .other { text-align: right }</style><p>'
        .. string.rep("A", 52) .. "</p>")
end)

runRich({
    key("s"), typed("site.local/emphasis"),
    { kind = "event", fn = function()
        local x, y = find("one two three")
        assert(foregrounds[y][x] == 8 and foregrounds[y][x + 4] == 2
            and foregrounds[y][x + 8] == 8, "Nested normal weight must restore the surrounding emphasis")
        local underX, underY = find("under")
        assert(foregrounds[underY][underX] == 6, "Underline tags must use the underline indicator")
        return { "mouse_click", 1, 50, 1 }
    end },
}, function()
    return html('<b>one <span style="font-weight: normal">two</span> three</b><p><u>under</u></p>')
end)

local styleInputs = { "site.local/styled", "quit" }
index, output = 0, {}
env.read = function()
    index = index + 1
    return assert(styleInputs[index], "Unexpected monochrome styling input")
end
env.wifi_http = { get = function() return html(
    '<style>p { text-align: right; color: red }</style><p>Mono</p>') end }
assert(load(source, "@web-browser.lua", "t", env))()
displayed = table.concat(output, "")
assert(displayed:find(string.rep(" ", 47) .. "Mono", 1, true),
    "Alignment must work without color support")
assert(not displayed:find("text-align", 1, true), "Stylesheets must not appear as page text")

print("Wi-Fi browser tests passed")
