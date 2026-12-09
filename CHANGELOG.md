# Changelog

All notable changes to jiospidown. Versions follow `packaging/VERSION`; the packages are
`<version>-r<release>`.

## universal (Multi-Router & Zero-Root Branch)

- **Zero-Root Universal LAN Companion (`agent/`):** Pure Node.js 20+ companion (Windows, Linux, macOS, Raspberry Pi, Android Termux, Docker) with zero npm dependencies serving the full `router/www/` dashboard on port `9080`.
- **Auto-Discovery Probes:** Automatic gateway detection & latency probes, UPnP IGD WAN throughput/IP polling + SSDP LAN device enrichment, pure-JS SNMP v1/v2c BER interface & ARP polling, `/24` LAN sweep + mDNS (`224.0.0.251:5353`) + NetBIOS (`UDP 137`) + reverse DNS + OUI vendor & OS/icon classification, and host Wi-Fi + nearby BSSID channel scanners (`netsh` on Windows, `iw scan dump`/`iw scan` on Linux, `airport` on macOS).
- **Vendor Fingerprinting & Web Adapters:** Auto-detects Reliance Jio, OpenWrt LuCI, ASUS, TP-Link, Nokia/Airtel, Huawei, ZTE, MikroTik, Ubiquiti, NETGEAR, D-Link, Tenda, GL.iNet, and AVM FRITZ!Box, with live HTTP/RPC polling for **OpenWrt LuCI (`ubus`)**, **MikroTik REST**, **ASUS (`login.cgi` + `appGet.cgi`)**, and read-only Jio HTTP status.
- **Optional `--dns` Mode (`:53`):** UDP/TCP DNS proxy with DoT (`Cloudflare`, `Quad9`, `AdGuard`) selectable right in Settings (`jio.dot`), StevenBlack Unified Hosts Ad Blocker, `144+` app signatures, per-device domain feed, and offline Data Map country/ASN resolution via `node agent/index.mjs geo-update`.
- **Non-OpenWrt Linux Router Support (`router/`):** Added `probes/wifi_wl.lua` for Broadcom `wl` routers (Asuswrt-Merlin, FreshTomato, DD-WRT), non-OpenWrt `nvram`/`/etc/os-release` board detection in `system_proc.lua`, `ip -4 addr` WAN detection fallback in `net_proc.lua`, and multi-distro `dnsmasq` lease fallbacks in `hosts_leases.lua`, pinned by `tests/unit/universal_test.lua`.

## 1.0.1

- Replaced the mandatory 26-character setup token screen with OpenWrt router login (`rpcd`/`ubus` username & password) on supported OpenWrt routers, while keeping the SSH setup code as a collapsed fallback.
- Fixed the `auth.luci` bypass bug in `setup.js` that triggered an immediate 401 session-ended error on LuCI routers, fixed `pidof` daemon detection in `jio.storage`, removed the dead `v1` branch in `api.lua`, and fixed `server.auth` / `username` support across setup and dashboard settings.
- Added selectable login modes in both Step 5 of setup and Settings -> Sign-in (switch anytime between OpenWrt router login and custom dashboard username + password).

## 1.0.0

- Initial release of `jiospidown` for JioRouter AX6000 (`JIDU6101` / `JIDU6J01` / `JIDU6401`) and OpenWrt routers, defaulting to port `9080`.
- Added modular Jio probes (`jio.wan` VLAN/`464xlat`/IPv6-PD/WED, `jio.dot` generic Stubby/DoT presets, `jio.storage` USB NAS/SMB/MiniDLNA, `jio.homelab` voice/printer/tunnel detection).
- Stripped vendor/Airtel-specific profiles, legacy v1 collector paths, and proprietary DNS presets.

## 0.9.4

- Smoke tests read whole process lines; page names checked against SLUG
- Dashboard: each page has its own address, so back and forward work

## 0.9.3

- Wi-Fi channels page, channel changes, and a blackbox fix
- Remove the classic design; fix hover tooltips; UI rulebook
- CLAUDE.md: what the UI revamp taught; dev/shoot-readme.sh for the README screenshots

## 0.9.2: downloads from the project's own site, and installer fixes from an install audit

### Downloads

- The one-liner is shorter, `wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh`, and the
  installer downloads the release from that site first. It is a storage bucket (Cloudflare R2)
  behind the project's own address, filled by the release workflow with the same files as the
  GitHub release, and it keeps every release under `/vX.Y.Z/`.
