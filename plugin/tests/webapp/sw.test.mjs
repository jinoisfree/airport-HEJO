import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const SOURCE = readFileSync(new URL('../../dashboard/webapp/sw.js', import.meta.url), 'utf8');
const SCOPE = 'https://example.com/dashboard-plugins/hejo_app/webapp/';
const UNREADABLE = 'HEJO · 확인할 것이 있어요';
const payload = { v: 1, id: 'approval:p1', kind: 'approval', title: 'atlas · 허락이 필요해요', body: 'HJ108', topic_id: 't1', badge: 2 };

/** 브라우저 없이 워커를 돌린다. 없는 이름을 쓰면 오류가 난다. */
function load({ windows = [], failShow = 0, badge = true, expire = false } = {}) {
  const listeners = {};
  const env = { listeners, shown: [], badges: [], opened: [], waits: [], skipped: 0, claimed: 0 };
  const self = {
    addEventListener: (type, fn) => { listeners[type] = fn; },
    skipWaiting: () => { env.skipped += 1; },
    registration: {
      scope: SCOPE,
      async showNotification(title, options) {
        if (failShow-- > 0) throw new TypeError('표시하지 못했다');
        env.shown.push({ title, ...options });
      },
    },
    clients: {
      claim: async () => { env.claimed += 1; },
      matchAll: async (options) => { env.asked = options; return windows; },
      openWindow: async (url) => { env.opened.push(url); },
    },
    navigator: badge ? { setAppBadge: async (count) => { env.badges.push(count); }, clearAppBadge: async () => { env.badges.push(0); } } : {},
  };
  // 답하는 창은 실제 MessageChannel로 기다리고, 무응답 시험만 시간 만료를 일으킨다.
  const setTimer = (fn, ms, ...args) => {
    env.waits.push(ms);
    if (expire) queueMicrotask(() => fn(...args));
  };
  vm.runInNewContext(SOURCE, { self, MessageChannel, setTimeout: setTimer, clearTimeout, encodeURIComponent });
  env.fire = async (type, event = {}) => {
    const jobs = [];
    listeners[type]({ ...event, waitUntil: (job) => jobs.push(job) });
    await Promise.all(jobs);
    return jobs.length;
  };
  env.push = (value) => env.fire('push', { data: value === undefined ? null : { json: () => JSON.parse(value) } });
  env.press = async (data) => {
    let closed = 0;
    await env.fire('notificationclick', { notification: { data, close: () => { closed += 1; } } });
    return closed;
  };
  return env;
}

/** 열린 창. `answers`가 거짓이면 받고도 답하지 않는다. */
function page({ url = `${SCOPE}index.html`, answers = true, focus = async () => {}, ...rest } = {}) {
  const item = {
    url, focused: false, visibilityState: 'hidden', received: [], focusCalls: 0, ...rest,
    focus() { item.focusCalls += 1; return focus(); },
    postMessage(message, ports) {
      item.received.push(message);
      if (!ports) return;
      if (answers) ports[0].postMessage({ type: 'opened' });
      else ports[0].close();
    },
  };
  return item;
}

const plain = (value) => JSON.parse(JSON.stringify(value));

test('푸시마다 알림 하나를 표시하고 아이콘 숫자를 맞춘다', async () => {
  const env = load();
  assert.equal(await env.push(JSON.stringify(payload)), 1);
  assert.deepEqual(plain(env.shown), [{ title: payload.title, body: 'HJ108', tag: 'approval:p1', data: { topicId: 't1' } }]);
  assert.deepEqual(env.badges, [2]);
  await env.push(JSON.stringify({ ...payload, id: 'test:1', kind: 'test', title: 'HEJO · 시험 알림', body: '알림이 켜져 있어요', topic_id: null, badge: 0 }));
  assert.deepEqual(plain(env.shown[1]), { title: 'HEJO · 시험 알림', body: '알림이 켜져 있어요', tag: 'test:1', data: { topicId: null } });
  assert.deepEqual(env.badges, [2, 0]);
});

