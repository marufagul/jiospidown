import { fingerprintRouter, httpRequest, pollAsusAdapter, pollJioStockHttp, pollLuciAdapter, pollMikrotikRest } from './vendors.mjs';

export class RouterDetector {
  constructor() {
    this.baseUrl = null;
    this.info = {
      id: 'generic-gateway',
      brand: null,
      model: null,
      title: null,
      server: null,
      adapter: 'none',
    };
    this.lastTelemetry = null;
    this.lastProbeAt = 0;
  }

  async detect({ gatewayIp, upnp = null, snmp = null, gatewayVendor = null }) {
    if (!gatewayIp) return this.info;
    const now = Date.now();
    if (this.baseUrl && now - this.lastProbeAt < 30000) {
      this.info = fingerprintRouter({
        html: this._lastHtml || '',
        headers: this._lastHeaders || {},
        upnp,
        snmp,
        gatewayVendor,
      });
      return this.info;
    }

    this.lastProbeAt = now;
    let bestRes = null;
    for (const scheme of ['http', 'https']) {
      const url = `${scheme}://${gatewayIp}`;
      const r = await httpRequest(url, { timeoutMs: 2000 });
      if (r && r.status && r.status < 500) {
        bestRes = r;
        this.baseUrl = url;
        break;
      }
    }

    this._lastHtml = bestRes?.body || '';
    this._lastHeaders = bestRes?.headers || {};
    this.info = fingerprintRouter({
      html: this._lastHtml,
      headers: this._lastHeaders,
      upnp,
      snmp,
      gatewayVendor,
    });
    return this.info;
  }

  async pollTelemetry(creds) {
    if (!this.baseUrl) return null;
    if (this.info.adapter === 'luci') return await pollLuciAdapter(this.baseUrl, creds);
    if (this.info.adapter === 'mikrotik-rest') return await pollMikrotikRest(this.baseUrl, creds);
    if (this.info.adapter === 'asus') return await pollAsusAdapter(this.baseUrl, creds);
    if (this.info.adapter === 'jio-http') return await pollJioStockHttp(this.baseUrl);
    return null;
  }
}
