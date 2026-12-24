"""사용자가 부탁한 결과 사진(계약 1.9.1절 **결과 사진**, 6절 **인증 화면과 저장 사진의 분리**)과 카드 입력 허용 화면의 촬영.

사진은 답이나 위임에 붙기 전까지 메모리에만 있다. 저장하는 쪽은 `pop`·`capture_only_tab`이 함께 준 확인 함수를 저장 직전과 직후에
부르고, 거짓이면 사진을 남기지 않는다.

찍기 전과 후에 보이는 모든 프레임에서 로그인·비밀번호·카드·인증번호를 넣는 칸을 찾는다. 검사 스크립트는 격리 세계에서 돌고
페이지를 바꾸지 않으며, 칸의 값과 글자는 이 프로세스로 가져오지 않는다(있다·없다만 받는다).
"""

from __future__ import annotations

import asyncio
import logging
import re
import threading
import time
from collections.abc import Callable
from urllib.parse import urlsplit

from . import browser_cdp
from .browser_cdp import (
    _MAX_FRAMES, _attached_pages, _bound_tree, _bound_url, _Conn, _connect, _document, _endpoint, _FrameSessions,
    _get_json, _guarded, _http_page, _Refused, _shoot, _subtree, _top_document, _world,
)

log = logging.getLogger(__name__)

Check = Callable[[], bool]
TIMEOUT = 10.0             # 결과 사진 한 장의 전체 시간
ORIGIN_TIMEOUT = 4.0       # 카드 입력 허용 화면(기존 촬영과 같다)
MAX_PHOTOS = 8             # 아직 꺼내지 않은 사진(넘으면 오래된 것부터 버린다)
MAX_REQUESTS = 64          # 아직 꺼내지 않은 위임의 사진 요청
_ATTEMPTS = 3              # 광고 같은 하위 프레임이 바뀌는 중이면 다시 본다
_RETRY_WAIT = 0.4
_TAB = re.compile(r"HEJO_TAB ([A-Fa-f0-9]{32}) ([A-Fa-f0-9]{32})\n?")

UNAVAILABLE = "지금은 화면을 사진으로 남길 수 없습니다."
BAD_TAB = "사진으로 남길 탭을 확인하지 못했습니다."
MOVED = "찍으려던 화면이 바뀌었거나 닫혀서 사진으로 남기지 못했습니다."
WAITING = "인증 입력을 기다리는 중이거나 브라우저를 확인하지 못해 사진으로 남기지 못했습니다."
SENSITIVE = "로그인·비밀번호·카드번호·인증번호를 넣는 칸이 보여서 사진으로 남기지 않았습니다."
UNCHECKED = "화면의 일부를 확인하지 못해 사진으로 남기지 않았습니다."
PROTECTED = "인증이나 직접 조작에 쓴 화면이거나 전부터 열려 있던 화면이라 사진으로 남기지 않았습니다."
SLOW = "화면을 확인하는 데 시간이 너무 걸려 사진으로 남기지 못했습니다."

