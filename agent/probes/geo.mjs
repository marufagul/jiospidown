import fs from 'node:fs';
import { ipToInt } from '../util.mjs';

// Parses router/geo.bin (LKGEO1 / NDGEO1 big-endian binary format built by dev/build-geodb.py)
// in pure Node.js so offline country & ASN owner lookups work identically without Lua/router!
export class GeoDb {
  constructor() {
    this.loaded = false;
    this.path = null;
    this.ccs = [];
    this.orgs = [];
    this.v4Start = null;
    this.v4Country = null;
    this.v4OrgStart = null;
    this.v4Org = null;
  }

  load(filePath) {
    if (!filePath || !fs.existsSync(filePath)) return false;
    const buf = fs.readFileSync(filePath);
    const magic = buf.subarray(0, 7).toString('ascii');
    if (magic !== 'LKGEO1\n' && magic !== 'NDGEO1\n') return false;

    let off = 7;
    const ncc = buf.readUInt16BE(off); off += 2;
    this.ccs = [];
    for (let i = 0; i < ncc; i++) {
      this.ccs.push(buf.subarray(off, off + 2).toString('ascii'));
      off += 2;
    }

    const norg = buf.readUInt16BE(off); off += 2;
    this.orgs = [];
    for (let i = 0; i < norg; i++) {
      const len = buf[off]; off += 1;
      this.orgs.push(buf.subarray(off, off + len).toString('utf8'));
      off += len;
    }

    const readV4Section = () => {
      const n = buf.readUInt32BE(off); off += 4;
      const starts = new Uint32Array(n);
      for (let i = 0; i < n; i++) {
        starts[i] = buf.readUInt32BE(off);
        off += 4;
      }
      const vals = buf.subarray(off, off + n);
      off += n;
      return { starts, vals };
    };

    const s1 = readV4Section();
    this.v4Start = s1.starts; this.v4Country = s1.vals;
    const s2 = readV4Section();
    this.v4OrgStart = s2.starts; this.v4Org = s2.vals;
    this.loaded = true;
    this.path = filePath;
    return true;
  }

  bsearchU32(starts, target) {
    let lo = 0;
    let hi = starts.length - 1;
    let best = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >>> 1;
      if (starts[mid] <= target) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  lookupIp4(ip) {
    if (!this.loaded) return { cc: null, org: null };
    const n = ipToInt(ip);
    if (n === null) return { cc: null, org: null };
    const ci = this.bsearchU32(this.v4Start, n);
    const oi = this.bsearchU32(this.v4OrgStart, n);
    const cc = ci >= 0 ? this.ccs[this.v4Country[ci]] : null;
    const org = oi >= 0 ? this.orgs[this.v4Org[oi]] : null;
    return { cc: cc && cc !== '--' ? cc : null, org: org || null };
  }
}
