--!nonstrict

local STATUS_KEY = "hotspot_status"
local COMMAND_KEY = "hotspot_command"

local busy = false
local revision = 0
local available = noctalia.commandExists("iw") or noctalia.commandExists("nmcli")
local refreshing = false
local refreshAgain = false

local status = {
  active = false,
  busy = false,
  available = available,
  error = "",
  revision = 0,
  ssid = "",
  password = "",
  interface = "",
  connection = "",
  gateway = "",
  uplink = "wifi",
  uplinkMode = "auto",
  shareWarp = true,
  warpActive = false,
  wifiState = "enabled",
  clients = {},
  clientCount = 0,
}

local refresh
local setActive

local function publish(errorMessage)
  revision += 1
  status.busy = busy
  status.available = available
  status.revision = revision
  status.error = errorMessage or status.error or ""
  status.clientCount = #(status.clients or {})
  noctalia.state.set(STATUS_KEY, status)
end

local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function showNotification(title, body, icon, urgency)
  local payload = noctalia.json.encode({
    app_name = noctalia.tr("title"),
    summary = title,
    body = body or "",
    icon = icon,
    urgency = urgency,
  })
  if payload == nil then
    if urgency == "critical" then
      noctalia.notifyError(title, body)
    else
      noctalia.notify(title, body)
    end
    return
  end

  noctalia.runAsync("noctalia msg notification-show " .. shellQuote(payload))
end

local function runCommand(command, callback, timeoutMs)
  local started = noctalia.runAsync(command, callback, timeoutMs or 20000)
  if not started and type(callback) == "function" then
    callback({
      exitCode = -1,
      stdout = "",
      stderr = noctalia.tr("error.command_start"),
      timedOut = false,
    })
  end
  return started
end

local function getHotspotScript()
  local localBin = noctalia.expandPath("~/.local/bin/manage-hotspot.sh")
  if noctalia.fileExists(localBin) then
    return localBin
  end
  local homeScript = noctalia.expandPath("~/manage-hotspot.sh")
  if noctalia.fileExists(homeScript) then
    return homeScript
  end
  return "manage-hotspot.sh"
end

local function validateSettings()
  local ssid = noctalia.string.trim(noctalia.getConfig("ssid") or "FedoraHotspot")
  if ssid == "" then
    ssid = "FedoraHotspot"
  end

  local password = tostring(noctalia.getConfig("password") or "FedoraHotspot123")
  if #password < 8 then
    return false, noctalia.tr("error.password_too_short")
  end

  return true, ssid, password
end

local function parseIwStations(stdout)
  local clients = {}
  local current = nil

  for line in tostring(stdout or ""):gmatch("[^\n]+") do
    local mac = line:match("^Station ([%x:]+)")
    if mac ~= nil then
      current = { mac = mac:lower(), ip = "", signal = nil }
      table.insert(clients, current)
    elseif current ~= nil then
      local signal = line:match("signal:%s*([%-%d]+)")
      if signal ~= nil then
        current.signal = tonumber(signal)
      end
    end
  end

  return clients
end

local function parseIpNeigh(stdout)
  local byMac = {}
  for line in tostring(stdout or ""):gmatch("[^\n]+") do
    local ip, mac = line:match("^([%d%.]+)%s+lladdr%s+([%x:]+)")
    if ip ~= nil and mac ~= nil then
      byMac[mac:lower()] = ip
    end
  end
  return byMac
end

local function mergeClients(stations, neighByMac)
  local merged = {}
  local seen = {}

  for _, client in ipairs(stations) do
    table.insert(merged, {
      mac = client.mac,
      ip = neighByMac[client.mac] or client.ip or "",
      signal = client.signal,
    })
    seen[client.mac] = true
  end

  for mac, ip in pairs(neighByMac) do
    if not seen[mac] then
      table.insert(merged, { mac = mac, ip = ip, signal = nil })
    end
  end

  table.sort(merged, function(left, right)
    if left.ip ~= right.ip then
      if left.ip == "" then return false end
      if right.ip == "" then return true end
      return left.ip < right.ip
    end
    return left.mac < right.mac
  end)

  return merged
end