# 프레임 하나를 본다. `clip`은 바깥 프레임에서 실제로 보이는 부분(이 프레임의 좌표), `closed`는 닫힌 shadow root다.
# 폼의 입력칸 이름이 폼·문서의 속성을 가리는 일(예: name="parentElement")이 있어 그 둘에는 원형의 함수로만 묻는다.
# 겹쳐 가려진 칸은 보이는 것으로 본다(반투명 덮개와 구별할 수 없다).
_SCAN_FN = r"""function (clip, ...closed) {
  const method = (proto, name) => Function.prototype.call.bind(proto[name]);
  const getter = (proto, name) => Function.prototype.call.bind(Object.getOwnPropertyDescriptor(proto, name).get);
  const parentOf = getter(Node.prototype, 'parentElement'), rootOf = method(Node.prototype, 'getRootNode');
  const slotOf = getter(Element.prototype, 'assignedSlot'), shadowOf = getter(Element.prototype, 'shadowRoot');
  const rect = method(Element.prototype, 'getBoundingClientRect'), matches = method(Element.prototype, 'matches');
  const closest = method(Element.prototype, 'closest'), query = method(Element.prototype, 'querySelectorAll');
  const attribute = method(Element.prototype, 'getAttribute'), innerText = getter(HTMLElement.prototype, 'innerText');
  const nodes = getter(Node.prototype, 'childNodes');
  const rootProto = root => root instanceof ShadowRoot ? ShadowRoot.prototype : Document.prototype;
  const attr = (el, name) => attribute(el, name) || '';
  const text = el => el instanceof HTMLElement ? innerText(el).replace(/\s+/g, ' ').trim() : '';
  const up = el => {
    const root = rootOf(el);
    return slotOf(el) || parentOf(el) || (root instanceof ShadowRoot ? root.host : null);
  };

  const roots = [document, ...closed], all = [];
  for (const root of roots) {
    for (const el of rootProto(root).querySelectorAll.call(root, '*')) {
      all.push(el);
      if (shadowOf(el)) roots.push(shadowOf(el));
    }
  }
  const focused = el => {
    const root = rootOf(el);
    return Object.getOwnPropertyDescriptor(rootProto(root), 'activeElement').get.call(root) === el;
  };

  // 화면에 보이는 부분 [왼쪽, 위, 오른쪽, 아래]. 보이지 않으면 null.
  const region = (el, field = false) => {
    if (!el.checkVisibility({checkVisibilityCSS: true})) return null;
    const box = rect(el), active = field && focused(el);
    // 화면 밖이나 아주 작은 칸에 초점을 두고 숫자를 다른 상자에 그려 주는 인증번호 칸이 있다.
    if (active && (box.right + scrollX <= 0 || box.bottom + scrollY <= 0)) return [0, 0, 0, 0];
    let left = Math.max(box.left, clip[0], 0), top = Math.max(box.top, clip[1], 0);
    let right = Math.min(box.right, clip[2], innerWidth), bottom = Math.min(box.bottom, clip[3], innerHeight);
    let position = getComputedStyle(el).position;
    for (let p = el; position !== 'fixed' && !matches(p, ':modal, :popover-open');) {
      p = up(p);
      if (!p || p instanceof HTMLHtmlElement || p instanceof HTMLBodyElement) break;
      const style = getComputedStyle(p);
      if (style.display === 'contents' || (position === 'absolute' && style.position === 'static')) continue;
      position = style.position;
      if (!/block|flex|grid|flow-root|list-item|table-cell|box/.test(style.display)) continue;
      const edge = rect(p);
      if (style.overflowX !== 'visible') { left = Math.max(left, edge.left); right = Math.min(right, edge.right); }
      if (style.overflowY !== 'visible') { top = Math.max(top, edge.top); bottom = Math.min(bottom, edge.bottom); }
    }
    const least = active ? 0 : 2;
    if (right - left < least || bottom - top < least) return null;
    if (!active && !el.checkVisibility({checkOpacity: true})) {
      // 투명해도 누를 수 있으면 다른 그림 위에 얹은 입력칸이다.
      const root = rootOf(el);
      const hit = rootProto(root).elementFromPoint.call(root, (left + right) / 2, (top + bottom) / 2);
      if (!hit || (hit !== el && !el.contains(hit))) return null;
    }
    return [left, top, right, bottom];
  };

  const code = value => value.replace(/([a-z])([A-Z])/g, '$1 $2').replace(/[^A-Za-z]+/g, ' ').trim().toLowerCase();
  const CARD_CODE = /\bcard ?(no|num|number|nbr|cvc|cvv|csc|pin|exp\w*|valid\w*|holder|owner)\b|\bcc ?(no|num|number|exp\w*|cvc|cvv|csc|name|month|year)\b|\b(cvc|cvv|csc|cvn)\b|credit ?card|debit ?card|security ?code/;
  const CARD_WORDS = /카드\s*(번호|유효|비밀|소유|소지|명의)|유효\s*(기간|년월)|보안\s*코드|card\s*(number|no\b|holder)|(credit|debit)\s*card|name on card|\b(cvc|cvv|csc)\d?\b|security code|expir(y|ation|es)|\bmm\s*\/\s*yy|(\d{4}[\s-]){3}\d{4}/i;
  const SECRET_CODE = /pass ?(word|wd|code|phrase)|\b(passwd|pswd|pwd|pw|pin|pin ?(no|num|number|code))\b|\b(otp|totp|mfa)\b|one ?time|\b(auth|cert|verify|verification|sms|access) ?(no|num|number|code)\b|\b(user|usr|login|signin|member|mem|mb|cust|customer|account) ?(id|key)\b|\b(user|usr|login) ?(name|nm|email|fmt)\b|^(id|uid|login|identifier|account)$/;
  const SECRET_WORDS = /비밀\s*번호|비번|패스\s*(워드|코드)|암호(?!화)|핀\s*번호|pass\s?(word|code|phrase)|\bpin\b|인증\s*(번호|코드|문자|키)|확인\s*코드|일회용|보안\s*(번호|문자)|\d\s*자리\s*(숫자|번호|코드)|\botp\b|one[\s-]*time|(verification|authentication|confirmation|sms)\s*code|아이디|(user|member)\s?id\b|user\s?name|login\s?(id|name|email)|로그인\s*(id|이메일|계정)|회원\s*(id|번호)|^(id|계정)$|(email|phone)\S*\s+or\s+\S*(email|phone|user)|이메일\s*(또는|이나|혹은|\/)\s*(휴대|전화|아이디)|(휴대|전화)\S*\s*(또는|이나|혹은|\/)\s*이메일/i;
  const LOGIN_CODE = /\b(login|signin|log in|sign in)\b/, LOGIN_WORDS = /로그인|log\s?in|sign\s?in|^(다음|계속(하기)?|next|continue)$/i;
  const BUTTONS = 'button, input[type="submit"], input[type="button"], [role="button"]';

  const words = el => {
    const root = rootOf(el);
    const named = attr(el, 'aria-labelledby').split(/\s+/).filter(Boolean)
      .map(id => rootProto(root).getElementById.call(root, id)).filter(Boolean);
    return [attr(el, 'placeholder'), attr(el, 'aria-label'), attr(el, 'title'),
            ...[...(el.labels || []), ...named].map(label => text(label) || label.textContent)]
      .join(' ').replace(/\s+/g, ' ').trim();
  };
  // 이름표가 없는 칸은 표의 제목 칸처럼 가장 가까운 짧은 글자를 이름으로 본다.
  const near = el => {
    for (let p = up(el), depth = 0; p && depth < 4; p = up(p), depth++) {
      const found = text(p);
      if (found) return found.length <= 60 ? found : '';
    }
    return '';
  };
  // 이메일·휴대폰 칸은 로그인 폼 안에 있을 때만 로그인 아이디로 본다(구독칸은 찍는다).
  const loginGroup = el => {
    let group = el.form;
    for (let p = up(el), depth = 0; !group && p && depth < 6; p = up(p), depth++) {
      if (query(p, BUTTONS).length) group = p;
    }
    if (!group) return false;
    return ['id', 'name', 'class', 'action'].some(name => LOGIN_CODE.test(code(attr(group, name)))) ||
      [...query(group, BUTTONS + ', h1, h2, h3, legend')].some(el => {
        const label = text(el) || attr(el, 'value') || attr(el, 'aria-label');
        return label.length <= 20 && LOGIN_WORDS.test(label);
      });
  };
  const NOT_TEXT = ['hidden', 'checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file', 'range', 'color'];
  const sensitive = el => {
    if (el.type === 'password' || getComputedStyle(el).webkitTextSecurity !== 'none') return true;
    if (/(^|\s)(cc-\S+|(current|new)-password|one-time-code|username|webauthn)(\s|$)/i.test(attr(el, 'autocomplete'))) return true;
    const codes = [code(attr(el, 'name')), code(attr(el, 'id'))], label = words(el) || near(el);
    if (codes.some(name => SECRET_CODE.test(name)) || SECRET_WORDS.test(label)) return true;
    if (codes.some(name => CARD_CODE.test(name)) || CARD_WORDS.test(label)) {
      // 완료 화면이 가린 카드번호를 고칠 수 없는 칸에 보여 주는 경우는 입력칸이 아니다.
      return !((el.readOnly || el.disabled) && /[*•●]{2}/.test(el.value));
    }
    const contact = el.type === 'email' || codes.some(name => /mail|phone|mobile|\b(tel|hp|cell)\b/.test(name)) ||
      /이메일|e-?mail|휴대|전화|phone|mobile/i.test(label);
    return contact && loginGroup(el);
  };

  // 눌러 쓰는 숫자판: 0~9가 모두 있다. 같은 줄에 10이 있으면 점수 고르기다.
  const digitPad = () => {
    const found = [], tens = [];
    for (const el of all) {
      const input = el instanceof HTMLInputElement;
      if (input && !['button', 'submit', 'image'].includes(el.type)) continue;
      const own = input ? el.value : [...nodes(el)].filter(node => node.nodeType === 3).map(node => node.data).join('');
      const label = (own.trim() || attr(el, 'aria-label') || attr(el, 'alt')).trim();
      if (!label || label.length > 12) continue;
      const digit = /^(?:숫자|number|digit|key)?\s*(\d|10)\s*(?:번|키|[A-Z]{3,4})?$/i.exec(label);
      if (!digit) continue;
      if (!closest(el, 'button, a, li, input, [role="button"], [onclick], [tabindex]') &&
          getComputedStyle(el).cursor !== 'pointer') continue;
      const seen = region(el);
      if (!seen) continue;
      const y = (seen[1] + seen[3]) / 2;
      if (digit[1] === '10') tens.push(y); else found.push([digit[1], y]);
    }
    return new Set(found.filter(([, y]) => !tens.some(ten => Math.abs(ten - y) < 4)).map(([digit]) => digit)).size === 10;
  };
  // 글자 없이 그림으로 그린 숫자판은 이름으로만 알아본다.
  const namedPad = () => {
    const pads = all.filter(el => /key-?_?pad|pad-?_?key|num-?_?pad|transkey|virtual-?_?key/i
      .test(attr(el, 'class') + ' ' + attr(el, 'id')) && region(el));
    return pads.length >= 10 || pads.some(el => matches(el, 'canvas, img') || query(el, 'canvas').length ||
      query(el, 'button, a, li, td, img, area, [role="button"], [onclick], [onmousedown]').length >= 10);
  };

  const fields = all.filter(el => matches(el,
    'input, textarea, select, [role="textbox"], [contenteditable]:not([contenteditable="false"])') &&
    !NOT_TEXT.includes(el instanceof HTMLInputElement ? el.type : '') && region(el, true));
  // 이름이 없어도 한 글자씩 넣는 칸과 숫자 여섯 자리 칸은 인증번호, 네 자리씩 나눈 칸은 카드번호로 본다.
  const cells = size => fields.filter(el => el.maxLength === size).length >= 4;
  const sixDigits = el => el.maxLength === 6 && (el.type === 'tel' || el.inputMode === 'numeric');
  const secret = fields.some(sensitive) || fields.some(sixDigits) || cells(1) || cells(4) || digitPad() || namedPad();

  const bent = el => {
    for (let p = el; p; p = up(p)) {
      const s = getComputedStyle(p);
      if (s.transform !== 'none' || s.rotate !== 'none' || s.scale !== 'none' || s.perspective !== 'none' ||
          s.offsetPath !== 'none' || s.zoom !== '1') return true;
    }
    return false;
  };
  const frames = [];
  for (const el of secret ? [] : all) {
    if (!matches(el, 'iframe, frame, object, embed, fencedframe, portal')) continue;
    const seen = region(el);
    if (!seen) continue;
    const box = rect(el), style = getComputedStyle(el);
    const x = box.left + (parseFloat(style.borderLeftWidth) || 0) + (parseFloat(style.paddingLeft) || 0);
    const y = box.top + (parseFloat(style.borderTopWidth) || 0) + (parseFloat(style.paddingTop) || 0);
    frames.push({el, image: matches(el, 'object, embed') && /^image\//i.test(attr(el, 'type')),
                 clip: bent(el) ? [0, 0, 1e9, 1e9] : [seen[0] - x, seen[1] - y, seen[2] - x, seen[3] - y]});
  }
  return {secret, frames};
}"""
_SUMMARY_FN = "function () { return {secret: this.secret, frames: this.frames.map(f => [f.clip, f.image])}; }"
_FRAME_FN = "function (index) { return this.frames[index].el; }"


