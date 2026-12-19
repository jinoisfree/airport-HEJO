"""EgoOrderProvider 격리 시험(증거 2).

실제 Ego·운영 서비스에 연결하지 않는다. 대역 실행기는 제품이 만든 표준 입력 스크립트를 그대로
Node에서 실행하고, 전역 SDK(listTaskSpaces·useTaskSpace·page.cdp 등)만 가상 브라우저로 바꾼다.
그래서 클릭 여부를 판정하는 제품 스크립트 자체가 시험된다.
"""

import json
import shutil
import subprocess
import time

import pytest

from hejo_app.head.vault_ego import EgoInstance, EgoOrderProvider, OriginRejected, default_runner

NODE = shutil.which("node")
needs_node = pytest.mark.skipif(NODE is None, reason="requires node")

KEY = "a" * 64
OTHER = "b" * 64
ORIGIN = "https://shop.example.com"
URL = ORIGIN + "/checkout/7"
INSTANCE = EgoInstance(server="hejo-pay-1", context="65B35D8544706A6F5D1EAA440CD33DCB", space=7, name="hejo staff pay")

FAKE_SDK = r"""
const fakePage = tab => ({
  targetId: tab.targetId,
  async cdp(method, params = {}) {
    if (W.cdpDown) throw Error("cdp down");
    W.calls.push(method);
    if (method === "Target.getTargetInfo")
      return {targetInfo: {targetId: tab.targetId, type: "page", browserContextId: W.context}};
    if (method === "Page.getFrameTree") return {frameTree: {frame: {...W.frame}}};
    if (method === "Page.getNavigationHistory") return {currentIndex: 0, entries: [{id: W.nav, url: W.frame.url}]};
    if (method === "DOM.getDocument") return {root: {nodeId: 1}};
    if (method === "DOM.querySelectorAll") return {nodeIds: W.buttons.map((_, i) => i + 10)};
    if (method === "DOM.describeNode") return {node: {backendNodeId: W.buttons[params.nodeId - 10]}};
    if (method === "Page.createIsolatedWorld") return {executionContextId: 5};
    if (method === "DOM.resolveNode") {
      if (W.flip) { Object.assign(W.frame, W.flip); W.flip = null; }
      return {object: {objectId: "button"}};
    }
    if (method === "Runtime.callFunctionOn") {
      if (params.functionDeclaration.includes("hejo-order")) return {result: {value: W.order}};
      if (params.functionDeclaration.includes("data-hejo-attempt")) {
        if (!W.ready) return {result: {value: false}};
        W.clicks++;
        const key = params.arguments[0].value.key;
        if (W.report !== "silent") {
          let state = W.results[key];
          if (!state) {
            if (Date.now() >= W.server.expires * 1000) state = "expired";
            else if (W.server.version !== W.order.version || W.server.amountMinor !== W.order.amountMinor ||
                     W.confirmed.includes(W.order.order_id)) state = "changed";
            else { state = "confirmed"; W.confirmed.push(W.order.order_id); }
            W.results[key] = state;
          }
          W.shown[key] = state;
        }
        return {result: {value: true}};
      }
    }
    throw Error("unexpected " + method);
  },
  async evaluate(fn, key) { return W.report === "silent" ? null : (W.shown[key] ?? null); },
  async fetch(url) {
    if (W.lookupDown) throw Error("lookup down");
    W.lookups++;
    const key = new URL(url).searchParams.get("key");
    return {ok: true, status: 200, url, body: JSON.stringify({result: W.results[key] ?? "unknown"})};
  },
});
const listTaskSpaces = async () => W.spaces;
const useTaskSpace = async id => {
  const row = W.spaces.find(space => space.id === id);
  return {spaceId: id, name: row && row.name,
    tabs: async () => W.tabs.map(tab => ({...tab, page: fakePage(tab)})),
    cdp: async (method, params) => {
      if (method !== "Browser.getWindowForTarget") throw Error("unexpected");
      return {windowId: W.window};
    }};
};
"""


def world(**changes):
    order = dict(order_id="order-7", version=3, expires=int(time.time()) + 300, payee="merchant", product="item",
                 currency="KRW", amountMinor="49000", instrumentRef="card-1", last4="1234",
                 lookup="/hejo-payment-fixture/attempt")
    base = dict(
        spaces=[dict(id=7, name="hejo staff pay", ownership="agent"), dict(id=8, name="other", ownership="user")],
        tabs=[dict(label="p1", targetId="T1", active=True, openedBy="agent"),
              dict(label="p2", targetId="T2", active=False, openedBy="agent")],
        context=INSTANCE.context, window=3,
        frame=dict(id="T1", loaderId="L1", url=URL, securityOrigin=ORIGIN),
        nav=11, buttons=[41], order=order, ready=True, report="confirm", flip=None,
        server=dict(version=3, amountMinor="49000", expires=order["expires"]),
        results={}, shown={}, confirmed=[], clicks=0, lookups=0, calls=[], cdpDown=False, lookupDown=False,
    )
    base.update(changes)
    return base


