# Matrix Fixtures

Seven simulated OpenWrt hardware/firmware fixtures covering the Phase 2 compatibility matrix:

| Fixture | Profile |
|---|---|
| `mips-64mb-swconfig-fw3` | OpenWrt 21.02.7, MIPS 24Kc, 64 MB RAM, jffs2, swconfig, fw3 legacy iptables, opkg, missing applets |
| `armv7-256mb-dsa-ath10k` | OpenWrt 23.05.5, ARMv7, 256 MB RAM, ubifs, DSA, ath10k_pci, fw4 + iptables-nft wrapper, opkg |
| `mt7986-512mb-ax6000-wed` | OpenWrt 25.12.0, MT7986 aarch64, 512 MB RAM, ubifs, DSA, mt7915e wed_enable=Y, fw4, nlbwmon, apk, pstore |
| `x86-4gb-nowifi-multinic` | OpenWrt 25.12.0, x86_64 N100, 4 GB RAM, ext4/NVMe, 4x NICs, zero Wi-Fi, hwmon CPU+fan, apk |
| `wifi7-triband-6g-mlo` | OpenWrt 25.12.0, MT7988A aarch64, 1 GB RAM, mt7996e tri-band 2.4/5/6 GHz, EHT320, MLO, 802.11s/k/v/r, apk |
| `wwan-5g-mm-glinet` | GL.iNet fork (`/etc/glversion`), ARM64, 512 MB RAM, ModemManager + wwan0 + usb0, mwan3, tailscale |
| `pppoe-sqm-adguard-conflict` | OpenWrt 24.10.4, PPPoE + VLAN 35, SQM/CAKE + fw4 HW offload conflict, AdGuardHome, unbound, banip, acct=0 |

Note: `cmd/ubus_list_hostapd` and `cmd/ubus_-v_list_hostapd` omit the trailing `.` from `replay.mangle("ubus list hostapd.*")` so the files remain valid on Windows NTFS and git checkouts. `tests/unit/matrix_test.lua` falls back to stripping a trailing `.` when resolving fixture command files.