class _Rejected(Exception):
    """사용자에게 보일 거절 문장."""


async def _closed_roots(conn: _Conn, session: str | None, frame_id: str) -> dict[str, list[int]]:
    """그 세션의 프레임별 닫힌 shadow root. 페이지 쪽 스크립트로는 볼 수 없어 DOM 나무에서 찾는다."""
    root = (await conn.call("DOM.getDocument", {"depth": -1, "pierce": True}, session))["root"]
    found: dict[str, list[int]] = {}
    stack = [(root, frame_id)]
    while stack:
        node, frame = stack.pop()
        if node.get("shadowRootType") == "user-agent":
            continue
        if node.get("shadowRootType") == "closed":
            found.setdefault(frame, []).append(node["backendNodeId"])
        stack.extend((child, frame) for child in (*node.get("children", ()), *node.get("shadowRoots", ())))
        if "contentDocument" in node:
            stack.append((node["contentDocument"], node["frameId"]))
    return found


def _object(result: dict) -> str:
    obj = result.get("result", {}).get("objectId")
    if "exceptionDetails" in result or not isinstance(obj, str) or not obj:
        raise _Refused("scan script")
    return obj


async def _sensitive(conn: _Conn, sessions: _FrameSessions, top: dict) -> bool:
    """보이는 프레임을 모두 따라가며 민감한 입력칸이 있는지 본다. 확인하지 못한 보이는 프레임이 있으면 `_Refused`."""
    looked = 0

    async def look(session: str | None, tree: dict, clip: list, closed: dict[str, list[int]]) -> bool:
        nonlocal looked
        looked += 1
        if looked > _MAX_FRAMES:
            raise _Refused("too many frames")
        frame = tree["frame"]
        context = await _world(conn, session, frame)
        roots = [_object({"result": (await conn.call(
            "DOM.resolveNode", {"backendNodeId": node, "executionContextId": context}, session))["object"]})
            for node in closed.get(frame["id"], ())]
        scan = _object(await conn.call("Runtime.callFunctionOn", {
            "functionDeclaration": _SCAN_FN, "executionContextId": context, "silent": True,
            "arguments": [{"value": clip}, *({"objectId": root} for root in roots)]}, session))
        summary = await conn.call("Runtime.callFunctionOn", {
            "functionDeclaration": _SUMMARY_FN, "objectId": scan, "returnByValue": True, "silent": True}, session)
        seen = summary["result"]["value"]
        if seen["secret"] is not False:
            return True
        for index, (inner, image) in enumerate(seen["frames"]):
            owner = _object(await conn.call("Runtime.callFunctionOn", {
                "functionDeclaration": _FRAME_FN, "objectId": scan, "arguments": [{"value": index}],
                "silent": True}, session))
            child_id = (await conn.call("DOM.describeNode", {"objectId": owner, "depth": 0}, session))["node"].get("frameId")
            if not child_id:
                if image:
                    continue
                raise _Refused("unknown frame")
            child, inside = await _subtree(conn, sessions, tree, session, child_id)
            if child["frame"]["id"] != child_id:
                raise _Refused("unexpected frame")
            if await look(inside, child, inner,
                          closed if inside == session else await _closed_roots(conn, inside, child_id)):
                return True
        return False

    return await look(None, top, [0, 0, 1e9, 1e9], await _closed_roots(conn, None, top["frame"]["id"]))


