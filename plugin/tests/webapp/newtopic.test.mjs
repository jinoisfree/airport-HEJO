import assert from 'node:assert/strict';
import test from 'node:test';
import { ApiError, createApi } from '../../dashboard/webapp/js/api.js';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { countChars, createStarts, hasContent, headWarning, isSendable, recipientOf } from '../../dashboard/webapp/js/newtopic.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createStore } from '../../dashboard/webapp/js/store.js';
import { sheets } from '../../dashboard/webapp/js/views/newtopic.js';

const HOUR = 60 * 60 * 1000;
const KEY = 'new:p1';
const MEMBERS = [
  { profile: 'atlas', display_name: '아틀라스' }, { profile: 'nova', display_name: 'Nova' }, { profile: 'mira', display_name: '' },
];
const PROJECT = { id: 'p1', name: '랜딩', lead_profile: 'atlas', members: MEMBERS };
const RESULT = { topic: { id: 't9', project_id: 'p1' }, message: { id: 'm1' }, deliveries: [{ id: 'd1', message_id: 'm1' }], recipient_rule: 'lead' };
const settle = () => new Promise((resolve) => { setImmediate(resolve); });

const contractError = (status, code) => new ApiError({ kind: 'invalid', status, code, contract: true });
const lost = () => new ApiError({ kind: 'network', code: 'connection_failed' });

function setup({ files = [], inline } = {}) {
  let state = { ...initialState(), phase: 'ready', projects: [PROJECT], sheet: { name: 'newtopic', arg: { projectId: 'p1' } } };
  const store = { get: () => state, update(fn) { state = fn(state); } };
  const done = [];
  const calls = [];
  let forget = null;
  let ids = 0;
  const env = {
    store, done, calls, clock: 1000,
    start: () => state.starts.p1,
    keys: () => calls.map((call) => call.body.client_message_id),
    write: (text) => store.update((s) => ({ ...s, drafts: { ...s.drafts, [KEY]: { text, to: [] } } })),
    /** 로그아웃이나 다른 사용자: 세대를 올리고 모두 비운다. */
    forget() { state = { ...initialState(), epoch: state.epoch + 1 }; forget(); },
  };
  const api = {
    startTopic: (projectId, body) => new Promise((resolve, reject) => {
      calls.push({
        projectId, body, json: JSON.stringify(body),
        ok: async (value = RESULT) => { resolve(value); await settle(); },
        fail: async (error) => { reject(error); await settle(); },
      });
    }),
  };
  // session.request는 error에서 status와 contract를 뺀다(session.js의 toInfo).
  const session = {
    async request(call) {
      const { epoch } = state;
      const result = { ok: false, stale: false, value: null, error: null, events: [] };
      try {
        result.value = await call();
        result.ok = true;
      } catch (error) {
        result.error = { kind: error.kind, code: error.code };
      }
      result.stale = state.epoch !== epoch;
      if (!result.stale && result.error?.kind === 'unauthorized') state = { ...state, expired: true };
      return result;
    },
    onForget(fn) { forget = fn; return () => {}; },
    setDraft(key, draft) {
      const { [key]: _, ...rest } = state.drafts;
      state = { ...state, drafts: draft ? { ...rest, [key]: draft } : rest };
    },
    selectTopic: (id) => done.push(['select', id]),
    noteDeliveries: (items) => done.push(['deliveries', items.length]),
    reload: () => done.push(['reload']),
  };
  const attach = {
    inline: inline || (async () => files.map((file) => ({ ...file }))),
    clear: (key) => done.push(['clear', key]),
  };
  const ui = {
    close: () => { state = { ...state, sheet: null }; done.push(['close']); },
    toast: (text) => done.push(['toast', text]),
  };
  env.starts = createStarts({ api, store, session, ui, attach, newId: () => `c${(ids += 1)}`, now: () => env.clock });
  return env;
}

async function sent(options, text = '메일 확인해 줘') {
  const env = setup(options);
  env.write(text);
  env.starts.start('p1');
  await settle();
  return env;
}

