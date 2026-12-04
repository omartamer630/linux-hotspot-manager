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
            $0 ~ /\[plugin_settings\."(local|cleboost)\/hotspot"\]/ { in_sec=1; next }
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
    if [ -n "$def_dev" ] && [ "$def_dev" != "$WIFI_IFACE" ] && [ "$def_dev" != "$VIRT_IFACE" ] && [ "$def_dev" != "CloudflareWARP" ] && [ "$def_dev" != "docker0" ] && [[ ! "$def_dev" =~ ^(br-|veth|virbr|tun|tap|wg) ]]; then
        echo "$def_dev"
        return 0
    fi

    # 2. Check all sysfs network interfaces with carrier 1 and inet
    for dev_path in /sys/class/net/*; do
        local dev
        dev=$(basename "$dev_path")
        if [ "$dev" = "lo" ] || [ "$dev" = "$WIFI_IFACE" ] || [ "$dev" = "$VIRT_IFACE" ] || [ "$dev" = "CloudflareWARP" ] || [ "$dev" = "docker0" ] || [[ "$dev" =~ ^(br-|veth|virbr|tun|tap|wg) ]]; then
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

is_warp_active() {
    [ -d "/sys/class/net/CloudflareWARP" ] && ip -4 addr show dev "CloudflareWARP" 2>/dev/null | grep -q "inet "
}

detect_uplink() {
    local mode
    mode=$(get_config_value "uplink_mode" "auto")

    if [ "$mode" = "wifi" ]; then
        if nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep -q "^${WIFI_IFACE}:connected"; then
            echo "wifi"
        else
            echo "none"
        fi
        return 0
    elif [ "$mode" = "ethernet" ]; then
        if is_eth_active; then
            echo "ethernet"
        else
            echo "none"
        fi
        return 0
    fi

    # Auto mode: Ethernet if active, otherwise Wi-Fi if connected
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

get_internet_iface() {
    local share_warp
    share_warp=$(get_config_value "share_warp" "true")
    local uplink
    uplink=$(detect_uplink)

    # 1. Prioritize CloudflareWARP if enabled and connected
    if [ "$share_warp" = "true" ] && is_warp_active; then
        echo "CloudflareWARP"
        return 0
    fi

    # 2. Match selected uplink
    if [ "$uplink" = "ethernet" ]; then
        local eth_dev
        eth_dev=$(get_active_eth_iface 2>/dev/null || true)
        if [ -n "$eth_dev" ]; then
            echo "$eth_dev"
            return 0
        fi
    elif [ "$uplink" = "wifi" ]; then
        if nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep -q "^${WIFI_IFACE}:connected"; then
            echo "$WIFI_IFACE"
            return 0
        fi
    fi

    echo "none"
}

check_wifi_repeater_feasible() {
    local freq chan phy_name max_ch chan_line
    freq=$(iw dev "$WIFI_IFACE" link 2>/dev/null | awk '/freq:/{print int($2); exit}')
    [ -z "$freq" ] && return 0

    phy_name=$(iw dev "$WIFI_IFACE" info 2>/dev/null | awk '/wiphy/{print "phy"$2; exit}')
    [ -z "$phy_name" ] && return 0

    max_ch=$(iw phy "$phy_name" info 2>/dev/null | awk '/#{.*AP/{getline; if ($0 ~ /#channels <= 1/) print 1; exit}')
    [ "$max_ch" != "1" ] && return 0

    chan_line=$(iw phy "$phy_name" info 2>/dev/null | grep -E "[[:space:]]${freq}(\.0+)? MHz \[" | head -n1 || true)
    if echo "$chan_line" | grep -q "(no IR)"; then
        chan=$(echo "$chan_line" | sed -n 's/.*\[\([0-9]\+\)\].*/\1/p')
        echo "[!] Cannot start Wi-Fi repeater on channel ${chan:-?} (${freq} MHz): your adapter only supports 1 channel and this 5 GHz channel is marked (no IR). Connect to 2.4 GHz Wi-Fi or use Ethernet." >&2
        return 1
    fi
    return 0
}

is_hotspot_active() {
    local wifi_radio
    wifi_radio=$(nmcli -t -f WIFI g 2>/dev/null || echo "enabled")
    if [ "$wifi_radio" = "disabled" ]; then
        return 1
    fi
    if iw dev "$VIRT_IFACE" info >/dev/null 2>&1; then
        if iw dev "$VIRT_IFACE" info 2>/dev/null | grep -q "ssid "; then
            return 0
        fi
    fi
    if iw dev "$WIFI_IFACE" info 2>/dev/null | grep -q "type AP"; then
        return 0
    fi
    if nmcli -t -f NAME,TYPE,STATE connection show --active 2>/dev/null | grep -q "^Hotspot:802-11-wireless:activated"; then
        return 0
    fi
    if pgrep -f "create_ap.*${WIFI_IFACE}" >/dev/null 2>&1 && iw dev "$VIRT_IFACE" info 2>/dev/null | grep -q "channel "; then
        return 0
    fi
    return 1
}

