--!nonstrict

local opened = false
local render

local status = noctalia.state.get("hotspot_status") or {
  active = false,
  busy = false,
  available = true,
  clients = {},
  clientCount = 0,
  error = "",
  ssid = "FedoraHotspot",
  wifiState = "enabled",
  uplink = "wifi",
}

local editSsid = status.ssid or "FedoraHotspot"
local editPassword = "FedoraHotspot123"
local showPassword = false
local showSettings = false
local inputKeyRev = 0

local function sendCommand(actionOrObj)
  if type(actionOrObj) == "string" then
    noctalia.state.set("hotspot_command", { action = actionOrObj })
  else
    noctalia.state.set("hotspot_command", actionOrObj)
  end
end

local function phaseDetails()
  if status.busy == true then
    if status.active == true then
      return "Stopping Hotspot…", "Disconnecting clients and stopping AP…", "on_surface_variant", "loader-2"
    end
    return "Starting Hotspot…", "Setting up virtual AP and internet routing…", "on_surface_variant", "loader-2"
  end

  if status.active == true then
    local modeDesc = (status.uplink == "wifi") and "Sharing Wi-Fi (Repeater Mode)" or "Sharing Ethernet"
    return "Hotspot Active", (status.ssid or "FedoraHotspot") .. " · " .. modeDesc, "tertiary", "router"
  end

  if status.available == false then
    local message = status.error
    if message == nil or message == "" then
      message = "Required wireless tools not found"
    end
    return "Hotspot Unavailable", message, "error", "alert-circle"
  end

  return "Hotspot Off", "Click Start to share your connection", "on_surface_variant", "wifi-off"
end

local function clientRow(client)
  local subtitle = client.mac
  if client.ip ~= nil and client.ip ~= "" then
    subtitle = client.ip .. "  ·  " .. client.mac
  end

  local trailing = nil
  if client.signal ~= nil then
    trailing = ui.label({
      text = tostring(client.signal) .. " dBm",
      fontSize = 11,
      color = "on_surface_variant",
    })
  end

  return ui.row({
    align = "center",
    gap = 10,
    paddingH = 14,
    paddingV = 10,
    fill = "surface_container/0.35",
    radius = 10,
  }, {
    ui.glyph({ name = "device-mobile", size = 18, color = "primary" }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = client.ip ~= "" and client.ip or client.mac, fontWeight = "medium", maxLines = 1 }),
      ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    trailing,
  })
end

