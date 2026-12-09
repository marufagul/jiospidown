#!/usr/bin/env python3
"""Synthetic fixture for phase 8 (pluggable sources): tests/fixtures/generic/jio-adguard.

The jio-pppoe router (synthetic JIDU6101, see tests/fixtures/generic/README.md) with
  - AdGuard Home answering DNS on port 53 and its HTTP API on 127.0.0.1:3000 (dnsmasq moved to
    port 54, DHCP only): http/ answers for /control/status, /control/querylog/config,
    /control/querylog, /control/filtering/status. Shapes from AdGuard Home's
    openapi/openapi.yaml (v0.107: ServerStatus, QueryLogConfig, QueryLog / QueryLogItem,
    FilterStatus); values invented.
  - nlbwmon installed: cmd/nlbw_-c_json_-g_ip_mac in the layout of nlbwmon's client.c
    (`nlbw -c json`: {"columns": [...], "data": [[...]]}); values invented.
  - /proc/net/nf_conntrack with accounting (kernel nf_conntrack_standalone.c layout).
Every value is invented; nothing comes from a real router.

  python3 -I dev/fixtures/gen_phase8.py
"""
import json, os, re, shutil

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
SRC = os.path.join(ROOT, "tests/fixtures/generic/jio-pppoe")
DST = os.path.join(ROOT, "tests/fixtures/generic/jio-adguard")


def mangle(s):
    s = re.sub(r"[^\w.\-]+", "_", s)
    return s.strip("_")[:160]


