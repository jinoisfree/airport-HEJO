// 맥 ConversationCopyTests.swift와 같은 장면을 쓴다. 시각은 그 시험처럼 KST로 고정한다.
process.env.TZ = 'Asia/Seoul';

import test from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { conversationText, copyConversation, copyNotice, watchCopy } from '../../dashboard/webapp/js/copytext.js';

const TOPIC = { id: 'topic_a', project_id: 'p1', flight_code: 'HJ001', title: '헤드라인 후보' };
const PROJECT = {
  id: 'p1', name: '랜딩 페이지',
  members: [{ profile: 'atlas', display_name: 'Atlas' }, { profile: 'blank', display_name: '' }],
};
const settle = () => new Promise((resolve) => setImmediate(resolve));

const message = (id, seq, minute, values = {}) => ({
  id, seq, author_kind: 'agent', author_profile: 'atlas', text: '', state: 'completed', card: null, activities: [],
  created_at: `2026-03-05T00:${String(minute).padStart(2, '0')}:00Z`, ...values,
});
const mine = (id, seq, minute, text) => message(id, seq, minute, { author_kind: 'user', author_profile: null, text });

const PAGES = {
  first: {
    items: [
      message('m5', 5, 5, { text: '일부 답', state: 'failed' }),
      message('m6', 6, 6, { author_profile: 'nova', text: '여기까지', state: 'cancelled' }),
      message('m7', 7, 7, { text: '쓰는 중', state: 'streaming' }),
    ],
    page: { limit: 100, before: 'cur_2', after: null },
  },
  cur_2: {
    items: [mine('m3', 3, 3, '카드 보여 줘'), message('m4', 4, 4, { text: '카드 글', card: { markdown: '**카드 본문**' } })],
    page: { limit: 100, before: 'cur_1', after: null },
  },
  cur_1: { items: [mine('m1', 1, 0, '처음 질문'), message('m2', 2, 1, { text: '답 1' })], page: { limit: 100, before: null, after: null } },
};
const FULL = [
  'HJ001 랜딩 페이지 → 헤드라인 후보',
  '',
  '[2026-03-05 09:00] 나: 처음 질문',
  '[2026-03-05 09:01] Atlas: 답 1',
  '[2026-03-05 09:03] 나: 카드 보여 줘',
  '[2026-03-05 09:04] Atlas: **카드 본문**',
  '[2026-03-05 09:05] Atlas: 일부 답 (실패)',
  '[2026-03-05 09:06] nova: 여기까지 (중지됨)',
].join('\n');

const failure = (kind, code = null) => Object.assign(new Error(kind), { kind, code });
const names = (profile) => ({ atlas: 'Atlas' })[profile] ?? profile;

/** `pages`의 값이 Error면 그 쪽의 읽기가 실패한다. 읽기는 `release()`까지 멈출 수 있다. */
function setup({ pages = PAGES, clipboard, ClipboardItem = FakeItem, items = [TOPIC], hold = false } = {}) {
  let state = { ...initialState(), phase: 'ready', projects: [PROJECT], topics: { ...initialState().topics, items } };
  let release;
  const gate = hold ? new Promise((resolve) => { release = resolve; }) : null;
  const env = { asked: [], topicReads: 0, copied: [], writes: 0, release: () => release() };
  env.setState = (change) => { state = { ...state, ...change }; };
  const written = clipboard === undefined ? {
    async write([item]) {
      env.writes += 1;
      const blob = await item.data['text/plain'];
      assert.equal(blob.type, 'text/plain');
      env.copied.push(await blob.text());
    },
    async writeText(value) { env.copied.push(value); },
  } : clipboard;
  env.deps = {
    window: { navigator: { clipboard: written }, ClipboardItem, Blob },
    store: { get: () => state },
    session: {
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
        return result;
      },
    },
    api: {
      async topic(id) { env.topicReads += 1; return { ...TOPIC, id }; },
      async messages(topicId, options) {
        env.asked.push([topicId, options]);
        await gate;
        const page = pages[options.before ?? 'first'];
        if (page instanceof Error) throw page;
        return page;
      },
    },
  };
  return env;
}

class FakeItem {
  constructor(data) { this.data = data; }
}

