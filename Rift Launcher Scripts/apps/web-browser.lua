local accent = colors.cyan
if type(launcherTheme) == "table" and type(launcherTheme.accent) == "number" then
    accent = launcherTheme.accent
end
if not term.isColor() then accent = colors.white end
local rich = term.isColor()
local function pick(color, fallback) return rich and color or fallback end

local browserHttp = wifi_http
if type(browserHttp) ~= "table" or type(browserHttp.get) ~= "function" then
    printError("Wi-Fi HTTP is unavailable. Install or update the Wi-Fi Router mod.")
    return
end

local function parseAddress(input, current)
    input = input:match("^%s*(.-)%s*$")
    if input == "" then return nil, "Enter a Wi-Fi domain or WAN address." end
    if input:match("^[%a][%w+.-]*:") and not input:lower():match("^wifi://") then
        return nil, "Only Wi-Fi addresses are supported."
    end
    local absolute = input:lower():match("^wifi://") or input:sub(1, 2) == "//"
    input = input:gsub("^[Ww][Ii][Ff][Ii]://", "")
    if input:sub(1, 2) == "//" then input = input:sub(3) end
    input = input:match("^[^#]*")
    local host, path
    if current and not absolute then
        host = current.host
        if input == "" then
            path = current.path
        elseif input:sub(1, 1) == "/" then
            path = input
        elseif input:sub(1, 1) == "?" then
            path = current.path:match("^[^?]*") .. input
        else
            local directory = current.path:match("^[^?]*"):match("^(.*)/") or ""
            path = directory .. "/" .. input
        end
    else
        host, path = input:match("^([^/?]+)(.*)$")
    end
    if not host or not host:match("^[%w.-]+$") then
        return nil, "Invalid Wi-Fi domain or WAN address."
    end
    if path == "" then path = "/" end
    if path:sub(1, 1) == "?" then path = "/" .. path end
    local pathname, query = path:match("^([^?]*)(.*)$")
    local parts = {}
    for part in pathname:gmatch("[^/]+") do
        if part == ".." then
            table.remove(parts)
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    local normalized = "/" .. table.concat(parts, "/")
    if pathname:sub(-1) == "/" and normalized ~= "/" then normalized = normalized .. "/" end
    return { host = host:lower(), path = normalized .. query }
end

local function decodeEntities(text)
    local entities = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
    return (text:gsub("&(#?[%w]+);", function(entity)
        if entities[entity] then return entities[entity] end
        local decimal = entity:match("^#(%d+)$")
        local hex = entity:match("^#[xX](%x+)$")
        local number = decimal and tonumber(decimal) or (hex and tonumber(hex, 16))
        if number and number > 0 and number <= 0x10ffff
            and not (number >= 0xd800 and number <= 0xdfff) then
            if number < 32 or number == 127 then return " " end
            if number <= 0x7f then return string.char(number) end
            if number <= 0x7ff then
                return string.char(0xc0 + math.floor(number / 64), 0x80 + number % 64)
            end
            if number <= 0xffff then
                return string.char(0xe0 + math.floor(number / 4096),
                    0x80 + math.floor(number / 64) % 64, 0x80 + number % 64)
            end
            return string.char(0xf0 + math.floor(number / 262144),
                0x80 + math.floor(number / 4096) % 64,
                0x80 + math.floor(number / 64) % 64, 0x80 + number % 64)
        end
        return "&" .. entity .. ";"
    end))
end

local function attributes(text)
    local result, position = {}, 1
    while position <= #text do
        local _, spaces = text:find("^[%s/]*", position)
        position = spaces + 1
        local start, finish, name = text:find("^([%w_:.-]+)", position)
        if not start then break end
        position = finish + 1
        local _, afterSpaces = text:find("^%s*", position)
        position = afterSpaces + 1
        local value = true
        if text:sub(position, position) == "=" then
            position = position + 1
            _, afterSpaces = text:find("^%s*", position)
            position = afterSpaces + 1
            local quote = text:sub(position, position)
            if quote == '"' or quote == "'" then
                local closing = text:find(quote, position + 1, true)
                if not closing then return nil end
                value = text:sub(position + 1, closing - 1)
                position = closing + 1
            else
                value = text:sub(position):match("^([^%s>]+)")
                if not value then return nil end
                position = position + #value
            end
            value = decodeEntities(value)
        end
        name = name:lower()
        if result[name] == nil then result[name] = value end
    end
    return result
end