def put(rel, text):
    p = os.path.join(DST, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(text)


def http(url, obj):
    put("http/" + mangle("GET " + url), json.dumps(obj, indent=1) + "\n")


A = "http://127.0.0.1:3000"
CLOCK = 1796488850          # jio-pppoe's clock: 2026-12-05T16:40:50Z


def iso(t, frac="123456"):
    import time
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + "." + frac + "Z"


def main():
    if os.path.exists(DST):
        shutil.rmtree(DST)
    shutil.copytree(SRC, DST)

    # dnsmasq on port 54 (DHCP only), AdGuard Home on 53
    p = os.path.join(DST, "cmd/uci_-q_show_dhcp")
    with open(p) as f:
        t = f.read()
    if "dhcp.@dnsmasq[0].port=" not in t:
        t = t.replace("dhcp.@dnsmasq[0]=dnsmasq\n", "dhcp.@dnsmasq[0]=dnsmasq\ndhcp.@dnsmasq[0].port='54'\n", 1)
    with open(p, "w") as f:
        f.write(t)

    http(A + "/control/status", {
        "dns_addresses": ["192.168.1.1", "127.0.0.1", "::1"], "dns_port": 53, "http_port": 3000,
        "protection_enabled": True, "protection_disabled_duration": 0, "dhcp_available": False,
        "running": True, "version": "v0.107.57", "language": "en", "start_time": 1796402450000})
    http(A + "/control/querylog/config", {
        "enabled": True, "interval": 86400000, "anonymize_client_ip": False, "ignored": [],
        "ignored_enabled": False})
    # newest first, as the API returns it
    q = [
        (CLOCK - 2, "192.168.1.21", "www.youtube.com", "A", "NOERROR", "NotFilteredNotFound", False, "https://dns10.quad9.net:443/dns-query",
         [("CNAME", "youtube-ui.l.google.com."), ("A", "142.250.183.14")]),
        (CLOCK - 5, "192.168.1.22", "graph.instagram.com", "A", "NOERROR", "NotFilteredNotFound", True, "",
         [("A", "157.240.16.174")]),
        (CLOCK - 9, "192.168.1.22", "ads.example-tracker.com", "A", "NOERROR", "FilteredBlackList", False, "",
         [("A", "0.0.0.0")]),
        (CLOCK - 14, "192.168.1.23", "broken.example.net", "A", "SERVFAIL", "NotFilteredError", False, "https://dns10.quad9.net:443/dns-query",
         []),
        (CLOCK - 20, "192.168.1.21", "www.youtube.com", "AAAA", "NOERROR", "NotFilteredNotFound", False, "https://dns10.quad9.net:443/dns-query",
         [("AAAA", "2404:6800:4009:82b::200e")]),
    ]
    data = []
    for t, client, name, qt, status, reason, cached, up, ans in q:
        e = {"answer": [{"type": a, "value": v, "ttl": 300} for a, v in ans],
             "answer_dnssec": False, "cached": cached, "client": client, "client_info": {"whois": {}, "name": "", "disallowed_rule": "", "disallowed": False},
             "client_proto": "", "elapsedMs": "12.5", "question": {"class": "IN", "name": name, "type": qt},
             "reason": reason, "rules": [{"filter_list_id": 1, "text": "||" + name + "^"}] if reason.startswith("Filtered") else [],
             "status": status, "time": iso(t), "upstream": up}
        data.append(e)
    http(A + "/control/querylog?limit=50", {"data": data, "oldest": data[-1]["time"]})
    http(A + "/control/filtering/status", {
        "enabled": True, "interval": 24,
        "filters": [
            {"enabled": True, "id": 1, "last_updated": "2026-12-04T06:00:00+05:30", "name": "AdGuard DNS filter",
             "rules_count": 61534, "url": "https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"},
            {"enabled": False, "id": 2, "last_updated": "2026-12-01T06:00:00+05:30", "name": "AdAway Default Blocklist",
             "rules_count": 6540, "url": "https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt"}],
        "whitelist_filters": [],
        "user_rules": ["@@||cdn.example-shop.com^", "||annoying.example.org^", "# a comment"]})

    # nlbwmon
    put("fs/usr/sbin/nlbw", "")
    cols = ["family", "proto", "port", "mac", "ip", "conns", "rx_bytes", "rx_pkts", "tx_bytes", "tx_pkts", "layer7"]
    rows = [
        [4, "", 0, "02:00:5e:20:00:30", "192.168.1.30", 120, 52428800, 40000, 3145728, 20000, None],
        [6, "", 0, "02:00:5e:20:00:30", "fd00::30", 10, 1048576, 900, 65536, 500, None],
        [4, "", 0, "02:00:5e:20:00:21", "192.168.1.21", 300, 734003200, 520000, 31457280, 180000, None],
        [4, "", 0, "00:00:00:00:00:00", "192.168.1.1", 5, 1000, 10, 1000, 10, None],
    ]
    put("cmd/nlbw_-c_json_-g_ip_mac", json.dumps({"columns": cols, "data": rows}) + "\n")

    # connection tracking with byte accounting
    put("fs/proc/sys/net/netfilter/nf_conntrack_acct", "1\n")
    put("fs/proc/sys/net/netfilter/nf_conntrack_max", "65536\n")
    put("fs/proc/sys/net/netfilter/nf_conntrack_count", "3\n")
    put("fs/proc/net/nf_conntrack",
        "ipv4     2 tcp      6 7440 ESTABLISHED src=192.168.1.21 dst=142.250.183.14 sport=50112 dport=443 packets=900 bytes=60000 "
        "src=142.250.183.14 dst=100.64.12.34 sport=443 dport=50112 packets=2400 bytes=3400000 [ASSURED] mark=0 zone=0 use=2\n"
        "ipv4     2 udp      17 170 src=192.168.1.22 dst=157.240.16.174 sport=41000 dport=443 packets=300 bytes=40000 "
        "src=157.240.16.174 dst=100.64.12.34 sport=443 dport=41000 packets=800 bytes=1100000 [ASSURED] mark=0 zone=0 use=2\n"
        "ipv4     2 tcp      6 60 TIME_WAIT src=192.168.1.30 dst=192.168.1.1 sport=40000 dport=80 packets=5 bytes=400 "
        "src=192.168.1.1 dst=192.168.1.30 sport=80 dport=40000 packets=5 bytes=900 [ASSURED] mark=0 zone=0 use=2\n")


if __name__ == "__main__":
    main()