- `--version X.Y.Z` no longer goes through GitHub's API, which answers 60 requests an hour for
  one public address (a whole office or a carrier's shared address counts as one), and whose
  download links OpenWrt's `wget` cannot follow. A pinned version comes from the site.
- An install that starts while a release is being published can no longer stop with a checksum
  mismatch: a release's files on the site never change, and "latest" switches in one step after
  all of them are there. On the `dist` branch every release replaced the files in place.
- When the site does not answer, the installer downloads the latest release from the `dist`
  branch on raw.githubusercontent.com as before, file by file if need be, and only when that
  branch holds the same version. The old one-liner (`.../jiospidown/dist/install.sh`) keeps working.
- `JIOSPIDOWN_SITE` and `JIOSPIDOWN_RAW` name other download addresses (a mirror, a test).

### Development

- `dev/publish-r2.sh <release dir> <version> [--latest]` uploads a release to the bucket with
  Cloudflare's `cf` CLI and checks that the site serves it; the Release workflow runs it after
  the GitHub release (repository secrets `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`).
- The Release workflow runs its tests and smoke tests side by side, one job per OpenWrt version
  and suite, instead of ten suites one after another in one job (`dev/release.sh --artifacts`
  collects the files once they have all passed).
- `dev/openwrt-test/smoke-get.sh` tests the download order against two local web servers: the
  site, a pinned version, a version that does not exist, a file missing on the site, the site
  down, and both down.

### Install

- Airtel AOT5222ZY: the one-command installer now runs there. It found programs with
  `command -v`, and that firmware's shell has no `command` builtin, so it stopped with "neither
  sha256sum nor openssl" (on the router and through `--to`). It walks `PATH` itself now.
- Airtel AOT5222ZY, a router fresh from the unlock: the bundle's installer needed an
  `/etc/cf-dns.sh` that only a router set up by hand had, and never started the DNS watcher at
  boot. It now installs the watcher by itself, adds its boot block to `/etc/rc.local` (unless the
  file starts it already), and `uninstall.sh` removes both again. A watcher from before jiospidown is
  still kept and put back.
- Airtel AOT5222ZY: the dashboard listens on the LAN bridge's address instead of a fixed
  `192.168.1.1` (still the fallback), for routers whose LAN address was changed. The installer
  says what it does to DNS (Cloudflare upstream, query logging, one dnsmasq restart of about a
  second on a first install); docs/airtel.md said it restarted nothing.
- The standalone and Airtel installers check that the dashboard answers before they print its
  address, and show the last lines of the error log when it does not.
- Standalone and Airtel: `start.sh` records the collector's process id as it starts it. Before,
  `stop.sh` could not stop a collector in its first seconds, so an uninstall right after a start
  left it running in a deleted folder, and two quick starts could run two collectors.
- Packages: `apk update` / `opkg update` get three tries, and when they still fail the installer
  says the router could not download its package lists, instead of "the package manager cannot
  install jiospidown here" with a list of missing packages.
- Packages: `/etc/init.d/jiospidown reload` (and `stop`) in the collector's first seconds stopped
  nothing, because the collector had not written its pid file yet; it then kept the settings it
  had read at its start, for example it stayed in setup mode after setup was marked complete.
  The init script asks procd for the collector's pid when there is no pid file. A slow release
  runner hit this (the remote access smoke test on 24.10 failed after 22 minutes).
- Standalone and Airtel web server: a client that stopped sending its request was sometimes cut
  off with no answer instead of `408`, when the wait ended a fraction of a millisecond before
  the deadline (the time-out was rounded down). It is rounded up, and a time-out is told apart
  from a client that left.
- `--to user@router`: the temporary folder on the computer is removed when the SSH connection
  fails too, and a failed connection is reported as that, not as the router's checks.
- The one-command link is now the installer published with the latest release
  (`raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh`), tested with that release's
  files; before, it was whatever `main` held. The old link keeps working.
- The installer prints the setup link once, as its last lines (the package printed it as well, in
  the middle of the package manager's output).
- Tests: the installer smoke test installs, upgrades and uninstalls the Airtel bundle the way that
  router does (its marker file, its programs, a shell without `command`), on a fresh router and on
  one with a watcher from before.

## 0.9.1: the new design, one-command install

### Install

- One command on the router installs or upgrades jiospidown:
  `wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/main/install.sh | sh`.
  It picks the `.apk`, `.ipk`, Airtel or standalone build, checks every file against
  `SHA256SUMS`, and changes nothing until every check passes: 1 MB of flash always stays free,
  a package-manager dry run must not remove or replace other packages, it never unpacks over a
  folder that is not jiospidown's, a standalone upgrade keeps `jiospidown.conf`, and a failed one puts
  the previous version back. Downloads come from the `dist` branch on raw.githubusercontent.com
  (the release workflow puts the latest release's files there), else GitHub's API: OpenWrt's
  `wget` (uclient-fetch) hangs on the over-4 KB header line of GitHub's release-download redirect.
  `--uninstall`, `--version X.Y.Z` and `--no-luci` after `sh -s --`. Where the router cannot
  download over HTTPS, `--to user@router` runs it from a computer: the computer downloads and
  checks the files, copies them over SSH, and the router runs the same checks. It works with
  the Airtel firmware's programs (no `id`, `mktemp` or `sha256sum`; `openssl` checks the files).
- Releases are built, tested and published by a GitHub workflow, run by hand from Actions →
  Release.
- `jiospidown geo update` (and setup's location-table download) gets `geo.bin` from the `dist`
  branch, and resolves GitHub release links through the API, so it works with OpenWrt's `wget`.
- Package upgrades: apk now restarts the collector (it kept running the old version until a
  reboot), and opkg no longer runs the uninstall steps in the middle of an upgrade.
- The standalone and Airtel bundles' files belong to root, not the user who built them.

### Dashboard

- The New design is now the default: new colours in light and dark, 12/8/6 corner
  radii, 32px controls (36px on phones), one filled primary button and one style for selected
  items, and a separate data blue for charts and maps. Settings → This browser → New design
  turns it off for the classic look.
- Settings is one column of sections with a sticky index, and each row explains itself under
  its label. Devices panes are cards on the page. On phones the bar is five tabs plus More.
- Text that follows an icon lines up with the text, not the icon (Sync status, Logs events,
  Wi-Fi readings, Wi-Fi health, the ad blocker note). Stacked lines that touched get room.
- Polish in both designs: one blue, green and red; tabular live numbers; quieter selected
  chips; one back chevron; arrows drawn like the icon set; even day bars on phone Insights;
  topology fits its space; empty lists read as one line under their title.
- Cloud sync shows the Turso and Prometheus logos.
- README screenshots show the new design.

## 0.9.0: first public preview (2026-12-08)

jiospidown used to be a dashboard for one ISP router. This release runs it on OpenWrt 24.10 and
25.12 in general, detects what each router can do, and keeps the original router working as a
vendor profile.

### Install

- OpenWrt packages: `jiospidown` (`.apk` for 25.12, `.ipk` for 24.10, architecture `all`),
  and `luci-app-jiospidown`. A standalone install for OpenWrt-based firmware without a package
  manager. Built with the OpenWrt SDK (`dev/build-packages.sh`).
- The web server runs as an unprivileged `jiospidown` user and listens on the LAN address only.
  Privileged actions go through a fixed list run by the collector (the command spool): every
  dashboard change (rename, block, capture, ad blocker, Wi-Fi rooms, Settings switches, Cloud
  sync destinations, remote access) is checked, queued and run as root; the page waits for
  the answer.
- A new install records nothing until setup is finished; a one-time setup code guards it.
- Setup wizard (`setup.html`): router check, interfaces, storage, features, privacy, review and
  apply, first data. The setup code is 26 characters, shown in groups of five; five wrong tries
  pause it for a minute. Nothing changes on the router before Apply, and every change runs as
  root in the collector from a fixed list of steps.
- Optional packages jiospidown can install with consent (tcpdump-mini, iw, ca-bundle, block-mount),
  sized by the package manager first; refused offline, without space or on vendor firmware.
- dnsmasq query logging: Now, Tonight at 4:00 (jiospidown's own schedule, no cron) or Not now.
- `jiospidown setup` without a browser: questions, `--auto`, `--answers FILE`, `--print-defaults`.
- Existing installs (the Airtel bundle, early packages) are marked set up and never see the
  wizard; the settings file carries a version for later migrations.
- Settings → Setup opens the wizard at a step; the health banner's Fix links do the same.
- When an optional apply step fails (a package, the firewall table, the map download), "Continue
  without it" leaves it out and finishes setup; a reload or a jiospidown restart during apply is
  picked up instead of spinning.
- `jiospidown` command: `status`, `doctor`, `setup`, `key`, `url`, `logs`, `config`, `geo update`,
  `version`.

### Works on more routers

- Probes for stock OpenWrt (ubus, hostapd, nftables/fw4, DHCP leases, bridge ports, dnsmasq
  settings, pstore crash records), chosen per router by a detection engine. `jiospidown doctor`
  says what it found, what is missing and the command that fixes it.
- A supported-router registry in the profiles, with `docs/hardware.md` generated from it.
  JioRouter AX6000 (JIDU6101) is listed, untested.
- `jiospidown doctor --report`: a redacted file (addresses, names, Wi-Fi names, tokens replaced) to
  attach to a GitHub issue so a router can be added; `dev/report-to-fixture.lua` turns it into a
  test fixture.
- AdGuard Home as a DNS source (query log and a read-only ad-block card), nlbwmon as a flow
  source, and a measured byte coverage: with hardware offload on, per-app figures say they are
  estimated instead of silently under-counting.
- Storage modes (RAM, flash, USB) with a daily write budget, retention presets, a guard for a
  USB stick that disappears (history continues in RAM and merges back), and RAM snapshots.
- The map's home country comes from config or the WAN address instead of a fixed country;
  `geo.bin` is read by seeking instead of loaded whole (`jiospidown geo update` fetches it).
- State document schema 2 (`docs/schema.md`, with a JSON Schema). Schema 1 stays available for
  one release.

### Dashboard

- Wired devices with their switch port, several WANs, guest networks.
- Apps and providers without a logo get coloured initials (the logos ship with every install).
- Settings → Remote access sets up Tailscale or a Cloudflare Tunnel from the dashboard: a check of
  the router, a plan with sizes and a consent for each change, background steps you can follow,
  a sign-in link or auth key for Tailscale, `tailscale serve` for the dashboard, SSH and the home
  network over an optional firewall zone. For Cloudflare: paste a token (stored mode 600, passed in
  the environment, never shown again), install from the feed or a pinned static binary, run under
  jiospidown's own `jiospidown-tunnel` service, and check that Cloudflare Access is in front; a public
  hostname stops the tunnel until Access is added or you choose Run anyway, and the check runs
  daily. Health items `remote_missing` (removed by a sysupgrade) and `remote_public`. Installs
  jiospidown didn't make, and vendor firmware, are shown read only.
- Settings switch for per-device site lists (off by default on new installs).

### Security

- Sign-in is a POST that sets an `HttpOnly; SameSite=Strict` cookie (`Secure` behind https);
  page scripts no longer hold the key. A wrong key costs a second.
- Every POST needs a JSON body or the `X-Jiospidown: 1` header, so a form on another site cannot
  trigger an action.
- `luci-app-jiospidown`: LuCI's Status → jiospidown signs in with a one-time code (60 seconds, one use)
  made by rpcd as root; no key needed for a LuCI admin.

### Fixes

- A curl that cannot start (some vendor firmware ships a broken one) no longer counts as a
  download tool: uclient-fetch and wget come first, and curl must answer `--version`.

### Docs

- README rewritten for OpenWrt in general; the Airtel walk-through moved to `docs/airtel.md`.
- `docs/remote-access.md` (Tailscale; Cloudflare Tunnel with Access), `docs/profiles.md`,
  `docs/hardware.md`, `docs/schema.md`.
- The history Worker is a deploy-your-own template (`worker/README.md`, `wrangler.jsonc`,
  `JIOSPIDOWN_ROUTER` for several routers in one database).

### Cloud sync

- Turso table layout 2: a `router` column so several routers can share one database.
  `jiospidown sync test` checks the connection and layout; `jiospidown sync upgrade` moves a layout 1
  database in one transaction (asks first). The sender switches by itself when another router has
  upgraded the database. The Worker serves one router per request (`JIOSPIDOWN_ROUTER` or `?router=`).
- Destinations: any number of Turso or self-hosted libSQL databases, signed webhooks
  (HMAC-SHA256 with a timestamp) and a Prometheus endpoint, each with its own schedule, queue
  cursor and privacy level: Totals only (the default for new ones), Per device, or Per device and
  sites. A failing destination retries with backoff and never holds the others back.
- Settings → Cloud sync: add, test and remove destinations, see exactly what each one would send
  (sample rows from the router, filtered for its level) and how many megabytes a day.
- Insights and the map read days older than 35 back through the router; no Worker needed.
- `turso.env` moves into the settings on first start, at level Per device and sites, and keeps
  sending exactly the same batches. `jiospidown sync status|test|preview|estimate|migrate`.
  See `docs/cloud-sync.md`.
- GitHub issue templates (router report, bug) and a pull-request checklist.

### Upgrading from the Airtel bundle

- The project was renamed from `netdash` to `jiospidown`; `rename-from-netdash.sh` moves an existing
  install once (with `--check` first and an automatic rollback).
- Browsers that still hold the old cookie are signed in once and moved to the new one.

## Before 0.9

A single-router dashboard for the Airtel AOT5222ZY, installed from a tarball. Not versioned.
