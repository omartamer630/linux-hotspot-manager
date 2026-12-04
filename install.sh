#!/usr/bin/env bash
# ==============================================================================
# Cross-Distribution Installer & Setup Script for Wi-Fi Hotspot Manager
# Supports Fedora, Debian/Ubuntu, Arch Linux, openSUSE, and generic Linux.
# ==============================================================================

set -eo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_PLUGIN_DIR="$HOME/.local/state/noctalia/plugins/materialized/local-hotspot/hotspot"
BIN_DIR="$HOME/.local/bin"

echo "=== Linux Wi-Fi Hotspot Manager Installation ==="

# 1. Detect Package Manager and Install Dependencies
echo "[1/5] Checking dependencies..."

MISSING_DEPS=()
for cmd in iw nmcli dnsmasq hostapd create_ap qrencode; do
    if ! command -v "$cmd" &>/dev/null; then
        MISSING_DEPS+=("$cmd")
    fi
done

if [ ${#MISSING_DEPS[@]} -gt 0 ]; then
    echo "[!] Missing dependencies: ${MISSING_DEPS[*]}"
    echo "[*] Attempting to install missing packages for your distribution..."

    if command -v dnf &>/dev/null; then
        echo "[*] Detected Fedora / RHEL (dnf)..."
        sudo dnf copr enable -y zinix01/linux-wifi-hotspot 2>/dev/null || true
        sudo dnf install -y linux-wifi-hotspot hostapd dnsmasq iw NetworkManager qrencode
    elif command -v apt-get &>/dev/null; then
        echo "[*] Detected Debian / Ubuntu (apt)..."
        if command -v add-apt-repository &>/dev/null; then
            sudo add-apt-repository -y ppa:lakinduakash/lwh 2>/dev/null || true
        fi
        sudo apt-get update -y 2>/dev/null || true
        sudo apt-get install -y linux-wifi-hotspot hostapd dnsmasq iw network-manager 2>/dev/null || \
            sudo apt-get install -y hostapd dnsmasq iw network-manager
    elif command -v pacman &>/dev/null; then
        echo "[*] Detected Arch Linux (pacman)..."
        sudo pacman -S --needed --noconfirm iw hostapd dnsmasq networkmanager
        if ! command -v create_ap &>/dev/null; then
            if command -v yay &>/dev/null; then
                yay -S --needed --noconfirm linux-wifi-hotspot
            elif command -v paru &>/dev/null; then
                paru -S --needed --noconfirm linux-wifi-hotspot
            else
                echo "[!] 'create_ap' is required. Please install 'linux-wifi-hotspot' from AUR using yay/paru or your AUR helper."
            fi
        fi
    elif command -v zypper &>/dev/null; then
        echo "[*] Detected openSUSE (zypper)..."
        sudo zypper install -y hostapd dnsmasq iw NetworkManager
    else
        echo "[!] Unsupported or undetected package manager. Please install: ${MISSING_DEPS[*]} manually."
    fi
else
    echo "[✓] All required packages are already installed."
fi

# 2. Configure Firewalld Policy if Firewalld is installed and active
echo "[2/5] Configuring firewall policies..."
if command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld 2>/dev/null; then
    # Auto-detect primary Wi-Fi interface
    WIFI_DEV=$(nmcli -t -f DEVICE,TYPE dev 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}')
    if [ -z "$WIFI_DEV" ] && command -v iw &>/dev/null; then
        WIFI_DEV=$(iw dev 2>/dev/null | awk '$1=="Interface"{print $2; exit}')
    fi
    [ -z "$WIFI_DEV" ] && WIFI_DEV="wlan0"

    echo "[*] Configuring firewalld for hotspot interface ap0 and hotspot subnets..."
    sudo firewall-cmd --permanent --new-policy=hotspot-forward 2>/dev/null || true
    sudo firewall-cmd --permanent --policy=hotspot-forward --add-ingress-zone=trusted 2>/dev/null || true
    sudo firewall-cmd --permanent --policy=hotspot-forward --add-egress-zone=ANY 2>/dev/null || true
    sudo firewall-cmd --permanent --policy=hotspot-forward --set-target=ACCEPT 2>/dev/null || true
    sudo firewall-cmd --permanent --policy=hotspot-forward --add-masquerade 2>/dev/null || true

    # Add hotspot interface and subnets to trusted zone
    sudo firewall-cmd --permanent --zone=trusted --add-interface=ap0 2>/dev/null || true
    sudo firewall-cmd --permanent --zone=trusted --add-source=192.168.12.0/24 2>/dev/null || true
    sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/24 2>/dev/null || true

    sudo firewall-cmd --reload 2>/dev/null || true
    echo "[✓] Firewalld policies configured."
else
    echo "[*] Firewalld is not active or not installed. Standard kernel forwarding and iptables masquerade will be used by create_ap."
fi

# 3. Install CLI management script & systemd reboot persistence
echo "[3/5] Installing manage-hotspot.sh script and boot persistence..."
mkdir -p "$BIN_DIR"
chmod +x "$REPO_DIR/scripts/manage-hotspot.sh"
cp -f "$REPO_DIR/scripts/manage-hotspot.sh" "$HOME/manage-hotspot.sh"
ln -sf "$REPO_DIR/scripts/manage-hotspot.sh" "$BIN_DIR/manage-hotspot.sh"
sudo install -m 0755 "$REPO_DIR/scripts/manage-hotspot.sh" /usr/local/bin/manage-hotspot.sh
sudo restorecon /usr/local/bin/manage-hotspot.sh 2>/dev/null || true

# Persist IPv4 forwarding across reboots
sudo tee /etc/sysctl.d/99-hotspot-forward.conf >/dev/null <<'EOF'
net.ipv4.ip_forward = 1
EOF

# Create and enable systemd service for reboot persistence
if command -v systemctl &>/dev/null; then
    sudo tee /etc/systemd/system/linux-hotspot.service >/dev/null <<EOF
[Unit]
Description=Linux Wi-Fi Hotspot Manager (Wi-Fi/Ethernet + Cloudflare WARP)
After=network-online.target NetworkManager-wait-online.service firewalld.service warp-svc.service
Wants=network-online.target NetworkManager-wait-online.service

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=HOME=$HOME
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStartPre=/bin/sleep 3
ExecStart=/usr/local/bin/manage-hotspot.sh start
ExecStop=/usr/local/bin/manage-hotspot.sh stop

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl enable NetworkManager-wait-online.service 2>/dev/null || true
    sudo systemctl enable linux-hotspot.service 2>/dev/null || true
fi
echo "[✓] Installed to $BIN_DIR/manage-hotspot.sh, $HOME/manage-hotspot.sh, /usr/local/bin/manage-hotspot.sh, and enabled linux-hotspot.service"

# 4. Deploy Noctalia Plugin (if Noctalia is present)
if command -v noctalia &>/dev/null || [ -d "$HOME/.local/state/noctalia" ]; then
    echo "[4/5] Deploying plugin to Noctalia Shell..."
    mkdir -p "$TARGET_PLUGIN_DIR/translations"
    cp -f "$REPO_DIR/plugin/plugin.toml" "$TARGET_PLUGIN_DIR/"
    cp -f "$REPO_DIR/plugin/panel.luau" "$TARGET_PLUGIN_DIR/"
    cp -f "$REPO_DIR/plugin/service.luau" "$TARGET_PLUGIN_DIR/"
    cp -f "$REPO_DIR/plugin/shortcut.luau" "$TARGET_PLUGIN_DIR/"
    cp -f "$REPO_DIR/plugin/widget.luau" "$TARGET_PLUGIN_DIR/"
    cp -f "$REPO_DIR/plugin/thumbnail.webp" "$TARGET_PLUGIN_DIR/" 2>/dev/null || true
    cp -f "$REPO_DIR/plugin/translations/en.json" "$TARGET_PLUGIN_DIR/translations/"
    echo "[✓] Plugin files materialized at $TARGET_PLUGIN_DIR"

    if command -v noctalia &>/dev/null; then
        echo "[5/5] Reloading Noctalia configuration..."
        noctalia msg plugins source add local-hotspot path "$REPO_DIR" 2>/dev/null || true
        noctalia msg plugins update local-hotspot 2>/dev/null || true
        noctalia msg plugins enable local/hotspot 2>/dev/null || true
        noctalia msg config-reload 2>/dev/null || true
        echo "[✓] Noctalia reloaded."
    else
        echo "[5/5] Noctalia state updated. Plugin will activate on next Noctalia startup."
    fi
else
    echo "[4/5] Noctalia Shell not detected. Skipping GUI plugin deployment."
    echo "[5/5] CLI backend is ready to use independently."
fi

echo ""
echo "=== Installation Completed Successfully! ==="
echo "CLI command: manage-hotspot.sh {start|stop|toggle|status|set-credentials}"
if command -v noctalia &>/dev/null || [ -d "$HOME/.local/state/noctalia" ]; then
    echo "Noctalia controls: Top bar widget, Control Center tile, and Popup Panel"
fi