async def _photograph(url: str, binding: tuple[str, str]) -> tuple[bytes, float]:
    """그 탭의 그 문서만 찍어 `(JPEG, 문서가 열린 시각(초))`를 돌려준다."""
    async def bound(conn: _Conn) -> dict:
        try:
            return await _bound_tree(conn, binding)
        except _Refused:
            raise _Rejected(MOVED) from None

    async def once() -> tuple[bytes, float]:
        try:
            ws_url = await _bound_url(url, binding[0])
        except _Refused:
            raise _Rejected(MOVED) from None
        async with _connect(ws_url) as ws:
            conn = _Conn(ws, secure_input=True)
            tree = await bound(conn)
            _, context = await _document(conn, None, tree)
            origin = (await conn.call("Runtime.evaluate", {"expression": "performance.timeOrigin", "contextId": context,
                                                           "returnByValue": True, "silent": True}))["result"]["value"]
            sessions = await conn.frames()
            if await _sensitive(conn, sessions, tree):
                raise _Rejected(SENSITIVE)
            jpeg = await _shoot(conn)
            if await _sensitive(conn, sessions, await bound(conn)):
                raise _Rejected(SENSITIVE)
        if jpeg is None:
            raise _Rejected(UNAVAILABLE)
        return jpeg, origin / 1000

    for attempt in range(_ATTEMPTS):
        if attempt:
            await asyncio.sleep(_RETRY_WAIT)
        try:
            return await once()
        except _Refused:
            pass
    raise _Rejected(UNCHECKED)