test('본문은 계약의 칸만 싣고, 성공하면 비우고 닫은 뒤 새 주제를 연다', async () => {
  const file = { name: '메모.txt', mime: 'text/plain', data_base64: '64K07Jqp' };
  const env = await sent({ files: [file] }, '  메일 확인해 줘\n');
  assert.equal(env.calls[0].projectId, 'p1');
  assert.deepEqual(env.calls[0].body, { text: '메일 확인해 줘', client_message_id: 'c1', attachments: [file] });
  assert.deepEqual(env.start(), { state: 'sending', clientId: 'c1', firstSentAt: 1000, error: null });
  await env.calls[0].ok();
  assert.deepEqual(env.done, [['close'], ['clear', KEY], ['select', 't9'], ['deliveries', 1]]);
  const { starts, drafts, sheet } = env.store.get();
  assert.deepEqual([starts, drafts, sheet], [{}, {}, null]);
});

test('첨부와 멘션이 없으면 그 칸을 싣지 않고, 멘션은 to가 된다', async () => {
  const plain = await sent();
  assert.deepEqual(Object.keys(plain.calls[0].body), ['text', 'client_message_id']);
  const mention = await sent({}, '@nova @Mira에게 정리 부탁');
  assert.deepEqual(mention.calls[0].body.to, ['nova', 'mira']);
  assert.equal(mention.calls[0].body.text, '@nova @Mira에게 정리 부탁');
});

test('두 번 눌러도 요청은 하나다', async () => {
  const env = setup();
  env.write('일');
  env.starts.start('p1');
  env.starts.start('p1');
  await settle();
  env.starts.start('p1');
  env.starts.retry('p1');
  await settle();
  assert.deepEqual(env.keys(), ['c1']);
  await env.calls[0].fail(lost());
  env.starts.retry('p1');
  env.starts.retry('p1');
  env.starts.start('p1');
  await settle();
  assert.deepEqual(env.keys(), ['c1', 'c1']);
});

test('결과를 모르면 잠그고, 다시 보내는 본문은 처음과 완전히 같다', async () => {
  const unsure = [
    ['연결 실패', lost()],
    ['시간 초과', new ApiError({ kind: 'network', code: 'timeout' })],
    ['본문 없는 502', new ApiError({ kind: 'server', status: 502 })],
    ['계약 형식 500', new ApiError({ kind: 'server', status: 500, code: 'internal_error', contract: true })],
    ['해석 못 한 201', new ApiError({ kind: 'server', status: 201, code: 'bad_response' })],
    ['계약 본문이 없는 404', new ApiError({ kind: 'plugin_off', status: 404 })],
    ['Hermes의 403', new ApiError({ kind: 'forbidden', status: 403, code: 'csrf' })],
  ];
  for (const [label, error] of unsure) {
    const files = [{ name: 'a.png', mime: 'image/png', data_base64: 'AA==' }];
    const env = await sent({ files }, '@nova 화면 봐 줘');
    await env.calls[0].fail(error);
    assert.equal(env.start().state, 'unknown', label);
    // 잠긴 사이 초안과 첨부, 프로젝트가 바뀌어도 처음 요청을 보낸다.
    env.write('바꾼 글');
    files.length = 0;
    env.store.update((s) => ({ ...s, projects: [] }));
    env.starts.start('p1');
    env.starts.retry('p1');
    await settle();
    assert.equal(env.calls.length, 2, label);
    assert.equal(env.calls[1].json, env.calls[0].json, label);
    assert.deepEqual(env.start(), { state: 'sending', clientId: 'c1', firstSentAt: 1000, error: null }, label);
    await env.calls[1].ok();
    assert.deepEqual(env.done.filter(([name]) => name === 'select'), [['select', 't9']], label);
  }
});

test('모양이 다른 2xx도 결과 모름이다', async () => {
  for (const value of [{}, { ...RESULT, topic: null }, { topic: RESULT.topic, message: RESULT.message }]) {
    const env = await sent();
    await env.calls[0].ok(value);
    assert.equal(env.start().state, 'unknown');
    assert.deepEqual(env.done, []);
  }
});

