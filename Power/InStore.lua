
local REDNET_PROTOCOL = "zerofusion"
local WIFI_DOMAIN = "zerofusion.local"
local WIFI_SSID = "ZeroFusion"
local WIFI_PASSWORD = ""
local WIFI_CONFIG_PATH = "/zerofusion-client.cfg"
local rednetModem = peripheral.find("modem")
if rednetModem then
    rednet.open(peripheral.getName(rednetModem))
end

local wifiOk, wifiModule = pcall(require, "wifi")
local hasWifi = wifiOk and type(wifiModule) == "table"
if hasWifi and fs.exists(WIFI_CONFIG_PATH) then
    local file = fs.open(WIFI_CONFIG_PATH, "r")
    if file then
        local ok, saved = pcall(textutils.unserialize, file.readAll())
        file.close()
        if ok and type(saved) == "table" then
            if type(saved.domain) == "string" then WIFI_DOMAIN = saved.domain end
            if type(saved.ssid) == "string" then WIFI_SSID = saved.ssid end
            if type(saved.password) == "string" then WIFI_PASSWORD = saved.password end
        end
    end
end
if hasWifi and not fs.exists(WIFI_CONFIG_PATH) then
    print("Enter the Wi-Fi router login:")
    write("SSID: ")
    WIFI_SSID = read()
    if WIFI_SSID == "" then
        error("Wi-Fi router SSID cannot be empty.")
    end
    print("Enter the Wi-Fi router password (leave empty for an open network):")
    write("Password: ")
    WIFI_PASSWORD = read("*")

    local file = fs.open(WIFI_CONFIG_PATH, "w")
    if file then
        file.write(textutils.serialize({
            domain = WIFI_DOMAIN,
            ssid = WIFI_SSID,
            password = WIFI_PASSWORD
        }))
        file.close()
    end
end

local wifi
do
    if hasWifi then
        wifi = wifiModule
        if type(wifi.connect) == "function" then
            local connected, connectError = wifi.connect(WIFI_SSID, WIFI_PASSWORD)
            if not connected then
                print("Wi-Fi connection unavailable: "
                    .. tostring(connectError or "unknown error"))
            elseif connectError then
                print("Wi-Fi warning: " .. tostring(connectError))
            end
        end
    else
        print("Wi-Fi module unavailable: " .. tostring(wifiModule))
    end
end

local monitor = peripheral.find("monitor")
if not monitor then
    error("No monitor found")
end

local energy = 0
local cap = 0
local nenergy = 0
local ncap = 0
local plasmaTemp = 0
local DeuteriumAmt = 0
local TritiumAmt = 0
local SleepMode = false
local AlertMode = false
local connected = false
local rednetConnected = false
local wifiConnected = false
local OverclockMode = false

local width, height = monitor.getSize()

local function prettyEnergy(value)
    if value > 1000000000000 then
        return string.format("%.2f", value / 1000000000000) .. " TFE"
    elseif value > 1000000000 then
        return string.format("%.2f", value / 1000000000) .. " GFE"
    elseif value > 1000000 then
        return string.format("%.2f", value / 1000000) .. " MFE"
    elseif value > 1000 then
        return string.format("%.2f", value / 1000) .. " kFE"
    else
        return string.format("%.2f", value) .. " FE"
    end
end

local function prettyTemp(value)
    if value > 1000000000000 then
        return string.format("%.2f", value / 1000000000000) .. " Tk"
    elseif value > 1000000000 then
        return string.format("%.2f", value / 1000000000) .. " GK"
    elseif value > 1000000 then
        return string.format("%.2f", value / 1000000) .. " MK"
    elseif value > 1000 then
        return string.format("%.2f", value / 1000) .. " kK"
    else
        return string.format("%.2f", value) .. " K"
    end
end

local function applyTelemetry(message)
    if type(message) ~= "table"
        or type(message.energy) ~= "number"
        or type(message.cap) ~= "number"
        or type(message.netenergy) ~= "number"
        or type(message.netcap) ~= "number"
        or type(message.plasmaTemp) ~= "number"
        or type(message.DeuteriumAmt) ~= "number"
        or type(message.TritiumAmt) ~= "number" then
        return false
    end
    energy = message.energy
    cap = message.cap
    nenergy = message.netenergy
    ncap = message.netcap
    plasmaTemp = message.plasmaTemp
    DeuteriumAmt = message.DeuteriumAmt
    TritiumAmt = message.TritiumAmt
    SleepMode = message.SleepMode == true
    OverclockMode = message.OverclockMode == true
    AlertMode = message.AlertMode == true
    return true
