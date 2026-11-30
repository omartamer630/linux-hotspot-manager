# Linux Wi-Fi Hotspot Manager

A robust Wi-Fi Hotspot manager and desktop integration for Linux (Fedora, Ubuntu, Debian, Arch Linux, openSUSE) and **Noctalia Shell** (Wayland / Hyprland).

It supports **Single-Card Wi-Fi Repeating** (sharing an active Wi-Fi connection through a virtual Access Point on the same wireless adapter), **Ethernet Uplink Sharing**, **Cloudflare WARP and VPN Coexistence**, auto-detection of network interfaces, and comprehensive GUI controls integrated directly into **Noctalia Bar**, the **Control Center**, and a dedicated **Popup Panel** (or usable standalone from CLI on any desktop environment).

---

## Features

- **Single-Card Wi-Fi Repeating**: Connects to an upstream Wi-Fi network on the primary wireless interface while simultaneously broadcasting an independent virtual Access Point (`ap0`) on the same physical chip.
- **Ethernet Sharing**: Automatically detects active wired Ethernet uplinks and shares the connection with wireless clients.
- **Cloudflare WARP and VPN Coexistence**: Custom routing policies and firewall configurations prevent WARP or local VPN interfaces from intercepting or blackholing forwarded client traffic.
- **Direct Public DNS Provisioning**: Distributes public DNS servers (`1.1.1.1` and `8.8.8.8`) via DHCP, ensuring client devices (Android, iOS) pass captive-portal and connectivity checks without latency.
- **Noctalia Desktop Integration**:
  - **Top Bar Widget**: Displays live hotspot status and connected client count badge, with left-click to open panel and right-click to toggle state.
  - **Control Center Shortcut**: Quick toggle tile alongside standard network shortcuts.
  - **Interactive Management Panel**: Displays gateway status, active client details (IP address, MAC address, and signal strength in dBm), and controls.
- **Inline Credential Configuration**: Update SSID and WPA2 passphrase directly inside the management panel without restarting the shell.
- **Hardware Radio Control**: Toggle the physical Wi-Fi radio on or off directly from the panel.

---

## Repository Structure

```
linux-hotspot-manager/
├── install.sh              # Installation and configuration script
├── README.md               # Main project documentation
├── scripts/
│   └── manage-hotspot.sh   # Low-level network management backend and CLI
├── plugin/
│   ├── plugin.toml         # Noctalia plugin manifest
│   ├── panel.luau          # GUI panel with inline configuration and client table
│   ├── service.luau        # Background monitoring service and IPC handler
│   ├── shortcut.luau       # Control Center shortcut definition
│   ├── widget.luau         # Top bar status widget definition
│   ├── thumbnail.webp      # Plugin visual asset
│   └── translations/
│       └── en.json         # English localization dictionary
└── docs/
    ├── architecture.md     # Technical network architecture and packet routing design
    └── troubleshooting.md  # Diagnostic workflows and common issue resolutions
```

---

## Prerequisites

Before installation, verify that the following system packages and utilities are available on your system:

- `linux-wifi-hotspot` (`create_ap`)
- `hostapd`
- `dnsmasq`
- `iw`
- `NetworkManager` (`nmcli`)
- `firewalld` (optional; automated forwarding rules are configured if active)

The automated `install.sh` script detects your package manager and configures dependencies automatically. Manual installation commands for major distributions:

### Fedora / RHEL
```bash
sudo dnf copr enable -y zinix01/linux-wifi-hotspot
sudo dnf install -y linux-wifi-hotspot hostapd dnsmasq iw NetworkManager
```

### Ubuntu / Debian
```bash
sudo add-apt-repository -y ppa:lakinduakash/lwh
sudo apt update
sudo apt install -y linux-wifi-hotspot hostapd dnsmasq iw network-manager
```

### Arch Linux
```bash
sudo pacman -S --needed iw hostapd dnsmasq networkmanager
yay -S --needed linux-wifi-hotspot
```

### openSUSE
```bash
sudo zypper install -y hostapd dnsmasq iw NetworkManager
```

