#!/usr/bin/env bash
# ==============================================================================
# Noctalia Wi-Fi Hotspot Installer & Setup Script
# ==============================================================================

set -eo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_PLUGIN_DIR="$HOME/.local/state/noctalia/plugins/materialized/community/hotspot"
BIN_DIR="$HOME/.local/bin"

echo "=== Noctalia Wi-Fi Hotspot Installation ==="

# 1. Check required tools
echo "[1/5] Checking dependencies..."
MISSING_DEPS=()
for cmd in iw nmcli dnsmasq hostapd create_ap; do
    if ! command -v "$cmd" &>/dev/null; then
        MISSING_DEPS+=("$cmd")
    fi
done

if [ ${#MISSING_DEPS[@]} -gt 0 ]; then
    echo "[!] Missing dependencies: ${MISSING_DEPS[*]}"
    echo "[*] Attempting to install missing packages on Fedora..."
    sudo dnf copr enable -y zinix01/linux-wifi-hotspot 2>/dev/null || true
    sudo dnf install -y linux-wifi-hotspot hostapd dnsmasq iw NetworkManager
else
    echo "[✓] All required packages are installed."
fi

# 2. Configure Firewalld Policy for Inter-Zone Forwarding
echo "[2/5] Configuring Firewalld forwarding policy..."
if systemctl is-active --quiet firewalld; then
    firewall-cmd --permanent --new-policy=hotspot-forward 2>/dev/null || true
    firewall-cmd --permanent --policy=hotspot-forward --add-ingress-zone=trusted 2>/dev/null || true
    firewall-cmd --permanent --policy=hotspot-forward --add-egress-zone=ANY 2>/dev/null || true
    firewall-cmd --permanent --policy=hotspot-forward --set-target=ACCEPT 2>/dev/null || true
    firewall-cmd --permanent --policy=hotspot-forward --add-masquerade 2>/dev/null || true

    # Cloudflare WARP / VPN bypass: mark client packets with 0x100cf
    firewall-cmd --permanent --direct --add-rule ipv4 mangle PREROUTING 0 -i ap0 -j MARK --set-mark 0x100cf 2>/dev/null || true
    firewall-cmd --permanent --direct --add-rule ipv4 mangle PREROUTING 0 -s 192.168.12.0/24 -j MARK --set-mark 0x100cf 2>/dev/null || true
    firewall-cmd --permanent --direct --add-rule ipv4 mangle PREROUTING 0 -s 10.42.0.0/24 -j MARK --set-mark 0x100cf 2>/dev/null || true

    firewall-cmd --reload 2>/dev/null || true
    echo "[✓] Firewalld policies and WARP bypass rules configured."
else
    echo "[!] Firewalld is not active, skipping firewalld configuration."
fi

# 3. Install backend script
echo "[3/5] Installing manage-hotspot.sh script..."
mkdir -p "$BIN_DIR"
chmod +x "$REPO_DIR/scripts/manage-hotspot.sh"
cp -f "$REPO_DIR/scripts/manage-hotspot.sh" "$HOME/manage-hotspot.sh"
ln -sf "$REPO_DIR/scripts/manage-hotspot.sh" "$BIN_DIR/manage-hotspot.sh"
echo "[✓] Installed to $HOME/manage-hotspot.sh and $BIN_DIR/manage-hotspot.sh"

# 4. Deploy Noctalia Plugin
echo "[4/5] Deploying plugin to Noctalia..."
mkdir -p "$TARGET_PLUGIN_DIR/translations"
cp -f "$REPO_DIR/plugin/plugin.toml" "$TARGET_PLUGIN_DIR/"
cp -f "$REPO_DIR/plugin/panel.luau" "$TARGET_PLUGIN_DIR/"
cp -f "$REPO_DIR/plugin/service.luau" "$TARGET_PLUGIN_DIR/"
cp -f "$REPO_DIR/plugin/shortcut.luau" "$TARGET_PLUGIN_DIR/"
cp -f "$REPO_DIR/plugin/widget.luau" "$TARGET_PLUGIN_DIR/"
cp -f "$REPO_DIR/plugin/thumbnail.webp" "$TARGET_PLUGIN_DIR/" 2>/dev/null || true
cp -f "$REPO_DIR/plugin/translations/en.json" "$TARGET_PLUGIN_DIR/translations/"
echo "[✓] Plugin files materialized at $TARGET_PLUGIN_DIR"

# 5. Enable Plugin in Noctalia
echo "[5/5] Reloading Noctalia..."
if command -v noctalia &>/dev/null; then
    noctalia msg plugins enable cleboost/hotspot 2>/dev/null || true
    noctalia msg config-reload 2>/dev/null || true
    echo "[✓] Noctalia reloaded."
fi

echo ""
echo "=== Installation Completed Successfully! ==="
echo "You can now control the hotspot from:"
echo "  1. Top Bar: Left-click for panel, right-click to toggle"
echo "  2. Control Center: Hotspot shortcut toggle"
echo "  3. CLI: manage-hotspot.sh {start|stop|toggle|status|set-credentials}"
