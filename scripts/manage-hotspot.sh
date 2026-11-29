#!/usr/bin/env bash
# ==============================================================================
# Robust Hotspot & Wi-Fi Manager for Noctalia / Hyprland
# Supports Wi-Fi Repeating (single Wi-Fi adapter), Ethernet Sharing,
# Credential Management, and Wi-Fi Radio control.
# ==============================================================================

set -eo pipefail

WIFI_IFACE="wlp4s0"
ETH_IFACE="enp3s0"
VIRT_IFACE="ap0"
CON_NAME="DynamicHotspot"
SETTINGS_FILE="/home/omartamer/.local/state/noctalia/settings.toml"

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
    echo "$default_val"
}

is_eth_active() {
    if [ -d "/sys/class/net/$ETH_IFACE" ]; then
        local carrier
        carrier=$(cat "/sys/class/net/$ETH_IFACE/carrier" 2>/dev/null || echo "0")
        if [ "$carrier" = "1" ]; then
            if ip -4 addr show dev "$ETH_IFACE" 2>/dev/null | grep -q "inet "; then
                return 0
            fi
        fi
    fi
    return 1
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
    if pgrep -f "create_ap.*${WIFI_IFACE}" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

start_hotspot() {
    local ssid="$1"
    local pass="$2"

    if [ -z "$ssid" ]; then
        ssid=$(get_config_value "ssid" "FedoraHotspot")
    fi
    if [ -z "$pass" ]; then
        pass=$(get_config_value "password" "FedoraHotspot123")
    fi

    if [ ${#pass} -lt 8 ]; then
        echo "[!] Error: Password must be at least 8 characters long." >&2
        return 1
    fi

    if is_hotspot_active; then
        echo "[*] Hotspot is already running."
        return 0
    fi

    local uplink
    uplink=$(detect_uplink)

    echo "[*] Starting hotspot '$ssid' with uplink: $uplink..."

    # Ensure IP forwarding is enabled
    if [ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != "1" ]; then
        echo 1 | sudo tee /proc/sys/net/ipv4/ip_forward >/dev/null 2>&1 || true
    fi

    if [ "$uplink" = "wifi" ]; then
        # Wi-Fi Repeater Mode: single card creates ap0 while wlp4s0 stays connected to upstream Wi-Fi
        echo "[*] Launching Wi-Fi Repeater via create_ap..."
        pkexec /usr/bin/create_ap --daemon --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$WIFI_IFACE" "$ssid" "$pass"
    elif [ "$uplink" = "ethernet" ]; then
        # Ethernet sharing mode: share ethernet over wlp4s0
        echo "[*] Launching Ethernet sharing via create_ap..."
        pkexec /usr/bin/create_ap --daemon --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$ETH_IFACE" "$ssid" "$pass"
    else
        # Standalone mode: no upstream internet
        echo "[*] Launching standalone Access Point..."
        pkexec /usr/bin/create_ap --daemon --dhcp-dns 1.1.1.1,8.8.8.8 -n "$WIFI_IFACE" "$ssid" "$pass"
    fi

    # Give daemon a moment to initialize
    sleep 1

    if is_hotspot_active; then
        echo "[✓] Hotspot successfully started on $ssid!"
        return 0
    else
        echo "[!] Hotspot failed to start." >&2
        return 1
    fi
}

stop_hotspot() {
    echo "[*] Stopping any active hotspots..."
    pkexec /usr/bin/create_ap --stop "$WIFI_IFACE" >/dev/null 2>&1 || true
    nmcli connection down "$CON_NAME" >/dev/null 2>&1 || true
    nmcli connection delete "$CON_NAME" >/dev/null 2>&1 || true
    nmcli connection down "Hotspot" >/dev/null 2>&1 || true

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
    content += f'\n[plugin_settings."cleboost/hotspot"]\nssid = "$new_ssid"\npassword = "$new_pass"\ninterface = "wlp4s0"\nautostart = false\nrefresh_interval = 5\n'

with open(path, "w", encoding="utf-8") as f:
    f.write(content)
EOF
        noctalia msg config-reload >/dev/null 2>&1 || true
        echo "[✓] Updated credentials to SSID: '$new_ssid'"
    else
        echo "[!] Settings file not found: $SETTINGS_FILE" >&2
        return 1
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
        gateway="10.42.0.1"
    elif pgrep -f "create_ap.*${WIFI_IFACE}" >/dev/null 2>&1; then
        active="true"
        iface="$VIRT_IFACE"
        gateway="192.168.12.1"
    fi

    ssid=$(get_config_value "ssid" "FedoraHotspot")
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
