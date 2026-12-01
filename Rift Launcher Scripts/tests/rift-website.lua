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

local websiteSource = readSource("Rift Launcher Scripts/server/rift-server-web.lua")
local jobsSource = readSource("Rift Launcher Scripts/server/rift-server-jobs.lua")
local jobsEnv = setmetatable({ os = { epoch = function() return 1000 end } }, { __index = _G })
local createJobs = assert(load(jobsSource, "@rift-server-jobs.lua", "t", jobsEnv))()
local jobs = createJobs({ jobs = {}, nextId = 1 }, function() return true end)
local createWebsite = assert(load(websiteSource, "@rift-server-web.lua", "t", _G))()
local routes, sessions, requests = {}, {}, {}
local rejectedAction
createWebsite(function(request)
    local body = request.body
    requests[#requests + 1] = body
    local id = request.fromWan .. "/" .. request.fromLan .. "/" .. body.riftSession
    if body.riftService == "rift_account_v1" then
        sessions[id] = body.username
        return 200, { type = "authenticated", username = body.username }
    end
    if not sessions[id] then return 200, { type = "error", message = "Sign in first." } end
    if body.type == rejectedAction then return 200, { type = "error", message = "Try again." } end
    if body.riftService == "rift_jobs_v1" then return 200, jobs(id, sessions[id], body) end
    if body.type == "get_catalog" or body.type == "get_provider_products" then
        return 200, { products = {
            { id = "abc", name = "Stone", price = 7, available = false, providerName = "alice" },
        } }
    elseif body.type == "my_orders" or body.type == "provider_list" then
        return 200, { orders = {} }
    elseif body.type == "list_categories" then
        return 200, { categories = { "Inbox", "Fun & Games" } }
    elseif body.type == "list" then
        return 200, { messages = { { id = 12, from = "bob", subject = "Hello", read = false } } }
    elseif body.type == "read" then
        return 200, { type = "message", message = { id = body.id, from = "bob", subject = "Hello", body = "Hi" } }
    elseif body.type == "balance" then
        return 200, { balance = 100 }
    end
    return 200, { type = "success" }
end)({
    get = function(_, path, handler) routes["GET " .. path] = handler end,
    post = function(_, path, handler) routes["POST " .. path] = handler end,
})

local request = {
    headers = { ["X-Rift-Web-Session"] = "web-alice" }, fromLan = "192.168.1.2",
    fromWan = "1.2.3.4", body = "action=login&username=alice&password=p",
}
local status, html, headers = routes["POST /"](request)
assert(status == 200 and headers["Content-Type"] == "text/html")
assert(html:find("Signed in as alice", 1, true))
assert(not html:find("Wi-Fi is not private or authenticated", 1, true))
request.body = "action=create_job&title=%3Cunsafe%3E&description=Build+a+house&reward=5&kind=request"
status, html = routes["POST /jobs"](request)
assert(status == 200 and html:find("Job saved.", 1, true) and html:find("&lt;unsafe&gt;", 1, true))
request.headers["X-Rift-Web-Session"] = "web-bob"
status, html = routes["GET /jobs"](request)
assert(html:find("Sign in first.", 1, true) and not html:find("&lt;unsafe&gt;", 1, true))

request.headers["X-Rift-Web-Session"] = "web-alice"
request.body = "action=place_order&productId=abc%2Cdef&quantity=2%2C3&deliveryAddress=home"
routes["POST /market"](request)
local placed
for _, entry in ipairs(requests) do
    if entry.type == "place_order" then placed = entry end
end
assert(placed and placed.items[1].productId == "abc" and placed.items[1].quantity == 2
    and placed.items[2].productId == "def" and placed.items[2].quantity == 3)
request.body = "action=send&to=bob&subject=Hello&body=Hi%26bye"
routes["POST /mail"](request)
local sent
for _, entry in ipairs(requests) do if entry.type == "send" then sent = entry end end
assert(sent and sent.to == "bob" and sent.body == "Hi&bye")
request.rawQuery = "category=Fun+%26+Games"
local previous = #requests
_, html = routes["GET /mail"](request)
assert(html:find('href="/mail?category=Fun+%26+Games"', 1, true))
assert(#requests == previous + 2 and requests[#requests].category == "Fun & Games")
request.body = "action=create_job&title=bad%Aq"
assert(routes["POST /jobs"](request) == 400)
request.body = "action=login&username=a&username=b"
assert(routes["POST /"](request) == 400)
request.headers = {}
_, html = routes["GET /jobs"](request)
assert(html:find("updated Rift Wi%-Fi Browser"))

request.headers["X-Rift-Web-Session"] = "web-alice"
request.rawQuery = ""
_, html = routes["GET /jobs"](request)
assert(html:find("Open jobs", 1, true) and not html:find("Completed work", 1, true))
assert(html:find("/jobs?view=manage&amp;jobId=", 1, true))
request.rawQuery = "view=post"
_, html = routes["GET /jobs"](request)
assert(html:find("Post a job", 1, true) and not html:find("Open jobs", 1, true))
request.body = "action=create_job&title=abc&description=x&reward=5&kind=offer"
_, html = routes["POST /jobs"](request)
assert(html:find('name="title" type="text" value="abc"', 1, true)
    and html:find('<option value="offer" selected>', 1, true))

request.rawQuery = ""
local before = #requests
_, html = routes["GET /market"](request)
assert(#requests == before + 1 and html:find("Stone", 1, true))
assert(html:find("/market?view=order&amp;productId=abc", 1, true)
    and not html:find("Payment address", 1, true))
request.rawQuery = "view=order&productId=abc"
_, html = routes["GET /market"](request)
assert(html:find('name="productId" type="text" value="abc"', 1, true)
    and html:find('name="quantity" type="text" value="1"', 1, true))
request.rawQuery = "view=product&productId=abc"
_, html = routes["GET /market"](request)
assert(html:find("Edit product", 1, true) and html:find('name="price" type="text" value="7"', 1, true)
    and html:find('<option value="no" selected>', 1, true))
request.rawQuery = "view=compose"
request.body = "action=send&to=bob&subject=Hello&body=Hi%26bye"
rejectedAction = "send"
_, html = routes["POST /mail"](request)
assert(html:find("Try again.", 1, true) and html:find('value="Hi&amp;bye"', 1, true))
rejectedAction = nil
request.rawQuery = ""
_, html = routes["GET /mail"](request)
assert(html:find("/mail?view=message&amp;id=12", 1, true))
request.rawQuery = "view=message&id=12"
before = #requests
_, html = routes["GET /mail"](request)
assert(#requests == before and html:find('name="id" type="text" value="12"', 1, true),
    "Opening the message view must not mark it as read")
request.body = "action=read&id=12"
_, html = routes["POST /mail"](request)
assert(html:find("From: bob", 1, true) and html:find("Move", 1, true)
    and html:find("Delete", 1, true))

local browserSource = readSource("Rift Launcher Scripts/apps/web-browser.lua")
local first = assert(browserSource:find("local function decodeEntities", 1, true))
local last = assert(browserSource:find("local current, body, links", first, true))
for modeIndex, rich in ipairs({ true, false }) do
    local env = setmetatable({
        rich = rich, colors = { white = 1, cyan = 2, lightGray = 3, yellow = 4 },
    }, { __index = _G })
    local render, layout = assert(load(browserSource:sub(first, last - 1)
        .. "\nreturn renderBody, layout", "@browser-render", "t", env))()
    for targetIndex, target in ipairs({
        { "/", "view=login" }, { "/", "view=register" }, { "/jobs", "view=board" },
        { "/jobs", "view=post" }, { "/jobs", "view=manage&jobId=42" },
        { "/mail", "view=compose" }, { "/mail", "view=message&id=12" },
        { "/market", "view=catalog" }, { "/market", "view=order&productId=abc" },
        { "/market", "view=provider_orders" }, { "/market", "view=product&productId=abc" },
        { "/casino", "" },
    }) do
        request.rawQuery = target[2]
        _, html = routes["GET " .. target[1]](request)
        local body, _, forms, _, styles = render(html, "text/html")
        for _, entry in ipairs(forms) do assert(not entry.error, target[1] .. ": " .. tostring(entry.error)) end
        for widthIndex, width in ipairs({ 25, 50 }) do
            local lines = layout(body, forms, width, styles)
            assert(#lines > 0, "The website must render on the Wi-Fi browser")
            for lineIndex, line in ipairs(lines) do
                assert(#line <= width, "Content must fit the terminal width")
            end
        end
    end
end

local screen, cursorX, cursorY = {}, 1, 1
local function clearScreen()
    screen = {}
    for row = 1, 19 do
        screen[row] = {}
        for column = 1, 51 do screen[row][column] = " " end
    end
end
clearScreen()
local function clickText(text, last)
    local foundX, foundY
    for row = 1, 19 do
        local line = table.concat(screen[row])
        local from = 1
        while true do
            local x = line:find(text, from, true)
            if not x then break end
            foundX, foundY = x, row
            if not last then return { "mouse_click", 1, x, row } end
            from = x + 1
        end
    end
    assert(foundX, "Missing browser control: " .. text)
    return { "mouse_click", 1, foundX, foundY }
end
local events = {
    function() return { "char", "r" } end,
    function() return clickText("Post") end,
    function() local hit = clickText("Title:"); hit[3] = hit[3] + 7; return hit end,
    function() local hit = clickText("Details:"); hit[3] = hit[3] + 9; return hit end,
    function() local hit = clickText("Reward:"); hit[3] = hit[3] + 8; return hit end,
    function() return clickText("Post", true) end,
    function()
        assert(clickText("Job saved."))
        return { "mouse_click", 1, 50, 1 }
    end,
}
local reads = { "rift.local/jobs", "Dig mine", "Dig a tunnel", "5 gems" }
local eventIndex, readIndex = 0, 0
local browserEnv = setmetatable({
    colors = { white = 1, orange = 2, magenta = 4, lightBlue = 8, yellow = 16, lime = 32,
        pink = 64, gray = 128, lightGray = 256, cyan = 512, purple = 1024, blue = 2048,
        brown = 4096, green = 8192, red = 16384, black = 32768 },
    term = {
        isColor = function() return true end, getSize = function() return 51, 19 end,
        setBackgroundColor = function() end, setTextColor = function() end,
        clear = clearScreen,
        clearLine = function() for column = 1, 51 do screen[cursorY][column] = " " end end,
        setCursorPos = function(x, y) cursorX, cursorY = x, y end,
        write = function(text)
            for index = 1, #text do
                if screen[cursorY] and cursorX >= 1 and cursorX <= 51 then
                    screen[cursorY][cursorX] = text:sub(index, index)
                end
                cursorX = cursorX + 1
            end
        end,
    },
    os = setmetatable({
        getComputerID = function() return 7 end, epoch = function() return 1000 end,
        pullEvent = function()
            eventIndex = eventIndex + 1
            return table.unpack(assert(events[eventIndex], "Unexpected browser event")())
        end,
    }, { __index = os }),
    read = function()
        readIndex = readIndex + 1
        return assert(reads[readIndex], "Unexpected browser prompt")
    end,
    wifi = { getIP = function() return "192.168.1.2" end },
    wifi_http = {
        get = function(_, path, options)
            local session = options.headers["X-Rift-Web-Session"]
            sessions["1.2.3.4/192.168.1.2/" .. session] = "alice"
            local pathname, query = path:match("^([^?]*)%??(.*)$")
            local code, response, responseHeaders = assert(routes["GET " .. pathname])({
                headers = options.headers, fromLan = "192.168.1.2", fromWan = "1.2.3.4", rawQuery = query,
            })
            return { status = code, ok = code == 200, body = response, headers = responseHeaders }
        end,
        post = function(_, path, body, options)
            local pathname, query = path:match("^([^?]*)%??(.*)$")
            local code, response, responseHeaders = assert(routes["POST " .. pathname])({
                headers = options.headers, fromLan = "192.168.1.2", fromWan = "1.2.3.4",
                rawQuery = query, body = body,
            })
            return { status = code, ok = code == 200, body = response, headers = responseHeaders }
        end,
    },
}, { __index = _G })
assert(load(browserSource, "@web-browser.lua", "t", browserEnv))()
assert(eventIndex == #events and readIndex == #reads)
local posted
for _, entry in ipairs(requests) do
    if entry.type == "create_job" and entry.title == "Dig mine" then posted = entry end
end
assert(posted and posted.description == "Dig a tunnel" and posted.reward == "5 gems")
print("Rift website tests passed")
