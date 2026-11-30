#!/usr/bin/env bash
# ==============================================================================
# Robust Hotspot & Wi-Fi Manager for Linux / Hyprland / Noctalia Shell
# Supports Wi-Fi Repeating (single Wi-Fi adapter), Ethernet Sharing,
# Credential Management, and Wi-Fi Radio control.
# Compatible with Fedora, Debian, Ubuntu, Arch Linux, and generic Linux distros.
# ==============================================================================

set -eo pipefail

STANDALONE_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/hotspot/config"
SETTINGS_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/settings.toml"
VIRT_IFACE="ap0"
CON_NAME="DynamicHotspot"

run_privileged() {
    if [ "$EUID" -eq 0 ]; then
        "$@"
    elif command -v pkexec &>/dev/null; then
        pkexec "$@"
    elif command -v sudo &>/dev/null; then
        sudo "$@"
    else
        echo "[!] Error: Root privileges required but neither pkexec nor sudo was found." >&2
        return 1
    fi
}

CREATE_AP_BIN="$(command -v create_ap || echo "/usr/bin/create_ap")"
IW_BIN="$(command -v iw || echo "/usr/bin/iw")"

get_config_value() {
    local key="$1"
    local default_val="$2"

    if [ -f "$SETTINGS_FILE" ]; then
        local val
        val=$(awk -v k="$key" '
            $0 ~ /\[plugin_settings\."cleboost\/hotspot"\]/ { in_sec=1; next }
            in_sec && /^\[/ { in_sec=0 }
            in_sec && $1 == k {
                sub(/^[^=]*=[ \t]*/, "");
                gsub(/["\047]/, "");
                print $0;
                exit
            }
        ' "$SETTINGS_FILE" 2>/dev/null || true)
        if [ -n "$val" ]; then
            echo "$val"
            return
        fi
    fi

    if [ -f "$STANDALONE_CONFIG" ]; then
        local val
        val=$(grep -i "^${key}=" "$STANDALONE_CONFIG" 2>/dev/null | cut -d= -f2- | tr -d '"\047' || true)
        if [ -n "$val" ]; then
            echo "$val"
            return
        fi
    fi

    echo "$default_val"
}

detect_wifi_iface() {
    # 1. Environment variable override
    if [ -n "$WIFI_IFACE" ]; then
        echo "$WIFI_IFACE"
        return 0
    fi

    # 2. Configured in settings or standalone config
    local cfg_iface
    cfg_iface=$(get_config_value "interface" "")
    if [ -n "$cfg_iface" ] && [ -d "/sys/class/net/$cfg_iface" ]; then
        echo "$cfg_iface"
        return 0
    fi

    # 3. Detect via nmcli
    local nm_iface
    nm_iface=$(nmcli -t -f DEVICE,TYPE dev 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}')
    if [ -n "$nm_iface" ]; then
        echo "$nm_iface"
        return 0
    fi

    # 4. Detect via iw dev
    local iw_iface
    iw_iface=$(iw dev 2>/dev/null | awk '$1=="Interface"{print $2; exit}')
    if [ -n "$iw_iface" ]; then
        echo "$iw_iface"
        return 0
    fi

    # 5. Detect via sysfs
    for dev_path in /sys/class/net/*; do
        if [ -d "$dev_path/wireless" ] || [ -d "$dev_path/phy80211" ]; then
            basename "$dev_path"
            return 0
        fi
    done

    echo "wlan0"
}

WIFI_IFACE="$(detect_wifi_iface)"

get_active_eth_iface() {
    # 1. Check default route device
    local def_dev
    def_dev=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -n1)
    if [ -n "$def_dev" ] && [ "$def_dev" != "$WIFI_IFACE" ] && [ "$def_dev" != "$VIRT_IFACE" ] && [ "$def_dev" != "CloudflareWARP" ] && [ "$def_dev" != "docker0" ] && [[ ! "$def_dev" =~ ^br- ]] && [[ ! "$def_dev" =~ ^veth ]]; then
        echo "$def_dev"
        return 0
    fi

    # 2. Check all sysfs network interfaces with carrier 1 and inet
    for dev_path in /sys/class/net/*; do
        local dev
        dev=$(basename "$dev_path")
        if [ "$dev" = "lo" ] || [ "$dev" = "$WIFI_IFACE" ] || [ "$dev" = "$VIRT_IFACE" ] || [ "$dev" = "CloudflareWARP" ] || [ "$dev" = "docker0" ] || [[ "$dev" =~ ^br- ]] || [[ "$dev" =~ ^veth ]]; then
            continue
        fi
        if [ -f "$dev_path/carrier" ] && [ "$(cat "$dev_path/carrier" 2>/dev/null)" = "1" ]; then
            if ip -4 addr show dev "$dev" 2>/dev/null | grep -q "inet "; then
                echo "$dev"
                return 0
            fi
        fi
    done
    return 1
}

is_eth_active() {
    get_active_eth_iface >/dev/null 2>&1
}

get_internet_iface() {
    # 1. Prioritize CloudflareWARP if connected
    if [ -d "/sys/class/net/CloudflareWARP" ] && ip -4 addr show dev "CloudflareWARP" 2>/dev/null | grep -q "inet "; then
        echo "CloudflareWARP"
        return 0
    fi

    # 2. Check default route device
    local def_dev
    def_dev=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -n1)
    if [ -n "$def_dev" ] && [ "$def_dev" != "$WIFI_IFACE" ] && [ "$def_dev" != "$VIRT_IFACE" ] && [ "$def_dev" != "docker0" ] && [[ ! "$def_dev" =~ ^br- ]] && [[ ! "$def_dev" =~ ^veth ]]; then
        echo "$def_dev"
        return 0
    fi

    # 3. Check active Ethernet
    local eth_dev
    eth_dev=$(get_active_eth_iface 2>/dev/null || true)
    if [ -n "$eth_dev" ]; then
        echo "$eth_dev"
        return 0
    fi

    # 4. Check Wi-Fi connected
    local wifi_state
    wifi_state=$(nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep "^${WIFI_IFACE}:connected" || true)
    if [ -n "$wifi_state" ]; then
        echo "$WIFI_IFACE"
        return 0
    fi

    echo "none"
}

detect_uplink() {
    if is_eth_active; then
        echo "ethernet"
    else
        local wifi_state
        wifi_state=$(nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep "^${WIFI_IFACE}:connected" || true)
        if [ -n "$wifi_state" ]; then
            echo "wifi"
        else
            echo "none"
        fi
    fi
}

is_hotspot_active() {
    if iw dev "$VIRT_IFACE" info >/dev/null 2>&1; then
        return 0
    fi
    if iw dev "$WIFI_IFACE" info 2>/dev/null | grep -q "type AP"; then
        return 0
    fi
    if nmcli -t -f NAME,TYPE,STATE connection show --active 2>/dev/null | grep -q "^Hotspot:802-11-wireless:activated"; then
        return 0
    fi
    if pgrep -f "create_ap.*${WIFI_IFACE}" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

start_hotspot() {
    local ssid="$1"
    local pass="$2"

    if [ -z "$ssid" ]; then
        ssid=$(get_config_value "ssid" "LinuxHotspot")
    fi
    if [ -z "$pass" ]; then
        pass=$(get_config_value "password" "HotspotPassword123")
    fi

    if [ ${#pass} -lt 8 ]; then
        echo "[!] Error: Password must be at least 8 characters long." >&2
        return 1
    fi

    if is_hotspot_active; then
        echo "[*] Hotspot is already running."
        return 0
    fi

    # Ensure Wi-Fi radio is turned on
    local wifi_radio
    wifi_radio=$(nmcli -t -f WIFI g 2>/dev/null || echo "unknown")
    if [ "$wifi_radio" = "disabled" ]; then
        echo "[*] Wi-Fi radio is disabled. Turning on Wi-Fi radio..."
        nmcli radio wifi on
        sleep 1
    fi

    local uplink
    uplink=$(detect_uplink)
    local inet_iface
    inet_iface=$(get_internet_iface)

    echo "[*] Starting hotspot '$ssid' on $WIFI_IFACE with uplink: $uplink (sharing: $inet_iface)..."

    # Ensure IP forwarding is enabled
    if [ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != "1" ]; then
        run_privileged sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    fi

    if [ "$uplink" = "wifi" ]; then
        # Wi-Fi Repeater Mode: single card creates ap0 while primary iface stays connected to upstream Wi-Fi
        echo "[*] Launching Wi-Fi Repeater via create_ap..."
        run_privileged "$CREATE_AP_BIN" --daemon --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
    elif [ "$uplink" = "ethernet" ]; then
        # Ethernet sharing mode: use create_ap with --no-virt so primary iface operates directly as AP
        echo "[*] Launching Ethernet sharing via create_ap (--no-virt)..."
        run_privileged "$CREATE_AP_BIN" --daemon --no-virt --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
    else
        # Standalone mode: no upstream internet
        echo "[*] Launching standalone Access Point..."
        run_privileged "$CREATE_AP_BIN" --daemon --no-virt --dhcp-dns 1.1.1.1,8.8.8.8 -n "$WIFI_IFACE" "$ssid" "$pass"
    fi

    # Wait up to 3 seconds for activation
    for i in {1..6}; do
        if is_hotspot_active; then
            echo "[✓] Hotspot successfully started on $ssid!"
            return 0
        fi
        sleep 0.5
    done

    echo "[!] Hotspot failed to start." >&2
    return 1
}

stop_hotspot() {
    echo "[*] Stopping active hotspots on $WIFI_IFACE..."
    run_privileged "$CREATE_AP_BIN" --stop "$WIFI_IFACE" >/dev/null 2>&1 || true
    if iw dev "$VIRT_IFACE" info >/dev/null 2>&1; then
        run_privileged "$CREATE_AP_BIN" --stop "$VIRT_IFACE" >/dev/null 2>&1 || true
        run_privileged "$IW_BIN" dev "$VIRT_IFACE" del >/dev/null 2>&1 || true
    fi
    nmcli connection down "Hotspot" >/dev/null 2>&1 || true
    nmcli connection delete "Hotspot" >/dev/null 2>&1 || true
    nmcli connection down "$CON_NAME" >/dev/null 2>&1 || true
    nmcli connection delete "$CON_NAME" >/dev/null 2>&1 || true

    sleep 1
    echo "[✓] Hotspot stopped."
}

set_credentials() {
    local new_ssid="$1"
    local new_pass="$2"

    if [ -z "$new_ssid" ]; then
        echo "[!] Error: SSID cannot be empty." >&2
        return 1
    fi
    if [ ${#new_pass} -lt 8 ]; then
        echo "[!] Error: Password must be at least 8 characters long." >&2
        return 1
    fi

    if nmcli connection show "Hotspot" >/dev/null 2>&1; then
        nmcli connection modify "Hotspot" 802-11-wireless.ssid "$new_ssid" 802-11-wireless-security.psk "$new_pass" 2>/dev/null || true
    fi

    if [ -f "$SETTINGS_FILE" ]; then
        python3 - << EOF
import re

path = "$SETTINGS_FILE"
with open(path, "r", encoding="utf-8") as f:
    content = f.read()

pattern = r'(\[plugin_settings\."cleboost/hotspot"\][^\[]*)'
match = re.search(pattern, content)
if match:
    section = match.group(1)
    if "ssid =" in section:
        section = re.sub(r'ssid\s*=\s*"[^"]*"', f'ssid = "$new_ssid"', section)
    else:
        section += f'\nssid = "$new_ssid"'
    if "password =" in section:
        section = re.sub(r'password\s*=\s*"[^"]*"', f'password = "$new_pass"', section)
    else:
        section += f'\npassword = "$new_pass"'
    content = content[:match.start()] + section + content[match.end():]
else:
    content += f'\n[plugin_settings."cleboost/hotspot"]\nssid = "$new_ssid"\npassword = "$new_pass"\ninterface = "$WIFI_IFACE"\nautostart = false\nrefresh_interval = 5\n'

with open(path, "w", encoding="utf-8") as f:
    f.write(content)
EOF
        noctalia msg config-reload >/dev/null 2>&1 || true
        echo "[✓] Updated credentials in Noctalia settings to SSID: '$new_ssid'"
    else
        mkdir -p "$(dirname "$STANDALONE_CONFIG")"
        cat << EOF > "$STANDALONE_CONFIG"
ssid="$new_ssid"
password="$new_pass"
interface="$WIFI_IFACE"
EOF
        echo "[✓] Updated credentials in $STANDALONE_CONFIG to SSID: '$new_ssid'"
    fi
}

toggle_wifi() {
    local state
    state=$(nmcli -t -f WIFI g 2>/dev/null || echo "unknown")
    if [ "$state" = "enabled" ]; then
        echo "[*] Disabling Wi-Fi..."
        nmcli radio wifi off
        echo "[✓] Wi-Fi disabled."
    else
        echo "[*] Enabling Wi-Fi..."
        nmcli radio wifi on
        echo "[✓] Wi-Fi enabled."
    fi
}

show_status() {
    local active="false"
    local iface="$WIFI_IFACE"
    local ssid=""
    local gateway=""

    if iw dev "$VIRT_IFACE" info >/dev/null 2>&1; then
        active="true"
        iface="$VIRT_IFACE"
        gateway="192.168.12.1"
    elif iw dev "$WIFI_IFACE" info 2>/dev/null | grep -q "type AP"; then
        active="true"
        iface="$WIFI_IFACE"
        gateway=$(ip -4 addr show dev "$WIFI_IFACE" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
        [ -z "$gateway" ] && gateway="192.168.12.1"
    elif nmcli -t -f NAME,TYPE,STATE connection show --active 2>/dev/null | grep -q "^Hotspot:802-11-wireless:activated"; then
        active="true"
        iface="$WIFI_IFACE"
        gateway=$(ip -4 addr show dev "$WIFI_IFACE" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
        [ -z "$gateway" ] && gateway="10.42.0.1"
    elif pgrep -f "create_ap.*${WIFI_IFACE}" >/dev/null 2>&1; then
        active="true"
        iface="$WIFI_IFACE"
        gateway="192.168.12.1"
    fi

    if [ "$active" = "true" ]; then
        ssid=$(iw dev "$iface" info 2>/dev/null | awk '/ssid/{print $2}' || true)
        if [ -z "$ssid" ]; then
            ssid=$(nmcli -t -f 802-11-wireless.ssid connection show "Hotspot" 2>/dev/null || true)
        fi
    fi
    if [ -z "$ssid" ]; then
        ssid=$(get_config_value "ssid" "LinuxHotspot")
    fi

    local uplink
    uplink=$(detect_uplink)
    local wifi_state
    wifi_state=$(nmcli -t -f WIFI g 2>/dev/null || echo "unknown")

    echo "HOTSPOT_ACTIVE=$active"
    echo "HOTSPOT_IFACE=$iface"
    echo "HOTSPOT_SSID=$ssid"
    echo "HOTSPOT_GATEWAY=$gateway"
    echo "HOTSPOT_UPLINK=$uplink"
    echo "WIFI_STATE=$wifi_state"
}

case "$1" in
    start)
        start_hotspot "$2" "$3"
        ;;
    stop)
        stop_hotspot
        ;;
    toggle)
        if is_hotspot_active; then
            stop_hotspot
        else
            start_hotspot "$2" "$3"
        fi
        ;;
    set-credentials)
        set_credentials "$2" "$3"
        ;;
    toggle-wifi)
        toggle_wifi
        ;;
    status)
        show_status
        ;;
    is-active)
        if is_hotspot_active; then
            exit 0
        else
            exit 1
        fi
        ;;
    *)
        echo "Usage: $0 {start|stop|toggle|set-credentials|toggle-wifi|status|is-active} [args...]"
        exit 1
        ;;
esac
