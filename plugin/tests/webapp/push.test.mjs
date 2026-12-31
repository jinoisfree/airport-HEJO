import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { ApiError } from '../../dashboard/webapp/js/api.js';
import { createSseParser } from '../../dashboard/webapp/js/events.js';
import { KINDS, bannerOf, createPush, noticeOf } from '../../dashboard/webapp/js/push.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { clearPrivate, createStore } from '../../dashboard/webapp/js/store.js';
import { createUi } from '../../dashboard/webapp/js/ui.js';

const MAC = new URL('../../../apps/macos/HejoApp/Sources/HejoApp/', import.meta.url);
const PAGE = 'https://example.com/dashboard-plugins/hejo_app/webapp/index.html';
const SCOPE = PAGE.replace('index.html', '');
const START = Date.parse('2026-01-01T00:00:00Z');
const NONE = { id: null, kinds: null, rev: null };
const ENABLED_TEXT = '모든 종류의 알림을 켰어요. 필요 없는 종류는 아래에서 끄세요';

const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
const fail = (kind) => new ApiError({ kind });
const encode = (text) => Buffer.from(text).toString('base64url');

/** 계약 6절 '아이폰 알림'대로 답하는 서버. 여러 기기가 함께 쓴다. */
function createServer() {
  const server = {
    key: encode('server-key-1'), gate: 'key1.gate1', rows: [], serial: 0, gates: 1,
    pushKey: () => (server.key ? { public_key: server.key, gate: server.gate } : { public_key: null, gate: null }),
    putPush(body) {
      if ('gate' in body) {
        if (body.gate !== server.gate) return NONE;
        server.rows = server.rows.filter((row) => row.endpoint !== body.endpoint);
        const row = { id: `sub_${++server.serial}`, endpoint: body.endpoint, kinds: body.kinds, rev: 1 };
        server.rows.push(row);
        return answer(row);
      }
      const row = server.rows.find((item) => item.id === body.id);
      if (row && row.rev === body.rev) Object.assign(row, { kinds: body.kinds, rev: row.rev + 1 });
      return answer(row);
    },
    deletePush({ endpoint, all }) {
      const kept = all ? [] : server.rows.filter((row) => row.endpoint !== endpoint);
      const removed = server.rows.length - kept.length;
      server.rows = kept;
      if (all) server.gate = `key1.gate${++server.gates}`;
      return { removed };
    },
    pushPresence: ({ endpoint }) => answer(server.rows.find((row) => row.endpoint === endpoint)),
    pushTest: ({ id }) => (server.rows.some((row) => row.id === id) ? { sent: true, reason: null } : { sent: false, reason: 'unknown' }),
    /** 서명 열쇠를 바꾸고 다시 시작했다. 옛 열쇠의 등록은 지운다. */
    renewKey() {
      server.key = encode(`server-key-${++server.gates}`);
      server.gate = `key${server.gates}.gate`;
      server.rows = [];
    },
  };
  const answer = (row) => (row ? { id: row.id, kinds: [...row.kinds], rev: row.rev } : NONE);
  return server;
}

let devices = 0;
/** 등록을 하나만 갖는 아이폰. 앱을 닫아도 남는다. */
function createDevice({ permission = 'default', answer = 'granted' } = {}) {
  const name = `phone${++devices}`;
  const device = {
    permission, answer, subscription: null, made: 0, registered: 0, shown: [], badges: [], log: [], stubborn: 0,
    /** 전에 켜 둔 등록이 남은 상태로 만든다. */
    subscribed(server, kinds = KINDS) {
      device.permission = 'granted';
      device.subscription = device.make(server.key);
      server.putPush({ gate: server.gate, endpoint: device.subscription.endpoint, kinds: [...kinds] });
      return device;
    },
    make(key) {
      const endpoint = `https://web.push.apple.com/example-${name}-${++device.made}`;
      return {
        endpoint, key,
        toJSON: () => ({ endpoint, keys: { p256dh: `p-${device.made}`, auth: `a-${device.made}` } }),
        async unsubscribe() {
          device.log.push('unsubscribe');
          if (device.stubborn > 0) { device.stubborn -= 1; throw new Error('해제하지 못했다'); }
          if (device.subscription?.endpoint !== endpoint) return false;
          device.subscription = null;
          return true;
        },
      };
    },
  };
  return device;
}

