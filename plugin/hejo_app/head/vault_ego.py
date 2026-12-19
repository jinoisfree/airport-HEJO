"""직원 전용 Ego Lite 인스턴스에서 주문 원본을 읽고 결속된 버튼을 한 번 누르는 주문 제공자.

OrderProvider 규약(vault_order.py)을 구조적으로 따른다. 이 모듈은 비밀을 다루지 않고,
보호 입력(exclusive_fill) 능력도 선언하지 않는다.

- 브라우저 연결은 `ego-browser --ego-server-name=<전용 이름> nodejs`의 표준 입력 스크립트로만 한다.
  명령 인자에는 전용 서비스 이름 외의 값을 넣지 않는다. 주문·실행 키는 표준 입력으로만 간다.
- 매 동작(snapshot·target·submit·lookup) 직전에 작업 공간·인스턴스·창·탭·문서·탐색 세대·전체 URL·
  버튼을 다시 읽는다. submit은 같은 실행 안에서 다시 읽은 값이 직전 target()과 정확히 같을 때만
  버튼을 누른다.
- HTTPS 정확한 출처만 허용한다. 루프백 가상 페이지는 생성자의 loopback 시험 구성에 적은 정확한
  출처만 허용하고, 서명용 HTTPS 별칭으로 바꿔 대상 해시를 만든다.

페이지 계약(가상 결제 페이지가 따른다):
- 최상위 문서에 `<script type="application/json" id="hejo-order">`가 하나 있고 주문 조건
  {order_id, version, expires, payee, product, currency, amountMinor, instrumentRef, last4, lookup?}을 담는다.
- 결제 버튼은 `button[data-hejo-pay]` 하나다. 클릭 때 `data-hejo-attempt`에 실행 키가 붙는다.
- 결과는 `output[data-hejo-result][data-hejo-attempt=<키>]`의 글자(confirmed·changed·expired)로 보고한다.
- lookup이 있으면 같은 출처의 `<lookup>?key=<키>`가 {"result": …}를 돌려준다.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import unicodedata
import uuid
from dataclasses import dataclass
from types import MappingProxyType
from typing import Callable, Mapping
from urllib.parse import urlsplit

from ..vault_types import _https_origin
from .vault_payment import PaymentTarget

RESULTS = ("confirmed", "changed", "expired")
FIELD = "button[data-hejo-pay]"
_PREFIX = "HEJO-EGO "
_SERVER = re.compile(r"hejo-[A-Za-z0-9._-]{1,59}")
_CONTEXT = re.compile(r"[0-9A-Fa-f]{16,64}")
_LOOPBACK = re.compile(r"http://127\.0\.0\.1:([1-9][0-9]{0,4})")
_KEY = re.compile(r"[0-9a-f]{64}")
_LOOKUP = re.compile(r"/[A-Za-z0-9._~/-]{0,200}")
_ORDER_TEXT = ("order_id", "payee", "product", "currency", "instrumentRef")

# (argv, 표준 입력 스크립트, 제한 초) → (종료 코드, 표준 출력). 제한을 넘기면 TimeoutError.
Runner = Callable[[list, bytes, float], tuple]


class OriginRejected(ValueError):
    """허용하지 않은 출처. 요청을 만들지 않는다."""


@dataclass(frozen=True)
class EgoInstance:
    """직원 한 명에게 결속된 Ego 인스턴스와 작업 공간.

    server: 전용 서비스 이름(hejo- 접두사). 기본 서비스 탐색은 하지 않는다.
    context: 인스턴스 기동 때 관측한 브라우저 컨텍스트 ID. 브라우저가 재기동되면 바뀐다.
    space·name: 직원 작업 공간의 숫자 ID와 정확한 이름.
    cli: ego-browser 실행 파일 경로.
    """

    server: str
    context: str
    space: int
    name: str
    cli: str = "ego-browser"

    def __post_init__(self):
        if (not isinstance(self.server, str) or not _SERVER.fullmatch(self.server)
                or not isinstance(self.context, str) or not _CONTEXT.fullmatch(self.context)
                or type(self.space) is not int or not 0 < self.space < 2**53
                or not _text(self.name, 128) or not isinstance(self.cli, str) or not self.cli.strip()):
            raise ValueError("invalid Ego instance")


def _text(value, limit) -> bool:
    return (isinstance(value, str) and value.strip() != "" and len(value) <= limit and value.isprintable()
            and unicodedata.is_normalized("NFC", value))


def default_runner(argv: list, script: bytes, timeout: float) -> tuple:
    # 스크립트는 환경 변수를 읽지 않는다(공식 안내). 실행 파일에는 최소 환경만 넘긴다.
    env = {"PATH": "/usr/bin:/bin"}
    if os.environ.get("HOME"):
        env["HOME"] = os.environ["HOME"]
    try:
        # 설치본 0.6.5.39 CLI는 표준 출력이 터미널이 아니면 스크립트 출력을 표준 오류로 보낸다. 둘을 합쳐 읽는다.
        done = subprocess.run(argv, input=script, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              timeout=timeout, env=env, check=False)
    except subprocess.TimeoutExpired as exc:
        raise TimeoutError("ego round timed out") from exc
    except OSError as exc:
        raise TimeoutError("ego round unavailable") from exc
    return done.returncode, done.stdout.decode("utf-8", "replace")


class EgoOrderProvider:
    """OrderProvider 구현. 결과 불명은 TimeoutError로만 알린다."""

    capabilities: frozenset = frozenset()  # exclusive_fill을 선언하지 않는다.

    def __init__(self, profile: str, instance: EgoInstance, *, runner: Runner | None = None,
                 loopback: Mapping[str, str] | None = None, timeout: float = 30.0, wait: float = 10.0):
        if not _text(profile, 128) or not isinstance(instance, EgoInstance):
            raise ValueError("invalid provider")
        aliases = {}
        for origin, alias in dict(loopback or {}).items():
            # 시험 구성 전용: 정확한 루프백 출처 → 서명용 HTTPS 별칭.
            match = _LOOPBACK.fullmatch(origin) if isinstance(origin, str) else None
            if not match or int(match.group(1)) > 65535 or not _https_origin(alias):
                raise ValueError("invalid loopback fixture")
            aliases[origin] = alias
        if type(timeout) not in (int, float) or not 0 < timeout <= 600 or type(wait) not in (int, float) \
                or not 0 < wait < timeout:
            raise ValueError("invalid timing")
        self.profile = profile
        self.instance = instance
        self._runner = runner or default_runner
        self._loopback = MappingProxyType(aliases)
        self._timeout = float(timeout)
        self._wait = float(wait)
        self._view: dict | None = None  # 직전 target()·snapshot()이 관측한 원 값(메모리만)
        self._lookup: dict | None = None

    # ---- 브라우저 한 번 실행 ----

    def _round(self, request: dict) -> dict:
        request = dict(request, space=self.instance.space, name=self.instance.name,
                       context=self.instance.context, world="hejo-" + uuid.uuid4().hex)
        script = (ROUND_HEAD + "const R = " + json.dumps(request, ensure_ascii=True, separators=(",", ":"))
                  + ";\n" + ROUND_BODY).encode("utf-8")
        argv = [self.instance.cli, "--ego-server-name=" + self.instance.server, "nodejs"]
        code, out = self._runner(argv, script, self._timeout)
        lines = [line[len(_PREFIX):] for line in str(out).splitlines() if line.startswith(_PREFIX)]
        if len(lines) != 1:
            raise TimeoutError("no ego result")
        try:
            reply = json.loads(lines[0])
        except ValueError as exc:
            raise TimeoutError("malformed ego result") from exc
        if not isinstance(reply, dict) or type(reply.get("ok")) is not bool:
            raise TimeoutError("malformed ego result")
        if code != 0 and reply.get("ok"):
            raise TimeoutError("ego round failed")
        return reply

    def _observe(self) -> tuple[dict, dict | None]:
        reply = self._round({"op": "observe"})
        view = reply.get("view")
        if not reply["ok"] or not isinstance(view, dict):
            raise TimeoutError("ego observation failed")
        return view, reply.get("order")

    # ---- 관측값 → 서명 대상 ----

    def _origin(self, view: dict) -> tuple[str, str]:
        origin, url = view.get("origin"), view.get("url")
        if not isinstance(origin, str) or not isinstance(url, str) or "\\" in url or not url.startswith(origin + "/"):
            raise OriginRejected("origin")
        parts = urlsplit(url)
        if f"{parts.scheme}://{parts.netloc}" != origin or parts.username or parts.password or parts.fragment:
            raise OriginRejected("origin")
        if _https_origin(origin):
            return origin, url
        alias = self._loopback.get(origin)
        if alias is None:
            raise OriginRejected("origin")
        return alias, alias + url[len(origin):]

    def _target(self, view: dict) -> tuple[PaymentTarget, str]:
        keys = ("context", "space", "window", "label", "targetId", "loaderId", "navigation", "url", "origin", "button")
        if set(view) != set(keys):
            raise TimeoutError("unexpected ego view")
        if view["context"] != self.instance.context or view["space"] != self.instance.space:
            raise TimeoutError("ego instance changed")
        for name in ("window", "navigation", "button"):
            if type(view[name]) is not int or not 0 < view[name] < 2**53:
                raise TimeoutError("unexpected ego view")
        for name in ("label", "targetId", "loaderId"):
            if not _text(view[name], 128):
                raise TimeoutError("unexpected ego view")
        origin, url = self._origin(view)
        target = PaymentTarget(
            profile=self.profile,
            window=f"{self.instance.server}/{view['context']}/{view['space']}/{view['window']}",
            tab=f"{view['label']}/{view['targetId']}",
            document=view["loaderId"],
            navigation=view["navigation"],
            url=url,
            field=f"{FIELD}/{view['button']}",
        )
        target.digest(origin)  # 형식 오류는 여기서 ValueError
        return target, origin

    # ---- OrderProvider ----

    def target(self) -> PaymentTarget:
        self._view = None
        view, _ = self._observe()
        target, _ = self._target(view)
        self._view = view
        return target

    def snapshot(self) -> dict:
        self._view = None
        view, page = self._observe()
        target, origin = self._target(view)
        order = _order(page)
        self._view = view
        lookup = order.get("lookup")
        self._lookup ={"origin": view["origin"], "path": lookup} if lookup else None
        result = {k: order[k] for k in ("order_id", "version", "expires", "instrumentRef", "last4",
                                         "payee", "product", "currency", "amountMinor")}
        result.update(origin=origin, targetDigest=target.digest(origin))
        return result

    def submit(self, key: str, order: dict, deadline: int) -> str:
        if not isinstance(key, str) or not _KEY.fullmatch(key) or type(deadline) is not int:
            raise ValueError("invalid submission")
        expect = None
        view = self._view
        if view is not None and isinstance(order, dict):
            try:
                target, origin = self._target(view)
                page = _order({k: order.get(k) for k in _PAGE_KEYS})
                if order.get("origin") == origin and order.get("targetDigest") == target.digest(origin):
                    expect = {"view": view, "order": page}
            except (TimeoutError, ValueError, KeyError):
                expect = None
        if expect is None:
            self._discover_lookup()  # 같은 키의 이전 결과는 클릭 없이 돌려준다.
        reply = self._round({"op": "submit", "key": key, "deadline": deadline, "expect": expect,
                             "lookup": self._lookup, "wait": int(self._wait * 1000)})
        if not reply["ok"]:
            if reply.get("dispatched") is False:
                return "changed"  # 클릭 전 재검증 실패. 제출 0건.
            raise TimeoutError("ego submission outcome unknown")
        result = reply.get("result")
        if result not in RESULTS:
            raise TimeoutError("ego submission outcome unknown")
        return result

    def _discover_lookup(self) -> dict | None:
        """재시작 뒤처럼 조회 경로를 모를 때 현재 문서의 주문 계약에서 읽는다. 실패하면 None."""
        if self._lookup is None:
            try:
                view, page = self._observe()
                self._origin(view)
                path = _order(page).get("lookup")
            except (TimeoutError, ValueError):
                return None
            if path:
                self._lookup = {"origin": view["origin"], "path": path}
        return self._lookup

    def lookup(self, key: str) -> str:
        if not isinstance(key, str) or not _KEY.fullmatch(key):
            return "unknown"
        try:
            if self._discover_lookup() is None:
                return "unknown"
            reply = self._round({"op": "lookup", "key": key, "lookup": self._lookup})
        except (TimeoutError, ValueError):
            return "unknown"
        result = reply.get("result") if reply["ok"] else None
        return result if result in RESULTS else "unknown"


_PAGE_KEYS = ("order_id", "version", "expires", "payee", "product", "currency", "amountMinor",
              "instrumentRef", "last4")


def _order(page) -> dict:
    """페이지가 보고한 주문 조건을 검사한다. 표시할 수 없는 값이면 ValueError."""
    if not isinstance(page, dict):
        raise ValueError("order unavailable")
    if not set(_PAGE_KEYS) <= set(page) or not set(page) <= set(_PAGE_KEYS) | {"lookup"}:
        raise ValueError("order unavailable")
    for name in _ORDER_TEXT:
        if not _text(page[name], 200):
            raise ValueError("order unavailable")
    for name in ("version", "expires"):
        if type(page[name]) is not int or not 0 < page[name] < 2**53:
            raise ValueError("order unavailable")
    if (not isinstance(page["amountMinor"], str) or not re.fullmatch(r"[1-9][0-9]{0,17}", page["amountMinor"])
            or not isinstance(page["last4"], str) or not re.fullmatch(r"[0-9]{4}", page["last4"])):
        raise ValueError("order unavailable")
    lookup = page.get("lookup")
    if lookup is not None and (not isinstance(lookup, str) or not _LOOKUP.fullmatch(lookup) or "//" in lookup):
        raise ValueError("order unavailable")
    return {k: page[k] for k in _PAGE_KEYS + (("lookup",) if lookup else ())}


# Ego 내장 Node 실행 환경에서 도는 한 번의 실행. 전역 SDK(listTaskSpaces·useTaskSpace)와 CDP만 쓴다.
ROUND_HEAD = "// HEJO EgoOrderProvider round. Values arrive only through this stdin script.\n"
ROUND_BODY = r"""
const emit = value => console.log("HEJO-EGO " + JSON.stringify(value));
const fail = why => { throw Object.assign(Error(why), {hejo: why}); };
const RESULTS = ["confirmed", "changed", "expired"];
const READ = `function() {
  if (window !== top) return null;
  const nodes = document.querySelectorAll("script#hejo-order");
  if (nodes.length !== 1 || nodes[0].type !== "application/json") return null;
  try { return JSON.parse(nodes[0].textContent); } catch { return null; }
}`;
const CLICK = `function(arg) {
  const button = this;
  if (window !== top || location.href !== arg.url || !(button instanceof HTMLButtonElement) ||
      !button.isConnected || button.ownerDocument !== document || button.type !== "button" ||
      document.querySelectorAll("button[data-hejo-pay]").length !== 1 ||
      document.querySelector("button[data-hejo-pay]") !== button || button.matches(":disabled") ||
      button.closest("[hidden],[inert],[aria-disabled=true]") || button.hasAttribute("data-hejo-attempt")) return false;
  button.scrollIntoView({block: "center", inline: "center"});
  const rect = button.getBoundingClientRect();
  const style = getComputedStyle(button);
  if (!(rect.width > 0 && rect.height > 0) || style.visibility !== "visible" || style.opacity !== "1" ||
      document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) !== button) return false;
  button.setAttribute("data-hejo-attempt", arg.key);
  HTMLElement.prototype.click.call(button);
  return true;
}`;
let dispatched = false;

