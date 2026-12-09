"""Builds router/geohints.txt, the small table the collector uses to place servers:

  python3 dev/build-geohints.py airports.csv router/geohints.txt [home_lat,home_lon] [home_cc]

airports.csv: OurAirports (public domain), https://davidmegginson.github.io/ourairports-data/airports.csv
Default home is Delhi (28.61,77.21), IN.

Line "F": per country, the least round-trip time physically possible from home, in tenths of
a millisecond. Light in fibre covers about 200 km per ms one way, so a reply after m ms means
the server is at most m x 100 km away. The distance is to the nearest airport or airfield in
that country (the third-nearest, so one mis-coded row can't move a country), less a 100 km margin.
Line "A": IATA airport code + country for every large or medium airport with a code, used to
read the site codes CDNs put in response headers and host names (DEL, BOM, MAA, SIN...).
"""
import csv, math, sys

def km(a, b, c, d):
    p = math.pi / 180
    h = math.sin((c - a) * p / 2) ** 2 + math.cos(a * p) * math.cos(c * p) * math.sin((d - b) * p / 2) ** 2
    return 2 * 6371 * math.asin(math.sqrt(h))

def main():
    src, out = sys.argv[1], sys.argv[2]
    hl = [float(x) for x in (sys.argv[3] if len(sys.argv) > 3 else '28.61,77.21').split(',')]
    home = sys.argv[4] if len(sys.argv) > 4 else 'IN'
    near, iata = {}, {}
    for r in csv.DictReader(open(src, encoding='utf-8')):
        cc, t = r['iso_country'], r['type']
        if not cc or len(cc) != 2 or t in ('heliport', 'closed', 'balloonport', 'seaplane_base'): continue
        try: d = km(hl[0], hl[1], float(r['latitude_deg']), float(r['longitude_deg']))
        except ValueError: continue
        near.setdefault(cc, []).append(d)
        code = (r['iata_code'] or '').strip()
        if t in ('large_airport', 'medium_airport') and len(code) == 3 and code.isalpha():
            # a code is unique; prefer the bigger airport if two rows ever share one
            if code not in iata or t == 'large_airport': iata[code] = cc
    # third-nearest, so one mis-coded airfield (there are some) can't drag a country closer
    near = {cc: sorted(l)[min(2, len(l) - 1)] for cc, l in near.items()}
    near[home] = 0
    fl = {cc: max(0, int((d - 100) / 100 * 10)) for cc, d in near.items()}   # tenths of a ms
    with open(out, 'w') as f:
        f.write('F ' + ' '.join(f'{cc}{v}' for cc, v in sorted(fl.items())) + '\n')
        f.write('A ' + ' '.join(f'{c}{cc}' for c, cc in sorted(iata.items())) + ' \n')
    print(f'{out}: {len(fl)} countries, {len(iata)} airport codes')
    for cc in ('IN', 'PK', 'NP', 'BD', 'AE', 'SG', 'HK', 'JP', 'DE', 'FR', 'GB', 'US', 'CA', 'AU'):
        print(cc, fl.get(cc, '?') / 10 if cc in fl else '?', 'ms')

if __name__ == '__main__':
    main()