/** 그 기기에서 앱을 연다. */
function openApp(server, device, { supported = true, installed = true, hash = '', visible = true, scope = SCOPE, connect = null, render = null } = {}) {
  const calls = [];
  const gates = {};
  const listeners = { document: {}, window: {}, container: {} };
  const listen = (group) => (type, fn) => { listeners[group][type] = fn; };
  const clock = { time: START, items: new Map(), next: 1 };
  const timers = {
    set: (fn, ms) => { clock.items.set(clock.next, { fn, at: clock.time + ms }); return clock.next++; },
    clear: (id) => clock.items.delete(id),
  };
  const registration = {
    scope,
    pushManager: {
      async getSubscription() {
        const found = device.subscription;
        const isLate = await env.wait('read');
        return isLate === 'old' ? found : device.subscription;
      },
      async subscribe({ userVisibleOnly, applicationServerKey }) {
        device.log.push('subscribe');
        assert.equal(userVisibleOnly, true);
        await env.wait('subscribe');
        device.subscription = device.make(encode(Buffer.from(applicationServerKey)));
        return device.subscription;
      },
    },
    async getNotifications() {
      await env.wait('notifications');
      return device.shown;
    },
  };
  const container = {
    ready: Promise.resolve(registration),
    async register(url) { device.registered += 1; device.log.push(`register ${url}`); return registration; },
    getRegistration: async () => (device.registered || device.subscription || device.shown.length ? registration : undefined),
    addEventListener: listen('container'),
  };
  const document = { visibilityState: visible ? 'visible' : 'hidden', addEventListener: listen('document') };
  const location = { href: PAGE + hash, pathname: new URL(PAGE).pathname, search: '', hash };
  const window = {
    document, location, addEventListener: listen('window'), matchMedia: () => ({ matches: installed }),
    history: { replaceState: (_state, _title, url) => { calls.push(['replaceState', url]); location.hash = ''; } },
    navigator: {
      setAppBadge: async (count) => { device.badges.push(count); }, clearAppBadge: async () => { device.badges.push(0); },
      ...(supported && { serviceWorker: container }),
    },
    ...(supported && {
      PushManager: class {},
      Notification: {
        get permission() { return device.permission; },
        requestPermission: () => {
          device.log.push('ask');
          return Promise.resolve().then(async () => { await env.wait('ask'); device.permission = device.answer; return device.permission; });
        },
      },
    }),
  };

  const store = createStore();
  const ui = createUi({ store, setTimeout: () => 0, clearTimeout: () => {} });
  const hooks = {};
  const fakeSession = {
    async request(call) {
      const { epoch } = store.get();
      const result = { ok: false, stale: false, value: null, error: null, events: [] };
      try {
        result.value = await call();
        result.ok = true;
      } catch (error) {
        result.error = { kind: error.kind, code: error.code };
      }
      result.stale = store.get().epoch !== epoch;
      return result;
    },
    closeArtifact: () => { calls.push(['closeArtifact']); store.update((state) => ({ ...state, artifact: null })); },
    openFromLink: (link) => calls.push(['openFromLink', link]),
    topicOf: (id) => store.get().recents.items.find((topic) => topic.id === id) ?? null,
  };
  for (const name of ['onEvent', 'onLive', 'onForget', 'onBeforeLogout']) fakeSession[name] = (fn) => { hooks[name] = fn; return () => {}; };

  const api = Object.fromEntries(['pushKey', 'putPush', 'deletePush', 'pushPresence', 'pushTest'].map((name) => [name, async (body) => {
    calls.push([name, body]);
    const gate = gates[name]?.shift();
    if (gate?.error) throw gate.error;
    if (gate?.before) await gate.before;
    const value = server[name](body);
    if (gate?.after) await gate.after;
    return gate?.lost ? Promise.reject(gate.lost) : value;
  }]));

  const session = connect ? connect({ store, api, calls }) : fakeSession;
  const push = createPush({ api, store, session, ui, window, now: () => clock.time, timers });
  const env = {
    push, store, ui, session, device, server, calls, clock, location, listeners,
    get state() { return store.get().push; },
    sent: (name) => calls.filter((call) => call[0] === name).map((call) => call[1]),
    count: (name) => env.sent(name).length,
    /** 다음 요청 하나의 답을 바꾼다. */
    next: (name, gate) => { (gates[name] ??= []).push(gate); },
    /** 다음 요청 하나를 붙잡는다. `where`가 before면 서버에 닿기 전이다. */
    hold(name, where = 'after') {
      let release;
      env.next(name, { [where]: new Promise((resolve) => { release = resolve; }) });
      return async (value) => { release(value); await settle(); };
    },
    wait: (name) => gates[name]?.shift()?.before,
    patch: async (values) => { store.update((state) => ({ ...state, ...values })); await new Promise((resolve) => { setTimeout(resolve, 2); }); await settle(); },
    async advance(ms) {
      const end = clock.time + ms;
      for (;;) {
        const due = [...clock.items].filter(([, item]) => item.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
        if (!due) break;
        clock.items.delete(due[0]);
        clock.time = due[1].at;
        due[1].fn();
        await settle();
      }
      clock.time = end;
    },
    async look(value) { document.visibilityState = value; listeners.document.visibilitychange(); await settle(); },
    async login() { await env.patch({ phase: 'ready', pendingInfo: { loaded: true, truncated: false } }); return env; },
    async live() { hooks.onLive(); await settle(); },
    emit: (type, data) => hooks.onEvent({ type, data }),
    /** session.js의 차례: 쿠키가 살아 있을 때 정리를 시작시키고, 기다리기 전에 상태부터 비운다. 돌려주는 값은 정리가 끝나는 때다. */
    async logout() {
      const cleaning = hooks.onBeforeLogout();
      await env.changeUser();
      return { cleaning };
    },
    async changeUser() { store.update(clearPrivate); hooks.onForget(); await settle(); },
    async enable() { await push.refresh(); await push.enable(); await settle(); return env; },
  };
  if (render) store.subscribe(render); // main.js에서 배너 화면은 push.start()보다 먼저 구독한다.
  push.start();
  return env;
}

const approval = (id, topicId = 't2', extra = {}) => ['approval.requested', {
  pending: { id, kind: 'approval', state: 'pending', profile: 'atlas', topic_id: topicId, flight_code: 'HJ108', command: '비밀 명령', created_at: '2026-01-01T00:00:00Z', ...extra },
}];
const completed = (id, topicId = 't2', extra = {}) => ['message.completed', {
  topic_id: topicId, delivery: { recipient_profile: 'atlas' },
  message: { id, topic_id: topicId, author_kind: 'agent', author_profile: 'atlas', state: 'completed', text: '비밀 답', card: null, completed_at: '2026-01-01T00:00:00Z', ...extra },
}];

/**
 * 고객 카드 → 알림 [kind, 제목, 본문]의 사례 표(계약 6절). test_push.py가 이 배열을 JSON으로 읽어 서버도 같은 표로 시험한다.
 * sections의 항목은 [badge·divider 또는 role, 글]이고, 모양이 어긋난 카드는 card에 그대로 적는다. topic은 주제 제목이고 없으면 '고객 A'다.
 */
const CARD_CASES = [
  {"name": "승인 대기", "next": ["승인", "거절", "의견", "종결"],
    "sections": [[["badge", "승인 대기"], ["caption", "인스타그램 DM · 고객 A"]], [["caption", "고객 (1개)"], ["body", "배송은 언제 시작되나요?"]],
      [["divider", null], ["caption", "보낼 답장"], ["body", "이틀 안에 보내요"]], [["caption", "근거: 배송 안내"]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 배송은 언제 시작되나요?"]},
  {"name": "못 보냄도 승인을 묻는다", "next": ["승인", "거절", "의견", "종결"],
    "sections": [[["badge", "못 보냄"], ["caption", "톡톡 · 고객 A"]], [["divider", null], ["caption", "보낼 답장"], ["body", "이틀 안에 보내요"]]],
    "want": ["approval", "atlas · 못 보냄", "고객 A: 톡톡 · 고객 A"]},
  {"name": "확인 필요", "next": ["의견", "종결"],
    "sections": [[["badge", "확인 필요"], ["caption", "14:02 · 인스타그램"]], [["caption", "고객 (2개)"], ["body", "단체도 되나요?"], ["divider", null], ["body", "열 명이에요"]],
      [["divider", null], ["caption", "질문"], ["heading", "단체 예약을 받을까요?"]]],
    "want": ["question", "atlas · 확인 필요", "고객 A: 단체도 되나요?"]},
  {"name": "고객 칸이 여러 구획으로 나뉨", "next": ["의견", "종결"],
    "sections": [[["badge", "확인 필요"], ["caption", "14:02 · 인스타그램"]],
      [["caption", "고객 (4개)"], ["body", "첫 글"], ["divider", null], ["body", "둘째 글"], ["divider", null], ["body", "셋째 글"]], [["divider", null], ["body", "넷째 글"]]],
    "want": ["question", "atlas · 확인 필요", "고객 A: 첫 글"]},
  {"name": "고객 칸의 이름만 구획 끝에 있음", "next": ["의견"],
    "sections": [[["badge", "확인 필요"], ["caption", "고객"]], [["body", "첫 글"]]], "want": ["question", "atlas · 확인 필요", "고객 A: 첫 글"]},
  {"name": "배운 원칙 보고는 소식이어도 의견을 묻는다", "next": ["학습승인", "학습거절", "의견"], "topic": "배운 원칙",
    "sections": [[["badge", "소식"], ["caption", "오늘 배운 원칙 2개"]]], "want": ["question", "atlas · 소식", "배운 원칙: 오늘 배운 원칙 2개"]},
  {"name": "소식", "next": [], "topic": "인스타그램 소식", "sections": [[["badge", "소식"], ["caption", "예약한 글을 올렸어"]]],
    "want": ["completed", "atlas · 소식", "인스타그램 소식: 예약한 글을 올렸어"]},
  {"name": "장애", "next": [], "topic": "인스타그램 소식", "sections": [[["badge", "장애"], ["caption", "새 글을 읽지 못하고 있어"]]],
    "want": ["failed", "atlas · 장애", "인스타그램 소식: 새 글을 읽지 못하고 있어"]},
  {"name": "상황을 고르는 단추만 있는 확인 필요", "next": ["오늘 상황 준비중"], "topic": "CCTV 알림", "sections": [[["badge", "확인 필요"], ["caption", "공연 준비가 보여"]]],
    "want": ["question", "atlas · 확인 필요", "CCTV 알림: 공연 준비가 보여"]},
  {"name": "새 초안 뒤에 늦게 온 못 보냄", "next": [], "sections": [[["badge", "못 보냄"], ["caption", "인스타그램"]], [["caption", "보낸 답장"], ["body", "답장"]]],
    "want": ["failed", "atlas · 못 보냄", "고객 A: 인스타그램"]},
  {"name": "보냄", "next": [], "sections": [[["badge", "보냄"], ["caption", "톡톡"]], [["caption", "보낸 답장"], ["body", "답장"]]], "want": null},
  {"name": "자동 전송", "next": [], "sections": [[["badge", "자동 전송"], ["caption", "톡톡"]]], "want": null},
  {"name": "거절함", "next": [], "sections": [[["badge", "거절함"], ["caption", "톡톡"]]], "want": null},
  {"name": "종결함", "next": [], "sections": [[["badge", "종결함"], ["caption", "톡톡"]]], "want": null},
  {"name": "직접 답장", "next": [], "sections": [[["badge", "직접 답장"], ["caption", "톡톡"]]], "want": null},
  {"name": "문의", "next": [], "sections": [[["badge", "문의"], ["caption", "톡톡"]], [["caption", "고객 (1개)"], ["body", "안녕하세요"]]], "want": null},
  {"name": "알림", "next": [], "sections": [[["badge", "알림"], ["caption", "톡톡"]]], "want": null},
  {"name": "카드가 없는 가져온 글", "card": null, "want": null},
  {"name": "버튼 글자는 정확히 같아야 한다", "next": ["승인 ", "학습승인", "의견 주기"], "sections": [[["badge", "문의"]]], "want": null},
  {"name": "표지 글자는 정확히 같아야 한다", "next": [], "sections": [[["badge", "소식 "], ["caption", "글"]]], "want": null},
  {"name": "객체에 본래 있는 이름의 표지", "next": [], "sections": [[["badge", "constructor"], ["caption", "글"]]], "want": null},
  {"name": "첫 표지만 본다", "next": [], "sections": [[["badge", "보냄"], ["badge", "소식"], ["caption", "글"]]], "want": null},
  {"name": "사장의 글", "message": {"author_kind": "user", "author_profile": null}, "next": ["승인"], "sections": [[["badge", "승인 대기"]]], "want": null},
  {"name": "전달이 있는 답", "message": {"delivery_id": "dlv_1"}, "next": ["승인"], "sections": [[["badge", "승인 대기"]]], "want": null},
  {"name": "next가 없음", "card": {"cards": [{"sections": [{"items": [{"kind": "badge", "text": "승인 대기"}]}]}]}, "want": null},
  {"name": "next가 없는 소식", "card": {"cards": [{"sections": [{"items": [{"kind": "badge", "text": "소식"}]}]}]}, "want": ["completed", "atlas · 소식", "고객 A"]},
  {"name": "next가 글", "card": {"cards": [], "next": "승인"}, "want": null},
  {"name": "next가 표", "card": {"cards": [], "next": {"승인": true}}, "want": null},
  {"name": "next에 글이 아닌 것이 섞임", "card": {"cards": [], "next": [null, 1, {"a": 1}, ["승인"], "의견"]}, "want": ["question", "atlas · 고객 카드", "고객 A"]},
  {"name": "카드가 글", "card": "승인", "want": null},
  {"name": "카드가 배열", "card": ["승인"], "want": null},
  {"name": "표지 없음", "next": ["승인"], "sections": [[["caption", "톡톡"]], [["caption", "고객 (1개)"], ["body", "안녕하세요"]]],
    "want": ["approval", "atlas · 고객 카드", "고객 A: 안녕하세요"]},
  {"name": "표지보다 앞의 설명은 쓰지 않는다", "next": ["승인"], "sections": [[["caption", "앞"], ["badge", "승인 대기"], ["caption", ""], ["caption", "뒤"]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 뒤"]},
  {"name": "고객 칸 없음", "next": ["승인"], "sections": [[["badge", "승인 대기"], ["caption", "톡톡"]], [["caption", "고객님께"], ["body", "답장"]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 톡톡"]},
  {"name": "앞부분 없음", "next": ["승인"], "sections": [[["badge", "승인 대기"]], [["body", "답장"]]], "want": ["approval", "atlas · 승인 대기", "고객 A"]},
  {"name": "주제 제목을 모름", "next": ["승인"], "topic": null, "sections": [[["badge", "승인 대기"], ["caption", "톡톡"]]], "want": ["approval", "atlas · 승인 대기", "톡톡"]},
  {"name": "둘 다 없음", "next": ["승인"], "topic": null, "sections": [], "want": ["approval", "atlas · 고객 카드", "대화를 열어 확인하세요"]},
  {"name": "모양이 어긋난 칸은 건너뛰고 읽은 만큼 넣는다", "topic": "고객 B",
    "card": {"next": ["승인"], "cards": [null, 7, "글", [], {"sections": "글"}, {"sections": [null, "글", {"items": {"kind": "badge"}},
      {"items": [null, 3, "글", {"kind": "badge"}, {"kind": "badge", "text": 5}, {"kind": "badge", "text": "못 보냄"}, {"role": "caption", "text": ["고객"]},
        {"role": ["caption"], "text": "글"}, {"kind": "text", "role": "caption", "text": "고객 ("}, {"kind": "text", "role": "body", "text": null},
        {"kind": "text", "role": "body", "text": " \n "}, {"kind": "text", "role": "body", "text": "안녕"}]}]}]},
    "want": ["approval", "atlas · 못 보냄", "고객 B: 안녕"]},
  {"name": "빈칸과 줄바꿈은 한 칸이 된다", "next": ["승인"],
    "sections": [[["badge", "승인\n대기"]], [["caption", "고객 (1개)"], ["body", "\n\u3000안녕하세요\r\n\n  예약\u00a0\u2028\u200b\u0085되나요?\t "]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 안녕하세요 예약 되나요?"]},
  {"name": "빈칸이 아닌 글자는 그대로 둔다", "next": ["승인"], "sections": [[["badge", "승인 대기"]], [["caption", "고객 (1개)"], ["body", "가\u001f나\ufeff다"]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 가\u001f나\ufeff다"]},
  {"name": "140자까지 넣고 이모지를 가르지 않는다", "next": ["승인"],
    "sections": [[["badge", "승인 대기"]], [["caption", "고객 (1개)"],
      ["body", "😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차가나다라마바사아자😀끝"]]],
    "want": ["approval", "atlas · 승인 대기", "고객 A: 😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차😀나다라마바사아자차가나다라마바사아자😀"]}
];

/** 고객 채널에서 가져온 글의 message.created. */
const imported = (id, card, topicId = 't2', extra = {}) => ['message.created', {
  topic_id: topicId, deliveries: [],
  message: { id, topic_id: topicId, author_kind: 'agent', author_profile: 'atlas', delivery_id: null, state: 'completed', text: '카드의 글', card, completed_at: '2026-01-01T00:00:00Z', ...extra },
}];
const itemOf = ([kind, text]) => (kind === 'badge' ? { kind, text } : kind === 'divider' ? { kind } : { kind: 'text', role: kind, text });
const cardOf = (label, next, sections = []) => ({
  cards: [{ type: 'composed', sections: [[['badge', label], ['caption', '톡톡']], ...sections].map((items) => ({ items: items.map(itemOf) })) }], next, markdown: '',
});

// ---- 문구 ----

test('종류와 문구, 조용한 답의 표시는 맥 원본과 같다', () => {
  const policy = readFileSync(new URL('Settings/Logic/NotificationPolicy.swift', MAC), 'utf8');
  // id 접두는 글자 그대로이거나 상수 이름이다. 상수는 원본에 적힌 값으로 푼다.
  const constants = new Map([...policy.matchAll(/static let (\w+) = "(\w+):"\n/g)].map(([, name, value]) => [name, value]));
  const found = [...policy.matchAll(/id: (?:"(\w+):"|(\w+)) \+[^)]*?title: "\\\([\w.]+\) · ([^"]+)",\s*body: (?:"([^"]+)"|pending\.flightCode)/g)]
    .map(([, literal, name, tail, body]) => ({ kind: literal ?? constants.get(name), tail, body }));
  assert.equal(found.length, 6);
  const schedules = found.filter((item) => item.kind === 'schedule');
  assert.deepEqual(schedules.map((item) => item.tail), ['예약 결과가 왔어요', '예약을 마치지 못했어요']);
  for (const [index, { tail, body }] of schedules.entries()) {
    const schedule = { profile: 'atlas', job_id: 'j1', name: '비밀 예약', ok: index === 0 };
    const { at: _, ...notice } = noticeOf({ type: 'message.created', data: completed('x', 't2', { schedule })[1] });
    assert.deepEqual(notice, { id: 'schedule:x', kind: index === 0 ? 'completed' : 'failed', title: `atlas · ${tail}`, body, topicId: 't2' });
  }
  const answers = found.filter((item) => item.kind !== 'schedule');
  for (const { kind, tail, body } of answers) {
    const [type, data] = kind === 'approval' ? approval('x') : kind === 'question' ? ['question.requested', approval('x')[1]] : completed('x', 't2', { state: kind });
    const { at: _, ...notice } = noticeOf({ type, data });
    assert.deepEqual(notice, { id: `${kind}:x`, kind, title: `atlas · ${tail}`, body: body ?? 'HJ108', topicId: 't2' });
  }
  assert.deepEqual([...KINDS].sort(), answers.map((item) => item.kind).sort());

  const silent = readFileSync(new URL('Terminal/Logic/SilentReply.swift', MAC), 'utf8');
  const markers = JSON.parse(`[${/markers: Set<String> = \[([^\n]+)\]/.exec(silent)[1]}]`);
  assert.equal(markers.length, 4);
  for (const marker of markers) {
    assert.equal(noticeOf({ type: 'message.completed', data: completed('x', 't2', { text: ` ${marker.toUpperCase()}\n` })[1] }), null);
    assert.equal(noticeOf({ type: 'message.completed', data: completed('x', 't2', { text: `${marker} 다음 글` })[1] }).kind, 'completed');
    assert.equal(noticeOf({ type: 'message.completed', data: completed('x', 't2', { text: marker, state: 'failed' })[1] }).kind, 'failed');
    assert.equal(noticeOf({ type: 'message.completed', data: completed('x', 't2', { text: marker, card: {} })[1] }).kind, 'completed');
  }
});

test('알림거리가 아닌 것: 멈춘 답, 쓰는 중, 이미 끝난 허락, 다른 이벤트', () => {
  const events = [completed('x', 't2', { state: 'cancelled' }), completed('x', 't2', { state: 'streaming' }), approval('x', 't2', { state: 'resolved' }),
    ['message.created', completed('x')[1]], ['topic.updated', {}]];
  for (const [type, data] of events) assert.equal(noticeOf({ type, data }), null);
  assert.equal(noticeOf({ type: 'message.completed', data: completed('x', 't2', { author_profile: null })[1] }).title, 'atlas · 답이 끝났어요');
});

const waitingChoices = { choice_cards: [{ state: 'answered' }, { state: 'waiting', question: '비밀 질문' }, { state: 'waiting' }] };

test('대화·예약 고르기 카드는 글당 질문 하나만 알리고 주제와 카드 내용을 숨긴다', () => {
  const schedule = { name: '비밀 예약', profile: 'atlas', ok: true };
  for (const [type, data] of [completed('m1', 't2', waitingChoices), imported('m1', null, 't2', { schedule, ...waitingChoices })]) {
    assert.deepEqual(noticeOf({ type, data }, '비밀 제목'), {
      id: 'choice:m1', kind: 'question', title: 'atlas · 질문이 있어요', topicId: 't2',
      body: '대화를 열어 확인하세요', at: data.message.completed_at,
    });
    assert.equal(noticeOf({ type: type === 'message.created' ? 'message.completed' : 'message.created', data }), null);
    data.message.choice_cards = [{ state: 'expired' }, { state: 'stale' }, { state: 'answered' }];
    assert.equal(noticeOf({ type, data }), null);
  }
});

test('고객 카드는 사례 표대로 알린다', () => {
  for (const { name, message, next, sections, card, topic = '고객 A', want } of CARD_CASES) {
    const board = card === undefined ? { cards: [{ type: 'composed', sections: sections.map((items) => ({ items: items.map(itemOf) })) }], next, markdown: '' } : card;
    const [type, data] = imported('m1', board, 't2', message);
    const isAsking = Array.isArray(board?.next) && board.next.some((label) => label === '승인' || label === '의견');
    const expected = want && { id: 'card:m1', kind: want[0], title: want[1], body: want[2], topicId: 't2', at: '2026-01-01T00:00:00Z', isAsking };
    assert.deepEqual(noticeOf({ type, data }, topic), expected, name);
  }
});

// ---- 상태 표 ----

test('표 1: 서버가 알림을 쓸 수 없으면 등록을 양쪽 모두 둔다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  server.key = null;
  const env = await openApp(server, device).login();
  await env.push.refresh();
  assert.equal(env.state.available, false);
  assert.ok(device.subscription);
  assert.equal(server.rows.length, 1);

  // 줄까지 없어도 이 줄이 먼저다.
  server.rows = [];
  await env.advance(25000);
  assert.ok(device.subscription);
  assert.equal(env.state.lost, false);
  assert.equal(device.log.length, 0);

  // 고치면 그때 꺼짐이 된다.
  server.key = encode('server-key-1');
  await env.advance(25000);
  assert.equal(device.subscription, null);
  assert.equal(env.state.lost, true);
  assert.equal(env.count('putPush'), 0);
});

test('표 2: 아이폰 등록이 없으면 꺼짐이고 등록 확인을 보내지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice()).login();
  await env.push.refresh();
  await env.advance(60000);
  await env.look('hidden');
  await env.look('visible');
  await env.live();
  assert.deepEqual([env.state.enabled, env.state.available, env.state.checking, env.state.lost], [false, true, false, false]);
  assert.equal(env.count('pushPresence'), 0);
  assert.equal(env.device.registered, 0);
});

test('표 3: 양쪽에 있으면 켜짐이고 서버의 종류를 보인다. 다시 열어도 끈 종류는 꺼져 있다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server, ['approval', 'failed'])).login();
  assert.deepEqual([env.state.enabled, env.state.kinds], [true, ['approval', 'failed']]);
  assert.equal(env.count('putPush'), 0);
  assert.equal(env.device.log.length, 0);
});

test('표 4: 서버에 없으면 다시 등록하지 않고 해제한 뒤 한 번 알린다', async () => {
  const server = createServer();
  for (const when of ['앱을 열 때', '25초 확인', '종류 바꾸기']) {
    const device = createDevice().subscribed(server);
    const env = openApp(server, device);
    if (when === '앱을 열 때') server.rows = [];
    await env.login();
    server.rows = [];
    if (when === '25초 확인') await env.advance(25000);
    if (when === '종류 바꾸기') {
      await env.push.setKind('completed', false);
      const [body] = env.sent('putPush');
      assert.ok(body.id && !('gate' in body), when);
    }
    assert.equal(env.count('putPush'), when === '종류 바꾸기' ? 1 : 0, when);
    assert.equal(device.subscription, null, when);
    assert.equal(server.rows.length, 0, when);
    assert.deepEqual([env.state.enabled, env.state.kinds, bannerOf(env.state).title], [false, [], '알림이 꺼졌어요'], when);
    env.push.dismissBanner();
    await env.advance(60000);
    assert.equal(bannerOf(env.state), null, when);
    assert.ok(!device.log.includes('subscribe') && !device.log.includes('ask'), when);
  }
});

test('표 4: 해제에 실패해도 꺼짐이고 한 번만 알린다. 다음에 열 때 다시 밟는다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  server.rows = [];
  device.stubborn = Infinity;
  const env = await openApp(server, device).login();
  assert.equal(env.state.lost, true);
  env.push.dismissBanner();
  await env.advance(60000);
  assert.equal(env.state.lost, false);
  assert.equal(env.count('pushPresence'), 1);

  device.stubborn = 0;
  const again = await openApp(server, device).login();
  assert.equal(again.state.lost, true);
  assert.equal(device.subscription, null);
});

test('연결 실패·5xx·401·404는 아무것도 바꾸지 않고 다음에 다시 본다', async () => {
  for (const kind of ['network', 'server', 'unauthorized', 'not_found', 'plugin_off']) {
    const server = createServer();
    const device = createDevice().subscribed(server);
    const env = await openApp(server, device).login();
    server.rows = [];
    env.next('pushPresence', { error: fail(kind) });
    await env.advance(25000);
    assert.equal(env.state.enabled, true, kind);
    assert.ok(device.subscription, kind);
    await env.advance(25000);
    assert.equal(env.state.enabled, false, kind);
  }
});

test('아이폰 등록이 저절로 사라지면 조용히 꺼짐이 된다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  env.device.subscription = null;
  await env.advance(25000);
  assert.deepEqual([env.state.enabled, env.state.lost, env.count('pushPresence')], [false, false, 1]);
});

test('같은 출처의 다른 워커가 가진 등록은 건드리지 않는다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  const env = await openApp(server, device, { scope: 'https://example.com/' }).login();
  await env.advance(25000);
  await env.logout();
  assert.equal(env.count('pushPresence'), 0);
  assert.ok(device.subscription);
});

// ---- 켜기 ----

test('켜기: 누른 순간 묻고, 옛 등록을 해제한 뒤 지금 열쇠로 등록하고, 바로 보임을 알린다', async () => {
  const server = createServer();
  const device = createDevice();
  const env = await openApp(server, device).login();
  await env.push.refresh();
  device.subscription = device.make('옛 열쇠');
  const old = device.subscription.endpoint;
  const done = env.push.enable();
  assert.deepEqual(device.log, ['ask']); // 아직 아무것도 기다리지 않았다
  assert.equal(env.state.busy, 'enable');
  await done;
  assert.deepEqual(device.log, ['ask', 'register ./sw.js', 'unsubscribe', 'subscribe']);
  assert.equal(device.subscription.key, server.key);
  assert.notEqual(device.subscription.endpoint, old);
  assert.deepEqual(env.sent('putPush'), [{ gate: server.gate, endpoint: device.subscription.endpoint, p256dh: 'p-2', auth: 'a-2', kinds: [...KINDS] }]);
  assert.deepEqual([env.state.enabled, env.state.kinds, env.state.notice, env.state.busy, env.state.saving], [true, [...KINDS], ENABLED_TEXT, null, false]);
  assert.deepEqual(env.sent('pushPresence'), [{ endpoint: device.subscription.endpoint, visible: true }]);
});

test('켜기는 열쇠를 읽기 전에는 아무것도 하지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice()).login();
  await env.push.enable();
  const release = env.hold('pushKey');
  const reading = env.push.refresh();
  assert.equal(env.state.checking, true);
  await env.push.enable();
  assert.deepEqual(env.device.log, []);
  await release();
  await reading;
  assert.equal(env.state.checking, false);
});

test('열쇠를 읽지 못하면 알리고, 창이 열려 있는 동안 다시 읽는다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  env.ui.open('notify');
  env.next('pushKey', { error: fail('network') });
  await env.push.refresh();
  assert.ok(env.state.error && env.state.checking && env.state.available === null);
  await env.advance(5000);
  assert.deepEqual([env.state.error, env.state.checking, env.state.available], [null, false, true]);
});

test('거부하거나 고르지 않으면 등록 0회', async () => {
  for (const answer of ['denied', 'default']) {
    const server = createServer();
    const env = await openApp(server, createDevice({ answer })).login();
    await env.enable();
    assert.deepEqual(env.device.log, ['ask']);
    assert.equal(env.count('putPush'), 0);
    assert.deepEqual([env.state.permission, env.state.enabled, env.state.saving, Boolean(env.state.error)], [answer, false, false, answer === 'default']);
  }
});

test('켜기가 실패하거나 결과를 모르거나 거절되면 해제하고 열쇠를 다시 읽는다. 저절로 다시 하지 않는다', async () => {
  const cases = {
    '연결 실패': (env) => env.next('putPush', { error: fail('network') }),
    '응답을 잃음': (env) => env.next('putPush', { lost: fail('network') }),
    'gate가 바뀜': (env) => { env.server.gate = 'key1.other'; },
    '열쇠가 바뀜': (env) => env.server.renewKey(),
  };
  for (const [name, arrange] of Object.entries(cases)) {
    const env = await openApp(createServer(), createDevice()).login();
    await env.push.refresh();
    arrange(env);
    await env.push.enable();
    await env.advance(60000);
    assert.equal(env.device.subscription, null, name);
    assert.deepEqual([env.state.enabled, env.state.lost, env.state.checking, env.state.busy], [false, false, false, null], name);
    assert.ok(env.state.error, name);
    assert.deepEqual([env.count('putPush'), env.count('pushKey')], [1, 2], name);
    assert.equal(env.count('pushPresence'), 0, name);

    await env.push.enable(); // 사용자가 다시 누르면 된다.
    assert.equal(env.state.enabled, true, name);
    assert.equal(env.device.subscription.key, env.server.key, name);
  }
});

test('등록을 만드는 것은 켜기뿐이다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  const env = await openApp(server, device).login();
  await env.push.refresh();
  await env.push.setKind('completed', false);
  await env.push.test();
  await env.look('hidden');
  await env.look('visible');
  await env.live();
  await env.advance(120000);
  env.push.open('t1');
  await env.push.disableAll();
  await env.push.refresh();
  env.push.openBanner();
  await env.live();
  await env.advance(120000);
  assert.deepEqual([device.registered, device.log.filter((item) => item !== 'unsubscribe').length], [0, 0]);
  assert.ok(env.sent('putPush').every((body) => !('gate' in body)));
});

// ---- 끄기 ----

test('끄기: 서버가 느리거나 실패해도 아이폰은 바로 해제한다', async () => {
  const server = createServer();
  const env = await (await openApp(server, createDevice()).login()).enable();
  const { endpoint } = env.device.subscription;
  const release = env.hold('deletePush', 'before');
  const done = env.push.disable();
  await settle();
  assert.equal(env.device.subscription, null);
  assert.deepEqual([env.state.enabled, env.state.busy], [false, 'disable']);
  await release();
  await done;
  assert.deepEqual(env.sent('deletePush'), [{ endpoint }]);
  assert.deepEqual([server.rows.length, env.state.busy, env.state.error], [0, null, null]);

  await env.push.enable();
  env.next('deletePush', { error: fail('server') });
  await env.push.disable();
  assert.deepEqual([env.device.subscription, env.state.enabled, env.state.error], [null, false, null]);
});

test('끄기: 아이폰이 해제하지 못하면 설정 앱을 안내하고 다시 해 본다', async () => {
  for (const [name, serverFails] of [['서버는 지움', false], ['양쪽 모두 실패', true]]) {
    const env = await (await openApp(createServer(), createDevice()).login()).enable();
    env.device.stubborn = 2;
    if (serverFails) env.next('deletePush', { error: fail('server') });
    await env.push.disable();
    assert.equal(env.state.error, '알림을 끄지 못했어요. 설정 앱의 알림에서 HEJO를 꺼 주세요', name);
    assert.equal(env.state.enabled, serverFails, name);
    await env.advance(10000);
    assert.deepEqual([env.device.subscription, env.state.enabled, env.state.error, env.state.lost], [null, false, null, false], name);
  }
});

test('모든 기기 끄기: 서버가 답한 뒤에만 껐다고 말하고 gate를 다시 읽는다', async () => {
  const server = createServer();
  const env = await (await openApp(server, createDevice()).login()).enable();
  const before = env.count('pushKey');
  const release = env.hold('deletePush', 'before');
  const done = env.push.disableAll();
  await settle();
  assert.deepEqual([env.device.subscription, env.state.enabled, env.state.notice, env.state.busy], [null, false, null, 'all']);
  await release();
  await done;
  assert.deepEqual(env.sent('deletePush'), [{ all: true }]);
  assert.deepEqual([server.rows.length, env.state.notice, env.state.error, env.state.allFailed], [0, '모든 기기에서 껐어요', null, false]);
  assert.equal(env.count('pushKey'), before + 1);
  await env.push.enable();
  assert.equal(server.rows.length, 1);
});

test('모든 기기 끄기: 실패하거나 결과를 모르면 껐다고 말하지 않고 다시 시도하게 한다', async () => {
  for (const gate of [{ error: fail('server') }, { lost: fail('network') }]) {
    const env = await openApp(createServer(), createDevice()).login();
    env.next('deletePush', gate);
    await env.push.disableAll();
    assert.deepEqual([env.state.notice, env.state.error, env.state.allFailed], [null, '다른 기기의 알림을 끄지 못했어요', true]);
    await env.push.disableAll();
    assert.deepEqual([env.state.notice, env.state.error, env.state.allFailed], ['모든 기기에서 껐어요', null, false]);
  }
});

test('모든 기기 끄기는 알림을 쓸 수 없는 기기에서도 된다', async () => {
  const cases = [{ supported: false, installed: false }, { supported: false }, { installed: false }, { permission: 'denied' }, { keyless: true }];
  for (const { permission = 'default', keyless = false, ...options } of cases) {
    const server = createServer();
    createDevice().subscribed(server);
    if (keyless) server.key = null;
    const env = await openApp(server, createDevice({ permission }), options).login();
    await env.push.refresh();
    await env.push.disableAll();
    assert.deepEqual([server.rows.length, env.state.notice], [0, '모든 기기에서 껐어요']);
  }
});

// ---- 종류 ----

test('종류 두 개를 잇달아 끄면 둘 다 꺼진다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  const release = env.hold('putPush', 'before');
  const first = env.push.setKind('completed', false);
  const second = env.push.setKind('failed', false);
  assert.deepEqual(env.state.kinds, ['approval', 'question']); // 스위치는 바로 움직인다.
  await settle();
  assert.equal(env.count('putPush'), 1);
  await release();
  await Promise.all([first, second]);
  assert.deepEqual(env.sent('putPush').map(({ rev, kinds }) => [rev, kinds]), [[1, ['approval', 'question', 'failed']], [2, ['approval', 'question']]]);
  assert.deepEqual([server.rows[0].kinds, env.state.kinds, env.state.error, env.state.saving], [['approval', 'question'], ['approval', 'question'], null, false]);
});

test('종류를 모두 꺼도 등록은 남는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  for (const kind of KINDS) await env.push.setKind(kind, false);
  assert.deepEqual([env.state.enabled, env.state.kinds, server.rows[0].kinds], [true, [], []]);
});

test('종류를 저장하지 못했으면 알리고 서버의 값을 다시 보인다. 저절로 다시 보내지 않는다', async () => {
  const cases = {
    '보내지 못함': [{ error: fail('network') }, [...KINDS]],
    '응답을 잃음': [{ lost: fail('network') }, ['approval', 'question', 'failed']],
  };
  for (const [name, [gate, kinds]] of Object.entries(cases)) {
    const server = createServer();
    const env = await openApp(server, createDevice().subscribed(server)).login();
    env.next('putPush', gate);
    await env.push.setKind('completed', false);
    assert.ok(env.state.error, name);
    assert.deepEqual([env.state.kinds, env.count('putPush'), env.count('pushPresence')], [kinds, 1, 2], name);
  }
  // 다른 곳에서 먼저 바뀌어 rev가 다르면 저장된 값을 보인다.
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  Object.assign(server.rows[0], { rev: 5, kinds: ['question'] });
  await env.push.setKind('completed', false);
  assert.deepEqual([env.state.kinds, Boolean(env.state.error)], [['question'], true]);
});

// ---- 겹친 동작 ----

test('켜는 중에 도착한 id: null 답이 새 등록을 해제하지 않는다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  const env = await openApp(server, device).login();
  await env.push.refresh();
  server.rows = [];
  const answer = env.hold('pushPresence');
  await env.advance(25000);           // 옛 주소로 확인을 보냈다.
  const put = env.hold('putPush');
  const done = env.push.enable();
  await settle();
  const made = device.subscription.endpoint;
  await answer();                     // 등록을 보내는 중에 '없음'이 왔다.
  assert.equal(device.subscription.endpoint, made);
  await put();
  await done;
  assert.deepEqual([env.state.enabled, env.state.lost, device.subscription.endpoint], [true, false, made]);
});

test('옛 주소로 보낸 확인의 늦은 답은 켠 뒤에도 버린다', async () => {
  const server = createServer();
  const device = createDevice().subscribed(server);
  const env = await openApp(server, device).login();
  await env.push.refresh();
  server.rows = [];
  const answer = env.hold('pushPresence');
  await env.advance(25000);
  await env.push.enable();
  await answer();
  assert.deepEqual([env.state.enabled, env.state.lost, Boolean(device.subscription), server.rows.length], [true, false, true, 1]);
});

test('켜기가 끝나기 전에는 새 주소로 보임을 알리지 않는다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  await env.push.refresh();
  const put = env.hold('putPush');
  const done = env.push.enable();
  await settle();
  await env.advance(25000);
  await env.look('hidden');
  assert.equal(env.count('pushPresence'), 0);
  await put();
  await done;
  assert.deepEqual(env.sent('pushPresence').map((body) => body.visible), [false]); // 그사이 숨었다.
});

test('켜기 전에 시작한 확인이 늦어져도 방금 켠 알림을 끄거나 옛 주소로 되돌리지 않는다', async () => {
  for (const seen of ['new', 'old']) {
    const server = createServer();
    const device = createDevice().subscribed(server);
    const env = await openApp(server, device).login();
    await env.push.refresh();
    server.rows = [];
    const read = env.hold('read', 'before');
    await env.advance(25000);          // 확인이 이 기기의 등록을 읽는 중이다.
    const put = env.hold('putPush', 'before');
    const done = env.push.enable();
    await settle();
    if (seen === 'new') await read(seen); // 새 등록이 서버에 닿기 전에 읽혔다.
    await put();
    await done;
    if (seen === 'old') await read(seen); // 켠 뒤에야 옛 등록이 읽혔다.
    await env.advance(25000);
    assert.deepEqual([env.state.enabled, env.state.lost, Boolean(device.subscription), server.rows.length], [true, false, true, 1], seen);
    const { endpoint } = device.subscription;
    assert.ok(env.sent('pushPresence').slice(2).every((body) => body.endpoint === endpoint), seen);
  }
});

test('끄거나 다시 켜기 전에 보낸 확인의 늦은 답이 켜짐으로 되돌리지 않는다', async () => {
  for (const isAgain of [false, true]) {
    const server = createServer();
    const env = await openApp(server, createDevice().subscribed(server)).login();
    await env.push.refresh();
    const answer = env.hold('pushPresence'); // 서버는 '있음'으로 답했지만 아직 오지 않았다.
    await env.advance(25000);
    if (isAgain) await env.push.enable();
    else await env.push.disable();
    await answer();
    assert.equal(env.state.enabled, isAgain);
    if (!isAgain) continue;
    await env.push.setKind('failed', false); // 새 등록의 번호로 바꾼다.
    assert.deepEqual(server.rows.at(-1).kinds, ['approval', 'question', 'completed']);
  }
});

test('종류를 바꾸기 전에 보낸 확인의 답이 바꾼 종류를 되돌리지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  const answer = env.hold('pushPresence');
  await env.advance(25000);
  await env.push.setKind('completed', false);
  await answer();
  assert.deepEqual(env.state.kinds, ['approval', 'question', 'failed']);
});