class FakeEgo:
    """제품 스크립트를 Node에서 그대로 실행하는 대역 실행기."""

    def __init__(self, state):
        self.state = state
        self.argv = []
        self.scripts = []

    def __call__(self, argv, script, timeout):
        self.argv.append(list(argv))
        self.scripts.append(script)
        source = ("const W = " + json.dumps(self.state) + ";\n" + FAKE_SDK + script.decode()
                  + "\nconsole.log('FAKE-STATE ' + JSON.stringify(W));\n")
        done = subprocess.run([NODE, "--input-type=module"], input=source.encode(), capture_output=True,
                              timeout=timeout, env={"PATH": "/usr/bin:/bin"}, check=False)
        out = done.stdout.decode()
        lines = []
        for line in out.splitlines():
            if line.startswith("FAKE-STATE "):
                self.state.clear()
                self.state.update(json.loads(line[len("FAKE-STATE "):]))
            else:
                lines.append(line)
        assert done.returncode == 0, done.stderr.decode()
        return 0, "\n".join(lines)


def provider(state=None, **kwargs):
    fake = FakeEgo(state or world())
    kwargs.setdefault("wait", 0.6)
    return EgoOrderProvider("staff", INSTANCE, runner=fake, **kwargs), fake


def prepared(**kwargs):
    p, fake = provider(**kwargs)
    order = p.snapshot()
    target = p.target()
    assert order["targetDigest"] == target.digest(order["origin"])
    return p, fake, order


def deadline():
    return int(time.time()) + 60


@needs_node
def test_normal_submit_clicks_once_and_confirms():
    p, fake, order = prepared()
    assert set(order) == {"order_id", "version", "expires", "origin", "instrumentRef", "last4", "targetDigest",
                          "payee", "product", "currency", "amountMinor"}
    assert order["origin"] == ORIGIN and order["amountMinor"] == "49000" and order["version"] == 3
    target = p.target()
    assert (target.profile, target.url, target.document, target.navigation) == ("staff", URL, "L1", 11)
    assert target.window == "hejo-pay-1/" + INSTANCE.context + "/7/3"
    assert target.tab == "p1/T1" and target.field == "button[data-hejo-pay]/41"
    assert p.submit(KEY, order, deadline()) == "confirmed"
    assert fake.state["clicks"] == 1 and fake.state["results"] == {KEY: "confirmed"}


@needs_node
def test_same_key_resubmission_returns_original_without_click():
    p, fake, order = prepared()
    assert p.submit(KEY, order, deadline()) == "confirmed"
    assert p.submit(KEY, order, deadline()) == "confirmed"
    assert fake.state["clicks"] == 1
    # 새 제공자(재시작)도 같은 키는 조회 결과만 돌려준다.
    again = EgoOrderProvider("staff", INSTANCE, runner=fake, wait=0.6)
    assert again.submit(KEY, order, deadline()) == "confirmed"
    assert fake.state["clicks"] == 1


@needs_node
def test_lookup():
    p, fake, order = prepared()
    assert p.lookup(KEY) == "unknown"
    assert p.submit(KEY, order, deadline()) == "confirmed"
    assert p.lookup(KEY) == "confirmed"
    assert p.lookup(OTHER) == "unknown"
    restarted = EgoOrderProvider("staff", INSTANCE, runner=fake)
    assert restarted.lookup(KEY) == "confirmed"
    fake.state["lookupDown"] = True
    assert EgoOrderProvider("staff", INSTANCE, runner=fake).lookup(KEY) == "unknown"
    assert p.lookup("not-a-key") == "unknown"
    assert fake.state["clicks"] == 1


CHANGES = {
    "tab": lambda s: s["tabs"].__setitem__(0, dict(s["tabs"][0], active=False)) or
    s["tabs"].__setitem__(1, dict(s["tabs"][1], active=True)),
    "tab-id": lambda s: s["tabs"].__setitem__(0, dict(s["tabs"][0], targetId="T9")),
    "document": lambda s: s["frame"].update(loaderId="L2"),
    "navigation": lambda s: s.update(nav=12),
    "url": lambda s: s["frame"].update(url=ORIGIN + "/checkout/8"),
    "button": lambda s: s.update(buttons=[42]),
    "two-buttons": lambda s: s.update(buttons=[41, 42]),
    "origin": lambda s: s["frame"].update(url="https://evil.example.com/checkout/7",
                                          securityOrigin="https://evil.example.com"),
    "window": lambda s: s.update(window=4),
    "instance": lambda s: s.update(context="75B35D8544706A6F5D1EAA440CD33DCB"),
    "space": lambda s: s["spaces"].__setitem__(0, dict(s["spaces"][0], ownership="user")),
    "amount": lambda s: s["order"].update(amountMinor="49001"),
    "version": lambda s: s["order"].update(version=4),
    "payee": lambda s: s["order"].update(payee="someone else"),
    "not-ready": lambda s: s.update(ready=False),
}


