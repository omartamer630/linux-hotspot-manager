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
  ssid = "LinuxHotspot",
  password = "",
  wifiState = "enabled",
  uplink = "wifi",
  uplinkMode = "auto",
  shareWarp = true,
  warpActive = false,
}

local editSsid = status.ssid or "LinuxHotspot"
local editPassword = status.password or "HotspotPassword123"
local showPassword = false
local showMainPassword = false
local showQr = false
local qrPath = ""
local qrSignature = ""
local qrRev = 0
local qrError = ""
local showSettings = false
local inputKeyRev = 0

local function currentSsid()
  if status.ssid ~= nil and status.ssid ~= "" then
    return status.ssid
  end
  return noctalia.getConfig("ssid") or "LinuxHotspot"
end

local function currentPassword()
  if status.password ~= nil and status.password ~= "" then
    return status.password
  end
  local cfgPass = noctalia.getConfig("password")
  if cfgPass ~= nil and cfgPass ~= "" then
    return cfgPass
  end
  return "HotspotPassword123"
end

local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function escapeWifiQr(value)
  local s = tostring(value or "")
  s = s:gsub("\\", "\\\\")
  s = s:gsub(";", "\\;")
  s = s:gsub(",", "\\,")
  s = s:gsub(":", "\\:")
  s = s:gsub('"', '\\"')
  return s
end

local function ensureQrCode(force)
  local ssid = currentSsid()
  local pass = currentPassword()
  local sig = ssid .. "\0" .. pass
  if not force and qrSignature == sig and qrPath ~= "" and noctalia.fileExists(qrPath) then
    return
  end

  qrSignature = sig
  qrRev += 1
  local outPath = "/tmp/noctalia-hotspot-qr-" .. tostring(qrRev) .. ".png"
  local payload = "WIFI:T:WPA;S:" .. escapeWifiQr(ssid) .. ";P:" .. escapeWifiQr(pass) .. ";;"
  qrError = ""

  local cmd = "rm -f /tmp/noctalia-hotspot-qr-*.png && qrencode -t PNG -s 8 -m 2 -o " .. shellQuote(outPath) .. " " .. shellQuote(payload)
  noctalia.runAsync(cmd, function(res)
    if res.exitCode == 0 and noctalia.fileExists(outPath) then
      qrPath = outPath
      qrError = ""
    else
      qrPath = ""
      qrError = "qrencode not available to generate QR code."
    end
    if opened then render() end
  end)