test('늦은 켜기: 시간 초과로 끝난 켜기가 모든 기기 끄기 뒤에 도착해도 되살아나지 않는다', async () => {
  const server = createServer();
  const device = createDevice();
  const env = await openApp(server, device).login();
  await env.push.refresh();
  env.next('putPush', { error: fail('network') });
  await env.push.enable();
  const [late] = env.sent('putPush');
  assert.equal(device.subscription, null);
  await env.push.disableAll();
  assert.deepEqual(server.putPush(late), NONE); // 이제야 서버에 닿았다.
  await env.advance(60000);
  assert.deepEqual([server.rows.length, device.subscription, env.state.enabled], [0, null, false]);
});

// ---- 두 기기 ----

test('끈 알림은 저절로 켜지지 않는다: A에서 모두 끄면 B도 꺼진 채다', async () => {
  const cases = {
    'B를 연 채로': async ({ off, b }) => { await off(); await b.advance(25000); return b; },
    'B를 닫아 둔 채': async ({ off, reopen }) => { await off(); return reopen(); },
    '열쇠까지 바뀐 뒤': async ({ off, reopen, server }) => { await off(); server.renewKey(); return reopen(); },
    'B가 모르는 채 종류를 바꿈': async ({ off, b }) => {
      b.next('pushPresence', { error: fail('network') });
      await off();
      await b.advance(25000);
      assert.equal(b.state.enabled, true);
      await b.push.setKind('completed', false);
      assert.deepEqual(b.sent('putPush').map((body) => 'id' in body), [false, true]);
      return b;
    },
  };
  for (const [name, run] of Object.entries(cases)) {
    const server = createServer();
    const a = await (await openApp(server, createDevice()).login()).enable();
    const b = await (await openApp(server, createDevice()).login()).enable();
    assert.equal(server.rows.length, 2, name);
    const off = async () => { await a.push.disableAll(); assert.ok(b.device.subscription, name); };
    const last = await run({ off, b, server, reopen: () => openApp(server, b.device).login() });
    assert.equal(server.rows.length, 0, name);
    assert.deepEqual([b.device.subscription, last.state.enabled, last.state.lost], [null, false, true], name);

    last.push.openBanner(); // '다시 켜기'는 알림 창만 연다.
    assert.equal(last.store.get().sheet.name, 'notify', name);
    assert.equal(server.rows.length, 0, name);
    await last.push.refresh();
    await last.push.enable();
    assert.deepEqual([server.rows.length, last.state.enabled, last.state.notice], [1, true, ENABLED_TEXT], name);
    assert.equal(b.device.subscription.key, server.key, name);
    assert.equal(a.state.enabled, false, name);
  }
});