async function bind() {
  const rows = await listTaskSpaces();
  const mine = Array.isArray(rows) ? rows.filter(row => row && row.id === R.space) : [];
  if (mine.length !== 1 || mine[0].name !== R.name || mine[0].ownership !== "agent") fail("space");
  const task = await useTaskSpace(R.space);
  if (!task || task.spaceId !== R.space || task.name !== R.name) fail("space");
  const tabs = await task.tabs();
  const active = Array.isArray(tabs) ? tabs.filter(tab => tab && tab.active === true && tab.openedBy === "agent") : [];
  if (active.length !== 1) fail("tab");
  const {page, targetId, label} = active[0];
  if (typeof targetId !== "string" || !targetId || typeof label !== "string" || !label ||
      !page || page.targetId !== targetId) fail("tab");
  const {targetInfo} = await page.cdp("Target.getTargetInfo");
  if (!targetInfo || targetInfo.targetId !== targetId || targetInfo.type !== "page" ||
      targetInfo.browserContextId !== R.context) fail("instance");
  const {frameTree} = await page.cdp("Page.getFrameTree");
  const frame = frameTree && frameTree.frame;
  if (!frame || frame.id !== targetId || frame.parentId || frame.urlFragment ||
      typeof frame.loaderId !== "string" || !frame.loaderId) fail("document");
  return {task, page, targetId, label, frame};
}

