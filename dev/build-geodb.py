"""Builds router/geo.bin, the compact IP -> country / network-owner table the collector
uses for the "Where your data goes" map.

  python3 dev/build-geodb.py dbip-country-lite-YYYY-MM.csv.gz ip2asn-v4.tsv.gz ip2asn-v6.tsv.gz router/geo.bin

Sources (download fresh copies monthly):
  https://db-ip.com/db/download/ip-to-country-lite  IP to Country Lite, CC BY 4.0
      "IP Geolocation by DB-IP" (https://db-ip.com) must be shown wherever the data is used.
  https://iptoasn.com                               ip2asn v4/v6, public domain (PDDL)

Only a curated list of network owners is kept (the big clouds, CDNs, platforms and Indian
ISPs): naming every one of the ~80k networks would cost megabytes for little gain.

Format (all integers big-endian):
  "LKGEO1\\n"
  u16 ncc, then ncc x 2-byte country codes (index 0 = unknown "--")
  u16 norg, then norg x (u8 len, name bytes)    (index 0 = not in the curated list)
  four sections, each: u32 n, n x start, n x u8 value
     v4 country, v4 owner: start is u32
     v6 country, v6 owner: start is the top 64 bits of the address, as 2 x u32
  A lookup finds the last start <= address; its value applies up to the next start.
"""
import gzip, ipaddress, struct, sys

ORGS = {
    'Airtel': [9498, 24560, 45609, 45514],
    'Jio': [55836, 64049],
    'Google': [15169, 396982, 36040, 19527, 139070, 43515, 36561, 36384, 36385, 16550],
    'Amazon': [16509, 14618, 38895, 8987, 7224, 10124],
    'Cloudflare': [13335, 209242, 395747],
    'Akamai': [20940, 16625, 21342, 32787, 35994, 12222, 33905, 18680, 23454, 24319, 34164, 63949, 18717, 23903],
    'Meta': [32934, 63293, 54115],
    'Apple': [714, 6185, 2709],
    'Microsoft': [8075, 8068, 8069, 3598, 12076, 8070, 8071],
    'Netflix': [2906, 40027, 55095],
    'Fastly': [54113],
    'Valve': [32590],
    'Riot Games': [6507],
    'Sony': [7970, 33353],
    'Edgio': [15133, 22822],
    'Oracle': [31898, 7160],
    'DigitalOcean': [14061],
    'Hetzner': [24940],
    'OVH': [16276],
    'Alibaba': [45102, 37963, 24429],
    'Tencent': [132203, 45090, 132591],
    'ByteDance': [396986, 138699, 137775],
    'Zoom': [30103],
    'Telegram': [62041, 44907, 59930, 62014],
    'X': [13414, 35995],
    'GitHub': [36459],
    'CDN77': [60068],
    'Bunny': [200325],
    'Tata Comm.': [4755, 6453],
    'Vodafone Idea': [55410, 38266],
    'BSNL': [9829],
    'ACT': [24309],
    'Hathway': [17488],
    'Xiaomi': [59019],
    'Samsung': [9644, 38644],
    'Spotify': [8403],
    'Discord': [49544],
    'Linode': [],
}


def ranges_dbip(path):
    for line in gzip.open(path, 'rt'):
        s, e, cc = line.strip().split(',')
        yield ipaddress.ip_address(s), ipaddress.ip_address(e), cc


def ranges_asn(path, owner):
    for line in gzip.open(path, 'rt', encoding='utf-8', errors='replace'):
        p = line.rstrip('\n').split('\t')
        if len(p) < 3: continue
        o = owner.get(int(p[2]))
        if o: yield ipaddress.ip_address(p[0]), ipaddress.ip_address(p[1]), o


def boundaries(rows, key, v6):
    """rows sorted by start -> merged [(start_key, value_index)] with gaps as 0."""
    out, nxt = [], 0
    for s, e, v in rows:
        s, e = int(s), int(e)
        if v6: s, e = s >> 64, e >> 64
        if out and s > nxt: out.append((nxt, 0))
        if out and out[-1][0] == s: out[-1] = (s, v)
        elif not out or out[-1][1] != v: out.append((s, v))
        nxt = e + 1
    out.append((nxt, 0))
    m = []
    for s, v in out:
        if m and m[-1][1] == v: continue
        if m and m[-1][0] == s: m[-1] = (s, v); continue
        m.append((s, v))
    return m


def section(b, v6):
    b = [x for x in b if x[0] < (1 << (64 if v6 else 32))]   # drop the end-of-space marker
    parts = [struct.pack('>I', len(b))]
    parts += [struct.pack('>II', s >> 32, s & 0xffffffff) if v6 else struct.pack('>I', s) for s, _ in b]
    return b''.join(parts) + bytes(v for _, v in b)


def main():
    dbip, a4, a6, out = sys.argv[1:5]
    ccs = ['--']; cci = {}
    def ci(cc):
        if cc in ('ZZ', '') : return 0
        if cc not in cci: cci[cc] = len(ccs); ccs.append(cc)
        return cci[cc]
    c4, c6 = [], []
    for s, e, cc in ranges_dbip(dbip):
        (c6 if s.version == 6 else c4).append((s, e, ci(cc)))
    names = ['']; owner = {}
    for n, asns in ORGS.items():
        if not asns: continue
        names.append(n)
        for a in asns: owner[a] = len(names) - 1
    o4 = sorted(ranges_asn(a4, owner), key=lambda r: int(r[0]))
    o6 = sorted(ranges_asn(a6, owner), key=lambda r: int(r[0]))
    c4.sort(key=lambda r: int(r[0])); c6.sort(key=lambda r: int(r[0]))
    secs = [boundaries(c4, 0, False), boundaries(o4, 0, False), boundaries(c6, 0, True), boundaries(o6, 0, True)]
    assert len(ccs) < 256 and len(names) < 256
    blob = b'LKGEO1\n' + struct.pack('>H', len(ccs)) + ''.join(ccs).encode()
    blob += struct.pack('>H', len(names)) + b''.join(bytes([len(n.encode())]) + n.encode() for n in names)
    blob += section(secs[0], False) + section(secs[1], False) + section(secs[2], True) + section(secs[3], True)
    open(out, 'wb').write(blob)
    print(f'{out}: {len(blob)} bytes; v4 country {len(secs[0])}, v4 owner {len(secs[1])}, v6 country {len(secs[2])}, v6 owner {len(secs[3])}; {len(ccs)} countries, {len(names) - 1} owners')


if __name__ == '__main__':
    main()