test('시스템에 표시한 고객 카드 번호만 이 웹앱의 열린 창에 전한다', async () => {
  const app = page();
  const other = page({ url: 'https://example.com/' });
  const closed = { url: SCOPE, postMessage() { throw new Error('이미 닫힌 창'); } };
  const env = load({ windows: [other, closed, app] });
  await env.push(JSON.stringify(payload));
  await env.push(JSON.stringify({ ...payload, id: 'card:m1', body: '고객의 글' }));
  assert.equal(env.shown.length, 2);
  assert.equal(env.shown[1].tag, 'card:m1');
  assert.deepEqual(plain(app.received), [{ type: 'cardShown', id: 'card:m1' }]);
  assert.deepEqual(other.received, []);
  assert.equal(app.focusCalls, 0);
});

test('고르기 질문을 표시하면 글의 알림 번호만 창에 전한다', async () => {
  const app = page();
  const env = load({ windows: [app] });
  await env.push(JSON.stringify({ ...payload, id: 'choice:m1', kind: 'question', body: '대화를 열어 확인하세요' }));
  assert.equal(env.shown[0].tag, 'choice:m1');
  assert.deepEqual(plain(app.received), [{ type: 'cardShown', id: 'choice:m1' }]);
});

test('본문을 읽지 못해도 언제나 알림 하나를 표시한다', async () => {
  for (const value of [undefined, '깨진 글', 'null', '3', '[]', '{}', '{"title":""}', '{"title":7,"badge":"많음"}']) {
    const env = load();
    await env.push(value);
    assert.deepEqual(env.shown.map((item) => item.title), [UNREADABLE], String(value));
    assert.deepEqual(env.badges, [], String(value));
  }
  const odd = load();
  await odd.push(JSON.stringify({ title: '제목', body: 3, id: 4, topic_id: {}, badge: -1 }));
  assert.deepEqual(plain(odd.shown), [{ title: '제목', body: '', data: { topicId: null } }]);
});

test('표시가 실패하면 정해진 글로 한 번 더 표시하고, 숫자를 못 바꿔도 알림은 나온다', async () => {
  const env = load({ failShow: 1 });
  await env.push(JSON.stringify(payload));
  assert.deepEqual(env.shown.map((item) => item.title), [UNREADABLE]);
  const old = load({ badge: false });
  await old.push(JSON.stringify(payload));
  assert.equal(old.shown.length, 1);
});

test('누르면 열린 창에 주제를 전하고 새로 열지 않는다', async () => {
  const other = page({ url: 'https://example.com/', visibilityState: 'visible', focused: true });
  const hidden = page();
  const visible = page({ visibilityState: 'visible' });
  const env = load({ windows: [other, hidden, visible] });
  assert.equal(await env.press({ topicId: 't1' }), 1);
  assert.deepEqual(plain(env.asked), { type: 'window', includeUncontrolled: true });
  assert.deepEqual(plain(visible.received), [{ type: 'open', topicId: 't1' }]);
  assert.deepEqual([visible.focusCalls, hidden.received.length, other.received.length, env.opened.length], [1, 0, 0, 0]);
});

test('창을 앞으로 가져오지 못해도 주제는 전한다', async () => {
  for (const focus of [async () => { throw new Error('거절'); }, () => { throw new Error('거절'); }, () => new Promise(() => {})]) {
    const app = page({ focus });
    const env = load({ windows: [app] });
    await env.press({ topicId: 't1' });
    assert.deepEqual([app.received.length, env.opened.length], [1, 0]);
  }
});

test('1.5초 안에 답이 없거나 열린 창이 없으면 주소로 연다', async () => {
  const silent = load({ expire: true, windows: [page({ answers: false })] });
  await silent.press({ topicId: 'topic_1' });
  assert.deepEqual([silent.waits, silent.opened], [[1500], ['./index.html#topic=topic_1']]);
  const none = load();
  await none.press({ topicId: 'topic_1' });
  assert.deepEqual([none.waits, none.opened], [[], ['./index.html#topic=topic_1']]);
  for (const data of [{ topicId: null }, null, undefined]) {
    const env = load();
    await env.press(data); // 시험 알림과 읽지 못한 알림은 앱만 연다.
    assert.deepEqual(env.opened, ['./index.html']);
  }
});

test('새 워커는 바로 바뀌고, 표시와 누름 밖의 일은 듣지 않는다', async () => {
  const env = load();
  await env.fire('install');
  await env.fire('activate');
  assert.deepEqual([env.skipped, env.claimed], [1, 1]);
  assert.deepEqual(Object.keys(env.listeners).sort(), ['activate', 'install', 'notificationclick', 'push']);
});