apply_warp_routing_policy() {
    local share_warp
    share_warp=$(get_config_value "share_warp" "true")
    while run_privileged ip rule del from 192.168.12.0/24 lookup main priority 32760 2>/dev/null; do :; done
    if [ "$share_warp" != "true" ]; then
        echo "[*] Configuring routing rule to bypass Cloudflare WARP for hotspot clients..."
        run_privileged ip rule add from 192.168.12.0/24 lookup main priority 32760
    fi
}

clear_warp_routing_policy() {
    while run_privileged ip rule del from 192.168.12.0/24 lookup main priority 32760 2>/dev/null; do :; done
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

    # Manage policy routing for Cloudflare WARP bypass vs sharing
    apply_warp_routing_policy

    if [ "$uplink" = "wifi" ]; then
        check_wifi_repeater_feasible || return 1
        # Wi-Fi Repeater Mode: single card creates ap0 while primary iface stays connected to upstream Wi-Fi
        echo "[*] Launching Wi-Fi Repeater via create_ap..."
        run_privileged "$CREATE_AP_BIN" --daemon --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
    elif [ "$uplink" = "ethernet" ]; then
        if iw dev "$WIFI_IFACE" link 2>/dev/null | grep -q "freq:"; then
            if check_wifi_repeater_feasible 2>/dev/null; then
                # Keep upstream Wi-Fi connected and match its channel so both Wi-Fi and AP coexist
                echo "[*] Launching Ethernet sharing via create_ap (coexisting with $WIFI_IFACE)..."
                run_privileged "$CREATE_AP_BIN" --daemon --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
            else
                echo "[*] Disconnecting $WIFI_IFACE from incompatible (no IR) channel so 2.4 GHz AP can start..."
                nmcli device disconnect "$WIFI_IFACE" >/dev/null 2>&1 || true
                sleep 1
                echo "[*] Launching Ethernet sharing via create_ap (2.4 GHz virtual AP)..."
                run_privileged "$CREATE_AP_BIN" --daemon --freq-band 2.4 --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
            fi
        else
            # Wi-Fi client is disconnected: create virtual ap0 on 2.4 GHz
            echo "[*] Launching Ethernet sharing via create_ap (2.4 GHz virtual AP)..."
            run_privileged "$CREATE_AP_BIN" --daemon --freq-band 2.4 --dhcp-dns 1.1.1.1,8.8.8.8 "$WIFI_IFACE" "$inet_iface" "$ssid" "$pass"
        fi
    else
        # Standalone mode: no upstream internet (still use virtual ap0 on 2.4 GHz so primary Wi-Fi iface stays managed)
        echo "[*] Launching standalone Access Point..."
        run_privileged "$CREATE_AP_BIN" --daemon --freq-band 2.4 --dhcp-dns 1.1.1.1,8.8.8.8 -n "$WIFI_IFACE" "$ssid" "$pass"
    fi

    # Wait up to 4 seconds and verify it stays active (create_ap can exit ~3s in on hostapd/channel failure)
    for i in {1..8}; do
        if is_hotspot_active; then
            sleep 1
            if is_hotspot_active; then
                echo "[✓] Hotspot successfully started on $ssid!"
                return 0
            fi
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
    nmcli device set "$WIFI_IFACE" managed yes >/dev/null 2>&1 || true
    clear_warp_routing_policy

    sleep 1
    echo "[✓] Hotspot stopped."
}

update_setting() {
    local key="$1"
    local val="$2"
    local is_raw="${3:-false}"

    if [ -f "$SETTINGS_FILE" ]; then
        python3 - "$SETTINGS_FILE" "$key" "$val" "$is_raw" "$WIFI_IFACE" << 'EOF'
import re, sys

path, key, val, is_raw, wifi_iface = sys.argv[1:6]
formatted = val if is_raw == "true" else f'"{val}"'

with open(path, "r", encoding="utf-8") as f:
    content = f.read()

pattern = r'(\[plugin_settings\."local/hotspot"\][^\[]*)'
match = re.search(pattern, content)
if not match:
    pattern = r'(\[plugin_settings\."cleboost/hotspot"\][^\[]*)'
    match = re.search(pattern, content)

if match:
    section = match.group(1)
    key_re = rf'(?m)^{re.escape(key)}\s*=\s*.*$'
    if re.search(key_re, section):
        section = re.sub(key_re, f'{key} = {formatted}', section)
    else:
        section = section.rstrip('\n') + f'\n{key} = {formatted}\n'
    content = content[:match.start()] + section + content[match.end():]
else:
    content += f'\n[plugin_settings."local/hotspot"]\n{key} = {formatted}\ninterface = "{wifi_iface}"\nautostart = false\nrefresh_interval = 5\n'

with open(path, "w", encoding="utf-8") as f:
    f.write(content)
EOF
        noctalia msg config-reload >/dev/null 2>&1 || true
    else
        mkdir -p "$(dirname "$STANDALONE_CONFIG")"
        touch "$STANDALONE_CONFIG"
        if grep -q "^${key}=" "$STANDALONE_CONFIG" 2>/dev/null; then
            sed -i "s|^${key}=.*|${key}=\"${val}\"|" "$STANDALONE_CONFIG"
        else
            echo "${key}=\"${val}\"" >> "$STANDALONE_CONFIG"
        fi
    fi
}

