# Stock OpenWrt fixtures (phase 5 probes)

Used by `tests/unit/generic_probes_test.lua`. Same replay layout and anonymisation rules as the
other fixtures (see `../README.md`): MACs `02:00:5e:...`, addresses from the documentation and
CGNAT ranges, SSIDs `ExampleNet-*`, generic host names.

**Real** means output produced by stock OpenWrt user space (netifd, fw4/nft, dnsmasq, odhcpd,
ubus, uci, busybox) running in a container, then redacted. **Synthetic** means written by
`dev/fixtures/gen_generic_p5.py` in the format of the named source; values are invented.
No file here comes from a real router.

## Real

| Path | How it was made |
|---|---|
| `container-25.12.6/`, `container-24.10.4/` | `dev/fixtures/container-lab.sh`: the `jiospidown-test` image booted with procd (`/sbin/init`, `NET_ADMIN`/`NET_RAW`), `dev/fixtures/lab-setup.sh` builds a lab network (dummy + veth ports in `br-lan`, static `wan` metric 10 with IPv6 and a /56, `wanb` on VLAN `eth1.100` metric 20, `br-guest` with its own firewall zone and DHCP pool, software flow offloading, dnsmasq query logging, a static host, DHCPv4 and DHCPv6 clients on the veth peers, a jiospidown block table), then `dev/capture-fixtures.sh` and `dev/redact-fixture.lua`. No Wi-Fi (no radios in a container), no pstore, mounts are Docker's. dnsmasq was started by hand without the procd jail (the jail crash-loops on cgroups in Docker); its config and leases are the ones the init script generated. Redaction renamed the static host `NAS-wired` to `Host-1`. |
| `container-*/cmd/uci_-q_-X_show_dhcp` | `uci -q -X show dhcp` type lines from the plain test image (default `/etc/config/dhcp`; the lab's extra sections are not in it). The anonymous dnsmasq section id `cfg01411c` is the stock one. |
| `text/bridge-fdb-show.lab-25.12.6.txt` | `bridge fdb show br br-lan` in the 25.12.6 lab with the `ip-bridge` package added (stock images have only busybox `brctl`); bridge-port MACs redacted by hand. Note the trailing space on learned entries. |
| `text/nft-list-table-jiospidown.lab-25.12.6.txt` | `nft list table inet jiospidown` after `fw_nft` sync + block in the lab: the set elements wrap across lines. |
| `text/fw4-print-hw-fallback.lab-25.12.6.txt` | `fw4 print` / `nft list flowtables` with `flow_offloading_hw=1` on devices without HW offload: fw4 prints `[!] Hardware flow offloading unavailable, falling back to software offloading` and omits `flags offload`. |

## Synthetic, shaped like the JioRouter JIDU6101

MT7986A (Filogic 830), MT7531 switch with DSA ports `lan1..3` + `wan`, mt7915e/mt76 radios
`phy0` (2.4 GHz) and `phy1` (5 GHz, HE160), OpenWrt 25.12.6 `mediatek/filogic`, kernel 6.12,
`br-lan`, PPPoE on `wan` (`pppoe-wan`), a guest SSID on `phy1-ap1` bridged into `br-guest`.

| Path | Source of the format |
|---|---|
| `jio-pppoe/cmd/ubus_call_system_board`, `_system_info` | procd `system.c` (`board`, `info`: `memory.available` since 23.05, `load` ×65536) |
| `jio-pppoe/cmd/ubus_call_network.interface_dump` | netifd `interface.c` / `ubus.c` dump, field names checked against the real container dumps (route entries without `metric`, `@wan` alias device, dynamic `wan_6` with `delegated` prefix, `ptpaddress` for PPP) |
| `jio-pppoe/cmd/ubus_call_network.device_status` | netifd `device.c` status; `devtype` `dsa` for switch ports and `wlan` for Wi-Fi are **assumed** from kernel `DEVTYPE` (the containers only show `bridge` and `8021q`) |
| `jio-pppoe/cmd/ubus_call_network.wireless_status` | netifd `wireless.c` status (radio `config.band`, `htmode`; interface `config.mode/ssid/network`) |
| `jio-pppoe/cmd/ubus_call_hostapd.*_get_status`, `_get_clients` | hostapd `src/ubus.c` (OpenWrt package): `rate.rx/tx` in kbit/s (driver's 100 kbit/s units ×100), `bytes`, `packets`, `airtime`, `signal`, capability flags `ht/vht/he/eht` |
| `jio-pppoe/cmd/iw_dev_*_info`, `_station_dump`, `_survey_dump` | iw 6.x `interface.c`, `station.c` (`tx bitrate: ... HE-MCS 11 HE-NSS 2`), `survey.c` (`[in use]`) |
| `jio-pppoe/cmd/ubus_call_dhcp_ipv6leases` | odhcpd `src/ubus.c` (`device.<if>.leases[]`, `duid`, `iaid`, `ipv6-addr[]` with `preferred-lifetime`/`valid-lifetime`), checked against the real lab reply; DUID-LLT, DUID-LL and DUID-UUID clients |
| `jio-pppoe/fs/tmp/dhcp.leases` | dnsmasq `lease.c` lease file |
| `jio-pppoe/cmd/brctl_showmacs_*`, `fs/sys/class/net/*/brport/port_no` | busybox `brctl showmacs`, kernel brport sysfs (hex `0x1`) |
| `jio-pppoe/cmd/nft_list_*`, `fs/usr/sbin/nft` | nftables output as seen in the lab, with `flags offload` (fw4 `ruleset.uc` when HW offload is available) and quoted device names (25.12) |
| `jio-pppoe/fs/sys/module/mt7915e/parameters/wed_enable` | mt76 module parameter (`Y`) |
| `jio-pppoe/fs/sys/fs/pstore/dmesg-ramoops-0`, `console-ramoops-0` | arm64 `traps.c`/`fault.c` oops layout; the `mt7915_mac_tx_free` crash is invented |
| `jio-pppoe/fs/proc/*`, `fs/proc/device-tree/compatible`, `fs/sys/class/thermal/thermal_zone0/temp` | standard kernel formats; the compatible string `jio,jidu6101\0mediatek,mt7986a` is **assumed** |
| `jio-pppoe/fs/proc/mounts`, `cmd/df_-k_*`, `cmd/uci_-q_show_fstab` | OpenWrt NAND layout (`/rom` squashfs, `/overlay` ubifs), block-mount fstab; a USB ext4 stick in fstab and a FAT stick not in it |
| `jio-pppoe/cmd/uci_-q_show_{dhcp,firewall}`, `uci_-q_-X_show_dhcp` | stock defaults plus guest zone/pool, `flow_offloading_hw 1`, a static host |
| `jio-ap/` | the same router as a wired access point: `lan` is `proto dhcp` with the default route, `dhcp.lan.ignore`, `wan` port bridged into `br-lan`, no guest network |

## Synthetic, phase 8 sources (`jio-adguard/`)

`dev/fixtures/gen_phase8.py` copies `jio-pppoe/` and adds what a Jio router running AdGuard Home
on port 53 and nlbwmon would answer. Every value is invented; the shapes follow the sources below.

| Path | Source of the format |
|---|---|
| `jio-adguard/http/GET_http_127.0.0.1_3000_control_status` | AdGuard Home `openapi/openapi.yaml` v0.107, `ServerStatus` (`dns_addresses`, `dns_port`, `http_port`, `protection_enabled`, `running`, `version`) |
| `jio-adguard/http/..._control_querylog_config` | same, `GetQueryLogConfigResponse` (`enabled`, `interval` in ms, `anonymize_client_ip`, `ignored`) |
| `jio-adguard/http/..._control_querylog_limit_50` | same, `QueryLog` / `QueryLogItem`: newest first, `oldest`, `time` RFC 3339 with microseconds, `question {class,name,type}`, `answer[] {type,value,ttl}`, `reason` (`NotFilteredNotFound`, `FilteredBlackList`, `NotFilteredError`), `status`, `cached`, `upstream`, `client`, `client_info`, `elapsedMs` (a string), `rules[]` |
| `jio-adguard/http/..._control_filtering_status` | same, `FilterStatus` (`enabled`, `interval` in hours, `filters[] {enabled,id,last_updated,name,rules_count,url}`, `user_rules[]` with an `@@\|\|domain^` allow rule) |
| `jio-adguard/cmd/uci_-q_show_dhcp` | jio-pppoe's, with `dhcp.@dnsmasq[0].port='54'` (AdGuard took 53) |
| `jio-adguard/cmd/nlbw_-c_json_-g_ip_mac`, `fs/usr/sbin/nlbw` | nlbwmon `client.c` JSON output (`{"columns": [...], "data": [[...]]}`; columns `family proto port mac ip conns rx_bytes rx_pkts tx_bytes tx_pkts layer7`), IPv4 and IPv6 rows for one host and an all-zero MAC row |
| `jio-adguard/fs/proc/net/nf_conntrack`, `fs/proc/sys/net/netfilter/nf_conntrack_{acct,max,count}` | kernel `nf_conntrack_standalone.c` with accounting on (`packets=`/`bytes=` per direction) |

## Synthetic, other shapes

| Path | Source of the format |
|---|---|
| `wan-kinds/<kind>.dump.json` (+ `.device.json`, `.wireless.json`) | netifd interface dumps for `dhcp`, `static`, `pppoe-vlan` (`wan.835`), `vlan-dhcp`, `qmi`, `mbim`, `ncm` (parent + dynamic `wwan_4`, as uqmi/umbim/comgt-ncm protocol handlers create), `modemmanager`, `usb-tether` (`usb0`), `wifi-sta` (`phy0-sta0`), `wireguard`, `dslite` (`ds-wan_4`), `multiwan` (metrics 10/20/30), `wan-down`, `no-wan` |
| `text/bridge-fdb-show.txt` | iproute2 `bridge fdb show` on a DSA switch (`lanN` and a Wi-Fi port, `self`/`permanent` entries) |
| `text/odhcpd.leases` | odhcpd `dhcpv6-ia.c` state file (`# <if> <duid> <iaid> <host> <valid> <assigned> <len> <addr/len>`) |
| `text/dnsmasq-v6.leases` | dnsmasq `lease.c` with the `duid` line and IPv6 entries |
| `text/pstore-arm32.txt`, `pstore-mips.txt`, `pstore-x86.txt`, `pstore-watchdog.txt` | each architecture's `traps.c` oops / soft-lockup layout |
| `text/iw-survey-mt7915.txt`, `iw-station-dump-eht.txt` | iw `survey.c`; iw `station.c` with EHT-MCS/EHT-NSS (Wi-Fi 7) |

Regenerate the synthetic part with `python3 -I dev/fixtures/gen_generic_p5.py` and the real
part with `dev/fixtures/container-lab.sh` (needs Docker; never touches a router).