// ---- 로그아웃과 사용자 변경 ----

test('로그아웃: 아이폰 해제와 서버 삭제를 함께 시작하고 서버를 기다리지 않는다', async () => {
  const server = createServer();
  const env = await (await openApp(server, createDevice()).login()).enable();
  env.device.shown = [{ data: { topicId: 't1' }, close() { env.device.shown = []; } }];
  const { endpoint } = env.device.subscription;
  const release = env.hold('deletePush', 'before');
  const { cleaning } = await env.logout();
  assert.deepEqual([env.device.subscription, env.device.shown.length, env.device.badges.at(-1)], [null, 0, 0]);
  assert.deepEqual(env.sent('deletePush'), [{ endpoint }]);
  assert.equal(server.rows.length, 1);
  await release();
  await cleaning;
  assert.deepEqual([server.rows.length, env.count('deletePush')], [0, 1]);
  await env.login();
  await env.advance(60000);
  assert.deepEqual([env.state.enabled, env.state.supported, env.state.installed, env.count('putPush')], [false, true, true, 1]);
});

test('로그아웃은 줄을 기다리지 않고, 진행 중이던 켜기를 무효로 한다', async () => {
  for (const where of ['ask', 'subscribe', 'putPush']) {
    const server = createServer();
    const device = createDevice();
    const env = await openApp(server, device).login();
    await env.push.refresh();
    const release = env.hold(where, 'before');
    const done = env.push.enable();
    await settle();
    await env.logout();
    assert.equal(device.subscription, null, where);
    await release();
    await done;
    assert.equal(device.subscription, null, where);
    assert.equal(env.count('putPush'), where === 'putPush' ? 1 : 0, where);
    assert.equal(env.state.enabled, false, where);

    await env.login(); // 다음 사용자는 앞의 일에 막히지 않고 직접 켤 수 있다.
    await env.enable();
    assert.deepEqual([env.state.enabled, Boolean(device.subscription)], [true, true], where);
  }
});