---

## Installation

Clone the repository and run the automated installation script:

```bash
git clone git@github.com:omartamer630/linux-hotspot-manager.git
cd linux-hotspot-manager
chmod +x install.sh
./install.sh
```

The installer performs the following operations:
1. Verifies and installs missing system dependencies (`iw`, `nmcli`, `dnsmasq`, `hostapd`, `create_ap`).
2. Configures `firewalld` inter-zone forwarding policies (`hotspot-forward`) and trusted interfaces/subnets (`ap0`, Wi-Fi interface, `192.168.12.0/24`, `10.42.0.0/24`) when `firewalld` is active.
3. Installs `manage-hotspot.sh` to `~/.local/bin/manage-hotspot.sh` (symlink) and `~/manage-hotspot.sh` (copy).
4. Materializes the plugin files into `~/.local/state/noctalia/plugins/materialized/community/hotspot/` (when Noctalia is detected) and reloads the shell configuration.

---

## Usage

### 1. Noctalia Desktop GUI
- **Top Bar Widget**:
  - **Left-Click**: Opens the Hotspot Management Panel.
  - **Right-Click**: Toggles the hotspot on or off immediately.
- **Control Center**:
  - Click the **Wi-Fi Hotspot** tile in the shortcut grid to toggle connection status.
- **Management Panel**:
  - **Start / Stop Hotspot**: Controls the active hotspot session.
  - **Wi-Fi Radio**: Toggles the physical Wi-Fi radio on or off.
  - **Settings**: Reveals the inline credential editor to update network SSID and password.
  - **Connected Devices**: Displays connected clients in real time with IP, MAC, and signal strength.

### 2. Command Line Interface (`manage-hotspot.sh`)

The management script is located in `~/.local/bin/manage-hotspot.sh`:

```bash
# Start the hotspot (automatically detects upstream Wi-Fi or Ethernet)
manage-hotspot.sh start

# Start with custom credentials
manage-hotspot.sh start "NetworkSSID" "Passphrase123"

# Stop the active hotspot
manage-hotspot.sh stop

# Toggle hotspot state
manage-hotspot.sh toggle

# Persist new credentials
manage-hotspot.sh set-credentials "NetworkSSID" "Passphrase123"

# Toggle the physical Wi-Fi radio
manage-hotspot.sh toggle-wifi

# View current hotspot status, interface, and connected clients
manage-hotspot.sh status

# Check whether hotspot is active (exit code 0 if active, 1 otherwise)
manage-hotspot.sh is-active
```

### 3. Noctalia IPC Interface

Control the plugin directly through the Noctalia command-line IPC:

```bash
# Toggle hotspot state
noctalia msg plugin cleboost/hotspot:hotspot all toggle

# Toggle the management panel
noctalia msg panel-toggle cleboost/hotspot:panel

# Open plugin settings dialog
noctalia msg settings-open-plugin cleboost/hotspot
```

---

## Configuration Reference

Persistent configuration values are stored in Noctalia's `~/.local/state/noctalia/settings.toml` (or `~/.config/hotspot/config` when used standalone without Noctalia):

```toml
[plugin_settings."cleboost/hotspot"]
autostart = true
interface = ""
ssid = "Noctalia Hotspot"
password = ""
refresh_interval = 5
```

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `autostart` | boolean | `true` | Automatically initialize the hotspot on shell startup. |
| `interface` | string | `""` | Wireless interface name (auto-detected via `nmcli`/`iw`/`sysfs` when empty). |
| `ssid` | string | `"Noctalia Hotspot"` | Broadcast network name. |
| `password` | string | `""` | WPA2 pre-shared key (minimum 8 characters when set). |
| `refresh_interval` | integer | `5` | Client polling frequency in seconds (`min = 2`, `max = 60`). |

---

## Additional Documentation

- [Architecture & Network Design](docs/architecture.md): Packet routing, virtual interface lifecycle, and firewall details.
- [Troubleshooting & Diagnostics](docs/troubleshooting.md): Step-by-step diagnostic procedures and issue resolutions.