test('응답을 잃은 뒤 로그인이 만료돼도(401) 같은 번호로만 다시 보낸다', async () => {
  const env = await sent();
  await env.calls[0].fail(lost());
  env.starts.retry('p1');
  await env.calls[1].fail(new ApiError({ kind: 'unauthorized', status: 401, code: 'session_expired' }));
  assert.equal(env.store.get().expired, true);
  assert.equal(env.start().state, 'unknown');
  env.store.update((s) => ({ ...s, expired: false }));
  env.starts.retry('p1');
  await settle();
  assert.deepEqual(env.keys(), ['c1', 'c1', 'c1']);
  assert.equal(env.calls[2].json, env.calls[0].json);
});

test('실제 api.js와 session.js를 지나도 전송 글자가 같고, 거절은 계약 본문으로만 가린다', async () => {
  const replies = [
    [502, ''], [401, '{"error":"session_expired","code":"session_expired"}'], [404, '{"detail":"Plugin not found"}'],
    [500, '{"error":{"code":"internal_error","message":""}}'], [201, '{"topic":{"id":'], [422, '{"error":{"code":"no_recipient","message":""}}'],
  ];
  const bodies = [];
  const fetch = async (url, { body }) => {
    assert.equal(url, 'http://127.0.0.1/api/plugins/hejo_app/projects/p1/topics/start');
    bodies.push(body);
    const [status, text] = replies[bodies.length - 1];
    return new Response(text, { status });
  };
  const store = createStore();
  const api = createApi({ fetch, base: 'http://127.0.0.1' });
  const session = createSession({ api, store, createEventStream: () => ({ start() {}, stop() {}, wake() {} }) });
  store.update((s) => ({ ...s, phase: 'ready', projects: [PROJECT], drafts: { [KEY]: { text: '@nova 정리', to: [] } } }));
  let ids = 0;
  const starts = createStarts({
    api, store, session, ui: {}, attach: { inline: async () => [{ name: 'a', mime: 'text/plain', data_base64: 'YQ==' }] },
    newId: () => `c${(ids += 1)}`, now: () => 0,
  });
  await starts.start('p1');
  for (const expected of ['unknown', 'unknown', 'unknown', 'unknown', 'unknown', 'failed']) {
    assert.equal(store.get().starts.p1.state, expected, `${bodies.length}번째 응답 ${replies[bodies.length - 1][0]}`);
    if (expected === 'unknown') await starts.retry('p1');
  }
  assert.equal(store.get().expired, true);
  assert.deepEqual([bodies.length, new Set(bodies).size], [6, 1]);
  assert.deepEqual(JSON.parse(bodies[0]), {
    text: '@nova 정리', client_message_id: 'c1', to: ['nova'], attachments: [{ name: 'a', mime: 'text/plain', data_base64: 'YQ==' }],
  });
});

test('계약 오류 본문이 있는 4xx만 거절이다. 내용을 두고 다음 시도는 새 번호를 쓴다', async () => {
  for (const [status, code] of [[422, 'no_recipient'], [400, 'too_many_attachments'], [413, 'attachment_too_large'], [404, 'project_not_found']]) {
    const env = await sent();
    await env.calls[0].fail(contractError(status, code));
    assert.deepEqual([env.start().state, env.start().error.code], ['failed', code]);
    assert.equal(env.store.get().drafts[KEY].text, '메일 확인해 줘');
    assert.deepEqual(env.done, []);
    env.starts.retry('p1');
    await settle();
    assert.equal(env.calls.length, 1, code);
    env.write('@nova 고친 글');
    env.clock = 5000;
    env.starts.start('p1');
    await settle();
    assert.deepEqual(env.keys(), ['c1', 'c2']);
    assert.deepEqual(env.calls[1].body.to, ['nova']);
    assert.equal(env.start().firstSentAt, 5000);
  }
});

test('결과를 모른 뒤의 거절도 새 번호로 이어진다', async () => {
  const env = await sent();
  await env.calls[0].fail(lost());
  env.starts.retry('p1');
  await env.calls[1].fail(contractError(422, 'no_recipient'));
  env.starts.start('p1');
  await settle();
  assert.deepEqual(env.keys(), ['c1', 'c1', 'c2']);
});