test('로그아웃: 아이폰이 해제하지 못하면 알리고 페이지가 열려 있는 동안 다시 해 본다', async () => {
  const server = createServer();
  const env = await (await openApp(server, createDevice()).login()).enable();
  env.device.stubborn = 2;
  await env.logout();
  assert.deepEqual([env.store.get().phase, env.store.get().toast.text, env.store.get().toast.tone],
    ['login', '알림을 끄지 못했어요. 설정 앱의 알림에서 HEJO를 꺼 주세요', 'error']);
  assert.ok(env.device.subscription);
  await env.login(); // 해제하지 못한 등록을 켜진 것으로 보지 않는다.
  assert.deepEqual([env.state.enabled, env.count('pushPresence')], [false, 1]);
  await env.advance(10000);
  assert.equal(env.device.subscription, null);
});

test('다른 사용자로 로그인하면 등록을 지운다', async () => {
  const server = createServer();
  const env = await (await openApp(server, createDevice()).login()).enable();
  await env.changeUser();
  assert.deepEqual([env.device.subscription, server.rows.length], [null, 0]);
  await env.logout();
  await env.login();
  await env.enable();
  await env.changeUser(); // 로그아웃 뒤의 사용자 변경에서도 지운다.
  assert.deepEqual([env.device.subscription, server.rows.length], [null, 0]);
});