async def _one_page(url: str, origin: str | None = None) -> str | None:
    """붙어 조작 중인 http(s) 페이지가 하나면 그것, 하나도 없으면 http(s) 페이지가 하나일 때만 그 대상 id.
    `origin`이 있으면 주소의 출처가 같은 페이지만 센다."""
    endpoint = _endpoint(url)
    if endpoint is None:
        return None
    pages = []
    for target in await _get_json(*endpoint, "/json/list"):
        if _http_page(target):
            parts = urlsplit(target["url"])
            if origin is None or f"{parts.scheme}://{parts.netloc.rpartition('@')[2]}" == origin:
                pages.append(target["id"])
    if len(pages) > 1:
        attached = await _attached_pages(*endpoint)
        pages = [page for page in pages if page in attached]
    return pages[0] if len(pages) == 1 else None


class ResultPhotos:
    def __init__(self, screens):
        self._screens = screens
        self._lock = threading.Lock()   # 도구 스레드와 이벤트 루프가 함께 쓴다
        self._photos: dict[str, tuple[bytes, Check]] = {}
        self._requests: dict[str, bool] = {}

    async def _capture(self, url: str, binding: tuple[str, str]) -> tuple[bytes, Check]:
        ticket = await self._screens.screen_ticket(url)
        if ticket is None:
            raise _Rejected(WAITING)
        jpeg, opened_at = await _photograph(url, binding)
        document = (url, *binding)
        if not self._screens.result_allowed(ticket, document, opened_at):
            raise _Rejected(PROTECTED)
        return jpeg, lambda: self._screens.result_allowed(ticket, document, None)

    def take(self, profile: str, delivery_id: str, tab: str) -> str | None:
        """헤드 도구 스레드에서 부른다. 찍어서 그 전달의 사진으로 두면 None, 아니면 사용자에게 보일 거절 문장."""
        line = _TAB.fullmatch(tab) if isinstance(tab, str) else None
        if line is None:
            return BAD_TAB
        deadline = time.monotonic() + TIMEOUT

        async def work(url: str) -> tuple[bytes, Check]:
            async with asyncio.timeout(deadline - time.monotonic()):
                return await self._capture(url, line.groups())

        try:
            url = browser_cdp.cdp_url_for(profile)
            if not url:
                return UNAVAILABLE
            photo = asyncio.run(work(url))
        except _Rejected as rejected:
            return str(rejected)
        except TimeoutError:
            return SLOW
        except Exception as exc:  # noqa: BLE001 - 원인 문구에 주소나 페이지 글자가 섞일 수 있어 종류만 남긴다
            log.debug("결과 사진을 찍지 못했습니다: %s", type(exc).__name__)
            return UNAVAILABLE
        with self._lock:
            self._put(self._photos, delivery_id, photo, MAX_PHOTOS)
        return None

    @staticmethod
    def _put(table: dict, key: str, value, limit: int) -> None:
        table.pop(key, None)
        table[key] = value
        while len(table) > limit:
            del table[next(iter(table))]

    def pop(self, delivery_id: str) -> tuple[bytes, Check] | None:
        """그 전달의 사진과 확인 함수. 꺼내면 지운다."""
        with self._lock:
            return self._photos.pop(delivery_id, None)

    def request(self, delivery_id: str) -> None:
        """위임 대상 전달이 끝나면 결과 사진을 찍으라고 적어 둔다."""
        with self._lock:
            self._put(self._requests, delivery_id, True, MAX_REQUESTS)

    def requested(self, delivery_id: str) -> bool:
        """그 전달에 결과 사진 요청이 있었는가. 읽으면 지운다."""
        with self._lock:
            return self._requests.pop(delivery_id, False)

    async def capture_only_tab(self, profile: str) -> tuple[bytes, Check] | None:
        """그 프로필의 작업 탭이 하나로 확정될 때만 찍는다."""
        async def work() -> tuple[bytes, Check] | None:
            url = await asyncio.to_thread(browser_cdp.cdp_url_for, profile)
            target = await _one_page(url) if url else None
            if target is None:
                return None
            async with _connect(await _bound_url(url, target)) as ws:
                document = await _top_document(_Conn(ws))
            if document is None or document[0] != target:
                return None
            return await self._capture(url, document)

        return await _guarded(work(), TIMEOUT, "결과 사진을 찍지 못했습니다", None)


async def capture_origin(profile: str, origin: str) -> bytes | None:
    """최상위 문서의 출처가 `origin`인 탭이 하나로 확정될 때만 찍는다. 저장하지 않는 카드 입력 허용 화면에 쓴다."""
    async def work() -> bytes | None:
        url = await asyncio.to_thread(browser_cdp.cdp_url_for, profile)
        target = await _one_page(url, origin) if url else None
        if target is None:
            return None
        async with _connect(await _bound_url(url, target)) as ws:
            conn = _Conn(ws, secure_input=True)
            binding = await _top_document(conn)
            if binding is None or binding[0] != target:
                return None
            # 주소가 같아도 sandbox로 출처가 없어진 문서가 있으므로 문서가 말하는 출처를 다시 본다.
            before, _ = await _document(conn, None, await _bound_tree(conn, binding))
            if before.origin != origin:
                return None
            jpeg = await _shoot(conn)
            after, _ = await _document(conn, None, await _bound_tree(conn, binding))
        return jpeg if after == before else None

    return await _guarded(work(), ORIGIN_TIMEOUT, "카드 입력 화면을 읽지 못했습니다", None)
