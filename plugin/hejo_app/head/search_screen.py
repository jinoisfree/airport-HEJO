"""확인된 공개 검색 URL 한 곳의 결과 목록만 읽는다. 불확실하면 사진을 생략한다."""

from __future__ import annotations

import hashlib
import json
import re
from urllib.parse import parse_qsl, urlsplit

from . import browser_cdp as cdp

# 주소와 DOM의 목록·항목을 짝지어 확인한다. 일반적인 main, body로 넓히지 않는다.
_SEARCH = {
    ("search.shopping.naver.com", "/search/all"): (
        "query", '[class*="basicList_list_basis"], [class*="product_list__"]',
        '[class*="product_item__"], [class*="basicList_item__"]'),
    ("search.naver.com", "/search.naver"): (
        "query", "#main_pack", ".api_subject_bx, .total_wrap, .fds-web-list-doc"),
    ("www.google.com", "/search"): ("q", "#rso", "h3"),
}
_SENSITIVE = re.compile(
    r"로그인|인증|비밀|계좌|계정|주문|결제|배송지|카드번호|주민번호|전화번호|연락처|이메일|토큰|"
    r"login|signin|account|passw|payment|checkout|auth|token|secret|apikey|otp|captcha|verify|session|"
    r"credential|creditcard|address|email|phone|securitycode|pin번호|주소|여권|송금|비번|주민등록|"
    r"\d{7}|[a-z0-9]{24}", re.I)


def _selectors(url: str) -> tuple[str, str] | None:
    if len(url) > 2048 or not url.startswith("https://") or re.search(r"[\x00-\x20\\#\x7f]", url):
        return None
    parts = urlsplit(url)
    rule = _SEARCH.get((parts.netloc, parts.path))
    if not rule:
        return None
    key, container, item = rule
    pairs = parse_qsl(parts.query, strict_parsing=True, errors="strict", max_num_fields=8)
    params = dict(pairs)
    if len(params) != len(pairs) or key not in params:
        return None
    for name, value in pairs:
        if name != key and name not in {"where", "sort", "page", "pagingIndex", "pagingSize", "hl", "start"}:
            return None
        if not re.fullmatch(r"[a-zA-Z0-9가-힣 _.-]{1,100}", value) or not re.search(r"[a-zA-Z0-9가-힣]", value):
            return None
        if _SENSITIVE.search(re.sub(r"[ _.-]", "", value)):
            return None
    return container, item


async def _target(endpoint, digest):
    targets = await cdp._get_json(*endpoint, "/json/list")
    if not isinstance(targets, list):
        return None
    matches = [t for t in targets if t.get("type") == "page"
               and hashlib.sha256(t["url"].encode()).hexdigest() == digest]
    if len(matches) != 1:
        return None
    target = matches[0]
    ws = target.get("webSocketDebuggerUrl")
    if not target.get("id") or not cdp._ws_ok(ws, *endpoint):
        return None
    return target["id"], target["url"], ws