local function parseForm(rawAttributes, content)
    local attrs = attributes(rawAttributes)
    if not attrs then return { error = "Invalid form attributes." } end
    local form = {
        fields = {}, buttons = {}, widgets = {}, spans = {},
        action = attrs.action or "", method = attrs.method or "get",
    }
    if type(form.action) ~= "string" or type(form.method) ~= "string" then
        form.error = "Invalid form action or method."
        return form
    end
    form.method = form.method:lower()
    if form.method ~= "get" and form.method ~= "post" then
        form.error = "Only GET and POST forms are supported."
    elseif attrs.enctype and (type(attrs.enctype) ~= "string"
        or attrs.enctype:lower() ~= "application/x-www-form-urlencoded") then
        form.error = "Only URL-encoded forms are supported."
    elseif attrs["accept-charset"] and (type(attrs["accept-charset"]) ~= "string"
        or attrs["accept-charset"]:lower() ~= "utf-8") then
        form.error = "Only UTF-8 form encoding is supported."
    elseif attrs.novalidate then
        form.error = "The novalidate form attribute is not supported."
    end
    local lower, position = content:lower(), 1
    while true do
        local start, finish, tag, raw = lower:find("<%s*([%a][%w]*)%s*([^>]*)>", position)
        if not start then break end
        raw = content:sub(finish - #raw, finish - 1)
        position = finish + 1
        if tag == "fieldset" then
            form.error = "Fieldsets are not supported."
            break
        end
        if tag == "input" or tag == "textarea" or tag == "select" or tag == "button" then
            local field = attributes(raw)
            if not field then form.error = "Invalid form control."; break end
            local inner = ""
            if tag ~= "input" then
                local closeStart, closeEnd = lower:find("</%s*" .. tag .. "%s*>", position)
                if not closeStart then form.error = "Unclosed " .. tag .. " control."; break end
                inner = content:sub(position, closeStart - 1)
                position = closeEnd + 1
            end
            local span = { first = start, last = position - 1 }
            form.spans[#form.spans + 1] = span
            local function addWidget(widget)
                form.widgets[#form.widgets + 1] = widget
                span.widget = #form.widgets
            end
            if not field.disabled then
                local kind = field.type or (tag == "button" and "submit" or "text")
                if type(kind) ~= "string" then form.error = "Invalid input type."; break end
                kind = tag == "input" and kind:lower() or tag
                if tag == "button" then kind = (field.type or "submit"):lower() end
                if kind == "submit" then
                    if field.form or field.formaction or field.formmethod or field.formenctype
                        or field.formnovalidate then
                        form.error = "Unsupported submit button attributes."; break
                    end
                    if (field.name ~= nil and type(field.name) ~= "string")
                        or (field.value ~= nil and type(field.value) ~= "string") then
                        form.error = "Invalid submit button."; break
                    end
                    local label = tag == "button" and decodeEntities(inner:gsub("<[^>]*>", ""))
                        or (field.value or "Submit")
                    form.buttons[#form.buttons + 1] = {
                        name = field.name, value = field.value or "", label = label,
                    }
                    addWidget({ kind = "submit", button = form.buttons[#form.buttons] })
                elseif kind ~= "button" and kind ~= "reset" then
                    if kind ~= "text" and kind ~= "password" and kind ~= "hidden"
                        and kind ~= "checkbox" and kind ~= "radio"
                        and kind ~= "textarea" and kind ~= "select" then
                        form.error = "Unsupported form control: " .. kind
                        break
                    end
                    if field.name ~= nil and type(field.name) ~= "string" then
                        form.error = "Invalid form field name."; break
                    end
                    if field.name and field.name ~= "" then
                        local entry = {
                            kind = kind, name = field.name, required = field.required ~= nil,
                            value = field.value or ((kind == "checkbox" or kind == "radio") and "on" or ""),
                            checked = field.checked ~= nil,
                            readonly = field.readonly ~= nil
                                and (kind == "text" or kind == "password" or kind == "textarea"),
                        }
                        if field.pattern or field.minlength or field.maxlength or field.min or field.max
                            or field.step or field.form or field.formaction or field.formmethod then
                            form.error = "Unsupported form control constraints."; break
                        end
                        if type(entry.value) ~= "string" then
                            form.error = "Invalid form field value."; break
                        end
                        if kind == "textarea" then
                            entry.value = decodeEntities(inner)
                            if entry.value:find("[\r\n]") then
                                form.error = "Multiline textarea defaults are not supported."; break
                            end
                        end
                        if kind == "select" then
                            if field.multiple then form.error = "Multiple selection is not supported."; break end
                            if inner:lower():find("<%s*optgroup[%s>]") then
                                form.error = "Option groups are not supported."; break
                            end
                            entry.options = {}
                            for optionRaw, label in inner:gmatch("<[Oo][Pp][Tt][Ii][Oo][Nn]%s*([^>]*)>(.-)</[Oo][Pp][Tt][Ii][Oo][Nn]%s*>") do
                                local option = attributes(optionRaw)
                                if not option then form.error = "Invalid select option."; break end
                                if not option.disabled then
                                    local text = decodeEntities(label:gsub("<[^>]*>", "")):match("^%s*(.-)%s*$")
                                    local value = option.value or text
                                    if type(value) ~= "string" then form.error = "Invalid select value."; break end
                                    entry.options[#entry.options + 1] = { label = text, value = value }
                                    if option.selected then entry.selected = #entry.options end
                                end
                            end
                            if #entry.options == 0 then form.error = form.error or "Select has no supported options." end
                        end
                        if kind == "radio" then
                            local group
                            for _, existing in ipairs(form.fields) do
                                if existing.kind == "radio" and existing.name == entry.name then
                                    group = existing
                                    break
                                end
                            end
                            if not group then
                                group = { kind = "radio", name = entry.name, options = {}, required = false }
                                form.fields[#form.fields + 1] = group
                            end
                            group.required = group.required or entry.required
                            group.options[#group.options + 1] = { label = entry.value, value = entry.value }
                            if entry.checked then group.selected = #group.options end
                            addWidget({ kind = "radio", field = group, option = #group.options })
                        else
                            form.fields[#form.fields + 1] = entry
                            if kind ~= "hidden" then addWidget({ kind = kind, field = entry }) end
                        end
                    end
                end
            end
        end
    end
    return form
end

local function cssColor(value)
    local names = {
        white = "white", orange = "orange", magenta = "magenta", lightblue = "lightBlue",
        yellow = "yellow", lime = "lime", pink = "pink", gray = "gray", grey = "gray",
        lightgray = "lightGray", lightgrey = "lightGray", cyan = "cyan", purple = "purple",
        blue = "blue", brown = "brown", green = "green", red = "red", black = "black",
    }
    value = value:lower():gsub("%s+", "")
    if names[value] then return colors[names[value]] end
    local hex = value:match("^#(%x%x%x)$")
    if hex then
        hex = hex:sub(1, 1):rep(2) .. hex:sub(2, 2):rep(2) .. hex:sub(3, 3):rep(2)
    else
        hex = value:match("^#(%x%x%x%x%x%x)$")
    end
    if not hex then return nil end
    local red, green, blue = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16),
        tonumber(hex:sub(5, 6), 16)
    local palette = {
        { "white", 240, 240, 240 }, { "orange", 242, 178, 51 }, { "magenta", 229, 127, 216 },
        { "lightBlue", 153, 178, 242 }, { "yellow", 222, 222, 108 }, { "lime", 127, 204, 25 },
        { "pink", 242, 178, 204 }, { "gray", 76, 76, 76 }, { "lightGray", 153, 153, 153 },
        { "cyan", 76, 153, 178 }, { "purple", 178, 102, 229 }, { "blue", 51, 102, 204 },
        { "brown", 127, 102, 76 }, { "green", 87, 166, 78 }, { "red", 204, 76, 76 },
        { "black", 17, 17, 17 },
    }
    local closest, distance
    for _, entry in ipairs(palette) do
        if colors[entry[1]] then
            local difference = (red - entry[2]) ^ 2 + (green - entry[3]) ^ 2 + (blue - entry[4]) ^ 2
            if not distance or difference < distance then
                closest, distance = colors[entry[1]], difference
            end
        end
    end
    return closest
end

local function cssDeclarations(text)
    local declarations = {}
    for part in text:gmatch("[^;]+") do
        local name, value = part:match("^%s*([%w-]+)%s*:%s*(.-)%s*$")
        if name then
            name, value = name:lower(), value:lower()
            local property, parsed
            if name == "color" or name == "background-color" then
                property = name == "color" and "foreground" or "background"
                parsed = cssColor(value)
            elseif name == "text-align" and (value == "left" or value == "center" or value == "right") then
                property, parsed = "align", value
            elseif name == "font-weight" and (value == "normal" or value == "bold"
                or value:match("^[1-9]00$")) then
                property, parsed = "bold", value == "bold" or (tonumber(value) or 0) >= 600
            elseif name == "font-style" and (value == "normal" or value == "italic" or value == "oblique") then
                property, parsed = "italic", value ~= "normal"
            elseif name == "text-decoration" and (value == "none" or value == "underline") then
                property, parsed = "underline", value == "underline"
            end
            if property and parsed ~= nil then declarations[property] = parsed end
        end
    end
    return declarations
end

local function cssRules(body)
    local rules = {}
    for source in body:gmatch("<[Ss][Tt][Yy][Ll][Ee][^>]*>(.-)</[Ss][Tt][Yy][Ll][Ee]%s*>") do
        local sheet = source:gsub("/%*.-%*/", "")
        for selectors, declarations in sheet:gmatch("([^{}]+){([^{}]*)}") do
            local properties = cssDeclarations(declarations)
            for rawSelector in selectors:gmatch("[^,]+") do
                local selector = rawSelector:match("^%s*(.-)%s*$")
                local kind, name = selector:match("^([.#])([%w_-]+)$")
                if kind then
                    rules[#rules + 1] = {
                        kind = kind, name = name, specificity = kind == "#" and 100 or 10,
                        properties = properties,
                    }
                elseif selector == "*" or selector:match("^[%a][%w-]*$") then
                    rules[#rules + 1] = {
                        kind = "tag", name = selector:lower(), specificity = selector == "*" and 0 or 1,
                        properties = properties,
                    }
                end
            end
        end
    end
    return rules
end

local function elementStyle(parent, tag, attrs, rules)
    local result, weights, changed = {}, {}, false
    for key, value in pairs(parent or {}) do result[key] = value end
    local function apply(properties, specificity)
        for key, value in pairs(properties) do
            if not weights[key] or specificity >= weights[key] then
                result[key], weights[key], changed = value, specificity, true
            end
        end
    end
    for _, rule in ipairs(rules) do
        local matches = rule.kind == "tag" and (rule.name == "*" or rule.name == tag)
            or rule.kind == "#" and attrs.id == rule.name
        if rule.kind == "." and type(attrs.class) == "string" then
            for class in attrs.class:gmatch("%S+") do
                if class == rule.name then matches = true; break end
            end
        end
        if matches then apply(rule.properties, rule.specificity) end
    end
    if type(attrs.style) == "string" then apply(cssDeclarations(attrs.style), 1000) end
    return changed and result or parent
end

local function renderBody(body, contentType)
    local links, forms, title, styles = {}, {}, nil, {}
    body = body:gsub("[%c]", function(char)
        return (char == "\n" or char == "\r") and char or " "
    end)
    if contentType and contentType:lower():find("text/html", 1, true) then
        local rawTitle = body:match("<[Tt][Ii][Tt][Ll][Ee][^>]*>(.-)</[Tt][Ii][Tt][Ll][Ee]%s*>")
        if rawTitle then
            title = decodeEntities(rawTitle:gsub("<[^>]*>", "")):gsub("%s+", " "):match("^%s*(.-)%s*$")
            if title == "" then title = nil end
        end
        body = body:gsub("<!%-%-.-%-%->", "")
        body = body:gsub("<[Ss][Cc][Rr][Ii][Pp][Tt][^>]*>.-</[Ss][Cc][Rr][Ii][Pp][Tt]%s*>", "")
        local rules = cssRules(body)
        body = body:gsub("<[Hh][Ee][Aa][Dd][^>]*>.-</[Hh][Ee][Aa][Dd]%s*>", "")
        body = body:gsub("<[Ss][Tt][Yy][Ll][Ee][^>]*>.-</[Ss][Tt][Yy][Ll][Ee]%s*>", "")
        body = body:gsub("<[Ff][Oo][Rr][Mm]%s*([^>]*)>(.-)</[Ff][Oo][Rr][Mm]%s*>", function(attrs, content)
            local form = parseForm(attrs, content)
            forms[#forms + 1] = form
            if not rich or form.error then
                return "<form " .. attrs .. ">" .. content .. "</form><p>[form " .. #forms .. "]</p>"
            end
            local rebuilt, cursor = {}, 1
            for _, span in ipairs(form.spans) do
                rebuilt[#rebuilt + 1] = content:sub(cursor, span.first - 1)
                if span.widget then rebuilt[#rebuilt + 1] = "\6" .. #forms .. "." .. span.widget .. "\2" end
                cursor = span.last + 1
            end
            rebuilt[#rebuilt + 1] = content:sub(cursor)
            return "<form " .. attrs .. ">" .. table.concat(rebuilt) .. "</form>"
        end)
        body = body:gsub("<[Aa]%s+([^>]-)>(.-)</[Aa]%s*>", function(raw, label)
            local href = raw:match('[Hh][Rr][Ee][Ff]%s*=%s*"([^"]*)"')
                or raw:match("[Hh][Rr][Ee][Ff]%s*=%s*'([^']*)'")
            local anchor = "<a " .. raw .. ">" .. label .. "</a>"
            if not href or href == "" then return anchor end
            links[#links + 1] = decodeEntities(href)
            if rich then return "\1" .. #links .. "\2" .. anchor .. "\3" end
            return anchor .. " [" .. #links .. "]"
        end)
        body = body:gsub("%s+", " ")
        local lists, cells, stack, currentStyle, currentMark = {}, 0, {}, nil, nil
        local function styleMarker(style)
            if not style then return "\7" .. "0\2" end
            styles[#styles + 1] = style
            return "\7" .. #styles .. "\2"
        end
        local void = { br = true, hr = true, input = true, img = true, meta = true, link = true }
        body = body:gsub("<(/?)([%a][%w]*)([^>]*)>", function(closing, tag, raw)
            tag = tag:lower()
            local ending = closing == "/"
            local before, after, markBefore, markAfter = "", "", "", ""
            if ending then
                for index = #stack, 1, -1 do
                    if stack[index].tag == tag then
                        local previous = stack[index].parent
                        local previousMark = stack[index].mark
                        for remove = #stack, index, -1 do stack[remove] = nil end
                        if previous ~= currentStyle then after = styleMarker(previous) end
                        if previousMark ~= currentMark then
                            markAfter = previousMark and ("\4" .. previousMark) or "\5"
                        end
                        currentStyle = previous
                        currentMark = previousMark
                        break
                    end
                end
            elseif not void[tag] and not raw:match("/%s*$") then
                local style = elementStyle(currentStyle, tag, attributes(raw) or {}, rules)
                stack[#stack + 1] = { tag = tag, parent = currentStyle, mark = currentMark }
                if style ~= currentStyle then before = styleMarker(style) end
                currentStyle = style
                local mark = (tag == "b" or tag == "strong") and "b"
                    or (tag == "em" or tag == "i") and "i"
                    or tag == "u" and "u"
                    or tag:match("^h[1-6]$") and "h"
                if rich and mark and mark ~= currentMark then
                    markBefore, currentMark = "\4" .. mark, mark
                end
            end
            local output = ""
            if tag == "br" then output = "\n"
            elseif tag == "hr" then output = "\n" .. string.rep("-", 20) .. "\n"
            elseif tag == "p" then output = ending and "\n\n" or ""
            elseif tag == "div" then output = ending and "\n" or ""
            elseif tag:match("^h[1-6]$") then
                if rich then output = "\n"
                else output = ending and " ==\n" or "\n== " end
            elseif tag == "ul" or tag == "ol" then
                if ending then
                    table.remove(lists)
                else
                    local attrs = attributes(raw) or {}
                    local start = type(attrs.start) == "string" and tonumber(attrs.start) or 1
                    lists[#lists + 1] = { ordered = tag == "ol", next = start or 1 }
                end
                output = "\n"
            elseif tag == "li" then
                if not ending then
                    local list = lists[#lists]
                    local prefix = "- "
                    if list and list.ordered then
                        prefix = tostring(list.next) .. ". "
                        list.next = list.next + 1
                    end
                    output = "\n" .. string.rep("  ", math.max(0, #lists - 1)) .. prefix
                end
            elseif tag == "tr" then
                if not ending then cells = 0 end
                output = ending and "" or "\n"
            elseif tag == "td" or tag == "th" then
                if not ending then
                    cells = cells + 1
                    output = cells > 1 and " | " or ""
                end
            elseif tag == "table" then output = "\n"
            end
            return before .. markBefore .. output .. after .. markAfter
        end)
        body = decodeEntities(body:gsub("<[^>]*>", "")):gsub(" +\n", "\n"):gsub("\n\n\n+", "\n\n")
    end
    return body:gsub("\r\n", "\n"):gsub("\r", "\n"), links, forms, title, styles
end

local TEXT_WIDTH = 14

local function widgetText(widget)
    local field, kind = widget.field, widget.kind
    if kind == "checkbox" then return field.checked and "[x]" or "[ ]" end
    if kind == "radio" then return field.selected == widget.option and "(o)" or "( )" end
    if kind == "select" then
        local longest = 1
        for _, option in ipairs(field.options) do longest = math.max(longest, #option.label) end
        longest = math.min(longest, 20)
        local option = field.options[field.selected or 1]
        local label = (option and option.label or ""):sub(1, longest)
        return " " .. label .. string.rep(" ", longest - #label) .. " v"
    end
    if kind == "submit" then
        local label = widget.button.label:match("^%s*(.-)%s*$")
        return " " .. (label ~= "" and label or "Submit"):sub(1, 20) .. " "
    end
    local value = field.value
    if kind == "password" then value = string.rep("*", #value) end
    if #value > TEXT_WIDTH then value = value:sub(-TEXT_WIDTH) end
    return value .. string.rep(" ", TEXT_WIDTH - #value)
end

local function layout(text, forms, width, styles)
    local cells = {}
    local link, mark, style
    local position = 1
    while position <= #text do
        local char = text:sub(position, position)
        if char == "\1" then
            local number, stop = text:match("^(%d+)\2()", position + 1)
            link, position = tonumber(number), stop
        elseif char == "\3" then
            link, position = nil, position + 1
        elseif char == "\4" then
            mark, position = text:sub(position + 1, position + 1), position + 2
        elseif char == "\5" then
            mark, position = nil, position + 1
        elseif char == "\6" then
            local formNumber, widgetNumber, stop = text:match("^(%d+)%.(%d+)\2()", position + 1)
            local form = forms[tonumber(formNumber)]
            local widget = form and form.widgets[tonumber(widgetNumber)]
            if widget then
                widget.form = form
                local rendered = widgetText(widget)
                for index = 1, #rendered do
                    cells[#cells + 1] = { ch = rendered:sub(index, index), widget = widget, style = style }
                end
            end
            position = stop
        elseif char == "\7" then
            local number, stop = text:match("^(%d+)\2()", position + 1)
            style, position = styles[tonumber(number)], stop
        else
            cells[#cells + 1] = { ch = char, link = link, mark = mark, style = style }
            position = position + 1
        end
    end
    local lines, line = {}, {}
    for _, cell in ipairs(cells) do
        if cell.ch == "\n" then
            lines[#lines + 1] = line
            line = {}
        else
            line[#line + 1] = cell
            if #line > width then
                local split
                for index = #line, 1, -1 do
                    if line[index].ch == " " and not line[index].widget then split = index; break end
                end
                local rest = {}
                if split and split > 1 then
                    for index = split + 1, #line do rest[#rest + 1] = line[index] end
                    for index = #line, split, -1 do line[index] = nil end
                else
                    rest[1] = table.remove(line)
                end
                lines[#lines + 1] = line
                line = rest
            end
        end
    end
    lines[#lines + 1] = line
    for _, rendered in ipairs(lines) do
        local alignment
        for _, cell in ipairs(rendered) do
            if cell.ch ~= " " then
                alignment = cell.style and cell.style.align
                break
            end
        end
        local padding = width - #rendered
        if alignment == "center" then padding = math.floor(padding / 2)
        elseif alignment ~= "right" then padding = 0 end
        for _ = 1, padding do table.insert(rendered, 1, { ch = " " }) end
    end
    return lines
end

local current, body, links, forms, status, pageTitle, pageStyles
local history, forwardHistory = {}, {}
local offset = 1
local message = "Click the address bar or type a Wi-Fi address, such as site.local/page."
local inputHistory = {}
local HOME_ADDRESS = "rift.local/"
local BOOKMARK_FILE = "web-browser/bookmarks"
local MAX_BOOKMARKS = 50
local bookmarkStorage = type(rift) == "table" and type(rift.storage) == "table" and rift.storage or nil
local bookmarks = {}
if bookmarkStorage and type(bookmarkStorage.read) == "function" then
    local saved = bookmarkStorage.read(BOOKMARK_FILE)
    if type(saved) == "table" then
        for _, entry in ipairs(saved) do
            if type(entry) == "string" and parseAddress(entry) and #bookmarks < MAX_BOOKMARKS then
                bookmarks[#bookmarks + 1] = entry
            end
        end
    end
end

local function saveBookmarks()
    if bookmarkStorage and type(bookmarkStorage.write) == "function" then
        local saved, saveError = bookmarkStorage.write(BOOKMARK_FILE, bookmarks)
        if not saved then message = "Could not save bookmarks: " .. tostring(saveError or "unknown error") end
    end
end

local function addressKey(address) return address.host .. address.path end

local function bookmarkIndex(address)
    for index, entry in ipairs(bookmarks) do
        if entry == addressKey(address) then return index end
    end
end

local function responseHeader(headers, name)
    if type(headers) == "table" then
        for key, value in pairs(headers) do
            if type(key) == "string" and key:lower() == name and type(value) == "string" then
                return value
            end
        end
    end
end

local function downloadFileName(address, disposition)
    local filename, extendedFilename
    if disposition then
        for parameter in disposition:gmatch(";([^;]+)") do
            local name, value = parameter:match("^%s*([^=]+)%s*=%s*(.-)%s*$")
            if name and value then
                name = name:lower()
                value = value:match('^"(.*)"$') or value
                if name == "filename*" then
                    extendedFilename = value:gsub("^[Uu][Tt][Ff]%-8''", "")
                    extendedFilename = extendedFilename:gsub("%%(%x%x)", function(hex)
                        return string.char(tonumber(hex, 16))
                    end)
                elseif name == "filename" then
                    filename = value
                end
            end
        end
    end
    filename = extendedFilename or filename
    if not filename or filename == "" then
        filename = address.path:match("^[^?]*"):gsub("/+$", ""):match("([^/]+)$")
    end
    filename = (filename or "download"):gsub("[/\\:%c]", "_"):gsub("[%. ]+$", "")
    if filename == "" or filename == "." or filename == ".." then filename = "download" end
    return filename
end

local function saveDownload(filename, contents)
    if type(fs) ~= "table" or type(fs.makeDir) ~= "function" or type(fs.combine) ~= "function"
        or type(fs.exists) ~= "function" or type(fs.open) ~= "function" then
        return false, "File access is unavailable."
    end
    local directory = "Files/Downloads"
    if not fs.exists(directory) then
        local made, makeError = pcall(fs.makeDir, directory)
        if not made then return false, "Could not create Downloads folder: " .. tostring(makeError) end
    end
    if type(fs.isDir) == "function" and not fs.isDir(directory) then
        return false, "Files/Downloads is not a folder."
    end

    local base, extension = filename:match("^(.*)(%.[^.]*)$")
    if not base then base, extension = filename, "" end
    local destination = fs.combine(directory, filename)
    local suffix = 2
    while fs.exists(destination) do
        destination = fs.combine(directory, base .. " (" .. suffix .. ")" .. extension)
        suffix = suffix + 1
    end

    local file, openError = fs.open(destination, "wb")
    if not file then return false, "Could not create download: " .. tostring(openError or "unknown error") end
    local wrote, writeError = pcall(file.write, contents)
    local closed, closeError = pcall(file.close)
    if not wrote or not closed then
        if type(fs.delete) == "function" then pcall(fs.delete, destination) end
        return false, "Could not save download: " .. tostring(wrote and closeError or writeError)
    end
    return true, destination
end

local function openPage(address, addHistory, postBody)
    local ip = type(wifi) == "table" and type(wifi.getIP) == "function" and wifi.getIP()
    if not ip or ip == "" then
        message = "Connect to Wi-Fi in the launcher first."
        return
    end
    message = "Loading..."
    term.setCursorPos(1, select(2, term.getSize()) - 1)
    term.clearLine()
    term.write(message)
    local response, err
    if postBody ~= nil then
        response, err = browserHttp.post(address.host, address.path, postBody, {
            timeout = 5, headers = { ["Content-Type"] = "application/x-www-form-urlencoded" },
        })
    else
        response, err = browserHttp.get(address.host, address.path, { timeout = 5 })
    end
    if not response then
        message = "Request failed: " .. tostring(err or "unknown error")
        return
    end
    if type(response.body) ~= "string" then
        message = "HTTP " .. tostring(response.status) .. ": response is not a text page."
        return
    end
    if addHistory then
        if current then history[#history + 1] = current end
        forwardHistory = {}
    end
    current = address
    status = response.status
    local contentType = responseHeader(response.headers, "content-type")
    local disposition = responseHeader(response.headers, "content-disposition")
    local mediaType = contentType and contentType:match("^%s*([^;%s]+)")
    local isAttachment = disposition
        and (disposition:lower():match("^%s*attachment[%s;]") or disposition:lower():match("^%s*attachment$"))
    local isNonText = mediaType and not mediaType:lower():match("^text/")
        and mediaType:lower() ~= "application/xhtml+xml"
        and mediaType:lower() ~= "application/json"
        and mediaType:lower() ~= "application/xml"
        and mediaType:lower() ~= "application/javascript"
        and mediaType:lower() ~= "application/rss+xml"
        and mediaType:lower() ~= "application/atom+xml"
    if response.ok and (isAttachment or isNonText) then
        local filename = downloadFileName(address, disposition)
        local answer = promptLine("Download " .. filename .. " to Files/Downloads? [y/N]: ", nil, "n")
        local confirmation = answer and answer:lower():match("^%s*(.-)%s*$")
        if confirmation == "y" or confirmation == "yes" then
            local saved, result = saveDownload(filename, response.body)
            if saved then
                body = "Downloaded " .. filename .. " to " .. result .. "."
                message = "Download complete."
            else
                body = result
                message = "Download failed."
            end
        else
            body = "Download declined: " .. filename
            message = "Download declined."
        end
        links, forms, pageTitle = {}, {}, filename
        offset = 1
        return
    end
    body, links, forms, pageTitle, pageStyles = renderBody(response.body, contentType)
    offset = 1
    if response.ok then message = nil else message = "HTTP " .. tostring(response.status) end
end

local function goBack()
    local previous = history[#history]
    if not previous then message = "No previous page."; return end
    local before = current
    openPage(previous, false)
    if current == previous then
        table.remove(history)
        forwardHistory[#forwardHistory + 1] = before
    end
end

local function goForward()
    local following = forwardHistory[#forwardHistory]
    if not following then message = "No page to go forward to."; return end
    local before = current
    openPage(following, false)
    if current == following then
        table.remove(forwardHistory)
        history[#history + 1] = before
    end
end

local function promptLine(label, mask, default, row)
    local _, height = term.getSize()
    term.setBackgroundColor(colors.black)
    term.setCursorPos(1, row or height)
    term.clearLine()
    term.setTextColor(accent)
    term.write(label)
    term.setTextColor(colors.white)
    return read(mask, nil, nil, default)
end

local function bookmarkMenu()
    if #bookmarks == 0 then
        message = "No bookmarks yet. Click * to bookmark the current page."
        return
    end
    local width, height = term.getSize()
    local rows = math.min(#bookmarks, math.max(1, height - 4), 9)
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setTextColor(accent)
    term.setCursorPos(1, 1)
    term.write((" Bookmarks - click or press 1-" .. rows .. ", Enter to close"):sub(1, width))
    term.setTextColor(colors.white)
    for index = 1, rows do
        term.setCursorPos(1, index + 2)
        term.write((index .. ". " .. bookmarks[index]):sub(1, width))
    end
    while true do
        local event, a, _, y = os.pullEvent()
        local choice
        if event == "mouse_click" then
            choice = y - 2
            if choice < 1 or choice > rows then return end
        elseif event == "char" then
            choice = tonumber(a)
            if not choice or choice < 1 or choice > rows then return end
        elseif event == "key" and keys and (a == keys.enter or a == keys.backspace) then
            return
        end
        if choice then
            local address, err = parseAddress(bookmarks[choice])
            if address then openPage(address, true) else message = err end
            return
        end
    end
end

local function toggleBookmark()
    if not current then message = "Open a page before bookmarking it."; return end
    local index = bookmarkIndex(current)
    if index then
        table.remove(bookmarks, index)
        message = "Bookmark removed."
    elseif #bookmarks >= MAX_BOOKMARKS then
        message = "Bookmark list is full."
        return
    else
        bookmarks[#bookmarks + 1] = addressKey(current)
        message = "Bookmarked " .. addressKey(current)
    end
    saveBookmarks()
end

local function encodeFormValue(value)
    return (value:gsub("\n", "\r\n"):gsub("[^%w%-_%.~]", function(char)
        if char == " " then return "+" end
        return string.format("%%%02X", string.byte(char))
    end))
end

local function finishForm(form, address, values, button, confirm)
    if button and button.name and button.name ~= "" then
        values[#values + 1] = encodeFormValue(button.name) .. "=" .. encodeFormValue(button.value)
    end
    local confirmation = confirm("Submit to " .. address.host .. "? [y/N]: ")
    if not confirmation then return end
    confirmation = confirmation:lower():match("^%s*(.-)%s*$")
    if confirmation ~= "y" and confirmation ~= "yes" then
        message = "Form cancelled."
        return
    end
    local encoded = table.concat(values, "&")
    if form.method == "get" then
        address.path = address.path:match("^[^?]*") .. (#encoded > 0 and "?" .. encoded or "")
        openPage(address, true)
    else
        openPage(address, true, encoded)
    end
end

local function formAddress(form)
    if form.error then message = form.error; return end
    if form.method == "post" and type(browserHttp.post) ~= "function" then
        message = "Wi-Fi HTTP POST is unavailable."
        return
    end
    if form.action == "" then return { host = current.host, path = current.path } end
    local address, err = parseAddress(form.action, current)
    if not address then message = err end
    return address
end

local function isTextField(field)
    return field.kind == "text" or field.kind == "password" or field.kind == "textarea"
end

local function submitInline(form, button)
    local address = formAddress(form)
    if not address then return end
    local values = {}
    local function add(name, value)
        values[#values + 1] = encodeFormValue(name) .. "=" .. encodeFormValue(value)
    end
    for _, field in ipairs(form.fields) do
        local value
        if field.kind == "hidden" or field.readonly or isTextField(field) then
            value = field.value
        elseif field.kind == "checkbox" then
            if field.checked then value = field.value end
        elseif field.kind == "select" then
            value = field.options[field.selected or 1].value
        elseif field.kind == "radio" and field.selected then
            value = field.options[field.selected].value
        end
        if field.required and (value == nil or value == "") then
            message = field.name:gsub("%c", "?") .. " is required."
            return
        end
        if value ~= nil then add(field.name, value) end
    end
    finishForm(form, address, values, button, function(prompt)
        return promptLine(prompt)
    end)
end

local function activateWidget(form, widget)
    local field, kind = widget.field, widget.kind
    if kind == "submit" then
        submitInline(form, widget.button)
    elseif kind == "checkbox" then
        field.checked = not field.checked
    elseif kind == "radio" then
        field.selected = widget.option
    elseif kind == "select" then
        field.selected = ((field.selected or 1) % #field.options) + 1
    elseif field.readonly then
        message = "This field is read-only."
    else
        local value = promptLine(field.name:gsub("%c", "?") .. ": ",
            kind == "password" and "*" or nil, field.value)
        if value and value ~= ":cancel" then
            field.value = value
            local textFields = 0
            for _, other in ipairs(form.fields) do
                if isTextField(other) and not other.readonly then textFields = textFields + 1 end
            end
            if textFields == 1 then submitInline(form, form.buttons[1]) end
        end
    end
end

local function submitForm(form)
    if form.error then message = form.error; return end
    if form.method == "post" and type(browserHttp.post) ~= "function" then
        message = "Wi-Fi HTTP POST is unavailable."
        return
    end
    local address, err
    if form.action == "" then
        address = { host = current.host, path = current.path }
    else
        address, err = parseAddress(form.action, current)
    end
    if not address then message = err; return end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("Form: " .. form.method:upper() .. " wifi://" .. address.host .. address.path)
    print("Wi-Fi traffic is not private. Do not send sensitive information.")
    print("Enter :cancel at any prompt to cancel.")
    local values = {}
    local function formInput(mask, default)
        local value = read(mask, nil, nil, default)
        if value == ":cancel" then
            message = "Form cancelled."
            return nil
        end
        return value
    end
    local function add(name, value)
        values[#values + 1] = encodeFormValue(name) .. "=" .. encodeFormValue(value)
    end
    for _, field in ipairs(form.fields) do
        local label = field.name:gsub("%c", "?")
        if field.kind == "hidden" or field.readonly then
            add(field.name, field.value)
        elseif field.kind == "checkbox" then
            local checked
            repeat
                write(label .. (field.checked and " [Y/n]: " or " [y/N]: "))
                local answer = formInput()
                if not answer then return end
                answer = answer:lower():match("^%s*(.-)%s*$")
                if answer == "" then checked = field.checked
                elseif answer == "y" or answer == "yes" then checked = true
                elseif answer == "n" or answer == "no" then checked = false
                else print("Enter y or n.") end
                if checked == false and field.required then
                    print("This field is required.")
                    checked = nil
                end
            until checked ~= nil
            if checked then add(field.name, field.value) end
        elseif field.kind == "select" or field.kind == "radio" then
            print(label .. ":")
            if field.kind == "radio" and not field.required then print("  0) None") end
            for index, option in ipairs(field.options) do
                print("  " .. index .. ") " .. option.label:gsub("%c", "?"))
            end
            local selection
            repeat
                local default = field.selected
                if not default and field.kind == "select" then default = 1 end
                if not default and field.kind == "radio" and not field.required then default = 0 end
                write(default and ("Choice [" .. default .. "]: ") or "Choice: ")
                local answer = formInput()
                if not answer then return end
                answer = answer:match("^%s*(.-)%s*$")
                selection = answer == "" and default or tonumber(answer)
                local none = selection == 0 and field.kind == "radio" and not field.required
                if not none and (not selection or selection % 1 ~= 0 or not field.options[selection]
                    or (field.required and field.kind == "select" and field.options[selection].value == "")) then
                    print("Choose a valid option.")
                    selection = nil
                end
            until selection ~= nil
            if selection ~= 0 then add(field.name, field.options[selection].value) end
        else
            local value
            repeat
                write(label .. (field.required and " (required)" or "") .. ": ")
                value = formInput(field.kind == "password" and "*" or nil, field.value)
                if not value then return end
                if field.required and value == "" then print("This field is required.") end
            until not field.required or value ~= ""
            add(field.name, value)
        end
    end
    local button
    if #form.buttons == 1 then
        button = form.buttons[1]
    elseif #form.buttons > 1 then
        print("Submit button:")
        for index, option in ipairs(form.buttons) do
            print("  " .. index .. ") " .. (option.label ~= "" and option.label or "Submit"):gsub("%c", "?"))
        end
        local selection
        repeat
            write("Choice [1]: ")
            local answer = formInput()
            if not answer then return end
            answer = answer:match("^%s*(.-)%s*$")
            selection = answer == "" and 1 or tonumber(answer)
            if not selection or selection % 1 ~= 0 or not form.buttons[selection] then
                print("Choose a valid button.")
                selection = nil
            end
        until selection
        button = form.buttons[selection]
    end
    finishForm(form, address, values, button, function(prompt)
        write(prompt)
        return formInput()
    end)
end

local TOOLBAR = {
    { label = "<", command = "back", enabled = function() return #history > 0 end },
    { label = ">", command = "forward", enabled = function() return #forwardHistory > 0 end },
    { label = "R", command = "reload", enabled = function() return current ~= nil end },
    { label = "H", command = "home" },
    { label = "*", command = "bookmark", enabled = function() return current ~= nil end },
    { label = "B", command = "bookmarks" },
}
local dragging = false

local function writeCells(line, first, width)
    local column = 1
    while column <= width and line and line[first + column - 1] do
        local cell = line[first + column - 1]
        local foreground, background = colors.white, colors.black
        if rich then
            if cell.widget then
                local kind = cell.widget.kind
                if kind == "submit" then
                    foreground, background = colors.black, accent
                elseif kind == "checkbox" or kind == "radio" then
                    foreground = colors.yellow
                else
                    background = colors.gray
                end
            elseif cell.link then
                foreground = colors.lightBlue
            elseif cell.mark == "h" then
                foreground = colors.yellow
            elseif cell.mark == "b" or cell.mark == "i" then
                foreground = colors.orange
            elseif cell.mark == "u" then
                foreground = colors.yellow
            end
            if not cell.widget and cell.style then
                local style = cell.style
                if not cell.link and ((cell.mark == "b" and style.bold == false)
                    or (cell.mark == "i" and style.italic == false)
                    or (cell.mark == "u" and style.underline == false)) then
                    foreground = colors.white
                end
                foreground = style.foreground
                    or (style.underline and colors.yellow)
                    or (style.italic and colors.lightBlue)
                    or (style.bold and colors.orange)
                    or foreground
                background = style.background or background
            end
        end
        local text = { cell.ch }
        local stop = column + 1
        while stop <= width and line[first + stop - 1] do
            local nextCell = line[first + stop - 1]
            if nextCell.widget ~= cell.widget or nextCell.link ~= cell.link or nextCell.mark ~= cell.mark
                or nextCell.style ~= cell.style then break end
            text[#text + 1] = nextCell.ch
            stop = stop + 1
        end
        term.setTextColor(foreground)
        term.setBackgroundColor(background)
        term.write(table.concat(text))
        column = stop
    end
    term.setBackgroundColor(colors.black)
end

while true do
    local width, height = term.getSize()
    local pageHeight = math.max(1, height - 4)
    local contentWidth = math.max(1, rich and width - 1 or width)
    local lines = layout(body or "", forms or {}, contentWidth, pageStyles or {})
    local maxOffset = math.max(1, #lines - pageHeight + 1)
    offset = math.max(1, math.min(offset, maxOffset))
    term.setBackgroundColor(colors.black)
    term.setTextColor(accent)
    term.clear()
    local buttons, column = {}, 1
    term.setCursorPos(1, 1)
    for _, button in ipairs(TOOLBAR) do
        local enabled = not button.enabled or button.enabled()
        local active = button.command == "bookmark" and current and bookmarkIndex(current)
        term.setBackgroundColor(pick(colors.gray, colors.black))
        term.setTextColor(active and pick(colors.yellow, colors.white)
            or (enabled and colors.white or pick(colors.lightGray, colors.gray)))
        term.write(" " .. button.label .. " ")
        buttons[#buttons + 1] = { first = column, last = column + 2, command = button.command }
        column = column + 3
        term.setBackgroundColor(colors.black)
        if width >= 40 then term.write(" "); column = column + 1 end
    end
    local quitColumn = width - 2
    if quitColumn > column + 4 then
        term.setCursorPos(quitColumn, 1)
        term.setBackgroundColor(pick(colors.red, colors.black))
        term.setTextColor(colors.white)
        term.write(" X ")
        buttons[#buttons + 1] = { first = quitColumn, last = quitColumn + 2, command = "quit" }
        term.setBackgroundColor(colors.black)
        term.setCursorPos(column + 1, 1)
        term.setTextColor(accent)
        local label = pageTitle or (current and current.host) or "Wi-Fi Browser"
        term.write(label:sub(1, quitColumn - column - 2))
    end
    term.setCursorPos(1, 2)
    term.setBackgroundColor(pick(colors.gray, colors.black))
    term.setTextColor(colors.white)
    local address = current and ("wifi://" .. current.host .. current.path) or "Click here or type an address"
    term.write((" " .. address .. string.rep(" ", width)):sub(1, width))
    term.setBackgroundColor(colors.black)
    for row = 1, pageHeight do
        local line = lines[offset + row - 1]
        if line then
            term.setCursorPos(1, row + 2)
            writeCells(line, 1, contentWidth)
        end
    end
    local thumbFirst, thumbLast
    if rich and #lines > pageHeight then
        local thumbSize = math.max(1, math.floor(pageHeight * pageHeight / #lines))
        thumbFirst = math.floor((offset - 1) / (#lines - pageHeight) * (pageHeight - thumbSize)) + 1
        thumbLast = thumbFirst + thumbSize - 1
        for row = 1, pageHeight do
            term.setCursorPos(width, row + 2)
            term.setBackgroundColor(row >= thumbFirst and row <= thumbLast and colors.lightGray or colors.gray)
            term.write(" ")
        end
        term.setBackgroundColor(colors.black)
    end
    term.setTextColor(colors.lightGray)
    term.setCursorPos(1, height - 1)
    term.write((message or ((status and ("HTTP " .. tostring(status) .. " | ") or "") .. "Lines " .. offset
        .. "-" .. math.min(#lines, offset + pageHeight - 1) .. " of " .. #lines)):sub(1, width))
    term.setTextColor(accent)
    term.setCursorPos(1, height)
    if rich then
        term.setTextColor(colors.gray)
        term.write(("Click the address bar or press a key to type an address"):sub(1, width))
    else
        write("> ")
    end
    term.setTextColor(colors.white)
    local input, clicked
    local function scrollTo(y)
        local ratio = (y - 3) / math.max(1, pageHeight - 1)
        return { kind = "scroll to", offset = 1 + math.floor(ratio * (maxOffset - 1) + 0.5) }
    end
    local function hitTest(x, y)
        if y == 1 then
            for _, button in ipairs(buttons) do
                if x >= button.first and x <= button.last then return button.command end
            end
        elseif y == 2 then
            return "@address"
        elseif y >= 3 and y < 3 + pageHeight then
            if thumbFirst and x == width then
                dragging = true
                return scrollTo(y)
            end
            local cell = lines[offset + y - 3] and lines[offset + y - 3][x]
            if cell and cell.link then return { kind = "link", number = cell.link } end
            if cell and cell.widget then return { kind = "widget", widget = cell.widget } end
        end
    end
    local function waitForMouse()
        while true do
            local event, a, x, y = os.pullEvent()
            if event == "mouse_scroll" then
                clicked = { kind = "scroll", amount = a * 3 }
                return
            elseif event == "mouse_click" and a == 1 then
                clicked = hitTest(x, y)
                if clicked then return end
            elseif event == "mouse_drag" and dragging then
                clicked = scrollTo(y)
                return
            elseif event == "mouse_up" then
                dragging = false
            elseif event == "char" then
                clicked = { kind = "type", text = a }
                return
            elseif event == "key" and keys then
                local amounts = {
                    [keys.up] = -1, [keys.down] = 1, [keys.pageUp] = -pageHeight,
                    [keys.pageDown] = pageHeight, [keys.home] = -#lines, [keys["end"]] = #lines,
                }
                if amounts[a] then
                    clicked = { kind = "scroll", amount = amounts[a] }
                    return
                end
            end
        end
    end
    if rich and os.pullEvent then
        waitForMouse()
    else
        input = read(nil, inputHistory)
    end
    message = nil
    if type(clicked) == "table" then
        if clicked.kind == "link" then
            input = "#" .. clicked.number
        elseif clicked.kind == "type" then
            input = (promptLine("Go: ", nil, clicked.text, 2) or ""):match("^%s*(.-)%s*$")
            if input == ":cancel" then input = "" end
        else
            input = ""
            if clicked.kind == "widget" then
                activateWidget(clicked.widget.form, clicked.widget)
            elseif clicked.kind == "scroll" then
                offset = offset + clicked.amount
            elseif clicked.kind == "scroll to" then
                offset = clicked.offset
            end
        end
    elseif clicked == "@address" then
        input = (promptLine("Go: ", nil, current and (current.host .. current.path) or "", 2) or "")
            :match("^%s*(.-)%s*$")
        if input == ":cancel" then input = "" end
    elseif clicked then
        input = clicked
    else
        input = input:match("^%s*(.-)%s*$")
        if input ~= "" and inputHistory[#inputHistory] ~= input then inputHistory[#inputHistory + 1] = input end
    end
    local command = input:lower()
    if command == "quit" or command == "exit" or command == "q" then
        return
    elseif command == "next" then
        offset = offset + pageHeight
    elseif command == "prev" then
        offset = offset - pageHeight
    elseif command == "scroll down" then
        offset = offset + 3
    elseif command == "scroll up" then
        offset = offset - 3
    elseif command == "back" then
        goBack()
    elseif command == "forward" then
        goForward()
    elseif command == "home" then
        local address = parseAddress(HOME_ADDRESS)
        openPage(address, true)
    elseif command == "bookmark" then
        toggleBookmark()
    elseif command == "bookmarks" then
        bookmarkMenu()
    elseif command == "reload" then
        if current then openPage(current, false) else message = "No page to reload." end
    elseif command:match("^form%s") or command == "form" then
        local formIndex = tonumber(command:match("^form%s+(%d+)$"))
        if formIndex and forms and forms[formIndex] then
            submitForm(forms[formIndex])
        else
            message = "No such form. Enter form followed by its number."
        end
    elseif input ~= "" then
        local linkIndex = tonumber(input:match("^#(%d+)$"))
        local target = linkIndex and links and links[linkIndex] or (not linkIndex and input)
        if not target then
            message = "No such link."
        else
            local address, err = parseAddress(target, linkIndex and current or nil)
            if address then openPage(address, true) else message = err end
        end
    end
end
