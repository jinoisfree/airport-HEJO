"""브라우저 시험 도우미: 시험 전용 Chromium을 띄우고 DevTools 프로토콜로 아이폰 크기 화면을 다룬다.

기다림은 모두 조건을 되묻는 방식이고, 누르기는 실제 터치 입력을 보낸다(가려졌거나 잠긴 버튼은 눌리지 않는다).
아이폰에만 있는 것(홈 화면 앱, 알림, 아이콘 숫자, 클립보드)과 통화의 마이크·연결·소리는 가짜다. 기기의 상태는 페이지가 아니라
이 파일의 `_Phone`이 갖고 페이지와 서비스 워커가 물어보므로, 페이지를 닫거나 옮겨도 남는다.
`home_screen`, `face_id`, `fake_voice`는 `goto` 전에 부른다.

이 도구 자체의 시험(시험 전용 브라우저가 있어야 한다):
`cd plugin/tests && HEJO_TEST_BROWSER=<브라우저> uv run python -m webapp_cdp`
"""

from __future__ import annotations

import asyncio
import base64
import contextlib
import itertools
import json
import os
import tempfile
import time
from contextlib import asynccontextmanager, contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable, Callable, Iterable, Iterator

from websockets.asyncio.client import connect

import chromium_process

WIDTH, HEIGHT = 393, 852
SAFE_AREA = {"top": 59, "bottom": 34, "left": 0, "right": 0}
POLL_SECONDS = 0.02
WORKER_PATH = "/dashboard-plugins/hejo_app/webapp/sw.js"


def css(testid: str, **data: str) -> str:
    """`css('message', message_id='m1')` → `[data-testid="message"][data-message-id="m1"]`."""
    parts = {"testid": testid, **data}
    return "".join(f"[data-{key.replace('_', '-')}={json.dumps(value)}]" for key, value in parts.items())


@contextmanager
def launch(executable: Path, folder: Path) -> Iterator[str]:
    """브라우저를 띄워 DevTools 주소를 준다. 프로필·HOME은 `folder` 아래에만 만든다. 루프백 밖 이름은 풀리지 않는다."""
    profile, home = folder / "profile", folder / "home"
    home.mkdir()
    env = {"HOME": str(home), "PATH": os.environ["PATH"], "TMPDIR": str(folder)}
    args = [
        str(executable), f"--user-data-dir={profile}", "--remote-debugging-port=0", "--remote-debugging-address=127.0.0.1",
        "--headless=new", "--enable-automation", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", "--disable-component-update", "--disable-sync", "--disable-extensions",
        "--no-proxy-server", "--use-mock-keychain", "--password-store=basic", "--lang=ko-KR",
        "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1", "about:blank",
    ]
    with chromium_process.running(args, env) as proc:
        port_file = profile / "DevToolsActivePort"
        deadline = time.monotonic() + 20
        while True:
            lines = port_file.read_text().split("\n") if port_file.is_file() else []
            if len(lines) >= 2 and lines[1]:
                break
            assert proc.poll() is None, "시험용 브라우저가 바로 끝났다"
            assert time.monotonic() < deadline, "시험용 브라우저의 DevTools가 열리지 않았다"
            time.sleep(POLL_SECONDS)
        yield f"ws://127.0.0.1:{lines[0]}{lines[1]}"