# 페이지 스크립트와 분리된 실행 환경에서 확인한다. 텍스트·입력값은 가져오지 않는다.
# 촬영 중 잠깐 나타났다가 사라진 팝업이나 결과 교체도 거절한다.
_INSPECT = r"""(function (container, item, after) {
  if (after) {
    const guard = globalThis.guard;
    if (!guard || guard.changed || guard.observer.takeRecords().length) return null;
    guard.observer.disconnect();
  }
  const vp = window.visualViewport;
  if (!vp || vp.scale !== 1 || vp.offsetTop || vp.offsetLeft || document.readyState !== 'complete'
      || document.visibilityState !== 'visible' || document.fullscreenElement) return null;
  const visible = el => el.checkVisibility({opacityProperty: true, visibilityProperty: true});
  const roots = [...document.querySelectorAll(container)].filter(visible);
  if (roots.length !== 1) return null;
  const root = roots[0], rect = root.getBoundingClientRect();
  const left = Math.ceil(Math.max(rect.left, 0)), top = Math.ceil(Math.max(rect.top, 0));
  const right = Math.floor(Math.min(rect.right, vp.width)), bottom = Math.floor(Math.min(rect.bottom, vp.height));
  if (right-left < 160 || bottom-top < 96 || right-left > 4096 || bottom-top > 4096) return null;
  const overlaps = r => r.right > left && r.left < right && r.top < bottom && r.bottom > top;
  const danger = /비밀번호|인증|보안문자|로그인|계정|주문|결제|배송지|카드번호|계좌번호|비번|회원정보|주민등록|password|sign\s*in|log\s*in|checkout|payment|captcha|verification|account|one.time.code|[\w.+-]+@[\w.-]+|0\d{1,2}[- .]?\d{3,4}[- .]?\d{4}|\d{4}([ -]?\d{4}){3}|\d{6}-\d{7}/i;
  if (danger.test(document.title) || danger.test(root.innerText) ||
      root.closest('header,nav,[role=banner],[class*="account" i],[id*="account" i]')) return null;
  for (const el of document.querySelectorAll('*')) {
    if (!visible(el)) continue;
    const r = el.getBoundingClientRect();
    if (el.matches('dialog,[role="dialog"],[role="alertdialog"],[aria-modal="true"],:popover-open,' +
                   'input[type=password],input[type=email],input[type=tel],[autocomplete*="cc-" i],' +
                   '[autocomplete*="one-time-code" i],[autocomplete*="password" i],[autocomplete="username" i]'))
      return null;
    if (el.matches('input,textarea')) {
      const label = [el.name, el.id, el.placeholder, el.getAttribute('aria-label')].join(' ');
      if (danger.test(label) || /otp|cvv|cvc|passcode|credit.card|pin.code|주민번호|일회용|전화번호/i.test(label))
        return null;
    }
    if (!overlaps(r) || root === el || el.contains(root)) continue;
    if (!root.contains(el) || el.shadowRoot || el.isContentEditable ||
        el.matches('input,select,textarea,iframe,object,embed,video,canvas,header,nav,[role=banner],' +
                   '[class*="account" i],[class*="profile" i],[id*="account" i],[id*="profile" i]') ||
        ['fixed','sticky'].includes(getComputedStyle(el).position)) return null;
  }
  const results = new Set();
  for (const el of root.querySelectorAll(item)) {
    const link = el.closest('a[href]') || el.querySelector('a[href]');
    if (!link || !link.href.startsWith('https://') || !visible(link) || !visible(el) || !el.innerText.trim()) continue;
    const r = link.getBoundingClientRect();
    if (!overlaps(r) || r.width < 10 || r.height < 8) continue;
    const hit = document.elementFromPoint((Math.max(left,r.left)+Math.min(right,r.right))/2,
                                         (Math.max(top,r.top)+Math.min(bottom,r.bottom))/2);
    if (hit && link.contains(hit)) results.add(link.href);
    if (results.size >= 2) break;
  }
  if (results.size < 2) return null;
  if (!after) {
    const guard = globalThis.guard = {changed:false};
    guard.observer = new MutationObserver(() => { guard.changed = true; guard.observer.disconnect(); });
    guard.observer.observe(document, {subtree:true, childList:true, attributes:true, characterData:true});
    setTimeout(() => { guard.changed = true; guard.observer.disconnect(); }, 3000);
  }
  return {url:location.href, ratio:devicePixelRatio, clip:{
    x:left+scrollX, y:top+scrollY, width:right-left, height:bottom-top, scale:1
  }};
})"""


async def _document(conn, target_id, url):
    info = (await conn.call("Target.getTargetInfo"))["targetInfo"]
    frame = (await conn.call("Page.getFrameTree"))["frameTree"]["frame"]
    if (info["targetId"] != target_id or info["type"] != "page" or info["url"] != url or
            frame["url"] != url or frame.get("urlFragment") or frame.get("unreachableUrl") or
            not frame["id"] or not frame["loaderId"]):
        return None
    return frame["id"], frame["loaderId"]


async def _inspect(conn, context, selectors, after):
    args = json.dumps([*selectors, after])
    reply = await conn.call("Runtime.evaluate", {
        "contextId": context, "expression": f"{_INSPECT}(...{args})",
        "returnByValue": True, "timeout": 600,
    })
    return reply["result"].get("value") if "exceptionDetails" not in reply else None