test('실제 session.js와 이으면 로그인 쿠키를 지우기 전에 등록 삭제를 보낸다', async () => {
  const server = createServer();
  const env = openApp(server, createDevice().subscribed(server), {
    connect({ store, api, calls }) {
      const empty = () => ({ items: [], page: { limit: 30, before: null, after: null }, count: 0, truncated: false, card_topics: [] });
      const others = {
        status: () => ({ auth_required: true }), me: () => ({ user_id: 'user_1', display_name: 'Example User' }), projects: () => [], pending: empty,
        head: () => ({ profile: null, project_id: null }), agents: empty, logout: () => { calls.push(['logout', server.rows.length]); },
      };
      for (const [name, reply] of Object.entries(others)) api[name] = async () => reply();
      return createSession({ api, store, createEventStream: () => ({ start() {}, stop() {}, wake() {}, lastId: () => null }) });
    },
  });
  await env.session.boot();
  await env.patch({});
  assert.equal(env.state.enabled, true);
  await env.session.logout();
  assert.deepEqual([env.device.subscription, env.count('deletePush'), env.sent('logout')], [null, 1, [0]]);
  assert.equal(env.store.get().phase, 'login');
});

// ---- 보임 알리기 ----

test('연 직후·보이는 동안 25초마다·다시 보일 때·다시 연결될 때 알리고, 숨으면 숨었다고 알린다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  const seen = () => env.sent('pushPresence').map((body) => body.visible);
  assert.deepEqual(seen(), [true]);
  await env.advance(24999);
  assert.equal(seen().length, 1);
  await env.advance(1);
  assert.equal(seen().length, 2);
  await env.look('hidden');
  assert.deepEqual(seen(), [true, true, false]);
  await env.advance(120000);
  assert.equal(seen().length, 3);
  await env.look('visible');
  assert.deepEqual(seen(), [true, true, false, true]);
  await env.live();
  assert.deepEqual(seen(), [true, true, false, true, true]);
  await env.advance(25000);
  assert.equal(seen().length, 6);
  await env.patch({ expired: true });
  await env.advance(50000);
  assert.equal(seen().length, 6); // 만료된 동안은 보내지 않는다.
});

// ---- 시험 알림 ----

test('시험 알림: 결과마다 알맞게 안내하고 한 번만 보낸다', async () => {
  const cases = [[{ sent: true, reason: null }, 'test', '보냈어요'], [{ sent: false, reason: 'rejected' }, 'error', '받지 않았어요'],
    [{ sent: false, reason: 'unreachable' }, 'error', '연결하지 못했어요'], [null, 'error', '보내지 못했어요']];
  for (const [value, field, word] of cases) {
    const server = createServer();
    const env = await openApp(server, createDevice().subscribed(server)).login();
    if (value) server.pushTest = () => value;
    else env.next('pushTest', { error: fail('server') });
    await Promise.all([env.push.test(), env.push.test()]);
    assert.deepEqual(env.sent('pushTest'), [{ id: server.rows[0].id }]);
    assert.match(env.state[field], new RegExp(word));
    assert.equal(env.state.testing, false);
  }
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  server.rows = [];
  await env.push.test();
  assert.deepEqual([env.state.enabled, env.state.lost], [false, true]);
});

// ---- 앱 안 배너 ----

test('보이는 동안의 일은 배너로 한 번만 보이고 12초 뒤 사라진다. 대화 내용은 없다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  env.emit(...approval('p1'));
  assert.deepEqual(env.state.banner, { id: 'approval:p1', kind: 'approval', title: 'atlas · 허락이 필요해요', body: 'HJ108', topicId: 't2' });
  assert.ok(!JSON.stringify(env.state).includes('비밀'));
  await env.advance(11999);
  assert.ok(env.state.banner);
  await env.advance(1);
  assert.equal(env.state.banner, null);
  env.emit(...approval('p1')); // 이어받기로 다시 온 이벤트
  assert.equal(env.state.banner, null);

  env.emit(...completed('m1'));
  await env.advance(8000);
  env.emit(...completed('m2', 't3'));
  await env.advance(8000); // 앞 배너의 시간이 새 배너를 지우지 않는다.
  assert.equal(env.state.banner.topicId, 't3');
});

test('끈 종류, 숨은 동안의 일, 보고 있는 대화의 일은 배너로 보이지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server, ['approval'])).login();
  env.emit(...completed('m1'));
  assert.equal(bannerOf(env.state), null);
  await env.patch({ topicId: 't2' });
  env.emit(...approval('p1'));
  assert.equal(bannerOf(env.state), null);
  env.ui.open('topics'); // 창이 대화를 가렸다.
  env.emit(...approval('p2'));
  assert.equal(env.state.banner.id, 'approval:p2');
  env.ui.close();
  await env.patch({});
  assert.equal(env.state.banner, null); // 이제 그 대화가 보인다.

  await env.look('hidden');
  env.emit(...approval('p3', 't9'));
  assert.equal(env.state.banner, null);
  await env.advance(60000);
  await env.look('visible');
  env.emit(...approval('p4', 't9', { created_at: '2026-01-01T00:00:30Z' })); // 숨은 동안 아이폰 알림으로 갔다.
  assert.equal(env.state.banner, null);
  env.emit(...approval('p5', 't9', { created_at: '2026-01-01T00:02:00Z' }));
  assert.equal(env.state.banner.id, 'approval:p5');
});

test('맡긴 일의 허락은 맡긴 대화를 열고, 카드가 보이는 두 대화에서는 배너로 알리지 않는다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  const delegated = (id) => approval(id, 't9', { origin: { topic_id: 't2', project_id: 'p1', message_id: 'm1' } });
  for (const topicId of ['t2', 't9']) {
    await env.patch({ topicId });
    env.emit(...delegated(`seen-${topicId}`));
    assert.equal(env.state.banner, null, topicId);
  }
  await env.patch({ topicId: 't3' });
  env.emit(...delegated('p1'));
  assert.deepEqual([env.state.banner.id, env.state.banner.topicId, env.state.banner.body], ['approval:p1', 't2', 'HJ108']);
});

test('통화로 들은 답은 배너로 또 알리지 않는다. 후속 답·실패·허락·질문과 다른 주제의 일은 알린다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  const call = (phase) => env.patch({ voice: { ...env.store.get().voice, phase, topicId: 't2', startedAt: phase === 'connecting' ? null : START } });
  const shows = (event) => { env.push.dismissBanner(); env.emit(...event); return bannerOf(env.state) !== null; };
  for (const phase of ['connecting', 'listening', 'thinking', 'speaking', 'asking']) {
    await call(phase);
    const [, question] = approval(`q-${phase}`);
    assert.equal(shows(completed(`a-${phase}`)), false, phase);
    assert.equal(shows(completed(`b-${phase}`, 't3')), true, phase);
    assert.equal(shows(completed(`c-${phase}`, 't2', { follow_up: true })), true, phase);
    assert.equal(shows(completed(`d-${phase}`, 't2', { state: 'failed' })), true, phase);
    assert.equal(shows(approval(`e-${phase}`)), true, phase);
    assert.equal(shows(['question.requested', question]), true, phase);
  }
  // 끊은 뒤에도 voice.topicId는 남는다.
  for (const phase of ['idle', 'failed', 'needsSetup']) {
    await env.patch({ voice: { ...env.store.get().voice, phase, startedAt: null } });
    assert.equal(shows(completed(`f-${phase}`)), true, phase);
  }
  assert.equal(shows(completed('a-listening')), false); // 통화로 이미 들은 답이 다시 와도 알리지 않는다.
});

test('숨었다고 알리지 못한 사이의 일은 돌아왔을 때 배너로 보인다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  env.next('pushPresence', { error: fail('network') }); // 갑자기 잠겼다. 서버는 보이는 줄 알고 버린다.
  await env.look('hidden');
  await env.advance(20000);
  await env.look('visible');
  env.emit(...approval('p1', 't9', { created_at: '2026-01-01T00:00:10Z' }));
  assert.equal(env.state.banner.id, 'approval:p1');
});

test('다른 곳에서 답한 허락의 배너는 사라진다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  env.emit(...approval('p1'));
  env.emit('approval.resolved', { pending_id: 'p9' });
  assert.ok(env.state.banner);
  env.emit('approval.resolved', { pending_id: 'p1' });
  assert.equal(env.state.banner, null);
});

test('고르기 배너는 뒤에 글이 와도 유지하고 대기가 끝나면 닫는다. 보고 있는 대화와 중복은 알리지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server, ['question'])).login();
  const event = completed('m1', 't2', { ...waitingChoices, text: '[SILENT]' });
  env.emit(...event);
  assert.equal(env.state.banner?.id, 'choice:m1');
  env.emit(...imported('m2', null));
  env.emit('topic.updated', { topic: { id: 't2', setting_waiting: true } });
  assert.equal(env.state.banner?.id, 'choice:m1');
  env.emit('topic.updated', { topic: { id: 't2' } });
  assert.equal(env.state.banner, null);
  env.emit(...event);
  await env.patch({ topicId: 't2' });
  env.emit(...completed('m3', 't2', waitingChoices));
  assert.equal(env.state.banner, null);
  const muted = await openApp(server, createDevice('other').subscribed(server, ['completed'])).login();
  muted.emit(...completed('m4', 't2', waitingChoices));
  assert.equal(muted.state.banner, null);
});