@needs_node
@pytest.mark.parametrize("change", sorted(CHANGES))
def test_target_or_order_change_never_clicks(change):
    p, fake, order = prepared()
    CHANGES[change](fake.state)
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 0 and fake.state["results"] == {}


@needs_node
@pytest.mark.parametrize("change", ["document", "url", "amount", "button", "origin"])
def test_reread_target_before_submit_blocks_change(change):
    # 실행기가 submit 직전 target()·snapshot()을 다시 읽어 캐시가 새 대상으로 바뀐 경우.
    p, fake, order = prepared()
    CHANGES[change](fake.state)
    try:
        p.snapshot()
    except ValueError:
        pass  # 다른 출처는 snapshot에서 거부된다.
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 0


@needs_node
def test_document_replaced_right_before_click():
    p, fake, order = prepared()
    fake.state["flip"] = {"loaderId": "L2"}
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 0


@needs_node
def test_expired_deadline_and_order():
    p, fake, order = prepared()
    assert p.submit(KEY, order, int(time.time()) - 1) == "expired"
    late = world()
    late["order"]["expires"] = late["server"]["expires"] = int(time.time()) - 1
    q, other = provider(late)
    stale = q.snapshot()
    q.target()
    assert q.submit(KEY, stale, deadline()) == "expired"
    assert fake.state["clicks"] == other.state["clicks"] == 0


@needs_node
def test_server_reports_changed_after_click():
    p, fake, order = prepared()
    fake.state["server"]["amountMinor"] = "50000"  # 페이지는 그대로, 제공자 원본만 바뀜
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 1


@needs_node
def test_no_report_after_click_is_timeout():
    p, fake, order = prepared(state=world(report="silent"))
    with pytest.raises(TimeoutError):
        p.submit(KEY, order, deadline())
    assert fake.state["clicks"] == 1


@needs_node
def test_without_prior_target_never_clicks():
    p, fake = provider()
    order = dict(order_id="order-7", version=3, expires=int(time.time()) + 300, origin=ORIGIN,
                 instrumentRef="card-1", last4="1234", targetDigest="0" * 64, payee="merchant",
                 product="item", currency="KRW", amountMinor="49000")
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 0


@needs_node
def test_forged_digest_never_clicks():
    p, fake, order = prepared()
    assert p.submit(KEY, dict(order, targetDigest="f" * 64), deadline()) == "changed"
    assert p.submit(KEY, dict(order, origin="https://other.example.com"), deadline()) == "changed"
    assert fake.state["clicks"] == 0


@needs_node
@pytest.mark.parametrize("origin", ["http://shop.example.com", "http://127.0.0.1:8080", "http://localhost:8080",
                                    "https://127.0.0.1:8443"])
def test_non_https_or_unconfigured_loopback_rejected(origin):
    p, fake = provider(world(frame=dict(id="T1", loaderId="L1", url=origin + "/hejo-payment-fixture",
                                        securityOrigin=origin)))
    with pytest.raises(OriginRejected):
        p.snapshot()
    with pytest.raises(OriginRejected):
        p.target()
    order = dict(order_id="order-7", version=3, expires=int(time.time()) + 300, origin="https://example.com",
                 instrumentRef="card-1", last4="1234", targetDigest="0" * 64, payee="merchant",
                 product="item", currency="KRW", amountMinor="49000")
    assert p.submit(KEY, order, deadline()) == "changed"
    assert fake.state["clicks"] == 0


@needs_node
def test_loopback_fixture_only_with_explicit_config():
    loop = "http://127.0.0.1:8080"
    state = world(frame=dict(id="T1", loaderId="L1", url=loop + "/hejo-payment-fixture", securityOrigin=loop))
    p, fake = provider(state, loopback={loop: "https://example.com"})
    order = p.snapshot()
    target = p.target()
    assert order["origin"] == "https://example.com" and target.url == "https://example.com/hejo-payment-fixture"
    assert p.submit(KEY, order, deadline()) == "confirmed"
    assert fake.state["clicks"] == 1
    other_port = world(frame=dict(id="T1", loaderId="L1", url="http://127.0.0.1:8081/hejo-payment-fixture",
                                  securityOrigin="http://127.0.0.1:8081"))
    q, _ = provider(other_port, loopback={loop: "https://example.com"})
    with pytest.raises(OriginRejected):
        q.snapshot()


