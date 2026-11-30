# Architecture & Network Design

## 1. Overview
The **Noctalia Wi-Fi Hotspot** system provides seamless Wi-Fi sharing on Linux systems running Wayland/Hyprland and Noctalia Shell. It bridges GUI user interactions with low-level Linux networking, supporting both Ethernet sharing and single-card Wi-Fi repeating.

```
┌─────────────────────────────────────────────────────────────┐
│                       Noctalia Shell                         │
│  [Bar Widget]       [Control Center]       [Hotspot Panel]  │
└────────────┬────────────────┬──────────────────────┬────────┘
             │                │                      │
             └────────► [service.luau] ◄─────────────┘
                               │
                      (IPC / Process Exec)
                               ▼
                    [manage-hotspot.sh]
                               │
            ┌──────────────────┴──────────────────┐
     (Wi-Fi Uplink)                        (Ethernet Uplink)
            ▼                                     ▼
 [create_ap (ap0 virtual AP)]            [create_ap / nmcli]
  - hostapd on channel 11                 - wlp4s0 in AP mode
  - wlp4s0 stays connected to router      - enp3s0 routes upstream
            │                                     │
            └──────────────────┬──────────────────┘
                               ▼
        ┌──────────────────────────────────────────────┐
        │       Linux Kernel & Firewall Engine         │
        │  • net.ipv4.ip_forward = 1                   │
        │  • firewalld policy: hotspot-forward (NAT)   │
        │  • Mangle PREROUTING: fwmark 0x100cf (WARP)  │
        │  • dnsmasq: DHCP + Public DNS (1.1.1.1)      │
        └──────────────────────────────────────────────┘
```

## 2. Key Challenges & Solutions

### A. Single-Card Wi-Fi Repeating
* **Challenge**: Most Linux desktop hotspot tools (`nmcli device wifi hotspot`) switch the physical Wi-Fi interface (`wlp4s0`) into AP mode, disconnecting the laptop from the home Wi-Fi. If no Ethernet cable is plugged in, the laptop and all connected devices lose internet access.
* **Solution**: `create_ap` uses the Linux kernel's `nl80211` subsystem to spawn a virtual AP interface (`ap0`) on the same physical radio (`phy0`) matching the current Wi-Fi channel (Channel 11). `wlp4s0` continues acting as the station client to the upstream router, while `ap0` broadcasts the hotspot.

### B. Firewalld Inter-Zone Forwarding
* **Challenge**: Modern Fedora Linux disables packet forwarding between different firewall zones by default. Because `ap0` is assigned to `trusted` and upstream interfaces (`wlp4s0`, `enp3s0`) are in `FedoraWorkstation`, packets forwarded from phones to the internet are dropped.
* **Solution**: A permanent firewalld policy named `hotspot-forward` with `ingress-zones: trusted`, `egress-zones: ANY`, `target: ACCEPT`, and `masquerade: yes` is installed.

### C. Cloudflare WARP / VPN Compatibility
* **Challenge**: When Cloudflare WARP is running, it manages default internet routes via the `CloudflareWARP` tun interface (table 65743). On networks where raw physical Ethernet internet access is restricted or filtered, direct traffic times out unless routed through WARP.
* **Solution**: `manage-hotspot.sh` automatically detects if `CloudflareWARP` is active and shares it directly as the internet uplink interface. Client packets from the hotspot are forwarded and masqueraded through `CloudflareWARP`, ensuring full internet access without needing bypass marks. Both `ap0`, `wlp4s0`, and the hotspot subnets are registered in firewalld's `trusted` zone.

### D. DNS Resolution for Android / iOS Clients
* **Challenge**: Local stub resolvers (such as `systemd-resolved` on `127.0.0.53`) do not accept queries from external LAN clients. When phones cannot resolve captive-portal check domains (e.g. `connectivitycheck.gstatic.com`), they flag the Wi-Fi as "No Internet Access".
* **Solution**: `create_ap` is configured with `--dhcp-dns 1.1.1.1,8.8.8.8` to push reliable, high-speed public DNS addresses directly to connecting devices.