async function observe(bound) {
  const {task, page, targetId, label, frame} = bound;
  const {windowId} = await task.cdp("Browser.getWindowForTarget", {targetId});
  const history = await page.cdp("Page.getNavigationHistory");
  const entry = history && Array.isArray(history.entries) ? history.entries[history.currentIndex] : null;
  if (!entry || entry.url !== frame.url || !Number.isSafeInteger(entry.id)) fail("navigation");
  const {root} = await page.cdp("DOM.getDocument", {depth: 0});
  const {nodeIds} = await page.cdp("DOM.querySelectorAll", {nodeId: root.nodeId, selector: "button[data-hejo-pay]"});
  if (!Array.isArray(nodeIds) || nodeIds.length !== 1) fail("field");
  const {node} = await page.cdp("DOM.describeNode", {nodeId: nodeIds[0]});
  const {executionContextId} = await page.cdp("Page.createIsolatedWorld", {frameId: targetId, worldName: R.world});
  if (!Number.isSafeInteger(executionContextId) || executionContextId <= 0) fail("world");
  const read = await page.cdp("Runtime.callFunctionOn", {executionContextId, functionDeclaration: READ, returnByValue: true});
  if (read.exceptionDetails) fail("order");
  const view = {context: R.context, space: R.space, window: windowId, label, targetId, loaderId: frame.loaderId,
    navigation: entry.id, url: frame.url, origin: frame.securityOrigin, button: node && node.backendNodeId};
  return {view, order: read.result ? read.result.value : null, executionContextId};
}

