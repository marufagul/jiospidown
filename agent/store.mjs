import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { atomicWriteJson, nowSec, readJsonSafe } from './util.mjs';

function makeEmptySeries() {
  return { d: [], u: [], w: [], c: [] };
}

export class Store {
  constructor(dataDir) {
    this.dir = dataDir;
    fs.mkdirSync(this.dir, { recursive: true });
    this.stateFile = path.join(this.dir, 'universal-state.json');
    this.data = this.load();
    this.dirty = false;
    this.sessionKey = crypto.randomBytes(16).toString('hex');
  }

  load() {
    const def = {
      v: 1,
      settings: {
        authMode: 'open', // 'open' (auto local dashboard) | 'password'
        username: 'admin',
        passwordHash: null,
        passwordSalt: null,
        per_device_domains: true,
        dotPreset: 'cloudflare',
        adblockOn: false,
        allowDomains: [],
        snmpCommunity: 'public',
        routerUsername: null,
        routerPassword: null,
        gatewayOverride: null,
      },
      names: {},       // mac -> name
      kinds: {},       // mac -> device kind (phone, laptop, stb, tv, ...)
      known: {},       // mac -> { mac, ip4, host, first_seen, last_seen, mdns, name, blocked }
      rooms: [],       // Wi-Fi room coverage measurements [{ n, r: { band: { sig, link, rt, dev, t } } }]
      events: [],      // [ts, mac|'router', kind, text]
      history: {
        h1: makeEmptySeries(),
        d1: makeEmptySeries(),
        w1: makeEmptySeries(),
        m1: makeEmptySeries(),
        totals: {
          h1: { rx_bytes: 0, tx_bytes: 0, wifi_bytes: 0, span_s: 0 },
          d1: { rx_bytes: 0, tx_bytes: 0, wifi_bytes: 0, span_s: 0 },
          w1: { rx_bytes: 0, tx_bytes: 0, wifi_bytes: 0, span_s: 0 },
          m1: { rx_bytes: 0, tx_bytes: 0, wifi_bytes: 0, span_s: 0 },
        },
      },
      days: {},        // 'YYYY-MM-DD' -> { p, pn, pl, i, ia, dev, geo, rx, tx }
      lastSampleAt: 0,
      todayDate: null,
      todayBaseRx: null,
      todayBaseTx: null,
    };
    const loaded = readJsonSafe(this.stateFile, null);
    if (!loaded || typeof loaded !== 'object') return def;
    return {
      ...def,
      ...loaded,
      settings: { ...def.settings, ...(loaded.settings || {}) },
      history: { ...def.history, ...(loaded.history || {}) },
    };
  }

  save(force = false) {
    if (!this.dirty && !force) return;
    this.dirty = false;
    atomicWriteJson(this.stateFile, this.data);
  }

  setPassword(username, password) {
    if (!password || password.length < 4) return false;
    const salt = crypto.randomBytes(16).toString('hex');
    const hash = crypto.scryptSync(password, salt, 32).toString('hex');
    this.data.settings.authMode = 'password';
    this.data.settings.username = username || 'admin';
    this.data.settings.passwordSalt = salt;
    this.data.settings.passwordHash = hash;
    this.dirty = true;
    this.save(true);
    return true;
  }

  verifyPassword(password, username) {
    const s = this.data.settings;
    if (s.authMode !== 'password' || !s.passwordHash || !s.passwordSalt) return true;
    if (username && s.username && username !== s.username) return false;
    const hash = crypto.scryptSync(String(password || ''), s.passwordSalt, 32).toString('hex');
    return crypto.timingSafeEqual(Buffer.from(hash, 'hex'), Buffer.from(s.passwordHash, 'hex'));
  }

  addEvent(who, kind, text) {
    const ts = nowSec();
    const list = this.data.events;
    list.push([ts, who, kind, text]);
    if (list.length > 400) list.splice(0, list.length - 400);
    this.dirty = true;
  }

  recordSample({ downMbps, upMbps, wifiMbps, onlineCount, wanRxBytes, wanTxBytes, pingMs, ispPingMs }) {
    const ts = nowSec();
    const dStr = new Date(ts * 1000).toISOString().slice(0, 10);
    if (this.data.todayDate !== dStr) {
      this.data.todayDate = dStr;
      this.data.todayBaseRx = wanRxBytes ?? null;
      this.data.todayBaseTx = wanTxBytes ?? null;
    } else {
      if (this.data.todayBaseRx === null && wanRxBytes != null) this.data.todayBaseRx = wanRxBytes;
      if (this.data.todayBaseTx === null && wanTxBytes != null) this.data.todayBaseTx = wanTxBytes;
    }

    const day = (this.data.days[dStr] ||= {
      p: Array(24).fill(0), pn: Array(24).fill(0), pl: Array(24).fill(0),
      i: Array(24).fill(0), ia: Array(24).fill(0),
      dev: {}, geo: { v: 2, c: {}, o: {}, ca: {}, dg: {}, sr: {}, ai: 0 }, rx: 0, tx: 0,
    });
    const hr = new Date(ts * 1000).getHours();
    if (pingMs != null) { day.p[hr] += pingMs; day.pn[hr] += 1; }
    if (ispPingMs != null) { day.i[hr] += ispPingMs; day.ia[hr] += 1; }

    if (ts - (this.data.lastSampleAt || 0) >= 60) {
      this.data.lastSampleAt = ts;
      const pushS = (s, maxLen, stepSec) => {
        s.d.push(Math.round((downMbps || 0) * 100) / 100);
        s.u.push(Math.round((upMbps || 0) * 100) / 100);
        s.w.push(Math.round((wifiMbps || 0) * 100) / 100);
        s.c.push(onlineCount || 0);
        if (s.d.length > maxLen) {
          s.d.shift(); s.u.shift(); s.w.shift(); s.c.shift();
        }
        return s.d.length * stepSec;
      };
      const h1 = this.data.history.h1;
      const span = pushS(h1, 60, 60);
      this.data.history.totals.h1 = {
        rx_bytes: Math.round(h1.d.reduce((a, b) => a + (b * 1e6 / 8) * 60, 0)),
        tx_bytes: Math.round(h1.u.reduce((a, b) => a + (b * 1e6 / 8) * 60, 0)),
        wifi_bytes: Math.round(h1.w.reduce((a, b) => a + (b * 1e6 / 8) * 60, 0)),
        span_s: span,
      };
      if (h1.d.length % 10 === 0) {
        const d1 = this.data.history.d1;
        const dspan = pushS(d1, 144, 600);
        this.data.history.totals.d1 = {
          rx_bytes: Math.round(d1.d.reduce((a, b) => a + (b * 1e6 / 8) * 600, 0)),
          tx_bytes: Math.round(d1.u.reduce((a, b) => a + (b * 1e6 / 8) * 600, 0)),
          wifi_bytes: Math.round(d1.w.reduce((a, b) => a + (b * 1e6 / 8) * 600, 0)),
          span_s: dspan,
        };
      }
      this.dirty = true;
    }
  }
}