@pytest.mark.parametrize("loopback", [{"http://localhost:8080": "https://example.com"},
                                      {"http://127.0.0.1:8080": "http://example.com"},
                                      {"http://shop.example.com:8080": "https://example.com"},
                                      {"http://127.0.0.1:0": "https://example.com"}])
def test_loopback_config_is_exact(loopback):
    with pytest.raises(ValueError):
        EgoOrderProvider("staff", INSTANCE, runner=lambda *a: (0, ""), loopback=loopback)


@needs_node
@pytest.mark.parametrize("change", [dict(amountMinor="0"), dict(last4="12a4"), dict(version=0),
                                    dict(payee=""), dict(lookup="//evil.example.com/x"), dict(extra="x")])
def test_unreadable_order_is_not_offered(change):
    state = world()
    state["order"].update(change)
    p, _ = provider(state)
    with pytest.raises(ValueError):
        p.snapshot()


@needs_node
def test_unreadable_browser_is_timeout():
    p, fake = provider(world(cdpDown=True))
    with pytest.raises(TimeoutError):
        p.snapshot()
    with pytest.raises(TimeoutError):
        p.target()


def test_no_response_is_timeout_and_garbage_is_timeout():
    def slow(argv, script, timeout):
        raise TimeoutError

    p = EgoOrderProvider("staff", INSTANCE, runner=slow)
    with pytest.raises(TimeoutError):
        p.snapshot()
    with pytest.raises(TimeoutError):
        p.submit(KEY, {}, deadline())
    assert p.lookup(KEY) == "unknown"
    for out in ("", "HEJO-EGO {", "HEJO-EGO []", 'HEJO-EGO {"ok":true}\nHEJO-EGO {"ok":true}',
                'HEJO-EGO {"ok":false,"dispatched":true}', 'HEJO-EGO {"ok":true,"result":"maybe"}'):
        q = EgoOrderProvider("staff", INSTANCE, runner=lambda argv, script, timeout, out=out: (0, out))
        with pytest.raises(TimeoutError):
            q.submit(KEY, {}, deadline())


def test_default_runner_maps_process_timeout(tmp_path):
    with pytest.raises(TimeoutError):
        default_runner(["/bin/sleep", "5"], b"", 0.2)
    with pytest.raises(TimeoutError):
        default_runner([str(tmp_path / "missing")], b"", 1)


@needs_node
def test_arguments_carry_only_dedicated_service_name():
    p, fake, order = prepared()
    p.submit(KEY, order, deadline())
    p.lookup(KEY)
    assert fake.argv and all(argv == ["ego-browser", "--ego-server-name=hejo-pay-1", "nodejs"] for argv in fake.argv)
    joined = " ".join(" ".join(argv) for argv in fake.argv)
    for value in (KEY, "49000", "merchant", "order-7", "staff", URL):
        assert value not in joined
    assert any(KEY.encode() in script for script in fake.scripts)


@pytest.mark.parametrize("server", ["", "default", "app-server", "hejo-", "hejo-" + "x" * 60, "hejo-a b"])
def test_dedicated_service_name_required(server):
    with pytest.raises(ValueError):
        EgoInstance(server=server, context=INSTANCE.context, space=7, name="x")


def test_exclusive_fill_not_declared():
    p = EgoOrderProvider("staff", INSTANCE, runner=lambda *a: (0, ""))
    assert "exclusive_fill" not in p.capabilities
    assert not hasattr(p, "fill")


def test_providers_from_config_requires_private_valid_file(tmp_path):
    import json as _json
    import os as _os
    from hejo_app.head.vault_ego import EgoOrderProvider as _Provider, providers_from_config

    path = tmp_path / "ego.json"
    entry = {"server": "hejo-test", "context": "a" * 32, "space": 1, "name": "staff space",
             "loopback": {"http://127.0.0.1:8443": "https://shop.example.com"}}
    path.write_text(_json.dumps({"profiles": {"staff": entry}}))
    _os.chmod(path, 0o644)
    assert providers_from_config(path) is None  # 다른 사용자가 읽을 수 있는 파일은 쓰지 않는다
    _os.chmod(path, 0o600)
    factory = providers_from_config(path)
    assert isinstance(factory("staff"), _Provider) and factory("other") is None
    for bad in ({"server": "default"}, {"loopback": {"http://example.com:1": "https://x.example.com"}}, {"extra": 1}):
        path.write_text(_json.dumps({"profiles": {"staff": dict(entry, **bad)}}))
        assert providers_from_config(path) is None
    assert providers_from_config(tmp_path / "missing.json") is None