async function lookup(bound) {
  if (!R.lookup || bound.frame.securityOrigin !== R.lookup.origin) return "unknown";
  const reply = await bound.page.fetch(R.lookup.origin + R.lookup.path + "?key=" + R.key, {timeout: 5000});
  if (!reply || !reply.ok || typeof reply.url !== "string" || new URL(reply.url).origin !== R.lookup.origin) return "unknown";
  let value;
  try { value = JSON.parse(reply.body).result; } catch { return "unknown"; }
  return RESULTS.includes(value) ? value : "unknown";
}

function sameOrder(page, expected) {
  if (!page || typeof page !== "object") return false;
  return Object.keys(expected).every(key => page[key] === expected[key]);
}

async function submit(bound) {
  const prior = await lookup(bound);
  if (prior !== "unknown") return {ok: true, result: prior, clicks: 0};
  const E = R.expect;
  if (!E) return {ok: true, result: "changed", clicks: 0};
  const seen = await observe(bound);
  const view = seen.view;
  if (!Object.keys(E.view).every(key => view[key] === E.view[key]) || Object.keys(view).length !== Object.keys(E.view).length ||
      !sameOrder(seen.order, E.order)) return {ok: true, result: "changed", clicks: 0};
  if (Date.now() >= R.deadline * 1000 || Date.now() >= E.order.expires * 1000) return {ok: true, result: "expired", clicks: 0};
  const {object} = await bound.page.cdp("DOM.resolveNode", {backendNodeId: view.button, executionContextId: seen.executionContextId});
  if (!object || !object.objectId) return {ok: true, result: "changed", clicks: 0};
  const {frameTree} = await bound.page.cdp("Page.getFrameTree");
  if (!frameTree || frameTree.frame.loaderId !== view.loaderId || frameTree.frame.url !== view.url ||
      bound.page.targetId !== view.targetId) return {ok: true, result: "changed", clicks: 0};
  dispatched = true;
  const click = await bound.page.cdp("Runtime.callFunctionOn", {objectId: object.objectId, functionDeclaration: CLICK,
    arguments: [{value: {key: R.key, url: view.url}}], returnByValue: true});
  if (click.exceptionDetails || typeof click.result?.value !== "boolean") return {ok: false, dispatched: true};
  if (click.result.value !== true) return {ok: true, result: "changed", clicks: 0};
  const until = Date.now() + R.wait;
  while (Date.now() < until) {
    try {
      const {frameTree: tree} = await bound.page.cdp("Page.getFrameTree");
      if (tree && !tree.frame.parentId && tree.frame.securityOrigin === view.origin) {
        const text = await bound.page.evaluate(key => {
          const hits = [...document.querySelectorAll("output[data-hejo-result]")]
            .filter(node => node.getAttribute("data-hejo-attempt") === key);
          return hits.length === 1 ? hits[0].textContent : null;
        }, R.key);
        if (RESULTS.includes(text)) return {ok: true, result: text, clicks: 1};
      }
    } catch {}
    await new Promise(resolve => setTimeout(resolve, 200));
  }
  return {ok: false, dispatched: true};
}

