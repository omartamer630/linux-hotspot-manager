# Noctalia Wi-Fi Hotspot Manager

A modern, high-performance Wi-Fi Hotspot integration for **Noctalia Shell** on Linux (Wayland / Hyprland / Fedora).

Supports **Single-Card Wi-Fi Repeating** (sharing your active Wi-Fi connection over a virtual Access Point on the same adapter), **Ethernet Sharing**, **Cloudflare WARP/VPN coexistence**, and full GUI control via **Noctalia Bar**, **Control Center**, and an interactive **Popup Panel**.

---

## ✨ Features

- 🔄 **Single-Card Wi-Fi Repeater Mode**: Connects to your home/work Wi-Fi on `wlp4s0` while simultaneously broadcasting a separate Hotspot (`ap0`) on the same physical chip.
- 🌐 **Ethernet Internet Sharing**: Automatically detects Ethernet uplink (`enp3s0`) and shares wired internet to wireless clients.
- 🛡️ **Cloudflare WARP & VPN Bypass**: Custom firewall mangle rules prevent WARP or local VPNs from blackholing forwarded client traffic.
- ⚡ **Direct Public DNS**: Distributes `1.1.1.1` and `8.8.8.8` via DHCP so Android and iOS devices instantly pass captive portal and connectivity checks without stalling.
- 🎛️ **Full GUI Controls in Noctalia**:
  - **Top Bar Widget**: Shows hotspot status, client count badge, and left-click panel / right-click toggle.
  - **Control Center Shortcut**: Quick toggle button alongside Wi-Fi and Bluetooth.
  - **Interactive Panel**: Displays gateway, connected clients (IP, MAC, Signal dBm), and inline controls.
- ✏️ **Inline Credential Editor**: Change Hotspot Name (SSID) and WPA2 Password directly inside the GUI panel.
- 📶 **One-Click Wi-Fi Radio Switch**: Toggle the physical Wi-Fi radio ON/OFF from within the panel.

---

## 📁 Repository Structure

```
noctalia-hotspot/
├── install.sh              # One-shot installation and setup script
├── README.md               # Main project documentation
├── scripts/
│   └── manage-hotspot.sh   # Low-level network manager & CLI tool
├── plugin/
│   ├── plugin.toml         # Noctalia plugin manifest
│   ├── panel.luau          # GUI panel with inline settings & client list
│   ├── service.luau        # Background monitoring service & IPC handler
│   ├── shortcut.luau       # Control Center shortcut definition
│   ├── widget.luau         # Top bar status icon & action handler
│   ├── thumbnail.webp      # Plugin icon thumbnail
│   └── translations/
│       └── en.json         # English localization dictionary
└── docs/
    ├── architecture.md     # Technical network architecture & packet flow
    └── troubleshooting.md  # Diagnostics and common issues resolution
```

---

## 🚀 Quick Start / Installation

Run the automated installer:

```bash
cd /home/omartamer/work/noctalia-hotspot
chmod +x install.sh
./install.sh
```

The installer will:
1. Verify system packages (`linux-wifi-hotspot`, `hostapd`, `dnsmasq`, `iw`, `nmcli`).
2. Configure firewalld inter-zone forwarding policies (`hotspot-forward`).
3. Set up direct PREROUTING mangle rules for Cloudflare WARP compatibility.
4. Materialize the plugin files into Noctalia's plugin state.
5. Reload Noctalia to make the widget and shortcut active.

---

## 🖥️ Usage

### 1. From the Noctalia Desktop GUI
- **Top Bar Widget**:
  - **Left-Click**: Opens the Hotspot Panel.
  - **Right-Click**: Quickly turns the Hotspot **ON / OFF**.
- **Control Center**:
  - Click the **Wi-Fi Hotspot** tile in your shortcuts grid to toggle on/off.
- **Inside the Hotspot Panel**:
  - Click **Start Hotspot** / **Stop Hotspot**.
  - Click **Turn Off Wi-Fi** / **Turn On Wi-Fi** to manage the physical wireless radio.
  - Click **⚙ (Settings)** in the top header to reveal the **Inline Credential Editor**.
  - Inspect **Connected Devices** in real-time with their IP address, MAC address, and Wi-Fi signal strength.

### 2. From the Command Line (`manage-hotspot.sh`)
```bash
# Start the hotspot (auto-detects uplink)
~/manage-hotspot.sh start

# Start with custom credentials
~/manage-hotspot.sh start "MyNetwork" "SecretPass123"

# Stop the hotspot
~/manage-hotspot.sh stop

# Toggle hotspot state
~/manage-hotspot.sh toggle

# Change credentials permanently
~/manage-hotspot.sh set-credentials "NewName" "NewPassword123"

# Toggle physical Wi-Fi radio
~/manage-hotspot.sh toggle-wifi

# View current hotspot & uplink status
~/manage-hotspot.sh status
```

### 3. Via Noctalia IPC
```bash
# Toggle hotspot
noctalia msg plugin cleboost/hotspot:hotspot all toggle

# Toggle popup panel
noctalia msg panel-toggle cleboost/hotspot:panel

# Open native settings
noctalia msg settings-open-plugin cleboost/hotspot
```

---

## ⚙️ Configuration Reference

Hotspot credentials and settings are persisted in Noctalia's `settings.toml`:

```toml
[plugin_settings."cleboost/hotspot"]
autostart = false
interface = "wlp4s0"
ssid = "FedoraHotspot"
password = "FedoraHotspot123"
refresh_interval = 5
```

---

## 📖 Further Reading

- [docs/architecture.md](docs/architecture.md): Detailed packet routing, iptables, virtual interface creation, and WARP bypass details.
- [docs/troubleshooting.md](docs/troubleshooting.md): Step-by-step diagnostic commands and solutions for connection/firewall issues.
