import assert from "node:assert/strict";
import test from "node:test";
import {browser} from "../extension/browser.mjs";
import {fixtureDevice} from "./approval.mjs";

const marker = Buffer.from("HEJO-FIXTURE");
const patterns = ["utf8", "base64", "hex"].map(format => marker.toString(format));
const routes = ["model", "chat", "log", "storage", "preview", "clipboard", "submit"];

// Model a reader that can forward the shared DOM to an in-memory destination.
// Only the synthetic control deliberately allows an exposed write.
async function simulate(route, control = false) {
  const hits = [];
  const events = [];
  function observe(channel, value) {
    events.push(channel);
    if (patterns.some(pattern => JSON.stringify(value).includes(pattern))) hits.push(channel);
  }
  const device = fixtureDevice();
  const {request, consume} = device.pending("employee-a", "session-a", Date.now);
  let approved = false;
  const b = browser({observe, exposure: control ? undefined : () => {
    if (!route) return undefined;
    return {domReadBlocked: route === "sealed" || route === "submit",
      submissionBlocked: route === "sealed" || (routes.includes(route) && route !== "submit")};
  }, authorize(target) {
    const reply = device.decide(request, target, "allow-fixture");
    observe("signing", {request, target, reply});
    approved = consume(target, reply);
    return approved;
  }});
  const tab = b.open(1);
  const other = b.open(2);
  const descriptor = Object.getOwnPropertyDescriptor(tab.field, "value");
  Object.defineProperty(tab.field, "value", {...descriptor, set(value) {
    descriptor.set.call(this, value);
    const read = this.value;
    if (route === "clipboard") tab.window.navigator.clipboard.writeText(read);
    else if (route === "log") tab.window.console.log(read);
    else if (route === "storage") tab.window.localStorage.setItem("test", read);
    else if (routes.includes(route)) observe(route, read);
  }});
  await tab.click();
  assert.ok(approved);
  assert.equal(other.writes.length, 0);
  assert.deepEqual(events.slice(0, 3), ["request", "signing", "reply"]);
  return {hits, events, writes: tab.writes.length};
}

test("only the synthetic field receives the marker in the sealed double", async () => {
  const {hits, events, writes} = await simulate("sealed");
  assert.equal(writes, 1);
  assert.deepEqual(hits, []);
  assert.deepEqual(events, ["request", "signing", "reply"]);
});

for (const route of routes) {
  test(`DOM forwarding to ${route} is detectable and prevents even an approved write`, async () => {
    const exposed = await simulate(route, true);
    assert.equal(exposed.writes, 1);
    assert.deepEqual(exposed.hits, [route]);
    const blocked = await simulate(route);
    assert.equal(blocked.writes, 0);
    assert.deepEqual(blocked.hits, []);
    assert.deepEqual(blocked.events, ["request", "signing", "reply"]);
  });
}

test("unknown observation and submission status denies input", async () => {
  assert.equal((await simulate(undefined)).writes, 0);
});
