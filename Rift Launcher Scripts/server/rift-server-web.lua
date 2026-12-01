local function escape(value)
    return tostring(value or ""):gsub("&", "&amp;"):gsub("<", "&lt;")
        :gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&#39;")
end

local function decodeForm(body)
    if type(body) ~= "string" or #body > 8192 then return nil, "Invalid form body." end
    local fields = {}
    for pair in (body .. "&"):gmatch("(.-)&") do
        if pair ~= "" then
            local key, value = pair:match("^([^=]*)=(.*)$")
            if not key then return nil, "Invalid form field." end
            local function decode(text)
                text = text:gsub("+", " ")
                local position = 1
                while true do
                    local percent = text:find("%", position, true)
                    if not percent then break end
                    if not text:sub(percent + 1, percent + 2):match("^%x%x$") then return nil end
                    position = percent + 3
                end
                return (text:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
            end
            key, value = decode(key), decode(value)
            if not key or not value or key == "" or fields[key] ~= nil then
                return nil, "Invalid or repeated form field."
            end
            fields[key] = value
        end
    end
    return fields
end

local function encodeFormValue(value)
    return (value:gsub("[^%w%-_%.~]", function(char)
        if char == " " then return "+" end
        return string.format("%%%02X", char:byte())
    end))
end

local function createWebsite(dispatch)
    local navigation = '<div><a href="/">Home</a> | <a href="/jobs">Jobs</a> | '
        .. '<a href="/market">Market</a> | <a href="/mail">Mail</a> | '
        .. '<a href="/casino">Casino</a></div>'
    local style = "<style>.banner { color: white; background-color: cyan; }"
        .. ".section { color: cyan; } .muted { color: lightGray; }"
        .. ".notice { color: yellow; }</style>"
    local headers = { ["Content-Type"] = "text/html" }

    local function page(title, content)
        return "<head><title>" .. escape(title) .. "</title></head>" .. style
            .. '<h1 class="banner">' .. escape(title) .. "</h1>" .. navigation .. content
    end

    local function section(title)
        return '<h2 class="section">' .. escape(title) .. "</h2>"
    end

    local function tabs(entries)
        local links = {}
        for _, entry in ipairs(entries) do
            links[#links + 1] = '<a href="' .. escape(entry[2]) .. '">' .. escape(entry[1]) .. "</a>"
        end
        return "<div>" .. table.concat(links, " | ") .. "</div>"
    end

    local function input(name, label, kind, value)
        return "<div>" .. escape(label) .. ': <input name="' .. name .. '" type="'
            .. (kind or "text") .. '" value="' .. escape(value) .. '"></div>'
    end

    local function form(path, action, fields, label)
        return '<form method="post" action="' .. escape(path) .. '">'
            .. (action and ('<input type="hidden" name="action" value="' .. action .. '">') or "")
            .. fields .. "<div><button>" .. escape(label) .. "</button></div></form>"
    end

    local function hidden(name, value)
        return '<input type="hidden" name="' .. name .. '" value="' .. escape(value) .. '">'
    end

    local function selectField(name, label, options, selected)
        local parts = { "<div>" .. escape(label) .. ': <select name="' .. name .. '">' }
        for _, option in ipairs(options) do
            parts[#parts + 1] = '<option value="' .. option[1] .. '"'
                .. (option[1] == selected and " selected" or "") .. ">" .. escape(option[2]) .. "</option>"
        end
        parts[#parts + 1] = "</select></div>"
        return table.concat(parts)
    end

    local function queryFor(request, validViews, defaultView)
        local query, err = decodeForm(request.rawQuery or "")
        if not query then return nil, err end
        query.view = query.view or defaultView
        if not validViews[query.view] then return nil, "Unknown page. Use the navigation links." end
        return query
    end

    local function call(request, protocol, payload)
        local session
        for key, value in pairs(type(request.headers) == "table" and request.headers or {}) do
            if type(key) == "string" and key:lower() == "x-rift-web-session" then session = value end
        end
        if type(session) ~= "string" or not session:match("^[%w%-]+$") or #session > 64 then
            return nil, "Open this page in an updated Rift Wi-Fi Browser."
        end
        payload.riftSession, payload.riftService = session, protocol
        local status, response = dispatch({
            fromLan = request.fromLan, fromWan = request.fromWan, body = payload,
        })
        if status ~= 200 or type(response) ~= "table" then
            return nil, "Rift service request failed (HTTP " .. tostring(status) .. ")."
        end
        if response.type == "error" then return nil, response.message or "The request failed." end
        return response
    end

    local protocols = {
        account = "rift_account_v1", jobs = "rift_jobs_v1", market = "order_system_v1",
        mail = "rift_mail_v1", casino = "rift_casino_wallet_v1",
    }

    local function run(request, service, payload)
        return call(request, protocols[service], payload)
    end

    local function message(text)
        return text and ('<p class="notice">' .. escape(text) .. "</p>") or ""
    end

    local function accountPage(request, fields)
        local query, queryError = queryFor(request, { login = true, register = true }, "login")
        if not query then return page("Rift Network", message(queryError)) end
        local notice
        if fields then
            if fields.action ~= "login" and fields.action ~= "register" and fields.action ~= "logout" then
                notice = "Unknown account action."
            else
                local result, err = run(request, "account", {
                    type = fields.action, username = fields.username, password = fields.password,
                })
                notice = result and (result.username and ("Signed in as " .. result.username .. ".")
                    or "Signed out.") or err
            end
        end
        local credentials = input("username", "Username") .. input("password", "Password", "password")
        return page("Rift Network", message(notice)
            .. '<div class="muted">YOUR RIFT ACCOUNT</div>'
            .. tabs({ { "Sign in", "/?view=login" }, { "Register", "/?view=register" } })
            .. section(query.view == "register" and "Create account" or "Sign in")
            .. form("/?view=" .. query.view, query.view, credentials,
                query.view == "register" and "Register" or "Sign in")
            .. form("/", "logout", "", "Sign out"))
    end

    local function jobsPage(request, fields)
        local query, queryError = queryFor(request,
            { board = true, mine = true, post = true, manage = true }, "board")
        if not query then return page("Rift Jobs", message(queryError)) end
        local notice, failed
        if fields then
            local actions = {
                create_job = true, claim_job = true, submit_job = true, approve_job = true,
                revise_job = true, withdraw_claim = true, cancel_job = true,
            }
            if not actions[fields.action] then notice = "Unknown Jobs action."
            else
                local result, err = run(request, "jobs", {
                    type = fields.action, jobId = tonumber(fields.jobId), title = fields.title,
                    description = fields.description, reward = fields.reward, kind = fields.kind,
                    submission = fields.submission, note = fields.note,
                })
                notice, failed = result and ("Job saved." .. (result.job and (" #" .. result.job.id) or ""))
                    or err, not result
            end
        end
        local content = message(notice) .. '<div class="muted">JOBS / WORK AND SERVICES</div>'
            .. tabs({ { "Board", "/jobs?view=board" }, { "My jobs", "/jobs?view=mine" },
                { "Post", "/jobs?view=post" }, { "Manage", "/jobs?view=manage" } })
        local function listing(title, jobs)
            local out = { section(title) }
            if #jobs == 0 then out[#out + 1] = '<p class="muted">No jobs to show.</p>' end
            for _, job in ipairs(jobs or {}) do
                out[#out + 1] = '<p><strong>' .. escape(job.title) .. "</strong>  #" .. escape(job.id)
                    .. "<br>" .. escape(job.kind or "request") .. " / " .. escape(job.status)
                    .. " / by " .. escape(job.posterName)
                    .. "<br>Reward: " .. escape(job.reward) .. "<br>" .. escape(job.description)
                    .. (job.claimantName and ("; Claimant: " .. escape(job.claimantName)) or "")
                    .. (job.submission and ("<br>Submission: " .. escape(job.submission)) or "")
                    .. (job.reviewNote and ("<br>Revision: " .. escape(job.reviewNote)) or "")
                    .. '<br><a href="/jobs?view=manage&amp;jobId=' .. encodeFormValue(tostring(job.id))
                    .. '">Manage job</a></p>'
            end
            return table.concat(out)
        end
        if query.view == "board" or query.view == "mine" then
            local result, err = run(request, "jobs",
                { type = query.view == "board" and "list_jobs" or "my_jobs" })
            content = content .. (result and listing(query.view == "board" and "Open jobs" or "My jobs",
                result.jobs or {}) or message(err))
        elseif query.view == "post" then
            content = content .. section("Post a job")
            .. form("/jobs?view=post", "create_job",
                input("title", "Title", nil, failed and fields.title)
                .. input("description", "Details", nil, failed and fields.description)
                .. input("reward", "Reward", nil, failed and fields.reward)
                .. '<div>Kind: <select name="kind"><option value="request">Request</option>'
                .. '<option value="offer"' .. (failed and fields.kind == "offer" and " selected" or "")
                .. '>Offer</option></select></div>', "Post")
        else
            content = content .. section("Manage a job")
                .. '<p class="muted">Choose an action. Work and revision notes are only needed for those actions.</p>'
                .. form("/jobs?view=manage", nil,
                    input("jobId", "Job number", nil, (failed and fields.jobId) or query.jobId)
                    .. selectField("action", "Action", {
                        { "claim_job", "Claim" }, { "submit_job", "Submit work" },
                        { "approve_job", "Approve" }, { "revise_job", "Request revision" },
                        { "withdraw_claim", "Withdraw claim" }, { "cancel_job", "Cancel job" },
                    }, failed and fields.action)
                    .. input("submission", "Completed work", nil, failed and fields.submission)
                    .. input("note", "Revision note", nil, failed and fields.note), "Continue")
        end
        return page("Rift Jobs", content)
    end

    local function mailPage(request, fields)
        local query, queryError = queryFor(request,
            { inbox = true, compose = true, folders = true, message = true }, "inbox")
        if not query then return page("Rift Mail", message(queryError)) end
        local notice, selected, failed
        if fields then
            local actions = { send = true, create_category = true, move = true, read = true, delete = true }
            if not actions[fields.action] then notice = "Unknown Mail action."
            else
                local result, err = run(request, "mail", {
                    type = fields.action, id = tonumber(fields.id), to = fields.to,
                    subject = fields.subject, body = fields.body, category = fields.category,
                })
                if not result then notice, failed = err, true
                elseif result.type == "message" then selected = result.message
                else
                    notice = ({ send = "Message sent.", create_category = "Folder created.",
                        move = "Message moved.", delete = "Message deleted." })[fields.action]
                        or "Mail action completed."
                end
            end
        end
        local category = query.category or "Inbox"
        local content = message(notice) .. '<div class="muted">MAIL / YOUR RIFT INBOX</div>'
            .. tabs({ { "Inbox", "/mail" }, { "Compose", "/mail?view=compose" },
                { "Folders", "/mail?view=folders" }, { "Messages", "/mail?view=message" } })
        if selected then
            content = content .. section("Message #" .. tostring(selected.id)) .. "<p>From: "
                .. escape(selected.from) .. "<br>Subject: " .. escape(selected.subject)
                .. "<br>" .. escape(selected.body):gsub("\n", "<br>") .. "</p>"
        end
        if query.view == "inbox" then
            local categories, err = run(request, "mail", { type = "list_categories" })
            if not categories then return page("Rift Mail", content .. message(err)) end
            content = content .. "<div>Folder: "
            for _, name in ipairs(categories.categories or {}) do
                content = content .. '<a href="/mail?category=' .. encodeFormValue(name) .. '">'
                    .. escape(name) .. "</a> "
            end
            content = content .. "</div>"
            local inbox, inboxError = run(request, "mail", { type = "list", category = category })
            content = content .. section(category)
            if inbox then
                if #(inbox.messages or {}) == 0 then
                    content = content .. '<p class="muted">No messages in this folder.</p>'
                end
                for _, item in ipairs(inbox.messages or {}) do
                    content = content .. '<p><a href="/mail?view=message&amp;id='
                        .. encodeFormValue(tostring(item.id)) .. '">' .. escape(item.subject) .. "</a>"
                        .. (item.read and "" or " (unread)") .. "<br>From: " .. escape(item.from) .. "</p>"
                end
            else content = content .. message(inboxError) end
        elseif query.view == "compose" then
            content = content .. section("Compose")
                .. form("/mail?view=compose", "send", input("to", "To", nil, failed and fields.to)
                    .. input("subject", "Subject", nil, failed and fields.subject)
                    .. input("body", "Message", nil, failed and fields.body), "Send")
        elseif query.view == "folders" then
            local categories, err = run(request, "mail", { type = "list_categories" })
            content = content .. section("Folders")
            if categories then
                for _, name in ipairs(categories.categories or {}) do
                    content = content .. '<div><a href="/mail?category=' .. encodeFormValue(name) .. '">'
                        .. escape(name) .. "</a></div>"
                end
            else content = content .. message(err) end
            content = content .. form("/mail?view=folders", "create_category",
                input("category", "New folder"), "Create folder")
        else
            local id = selected and tostring(selected.id) or (failed and fields.id) or query.id
            if not selected then
                content = content .. section("Open a message")
                    .. form("/mail?view=message", "read", input("id", "Message number", nil, id), "Read")
            else
                content = content .. form("/mail?view=message", "move",
                    hidden("id", id) .. input("category", "Destination folder"), "Move")
                    .. form("/mail?view=message", "delete", hidden("id", id), "Delete")
            end
        end
        return page("Rift Mail", content)
    end

    local function marketPage(request, fields)
        local query, queryError = queryFor(request, {
            catalog = true, order = true, orders = true, provider = true, product = true,
            provider_orders = true,
        }, "catalog")
        if not query then return page("Rift Market", message(queryError)) end
        local notice, failed
        if fields then
            local payload = { type = fields.action }
            if fields.action == "place_order" then
                payload.deliveryAddress = fields.deliveryAddress
                payload.items = {}
                local ids, quantities = {}, {}
                for value in ((fields.productId or "") .. ","):gmatch("(.-),") do
                    ids[#ids + 1] = value:match("^%s*(.-)%s*$")
                end
                for value in ((fields.quantity or "") .. ","):gmatch("(.-),") do
                    quantities[#quantities + 1] = value:match("^%s*(.-)%s*$")
                end
                if #ids ~= #quantities or #ids > 50 then
                    payload, notice = nil, "Enter one quantity for each product (up to 50)."
                else
                    for index, id in ipairs(ids) do
                        payload.items[#payload.items + 1] = { productId = id, quantity = tonumber(quantities[index]) }
                    end
                end
            elseif fields.action == "complete_order" or fields.action == "get_order"
                or fields.action == "set_status" then
                payload.orderId, payload.status = tonumber(fields.orderId), fields.status
            elseif fields.action == "set_provider_address" then payload.address = fields.address
            elseif fields.action == "publish_product" then
                payload.product = { id = fields.productId ~= "" and fields.productId or nil,
                    name = fields.name, price = tonumber(fields.price), available = fields.available == "yes" }
            else payload = nil end
            if not payload then notice, failed = notice or "Unknown Market action.", true
            else
                local result, err = run(request, "market", payload)
                if not result then notice, failed = err, true
                elseif result.order then
                    local order = result.order
                    notice = "Order #" .. tostring(order.id) .. ": " .. tostring(order.status)
                        .. ", total " .. tostring(order.total) .. ", pay " .. tostring(order.providerAddress or "")
                elseif result.product then notice = "Product saved: " .. tostring(result.product.name)
                else notice = "Market action completed." end
            end
        end
        local content = message(notice) .. '<div class="muted">MARKET / ORDER DESK</div>'
            .. tabs({ { "Catalog", "/market?view=catalog" }, { "Order", "/market?view=order" },
                { "My orders", "/market?view=orders" }, { "Provider", "/market?view=provider" } })
        if query.view == "catalog" then
            local catalog, err = run(request, "market", { type = "get_catalog" })
            content = content .. section("Available products")
            if not catalog then content = content .. message(err)
            else
                if #(catalog.products or {}) == 0 then
                    content = content .. '<p class="muted">No products are listed yet.</p>'
                end
                for _, product in ipairs(catalog.products or {}) do
                    content = content .. "<p><strong>" .. escape(product.name) .. "</strong> / "
                        .. escape(product.price) .. "<br>By " .. escape(product.providerName)
                        .. "<br>ID: " .. escape(product.id)
                        .. '<br><a href="/market?view=order&amp;productId='
                        .. encodeFormValue(tostring(product.id)) .. '">Order</a></p>'
                end
            end
        elseif query.view == "order" then
            content = content .. section("Place an order")
                .. '<p class="muted">For multiple products, enter matching comma-separated IDs and quantities. '
                .. 'Order from one provider at a time.</p>'
                .. form("/market?view=order", "place_order",
                    input("productId", "Product IDs", nil, (failed and fields.productId) or query.productId)
                    .. input("quantity", "Quantities", nil, (failed and fields.quantity) or (query.productId and "1"))
                    .. input("deliveryAddress", "Delivery address", nil, failed and fields.deliveryAddress),
                    "Place order")
        elseif query.view == "orders" or query.view == "provider_orders" or query.view == "provider" then
            local kind = query.view == "orders" and "my_orders"
                or query.view == "provider_orders" and "provider_list" or "get_provider_products"
            local result, listError = run(request, "market", { type = kind })
            content = content .. section(query.view == "orders" and "My orders"
                or query.view == "provider_orders" and "Provider orders" or "My products")
            if query.view ~= "orders" then
                content = content .. tabs({ { "Products", "/market?view=provider" },
                    { "New product", "/market?view=product" },
                    { "Orders", "/market?view=provider_orders" } })
            end
            if result then
                local items = result.orders or result.products or {}
                if #items == 0 then content = content .. '<p class="muted">Nothing to show yet.</p>' end
                for _, item in ipairs(items) do
                    content = content .. "<p><strong>" .. escape(item.name or ("Order #" .. tostring(item.id)))
                        .. "</strong>" .. (item.name and ("<br>ID: " .. escape(item.id)) or "")
                        .. (item.status and ("<br>Status: " .. escape(item.status)) or "")
                        .. (item.total and (" - total " .. escape(item.total)) or "")
                        .. (item.deliveryAddress and ("; delivery " .. escape(item.deliveryAddress)) or "")
                        .. (item.providerAddress and ("; payment " .. escape(item.providerAddress)) or "")
                        .. (item.price and ("; price " .. escape(item.price)) or "")
                        .. (item.available == false and "; unavailable" or "")
                    if query.view == "provider" then
                        content = content .. '<br><a href="/market?view=product&amp;productId='
                            .. encodeFormValue(tostring(item.id)) .. '">Edit product</a>'
                    end
                    for _, line in ipairs(item.items or {}) do
                        content = content .. "<br>" .. escape(line.quantity) .. " x " .. escape(line.name)
                            .. " - " .. escape(line.lineTotal)
                    end
                    content = content .. "</p>"
                end
            else content = content .. message(listError) end
            if query.view == "orders" then
                content = content .. section("Track or complete")
                    .. form("/market?view=orders", "get_order", input("orderId", "Order number"), "Check order")
                    .. form("/market?view=orders", "complete_order",
                        input("orderId", "Order number"), "Complete order")
            elseif query.view == "provider" then
                content = content .. section("Payment address")
                    .. form("/market?view=provider", "set_provider_address", input("address", "Payment address"),
                        "Save address")
            else
                content = content .. section("Update order")
                    .. form("/market?view=provider_orders", "set_status", input("orderId", "Order number")
                        .. '<div>Status: <select name="status"><option value="preparing">Preparing</option>'
                        .. '<option value="completed">Completed</option><option value="cancelled">Cancelled</option>'
                        .. '</select></div>', "Update order")
            end
        else
            local product
            if failed and fields.action == "publish_product" then
                product = { id = fields.productId, name = fields.name, price = fields.price,
                    available = fields.available == "yes" }
            elseif query.productId and query.productId ~= "" then
                local result, err = run(request, "market", { type = "get_provider_products" })
                if not result then return page("Rift Market", content .. message(err)) end
                for _, item in ipairs(result.products or {}) do
                    if item.id == query.productId then product = item; break end
                end
                if not product then return page("Rift Market", content .. message("Product not found.")) end
            end
            content = content .. section(product and product.id and product.id ~= "" and "Edit product" or "New product")
                .. form("/market?view=product", "publish_product",
                    input("productId", "Product ID (blank for new)", nil, product and product.id)
                    .. input("name", "Name", nil, product and product.name)
                    .. input("price", "Price", nil, product and product.price)
                    .. '<div>Available: <select name="available"><option value="yes"'
                    .. (product and not product.available and "" or " selected") .. '>Yes</option>'
                    .. '<option value="no"' .. (product and not product.available and " selected" or "")
                    .. '>No</option></select></div>', "Save product")
        end
        return page("Rift Market", content)
    end

    local transactionSequence = 0
    local function casinoPage(request, fields)
        local notice
        if fields then
            if fields.action ~= "rebuy" then notice = "Unknown Casino action."
            else
                transactionSequence = transactionSequence + 1
                local result, err = run(request, "casino", {
                    type = "rebuy",
                    requestId = "web-" .. tostring(os.epoch("utc")) .. "-" .. transactionSequence,
                })
                notice = result and "Rebuy completed." or err
            end
        end
        local wallet, err = run(request, "casino", { type = "balance" })
        return page("Rift Casino", message(notice) .. '<div class="muted">CASINO / RIFT ACCOUNT WALLET</div>'
            .. section("Your bankroll") .. (wallet
            and ("<p>Balance: " .. escape(wallet.balance) .. " chips.</p>"
                .. form("/casino", "rebuy", "", "Rebuy"))
            or message(err))
            .. section("Games") .. "<p>Play Blackjack and Texas Hold'em in the Casino app.</p>")
    end

    local pages = { ["/"] = accountPage, ["/jobs"] = jobsPage, ["/market"] = marketPage,
        ["/mail"] = mailPage, ["/casino"] = casinoPage }
    return function(server)
        for path, render in pairs(pages) do
            server:get(path, function(request) return 200, render(request), headers end)
            server:post(path, function(request)
                local fields, err = decodeForm(request.body)
                if not fields then return 400, page("Invalid form", message(err)), headers end
                return 200, render(request, fields), headers
            end)
        end
    end
end

return createWebsite