def _matches_size(frame: bytes, view: dict) -> bool:
    """브라우저가 clip을 무시해 전체 화면을 돌려주면 거절한다. JPEG SOF에서 실제 크기를 확인한다."""
    pos = 2
    while pos + 9 <= len(frame) and frame[pos] == 0xFF:
        marker = frame[pos + 1]
        size = int.from_bytes(frame[pos + 2:pos + 4], "big")
        if size < 2 or pos + 2 + size > len(frame) or marker == 0xDA:
            return False
        if marker in (0xC0, 0xC2):
            height = int.from_bytes(frame[pos + 5:pos + 7], "big")
            width = int.from_bytes(frame[pos + 7:pos + 9], "big")
            clip = view["clip"]
            return (width, height) == (clip["width"] * view["ratio"], clip["height"] * view["ratio"])
        pos += size + 2
    return False


async def _capture(cdp_url, endpoint, digest, target_digest):
    target = await _target(endpoint, digest)
    if not target:
        return None
    target_id, url, ws_url = target
    if target_digest is not None and hashlib.sha256(target_id.encode()).hexdigest() != target_digest:
        return None
    selectors = _selectors(url)
    if not selectors:
        return None
    async with cdp._connect(ws_url, cdp._quiet) as ws:
        # 같은 주소로 되돌아온 경우에는 전후의 주소 대조만으로 탐색을 구별할 수 없다.
        conn = cdp._Conn(ws, refuse_events=frozenset({
            "Page.frameNavigated", "Page.navigatedWithinDocument", "Page.frameStartedLoading",
            "Page.javascriptDialogOpening", "Page.windowOpen", "Page.interstitialShown",
        }))
        await conn.call("Page.enable")
        document = await _document(conn, target_id, url)
        # 최상위 프레임은 탭 대상과 같아야 찍힌 문서를 보호 표식 `(cdp_url, target_id, loaderId)`과 대조할 수 있다.
        if not document or document[0] != target_id:
            return None
        world = await conn.call("Page.createIsolatedWorld", {"frameId": document[0]})
        context = world["executionContextId"]
        view = await _inspect(conn, context, selectors, False)
        if not view or view["url"] != url or not isinstance(view.get("clip"), dict):
            return None
        clip = view["clip"]
        if (not all(cdp._point(clip[x], clip[y]) for x, y in (("x", "y"), ("width", "height"))) or
                not 160 <= clip["width"] <= 4096 or not 96 <= clip["height"] <= 4096 or clip["scale"] != 1):
            return None
        result = await conn.call("Page.captureScreenshot", {
            "format": "jpeg", "quality": 75, "clip": view["clip"], "captureBeyondViewport": False,
        })
        if (await _inspect(conn, context, selectors, True) != view or
                await _document(conn, target_id, url) != document or
                await _target(endpoint, digest) != target):
            return None
    frame = cdp._jpeg(result.get("data"))
    if not frame or len(frame) > cdp.MAX_FRAME_BYTES or not _matches_size(frame, view):
        return None
    return frame, (cdp_url, target_id, document[1])


async def capture_search(cdp_url: str, search_url_sha256: str,
                         target_digest: str | None = None) -> tuple[bytes, tuple[str, str, str]] | None:
    """같은 대상·문서·결과에서 한 번만 촬영한다. 그림과 함께 찍힌 문서 `(cdp_url, target_id, loaderId)`를 준다.
    스크린샷 직전과 직후의 문서가 같을 때만 그림을 준다. 오류와 시간 초과는 답변을 막지 않는다."""
    endpoint = cdp._endpoint(cdp_url)
    if not endpoint or not isinstance(search_url_sha256, str) or not re.fullmatch("[a-f0-9]{64}", search_url_sha256):
        return None
    return await cdp._guarded(_capture(cdp_url, endpoint, search_url_sha256, target_digest), 3.0,
                              "검색 화면을 확인하지 못했습니다", None)
