// Loopback synthetic provider only. No browser, no external network.
import assert from "node:assert/strict";
import {test} from "node:test";
import {startProvider} from "./provider.mjs";

const KEY = "a".repeat(64);
const OTHER = "b".repeat(64);

function order(fields = {}) {
  return {order_id: "order-1", version: 1, expires: Math.floor(Date.now() / 1000) + 600, payee: "merchant",
    product: "item", currency: "KRW", amountMinor: "1000", instrumentRef: "card", last4: "4242", ...fields};
}

async function submit(provider, key, body) {
  const reply = await fetch(provider.origin + "/hejo-payment-fixture/submit", {method: "POST",
    headers: {"content-type": "application/json"}, body: JSON.stringify({key, ...body})});
  return reply.status === 200 ? (await reply.json()).result : reply.status;
}

async function lookup(provider, key) {
  return (await (await fetch(provider.origin + "/hejo-payment-fixture/attempt?key=" + key)).json()).result;
}

test("page exposes the order contract and a single bound button", async () => {
  const provider = await startProvider(order({payee: "</script><b>"}));
  try {
    const reply = await fetch(provider.url);
    assert.match(reply.headers.get("content-security-policy"), /script-src 'self'/);
    const html = await reply.text();
    const data = /<script type="application\/json" id="hejo-order">(.*?)<\/script>/.exec(html)[1];
    assert.deepEqual(JSON.parse(data), {...provider.state.order, lookup: "/hejo-payment-fixture/attempt"});
    assert.equal(html.match(/data-hejo-pay/g).length, 1);
    assert.match(html, /<button type="button" id="pay" data-hejo-pay>Pay fixture<\/button>/);
    assert.equal((await fetch(provider.url + "?x=1")).status, 404);
  } finally {
    await provider.close();
  }
});

test("same key returns its original result and lookup reports it", async () => {
  const provider = await startProvider(order());
  try {
    assert.equal(await lookup(provider, KEY), "unknown");
    assert.equal(await submit(provider, KEY, order()), "confirmed");
    assert.equal(await submit(provider, KEY, order()), "confirmed");
    assert.equal(await lookup(provider, KEY), "confirmed");
    // Another attempt on the confirmed order never confirms twice.
    assert.equal(await submit(provider, OTHER, order()), "changed");
    assert.equal(await submit(provider, OTHER, order()), "changed");
    assert.deepEqual(provider.stats(), {submissions: 2, replays: 2, confirmations: 1, lookups: 2, rejected: 0});
  } finally {
    await provider.close();
  }
});

test("changed version, amount and expiry are rejected and remembered per key", async () => {
  let clock = Date.now();
  const provider = await startProvider(order(), {now: () => clock});
  try {
    const stale = {...provider.state.order};
    provider.change({amountMinor: "1001"});
    assert.equal(await submit(provider, KEY, stale), "changed");
    assert.equal(await submit(provider, OTHER, {...provider.state.order, version: "2"}), "changed");
    const fresh = {...provider.state.order};
    clock += 601000;
    const late = "c".repeat(64);
    assert.equal(await submit(provider, late, fresh), "expired");
    clock = Date.now();
    assert.equal(await submit(provider, late, fresh), "expired");
    assert.equal(await lookup(provider, KEY), "changed");
    assert.equal(provider.stats().confirmations, 0);
  } finally {
    await provider.close();
  }
});

test("malformed submissions are rejected without a result", async () => {
  const provider = await startProvider(order());
  try {
    assert.equal(await submit(provider, "nothex", order()), 400);
    assert.equal(await submit(provider, KEY, {...order(), extra: 1}), 400);
    assert.equal(await lookup(provider, KEY), "unknown");
    assert.equal(provider.stats().submissions, 0);
    assert.equal((await fetch(provider.origin + "/elsewhere")).status, 404);
  } finally {
    await provider.close();
  }
});