test('처음 보낸 때부터 1시간이 지나면 보내지 않고 목록을 한 번 다시 읽는다', async () => {
  const env = await sent();
  await env.calls[0].fail(lost());
  env.clock = 1000 + HOUR - 1;
  env.starts.retry('p1');
  await env.calls[1].fail(lost());
  env.clock = 1000 + HOUR; // 두 번째 시도가 아니라 처음 보낸 때부터 잰다.
  env.starts.retry('p1');
  await settle();
  env.starts.retry('p1');
  env.starts.start('p1');
  await settle();
  assert.equal(env.calls.length, 2);
  assert.equal(env.start().state, 'expired');
  assert.equal(env.store.get().drafts[KEY].text, '메일 확인해 줘');
  assert.deepEqual(env.done, [['reload']]);
  env.starts.cancel('p1');
  assert.deepEqual([env.store.get().starts, env.store.get().sheet], [{}, null]);
});

test('지워진 주제(409)면 닫고 목록을 다시 읽는다. 새 요청으로 바꾸지 않는다', async () => {
  const env = await sent();
  await env.calls[0].fail(lost());
  env.starts.retry('p1');
  await env.calls[1].fail(contractError(409, 'topic_deleted'));
  assert.deepEqual(env.done, [['close'], ['clear', KEY], ['toast', '이 요청으로 만든 주제가 이미 삭제되어 목록을 다시 불러왔어요.'], ['reload']]);
  assert.deepEqual([env.store.get().starts, env.store.get().drafts], [{}, {}]);
  assert.equal(env.calls.length, 2);
});

test('보내는 중에 취소하면 늦은 결과를 버리고, 새 카드는 새 번호를 쓴다', async () => {
  const env = await sent();
  env.starts.cancel('p1');
  assert.deepEqual(env.done, [['close'], ['clear', KEY]]);
  env.write('다른 일');
  env.starts.start('p1');
  await settle();
  await env.calls[0].ok();
  assert.deepEqual(env.start(), { state: 'sending', clientId: 'c2', firstSentAt: 1000, error: null });
  assert.equal(env.store.get().drafts[KEY].text, '다른 일');
  assert.equal(env.done.length, 2);
  await env.calls[1].ok();
  assert.deepEqual(env.done.at(-2), ['select', 't9']);
});

test('다른 창이 열려 있으면 그 창을 닫지 않는다', async () => {
  const env = await sent();
  env.store.update((s) => ({ ...s, sheet: { name: 'topics', arg: null } }));
  await env.calls[0].ok();
  assert.deepEqual(env.done, [['clear', KEY], ['select', 't9'], ['deliveries', 1]]);
});

test('로그아웃하면 사본을 버리고 늦은 결과도 남기지 않는다', async () => {
  const env = await sent();
  await env.calls[0].fail(lost());
  env.forget();
  // 사본이 남았다면 같은 프로젝트 id의 상태만으로 이전 사용자의 글이 다시 나간다.
  env.store.update((s) => ({ ...s, starts: { p1: { state: 'unknown', clientId: 'c1', firstSentAt: 1000, error: null } } }));
  env.starts.retry('p1');
  await settle();
  assert.equal(env.calls.length, 1);

  for (const finish of [(call) => call.ok(), (call) => call.fail(lost()), (call) => call.fail(contractError(422, 'no_recipient'))]) {
    const late = await sent();
    late.forget();
    await finish(late.calls[0]);
    assert.deepEqual([late.store.get().starts, late.done], [{}, []]);
  }
});

test('첨부를 읽는 사이 로그아웃하면 요청하지 않는다', async () => {
  let read;
  const env = setup({ inline: () => new Promise((resolve) => { read = resolve; }) });
  env.write('일');
  env.starts.start('p1');
  env.forget();
  read([]);
  await settle();
  assert.equal(env.calls.length, 0);
});