try {
  const bound = await bind();
  if (R.op === "observe") {
    const seen = await observe(bound);
    emit({ok: true, view: seen.view, order: seen.order});
  } else if (R.op === "lookup") {
    emit({ok: true, result: await lookup(bound)});
  } else if (R.op === "submit") {
    emit(await submit(bound));
  } else {
    fail("op");
  }
} catch (error) {
  emit(dispatched ? {ok: false, dispatched: true} : {ok: false, dispatched: false, reason: String(error && error.hejo || "error")});
}
"""


CONFIG_ENV = "HEJO_VAULT_EGO_CONFIG"


def providers_from_config(path) -> Callable[[str], "EgoOrderProvider | None"] | None:
    """명시적으로 지정한 설정 파일에서 직원별 Ego 인스턴스를 읽는다.

    운영 기본값은 설정 없음이며, 그때는 결제 요청을 접수하지 않는다. 파일은 실행 사용자 소유의
    0600이어야 한다. 형식: {"profiles": {"<직원>": {"server", "context", "space", "name", "cli"?, "loopback"?}}}
    loopback은 시험 구성 전용이다. 잘못된 항목이 하나라도 있으면 전체를 쓰지 않는다.
    """
    try:
        info = os.stat(path)
        if not os.path.isfile(path) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            return None
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        entries = data["profiles"]
        if not isinstance(entries, dict) or not entries:
            return None
        built = {}
        for profile, entry in entries.items():
            if not isinstance(entry, dict) or not set(entry) <= {"server", "context", "space", "name", "cli", "loopback"}:
                return None
            instance = EgoInstance(entry["server"], entry["context"], entry["space"], entry["name"],
                                   entry.get("cli", "ego-browser"))
            loopback = entry.get("loopback")
            # 생성 시 출처·별칭 형식을 검사한다. 동작은 매번 새 객체로 한다.
            EgoOrderProvider(profile, instance, loopback=loopback)
            built[profile] = (instance, loopback)
    except (OSError, ValueError, KeyError, TypeError):
        return None

    def provider(profile):
        found = built.get(profile)
        return EgoOrderProvider(profile, found[0], loopback=found[1]) if found else None

    return provider