end

local function updateConnected()
    connected = rednetConnected or wifiConnected
end

local function receivedata()
    while true do
        local valid = false
        if rednetModem then
            local _, message = rednet.receive(REDNET_PROTOCOL, 2)
            valid = applyTelemetry(message)
        else
            sleep(0.1)
        end
        rednetConnected = valid
        updateConnected()
    end
end

local function receiveWifiData()
    if not wifi then return end
    local wifiHttp = wifi_http
    if type(wifiHttp) ~= "table" then
        local loaded, module = pcall(require, "wifi_http")
        if not loaded or type(module) ~= "table" then
            print("Wi-Fi HTTP unavailable: " .. tostring(module))
            return
        end
        wifiHttp = module
    end
    local previousError
    while true do
        local response, receiveError = wifiHttp.get(WIFI_DOMAIN, "/telemetry", { timeout = 2 })
        if response and not response.ok then
            receiveError = "HTTP " .. tostring(response.status) .. ": " .. tostring(response.body)
        end
        if receiveError and receiveError ~= previousError then
            print("Wi-Fi telemetry failed: " .. tostring(receiveError))
        end
        previousError = receiveError
        local valid = false
        if response and response.ok then
            valid = applyTelemetry(response.body)
        end
        wifiConnected = valid
        updateConnected()
        sleep(0.5)
    end
end

local lineNumber = 0
local function monprint(text)
    lineNumber = lineNumber + 1
    monitor.setCursorPos(1, lineNumber)
    monitor.write(text)
end

local function percent(value, maximum)
    if maximum <= 0 then
        return 0
    end
    return math.max(0, math.min(1, value / maximum))
end

local function printdata()
    while true do
        width, height = monitor.getSize()
        lineNumber = 0
        monitor.clear()

        monitor.setTextColor(connected and colors.green or colors.red)
        monprint(connected and "Server Online" or "Server Dead")
        monitor.setTextColor(colors.lightGray)
        monprint(string.rep("=", width))

        monitor.setTextColor(colors.blue)
        monprint("Hello Welcome To ZeroFusion")
        monprint("In Store Mode")
        monitor.setTextColor(colors.lightGray)
        monprint(string.rep("=", width))

        local heldPercent = percent(energy, cap)
        local networkPercent = percent(nenergy, ncap)
        monitor.setTextColor(colors.blue)
        monprint("Power Held Percentage:")
        monitor.setTextColor(colors.magenta)
        local barWidth = math.max(0, width - 2)
        monprint(" " .. string.rep("\143", math.floor(barWidth * heldPercent)) .. " ")
        monitor.setTextColor(colors.blue)
        monprint("Network Power Percentage:")
        monitor.setTextColor(colors.magenta)
        monprint(" " .. string.rep("\143", math.floor(barWidth * networkPercent)) .. " ")

        monitor.setTextColor(colors.lightBlue)
        monprint("Power Held: " .. prettyEnergy(energy))
        monprint("Network Power: " .. prettyEnergy(nenergy))
        monitor.setTextColor(colors.lightGray)
        monprint(string.rep("=", width))

        if OverclockMode then
            monitor.setTextColor(colors.pink)
            monprint("Core Temp: " .. prettyTemp(plasmaTemp) .. " (Overclocking)")
        elseif SleepMode then
            monitor.setTextColor(colors.cyan)
            monprint("Core Temp: " .. prettyTemp(plasmaTemp) .. " (Sleep Mode)")
        else
            monitor.setTextColor(colors.pink)
            monprint("Core Temp: " .. prettyTemp(plasmaTemp))
        end

        monitor.setTextColor(colors.orange)
        monprint("Deuterium: " .. DeuteriumAmt .. " mB")
        monitor.setTextColor(colors.green)
        monprint("Tritium: " .. TritiumAmt .. " mB")
        monitor.setTextColor(colors.lightGray)
        monprint(string.rep("=", width))

        monitor.setTextColor(colors.gray)
        monitor.setCursorPos(1, height)
        monitor.write("Zero Drones Inc.")
        sleep(0.1)
    end
end

local function alert()
    local redstoneIntegrator = peripheral.find("redstoneIntegrator")
    while true do
        if redstoneIntegrator then
            redstoneIntegrator.setOutput("back", AlertMode or not connected)
        end
        sleep(0.1)
    end
end

print("Client Loaded")
print("Wi-Fi domain: " .. WIFI_DOMAIN)
parallel.waitForAll(receivedata, receiveWifiData, printdata, alert)