render = function()
  local busy = status.busy == true
  local active = status.active == true
  local canToggle = status.available ~= false and not busy
  local stateTitle, stateMessage, stateColor, stateGlyph = phaseDetails()

  local actionText = "Start Hotspot"
  local actionGlyph = "player-play"
  local actionVariant = "primary"

  if active then
    actionText = "Stop Hotspot"
    actionGlyph = "player-stop"
    actionVariant = "destructive"
  elseif busy then
    actionText = active and "Stopping…" or "Starting…"
    actionGlyph = "loader-2"
  end

  local isWifiOn = (status.wifiState == "enabled")

  local children = {
    -- Header Row
    ui.row({ align = "center", justify = "space_between", gap = 8 }, {
      ui.row({ align = "center", gap = 9, flexGrow = 1 }, {
        ui.glyph({ name = "router", size = 20, color = "primary" }),
        ui.label({ text = "Wi-Fi Hotspot", fontSize = 16, fontWeight = "bold" }),
      }),
      ui.button({
        glyph = "settings",
        variant = "ghost",
        tooltip = "Edit Name & Password",
        onClick = "onToggleSettingsView",
      }),
      ui.button({
        glyph = "refresh",
        variant = "ghost",
        tooltip = "Refresh Status",
        enabled = not busy,
        onClick = "onRefresh",
      }),
      ui.button({
        glyph = "close",
        variant = "ghost",
        tooltip = "Close",
        onClick = "onCloseClicked",
      }),
    }),

    -- Status Card
    ui.row({
      align = "center",
      gap = 12,
      fill = "surface_container/0.45",
      radius = 10,
      padding = 12,
    }, {
      ui.glyph({ name = stateGlyph, size = 22, color = stateColor }),
      ui.column({ gap = 3, flexGrow = 1 }, {
        ui.label({ text = stateTitle, fontWeight = "bold", color = stateColor }),
        ui.label({ text = stateMessage, color = "on_surface_variant", maxLines = 2 }),
      }),
    }),
  }

  -- Action Button: Start / Stop Hotspot
  table.insert(children, ui.button({
    text = actionText,
    glyph = actionGlyph,
    variant = actionVariant,
    controlSize = "lg",
    enabled = canToggle,
    onClick = "onToggle",
  }))

  -- Wi-Fi Radio Row: Turn off / on Wi-Fi
  table.insert(children, ui.row({
    align = "center",
    justify = "space_between",
    fill = "surface_container/0.30",
    radius = 10,
    paddingH = 12,
    paddingV = 8,
  }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = isWifiOn and "wifi" or "wifi-off", size = 18, color = isWifiOn and "primary" or "on_surface_variant" }),
      ui.column({ gap = 2 }, {
        ui.label({ text = "Wi-Fi Radio", fontWeight = "medium", fontSize = 13 }),
        ui.label({ text = isWifiOn and "Wi-Fi is ON" or "Wi-Fi is OFF", fontSize = 11, color = "on_surface_variant" }),
      }),
    }),
    ui.button({
      text = isWifiOn and "Turn Off Wi-Fi" or "Turn On Wi-Fi",
      variant = isWifiOn and "outline" or "primary",
      controlSize = "sm",
      glyph = isWifiOn and "power" or "wifi",
      onClick = "onToggleWifi",
    }),
  }))

  -- Inline Credentials Editor Card (Name & Password)
  if showSettings then
    table.insert(children, ui.column({
      gap = 8,
      fill = "surface_container/0.50",
      radius = 10,
      padding = 12,
    }, {
      ui.row({ align = "center", justify = "space_between" }, {
        ui.row({ align = "center", gap = 6 }, {
          ui.glyph({ name = "key", size = 16, color = "primary" }),
          ui.label({ text = "Change Name & Password", fontWeight = "bold", fontSize = 13 }),
        }),
        ui.button({
          glyph = "external-link",
          variant = "ghost",
          tooltip = "Open System Settings",
          controlSize = "xs",
          onClick = "onOpenSystemSettings",
        }),
      }),
      ui.label({ text = "Hotspot Name (SSID):", fontSize = 11, color = "on_surface_variant" }),
      ui.input({
        key = "ssid_input_" .. tostring(inputKeyRev),
        value = editSsid,
        placeholder = "e.g. MyHotspot",
        controlSize = "sm",
        onChange = "onSsidChange",
      }),
      ui.label({ text = "Password (min 8 chars):", fontSize = 11, color = "on_surface_variant" }),
      ui.input({
        key = "pass_input_" .. tostring(inputKeyRev),
        value = editPassword,
        placeholder = "At least 8 characters",
        password = not showPassword,
        controlSize = "sm",
        onChange = "onPasswordChange",
      }),
      ui.row({ justify = "space_between", align = "center", gap = 8, paddingV = 4 }, {
        ui.button({
          text = showPassword and "Hide Password" or "Show Password",
          variant = "ghost",
          controlSize = "xs",
          glyph = showPassword and "eye-off" or "eye",
          onClick = "onToggleShowPassword",
        }),
        ui.button({
          text = "Save Credentials",
          variant = "primary",
          controlSize = "sm",
          glyph = "check",
          onClick = "onSaveCredentials",
        }),
      }),
    }))
  end

  -- Connected Devices Header
  table.insert(children, ui.row({ align = "center", justify = "space_between", paddingH = 2 }, {
    ui.label({
      text = "Connected Devices",
      fontWeight = "medium",
      color = "on_surface_variant",
    }),
    ui.label({
      text = tostring(status.clientCount or #(status.clients or {})),
      fontSize = 12,
      fontWeight = "bold",
      color = "primary",
    }),
  }))

  -- Connected Clients List
  local clients = status.clients or {}
  if #clients == 0 then
    table.insert(children, ui.label({
      text = active and "No devices connected yet." or "Start hotspot to connect other devices.",
      color = "on_surface_variant",
      maxLines = 2,
    }))
  else
    local listChildren = {}
    for _, client in ipairs(clients) do
      table.insert(listChildren, clientRow(client))
    end
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 8 }, listChildren))
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10 }, children))
end

noctalia.state.watch("hotspot_status", function(value)
  if type(value) ~= "table" then return end
  status = value
  if editSsid == "FedoraHotspot" and status.ssid and status.ssid ~= "" then
    editSsid = status.ssid
  end
  if opened then render() end
end)

function onOpen(_context)
  opened = true
  status = noctalia.state.get("hotspot_status") or status
  if status.ssid and status.ssid ~= "" then
    editSsid = status.ssid
  end
  sendCommand("refresh")
  render()
end

function onClose()
  opened = false
end

function onCloseClicked()
  panel.close()
end

function onToggle()
  if status.busy == true or status.available == false then return end
  sendCommand("toggle")
end

function onRefresh()
  sendCommand("refresh")
end

function onToggleWifi()
  sendCommand("toggle_wifi")
end

function onToggleSettingsView()
  showSettings = not showSettings
  render()
end

function onOpenSystemSettings()
  noctalia.runAsync("noctalia msg settings-open-plugin cleboost/hotspot")
end

function onSsidChange(val)
  if type(val) == "string" then
    editSsid = val
  end
end

function onPasswordChange(val)
  if type(val) == "string" then
    editPassword = val
  end
end

function onToggleShowPassword()
  showPassword = not showPassword
  inputKeyRev += 1
  render()
end

function onSaveCredentials()
  local s = noctalia.string.trim(editSsid)
  local p = noctalia.string.trim(editPassword)
  if s == "" then
    noctalia.notifyError("Wi-Fi Hotspot", "Hotspot name cannot be empty.")
    return
  end
  if #p < 8 then
    noctalia.notifyError("Wi-Fi Hotspot", "Password must be at least 8 characters.")
    return
  end
  sendCommand({ action = "set_credentials", ssid = s, password = p })
  showSettings = false
  render()
end