test('첨부를 읽지 못하면 보내지 않고 고칠 수 있게 한다', async () => {
  const env = await sent({ inline: async () => { throw Object.assign(new Error('x'), { kind: 'invalid', code: 'attachment_too_large' }); } });
  assert.equal(env.calls.length, 0);
  assert.deepEqual([env.start().state, env.start().error], ['failed', { kind: 'invalid', code: 'attachment_too_large' }]);
});

test('글자 수는 전송 한도 안에서도 이모지를 코드 포인트로 센다', () => {
  assert.equal(countChars(''), 0);
  assert.equal(countChars('가🙂e\u0301'), 4);
  assert.equal(countChars('🙂'.repeat(10000)), 10000);
  assert.equal(countChars('🙂'.repeat(20000) + '가'), 20001);
});

test('빈 글, 20,000자를 넘는 글, 받을 직원이 없는 글은 보내지 않는다', async () => {
  assert.equal(isSendable('  \n\t '), false);
  assert.equal(isSendable('가'.repeat(20000)), true);
  assert.equal(isSendable('🙂'.repeat(20000)), true);
  assert.equal(isSendable('가'.repeat(20001)), false);
  for (const text of ['  \n', '가'.repeat(20001), '@ghost 해 줘']) assert.equal((await sent({}, text)).calls.length, 0);
});

test('받는 직원은 글의 @이름, 없으면 프로젝트 담당이다', () => {
  const read = (text, project = PROJECT) => {
    const { state, members } = recipientOf(text, project);
    return [state, members.map((member) => member.profile)];
  };
  assert.deepEqual(read('정리 부탁'), ['lead', ['atlas']]);
  assert.deepEqual(read('@nova @Mira에게 @NOVA 정리'), ['mentioned', ['nova', 'mira']]);
  assert.deepEqual(read('첫 줄\n@아틀라스에게, 부탁'), ['mentioned', ['atlas']]);
  assert.deepEqual(read('user@example.com 으로'), ['lead', ['atlas']]);
  assert.deepEqual(read('@Atlasia 해 줘'), ['unknown', []]);
  assert.deepEqual(read('@nova @ghost'), ['unknown', []]);
  assert.deepEqual(read('@ 골뱅이만'), ['lead', ['atlas']]);
  assert.deepEqual(read('일', { ...PROJECT, lead_profile: null }), ['none', []]);
  assert.deepEqual(recipientOf('일', undefined), { state: 'none', members: [] });
  const long = { ...PROJECT, members: [...MEMBERS, { profile: 'nova-x', display_name: '' }] };
  assert.deepEqual(read('@nova-x에게', long), ['mentioned', ['nova-x']]);
});

test('쓰는 사이 헤드가 바뀌면 새 헤드를 지정해야 보낼 수 있다', () => {
  const crew = [{ profile: 'neo', display_name: '네오' }];
  const state = (text, start, profile = 'neo') => ({
    ...initialState(), projects: [{ id: 'p1', lead_profile: 'neo', members: crew }], head: { state: 'ready', profile, projectId: 'p1' },
    drafts: text ? { [KEY]: { text, to: [] } } : {}, starts: start ? { p1: { state: start } } : {},
  });
  assert.equal(headWarning(state('일'), 'p1', 'jarvis'), '헤드가 바뀌었어요. 이 초안을 보내려면 @neo로 받는 직원을 지정하세요.');
  assert.equal(headWarning(state('일', 'unknown'), 'p1', 'jarvis'), '헤드가 바뀌어 재전송할 수 없어요. 이전 요청 결과를 확인하세요.');
  assert.equal(headWarning(state('@neo 일'), 'p1', 'jarvis'), null);
  assert.equal(headWarning(state(''), 'p1', 'jarvis'), null);
  assert.equal(headWarning(state('일'), 'p1', 'neo'), null);
  assert.equal(headWarning(state('일', undefined, null), 'p1', 'jarvis'), null);
  assert.equal(headWarning(state('일'), 'p1', null), null);
  assert.equal(headWarning(state('일'), 'p2', 'jarvis'), null);
});

