// jiospidown history Worker (the `cf` CLI; wrangler.jsonc is the same for Wrangler): serves the router's daily summaries from Turso at <host>/lt/*.
// Your own values come from the environment, so nothing personal lives in the repo:
//   JIOSPIDOWN_HOST=dash.example.com            the hostname the dashboard is served on (behind Access)
//   JIOSPIDOWN_ZONE=example.com                 its zone
//   JIOSPIDOWN_ACCESS_TEAM=team.cloudflareaccess.com
//   JIOSPIDOWN_ACCESS_AUD=<the Access application's AUD tag>
//   JIOSPIDOWN_ROUTER=<router id>               optional: which router, when several share the database
// Secrets (TURSO_URL, TURSO_TOKEN) go in a .env file passed with --secrets-file.
import { bindings, defineConfig, triggers } from "cf/config";
import * as entrypoint from "./src/index.ts" with { type: "cf-worker" };

const need = (k: string) => { const v = process.env[k]; if (!v) throw new Error(`set ${k} (see cloudflare.config.ts)`); return v; };

export default defineConfig({
  worker: {
    name: "jiospidown-history",
    entrypoint,
    compatibilityDate: "2026-11-01",
    workersDev: false,
    triggers: [triggers.fetch({ pattern: `${need("JIOSPIDOWN_HOST")}/lt/*`, zone: need("JIOSPIDOWN_ZONE") })],
    env: {
      ACCESS_TEAM: bindings.text(need("JIOSPIDOWN_ACCESS_TEAM")),
      ACCESS_AUD: bindings.text(need("JIOSPIDOWN_ACCESS_AUD")),
      JIOSPIDOWN_ROUTER: bindings.text(process.env.JIOSPIDOWN_ROUTER || ""),
      TURSO_URL: bindings.secret(),
      TURSO_TOKEN: bindings.secret(),
    },
  },
});
