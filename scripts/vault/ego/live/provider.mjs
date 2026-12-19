// Loopback synthetic checkout provider. No production site, account or real payment.
// Stores one result per attempt key: the same key always returns its original result.
import {createServer} from "node:http";
import {once} from "node:events";
import {fileURLToPath} from "node:url";

const RESULTS = ["confirmed", "changed", "expired"];
const ORDER_FIELDS = ["order_id", "version", "expires", "payee", "product", "currency", "amountMinor",
  "instrumentRef", "last4"];
const KEY = /^[0-9a-f]{64}$/;
const CSP = "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'self'; " +
  "frame-ancestors 'none'; form-action 'none'; base-uri 'none'";

// Click handler of the checkout fixture. The bound button carries the attempt key.
const PAGE_SCRIPT = `
const button = document.querySelector("button[data-hejo-pay]");
button.addEventListener("click", async () => {
  const key = button.getAttribute("data-hejo-attempt") || "";
  if (!/^[0-9a-f]{64}$/.test(key)) return;
  const order = JSON.parse(document.getElementById("hejo-order").textContent);
  const body = {key};
  for (const name of ${JSON.stringify(ORDER_FIELDS)}) body[name] = order[name];
  const reply = await fetch("/hejo-payment-fixture/submit", {method: "POST",
    headers: {"content-type": "application/json"}, body: JSON.stringify(body)});
  const {result} = await reply.json();
  const output = document.createElement("output");
  output.setAttribute("data-hejo-result", "");
  output.setAttribute("data-hejo-attempt", key);
  output.textContent = result;
  document.body.append(output);
});
`;

// Leaves a storage marker in the browser profile that opened this page.
const STORAGE_SCRIPT = `
const marker = new URLSearchParams(location.search).get("marker") || "";
if (/^[0-9a-f]{32}$/.test(marker)) {
  localStorage.setItem("hejo-isolation-marker", "hejo-isolation-" + marker);
  document.cookie = "hejo_isolation=hejo-isolation-" + marker + "; Max-Age=600; SameSite=Strict; Path=/";
  document.body.setAttribute("data-done", "1");
}
`;

function same(a, b) {
  return ORDER_FIELDS.every(name => a[name] === b[name] && typeof a[name] === typeof b[name]);
}

export async function startProvider(order, {now = () => Date.now()} = {}) {
  const state = {order: {...order}, results: new Map(), confirmed: new Set(),
    submissions: 0, replays: 0, confirmations: 0, lookups: 0, rejected: 0};

  function decide(body) {
    if (state.results.has(body.key)) {
      state.replays++;
      return state.results.get(body.key);
    }
    state.submissions++;
    let result;
    if (now() >= state.order.expires * 1000) result = "expired";
    else if (!same(body, state.order) || state.confirmed.has(body.order_id)) result = "changed";
    else {
      result = "confirmed";
      state.confirmed.add(body.order_id);
      state.confirmations++;
    }
    state.results.set(body.key, result);
    return result;
  }

  const server = createServer(async (req, res) => {
    const send = (status, type, body) => {
      res.writeHead(status, {"Content-Type": type, "Cache-Control": "no-store", "Content-Security-Policy": CSP,
        "X-Content-Type-Options": "nosniff"});
      res.end(body);
    };
    const url = new URL(req.url, "http://127.0.0.1");
    try {
      if (req.method === "GET" && url.pathname === "/hejo-payment-fixture" && !url.search) {
        const data = JSON.stringify({...state.order, lookup: "/hejo-payment-fixture/attempt"})
          .replace(/</g, "\\u003c");
        return send(200, "text/html; charset=utf-8", "<!doctype html><title>HEJO checkout fixture</title>" +
          `<script type="application/json" id="hejo-order">${data}</script>` +
          '<button type="button" id="pay" data-hejo-pay>Pay fixture</button>' +
          '<script src="/hejo-payment-fixture.js"></script>');
      }
      if (req.method === "GET" && url.pathname === "/hejo-payment-fixture.js")
        return send(200, "text/javascript", PAGE_SCRIPT);
      if (req.method === "GET" && url.pathname === "/hejo-storage-fixture")
        return send(200, "text/html; charset=utf-8",
          '<!doctype html><title>HEJO storage fixture</title><body><script src="/hejo-storage-fixture.js"></script>');
      if (req.method === "GET" && url.pathname === "/hejo-storage-fixture.js")
        return send(200, "text/javascript", STORAGE_SCRIPT);
      if (req.method === "GET" && url.pathname === "/hejo-payment-fixture/attempt") {
        state.lookups++;
        const key = url.searchParams.get("key") || "";
        const result = KEY.test(key) && state.results.has(key) ? state.results.get(key) : "unknown";
        return send(200, "application/json", JSON.stringify({result}));
      }
      if (req.method === "POST" && url.pathname === "/hejo-payment-fixture/submit") {
        let raw = "";
        for await (const chunk of req) {
          raw += chunk;
          if (raw.length > 4096) throw Error("too large");
        }
        const body = JSON.parse(raw);
        if (!body || typeof body !== "object" || !KEY.test(body.key ?? "") ||
            Object.keys(body).sort().join() !== ["key", ...ORDER_FIELDS].sort().join()) throw Error("invalid");
        return send(200, "application/json", JSON.stringify({result: decide(body)}));
      }
      return send(404, "text/plain", "");
    } catch {
      state.rejected++;
      return send(400, "text/plain", "");
    }
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const origin = "http://127.0.0.1:" + server.address().port;
  return {
    origin,
    url: origin + "/hejo-payment-fixture",
    storage: origin + "/hejo-storage-fixture",
    state,
    stats: () => ({submissions: state.submissions, replays: state.replays, confirmations: state.confirmations,
      lookups: state.lookups, rejected: state.rejected}),
    change(fields) { state.order = {...state.order, ...fields, version: state.order.version + 1}; },
    async close() {
      server.close();
      server.closeAllConnections();
      await once(server, "close").catch(() => {});
    },
  };
}

export {RESULTS};

// `node provider.mjs` serves one synthetic order and prints only its loopback origin.
// The live runner reads counters from stdin commands: "stats" prints JSON, EOF closes.
// "order <json>" (test setup only) replaces listed order fields for the next document request and bumps the version.
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const expires = Math.floor(Date.now() / 1000) + 600;
  const provider = await startProvider({order_id: "fixture-order-1", version: 1, expires, payee: "fixture merchant",
    product: "fixture item", currency: "KRW", amountMinor: "1000", instrumentRef: "fixture-card", last4: "4242"});
  console.log("origin " + provider.origin);
  process.stdin.setEncoding("utf8");
  let buffered = "";
  for await (const chunk of process.stdin) {
    buffered += chunk;
    let index;
    while ((index = buffered.indexOf("\n")) >= 0) {
      const line = buffered.slice(0, index);
      buffered = buffered.slice(index + 1);
      if (line === "stats") console.log("stats " + JSON.stringify(provider.stats()));
      else if (line.startsWith("order ")) {
        let fields = null;
        try { fields = JSON.parse(line.slice(6)); } catch {}
        const known = fields && typeof fields === "object" && !Array.isArray(fields) &&
          Object.keys(fields).every(name => ORDER_FIELDS.includes(name) && name !== "version" &&
            typeof fields[name] === typeof provider.state.order[name]);
        if (known) provider.change(fields);
        console.log("order " + JSON.stringify({ok: Boolean(known), version: provider.state.order.version}));
      }
    }
  }
  await provider.close();
}