class Cdp:
    """DevTools 연결 하나. 응답은 id로, 알림은 세션별 처리 함수로 나눈다."""

    def __init__(self, socket: Any) -> None:
        self._socket = socket
        self._next = 0
        self._replies: dict[int, asyncio.Future] = {}
        self._listeners: dict[str, Callable[[str, dict[str, Any]], None]] = {}
        self._reader = asyncio.create_task(self._read())

    async def _read(self) -> None:
        try:
            async for raw in self._socket:
                message = json.loads(raw)
                if "id" in message:
                    future = self._replies.pop(message["id"], None)
                    if future is not None and not future.done():
                        future.set_result(message)
                elif (listener := self._listeners.get(message.get("sessionId", ""))) is not None:
                    listener(message["method"], message["params"])
        finally:
            for future in self._replies.values():
                if not future.done():
                    future.set_exception(ConnectionError("DevTools 연결이 끊겼다"))

    def listen(self, session: str, listener: Callable[[str, dict[str, Any]], None]) -> None:
        self._listeners[session] = listener

    async def call(self, method: str, params: dict[str, Any] | None = None, session: str | None = None) -> dict[str, Any]:
        self._next += 1
        future = asyncio.get_running_loop().create_future()
        self._replies[self._next] = future
        message = {"id": self._next, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._socket.send(json.dumps(message))
        reply = await asyncio.wait_for(future, 15)
        if "error" in reply:
            raise RuntimeError(f"{method}: {reply['error']['message']}")
        return reply["result"]

    async def close(self) -> None:
        self._reader.cancel()
        await asyncio.gather(self._reader, return_exceptions=True)


# -- 재는 값 -------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Frames:
    count: int          # 그린 프레임 수
    longest_ms: float   # 가장 긴 간격. 마지막 프레임부터 멈춘 때까지도 간격으로 센다
    over_34: int        # 34ms를 넘은 간격의 개수
    stalls_50: int      # 50ms를 넘은 간격의 개수


@dataclass(frozen=True)
class Button:
    testid: str | None
    name: str                # 읽어 주는 이름: aria-label, 없으면 보이는 글
    data: dict[str, str]     # testid를 뺀 data-*. `css(button.testid, **button.data)`로 다시 찾는다
    disabled: bool


# -- 가짜 아이폰 ---------------------------------------------------------------------------------------------------
class _Refused(Exception):
    """기기가 거절했다. (DOMException의 이름, 설명)"""


@dataclass
class _Phone:
    """아이폰 한 대의 상태. 페이지와 서비스 워커의 가짜 기능이 묻는 말에 답한다."""

    device: dict[str, str] | None = None  # 이 기기가 등록하면 받는 {endpoint, p256dh, auth}
    permission: str = "default"
    refuses: bool = False                 # 물으면 '허용 안 함'을 누른다
    key: str | None = None                # 등록할 때 준 applicationServerKey. None이면 등록이 없다
    notices: list[dict[str, Any]] = field(default_factory=list)
    badge: int = 0
    clipboard: str = ""
    _numbers: Iterator[int] = field(default_factory=lambda: itertools.count(1))

    def answer(self, op: str, value: Any) -> Any:
        match op:
            case "copy":
                self.clipboard = value
            case "paste":
                return self.clipboard
            case "badge":
                self.badge = value
            case "permission":
                if self.permission == "default":
                    self.permission = "denied" if self.refuses else "granted"
                return self.permission
            case "subscription":
                if self.key is not None:
                    return {"endpoint": self.device["endpoint"], "key": self.key,
                            "keys": {name: self.device[name] for name in ("p256dh", "auth")}}
            case "subscribe":
                if self.permission != "granted":
                    raise _Refused("NotAllowedError", "알림을 허용하지 않았다")
                if self.key not in (None, value):
                    raise _Refused("InvalidStateError", "다른 서버 열쇠로 이미 등록되어 있다")
                self.key = value
                return self.answer("subscription", None)
            case "unsubscribe":
                had, self.key = self.key is not None, None
                return had
            case "show":
                if self.permission != "granted":
                    raise _Refused("TypeError", "알림을 허용하지 않았다")
                self.notices = [item for item in self.notices if not value["tag"] or item["tag"] != value["tag"]]
                self.notices.append({**value, "number": next(self._numbers)})
            case "notices":
                return self.notices
            case "close":
                self.notices = [item for item in self.notices if item["number"] != value]
            case _:
                raise AssertionError(op)
        return None


# 페이지·워커 → `_Phone`. `__hejoAsk`는 DevTools가 넣는 함수이고, 답은 `__hejo.reply`로 온다.
_BRIDGE = """(() => {
  if ('__hejo' in globalThis) return;
  const waiting = new Map();
  let count = 0;
  Object.defineProperty(globalThis, '__hejo', {value: {
    ask: (op, value = null) => new Promise((resolve, reject) => {
      count += 1;
      waiting.set(count, {resolve, reject});
      __hejoAsk(JSON.stringify({id: count, op, value}));
    }),
    reply(id, error, value) {
      const {resolve, reject} = waiting.get(id);
      waiting.delete(id);
      if (error) reject(error[0] === 'TypeError' ? new TypeError(error[1]) : new DOMException(error[1], error[0]));
      else resolve(value);
    },
  }});
})();"""

# 시험을 돌리는 사람의 클립보드를 건드리지 않는다. 아이폰처럼 누름 안에서만 쓸 수 있다.
_CLIPBOARD = """(() => {
  const pressed = () => {
    if (!navigator.userActivation.isActive) throw new DOMException('누름 안에서만 쓸 수 있다', 'NotAllowedError');
  };
  const clipboard = {
    async writeText(text) { pressed(); await __hejo.ask('copy', String(text)); },
    async write([item]) { pressed(); await __hejo.ask('copy', await (await item.getType('text/plain')).text()); },
    async readText() { pressed(); return __hejo.ask('paste'); },
  };
  if (window.isSecureContext) Object.defineProperty(Navigator.prototype, 'clipboard', {configurable: true, get: () => clipboard});
})();"""

# 페이지와 워커가 함께 쓴다. 헤드리스 브라우저는 알림 권한을 주지 않아 진짜 showNotification이 언제나 실패한다.
_NOTICES = """
const notices = () => {
  const {prototype} = ServiceWorkerRegistration;
  const shown = ({number, ...item}) => ({...item, close: () => { __hejo.ask('close', number); }});
  prototype.showNotification = async (title, {body = '', tag = '', data = null} = {}) => {
    await __hejo.ask('show', {title: String(title), body, tag, data});
  };
  prototype.getNotifications = async ({tag} = {}) => (
    (await __hejo.ask('notices')).filter((item) => !tag || item.tag === tag).map(shown));
  const device = Object.getPrototypeOf(navigator);
  device.setAppBadge = (count = 1) => __hejo.ask('badge', count);
  device.clearAppBadge = () => __hejo.ask('badge', 0);
};
"""

_HOME_SCREEN = """((permission) => {
  if (!window.isSecureContext || window !== window.top) return;
  """ + _NOTICES + """
  notices();
  const get = (target, name, read) => Object.defineProperty(target, name, {configurable: true, get: read});
  const bytes = (text) => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), (char) => char.charCodeAt(0));
  const base64url = (raw) => btoa(String.fromCharCode(...raw)).replace(/[+]/g, '-').replace(/[/]/g, '_').replace(/=+$/, '');

  const matchMedia = window.matchMedia.bind(window);
  window.matchMedia = (query) => matchMedia(String(query).replace(/[(]\\s*display-mode\\s*:\\s*standalone\\s*[)]/g, '(min-width: 0px)'));
  get(Navigator.prototype, 'standalone', () => true);

  get(Notification, 'permission', () => permission);
  Notification.requestPermission = async () => {
    if (permission !== 'default') return permission;
    if (!navigator.userActivation.isActive) return 'denied'; // 누름 밖에서는 묻지도 않고 거절한다. 상태는 그대로다.
    permission = await __hejo.ask('permission');
    return permission;
  };

  const subscription = (found) => found && {
    endpoint: found.endpoint,
    expirationTime: null,
    options: {userVisibleOnly: true, applicationServerKey: bytes(found.key).buffer},
    getKey: (name) => bytes(found.keys[name]).buffer,
    toJSON: () => ({endpoint: found.endpoint, expirationTime: null, keys: found.keys}),
    unsubscribe: () => __hejo.ask('unsubscribe'),
  };
  get(ServiceWorkerRegistration.prototype, 'pushManager', function () {
    const registration = this;
    return {
      getSubscription: async () => subscription(await __hejo.ask('subscription')),
      permissionState: async () => (permission === 'default' ? 'prompt' : permission),
      async subscribe({userVisibleOnly, applicationServerKey: given} = {}) {
        if (userVisibleOnly !== true) throw new DOMException('보이지 않는 알림은 받을 수 없다', 'NotAllowedError');
        if (!registration.active) throw new DOMException('일하는 워커가 없다', 'AbortError');
        const key = typeof given === 'string' ? bytes(given) : new Uint8Array(given.buffer ?? given, given.byteOffset ?? 0, given.byteLength);
        if (key.length !== 65 || key[0] !== 4) throw new DOMException('서버 열쇠가 아니다', 'InvalidAccessError');
        return subscription(await __hejo.ask('subscribe', base64url(key)));
      },
    };
  });
})"""

# 스크립트가 만든 이벤트의 waitUntil은 언제나 던지므로 약속을 모으는 함수로 덮는다. 새 창은 주소만 모아 두면 `press_notification`이 연다.
_WORKER = _BRIDGE + """(() => {
  if (__hejo.press) return;
  """ + _NOTICES + """
  notices();
  let opened = [];
  const works = [];
  const {waitUntil} = ExtendableEvent.prototype;
  ExtendableEvent.prototype.waitUntil = function (work) {
    works.push(work);
    return waitUntil.call(this, work);
  };
  __hejo.settled = async () => { while (works.length) await works.shift(); };
  Clients.prototype.openWindow = async (url) => { opened.push(new URL(url, location.href).href); return null; };
  __hejo.press = async ({number, ...notice}) => {
    opened = [];
    const event = new ExtendableEvent('notificationclick');
    Object.defineProperties(event, {
      notification: {value: {...notice, close: () => { __hejo.ask('close', number); }}},
      action: {value: ''},
      waitUntil: {value: (work) => works.push(work)},
    });
    dispatchEvent(event);
    await __hejo.settled();
    return opened;
  };
})();"""

# 통화의 바깥쪽 전부. 실제 마이크·소리 장치·연결을 열지 않는다.
_VOICE = """(() => {
  if (!window.isSecureContext || window !== window.top) return;
  const LOUD_MS = 10000;
  const microphones = [], peers = [], contexts = [], sent = [];
  let loudUntil = 0;

  class Track extends EventTarget {
    kind = 'audio';
    enabled = true;
    readyState = 'live';
    stop() { this.readyState = 'ended'; }
    getSettings() { return {}; }
  }

  class Stream {
    constructor(tracks = []) { this.tracks = [...tracks]; }
    getTracks() { return [...this.tracks]; }
    getAudioTracks() { return [...this.tracks]; }
    getVideoTracks() { return []; }
    get active() { return this.tracks.some((track) => track.readyState === 'live'); }
  }

  class Channel extends EventTarget {
    readyState = 'connecting';
    open() {
      this.readyState = 'open';
      this.dispatchEvent(new Event('open'));
      this.receive({type: 'session.started', session: {id: 'rtc_example'}});
    }
    send(text) {
      if (this.readyState !== 'open') throw new DOMException('연결이 열리지 않았다', 'InvalidStateError');
      const event = JSON.parse(text);
      sent.push(event);
      if (event.type === 'session.close') setTimeout(() => this.receive({type: 'session.closed'}));
    }
    receive(event) {
      if (this.readyState !== 'open') return;
      if (event.type.includes('output_transcript')) loudUntil = performance.now() + LOUD_MS;
      if (event.type.includes('input_transcript')) loudUntil = 0;
      this.dispatchEvent(new MessageEvent('message', {data: JSON.stringify(event)}));
    }
    close() {
      if (this.readyState === 'closed') return;
      this.readyState = 'closed';
      setTimeout(() => this.dispatchEvent(new Event('close')));
    }
  }

  class Peer extends EventTarget {
    connectionState = 'new';
    iceGatheringState = 'complete';
    localDescription = null;
    remoteDescription = null;
    channel = null;
    constructor() { super(); peers.push(this); }
    addTrack(track) { return {track}; }
    createDataChannel() { this.channel = new Channel(); return this.channel; }
    async createOffer() { return {type: 'offer', sdp: 'v=0\\r\\no=- 1 1 IN IP4 127.0.0.1\\r\\ns=-\\r\\nt=0 0\\r\\n'}; }
    async setLocalDescription(value) { this.localDescription = value; }
    async setRemoteDescription(value) {
      this.remoteDescription = value;
      setTimeout(() => {
        if (this.connectionState === 'closed') return;
        this.connectionState = 'connected';
        this.dispatchEvent(new Event('connectionstatechange'));
        this.dispatchEvent(Object.assign(new Event('track'), {track: new Track()}));
        this.channel?.open();
      });
    }
    close() { this.connectionState = 'closed'; this.channel?.close(); }
  }

  const node = (extra = {}) => ({connect: (next) => next, disconnect() {}, ...extra});
  class Context extends EventTarget {
    constructor({sampleRate = 48000} = {}) {
      super();
      Object.assign(this, {sampleRate, destination: node(), state: navigator.userActivation.isActive ? 'running' : 'suspended'});
      contexts.push(this);
    }
    change(state) {
      if (this.state === 'closed') throw new DOMException('이미 닫혔다', 'InvalidStateError');
      this.state = state;
      this.dispatchEvent(new Event('statechange'));
    }
    async resume() { this.change('running'); }
    async suspend() { this.change('suspended'); }
    async close() { this.change('closed'); }
    createMediaStreamSource() { return node(); }
    createChannelMerger() { return node(); }
    createScriptProcessor() { return node({onaudioprocess: null}); }
    createGain() { return node({gain: {value: 1}}); }
    createAnalyser() {
      return Object.assign({
        fftSize: 2048,
        get frequencyBinCount() { return this.fftSize / 2; },
        getByteTimeDomainData(samples) { samples.fill(performance.now() < loudUntil ? 168 : 128); },
      }, node());
    }
  }

  class Player {
    autoplay = false;
    muted = false;
    srcObject = null;
    async play() {}
    pause() {}
  }

  MediaDevices.prototype.getUserMedia = async () => {
    const track = new Track();
    microphones.push(track);
    return new Stream([track]);
  };
  Object.assign(window, {MediaStream: Stream, RTCPeerConnection: Peer, AudioContext: Context, Audio: Player});

  const live = () => microphones.filter((track) => track.readyState === 'live');
  Object.defineProperty(window, '__hejoVoice', {value: {
    sent,
    state: () => ({
      peers: peers.filter((peer) => peer.connectionState !== 'closed').length,
      live_tracks: live().length,
      contexts: contexts.filter((context) => context.state !== 'closed').length,
    }),
    microphones: () => live().map((track) => track.enabled),
    channel: () => peers.map((peer) => peer.channel).findLast((channel) => channel?.readyState === 'open') ?? null,
    quiet() { loudUntil = 0; },
  }});
})();"""

# 화면에 보이는 요소만 고른다. 숨긴 요소의 글이나 버튼으로 통과하지 않게 한다.
_VISIBLE = """
const visible = (el) => {
  const box = el.getBoundingClientRect();
  return box.width > 0 && box.height > 0 && el.checkVisibility({visibilityProperty: true, opacityProperty: true});
};
const found = [...document.querySelectorAll(selector)].filter(visible);
"""

_PRESSABLE = ("button, a[href], summary, select, input[type=button], input[type=submit], input[type=checkbox], input[type=radio], "
              "[role=button], [role=switch], [role=tab], [role=option], [role^=menuitem]")
_BUTTONS = """found.filter((el) => {
  if (el.closest('[inert]')) return false;
  const box = el.getBoundingClientRect();
  const x = box.x + box.width / 2, y = box.y + box.height / 2;
  const hit = document.elementFromPoint(x, y);
  if (hit && el.contains(hit)) return true;
  for (let node = el.parentElement; node; node = node.parentElement) {
    const {overflowX, overflowY} = getComputedStyle(node), clip = node.getBoundingClientRect();
    const isAside = overflowX !== 'visible' && (x < clip.left || x > clip.right);
    const isAway = overflowY !== 'visible' && (y < clip.top || y > clip.bottom);
    const scrolls = (overflow, size, room) => (overflow === 'auto' || overflow === 'scroll') && size > room;
    if (isAside || isAway) {
      return (!isAside || scrolls(overflowX, node.scrollWidth, node.clientWidth))
        && (!isAway || scrolls(overflowY, node.scrollHeight, node.clientHeight));
    }
  }
  return false;
}).map((el) => {
  const {testid = null, ...data} = el.dataset;
  return {
    testid,
    name: el.getAttribute('aria-label') || el.innerText.trim() || el.title,
    data: Object.fromEntries(Object.entries(data).map(([key, value]) => [key.replace(/[A-Z]/g, (char) => `_${char.toLowerCase()}`), value])),
    disabled: el.disabled === true || el.getAttribute('aria-disabled') === 'true',
  };
})"""

# 아이콘이 아닌 SVG. 웹앱의 `icon()`은 템플릿의 그림에 aria-hidden만 더한다.
_STRANGE_SVG = """(() => {
  const plain = (svg) => {
    const copy = svg.cloneNode(true);
    for (const name of ['aria-hidden', 'class']) copy.removeAttribute(name);
    return copy;
  };
  const icons = new Map([...document.getElementById('icons')?.content.querySelectorAll('svg[data-icon]') ?? []]
    .map((svg) => [svg.dataset.icon, plain(svg)]));
  return [...document.querySelectorAll('svg')].filter((svg) => !icons.get(svg.dataset.icon)?.isEqualNode(plain(svg)))
    .map((svg) => svg.outerHTML.slice(0, 200));
})()"""


# 마지막 프레임 뒤에 멈춘 채 끝날 수 있으므로 지금까지의 간격도 센다.
_FRAMES_STOP = """(() => {
  const {marks} = window.__hejoFrames;
  window.__hejoFrames.isOn = false;
  const gaps = [...marks.slice(1), performance.now()].map((at, index) => at - marks[index]);
  const over = (ms) => gaps.filter((gap) => gap > ms).length;
  return {count: marks.length, longest_ms: Math.max(...gaps), over_34: over(34), stalls_50: over(50)};
})()"""


class Page:
    def __init__(self, cdp: Cdp, session: str, origin: str, shots: Path | None, context: str | None = None) -> None:
        self._cdp, self._session, self._origin, self._shots, self._context = cdp, session, origin, shots, context
        self.exceptions: list[str] = []       # 붙어 있는 서비스 워커의 것도 함께 모은다
        self.console: list[str] = []          # 제품 코드는 console을 쓰지 않는다
        self.browser_errors: list[str] = []   # CSP 위반 등. 실패한 응답을 알리는 network 줄은 뺀다(장애 시험의 정상 결과)
        self.external: list[str] = []
        self.choosers = 0                     # 파일 고르기가 열린 횟수. 창은 뜨지 않는다
        self._chooser: int | None = None      # 마지막 파일 고르기를 연 입력칸
        self._phone = _Phone()
        self._phone_script: str | None = None
        self._answering: set[asyncio.Task] = set()
        self._registrations: dict[str, str] = {}  # 서비스 워커 등록: scope → id
        self._workers: dict[str, str] = {}        # 붙어 있는 서비스 워커: target → 세션

    async def call(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        return await self._cdp.call(method, params, self._session)

    def _event(self, method: str, params: dict[str, Any], session: str | None = None) -> None:
        if method == "Runtime.bindingCalled" and params["name"] == "__hejoAsk":
            task = asyncio.create_task(self._reply(session or self._session, params))
            self._answering.add(task)
            task.add_done_callback(self._answering.discard)
        elif method == "Runtime.exceptionThrown":
            details = params["exceptionDetails"]
            self.exceptions.append(details.get("exception", {}).get("description") or details["text"])
        elif method == "Runtime.consoleAPICalled":
            self.console.append(" ".join(str(a.get("value", a.get("description"))) for a in params["args"]))
        elif method == "Log.entryAdded":
            entry = params["entry"]
            if entry["level"] == "error" and entry["source"] != "network":
                self.browser_errors.append(entry["text"])
        elif method == "Network.requestWillBeSent":
            url = params["request"]["url"]
            if not url.startswith((self._origin + "/", "about:")):
                self.external.append(url)
        elif method == "Page.fileChooserOpened":
            self.choosers += 1
            self._chooser = params.get("backendNodeId")
        elif method == "ServiceWorker.workerRegistrationUpdated":
            for item in params["registrations"]:
                if item["isDeleted"]:
                    self._registrations.pop(item["scopeURL"], None)
                else:
                    self._registrations[item["scopeURL"]] = item["registrationId"]

    async def _reply(self, session: str, params: dict[str, Any]) -> None:
        question = json.loads(params["payload"])
        error = value = None
        try:
            value = self._phone.answer(question["op"], question["value"])
        except _Refused as refused:
            error = refused.args
        with contextlib.suppress(RuntimeError, ConnectionError, TimeoutError):  # 묻고 나서 닫힌 문서
            if question["op"] == "permission":
                await self._install_phone()  # 다음에 열 문서는 바뀐 권한으로 시작한다
            await self._cdp.call("Runtime.evaluate", {
                "expression": f"__hejo.reply({question['id']}, {json.dumps(error)}, {json.dumps(value)})",
                "contextId": params["executionContextId"],
            }, session)

    async def _inject(self, source: str) -> str:
        """앞으로 여는 문서마다 먼저 실행한다."""
        return (await self.call("Page.addScriptToEvaluateOnNewDocument", {"source": source}))["identifier"]

    async def start(self) -> None:
        self._cdp.listen(self._session, self._event)
        for domain in ("Page", "Runtime", "Network", "Log"):
            await self.call(f"{domain}.enable")
        await self.resize(HEIGHT)
        await self.call("Emulation.setTouchEmulationEnabled", {"enabled": True, "maxTouchPoints": 5})
        await self.call("Emulation.setSafeAreaInsetsOverride", {"insets": SAFE_AREA})
        await self.color_scheme("dark")
        await self.call("Page.setInterceptFileChooserDialog", {"enabled": True})
        await self.call("Runtime.addBinding", {"name": "__hejoAsk"})
        await self._inject("""
            window.__violations = [];
            document.addEventListener('securitypolicyviolation', (e) => window.__violations.push(e.violatedDirective + ' ' + e.blockedURI));
        """)
        await self._inject(_BRIDGE + _CLIPBOARD)

    async def resize(self, height: int) -> None:
        await self.call("Emulation.setDeviceMetricsOverride", {"width": WIDTH, "height": height, "deviceScaleFactor": 3, "mobile": True})

    async def color_scheme(self, name: str) -> None:
        await self.call("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": name}]})

    async def goto(self, url: str) -> None:
        result = await self.call("Page.navigate", {"url": url})
        assert not result.get("errorText"), result

    async def evaluate(self, expression: str) -> Any:
        return await self._evaluate(expression, self._session)

    async def _evaluate(self, expression: str, session: str) -> Any:
        reply = await self._cdp.call("Runtime.evaluate", {"expression": expression, "returnByValue": True, "awaitPromise": True}, session)
        if "exceptionDetails" in reply:
            details = reply["exceptionDetails"]
            raise AssertionError(details.get("exception", {}).get("description") or details["text"])
        return reply["result"].get("value")

    # -- 기다리기 -------------------------------------------------------------------------------------------------
    async def until(self, check: Callable[[], Awaitable[Any]], what: str, timeout: float = 10) -> Any:
        """`check`가 참인 값을 줄 때까지 되묻고 그 값을 돌려준다."""
        deadline = time.monotonic() + timeout
        while True:
            value = await check()
            if value:
                return value
            if time.monotonic() > deadline:
                raise AssertionError(f"{timeout}초 안에 되지 않았다: {what}\n--- 화면 글 ---\n{await self.evaluate('document.body.innerText')}")
            await asyncio.sleep(POLL_SECONDS)

    async def _find(self, selector: str, expression: str) -> Any:
        return await self.evaluate(f"(() => {{ const selector = {json.dumps(selector)}; {_VISIBLE} return {expression}; }})()")

    async def texts(self, selector: str) -> list[str]:
        return await self._find(selector, "found.map((el) => el.innerText.trim())")

    async def count(self, selector: str) -> int:
        return await self._find(selector, "found.length")

    async def attrs(self, selector: str, name: str) -> list[str | None]:
        return await self._find(selector, f"found.map((el) => el.getAttribute({json.dumps(name)}))")

    async def box(self, selector: str) -> dict[str, float]:
        """화면에 보이는 첫 요소의 자리(배치 뷰포트 기준)."""
        await self.shows(selector)
        return await self._find(selector, "found[0].getBoundingClientRect().toJSON()")

    async def value(self, selector: str) -> str:
        return await self._find(selector, "found[0]?.value ?? null")

    async def buttons(self) -> list[Button]:
        """지금 누를 수 있는 것. 가려진 것과 `inert` 안은 빼고, 밀면 보이는 것과 잠긴 것은 넣는다."""
        return [Button(**item) for item in await self._find(_PRESSABLE, _BUTTONS)]

    async def shows(self, selector: str, text: str | None = None, timeout: float = 10) -> None:
        async def check() -> bool:
            texts = await self.texts(selector)
            return bool(texts) if text is None else any(text in item for item in texts)

        await self.until(check, f"{selector} 보임" + (f" ({text!r})" if text else ""), timeout)

    async def gone(self, selector: str, timeout: float = 10) -> None:
        async def check() -> bool:
            return await self.count(selector) == 0

        await self.until(check, f"{selector} 사라짐", timeout)

    # -- 조작 ----------------------------------------------------------------------------------------------------
    async def _point(self, selector: str, text: str | None = None) -> list[float]:
        """눌릴 수 있을 때까지 기다린 가운데 자리. 움직이는 중에는 기다린다.

        자리는 새 프레임에서만 바뀌므로 프레임이 지난 뒤에 재고, 두 번 이어 같아야 한다. 막 시작한 애니메이션은 두 프레임 동안
        제자리에 있을 수 있어 끝이 있는 애니메이션이 남아 있는지도 본다.
        """
        previous: list[Any] = [None]
        wanted = "true" if text is None else f"el.innerText.includes({json.dumps(text)})"

        async def check() -> Any:
            point = await self._find(selector, f"""(async () => {{
                await new Promise((done) => {{ requestAnimationFrame(done); setTimeout(done, 100); }});
                const el = found.find((el) => {wanted});
                if (!el || el.disabled || el.closest('[inert]')) return null;
                if (document.getAnimations().some(({{playState, effect}}) => (
                    playState === 'running' && effect?.target?.contains(el) && effect.getComputedTiming().endTime !== Infinity))) return null;
                el.scrollIntoView({{block: 'nearest'}});
                const box = el.getBoundingClientRect();
                const x = box.x + box.width / 2, y = box.y + box.height / 2;
                const hit = document.elementFromPoint(x, y);
                return hit && el.contains(hit) ? [x, y] : null;
            }})()""")
            stable = point is not None and point == previous[0]
            previous[0] = point
            return point if stable else None

        return await self.until(check, f"{selector} 누를 수 있음" + (f" ({text!r})" if text else ""))

    async def _touch(self, kind: str, *point: float) -> None:
        points = [{"x": point[0], "y": point[1]}] if point else []
        await self.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": points})

    async def tap(self, selector: str, text: str | None = None) -> None:
        """눌릴 수 있을 때까지 기다렸다가 가운데를 손가락으로 누른다."""
        await self._touch("touchStart", *await self._point(selector, text))
        await self._touch("touchEnd")

    async def long_press(self, selector: str, ms: float = 600) -> None:
        await self._touch("touchStart", *await self._point(selector))
        await asyncio.sleep(ms / 1000)
        await self._touch("touchEnd")

    async def swipe(self, selector: str, dx: float, dy: float, ms: float = 200) -> None:
        """요소에 손가락을 대고 (dx, dy)만큼 밀고 뗀다. 길이 화면 안에 들도록 요소 안에서 반대쪽으로 물러난 자리에서 시작한다."""
        center = await self._point(selector)
        x, y = await self._find(selector, f"""(() => {{
            const box = found[0].getBoundingClientRect();
            const begin = (from, size, room, distance) => {{
                const low = Math.max(from, 0), high = Math.min(from + size, room), gap = Math.min(8, (high - low) / 4);
                return Math.min(Math.max((low + high - distance) / 2, low + gap), high - gap);
            }};
            const x = begin(box.x, box.width, innerWidth, {dx}), y = begin(box.y, box.height, innerHeight, {dy});
            return found[0].contains(document.elementFromPoint(x, y)) ? [x, y] : null;
        }})()""") or center
        loop = asyncio.get_running_loop()
        steps = max(2, round(ms / 16))
        await self._touch("touchStart", x, y)
        begin, moves = loop.time(), []
        for step in range(1, steps + 1):  # 화면이 바빠도 손가락은 제 빠르기로 움직인다. 처리됐다는 답은 나중에 모아 받는다
            await asyncio.sleep(max(0, begin + ms / 1000 * step / steps - loop.time()))
            moves.append(asyncio.create_task(self._touch("touchMove", x + dx * step / steps, y + dy * step / steps)))
        await asyncio.sleep(0)
        await asyncio.gather(*moves, self._touch("touchEnd"))

    async def _focus(self, selector: str) -> None:
        await self.tap(selector)

        async def focused() -> bool:
            return await self._find(selector, "found.includes(document.activeElement)")

        await self.until(focused, f"{selector} 초점")

    async def type(self, selector: str, text: str) -> None:
        """입력칸을 눌러 초점이 온 뒤 글을 넣는다. 있던 글 뒤에 붙는다."""
        await self._focus(selector)
        await self.call("Input.insertText", {"text": text})

    async def compose(self, selector: str, steps: Iterable[str], final: str) -> None:
        """한글 조합. `steps`는 조합 중인 글자(`ㅎ`, `하`, `한`), `final`은 확정한 글자다. 초점이 있으면 커서 자리를 그대로 쓴다."""
        if not await self._find(selector, "found.includes(document.activeElement)"):
            await self._focus(selector)
        for text in steps:
            end = len(text.encode("utf-16-le")) // 2
            await self.call("Input.imeSetComposition", {"text": text, "selectionStart": end, "selectionEnd": end})
        await self.call("Input.insertText", {"text": final})

    async def attach(self, selector: str, paths: Iterable[str | Path]) -> None:
        """파일을 고른다. 파일 입력칸이면 숨어 있어도 바로 넣고, 버튼이면 눌러서 열린 파일 고르기에 넣는다."""
        files = [str(Path(path).resolve(strict=True)) for path in paths]
        there = f"document.querySelector({json.dumps(selector)})"

        async def exists() -> bool:
            return await self.evaluate(f"{there} !== null")

        await self.until(exists, f"{selector} 있음")
        if await self.evaluate(f"{there}.type === 'file'"):
            where = {"objectId": (await self.call("Runtime.evaluate", {"expression": there}))["result"]["objectId"]}
        else:
            before = self.choosers
            await self.tap(selector)

            async def opened() -> bool:
                return self.choosers > before

            await self.until(opened, f"{selector} 파일 고르기")
            where = {"backendNodeId": self._chooser}
        await self.call("DOM.setFileInputFiles", {"files": files, **where})

    async def clipboard(self) -> str:
        """이 기기의 클립보드에 있는 글. 시험을 돌리는 컴퓨터의 클립보드와는 따로다."""
        return self._phone.clipboard

    async def _visibility(self, state: str) -> None:
        await self.evaluate(f"""((state) => {{
            if (document.visibilityState === state) return;
            Object.defineProperty(document, 'visibilityState', {{configurable: true, get: () => state}});
            Object.defineProperty(document, 'hidden', {{configurable: true, get: () => state === 'hidden'}});
            document.dispatchEvent(new Event('visibilitychange', {{bubbles: true}}));
        }})({json.dumps(state)})""")

    async def hide(self) -> None:
        """앱이 뒤로 갔다. 새 문서를 열면 다시 보이는 상태다."""
        await self._visibility("hidden")

    async def show(self) -> None:
        await self._visibility("visible")

    async def shot(self, name: str) -> None:
        if self._shots is None:
            return
        data = await self.call("Page.captureScreenshot", {"format": "png"})
        self._shots.mkdir(parents=True, exist_ok=True)
        (self._shots / f"{name}.png").write_bytes(base64.b64decode(data["data"]))

    # -- 부드러움 -------------------------------------------------------------------------------------------------
    async def slow_cpu(self, rate: float) -> None:
        """1이면 원래대로."""
        await self.call("Emulation.setCPUThrottlingRate", {"rate": rate})

    async def frames_start(self) -> None:
        """첫 프레임이 나온 뒤 돌아온다. `frames_stop`까지 문서를 옮기지 않는다."""
        await self.evaluate("""new Promise((resolve) => {
            const run = window.__hejoFrames = {isOn: true, marks: []};
            const tick = () => {
                if (!run.isOn) return;
                run.marks.push(performance.now());
                requestAnimationFrame(tick);
                resolve();
            };
            requestAnimationFrame(tick);
        })""")

    async def frames_stop(self) -> Frames:
        return Frames(**await self.evaluate(_FRAMES_STOP))

    # -- 홈 화면 앱과 알림 ------------------------------------------------------------------------------------------
    async def home_screen(self, subscription: dict[str, str], *, permission: str = "default") -> None:
        """홈 화면에 둔 웹앱으로 만든다. `subscription`은 `FakeApple.subscription()`의 값이고 이 기기가 등록할 때마다 받는다.

        `permission`: `default`면 물을 때 허용하고, `refuse`면 물을 때 거절한다. `granted`·`denied`는 이미 정해 둔 상태다.
        """
        assert permission in ("default", "granted", "denied", "refuse"), permission
        self._phone.device = subscription
        self._phone.refuses = permission == "refuse"
        self._phone.permission = "default" if self._phone.refuses else permission
        await self.call("ServiceWorker.enable")
        await self._install_phone()

    async def _install_phone(self) -> None:
        old, self._phone_script = self._phone_script, await self._inject(f"{_HOME_SCREEN}({json.dumps(self._phone.permission)});")
        if old is not None:
            await self.call("Page.removeScriptToEvaluateOnNewDocument", {"identifier": old})

    async def device_subscription(self) -> str | None:
        """이 기기에 남아 있는 등록의 주소. 페이지를 닫아 둔 동안에도 답한다."""
        return self._phone.device["endpoint"] if self._phone.key is not None else None

    async def badge(self) -> int:
        """앱 아이콘의 숫자."""
        return self._phone.badge

    async def _worker(self) -> str:
        """이 기기의 서비스 워커에 붙은 세션. 쉬고 있으면 깨운다. 붙어 있는 동안에는 쉬지 않는다."""
        async def running() -> str | None:
            targets = (await self._cdp.call("Target.getTargets"))["targetInfos"]
            found = [t["targetId"] for t in targets if t["type"] == "service_worker" and t["browserContextId"] == self._context]
            if not found:
                for scope in self._registrations:
                    await self.call("ServiceWorker.startWorker", {"scopeURL": scope})
            return found[-1] if found and self._registrations else None

        target = await self.until(running, "서비스 워커")
        if target not in self._workers:
            session = (await self._cdp.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
            self._cdp.listen(session, lambda method, params: self._event(method, params, session))
            await self._cdp.call("Runtime.enable", session=session)
            await self._cdp.call("Runtime.addBinding", {"name": "__hejoAsk"}, session)
            await self._evaluate(_WORKER, session)
            self._workers[target] = session
        return self._workers[target]

    async def push(self, payload: dict[str, Any] | str) -> None:
        """Apple이 전한 본문(`Sent.payload`)으로 서비스 워커의 push를 일으키고 워커가 일을 마칠 때까지 기다린다. 글이면 그대로 보낸다.

        알림을 표시하지 않으면 실패다(iOS는 그런 웹앱의 권한을 거둔다).
        """
        assert self._phone.key is not None, "이 기기에 등록이 없어 알림이 오지 않는다"
        session = await self._worker()
        before = {item["number"] for item in self._phone.notices}

        async def shown() -> bool:
            return any(item["number"] not in before for item in self._phone.notices)

        await self.call("ServiceWorker.deliverPushMessage", {
            "origin": self._origin, "registrationId": next(iter(self._registrations.values())),
            "data": payload if isinstance(payload, str) else json.dumps(payload, ensure_ascii=False),
        })
        await self.until(shown, "서비스 워커가 알림을 표시함", 5)
        await self._evaluate("__hejo.settled()", session)

    async def notifications(self) -> list[dict[str, Any]]:
        """이 기기에 떠 있는 알림."""
        return [{name: item[name] for name in ("tag", "title", "body", "data")} for item in self._phone.notices]

    async def press_notification(self, tag: str) -> None:
        """떠 있는 알림을 누른다. 앱이 뒤에 있으면 앞으로 오고, 닫혀 있으면 워커가 여는 주소로 연다."""
        notice = next((item for item in self._phone.notices if item["tag"] == tag), None)
        assert notice is not None, f"떠 있는 알림이 아니다: {tag} / {await self.notifications()}"
        await self.show()
        opened = await self._evaluate(f"__hejo.press({json.dumps(notice)})", await self._worker())
        self._phone.answer("close", notice["number"])
        for url in opened:
            await self.goto(url)

    # -- Face ID -------------------------------------------------------------------------------------------------
    async def face_id(self) -> str:
        """Face ID가 언제나 통과하는 기기로 만든다. passkey는 이 페이지의 가상 장치에만 생긴다. `over_https`의 임시 인증서도 받아들인다.

        장치 번호를 돌려준다. `WebAuthn.setUserVerified`에 이 번호를 주면 Face ID가 통과하지 못하는 기기가 된다.
        """
        await self.call("Security.setIgnoreCertificateErrors", {"ignore": True})
        await self.call("WebAuthn.enable")
        made = await self.call("WebAuthn.addVirtualAuthenticator", {"options": {
            "protocol": "ctap2", "transport": "internal", "hasResidentKey": True, "hasUserVerification": True, "isUserVerified": True}})
        return made["authenticatorId"]

    # -- 통화 ----------------------------------------------------------------------------------------------------
    async def fake_voice(self) -> None:
        """마이크·연결·소리를 가짜로 바꾼다. 마이크는 바로 허락되고, SDP 답을 받으면 연결되어 `session.started`가 온다."""
        await self._inject(_VOICE)

    async def voice_state(self) -> dict[str, int]:
        """지금 열려 있는 수: 연결(`peers`), 마이크(`live_tracks`), AudioContext(`contexts`)."""
        return await self.evaluate("__hejoVoice.state()")

    async def voice_event(self, event: dict[str, Any]) -> None:
        """서버가 데이터 채널로 보내는 것. `output_transcript.added`면 10초 동안 소리도 나고 `input_transcript.added`면 그친다."""
        async def connected() -> bool:
            return await self.evaluate("__hejoVoice.channel() !== null")

        await self.until(connected, "통화의 데이터 채널이 열림")
        await self.evaluate(f"__hejoVoice.channel().receive({json.dumps(event)})")

    async def voice_quiet(self) -> None:
        """헤드가 말을 마쳤다."""
        await self.evaluate("__hejoVoice.quiet()")

    async def voice_sent(self) -> list[dict[str, Any]]:
        """앱이 데이터 채널로 보낸 것들."""
        return await self.evaluate("__hejoVoice.sent")

    async def voice_microphones(self) -> list[bool]:
        """열려 있는 마이크마다 소리를 보내는지. 음소거면 False."""
        return await self.evaluate("__hejoVoice.microphones()")

    # -- 끝 확인 --------------------------------------------------------------------------------------------------
    async def assert_clean(self) -> None:
        """외부 요청·예외·콘솔·CSP 위반이 없고 관제실 해시 하나 외에는 브라우저 저장소가 비어 있다. 서비스 워커는 웹앱의 것 하나까지, SVG는 `#icons`의 그림만 된다."""
        stored = await self.evaluate("""(async () => ({
            local: Object.entries(localStorage).filter(([key, value]) =>
                key !== 'hejo.headTopic' || !/^[a-f0-9]{64}$/.test(value)).length, session: sessionStorage.length,
            databases: (await indexedDB.databases()).length, caches: (await caches.keys()).length, cookie: document.cookie,
            violations: window.__violations,
        }))()""")
        assert stored == {"local": 0, "session": 0, "databases": 0, "caches": 0, "cookie": "", "violations": []}
        workers = await self.evaluate("""navigator.serviceWorker.getRegistrations().then((all) => (
            all.map(({active, waiting, installing}) => (active ?? waiting ?? installing).scriptURL)))""")
        assert workers in ([], [self._origin + WORKER_PATH])
        assert await self.evaluate(_STRANGE_SVG) == []
        assert self.external == []
        assert self.exceptions == []
        assert self.console == []
        assert self.browser_errors == []


@asynccontextmanager
async def open_page(endpoint: str, origin: str) -> AsyncIterator[Page]:
    """새 브라우저 컨텍스트(쿠키·저장소가 비어 있음)의 페이지. `HEJO_WEBAPP_SHOTS` 폴더를 준 때만 캡처를 남긴다."""
    shots = os.environ.get("HEJO_WEBAPP_SHOTS")
    async with connect(endpoint, max_size=None, ping_interval=None) as socket:
        cdp = Cdp(socket)
        context = (await cdp.call("Target.createBrowserContext"))["browserContextId"]
        try:
            target = (await cdp.call("Target.createTarget", {"url": "about:blank", "browserContextId": context}))["targetId"]
            session = (await cdp.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
            page = Page(cdp, session, origin, Path(shots) if shots else None, context)
            await page.start()
            yield page
        finally:
            with contextlib.suppress(Exception):
                await cdp.call("Target.disposeBrowserContext", {"browserContextId": context})
            await cdp.close()


# -- 이 도구 자체의 시험 -------------------------------------------------------------------------------------------
_TEST_FOLDER = WORKER_PATH.removesuffix("sw.js")
_TEST_FILES = {
    "index.html": ("text/html", """<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<meta http-equiv="Content-Security-Policy" content="default-src 'self'; style-src 'unsafe-inline'"><title>시험</title>
<style>
  body { margin: 0; } button { height: 44px; }
  #list { height: 300px; overflow-y: auto; } #list p { height: 40px; margin: 0; } #file { display: none; }
  .slide { position: fixed; bottom: 0; animation: slide .25s ease-out; } @keyframes slide { from { transform: translateY(-300px); } }
  #cover { position: absolute; top: 0; right: 0; width: 120px; height: 44px; } #cover * { position: absolute; inset: 0; }
</style>
<template id="icons"><svg data-icon="plus" viewBox="0 0 24 24"><path d="M12 4.5v15"/></svg></template>
<button data-testid="enable">알림 켜기</button><button data-testid="copy" data-message-id="m1" aria-label="복사">⧉</button>
<button data-testid="locked" disabled>잠김</button><div inert><button data-testid="inert">비활성</button></div>
<div id="cover"><button data-testid="covered">가려짐</button><div></div></div>
<button data-testid="pick">파일</button><input id="file" type="file" multiple data-testid="file">
<textarea data-testid="field"></textarea><div id="icon"></div>
<div id="list" data-testid="list"></div><script type="module" src="./app.js"></script>"""),
    "app.js": ("text/javascript", """
const at = (name) => document.querySelector(`[data-testid="${name}"]`);
window.log = [];
for (let i = 0; i < 60; i += 1) at('list').append(Object.assign(document.createElement('p'), {textContent: `줄 ${i}`}));
const last = Object.assign(document.createElement('button'), {textContent: '끝'});
last.dataset.testid = 'last';
at('list').append(last);
const icon = document.importNode(document.getElementById('icons').content.firstElementChild, true);
icon.setAttribute('aria-hidden', 'true');
document.getElementById('icon').append(icon);
for (const name of ['compositionstart', 'compositionend', 'input']) {
  at('field').addEventListener(name, (event) => log.push([name, event.data, at('field').value]));
}
document.addEventListener('visibilitychange', () => log.push(document.visibilityState));
at('copy').addEventListener('click', () => navigator.clipboard.write([
  new ClipboardItem({'text/plain': new Promise((resolve) => setTimeout(resolve, 20, '늦게 온 글'))})]));
at('pick').addEventListener('click', () => at('file').click());
at('file').addEventListener('change', async () => { window.picked = await Promise.all([...at('file').files].map((file) => file.text())); });
at('list').addEventListener('touchstart', () => { window.touched = performance.now(); }, {passive: true});
at('list').addEventListener('touchend', () => { window.held = performance.now() - window.touched; });
at('enable').addEventListener('click', async () => {
  const permission = Notification.requestPermission();
  await navigator.serviceWorker.register('./sw.js');
  const {pushManager} = await navigator.serviceWorker.ready;
  window.answer = await permission;
  const key = Uint8Array.from({length: 65}, (_, i) => (i ? i : 4));
  const made = await pushManager.subscribe({userVisibleOnly: true, applicationServerKey: key}).catch((error) => error.name);
  window.made = made.endpoint ?? made;
});
navigator.serviceWorker.addEventListener('message', ({data, ports}) => { window.opened = data; ports[0].postMessage('받음'); });
"""),
    "sw.js": ("text/javascript", """
self.addEventListener('push', (event) => {
  const {id, title, body, badge} = event.data.json();
  if (title) event.waitUntil(registration.showNotification(title, {tag: id, body, data: {id}}).then(() => navigator.setAppBadge(badge)));
});
self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const {id} = event.notification.data;
    const [app] = await clients.matchAll({type: 'window', includeUncontrolled: true});
    if (!app) return clients.openWindow(`./index.html#${id}`);
    await app.focus().catch(() => {});
    const {port1, port2} = new MessageChannel();
    app.postMessage(id, [port2]);
    return new Promise((resolve) => { port1.onmessage = resolve; });
  })());
});
"""),
}


@asynccontextmanager
async def _test_site() -> AsyncIterator[str]:
    """`_TEST_FILES`만 내보내는 서버의 출처."""
    async def answer(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        with contextlib.suppress(ConnectionError, asyncio.IncompleteReadError):
            path = (await reader.readuntil(b"\r\n\r\n")).split(b" ")[1].decode().partition("?")[0]
            kind, text = _TEST_FILES.get(path.removeprefix(_TEST_FOLDER), (None, ""))
            head = f"HTTP/1.1 {200 if kind else 404} -\r\nContent-Type: {kind or 'text/plain'}; charset=utf-8\r\n"
            writer.write(f"{head}Content-Length: {len(text.encode())}\r\nConnection: close\r\n\r\n{text}".encode())
            await writer.drain()
        writer.close()

    async with await asyncio.start_server(answer, "127.0.0.1", 0) as server:
        yield f"http://127.0.0.1:{server.sockets[0].getsockname()[1]}"


async def _fails(work: Awaitable[Any]) -> bool:
    try:
        await work
    except AssertionError:
        return True
    return False


async def _check_input(page: Page, folder: Path) -> None:
    assert await _fails(page.evaluate("navigator.clipboard.writeText('누르지 않음')")) and await page.clipboard() == ""
    field = css("field")
    await page.type(field, "앞 ")
    await page.compose(field, ["ㅎ", "하", "한"], "한글")
    log = await page.evaluate("log.splice(0)")
    assert await page.value(field) == "앞 한글"
    names = [entry[0] for entry in log]
    assert names.count("compositionstart") == names.count("compositionend") == 1 and ["input", "하", "앞 하"] in log, log

    await page.tap(css("copy"))

    async def copied() -> bool:
        return await page.clipboard() == "늦게 온 글"

    await page.until(copied, "복사")

    paths = [folder / "하나.txt", folder / "둘.txt"]
    for path in paths:
        path.write_text(path.stem, encoding="utf-8")
    for selector, files in ((css("pick"), paths), (css("file"), paths[:1])):  # 버튼을 눌러서, 숨은 입력칸에 바로
        await page.evaluate("window.picked = null")
        await page.attach(selector, files)
        assert await page.until(lambda: page.evaluate("window.picked"), "고른 파일") == [path.stem for path in files]
    assert page.choosers == 1

    buttons = {button.testid: button for button in await page.buttons()}
    assert set(buttons) == {"enable", "copy", "locked", "pick", "last"}, buttons
    assert buttons["copy"] == Button("copy", "복사", {"message_id": "m1"}, False) and buttons["locked"].disabled


async def _check_touch(page: Page) -> None:
    for _ in range(5):  # 미끄러져 들어오는 버튼은 멈춘 뒤에 누른다
        await page.evaluate("""(() => {
            const button = Object.assign(document.createElement('button'), {className: 'slide', textContent: '들어옴'});
            button.dataset.testid = 'slide';
            button.addEventListener('click', () => button.remove());
            document.body.append(button);
        })()""")
        await page.tap(css("slide"))
        await page.gone(css("slide"), 1)

    rows = css("list")
    await page.swipe(rows, 0, -200)
    moved = await page.until(lambda: page.evaluate(f"document.querySelector({json.dumps(rows)}).scrollTop"), "밀어서 움직임")
    assert moved > 0
    await page.evaluate("window.held = 0")
    await page.long_press(rows, 600)
    held = await page.until(lambda: page.evaluate("window.held"), "길게 누름")
    assert 550 < held < 1500, held
    await page.hide()
    await page.hide()
    assert await page.evaluate("document.hidden")
    await page.show()
    assert await page.evaluate("log.splice(0)") == ["hidden", "visible"] and not await page.evaluate("document.hidden")


async def _check_frames(page: Page) -> None:
    pause = "(() => {{ const end = performance.now() + {}; while (performance.now() < end); }})()"
    await page.frames_start()
    await asyncio.sleep(0.5)
    calm = await page.frames_stop()
    assert calm.count > 10, calm
    for ms in (60, 300):  # 컴퓨터가 바빠 저절로 늦는 프레임과 헷갈리지 않게 긴 멈춤도 본다
        await page.frames_start()
        await asyncio.sleep(0.2)
        await page.evaluate(pause.format(ms))
        await asyncio.sleep(0.2)
        busy = await page.frames_stop()
        assert busy.longest_ms >= ms and busy.stalls_50 >= 1 and busy.over_34 >= 1, busy
        print(f"  {ms}ms 멈춤 {busy}")
    await page.frames_start()
    last = Frames(**await page.evaluate(f"({pause.format(300)}, {_FRAMES_STOP})"))  # 멈춘 채 끝나 뒤에 프레임이 없다
    assert last.longest_ms >= 300 and last.stalls_50 >= 1, last
    spin = "(() => { const start = performance.now(); let n = 0; while (n < 2e7) n += 1; return performance.now() - start; })()"
    await page.evaluate(spin)
    fast = await page.evaluate(spin)
    await page.slow_cpu(4)
    slow = await page.evaluate(spin)
    await page.slow_cpu(1)
    assert slow > fast * 2, (fast, slow)
    print(f"  가만히 {calm}\n  CPU 4배 느리게 {fast:.0f}ms → {slow:.0f}ms")


async def _check_phone(page: Page, other: Page, url: str) -> None:
    notice = {"id": "completed:msg_1", "title": "mira · 답이 끝났어요", "body": "대화를 열어 확인하세요", "badge": 2}
    device = {"endpoint": "https://web.push.apple.com/example-1", "p256dh": "BAAA", "auth": "AAAA"}
    await page.home_screen(device)
    await other.home_screen({**device, "endpoint": "https://web.push.apple.com/example-2"}, permission="refuse")
    for one in (page, other):
        await one.goto(url)
        await one.shows(css("enable"))
        assert await one.evaluate("[Notification.permission, navigator.standalone, matchMedia('(display-mode: standalone)').matches]") == [
            "default", True, True]
        assert await one.evaluate("Notification.requestPermission()") == "denied"  # 누름 밖에서 물었다
        assert await one.device_subscription() is None and await _fails(one.push(notice))
        await one.tap(css("enable"))
        await one.until(lambda: one.evaluate("window.made"), "등록 결과")
    assert await other.evaluate("[answer, made]") == ["denied", "NotAllowedError"] and await other.device_subscription() is None
    assert await page.evaluate("[answer, made]") == ["granted", device["endpoint"]]

    await page.goto(url + "?again")
    await page.until(lambda: page.evaluate("location.search === '?again' && 'log' in window"), "새 문서")
    kept = await page.evaluate("""navigator.serviceWorker.ready.then(({pushManager}) => pushManager.getSubscription()).then((found) => [
        found.endpoint, new Uint8Array(found.options.applicationServerKey).length, found.toJSON().keys.auth, Notification.permission])""")
    assert kept == [device["endpoint"], 65, "AAAA", "granted"]

    await page.hide()
    await page.push(notice)
    await page.push(notice)  # 같은 번호는 하나로 남는다
    assert await page.notifications() == [
        {"tag": notice["id"], "title": notice["title"], "body": notice["body"], "data": {"id": notice["id"]}}] and await page.badge() == 2
    await page.press_notification(notice["id"])
    assert await page.evaluate("[window.opened, document.visibilityState]") == [notice["id"], "visible"]
    assert await page.notifications() == []

    await page.goto("about:blank")  # 앱을 닫아 두었다
    assert await page.device_subscription() == device["endpoint"]
    await page.push(notice)
    await page.press_notification(notice["id"])
    await page.shows(css("enable"))
    assert await page.evaluate("location.hash") == "#" + notice["id"]
    assert await _fails(page.push({"id": "no-title"}))  # 표시하지 않는 워커를 잡는다
    assert await page.evaluate(
        "navigator.serviceWorker.ready.then(({pushManager}) => pushManager.getSubscription()).then((found) => found.unsubscribe())") is True
    assert await page.device_subscription() is None


async def _check_voice(page: Page, url: str) -> None:
    await page.fake_voice()
    await page.goto(url)
    await page.shows(css("enable"))
    assert await page.voice_state() == {"peers": 0, "live_tracks": 0, "contexts": 0}
    await page.evaluate("""(async () => {
        window.heard = [];
        const peer = window.peer = new RTCPeerConnection();
        const context = window.context = new AudioContext();
        window.microphone = await navigator.mediaDevices.getUserMedia({audio: true});
        for (const track of microphone.getAudioTracks()) peer.addTrack(track, microphone);
        const channel = window.channel = peer.createDataChannel('oai-events');
        channel.addEventListener('message', ({data}) => heard.push(JSON.parse(data).type));
        peer.addEventListener('track', ({track}) => { new Audio().srcObject = new MediaStream([track]); });
        window.level = () => {
            const analyser = context.createAnalyser(), samples = new Uint8Array(analyser.frequencyBinCount);
            analyser.getByteTimeDomainData(samples);
            return Math.max(...samples) - 128;
        };
        await peer.setLocalDescription(await peer.createOffer());
        await peer.setRemoteDescription({type: 'answer', sdp: 'v=0'});
    })()""")
    await page.voice_event({"type": "output_transcript.added", "item": {"text": "네"}})
    assert await page.voice_state() == {"peers": 1, "live_tracks": 1, "contexts": 1}
    assert await page.evaluate("[heard, level() > 6]") == [["session.started", "output_transcript.added"], True]
    await page.voice_quiet()
    assert await page.evaluate("level()") == 0 and await page.voice_microphones() == [True]
    await page.evaluate("""(async () => {
        channel.send(JSON.stringify({type: 'session.close'}));
        await new Promise((resolve) => { setTimeout(resolve, 20); });
        for (const track of microphone.getTracks()) track.stop();
        await context.close();
        peer.close();
    })()""")
    assert await page.voice_state() == {"peers": 0, "live_tracks": 0, "contexts": 0}
    assert await page.voice_sent() == [{"type": "session.close"}] and await page.evaluate("heard.at(-1)") == "session.closed"


async def _check_clean(page: Page) -> None:
    await page.assert_clean()
    add = "document.body.insertAdjacentHTML('beforeend', {})"
    for svg in ('<svg id="odd"></svg>', '<svg id="odd" data-icon="plus" viewBox="0 0 24 24"><path d="M0 0"/></svg>'):
        await page.evaluate(add.format(json.dumps(svg)))
        assert await _fails(page.assert_clean())
        await page.evaluate("document.getElementById('odd').remove()")
    await page.assert_clean()


async def _self_test(executable: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="hejo-webapp-cdp-") as name, launch(executable, Path(name)) as endpoint:
        async with _test_site() as origin, open_page(endpoint, origin) as page, open_page(endpoint, origin) as other:
            url = f"{origin}{_TEST_FOLDER}index.html"
            await page.goto(url)
            await page.shows(css("last"))
            for title, check in (
                ("조합 입력·클립보드·파일·버튼 찾기", lambda: _check_input(page, Path(name))),
                ("밀기·길게 누르기·숨기기", lambda: _check_touch(page)),
                ("프레임 재기", lambda: _check_frames(page)),
                ("등록·알림·알림 누름", lambda: _check_phone(page, other, url)),
                ("통화", lambda: _check_voice(page, url)),
                ("끝 확인", lambda: _check_clean(page)),
            ):
                start = time.monotonic()
                await check()
                print(f"통과 {title} ({time.monotonic() - start:.2f}초)", flush=True)


if __name__ == "__main__":
    asyncio.run(_self_test(Path(os.environ["HEJO_TEST_BROWSER"])))
