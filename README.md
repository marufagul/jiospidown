<pre align="center">
     ___       _____       _     __
    / (_)___  / ___/____  (_)___/ /___ _      ______
   / / / __ \ \__ \/ __ \/ / __  / __ \ | /| / / __ \
  / / / /_/ /___/ / /_/ / / /_/ / /_/ / |/ |/ / / / /
/_/_/\____//____/ .___/_/\__,_/\____/|__/|__/_/ /_/
               /_/
</pre>

<p align="center"><b>A network &amp; router telemetry dashboard built for Jio OpenWrt routers.</b><br>
Every device, live bandwidth, Wi-Fi health, encrypted DNS, USB storage, offload status, and 30 days of history.<br>
Served locally by the router itself on port <code>9080</code>. No extra hardware, no telemetry.</p>

> Built on top of [TheRohit/lookout](https://github.com/TheRohit/lookout) under the MIT License, tailored
> for JioRouter AX6000 (`JIDU6101` / `JIDU6J01` / `JIDU6401`, MediaTek Filogic MT7986A) and stock
> OpenWrt 24.10 / 25.12 routers.

## What it shows

- **Jio WAN & Offload**: PPPoE / VLAN (`wan.1015`), IPv6 PD (`wan6`), `464xlat` (`clat`), and MediaTek WED / `fw4` flow offload status (`flow_offloading_hw`).
- **Devices & Using Now**: sorted by live bandwidth, Wi-Fi and wired switch ports, mDNS names, and per-device app usage.
- **Encrypted DNS & Ad Blocking**: auto-detects `stubby` DNS-over-TLS upstreams (Cloudflare, Quad9, AdGuard Public, or custom) alongside `dnsmasq` or AdGuard Home.
- **USB NAS & Media**: auto-detects mounted `/mnt/sd*` drives, `ksmbd`/`samba4`, `minidlna` (`:8200`), and lets you store the 30-day history database on USB instead of router flash.
- **Jio Homelab Services**: automatically surfaces running `hgw-voice` SIP voice bridges, `usb9100`/`p910nd` USB print servers, and WireGuard/SSH (`wg*`/`tun*`) tunnels when active.
- **Wi-Fi Health & Room Coverage**: signal strip, retry histograms, channel congestion map, and interactive room walk tests.
- **History & Actions**: 1h to 30d graphs, daily insights, global traffic map, device rename, device block (`nftables`), and 30-second `.pcap` capture.

Full feature tour: [docs/features.md](docs/features.md). Supported boards: [docs/hardware.md](docs/hardware.md).

## Install

On the router, as root (over SSH), one command:

```sh
wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh
```

It picks the right build for your router (`.apk` on OpenWrt 25.12, `.ipk` on 24.10, or standalone bundle elsewhere), checks every file against `SHA256SUMS`, and prints the setup link (`http://192.168.1.1:9080/#setup=...`).

Run it again to upgrade; `sh -s -- --uninstall` removes `jiospidown`, `--version X.Y.Z` pins a release, and `--no-luci` skips `luci-app-jiospidown`.

### Manual install

Download the packages from the [releases page](https://github.com/marufagul/jiospidown/releases/latest):

| Firmware | Install | Default Port |
|---|---|---|
| OpenWrt 25.12 (`apk`) | `apk add --allow-untrusted ./jiospidown-1.0.1-r1.apk` | `9080` |
| OpenWrt 24.10 (`opkg`) | `opkg update && opkg install ./jiospidown_1.0.1-r1_all.ipk` | `9080` |
| Standalone tarball | `mkdir -p /opt/jiospidown && tar xzf jiospidown-1.0.1-generic.tgz -C /opt/jiospidown && /opt/jiospidown/install.sh` | `9080` |

Optional companion packages on OpenWrt:
- `luci-app-jiospidown` (**Status -> JioSpidown** in LuCI with shared login)
- `tcpdump-mini` (packet capture), `nlbwmon` (per-host byte accounting with WED hardware offload), `stubby` (encrypted DNS-over-TLS)

## CLI

```sh
jiospidown key        # dashboard access key (--new makes a new one)
jiospidown doctor     # what works on this router, and how to fix what doesn't
jiospidown status     # service, setup state, address
jiospidown setup      # show the setup code, or finish setup from the shell
jiospidown url        # the dashboard address
jiospidown logs       # recent log lines
```

The dashboard listens on the LAN on port `9080` by default (never overlapping with `hgw-voice` on `8080`). For remote access (Tailscale, Cloudflare Tunnel) see [docs/remote-access.md](docs/remote-access.md).

## Privacy

- Nothing is recorded until setup is finished.
- Per-device site lists are off until you enable them in Settings.
- Strictly generic DNS presets (`1.1.1.1`, `9.9.9.9`, public DoT) with zero bundled custom hostnames or telemetry.
- A router diagnostic (`jiospidown doctor --report`) is redacted locally before sharing.

## Develop & Build

- Mock dashboard UI locally: `python3 dev/mock.py` (key `devkey`)
- UI & schema checks: `node dev/test-ui.mjs && python3 dev/check-schema.py && python3 dev/contract_test.py`
- Tarball bundle: `./build.sh`
- OpenWrt `.apk` / `.ipk`: `dev/build-packages.sh`

## Licence & Attribution

MIT, see [LICENSE](LICENSE). Built upon [TheRohit/lookout](https://github.com/TheRohit/lookout) (Copyright (c) 2026 Rohit Meshram).
Location data from DB-IP Lite (CC BY 4.0) and iptoasn (public domain), fetched via `jiospidown geo update`. App logos are trademarks of their owners, used only for identification.