test('고르기 카드는 복귀할 때 워커와 시스템이 알린 글을 빼고 남은 글만 배너로 알린다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server, ['question'])).login();
  await env.look('hidden');
  await env.advance(59000);
  env.listeners.container.message({ data: { type: 'cardShown', id: 'choice:m1' } });
  env.device.shown.push({ tag: 'choice:m2', data: { topicId: 't2' } });
  const finish = env.hold('notifications', 'before');
  await env.look('visible');
  for (const id of ['m1', 'm2', 'm3']) env.emit(...completed(id, 't2', waitingChoices));
  assert.equal(env.state.banner, null);
  await finish();
  assert.equal(env.state.banner?.id, 'choice:m3');
});

test('고객 카드의 배너는 아는 주제의 제목을 붙이고, 끈 종류·숨은 동안·보고 있는 대화의 것은 보이지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server, ['approval', 'failed'])).login();
  const { recents } = env.store.get();
  await env.patch({ recents: { ...recents, items: [{ id: 't2', title: '고객 A' }] } });
  env.emit(...imported('m1', cardOf('승인 대기', ['승인', '의견'])));
  assert.deepEqual(env.state.banner, { id: 'card:m1', kind: 'approval', title: 'atlas · 승인 대기', body: '고객 A: 톡톡', topicId: 't2', isAsking: true });
  env.emit(...imported('m2', cardOf('장애', []), 't3'));
  assert.deepEqual([env.state.banner.id, env.state.banner.body], ['card:m2', '톡톡']);
  env.push.dismissBanner();

  env.emit(...imported('m1', cardOf('승인 대기', ['승인', '의견']))); // 이어받기로 다시 온 이벤트
  env.emit(...imported('m3', cardOf('확인 필요', ['의견'])));
  env.emit(...imported('m4', cardOf('소식', [])));
  assert.equal(env.state.banner, null);
  await env.patch({ topicId: 't2' });
  env.emit(...imported('m5', cardOf('승인 대기', ['승인'])));
  assert.equal(env.state.banner, null);
  await env.look('hidden');
  env.emit(...imported('m6', cardOf('승인 대기', ['승인']), 't3'));
  assert.equal(env.state.banner, null);
});

// 작성 초, 수집 초, 시스템 알림 수, 배너 수. test_push.py가 같은 표로 수집과 시스템 알림을 확인한다.
const CARD_RETURN_CASES = [
  [31, 61, 0, 1],
  [50, 54, 1, 0],
  [57, 61, 0, 1],
  [31, 35, 1, 0]
];

for (const [written, collected, system, banners] of CARD_RETURN_CASES) {
  test(`장애 카드 작성 ${written}초, 수집 ${collected}초, 59초 복귀 뒤 시스템과 배너를 합쳐 한 번만 알린다`, async () => {
    const server = createServer();
    const env = await openApp(server, createDevice().subscribed(server)).login();
    const at = new Date(START + written * 1000).toISOString();
    const event = imported('m1', cardOf('장애', []), 't9', { created_at: at, completed_at: at });
    await env.look('hidden');
    await env.advance(Math.min(collected, 59) * 1000);
    if (system) env.device.shown.push({ tag: 'card:m1', data: { topicId: 't9' } });
    if (collected < 59) await env.advance((59 - collected) * 1000);
    await env.look('visible');
    if (collected > 59) await env.advance((collected - 59) * 1000);
    env.emit(...event); // 숨은 동안 수집된 카드는 이어받기로 온다.
    await settle();
    const count = Number(env.state.banner?.id === 'card:m1');
    assert.equal(count, banners);
    assert.equal(env.device.shown.length + count, 1);
    env.push.dismissBanner();
    env.emit(...event);
    await settle();
    assert.equal(env.state.banner, null);
  });
}

test('돌아오기 직전에 쓰여 돌아온 뒤에 도착한 고객 카드는 배너로 보인다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  const at = (seconds) => ({ completed_at: `2026-01-01T00:00:${seconds}Z` });
  await env.look('hidden');
  await env.advance(59000);
  env.device.shown.push({ tag: 'card:m1', data: { topicId: 't9' } });
  await env.look('visible');
  env.emit(...imported('m1', cardOf('승인 대기', ['승인']), 't9', at('30'))); // 숨은 동안 아이폰 알림으로 갔다.
  assert.equal(env.state.banner, null);
  env.emit(...imported('m2', cardOf('승인 대기', ['승인']), 't9', at('58')));
  assert.equal(env.state.banner.id, 'card:m2');
});

test('복귀 직후 이어받기가 알림 조회를 앞질러도 같은 주제의 카드 번호별로 가른다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  await env.look('hidden');
  await env.advance(59000);
  env.device.shown.push({ tag: 'card:m1', data: { topicId: 't9' } });
  const finish = env.hold('notifications', 'before');
  await env.look('visible');
  env.emit(...imported('m1', cardOf('장애', []), 't9', { completed_at: '2026-01-01T00:00:54Z' }));
  assert.equal(env.state.banner, null);
  env.emit(...imported('m2', cardOf('장애', []), 't9'));
  await finish();
  assert.equal(env.state.banner.id, 'card:m2');
});

test('복귀 직후 다시 숨긴 대기 카드는 다음 복귀 때 시스템 알림과 다시 대조한다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  await env.look('hidden');
  const first = env.hold('notifications', 'before');
  await env.look('visible');
  env.emit(...imported('m1', cardOf('장애', [])));
  env.emit(...imported('m2', cardOf('장애', [])));
  await env.live(); // 두 번째 보임 신호로 서버는 보류했던 알림을 버린다.
  assert.deepEqual(env.sent('pushPresence').slice(-2).map(({ visible }) => visible), [true, true]);
  await env.look('hidden');
  const second = env.hold('notifications', 'before');
  await env.look('visible');
  await first();
  assert.equal(env.state.banner, null);
  env.device.shown.push({ tag: 'card:m1', data: { topicId: 't2' } });
  await second();
  assert.equal(env.state.banner?.id, 'card:m2');
  env.push.dismissBanner();
  assert.equal(env.state.banner, null);
});

test('복귀 조회 중 다른 배너가 먼저 뜨면 닫힌 뒤에 대기 카드를 하나씩 보인다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  await env.look('hidden');
  const finish = env.hold('notifications', 'before');
  await env.look('visible');
  env.emit(...imported('m1', cardOf('장애', [])));
  env.emit(...imported('m2', cardOf('장애', [])));
  env.emit(...approval('p1', 't9'));
  await finish();
  assert.equal(env.state.banner?.id, 'approval:p1');
  await env.advance(12000);
  assert.equal(env.state.banner?.id, 'card:m1');
  env.push.dismissBanner();
  assert.equal(env.state.banner?.id, 'card:m2');
  env.push.dismissBanner();
  assert.equal(env.state.banner, null);
});

test('복귀 조회 중 먼저 뜬 승인 배너를 새 글이 대체해도 대기 카드는 사라지지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  env.emit(...imported('ask', cardOf('승인 대기', ['승인']), 't9'));
  await env.look('hidden');
  const finish = env.hold('notifications', 'before');
  await env.look('visible');
  env.emit(...imported('waiting', cardOf('장애', [])));
  await finish();
  env.emit(...imported('reply', cardOf('소식', []), 't9'));
  assert.equal(env.state.banner?.id, 'card:reply');
  env.push.dismissBanner();
  assert.equal(env.state.banner?.id, 'card:waiting');
});

for (const batch of [true, false]) {
  test(`화면 갱신 전 ${batch ? '보냄과 소식이 한 묶음으로 와도' : '조회 직후 소식이 와도'} 대기 카드를 한 번씩 그린다`, async (t) => {
    const server = createServer();
    const seen = [];
    let current = null;
    const env = await openApp(server, createDevice().subscribed(server), {
      render({ push }) {
        const banner = bannerOf(push);
        if (banner && current !== banner) seen.push(banner.id);
        current = banner;
      },
    }).login();
    await env.patch({}); // 로그인 후 등록 확인까지 화면에 반영한다.
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const frame = () => t.mock.timers.tick(0);
    const stream = createSseParser(({ type, data }) => env.emit(type, data));
    const sse = (id, badge) => {
      const [type, data] = imported(id, cardOf(badge, []), 't9');
      return `event: ${type}\ndata: ${JSON.stringify(data)}\n\n`;
    };
    if (batch) env.emit(...imported('ask', cardOf('승인 대기', ['승인']), 't9'));
    frame();
    await env.look('hidden');
    const finish = env.hold('notifications', 'before');
    await env.look('visible');
    env.emit(...imported('waiting', cardOf('장애', [])));
    await env.live();
    await finish();
    stream.push((batch ? sse('sent', '보냄') : '') + sse('news', '소식'));
    frame();
    assert.equal(current?.id, 'card:news');
    env.push.dismissBanner();
    frame();
    assert.equal(current?.id, 'card:waiting');
    if (batch) await env.advance(12000); // 자동으로 사라져도, 사용자가 닫아도 한 번만 보인다.
    else env.push.dismissBanner();
    frame();
    env.emit(...imported('waiting', cardOf('장애', [])));
    frame();
    assert.equal(current, null);
    assert.deepEqual(seen, [...(batch ? ['card:ask'] : []), 'card:news', 'card:waiting']);
  });
}

test('복귀 조회 중 다른 기기의 전체 끄기가 확인돼도 앱 배너는 그대로 보인다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  await env.look('hidden');
  server.deletePush({ all: true });
  const finish = env.hold('notifications', 'before');
  await env.look('visible');
  assert.deepEqual([env.state.enabled, env.state.kinds], [false, []]);
  env.emit(...imported('m1', cardOf('장애', [])));
  await finish();
  assert.equal(env.state.banner?.id, 'card:m1');
});

test('숨은 동안 표시한 뒤 지운 시스템 알림도 워커가 전한 카드 번호로 알아본다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  await env.look('hidden');
  env.listeners.container.message({ data: { type: 'cardShown', id: 'card:m1' } });
  await env.look('visible');
  env.emit(...imported('m1', cardOf('장애', [])));
  assert.equal(env.state.banner, null);
  env.emit(...imported('m2', cardOf('장애', [])));
  assert.equal(env.state.banner.id, 'card:m2');
});