test('순서가 섞이거나 겹쳐 와도 seq 순서로 한 번씩, 머리 한 줄과 빈 줄 뒤에 적는다', () => {
  const messages = [message('m2', 2, 1, { text: '답 1' }), mine('m1', 1, 0, '처음 질문'), message('m2', 2, 1, { text: '답 1' })];
  assert.equal(conversationText({ topic: TOPIC, projectName: 'flowave', messages, nameOf: names }),
    'HJ001 flowave → 헤드라인 후보\n\n[2026-03-05 09:00] 나: 처음 질문\n[2026-03-05 09:01] Atlas: 답 1');
});

test('실패·중지는 뒤에 표시하고, 쓰는 중인 답과 활동은 넣지 않는다', () => {
  const messages = [
    message('a', 1, 0, { text: '일부 답', state: 'failed' }),
    message('b', 2, 1, { state: 'failed' }),
    message('c', 3, 2, { author_profile: 'nova', text: '여기까지', state: 'cancelled' }),
    message('d', 4, 3, { text: '쓰는 중', state: 'streaming' }),
    message('e', 5, 4, { text: '도구 쓴 답', activities: [{ name: 'web_search', context: '경쟁 사이트' }] }),
  ];
  assert.deepEqual(conversationText({ topic: TOPIC, messages, nameOf: names }).split('\n'), [
    'HJ001 → 헤드라인 후보', '',
    '[2026-03-05 09:00] Atlas: 일부 답 (실패)',
    '[2026-03-05 09:01] Atlas: (실패)',
    '[2026-03-05 09:02] nova: 여기까지 (중지됨)',
    '[2026-03-05 09:04] Atlas: 도구 쓴 답',
  ]);
});

test('카드 본문, 여러 줄, 모르는 직원과 읽을 수 없는 시각', () => {
  const messages = [
    message('a', 1, 0, { text: '카드 글', card: { markdown: '**카드 본문**' } }),
    message('b', 2, 0, { text: '마크다운 없음', card: { markdown: '' } }),
    message('c', 3, 0, { author_profile: null, text: '줄1\n줄2' }),
    message('d', 4, 0, { ...mine('d', 4, 0, '시각 이상'), created_at: '어제' }),
  ];
  assert.deepEqual(conversationText({ topic: TOPIC, projectName: '  ', messages, nameOf: names }).split('\n'), [
    'HJ001 → 헤드라인 후보', '',
    '[2026-03-05 09:00] Atlas: **카드 본문**',
    '[2026-03-05 09:00] Atlas: 마크다운 없음',
    '[2026-03-05 09:00] 직원: 줄1', '줄2',
    '[어제] 나: 시각 이상',
  ]);
});

test('맨 앞 쪽까지 모두 읽어 한 글로 복사한다', async () => {
  const env = setup();
  assert.deepEqual(await copyConversation(env.deps, 'topic_a'), { ok: true, count: 6, error: null });
  assert.deepEqual(env.asked, [null, 'cur_2', 'cur_1'].map((before) => ['topic_a', { before, limit: 100 }]));
  assert.deepEqual(env.copied, [FULL]);
  assert.equal(env.topicReads, 0);
});

test('클립보드 쓰기는 누른 그 자리에서 시작한다', async () => {
  const env = setup({ hold: true });
  const done = copyConversation(env.deps, 'topic_a');
  assert.equal(env.writes, 1);
  assert.deepEqual(env.copied, []);
  env.release();
  assert.equal((await done).ok, true);
  assert.deepEqual(env.copied, [FULL]);
});

test('직원 이름이 비면 프로필, 목록에 없는 주제는 따로 읽는다', async () => {
  const pages = { first: { items: [message('m1', 1, 0, { author_profile: 'blank', text: '답' })], page: { before: null } } };
  const env = setup({ pages, items: [] });
  assert.equal((await copyConversation(env.deps, 'topic_a')).ok, true);
  assert.equal(env.topicReads, 1);
  assert.deepEqual(env.copied, ['HJ001 랜딩 페이지 → 헤드라인 후보\n\n[2026-03-05 09:00] blank: 답']);
});