test('쓴 글이 있으면 닫지 않고, 이유는 보내는 중에만 알린다', () => {
  const { canClose, onBlocked } = sheets.newtopic;
  const arg = { projectId: 'p1' };
  const texts = [];
  const deps = (values) => ({ store: { get: () => ({ ...initialState(), ...values }) }, ui: { toast: (text) => texts.push(text) } });
  const drafts = { [KEY]: { text: '일', to: [] } };
  assert.equal(canClose(deps({}), arg), true);
  for (const state of [undefined, 'failed', 'unknown', 'expired', 'sending']) {
    const now = deps({ drafts, starts: state ? { p1: { state } } : {} });
    assert.equal(canClose(now, arg), false, state);
    onBlocked(now, arg);
    assert.equal(texts.length, state === 'sending' ? 1 : 0, state);
  }
});

/** 카드를 그릴 만큼만 있는 대역. 실제 모양과 누르기는 test_webapp_newbutton.py가 본다. */
class FakeNode {
  constructor(text = '') { Object.assign(this, { text, children: [], dataset: {}, hidden: false, classList: { toggle() {} } }); }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  get textContent() { return this.text + this.children.map((node) => node.textContent).join(''); }
  set textContent(value) { Object.assign(this, { text: value, children: [] }); }
  setAttribute(name) { if (name === 'hidden') this.hidden = true; }
  addEventListener() {}
  focus() {}
}

test('카드의 제목 바로 아래에 만들 프로젝트의 이름이 있다. 프로젝트가 없으면 그 줄이 없다', (t) => {
  const globals = {
    Node: FakeNode,
    ResizeObserver: class {},
    document: {
      createElement: () => new FakeNode(), createTextNode: (text) => new FakeNode(text), importNode: () => new FakeNode(),
      getElementById: () => ({ content: { querySelector: () => true } }),
    },
  };
  Object.assign(globalThis, globals);
  t.after(() => { for (const name of Object.keys(globals)) delete globalThis[name]; });

  const draw = (projectId, projects) => {
    let state = { ...initialState(), projects };
    const listeners = [];
    const body = new FakeNode();
    const store = { get: () => state, subscribe(fn) { listeners.push(fn); return () => {}; } };
    sheets.newtopic.mount(body, { projectId }, { store, session: {}, starts: {}, attach: { ready: () => true, onRefuse: () => () => {} } });
    const { children } = body.children[0];
    return {
      /** 보이는 줄의 글자. 제목부터 두 줄이다. */
      read: () => children.filter((node) => !node.hidden).slice(0, 2).map((node) => node.textContent),
      place: children.find((node) => node.dataset.testid === 'newtopic-place'),
      change(next) { state = { ...state, projects: next }; for (const fn of listeners) fn(); },
    };
  };

  const other = { ...PROJECT, id: 'p2', name: '회계 정리' };
  assert.deepEqual(draw('p2', [PROJECT, other]).read(), ['무엇을 할까요?', '회계 정리']);
  const card = draw('p1', [PROJECT, other]);
  assert.deepEqual(card.read(), ['무엇을 할까요?', '랜딩']);
  card.change([{ ...PROJECT, name: '새 랜딩' }, other]);
  assert.deepEqual(card.read(), ['무엇을 할까요?', '새 랜딩'], '열려 있는 사이 이름이 바뀌었다');
  card.change([other]);
  assert.equal(card.place.hidden, true, '열려 있는 사이 지워졌다');
  assert.equal(draw(null, []).place.hidden, true, '프로젝트가 하나도 없다');
});

test('글이나 첨부가 있으면 내용이 있는 카드다', () => {
  const state = initialState();
  assert.equal(hasContent(state, 'p1'), false);
  assert.equal(hasContent({ ...state, drafts: { [KEY]: { text: ' ', to: [] } } }, 'p1'), true);
  assert.equal(hasContent({ ...state, uploads: { [KEY]: [{ id: 'u1' }] } }, 'p1'), true);
  assert.equal(hasContent({ ...state, uploads: { [KEY]: [] } }, 'p1'), false);
});