set_option() {
    local key="$1"
    local val="$2"
    case "$key" in
        uplink_mode)
            if [[ "$val" != "auto" && "$val" != "wifi" && "$val" != "ethernet" ]]; then
                echo "[!] Error: uplink_mode must be auto, wifi, or ethernet." >&2
                return 1
            fi
            update_setting "uplink_mode" "$val" "false"
            echo "[✓] Updated uplink_mode to '$val'"
            if is_hotspot_active; then
                echo "[*] Restarting active hotspot to apply uplink_mode '$val'..."
                stop_hotspot
                if [ "$val" = "wifi" ] && ! nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep -q "^${WIFI_IFACE}:connected"; then
                    nmcli device connect "$WIFI_IFACE" >/dev/null 2>&1 || true
                    sleep 2
                fi
                start_hotspot
            fi
            ;;
        share_warp)
            if [[ "$val" != "true" && "$val" != "false" ]]; then
                echo "[!] Error: share_warp must be true or false." >&2
                return 1
            fi
            update_setting "share_warp" "$val" "true"
            if is_hotspot_active; then
                apply_warp_routing_policy
            fi
            echo "[✓] Updated share_warp to '$val'"
            ;;
        *)
            echo "[!] Error: Unknown option '$key'." >&2
            return 1
            ;;
    esac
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

    update_setting "ssid" "$new_ssid" "false"
    update_setting "password" "$new_pass" "false"
    echo "[✓] Updated credentials to SSID: '$new_ssid'"
    if is_hotspot_active; then
        echo "[*] Restarting active hotspot to apply new credentials..."
        stop_hotspot
        start_hotspot "$new_ssid" "$new_pass"
    fi
}

toggle_wifi() {
    local state
    state=$(nmcli -t -f WIFI g 2>/dev/null || echo "unknown")
    if [ "$state" = "enabled" ]; then
        if is_hotspot_active; then
            # Keep radio enabled for ap0; toggle only the client Wi-Fi connection on WIFI_IFACE
            if nmcli -t -f DEVICE,STATE dev 2>/dev/null | grep -q "^${WIFI_IFACE}:connected"; then
                echo "[*] Disconnecting Wi-Fi client ($WIFI_IFACE) while keeping Hotspot active..."
                nmcli device disconnect "$WIFI_IFACE"
                echo "[✓] Wi-Fi client disconnected (Hotspot remains active)."
            else
                echo "[*] Connecting Wi-Fi client ($WIFI_IFACE)..."
                # Stop AP briefly so wlp4s0 can scan/connect on any channel (#channels <= 1), then restart AP
                stop_hotspot
                nmcli device wifi rescan ifname "$WIFI_IFACE" >/dev/null 2>&1 || true
                sleep 2
                local last_wifi_con
                last_wifi_con=$(nmcli -t -f NAME,TYPE,TIMESTAMP connection show 2>/dev/null | awk -F: '$2=="802-11-wireless" && $1!="Hotspot" && $1!="DynamicHotspot"{print $3":"$1}' | sort -rn | head -n1 | cut -d: -f2-)
                if [ -n "$last_wifi_con" ]; then
                    nmcli connection up "$last_wifi_con" ifname "$WIFI_IFACE" || nmcli device connect "$WIFI_IFACE" || true
                else
                    nmcli device connect "$WIFI_IFACE" || true
                fi
                sleep 2
                start_hotspot
                echo "[✓] Wi-Fi client connected and Hotspot restarted."
            fi
        else
            echo "[*] Disabling Wi-Fi..."
            nmcli radio wifi off
            echo "[✓] Wi-Fi disabled."
        fi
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
    local pass
    pass=$(get_config_value "password" "HotspotPassword123")

    local uplink
    uplink=$(detect_uplink)
    local wifi_state
    wifi_state=$(nmcli -t -f WIFI g 2>/dev/null || echo "unknown")
    local uplink_mode
    uplink_mode=$(get_config_value "uplink_mode" "auto")
    local share_warp
    share_warp=$(get_config_value "share_warp" "true")
    local warp_active="false"
    if is_warp_active; then
        warp_active="true"
    fi

    echo "HOTSPOT_ACTIVE=$active"
    echo "HOTSPOT_IFACE=$iface"
    echo "HOTSPOT_SSID=$ssid"
    echo "HOTSPOT_PASSWORD=$pass"
    echo "HOTSPOT_GATEWAY=$gateway"
    echo "HOTSPOT_UPLINK=$uplink"
    echo "WIFI_STATE=$wifi_state"
    echo "UPLINK_MODE=$uplink_mode"
    echo "SHARE_WARP=$share_warp"
    echo "WARP_ACTIVE=$warp_active"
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
    set-option)
        set_option "$2" "$3"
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
        echo "Usage: $0 {start|stop|toggle|set-credentials|set-option|toggle-wifi|status|is-active} [args...]"
        exit 1
        ;;
esac