local function fetchClients(iface, callback)
  if iface == nil or iface == "" then
    callback({})
    return
  end

  runCommand("iw dev " .. shellQuote(iface) .. " station dump 2>/dev/null", function(stationResult)
    local stations = {}
    if stationResult.exitCode == 0 then
      stations = parseIwStations(stationResult.stdout)
    end

    runCommand("ip neigh show dev " .. shellQuote(iface) .. " 2>/dev/null || ip neigh", function(neighResult)
      local neigh = {}
      if neighResult.exitCode == 0 then
        neigh = parseIpNeigh(neighResult.stdout)
      end

      callback(mergeClients(stations, neigh))
    end)
  end)
end

local function parseStatusOutput(stdout)
  local res = {
    active = false,
    iface = "wlan0",
    ssid = "FedoraHotspot",
    gateway = "",
    uplink = "wifi",
    wifiState = "enabled",
  }
  for line in tostring(stdout or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k == "HOTSPOT_ACTIVE" then
      res.active = (v == "true")
    elseif k == "HOTSPOT_IFACE" and v ~= "" then
      res.iface = v
    elseif k == "HOTSPOT_SSID" and v ~= "" then
      res.ssid = v
    elseif k == "HOTSPOT_PASSWORD" then
      res.password = v
    elseif k == "HOTSPOT_GATEWAY" then
      res.gateway = v
    elseif k == "HOTSPOT_UPLINK" then
      res.uplink = v
    elseif k == "WIFI_STATE" then
      res.wifiState = v
    elseif k == "UPLINK_MODE" and v ~= "" then
      res.uplinkMode = v
    elseif k == "SHARE_WARP" then
      res.shareWarp = (v ~= "false")
    elseif k == "WARP_ACTIVE" then
      res.warpActive = (v == "true")
    end
  end
  return res
end

local function findActiveHotspot(callback)
  runCommand(getHotspotScript() .. " status", function(result)
    if result.exitCode ~= 0 then
      callback(nil, "Status check failed")
      return
    end

    local parsed = parseStatusOutput(result.stdout)
    if parsed.active then
      callback({
        active = true,
        interface = parsed.iface,
        ssid = parsed.ssid,
        password = parsed.password,
        gateway = parsed.gateway,
        uplink = parsed.uplink,
        uplinkMode = parsed.uplinkMode,
        shareWarp = parsed.shareWarp,
        warpActive = parsed.warpActive,
        wifiState = parsed.wifiState,
      })
    else
      callback(nil, nil, parsed)
    end
  end)
end

local function completeRefresh(callback, active)
  refreshing = false
  if callback then callback(active) end
  if refreshAgain then
    refreshAgain = false
    refresh()
  end
end

refresh = function(callback)
  if not available then
    status.active = false
    status.clients = {}
    publish(noctalia.tr("error.missing_dependencies"))
    if callback then callback(false) end
    return
  end

  if refreshing then
    refreshAgain = true
    if callback then callback(status.active) end
    return
  end

  refreshing = true

  findActiveHotspot(function(info, err, parsedState)
    if err ~= nil then
      status.active = false
      status.clients = {}
      publish(err)
      completeRefresh(callback, false)
      return
    end

    if info == nil then
      status.active = false
      status.ssid = parsedState and parsedState.ssid or noctalia.getConfig("ssid") or "LinuxHotspot"
      status.password = (parsedState and parsedState.password ~= nil and parsedState.password ~= "" and parsedState.password) or (noctalia.getConfig("password") or "HotspotPassword123")
      status.interface = parsedState and parsedState.iface or (noctalia.getConfig("interface") or "wlan0")
      status.gateway = ""
      status.uplink = parsedState and parsedState.uplink or "wifi"
      status.uplinkMode = parsedState and parsedState.uplinkMode or "auto"
      status.shareWarp = parsedState == nil or parsedState.shareWarp ~= false
      status.warpActive = parsedState and parsedState.warpActive or false
      status.wifiState = parsedState and parsedState.wifiState or "enabled"
      status.clients = {}
      publish()
      completeRefresh(callback, false)
      return
    end

    status.active = true
    status.ssid = info.ssid
    status.password = (info.password ~= nil and info.password ~= "" and info.password) or (noctalia.getConfig("password") or "HotspotPassword123")
    status.interface = info.interface
    status.gateway = info.gateway
    status.uplink = info.uplink
    status.uplinkMode = info.uplinkMode or "auto"
    status.shareWarp = info.shareWarp ~= false
    status.warpActive = info.warpActive == true
    status.wifiState = info.wifiState

    fetchClients(info.interface, function(clients)
      status.clients = clients
      publish()
      completeRefresh(callback, true)
    end)
  end)
end

local function finishToggle(expectedActive, result)
  if result.exitCode ~= 0 then
    busy = false
    local detail = noctalia.string.trim(result.stderr or "")
    if detail == "" then detail = noctalia.string.trim(result.stdout or "") end
    if detail == "" then detail = noctalia.tr("error.command_failed") end
    publish(detail)
    showNotification(noctalia.tr("title"), detail, "alert-circle", "critical")
    refresh()
    return
  end

  refresh(function(currentActive)
    busy = false
    publish()

    if currentActive ~= expectedActive then
      showNotification(noctalia.tr("title"), noctalia.tr("error.state_mismatch"), "alert-circle", "critical")
    elseif currentActive then
      showNotification(
        noctalia.tr("notification.enabled.title"),
        noctalia.tr("notification.enabled.body", { ssid = status.ssid or "FedoraHotspot" }),
        "wifi",
        "normal"
      )
    else
      showNotification(
        noctalia.tr("notification.disabled.title"),
        noctalia.tr("notification.disabled.body"),
        "wifi-off",
        "normal"
      )
    end
  end)
end

local function startHotspot()
  local ok, ssidOrError, password = validateSettings()
  if not ok then
    busy = false
    publish(ssidOrError)
    showNotification(noctalia.tr("title"), ssidOrError, "alert-circle", "critical")
    return
  end

  local command = getHotspotScript() .. " start " .. shellQuote(ssidOrError) .. " " .. shellQuote(password)
  runCommand(command, function(result)
    finishToggle(true, result)
  end, 25000)
end

local function stopHotspot()
  local command = getHotspotScript() .. " stop"
  runCommand(command, function(result)
    finishToggle(false, result)
  end, 15000)
end

setActive = function(nextActive)
  if busy or not available then return end

  if nextActive then
    local ok, message = validateSettings()
    if not ok then
      publish(message)
      showNotification(noctalia.tr("title"), message, "alert-circle", "critical")
      return
    end
  end

  busy = true
  publish()

  if nextActive then
    startHotspot()
  else
    stopHotspot()
  end
end

local function handleCommand(commandObj)
  local action = type(commandObj) == "table" and commandObj.action or tostring(commandObj)

  if action == "toggle" then
    setActive(not status.active)
  elseif action == "enable" then
    setActive(true)
  elseif action == "disable" then
    setActive(false)
  elseif action == "refresh" or action == "status" then
    refresh()
  elseif action == "set_credentials" and type(commandObj) == "table" then
    local newSsid = commandObj.ssid
    local newPass = commandObj.password
    if newSsid and newPass then
      runCommand(getHotspotScript() .. " set-credentials " .. shellQuote(newSsid) .. " " .. shellQuote(newPass), function(res)
        if res.exitCode == 0 then
          showNotification(noctalia.tr("title"), "Credentials updated for " .. newSsid, "check", "normal")
          refresh()
        else
          showNotification(noctalia.tr("title"), res.stderr ~= "" and res.stderr or "Failed to update credentials", "alert-circle", "critical")
        end
      end)
    end
  elseif action == "toggle_wifi" then
    runCommand(getHotspotScript() .. " toggle-wifi", function(res)
      refresh()
    end)
  elseif action == "set_option" and type(commandObj) == "table" then
    local key = tostring(commandObj.key or "")
    local val = tostring(commandObj.value or "")
    if key ~= "" and val ~= "" then
      runCommand(getHotspotScript() .. " set-option " .. shellQuote(key) .. " " .. shellQuote(val), function(res)
        if res.exitCode ~= 0 then
          showNotification(noctalia.tr("title"), res.stderr ~= "" and res.stderr or "Failed to update option", "alert-circle", "critical")
        end
        refresh()
      end)
    end
  end
end

noctalia.state.watch(COMMAND_KEY, function(command)
  if type(command) ~= "table" then return end
  handleCommand(command)
end)

publish(available and "" or noctalia.tr("error.missing_dependencies"))

local function checkAutostart()
  local autostart = noctalia.getConfig("autostart") or false
  
  if autostart and not status.active then
    busy = true
    publish()
    startHotspot()
  end
end

refresh(checkAutostart)

function update()
  local seconds = tonumber(noctalia.getConfig("refresh_interval")) or 5
  noctalia.setUpdateInterval(math.max(2, seconds) * 1000)
  if not busy then
    refresh()
  end
end

function onConfigChanged()
  update()
end

function onIpc(event, _payload)
  handleCommand(event)
end
