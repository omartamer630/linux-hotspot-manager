# Troubleshooting & Diagnostics

## 1. Quick Diagnostics Commands
Run these commands in terminal to check the status of each subsystem:

```bash
# 1. Hotspot Manager Status
~/manage-hotspot.sh status

# 2. Check wireless interfaces
iw dev

# 3. Check connected clients
iw dev ap0 station dump
cat /tmp/create_ap*/dnsmasq.leases 2>/dev/null || true

# 4. Check active firewalld policy
firewall-cmd --info-policy=hotspot-forward
firewall-cmd --direct --get-all-rules

# 5. Check IP forwarding
cat /proc/sys/net/ipv4/ip_forward  # Must be 1

# 6. Check Noctalia logs
tail -f ~/.cache/noctalia/noctalia.log
```

---

## 2. Common Issues & Solutions

### A. Phone connects but says "No Internet Access"
1. **Verify Firewalld Policy**:
   ```bash
   firewall-cmd --info-policy=hotspot-forward
   ```
   If missing or inactive, re-run:
   ```bash
   firewall-cmd --permanent --new-policy=hotspot-forward
   firewall-cmd --permanent --policy=hotspot-forward --add-ingress-zone=trusted
   firewall-cmd --permanent --policy=hotspot-forward --add-egress-zone=ANY
   firewall-cmd --permanent --policy=hotspot-forward --set-target=ACCEPT
   firewall-cmd --permanent --policy=hotspot-forward --add-masquerade
   firewall-cmd --reload
   ```

2. **Verify WARP / VPN Bypass Rules**:
   If using Cloudflare WARP, verify the mangle rules exist:
   ```bash
   firewall-cmd --direct --get-all-rules
   ```
   Should output:
   ```
   ipv4 mangle PREROUTING 0 -i ap0 -j MARK --set-mark 0x100cf
   ipv4 mangle PREROUTING 0 -s 192.168.12.0/24 -j MARK --set-mark 0x100cf
   ```

3. **Verify Public DNS**:
   Ensure `create_ap` was started with `--dhcp-dns 1.1.1.1,8.8.8.8`. Restart the hotspot:
   ```bash
   ~/manage-hotspot.sh stop
   ~/manage-hotspot.sh start
   ```

---

### B. "Device or resource busy" / Hotspot fails to start
1. Another `create_ap` or hostapd process may still be holding the virtual device. Kill lingering instances:
   ```bash
   pkexec create_ap --stop wlp4s0
   sudo pkill -f hostapd || true
   sudo pkill -f create_ap || true
   ```
2. Verify Wi-Fi adapter mode:
   ```bash
   iw dev
   ```
   Only `wlp4s0` should be listed when the hotspot is off.

---

### C. Noctalia panel doesn't open or widget is missing
1. Verify plugin is enabled in Noctalia:
   ```bash
   noctalia msg plugins list | grep hotspot
   ```
2. Re-enable if needed:
   ```bash
   noctalia msg plugins enable cleboost/hotspot
   noctalia msg config-reload
   ```