test('복귀 때 알림을 읽는 동안 답했거나 로그아웃한 카드는 배너로 되살리지 않는다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  for (const action of ['답함', '로그아웃']) {
    await env.look('hidden');
    const finish = env.hold('notifications', 'before');
    await env.look('visible');
    env.emit(...imported(action, cardOf('승인 대기', ['승인'])));
    if (action === '답함') env.emit(...imported('다음 글', null));
    else await env.logout();
    await finish();
    assert.equal(env.state.banner, null, action);
  }
});

test('답을 기다리는 고객 카드의 배너는 뒤에 글이 오거나 주제를 보관하면 사라진다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  const user = (id, topicId) => imported(id, null, topicId, { author_kind: 'user', author_profile: null });
  const updated = (id, archived) => ['topic.updated', { topic: { id, archived } }];
  const kept = [user('u1', 't9'), updated('t2', false), updated('t9', true), ['approval.resolved', { pending_id: 'p1' }]];
  const ends = [user('u2', 't2'), updated('t2', true), imported('m8', cardOf('보냄', []))];
  for (const [index, end] of ends.entries()) {
    for (const [label, next] of [['승인 대기', ['승인']], ['확인 필요', ['의견']]]) {
      const card = imported(`m-${index}-${label}`, cardOf(label, next));
      env.emit(...card);
      for (const event of [card, ...kept]) env.emit(...event);
      assert.equal(env.state.banner?.id, `card:m-${index}-${label}`);
      env.emit(...end);
      assert.equal(env.state.banner, null, `${end[0]} ${label}`);
    }
  }
  env.emit(...imported('m1', cardOf('승인 대기', ['승인'])));
  env.emit(...imported('m2', cardOf('확인 필요', ['의견']))); // 새 카드의 배너가 앞 카드를 대신한다.
  assert.equal(env.state.banner.id, 'card:m2');

  for (const [id, label, next] of [['m3', '장애', []], ['m4', '확인 필요', ['오늘 상황 준비중']]]) { // 승인·의견을 고르지 않는 카드는 그대로 둔다.
    env.emit(...imported(id, cardOf(label, next)));
    for (const event of [user(`u-${id}`, 't2'), imported(`n-${id}`, cardOf('알림', [])), updated('t2', true)]) env.emit(...event);
    assert.equal(env.state.banner.id, `card:${id}`);
  }
});

test('꺼짐 안내는 닫을 때까지 남고 그 사이 온 알림이 잠시 앞선다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  server.rows = [];
  await env.advance(25000);
  env.emit(...approval('p1'));
  assert.equal(bannerOf(env.state).kind, 'approval');
  await env.advance(12000);
  assert.equal(bannerOf(env.state).kind, 'lost');
  env.push.dismissBanner();
  assert.equal(bannerOf(env.state), null);
});

// ---- 대화 열기 ----

test('열기: 열린 서랍과 창과 결과물 보기를 닫고 그 대화로 간다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  env.ui.openDrawer();
  env.ui.open('notify');
  const asked = env.ui.confirm({ title: '지울까요?', action: '지우기' });
  await env.patch({ artifact: { run: 1 } });
  env.emit(...approval('p1', 't7'));
  env.push.openBanner();
  assert.equal(await asked, false);
  const { drawer, sheet, confirm, artifact } = env.store.get();
  assert.deepEqual([drawer, sheet, confirm, artifact, env.state.banner], [false, null, null, null, null]);
  assert.deepEqual(env.sent('openFromLink'), [{ topicId: 't7' }]);
  env.push.open(null); // 시험 알림은 앱만 앞으로 가져온다.
  assert.equal(env.count('openFromLink'), 1);
});

test('창이 결과를 기다리면 닫지 않고 배너로 열기를 남긴다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  env.ui.open('newtopic');
  env.ui.setGuard(() => false);
  env.push.open('t7');
  assert.deepEqual([env.store.get().sheet.name, env.state.banner.kind, env.state.banner.topicId, env.count('openFromLink')], ['newtopic', 'open', 't7', 0]);
  await env.advance(60000);
  assert.equal(env.state.banner.kind, 'open');
  env.push.openBanner();
  assert.ok(env.store.get().toast); // 아직 못 연다고 알린다.
  env.ui.setGuard(() => true);
  env.push.openBanner();
  assert.deepEqual([env.store.get().sheet, env.state.banner, env.sent('openFromLink')], [null, null, [{ topicId: 't7' }]]);
});

for (const event of [completed('m1'), approval('p1')]) {
  test(`열기 대기 배너는 ${event[0]} 알림이 와도 남고 다른 알림을 누르면 바뀐다`, async () => {
    const env = await openApp(createServer(), createDevice()).login();
    env.ui.open('newtopic');
    env.ui.setGuard(() => false);
    env.push.open('t7');
    env.emit(...event);
    assert.equal(env.state.banner?.id, 'open:t7');
    env.push.open('t9');
    assert.equal(env.state.banner?.id, 'open:t9');
    env.push.dismissBanner();
    assert.equal(env.state.banner, null);
  });
}

test('워커가 전한 주제는 받았다고 답하고 연다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  const answers = [];
  const port = { postMessage: (value) => answers.push(value) };
  env.listeners.container.message({ data: { type: 'open', topicId: 't3' }, ports: [port] });
  env.listeners.container.message({ data: { type: 'open', topicId: null }, ports: [port] });
  env.listeners.container.message({ data: { type: '다른 글' }, ports: [port] });
  assert.equal(answers.length, 2);
  assert.deepEqual(env.sent('openFromLink'), [{ topicId: 't3' }]);
});

test('주소로 온 주제는 읽은 뒤 주소에서 지운다. 열린 뒤에 바뀐 주소도 읽는다', () => {
  const env = openApp(createServer(), createDevice(), { hash: '#topic=topic_1' });
  assert.deepEqual(env.sent('openFromLink'), [{ topicId: 'topic_1' }]); // 로그인 전이면 session이 기억한다.
  assert.deepEqual(env.sent('replaceState'), [new URL(PAGE).pathname]);
  env.location.hash = '#topic=topic_2';
  env.listeners.window.hashchange();
  env.location.hash = '#topic=<b>';
  env.listeners.window.hashchange();
  assert.deepEqual(env.sent('openFromLink').map((link) => link.topicId), ['topic_1', 'topic_2']);
});

// ---- 아이콘 숫자와 지난 알림 ----

test('아이콘 숫자는 새 글과 대기가 겹친 대화를 한 번만 세고 읽으면 줄어든다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  for (const row of JSON.parse(readFileSync(new URL('../fixtures/app-badge.json', import.meta.url)))) {
    const unread = Object.fromEntries(row.unread.map((id) => [id, {}]));
    await env.patch({ unreadLoaded: true, unread, pending: row.pending.map((item, id) => ({ id, ...item })), cardTopicIds: row.cards || [] });
    assert.equal(env.device.badges.at(-1), row.count, JSON.stringify(row));
  }
});

test('새 글 조회에 실패해도 대기를 세고, 확인되지 않은 0으로는 숫자를 지우지 않는다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  await env.patch({ unreadLoaded: true, unread: { a: {}, b: {} } });
  await env.patch({ unreadLoaded: false, unread: { a: {} } });
  await env.patch({ unread: {}, pending: [{ topic_id: 'p' }, { topic_id: 'q' }, { topic_id: 'r' }] });
  await env.patch({ pending: [] });
  assert.deepEqual(env.device.badges, [2, 1, 3]);
  await env.patch({ unreadLoaded: true });
  assert.deepEqual(env.device.badges, [2, 1, 3, 0]);
});

test('아이콘 숫자는 대기 목록이 잘렸으면 유지하고 돌아올 때 다시 맞춘다', async () => {
  const env = openApp(createServer(), createDevice());
  await env.patch({ phase: 'ready' });
  assert.deepEqual(env.device.badges, []); // 아직 읽지 않았다.
  await env.patch({ pendingInfo: { loaded: true, truncated: false }, pending: [{ id: 'a' }, { id: 'b' }] });
  assert.deepEqual(env.device.badges, [2]);
  await env.patch({ unreadLoaded: true, topicId: 't1' });
  assert.deepEqual(env.device.badges, [2]);
  await env.patch({ unreadLoaded: false, pending: [] });
  await env.patch({ unreadLoaded: true, pendingInfo: { loaded: true, truncated: true } });
  assert.deepEqual(env.device.badges, [2]);
  await env.patch({ pendingInfo: { loaded: true }, pending: [{}, {}] });
  await env.look('hidden');
  await env.look('visible');
  assert.deepEqual(env.device.badges, [2, 2]);
  await env.patch({ pending: [] });
  assert.deepEqual(env.device.badges, [2, 2, 0]);
});

test('열린 주제의 아이폰 알림만 앱이 보일 때 치운다', async () => {
  const server = createServer();
  const env = await openApp(server, createDevice().subscribed(server)).login();
  const closed = [];
  env.device.shown = ['t1', 't2', null].map((topicId) => ({ data: { topicId }, close: () => closed.push(topicId) }));
  await env.patch({ topicId: 't1' });
  assert.deepEqual(closed, ['t1']);
  await env.look('hidden');
  await env.patch({ topicId: 't2' });
  assert.deepEqual(closed, ['t1']);
  await env.look('visible');
  assert.deepEqual(closed, ['t1', 't2']);
});

test('알림으로 이동하면 설정 아래 새 주제 창까지 닫고 프로젝트 초안은 남긴다', async () => {
  const env = await openApp(createServer(), createDevice()).login();
  const drafts = { 'new:p1': { text: '쓰던 글', to: [], settings: { mira: { permission: 'Plan' } } } };
  await env.patch({ drafts });
  env.ui.openDrawer();
  env.ui.open('agent', { projectId: 'p1', profile: 'mira', returnTo: { name: 'newtopic', arg: { projectId: 'p1' } } });
  env.push.open('t7');
  const state = env.store.get();
  assert.deepEqual([state.sheet, state.drawer, state.drafts], [null, false, drafts]);
  assert.deepEqual(env.sent('openFromLink'), [{ topicId: 't7' }]);
});