test('한 쪽이라도 읽지 못하면 클립보드를 바꾸지 않고 그 까닭을 준다', async () => {
  const env = setup({ pages: { ...PAGES, cur_1: failure('network', 'timeout') } });
  const result = await copyConversation(env.deps, 'topic_a');
  assert.deepEqual(result, { ok: false, count: 0, error: { kind: 'network', code: 'timeout' } });
  assert.deepEqual(env.copied, []);
  assert.match(copyNotice(result), /^대화를 복사하지 못했어요: 서버에 연결하지 못했어요/);
});

test('서버가 같은 쪽을 되풀이하면 끝없이 읽지 않는다', async () => {
  const env = setup({ pages: { ...PAGES, cur_1: { ...PAGES.cur_1, page: { before: 'cur_2' } } } });
  const { ok, error } = await copyConversation(env.deps, 'topic_a');
  assert.deepEqual([ok, error.kind], [false, 'server']);
  assert.equal(env.asked.length, 3);
  assert.deepEqual(env.copied, []);
});

test('빈 대화는 머리만 복사한다', async () => {
  const env = setup({ pages: { first: { items: [], page: { before: null } } } });
  const result = await copyConversation(env.deps, 'topic_a');
  assert.deepEqual(result, { ok: true, count: 0, error: null });
  assert.deepEqual(env.copied, ['HJ001 랜딩 페이지 → 헤드라인 후보\n']);
  assert.equal(copyNotice(result), '대화 0개를 복사했어요');
});

test('글의 약속을 받지 못하는 브라우저에서는 다 읽은 뒤 글자로 쓴다', async () => {
  class OldItem {
    constructor() { throw new TypeError('약속을 받지 않는다'); }
  }
  for (const ClipboardItem of [undefined, OldItem]) {
    const env = setup();
    env.deps.window.ClipboardItem = ClipboardItem;
    assert.deepEqual(await copyConversation(env.deps, 'topic_a'), { ok: true, count: 6, error: null });
    assert.deepEqual([env.writes, env.copied], [0, [FULL]]);
  }
});

test('브라우저가 쓰기를 막으면 바로 알리고 더 읽지 않는다', async () => {
  const denied = { write: () => Promise.reject(new Error('NotAllowedError')) };
  for (const clipboard of [denied, null]) {
    const env = setup({ clipboard });
    const result = await copyConversation(env.deps, 'topic_a');
    assert.deepEqual([result.ok, result.error.code], [false, 'clipboard_blocked']);
    assert.match(copyNotice(result), /클립보드 쓰기를 막았어요/);
    await settle();
    await settle();
    assert.ok(env.asked.length <= 1, `${env.asked.length}쪽을 읽었다`);
  }
});

test('복사하는 중에 다시 부르면 아무 일도 하지 않는다', async () => {
  const env = setup({ hold: true });
  const first = copyConversation(env.deps, 'topic_a');
  assert.deepEqual(await copyConversation(env.deps, 'topic_a'), { ok: false, count: 0, error: null });
  assert.deepEqual([env.writes, env.asked.length], [1, 1]);
  env.release();
  assert.equal((await first).ok, true);
  assert.equal((await copyConversation(env.deps, 'topic_a')).ok, true);
});

test('읽는 사이 사용자가 바뀌면 이전 대화를 복사하지 않고 알리지도 않는다', async () => {
  const env = setup({ hold: true });
  const done = copyConversation(env.deps, 'topic_a');
  env.setState({ epoch: 1 });
  env.release();
  const result = await done;
  assert.deepEqual(result, { ok: false, count: 0, error: null });
  assert.equal(copyNotice(result), '');
  assert.deepEqual([env.copied, env.asked.length], [[], 1]);
});

test('시작과 끝을 알린다', async () => {
  const env = setup();
  const seen = [];
  const off = watchCopy((event) => seen.push(event));
  const result = await copyConversation(env.deps, 'topic_a');
  assert.deepEqual(seen, [{ topicId: 'topic_a', result: null }, { topicId: 'topic_a', result }]);
  assert.equal(copyNotice(result), '대화 6개를 복사했어요');
  off();
  await copyConversation(env.deps, 'topic_a');
  assert.equal(seen.length, 2);
});