end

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

  local headerRow = ui.row({ align = "center", justify = "space_between", gap = 8 }, {
    ui.row({ align = "center", gap = 9, flexGrow = 1 }, {
      ui.glyph({ name = "router", size = 20, color = "primary" }),
      ui.label({ text = "Wi-Fi Hotspot", fontSize = 16, fontWeight = "bold" }),
    }),
    ui.button({
      glyph = "qrcode",
      variant = showQr and "primary" or "ghost",
      tooltip = showQr and "Hide QR Code" or "Show QR Code to Connect",
      onClick = "onToggleQr",
    }),
    ui.button({
      glyph = "settings",
      variant = showSettings and "primary" or "ghost",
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
  })

  local children = {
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

  -- Network Credentials & QR Quick Card
  local ssidDisplay = currentSsid()
  local passDisplay = currentPassword()
  table.insert(children, ui.row({
    align = "center",
    justify = "space_between",
    gap = 8,
    fill = "surface_container/0.30",
    radius = 10,
    paddingH = 12,
    paddingV = 8,
  }, {
    ui.row({ align = "center", gap = 8, flexGrow = 1 }, {
      ui.glyph({ name = "key", size = 18, color = "primary" }),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = "Network: " .. ssidDisplay, fontWeight = "medium", fontSize = 13, maxLines = 1 }),
        ui.label({
          text = "Password: " .. (showMainPassword and passDisplay or "••••••••••••"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }),
    }),
    ui.row({ align = "center", gap = 4 }, {
      ui.button({
        glyph = "edit",
        variant = showSettings and "primary" or "ghost",
        controlSize = "xs",
        tooltip = "Edit Name & Password",
        onClick = "onToggleSettingsView",
      }),
      ui.button({
        glyph = showMainPassword and "eye-off" or "eye",
        variant = "ghost",
        controlSize = "xs",
        tooltip = showMainPassword and "Hide Password" or "Show Password",
        onClick = "onToggleMainPassword",
      }),
      ui.button({
        glyph = "qrcode",
        variant = showQr and "primary" or "outline",
        controlSize = "xs",
        tooltip = showQr and "Hide QR Code" or "Show QR Code",
        onClick = "onToggleQr",
      }),
    }),
  }))

  -- QR Code Card
  if showQr then
    local qrContent
    if qrPath ~= "" and noctalia.fileExists(qrPath) then
      qrContent = ui.image({
        width = 180,
        height = 180,
        path = qrPath,
        fit = "contain",
        radius = 8,
      })
    elseif qrError ~= "" then
      qrContent = ui.label({ text = qrError, color = "error", fontSize = 12, maxLines = 2 })
    else
      qrContent = ui.label({ text = "Generating QR code…", color = "on_surface_variant", fontSize = 12 })
    end

    table.insert(children, ui.column({
      align = "center",
      gap = 8,
      fill = "surface_container/0.50",
      radius = 10,
      padding = 12,
    }, {
      ui.label({ text = "Scan to Connect", fontWeight = "bold", fontSize = 13 }),
      qrContent,
      ui.label({ text = "SSID: " .. ssidDisplay, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }))
  end

  -- Uplink Mode & WARP Routing Row
  local currentMode = status.uplinkMode or "auto"
  local shareWarp = status.shareWarp ~= false
  local warpActive = status.warpActive == true

  table.insert(children, ui.column({
    gap = 8,
    fill = "surface_container/0.30",
    radius = 10,
    paddingH = 12,
    paddingV = 10,
  }, {
    ui.row({ align = "center", justify = "space_between", gap = 6 }, {
      ui.label({ text = "Uplink Mode", fontWeight = "medium", fontSize = 13 }),
      ui.row({ align = "center", gap = 4 }, {
        ui.button({
          text = "Auto",
          variant = currentMode == "auto" and "primary" or "ghost",
          controlSize = "xs",
          enabled = not busy,
          onClick = "onModeAuto",
        }),
        ui.button({
          text = "Wi-Fi",
          variant = currentMode == "wifi" and "primary" or "ghost",
          controlSize = "xs",
          enabled = not busy,
          onClick = "onModeWifi",
        }),
        ui.button({
          text = "Ethernet",
          variant = currentMode == "ethernet" and "primary" or "ghost",
          controlSize = "xs",
          enabled = not busy,
          onClick = "onModeEthernet",
        }),
      }),
    }),
    ui.row({ align = "center", justify = "space_between", gap = 8 }, {
      ui.column({ gap = 1 }, {
        ui.label({ text = "Share Cloudflare WARP", fontWeight = "medium", fontSize = 13 }),
        ui.label({
          text = warpActive and (shareWarp and "Routing hotspot via WARP" or "Bypassing WARP") or "WARP not connected",
          fontSize = 11,
          color = "on_surface_variant",
        }),
      }),
      ui.button({
        text = shareWarp and "ON" or "OFF",
        variant = shareWarp and "primary" or "outline",
        controlSize = "xs",
        enabled = not busy,
        onClick = "onToggleWarp",
      }),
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
    for _, client in ipairs(clients) do
      table.insert(children, clientRow(client))
    end
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
    headerRow,
    ui.scroll({ key = "hotspot-body-scroll", flexGrow = 1, gap = 10, align = "stretch" }, children),
  }))
end

noctalia.state.watch("hotspot_status", function(value)
  if type(value) ~= "table" then return end
  status = value
  if status.ssid and status.ssid ~= "" then
    editSsid = status.ssid
  end
  if status.password and status.password ~= "" then
    editPassword = status.password
  end
  if showQr then
    ensureQrCode(false)
  end
  if opened then render() end
end)

function onOpen(_context)
  opened = true
  status = noctalia.state.get("hotspot_status") or status
  editSsid = currentSsid()
  editPassword = currentPassword()
  if showQr then
    ensureQrCode(false)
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

function onToggleMainPassword()
  showMainPassword = not showMainPassword
  render()
end

function onToggleQr()
  showQr = not showQr
  if showQr then
    ensureQrCode(false)
  end
  render()
end

function onOpenSystemSettings()
  noctalia.runAsync("noctalia msg settings-open-plugin local/hotspot")
end

function onModeAuto()
  sendCommand({ action = "set_option", key = "uplink_mode", value = "auto" })
end

function onModeWifi()
  sendCommand({ action = "set_option", key = "uplink_mode", value = "wifi" })
end

function onModeEthernet()
  sendCommand({ action = "set_option", key = "uplink_mode", value = "ethernet" })
end

function onToggleWarp()
  local nextVal = (status.shareWarp == false) and "true" or "false"
  sendCommand({ action = "set_option", key = "share_warp", value = nextVal })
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
  status.ssid = s
  status.password = p
  if showQr then
    ensureQrCode(true)
  end
  showSettings = false
  render()
end
