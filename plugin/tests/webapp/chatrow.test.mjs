// 말풍선 한 줄의 공개 결과(보이는 칸과 글자, 누르면 부르는 것)를 확인한다. 브라우저는 작은 대역으로 채운다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

process.env.TZ = 'Asia/Seoul';   // 시각을 글자 그대로 견준다

class FakeNode {
  static TEXT_NODE = 3;
  constructor() { this.childNodes = []; this.parentNode = null; }
  get firstChild() { return this.childNodes[0] ?? null; }
  get lastChild() { return this.childNodes.at(-1) ?? null; }
  append(...nodes) {
    for (const item of nodes) {
      const node = item instanceof FakeNode ? item : new FakeText(item);
      node.remove();
      node.parentNode = this;
      this.childNodes.push(node);
    }
  }
  remove() {
    if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1);
    this.parentNode = null;
  }
  replaceWith(node) {
    node.remove();
    this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1, node);
    node.parentNode = this.parentNode;
    this.parentNode = null;
  }
  replaceChildren(...nodes) {
    for (const child of [...this.childNodes]) child.remove();
    this.append(...nodes);
  }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(new FakeText(value)); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); this.nodeType = 3; this.nodeName = '#text'; }
  get textContent() { return this.data; }
  appendData(value) { this.data += value; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    this.nodeName = tag.toUpperCase(); this.nodeType = 1;
    this.attributes = {}; this.dataset = {}; this.className = ''; this.listeners = {}; this.styles = {}; this.drawn = []; this.isDisabled = false;
    this.style = { setProperty: (name, value) => { this.styles[name] = value; } };
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      add: (name) => { if (!names().includes(name)) this.className = [...names(), name].join(' '); },
      remove: (name) => { this.className = names().filter((item) => item !== name).join(' '); },
      toggle: (name, on) => { if (on) this.classList.add(name); else this.classList.remove(name); },
      contains: (name) => names().includes(name),
    };
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return name === 'class' ? this.className : name.startsWith('data-') ? this.dataset[name.slice(5)] ?? null : this.attributes[name] ?? null; }
  getAttributeNames() { return [...(this.className ? ['class'] : []), ...Object.keys(this.attributes), ...Object.keys(this.dataset).map((name) => `data-${name}`)]; }
  /** 표와 코드 상자만 찾는다. */
  querySelectorAll(selector) {
    assert.equal(selector, '.md-table, .md-code pre');
    return [...within(this)].filter((node) => node.classList.contains('md-table') || (node.nodeName === 'PRE' && node.closest('.md-code')));
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  get disabled() { return this.isDisabled; }
  set disabled(value) { this.isDisabled = Boolean(value); }
  get width() { return Number(this.attributes.width); }
  get height() { return Number(this.attributes.height); }
  getContext() { return { drawImage: (...values) => this.drawn.push(values) }; }
  focus() {}
  addEventListener(name, fn) { (this.listeners[name] ??= []).push(fn); }
  closest(selector) {
    const names = selector.split(', ');
    const isMatch = (node) => names.some((name) => (name.startsWith('.') ? node.classList.contains(name.slice(1)) : node.nodeName === name.toUpperCase()));
    for (let node = this; node instanceof FakeElement; node = node.parentNode) if (isMatch(node)) return node;
    return null;
  }
  fire(name, more) {
    const path = [];
    for (let node = this; node; node = node.parentNode) path.push(node);
    for (const node of path) for (const fn of node.listeners[name] ?? []) fn({ target: this, currentTarget: node, clientX: 0, clientY: 0, ...more });
  }
  /** 비활성 버튼은 눌러지지 않고, 누름은 바깥으로 올라간다. */
  click(more) { if (!this.disabled) this.fire('click', more); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: ({ name }) => { const node = new FakeElement('svg'); node.dataset.icon = name; return node; },
  getElementById: () => ({ content: { querySelector: (selector) => ({ name: /data-icon="(.+)"/.exec(selector)[1] }) } }),
};

const { createRow } = await import('../../dashboard/webapp/js/views/chatrow.js');
const { applyChatEvent, emptyChat, holdStreams, mergeMessagePage, replayMessages } = await import('../../dashboard/webapp/js/store.js');

// ── 도우미 ──

const settle = () => new Promise((resolve) => { setImmediate(resolve); });
const isShown = (node) => { for (let item = node; item; item = item.parentNode) if (item.hidden) return false; return true; };
function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement) { yield child; yield* within(child); }
}
const all = (row, id) => [...within(row.node)].filter((node) => node.dataset.testid === id && isShown(node));
const one = (row, id) => all(row, id)[0] ?? null;
const text = (row, id) => one(row, id)?.textContent ?? null;
const icons = (node) => [...within(node)].filter((item) => item.dataset.icon).map((item) => item.dataset.icon);
const byClass = (row, name) => [...within(row.node)].filter((node) => node.classList.contains(name) && isShown(node));
const button = (row, label) => [...within(row.node)].find((node) => node.nodeName === 'BUTTON' && node.textContent === label && isShown(node));

const PROJECTS = [
  { id: 'head', name: '관제실', kind: 'head', members: [{ profile: 'jarvis', display_name: '자비스' }] },
  { id: 'web', name: '웹앱', kind: 'team', members: [{ profile: 'mina', display_name: '미나' }, { profile: 'dodo', display_name: '도도' }] },
];
const CONTEXT = { projects: PROJECTS, photo: null, projectId: 'head', buttons: null, isInstagram: false, rating: null, deliveries: [], retryable: false, isSolo: false, isLatest: true };
const START = Date.parse('2026-12-23T13:00:00Z');
const MESSAGE = {
  id: 'm1', topic_id: 't1', seq: 1, state: 'completed', recipients: ['jarvis'], cleared: false, error: null, delivery_id: 'd1',
  created_at: '2026-12-23T13:00:00Z', completed_at: '2026-12-23T13:00:09Z', activities: [], attachments: [], artifacts: [], card: null,
};
const mine = (more) => ({ ...MESSAGE, author_kind: 'user', author_profile: null, text: '부탁해', ...more });
const agent = (more) => ({ ...MESSAGE, author_kind: 'agent', author_profile: 'jarvis', text: '했어요', ...more });
const activity = (id, name, state = 'done', more = {}) => ({
  id, kind: name.startsWith('skill') ? 'skill' : 'tool', name, label: name, context: null, state,
  started_at: '2026-12-23T13:00:00Z', ended_at: state === 'running' ? null : '2026-12-23T13:00:02Z', ...more,
});

/** 부른 것을 적어 두는 deps. 시계와 타이머는 시험이 움직인다. */
function setup(own = {}) {
  const calls = [];
  const note = (name, result) => (...values) => { calls.push([name, ...values]); return typeof result === 'function' ? result(...values) : result; };
  const waiting = new Map();
  const watched = [];
  let clock = START;
  let nextTimer = 0;
  const lab = {
    calls, waiting, watched, isCalm: false, isSelecting: false, forget: null, state: { topics: { items: [{ id: 't9', flight_code: 'HJ009' }] } },
    named: (name) => calls.filter(([key]) => key === name).map(([, ...values]) => values),
    /** 시간을 보내며 때가 된 타이머를 순서대로 부른다. */
    pass(ms) {
      const end = clock + ms;
      for (;;) {
        const [id, next] = [...waiting].sort(([, a], [, b]) => a.at - b.at)[0] ?? [];
        if (!next || next.at > end) break;
        waiting.delete(id);
        clock = next.at;
        next.fn();
      }
      clock = end;
    },
    sized: [],
    /** 배치가 끝났다. 새로 지켜보거나 크기가 바뀐 본문을 알린다. */
    layOut(nodes) { for (const { fn, fresh } of lab.sized) { const found = nodes ?? [...fresh]; fresh.clear(); if (found.length) fn(found.map((target) => ({ target }))); } },
    /** 지켜보던 것이 화면에 들어왔다. */
    appear() { for (const item of watched.filter(({ isOn }) => isOn)) item.fn([{ isIntersecting: true }]); },
  };
  lab.deps = {
    now: () => clock,
    timers: { set: (fn, ms) => { nextTimer += 1; waiting.set(nextTimer, { fn, at: clock + ms }); return nextTimer; }, clear: (id) => { waiting.delete(id); } },
    store: { get: () => lab.state },
    api: { avatar: note('avatar', (profile, version) => ({ profile, version })) },
    session: {
      request: async (call) => ({ ok: true, stale: false, value: await call(), error: null }), onForget: (fn) => { lab.forget = fn; }, currentTopic: () => null,
      selectTopic: note('selectTopic'), rate: note('rate'), openArtifact: note('openArtifact'), retryDelivery: note('retry', async () => ({ ok: true, error: null })),
    },
    ui: { toast: note('toast'), open: note('open') },
    outbox: { send: note('send') },
    attach: { image: note('image', async () => ({ width: 400, height: 200 })) },
    window: {
      devicePixelRatio: 3, matchMedia: () => ({ matches: lab.isCalm }), getSelection: () => ({ isCollapsed: !lab.isSelecting }), navigator: { clipboard: { writeText: note('write', async () => {}) } },
      createImageBitmap: async () => ({ width: 100, height: 100, close: note('close') }),
      ResizeObserver: class {
        constructor(fn) { Object.assign(this, { fn, nodes: new Set(), fresh: new Set() }); lab.sized.push(this); }
        observe(node) { this.nodes.add(node); this.fresh.add(node); }
        unobserve(node) { this.nodes.delete(node); this.fresh.delete(node); }
      },
      IntersectionObserver: class {
        constructor(fn) { this.item = { fn, isOn: false }; watched.push(this.item); }
        observe() { this.item.isOn = true; }
        disconnect() { this.item.isOn = false; }
      },
    },
    ...own,
  };
  lab.row = (message, context = {}) => {
    const row = createRow(message, lab.deps);
    row.update(message, { ...CONTEXT, ...context });
    return row;
  };
  return lab;
}

// ── 다시 그리기 ──

test('값과 메시지의 참조가 그대로면 아무것도 다시 그리지 않는다', () => {
  const { row: open } = setup();
  const message = agent();
  const row = open(message);
  const [name] = byClass(row, 'chatrow-name');
  one(row, 'message-text').firstChild.replaceChildren('손댄 글');
  name.textContent = '손댄 이름';
  row.update(message, { ...CONTEXT });
  assert.equal(text(row, 'message-text'), '손댄 글');
  assert.equal(name.textContent, '손댄 이름');
  row.update(message, { ...CONTEXT, rating: { value: 'good', saving: false, error: null } });
  assert.equal(name.textContent, '자비스');
  assert.equal(text(row, 'message-text'), '손댄 글', '평가만 바뀌면 본문은 그대로 둔다');
  assert.equal(one(row, 'rate-good').getAttribute('aria-pressed'), 'true');
});

test('글이 이어지는 동안 지난 조각과 머리의 노드를 그대로 쓴다', () => {
  const { row: open } = setup();
  const row = open(agent({ state: 'streaming', text: '첫 문단\n\n둘째' }));
  const [first] = one(row, 'message-text').firstChild.childNodes;
  const copy = one(row, 'message-copy');
  row.update(agent({ state: 'streaming', text: '첫 문단\n\n둘째 문단이 이어진다' }), CONTEXT);
  assert.equal(one(row, 'message-text').firstChild.childNodes[0], first);
  assert.equal(one(row, 'message-copy'), copy);
  assert.equal(text(row, 'message-text'), '첫 문단둘째 문단이 이어진다');
  assert.deepEqual(row.pieces, [{ text: '첫 문단\n\n둘째 문단이 이어진다' }]);
});

// 도구 경계는 프레임보다 빨리 올 수 있다. 화면을 갱신하지 않고 실제 이벤트를 먼저 모은다.
function replyStream(more = {}) {
  let chat = emptyChat('t1');
  let index = 0;
  function receive(type, data) {
    chat = applyChatEvent(chat, { type, data: { topic_id: 't1', message_id: 'm1', ...data } });
  }
  receive('message.created', { message: agent({ state: 'streaming', text: '', ...more }) });
  return {
    get message() { return chat.items[0]; },
    say(text) { receive('message.delta', { index: index++, text }); },
    use(item, prelude) { receive('message.activity', { activity: item, delivery_id: 'd1', prelude }); },
    finish(text, preludes) { receive('message.completed', { message: agent({ text, preludes, ...more }) }); },
    reconnect() { chat = holdStreams(chat); },
    reload(message, events = []) {
      const page = { items: [message], page: { before: null } };
      chat = replayMessages(mergeMessagePage({ chat, sends: [] }, 't1', page, 'latest'), events).chat;
    },
  };
}
const bubbleTexts = (row) => byClass(row, 'chatrow-bubble').map((node) => node.textContent);

test('직원의 도구 사이 말만 나뉘고 완료·다시 읽기 뒤에도 평가와 복사는 답 전체에 한 번이다', () => {
  const lab = setup();
  const turn = replyStream();
  turn.use(activity('a0', 'read_file', 'running'));
  turn.say('잠깐');
  turn.use(activity('thought', 'thinking', 'running', { kind: 'thinking' }));
  turn.say('만요.');
  turn.use(activity('a1', 'web_search', 'running'));
  turn.use(activity('parallel', 'read_file', 'running'));
  turn.say('더');
  turn.use(activity('a1', 'web_search', 'running'));
  turn.use(activity('a1', 'web_search', 'done'));
  turn.say(' 볼게요.');
  turn.use(activity('a2', 'skill_view', 'running'));
  turn.say('\n\n');
  turn.use(activity('a3', 'web_extract', 'running'));
  const row = lab.row(turn.message);
  assert.deepEqual(bubbleTexts(row), ['잠깐만요.', '더 볼게요.']);
  const first = byClass(row, 'chatrow-bubble')[0];
  turn.say('**결과**입니다.\n\n두 문단입니다.');
  const expected = ['잠깐만요.', '더 볼게요.', '결과입니다.두 문단입니다.'];
  row.update(turn.message, CONTEXT);
  assert.deepEqual(bubbleTexts(row), expected);
  const full = '**결과**입니다.\n\n두 문단입니다.';
  const preludes = ['잠깐만요.', '더 볼게요.'].map((text, index) => ({ index, text, in_text: false }));
  turn.finish(full, preludes);
  row.update(turn.message, CONTEXT);
  assert.deepEqual(bubbleTexts(row), expected);
  assert.equal(byClass(row, 'chatrow-bubble')[0], first);
  const saved = agent({ text: full, preludes });
  assert.deepEqual(bubbleTexts(setup().row(saved)), expected, '다른 기기에서 처음 읽어도 같다');
  turn.reload(saved);
  row.update(turn.message, CONTEXT);
  assert.deepEqual(bubbleTexts(row), expected);
  assert.deepEqual(row.pieces, [{ text: full }], '낭독할 원문도 그대로다');
  assert.equal(all(row, 'message-copy').length, 1);
  assert.equal(all(row, 'rate-good').length, 1);
  one(row, 'message-copy').click();
  one(row, 'rate-good').click();
  assert.deepEqual(lab.named('write'), [[full]]);
  assert.deepEqual(lab.named('rate'), [['m1', 'good']]);
});

test('고르기 카드가 붙은 답도 앞말을 나누고, 침묵 표시뿐인 본문은 보이지 않는다', () => {
  const card = {
    id: 'chc_example_1', question: '어디에 둘까요?', options: [{ id: 'left', label: '왼쪽' }, { id: 'right', label: '오른쪽' }],
    state: 'waiting', selected_id: null, created_at: '2026-12-29T01:00:00Z', expires_at: '2026-12-30T01:00:00Z', resolved_at: null,
  };
  const more = { preludes: [{ index: 0, text: '확인할게요.', in_text: false }], choice_cards: [card] };
  const row = setup().row(agent({ text: '골라 주세요.', ...more }));
  assert.deepEqual(bubbleTexts(row), ['확인할게요.', '골라 주세요.']);
  assert.equal(all(row, 'choice-card').length, 1);
  const silent = setup().row(agent({ text: '[SILENT]', ...more }));
  assert.ok(!silent.node.textContent.includes('SILENT'));
  assert.equal(all(silent, 'choice-card').length, 1);
});

test('활동 앞말은 재생 때 한 번만 붙고, 페이지에 포함된 글과 같은 문장으로 시작하는 보고도 남는다', () => {
  const turn = replyStream();
  const first = { index: 0, text: '기다려요.', in_text: false };
  const second = { index: 1, text: '확인👩‍💻', in_text: true };
  const step = activity('a1', 'web_search', 'running');
  turn.use(step, first);
  turn.use(step, first);
  const row = setup().row(turn.message);
  assert.deepEqual(bubbleTexts(row), [first.text]);
  turn.say(second.text);
  turn.use(activity('a2', 'read_file', 'running'), second);
  turn.say('확인👩‍💻 맞아요.');
  row.update(turn.message, CONTEXT);
  const expected = [first.text, second.text, '확인👩‍💻 맞아요.'];
  assert.deepEqual(bubbleTexts(row), expected);
  const page = agent({ state: 'streaming', text: turn.message.text, preludes: [first, second] });
  assert.deepEqual(bubbleTexts(setup().row(page)), expected);
  row.update(page, { ...CONTEXT, isCustomer: true });
  assert.deepEqual(bubbleTexts(row), [page.text]);
  row.update({ ...page, text: '맞지 않는 본문' }, CONTEXT);
  assert.deepEqual(bubbleTexts(row), ['맞지 않는 본문']);
});

test('읽을 수 없는 앞말이 있더라도 다음 도구와 원문을 잃지 않는다', () => {
  const turn = replyStream({ preludes: {} });
  turn.say('답');
  turn.use(activity('a1', 'read_file', 'running'), { index: 0, text: '앞말', in_text: false });
  assert.deepEqual(bubbleTexts(setup().row(turn.message)), ['답']);
  assert.equal(turn.message.activities.length, 1);
});

test('고객 주제와 가져온 글, 바뀐 완료 본문과 재생된 도구에서는 말풍선을 추측하지 않는다', () => {
  const { row: open } = setup();
  const turn = replyStream();
  turn.say('찾는 중');
  turn.use(activity('a1', 'web_search', 'running'));
  turn.say('초안');
  const row = open(turn.message);
  assert.deepEqual(bubbleTexts(row), ['찾는 중', '초안']);
  row.update(turn.message, { ...CONTEXT, isCustomer: true });
  assert.deepEqual(bubbleTexts(row), ['찾는 중초안']);
  row.update(turn.message, { ...CONTEXT, isCustomer: false });
  assert.deepEqual(bubbleTexts(row), ['찾는 중', '초안']);
  turn.finish('교체한 보고입니다. 문장이 많아요.');
  row.update(turn.message, CONTEXT);
  assert.deepEqual(bubbleTexts(row), ['교체한 보고입니다. 문장이 많아요.']);
  const imported = replyStream({ delivery_id: null });
  imported.say('특별');
  imported.use(activity('a1', 'web_search', 'running'));
  imported.say(' 안내');
  assert.deepEqual(bubbleTexts(open(imported.message)), ['특별 안내']);
  const resumed = replyStream();
  resumed.say('앞');
  resumed.reconnect();
  resumed.use(activity('a1', 'web_search', 'running'));
  resumed.say('뒤');
  resumed.reload(agent({ state: 'streaming', text: '앞뒤' }), [{
    type: 'message.activity', data: { topic_id: 't1', message_id: 'm1', activity: activity('a2', 'read_file', 'running') },
  }]);
  resumed.say('끝');
  assert.deepEqual(bubbleTexts(open(resumed.message)), ['앞뒤끝']);
});

test('중단 안내는 마지막 말풍선에 한 번만 붙는다', () => {
  const { row: open } = setup();
  const turn = replyStream();
  turn.say('살펴볼게요.');
  turn.use(activity('a1', 'read_file', 'running'));
  turn.say('작성 중');
  const row = open({ ...turn.message, state: 'cancelled' });
  assert.deepEqual(bubbleTexts(row), ['살펴볼게요.', '작성 중중단됨']);
  assert.equal(all(row, 'message-undo').length, 1);
  row.update(agent({ text: '하나', state: 'cancelled' }), CONTEXT);
  const frame = byClass(row, 'chatrow-frame')[0];
  assert.equal(frame.childNodes[1].textContent, '중단됨', '안내 줄 여백을 위해 본문 바로 뒤에 둔다');
});

test('완료 때만 온 긴 보고도 앞말과 합친 길이로 서식을 정하고 앞말의 노드를 재사용한다', () => {
  const { row: open } = setup();
  const turn = replyStream();
  turn.say('**먼저** 볼게요.');
  turn.use(activity('a1', 'read_file', 'running'));
  const row = open(turn.message);
  const first = one(row, 'message-text').firstChild;
  assert.deepEqual(bubbleTexts(row), ['먼저 볼게요.']);
  const report = '**결과**' + '가'.repeat(19990);
  turn.finish(report, [{ index: 0, text: '**먼저** 볼게요.', in_text: false }]);
  row.update(turn.message, CONTEXT);
  assert.deepEqual(bubbleTexts(row), ['**먼저** 볼게요.', report]);
  assert.equal(byClass(row, 'chatrow-bubble')[0].firstChild, first);
});

test('결과물 안의 활동은 펜스를 자르지 않고 앞말과 보고만 나눈다', () => {
  const { row: open } = setup();
  const turn = replyStream();
  turn.say('기다려 주세요.');
  turn.use(activity('a1', 'web_search', 'running'));
  turn.say('\n````hejo-artifact id="a" type="document" title="보고서"\n내용');
  turn.use(activity('a2', 'read_file', 'running'));
  turn.say('\n````\n마침');
  const row = open(turn.message);
  assert.equal(bubbleTexts(row).length, 2);
  assert.equal(one(row, 'artifact-chip').closest('.chatrow-bubble'), byClass(row, 'chatrow-bubble')[1]);
  assert.doesNotMatch(row.node.textContent, /hejo-artifact/);
});

test('본문의 꺾쇠는 글자로 남고 그림이나 버튼이 되지 않는다', () => {
  const { row: open } = setup();
  const row = open(agent({ text: '<img src=x onerror=a()> <svg></svg>' }));
  assert.equal(text(row, 'message-text'), '<img src=x onerror=a()> <svg></svg>');
  assert.deepEqual([...within(one(row, 'message-text'))].map((node) => node.nodeName), ['DIV', 'P']);
});

test('결과물은 칩이 되어 누르면 열리고, 내 글의 결과물 모양은 글로 둔다', () => {
  const { row: open, named } = setup();
  const source = '앞\n````hejo-artifact id="a" type="document" title="보고서"\n내용\n````\n뒤';
  const row = open(agent({ text: source, artifacts: [{ artifact_id: 'art', version: 2, slug: 'a', kind: 'document', title: '보고서' }] }));
  assert.equal(row.pieces.length, 3);
  assert.equal(one(row, 'artifact-chip').dataset.artifactId, 'art');
  one(row, 'artifact-chip').click();
  assert.deepEqual(named('openArtifact'), [[row.pieces[1].chip]]);
  assert.deepEqual(open(mine({ text: source })).pieces, [{ text: source }]);
});

test('본문의 편명을 누르면 불러온 주제를 연다. 모르는 편명은 가만히 둔다', () => {
  const { row: open, named } = setup();
  const row = open(agent({ text: 'HJ009 그리고 HJ777' }));
  const [known, unknown] = byClass(row, 'md-chip');
  known.click(); unknown.click();
  assert.deepEqual(named('selectTopic'), [['t9']]);
});

/** 재는 횟수를 세며 상자의 폭을 정한다. */
function sizeBox(box, content, room) {
  const size = { content, room, reads: 0 };
  Object.defineProperties(box, { scrollWidth: { get() { size.reads += 1; return size.content; } }, clientWidth: { get: () => size.room } });
  return size;
}
const boxesOf = (row) => one(row, 'message-text').querySelectorAll('.md-table, .md-code pre');
const isWide = (box) => 'wide' in box.dataset;
const TABLE = '| 가 | 나 |\n|---|---|\n| 1 | 2 |';

test('옆으로 넘치는 표와 코드에만 표시가 있고, 폭이 바뀌면 다시 정한다', () => {
  const lab = setup();
  const rows = [lab.row(agent({ text: `${TABLE}\n\n글\n\n\`\`\`\n코드\n\`\`\`` })), lab.row(mine({ text: TABLE })), lab.row(agent())];
  const [table, code] = boxesOf(rows[0]);
  const sizes = [sizeBox(table, 500, 300), sizeBox(code, 300, 300), sizeBox(boxesOf(rows[1])[0], 200, 200)];
  assert.deepEqual(sizes.map(({ reads }) => reads), [0, 0, 0], '그리는 동안에는 재지 않는다');
  lab.layOut();
  assert.deepEqual([table, code, boxesOf(rows[1])[0]].map(isWide), [true, false, false]);
  assert.deepEqual([lab.sized.length, lab.sized[0].nodes.size], [1, 2], '하나를 함께 쓰고, 표나 코드가 없는 글은 보지 않는다');

  sizes[0].room = 500;
  sizes[1].room = 250;
  lab.layOut([one(rows[0], 'message-text')]);
  assert.deepEqual([table, code].map(isWide), [false, true]);

  for (const row of rows) row.destroy();
  assert.equal(lab.sized[0].nodes.size, 0, '줄이 지워지면 지켜보기를 끊는다');
});

test('답이 이어지는 동안 넘치는 표의 노드를 그대로 쓰고, 배치마다 한 번만 잰다', () => {
  const lab = setup();
  const row = lab.row(agent({ state: 'streaming', text: TABLE }));
  const [table] = boxesOf(row);
  const size = sizeBox(table, 500, 300);
  lab.layOut();
  for (const cell of ['3', '34']) {
    row.update(agent({ state: 'streaming', text: `${TABLE}\n| ${cell} |` }), CONTEXT);
    assert.equal(boxesOf(row)[0], table, '통째로 바꾸면 고른 글자와 옆으로 민 자리가 풀린다');
    const { reads } = size;
    lab.layOut();
    assert.deepEqual([isWide(table), size.reads], [true, reads + 1]);
  }
  row.update(agent({ text: '표가 없는 글' }), CONTEXT);
  assert.equal(lab.sized[0].nodes.size, 0);
});

// ── 내 글 ──

test('일반 글은 과거 글과 전달 상태 모두에서 읽음을 추정하지 않는다. 고객 글은 기존 표시를 유지한다', () => {
  const { row: open } = setup();
  assert.equal(one(open(mine()), 'message-read'), null);
  for (const state of ['queued', 'running', 'failed', 'done']) {
    assert.equal(one(open(mine(), { deliveries: [{ state, reply_message_id: 'm2' }] }), 'message-read'), null);
  }
  const message = mine();
  const row = open(message, { isCustomer: true, deliveries: [{ state: 'queued' }] });
  assert.equal(one(row, 'message-read'), null);
  row.update(message, { ...CONTEXT, isCustomer: true, deliveries: [{ state: 'running' }] });
  assert.ok(one(row, 'message-read').classList.contains('chatrow-read-new'));
});

/** 내 글 아래 줄에 보이는 글자. 읽음 자리로 비워 둔 것은 뺀다. */
function receiptOf(row) {
  const [blank] = byClass(row, 'chatrow-unread');
  const line = byClass(row, 'chatrow-receipt')[0].textContent;
  return blank ? line.slice(0, -blank.textContent.length) : line;
}

test('내 글 아래 줄은 그 글의 시각으로 시작하고, 지난 글이어도 날짜를 붙이지 않는다 (AC-2.2)', () => {
  const { row: open } = setup();
  const at = { created_at: '2026-12-22T05:02:00Z' };   // 지금(START)보다 하루 앞선 14:02
  const queued = { deliveries: [{ state: 'queued' }] };
  const team = { projectId: 'web' };
  const both = mine({ ...at, recipients: ['mina', 'dodo'] });
  for (const [message, context, expected, isRead] of [
    [both, team, '14:02 · 미나, 도도에게', false],
    [both, { ...team, ...queued }, '14:02 · 미나, 도도에게', false],
    [mine(at), {}, '14:02', false],
    [mine(at), queued, '14:02', false],
    [mine({ ...at, voice: { route: 'quick' } }), {}, '음성14:02', false],
  ]) {
    const row = open(message, context);
    assert.equal(receiptOf(row), expected);
    assert.equal(one(row, 'message-read') !== null, isRead, expected);
    assert.equal(byClass(row, 'chatrow-unread').length, 0, expected);
  }
});

test('시각을 읽을 수 없는 내 글 아래에는 수신자만 표시한다 (AC-2.5)', () => {
  const { row: open } = setup();
  for (const at of ['', null, '모름']) {
    assert.equal(receiptOf(open(mine({ created_at: at }))), '');
    assert.equal(receiptOf(open(mine({ created_at: at, recipients: ['mina'] }), { projectId: 'web' })), '미나에게');
    assert.equal(receiptOf(open(mine({ created_at: at }), { deliveries: [{ state: 'queued' }] })), '');
  }
});

test('직원이 여럿이면 받은 직원을 적고, 음성으로 보낸 글에는 표시가 있다', () => {
  const { row: open } = setup();
  const row = open(mine({ recipients: ['mina', 'dodo'], voice: { route: 'quick' } }), { projectId: 'web' });
  assert.equal(text(row, 'message-voice'), '음성');
  assert.equal(one(row, 'message-voice').getAttribute('aria-label'), '음성으로 보냄');
  assert.equal(byClass(row, 'chatrow-delivery')[0].textContent, '22:00 · 미나, 도도에게');
  assert.equal(one(open(mine()), 'message-voice'), null);
  assert.equal(one(row, 'message-copy'), null);
});

test('관제탑이 대신 쓴 지시는 원래 대화로 돌아갈 수 있다', () => {
  const { row: open, named } = setup();
  const row = open(mine({ route: { origin_topic_id: 't7', authored: 'head' } }));
  assert.ok(row.node.textContent.includes('관제탑이 대신 쓴 지시'));
  one(row, 'message-delegation').click();
  assert.deepEqual(named('selectTopic'), [['t7']]);
  assert.ok(open(mine({ route: { origin_topic_id: 't7', authored: 'user' } })).node.textContent.includes('관제탑이 연결한 글'));
});

// ── 직원 글의 머리 ──

test('평가: 고르면 그 값, 같은 것을 다시 누르면 null, 저장하는 동안에는 눌러지지 않는다', () => {
  const { row: open, named } = setup();
  const message = agent({ rating: 'good' });
  const row = open(message);
  assert.deepEqual(['good', 'neutral', 'bad'].map((name) => one(row, `rate-${name}`).getAttribute('aria-pressed')), ['true', 'false', 'false']);
  one(row, 'rate-good').click();
  one(row, 'rate-bad').click();
  assert.deepEqual(named('rate'), [['m1', null], ['m1', 'bad']]);
  // 지운 값(null)이 메시지의 옛 값보다 새것이다.
  row.update(message, { ...CONTEXT, rating: { value: null, saving: true, error: null } });
  assert.equal(one(row, 'rate-good').getAttribute('aria-pressed'), 'false');
  one(row, 'rate-good').click();
  assert.equal(named('rate').length, 2);
  row.update(message, { ...CONTEXT, rating: { value: 'good', saving: false, error: { kind: 'network' } } });
  assert.equal(text(row, 'rate-error'), '평가를 저장하지 못했어요.');
  assert.equal(one(open(agent({ state: 'streaming' })), 'rate-good'), null);
});

test('빈 답은 복사를 숨기고 숨은 단추를 눌러도 쓰거나 체크하지 않는다', async () => {
  const lab = setup();
  const row = lab.row(agent({ text: '  ', state: 'failed', preludes: [
    { index: 0, text: '준비', in_text: false },
    { index: 1, text: '확인', in_text: false },
  ] }));
  const copy = [...within(row.node)].find((node) => node.dataset.testid === 'message-copy');
  copy.click();
  await settle();
  assert.deepEqual([copy.hidden, lab.named('write'), icons(copy)], [true, [], ['copy']]);
  byClass(row, 'chatrow-bubble')[1].click();
  one(row, 'message-copy').click();
  assert.deepEqual(lab.named('write'), [['확인']]);
});

test('중단된 지난 답은 시각만 누르면 복사를 숨기고 안내 하나를 고르면 복사한다', () => {
  const lab = setup();
  const row = lab.row(agent({ text: '', state: 'cancelled', preludes: [
    { index: 0, text: '살펴볼게요.', in_text: false },
  ] }), { isLatest: false });
  toggleOf(row).click();
  assert.equal(one(row, 'message-copy'), null);
  byClass(row, 'chatrow-bubble')[0].click();
  one(row, 'message-copy').click();
  assert.deepEqual(lab.named('write'), [['살펴볼게요.']]);
});

test('나뉜 답은 누른 말풍선의 원문만 복사한다', () => {
  const lab = setup();
  const message = agent({ text: '확인**보고**', preludes: [
    { index: 0, text: '준비', in_text: false },
    { index: 1, text: '확인', in_text: true },
  ] });
  for (const isLatest of [true, false]) {
    const row = lab.row(message, { isLatest });
    for (const bubble of byClass(row, 'chatrow-bubble')) {
      bubble.firstChild.click();
      one(row, 'message-copy').click();
      if (!isLatest) bubble.click();
    }
  }
  assert.deepEqual(lab.named('write'), [['준비'], ['확인'], ['**보고**'], ['준비'], ['확인'], ['**보고**']]);
});

test('옛 서버의 도구 경계로 고른 말풍선은 갱신 뒤에도 그 말만 복사한다', () => {
  const lab = setup();
  const turn = replyStream();
  turn.say('확인 중');
  turn.use(activity('a1', 'read_file', 'running'));
  turn.say('초안');
  const row = lab.row(turn.message);
  byClass(row, 'chatrow-bubble')[0].click();
  turn.say(' 추가');
  row.update(turn.message, CONTEXT);
  one(row, 'message-copy').click();
  byClass(row, 'chatrow-bubble')[1].click();
  one(row, 'message-copy').click();
  assert.deepEqual(lab.named('write'), [['확인 중'], ['초안 추가']]);
});

test('복사는 누름 안에서 원문 그대로 쓰고 1.5초 동안 체크로 바뀐다', async () => {
  const lab = setup();
  const row = lab.row(agent({ text: '**원문** `그대로`\n' }));
  one(row, 'message-copy').click();
  assert.deepEqual(lab.named('write'), [['**원문** `그대로`\n']], '기다리지 않고 바로 쓴다');
  await settle();
  assert.deepEqual(icons(one(row, 'message-copy')), ['check']);
  lab.pass(1500);
  assert.deepEqual(icons(one(row, 'message-copy')), ['copy']);
  lab.deps.window.navigator.clipboard.writeText = async () => { throw new Error('막힘'); };
  one(row, 'message-copy').click();
  await settle();
  assert.equal(lab.named('toast')[0][1].tone, 'error');
  assert.deepEqual(icons(one(row, 'message-copy')), ['copy']);
  assert.equal(one(lab.row(agent({ text: '', state: 'failed' })), 'message-copy'), null);
});

test('사진이 없으면 맥과 같은 색과 첫 글자, 있으면 한 번만 읽어 모든 줄이 함께 쓴다', async () => {
  const lab = setup();
  const colors = Object.fromEntries(['jarvis', 'mina', 'dodo', '한글'].map((profile) => [profile, Number(one(lab.row(agent({ author_profile: profile })), 'message-avatar').dataset.color)]));
  // FNV-1a 32비트를 BigInt로 따로 센 값과 같아야 한다.
  const expected = (profile) => Number(new TextEncoder().encode(profile).reduce((hash, byte) => ((hash ^ BigInt(byte)) * 16777619n) % 2n ** 32n, 2166136261n) % 5n);
  for (const [profile, color] of Object.entries(colors)) assert.equal(color, expected(profile), profile);
  assert.equal(text(lab.row(agent()), 'message-avatar'), '자');

  const message = agent();
  const rows = [lab.row(message, { photo: 'v1' }), lab.row(agent({ id: 'm2' }), { photo: 'v1' })];
  assert.equal(text(rows[0], 'message-avatar'), '자', '읽는 동안에는 첫 글자다');
  await settle();
  for (const row of rows) assert.equal(one(row, 'message-avatar').firstChild.nodeName, 'CANVAS');
  assert.deepEqual(lab.named('avatar'), [['jarvis', 'v1']]);
  rows[0].update(message, { ...CONTEXT, photo: 'v2' });
  await settle();
  assert.deepEqual(lab.named('avatar'), [['jarvis', 'v1'], ['jarvis', 'v2']]);
  rows[0].update(message, CONTEXT);
  assert.equal(text(rows[0], 'message-avatar'), '자');
  lab.forget();
  lab.row(message, { photo: 'v2' });
  await settle();
  assert.equal(lab.named('avatar').length, 3, '사용자가 바뀌면 남은 사진을 쓰지 않는다');
});

test('사진을 읽지 못하면 첫 글자로 두고, 다음 줄에서 다시 읽는다', async () => {
  const lab = setup();
  lab.deps.window.createImageBitmap = async () => { throw new Error('깨진 그림'); };
  const row = lab.row(agent(), { photo: 'v1' });
  await settle();
  assert.equal(text(row, 'message-avatar'), '자');
  lab.row(agent({ id: 'm2' }), { photo: 'v1' });
  await settle();
  assert.equal(lab.named('avatar').length, 2);
});

test('혼자 있는 직원의 답은 이름을 화면 낭독기에만 남기고, 아니면 이름과 얼굴을 답 위에 보인다', async () => {
  const lab = setup();
  const message = agent();
  const row = lab.row(message, { isSolo: true, photo: 'v1' });
  const [head] = row.node.childNodes;
  assert.equal(head.className, 'sr-only');
  assert.equal(head.textContent, '자자비스');
  assert.equal(head.hidden, false, '감추면 화면 낭독기도 읽지 못한다');
  assert.equal(one(row, 'message-avatar'), null);
  await settle();
  assert.deepEqual(lab.named('avatar'), [], '보이지 않는 사진은 읽지 않는다');

  // 같은 프로젝트에 섞인 다른 직원의 글
  const other = lab.row(agent({ author_profile: 'mina' }), { isSolo: false });
  assert.equal(byClass(other, 'chatrow-head')[0].childNodes[1].textContent, '미나');
  assert.ok(one(other, 'message-avatar'));

  row.update(message, { ...CONTEXT, isSolo: false, photo: 'v1' });
  assert.equal(byClass(row, 'chatrow-head')[0], head, '직원이 늘면 이름이 나온다');
  await settle();
  assert.equal(one(row, 'message-avatar').firstChild.nodeName, 'CANVAS');
});

// ── 직원 글의 아래 줄 ──

const TOOLS = ['rate-good', 'rate-neutral', 'rate-bad', 'message-copy'];
const toolsOf = (row) => TOOLS.filter((id) => one(row, id));
const toggleOf = (row) => byClass(row, 'chatrow-when')[0] ?? null;
const clockOf = (message) => { const at = new Date(message.created_at); return `${String(at.getHours()).padStart(2, '0')}:${String(at.getMinutes()).padStart(2, '0')}`; };

test('시각·고급 표시·평가·복사는 답 아래에 그 순서로 있고, 마지막 답에서는 늘 보인다', () => {
  const { row: open } = setup();
  const message = agent({ voice: { route: 'deep' }, activities: [activity('a', 'terminal')] });
  for (const isSolo of [true, false]) {
    const row = open(message, { isSolo });
    const [tail] = byClass(row, 'chatrow-tail');
    const order = [...within(row.node)];
    assert.ok(order.indexOf(tail) > order.indexOf(one(row, 'message-text')));
    assert.ok(order.indexOf(tail) > order.indexOf(one(row, 'message-activity')));
    assert.deepEqual([...within(tail)].filter((node) => node.nodeName === 'TIME' || node.dataset.testid).map((node) => node.dataset.testid ?? node.textContent),
      [clockOf(message), 'message-deep', ...TOOLS]);
    assert.equal(toggleOf(row), null, '늘 보이는 답에는 꺼내는 단추가 없다');
    one(row, 'message-text').firstChild.click();
    assert.deepEqual(toolsOf(row), TOOLS, '눌러도 숨지 않는다');
  }
});

test('지난 답은 시각만 보이고, 말풍선이나 시각을 누르면 도구가 나오고 다시 누르면 숨는다', () => {
  const { row: open } = setup();
  const message = agent({ rating: 'good' });
  const row = open(message, { isLatest: false });
  const body = one(row, 'message-text').firstChild.firstChild;
  assert.deepEqual(toolsOf(row), [], '평가가 있어도 숨긴다');
  assert.equal(byClass(row, 'chatrow-time')[0].textContent, clockOf(message));
  assert.equal(toggleOf(row).nodeName, 'BUTTON');
  assert.equal(toggleOf(row).textContent, `${clockOf(message)} 답 평가와 복사`);
  for (const target of [body, toggleOf(row)]) {
    target.click();
    assert.deepEqual(toolsOf(row), TOOLS);
    assert.equal(toggleOf(row).getAttribute('aria-expanded'), 'true');
    target.click();
    assert.deepEqual(toolsOf(row), []);
    assert.equal(toggleOf(row).getAttribute('aria-expanded'), 'false');
  }
  body.click();
  row.update({ ...message, rating: 'bad' }, { ...CONTEXT, isLatest: false });
  assert.deepEqual(toolsOf(row), TOOLS, '다시 그려도 꺼낸 채다');
});

test('링크·단추·칩을 누르거나 글자를 고르거나 민 것은 도구를 바꾸지 않는다', () => {
  const lab = setup();
  const source = '[문서](https://example.com) HJ009 HJ777\n\n````hejo-artifact id="a" type="document" title="보고서"\n내용\n````';
  const saved = [{ artifact_id: 'art', version: 1, slug: 'a', kind: 'document', title: '보고서' }];
  const row = lab.row(agent({ text: source, artifacts: saved }), { isLatest: false });
  const making = lab.row(agent({ text: source, state: 'streaming' }), { isLatest: false });
  const card = lab.row(posted({ card: boardOf('가\n'.repeat(11)) }), { isLatest: false });
  for (const [from, target] of [
    [row, byClass(row, 'md-link')[0]], [row, byClass(row, 'md-chip')[0]], [row, byClass(row, 'md-chip')[1]], [row, one(row, 'artifact-chip').firstChild],
    [making, one(making, 'artifact-chip')], [card, one(card, 'card-fold')],
  ]) {
    target.click();
    assert.deepEqual(toolsOf(from), [], target.className);
  }

  const body = one(row, 'message-text').firstChild.firstChild;
  lab.isSelecting = true;
  body.click();
  assert.deepEqual(toolsOf(row), [], '글자를 고르는 중');
  body.fire('pointerdown');
  lab.isSelecting = false;
  body.click();
  assert.deepEqual(toolsOf(row), [], '고른 글자를 푸는 누름');
  body.fire('pointerdown', { clientX: 100 });
  body.click({ clientX: 60 });
  assert.deepEqual(toolsOf(row), [], '표를 옆으로 민 뒤');
  body.fire('pointerdown', { clientX: 100 });
  body.click({ clientX: 103 });
  assert.deepEqual(toolsOf(row), TOOLS, '손끝이 조금 흔들린 누름');
});

test('마지막 답이 지난 답이 되면 도구가 숨고, 다시 마지막이 되면 보인다', () => {
  const { row: open } = setup();
  const message = agent();
  const row = open(message);
  const [tail] = byClass(row, 'chatrow-tail');
  row.update(message, { ...CONTEXT, isLatest: false });
  assert.deepEqual(toolsOf(row), []);
  assert.equal(tail.firstChild, toggleOf(row));
  toggleOf(row).click();
  assert.deepEqual(toolsOf(row), TOOLS);
  row.update(message, CONTEXT);
  assert.deepEqual(toolsOf(row), TOOLS);
  assert.equal(tail.firstChild.nodeName, 'TIME');
  row.update(message, { ...CONTEXT, isLatest: false });
  assert.deepEqual(toolsOf(row), [], '전에 꺼냈어도 다시 숨는다');
});

test('시크릿 대화의 답에는 평가 버튼과 저장 실패 글이 없고 복사는 남는다 (AC-3.3)', () => {
  const { row: open } = setup();
  const message = agent({ rating: 'good' });
  const failed = { value: 'good', saving: false, error: { kind: 'network' } };
  const row = open(message, { rating: failed });
  assert.deepEqual([toolsOf(row), text(row, 'rate-error')], [TOOLS, '평가를 저장하지 못했어요.']);
  row.update(message, { ...CONTEXT, rating: failed, isSecret: true });
  assert.deepEqual([toolsOf(row), text(row, 'rate-error')], [['message-copy'], null], '같은 글이어도 시크릿인 줄 알면 다시 그린다');

  const past = open(message, { isLatest: false, isSecret: true });
  assert.equal(toggleOf(past).textContent, `${clockOf(message)} 답 복사`, '없는 평가를 화면 낭독기에 말하지 않는다');
  toggleOf(past).click();
  assert.deepEqual(toolsOf(past), ['message-copy']);
});

test('꺼낼 도구가 없는 글은 시각이 단추가 아니다', () => {
  const { row: open } = setup();
  assert.equal(toggleOf(open(agent({ state: 'streaming', text: '' }), { isLatest: false })), null);
  const writing = open(agent({ state: 'streaming', text: '쓰는' }));
  assert.deepEqual(toolsOf(writing), ['message-copy']);
  assert.equal(toggleOf(open(mine(), { isLatest: false })), null);
});

test('고급 모델 답에만 표시가 있다', () => {
  const { row: open } = setup();
  assert.equal(text(open(agent({ voice: { route: 'deep' } })), 'message-deep'), '고급');
  assert.equal(one(open(agent({ voice: { route: 'quick' } })), 'message-deep'), null);
});

// ── 직원 글의 아래 ──

test('실패한 답은 까닭과 다시 시도를 보이고, 두 번 눌러도 요청은 한 번이다', async () => {
  const lab = setup();
  const failed = agent({ text: '', state: 'failed', error: { code: 'x', message: '모델이 응답하지 않았어요' } });
  const row = lab.row(failed, { retryable: true });
  assert.equal(text(row, 'message-state'), '답하지 못했어요 · 모델이 응답하지 않았어요');
  assert.equal(one(row, 'message-state').dataset.state, 'failed');
  one(row, 'message-retry').click();
  one(row, 'message-retry').click();
  assert.deepEqual(lab.named('retry'), [['d1']]);
  await settle();
  assert.equal(text(row, 'message-retry'), '다시 시도 요청함');
  assert.equal(one(row, 'message-retry').disabled, true);
  row.update(agent({ text: '', state: 'streaming' }), CONTEXT);
  assert.equal(one(row, 'message-retry'), null);
  row.update({ ...failed }, { ...CONTEXT, retryable: true });
  assert.equal(text(row, 'message-retry'), '다시 시도', '또 실패하면 다시 누를 수 있다');
  assert.equal(one(lab.row(failed), 'message-retry'), null);
});

test('다시 시도가 실패하면 알리고 버튼을 돌려준다', async () => {
  const lab = setup();
  lab.deps.session.retryDelivery = async () => ({ ok: false, error: { kind: 'network', code: null } });
  const row = lab.row(agent({ state: 'failed' }), { retryable: true });
  one(row, 'message-retry').click();
  await settle();
  assert.equal(lab.named('toast').length, 1);
  assert.equal(one(row, 'message-retry').disabled, false);
});

test('중단된 답은 그 직원에게 되돌리기를 한 번 부탁할 수 있다', () => {
  const lab = setup();
  const row = lab.row(agent({ state: 'cancelled' }));
  assert.equal(text(row, 'message-state'), '중단됨');
  button(row, '되돌리기 요청').click();
  assert.deepEqual(lab.named('send'), [['t1', { text: '이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘', to: ['jarvis'], mode: 'queue' }]]);
  assert.equal(button(row, '되돌리기 요청함').disabled, true);
});

test('넘긴 작업은 다른 프로젝트의 직원 이름으로 보이고 누르면 그 주제로 간다', () => {
  const lab = setup();
  const row = lab.row(agent({ delegations: [
    { role: 'work', topic_id: 't9', project_id: 'web', profile: 'mina', flight_code: 'HJ009', title: '말풍선' },
    { role: 'report', topic_id: 't10', project_id: 'web', profile: 'dodo', flight_code: 'HJ010', title: '조사' },
  ] }));
  const [work, report] = all(row, 'message-delegation');
  assert.deepEqual([work.textContent, report.textContent], ['넘긴 작업 · 미나의 HJ009 말풍선', '자세히 보기 · 도도의 HJ010 조사']);
  assert.deepEqual([work.dataset.topicId, report.dataset.topicId], ['t9', 't10']);
  report.click();
  assert.deepEqual(lab.named('selectTopic'), [['t10']]);
});

test('CLEARED 도장은 허락을 받은 답에만 있고 게이트와 날짜를 그린다. 글자는 본문에 섞이지 않는다', () => {
  const lab = setup();
  assert.equal(one(lab.row(agent()), 'message-cleared'), null);
  const drawn = (projectId) => {
    const row = lab.row(agent({ cleared: true }), { projectId });
    const stamp = one(row, 'message-cleared');
    assert.equal(stamp.textContent, '');
    assert.equal(stamp.getAttribute('aria-label'), 'CLEARED 도장');
    return [...within(stamp)].map((node) => node.dataset.char).join('');
  };
  assert.ok(drawn('head').startsWith('CLEARED · HEJO TERMINAL · GATE TWR ·'));
  const web = drawn('web');
  assert.ok(web.startsWith('CLEARED · HEJO TERMINAL · GATE G1 ·'), web);
  const day = new Date(MESSAGE.completed_at);
  assert.ok(web.includes(`${day.getDate()} DEC · ${String(day.getHours()).padStart(2, '0')}:00`), web);
});

// ── 고객 카드 ──

const { card: CARD } = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-card.json', import.meta.url), 'utf8')).response.items[1];
const LABELS = ['승인', '거절', '의견', '종결'];
const ON = { visible: true, enabled: true, labels: LABELS };
const posted = (more) => agent({ delivery_id: null, text: CARD.markdown, card: CARD, ...more });
const boardOf = (text) => ({ cards: [{ type: 'composed', sections: [{ items: [{ kind: 'text', role: 'body', text }] }] }], next: [], markdown: text });
const bubbles = (row) => byClass(row, 'chatrow-bubble').length;

test('고객 카드는 말풍선 바탕 없이 본문 자리에 보이고 버튼 줄은 그 아래에 있다', () => {
  const { row: open } = setup();
  const row = open(posted(), { buttons: ON, isInstagram: true });
  const body = one(row, 'message-text');
  assert.deepEqual(body.childNodes.map((node) => [node.className, node.hidden]), [['card-box', false]]);
  assert.equal(bubbles(row), 0);
  assert.deepEqual(row.pieces, [{ text: '고객 카드, 인스타그램 DM · 고객 A, 승인 대기, 고객 (1개), 배송은 언제 시작되나요?' }]);
  assert.deepEqual(all(row, 'card-next').map((node) => node.textContent), LABELS);
  assert.ok(![...within(body)].some((node) => node.dataset.testid === 'card-next'));
  const [frame] = byClass(row, 'chatrow-frame');
  assert.equal(row.node.childNodes[row.node.childNodes.indexOf(frame) + 1], byClass(row, 'card-actions')[0]);
  assert.doesNotMatch(row.node.textContent, /맥 앱/);
  row.update(posted({ text: '' }), CONTEXT);
  assert.equal(one(row, 'message-text'), body, '글이 비어도 카드는 보인다');
  assert.deepEqual(all(row, 'card-next'), []);
});

test('카드에 상태 줄이 붙어도 말풍선 바탕을 겹치지 않는다', () => {
  const { row: open } = setup();
  const row = open(posted({ state: 'cancelled' }));
  assert.equal(bubbles(row), 0);
  assert.equal(text(row, 'message-state'), '중단됨');
  assert.equal(byClass(row, 'card-box').length, 1);
});

test('그릴 수 없는 카드는 글로 보이고 버튼이 없다', () => {
  const { row: open } = setup();
  for (const card of [{ cards: [], next: LABELS }, { cards: [{ type: 'gallery' }], next: LABELS }, { cards: 'x', next: 'y' }, { cards: [{ type: 'composed', sections: {} }] }, [], 'x', 7]) {
    const row = open(posted({ card, text: '승인 대기 글' }));
    assert.equal(text(row, 'message-text'), '승인 대기 글', JSON.stringify(card));
    assert.equal(bubbles(row), 1);
    assert.deepEqual([byClass(row, 'card-box').length, all(row, 'card-next').length], [0, 0]);
    assert.doesNotMatch(row.node.textContent, /맥 앱/);
  }
  assert.equal(text(open(posted({ card: { cards: [], markdown: '대신 보일 글' }, text: '' })), 'message-text'), '대신 보일 글');
  for (const markdown of [undefined, 7, {}, ['글']]) assert.equal(one(open(posted({ card: { cards: [], markdown }, text: '' })), 'message-text'), null);
});

test('같은 글이 글에서 카드로, 다시 글로 바뀌어도 하나만 보인다', () => {
  const { row: open } = setup();
  const row = open(agent({ text: '첫 문단' }));
  row.update(posted(), CONTEXT);
  assert.deepEqual(one(row, 'message-text').childNodes.map((node) => node.className), ['card-box']);
  row.update(agent({ text: '다시 글' }), CONTEXT);
  assert.deepEqual(one(row, 'message-text').childNodes.map((node) => node.className), ['md']);
  assert.equal(text(row, 'message-text'), '다시 글');
  assert.equal(bubbles(row), 1);
});

test('카드 버튼은 누른 순간의 상태로 다시 판정해 켜졌을 때만 보낸다', () => {
  const lab = setup();
  const message = posted();
  const topic = { id: 't1', archived: false };
  const ready = { topicId: 't1', topics: { items: [topic] }, chat: { items: [message], loading: false }, sends: [], sentSeq: {}, stream: 'live' };
  const row = lab.row(message, { buttons: ON });
  const [approve, , , close] = all(row, 'card-next');
  for (const change of [
    { stream: 'reconnecting' }, { chat: { items: [message], loading: true } }, { chat: { items: [message, mine({ id: 'm2', seq: 2 })], loading: false } },
    { topics: { items: [{ ...topic, archived: true }] } }, { topics: { items: [] } }, { sends: [{ topicId: 't1' }] }, { sentSeq: { t1: 2 } },
  ]) {
    lab.state = { ...ready, ...change };
    approve.click();
    assert.deepEqual(lab.named('send'), [], JSON.stringify(change));
  }
  lab.state = ready;
  approve.click();
  assert.deepEqual(lab.named('send'), [['t1', { text: '승인', to: [], mode: 'queue', id: 'card-m1-0', customerCardId: 'm1' }]]);

  // '확인 필요'에서 연 주제는 목록에 없고 session만 안다.
  lab.state = { ...ready, topics: { items: [] } };
  lab.deps.session.currentTopic = () => topic;
  close.click();
  assert.deepEqual(lab.named('send')[1], ['t1', { text: '종결', to: [], mode: 'queue', id: 'card-m1-3', customerCardId: 'm1' }]);

  row.update(message, { ...CONTEXT, buttons: { ...ON, enabled: false } });
  approve.click();
  assert.equal(lab.named('send').length, 2);
});

test('답장 미리보기는 창으로 열고, 답 복사는 카드의 글을 그대로 쓴다', () => {
  const lab = setup();
  const row = lab.row(posted(), { isInstagram: true });
  one(row, 'card-reply').click();
  assert.deepEqual(lab.named('open'), [['cardreply', { text: '안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다.' }]]);
  one(row, 'message-copy').click();
  assert.deepEqual(lab.named('write'), [[CARD.markdown]]);
  assert.equal(one(lab.row(posted()), 'card-reply'), null);
});

test('펼친 카드는 줄을 다시 그려도 펼친 채다', () => {
  const { row: open } = setup();
  const card = boardOf('가\n'.repeat(11));
  const row = open(posted({ card }), { buttons: ON });
  one(row, 'card-fold').click();
  row.update(posted({ card: structuredClone(card), rating: 'good' }), { ...CONTEXT, buttons: { ...ON, enabled: false } });
  assert.equal(one(row, 'card-fold').getAttribute('aria-expanded'), 'true');
  assert.equal(byClass(row, 'card-folded').length, 0);
});

// ── 첨부 ──

test('사진은 보일 때 읽어 그리고 누르면 크게 본다. 파일은 이름만 보인다', async () => {
  const lab = setup();
  const photo = { id: 'x1', name: 'a.png', mime: 'image/png', size: 3, kind: 'image' };
  const file = { id: 'x2', name: '분기 보고서.pdf', mime: 'application/pdf', size: 3, kind: 'file' };
  const row = lab.row(mine({ text: '', attachments: [photo, file] }));
  assert.equal(one(row, 'message-text'), null);
  const [first, second] = all(row, 'attachment-chip');
  assert.deepEqual([first.dataset.attachmentId, second.dataset.attachmentId], ['x1', 'x2']);
  assert.equal(first.getAttribute('aria-label'), '보낸 사진 a.png');
  assert.deepEqual(lab.named('image'), [], '보이기 전에는 읽지 않는다');
  lab.appear();
  await settle();
  assert.deepEqual(lab.named('image'), [['t1', photo]]);
  const canvas = first.firstChild;
  assert.deepEqual([canvas.width, canvas.height], [660, 480]);
  const [, x, y, width, height] = canvas.drawn[0];
  assert.deepEqual([x, y, width, height].map(Math.round), [63, 0, 275, 200], '비율을 지키고 가운데를 자른다');
  first.click();
  assert.deepEqual(lab.named('open'), [['photo', { topicId: 't1', attachment: photo }]]);
  assert.equal(second.nodeName, 'DIV');
  assert.equal(second.textContent, '분기 보고서.pdf');
  assert.ok(row.node.textContent.includes('파일 이름만 확인할 수 있어요'));
});

test('첨부 이름 가운데를 줄일 때 이모지를 두 조각으로 나누지 않는다', () => {
  const { row: open } = setup();
  const row = open(mine({ attachments: [{ id: 'x1', name: '보고서😀최종.pdf', kind: 'file' }] }));
  const [name] = byClass(row, 'chatrow-file-name');
  assert.deepEqual(name.childNodes.map((part) => part.textContent), ['보고서', '😀최종.pdf']);
});

test('답의 사진은 부탁한 결과 화면과 검색 결과 화면을 이름으로 구별한다', () => {
  const lab = setup();
  const labels = ['결과 화면.jpg', '검색 결과.jpg'].map((name) => {
    const row = lab.row(agent({ attachments: [{ id: 'x1', name, mime: 'image/jpeg', size: 3, kind: 'image' }] }));
    return one(row, 'attachment-chip').getAttribute('aria-label');
  });
  assert.deepEqual(labels, ['결과 화면 결과 화면.jpg', '검색 결과 화면 검색 결과.jpg']);
});

test('읽지 못한 사진은 그렇다고 적고, 줄이 사라지면 지켜보기를 멈춘다', async () => {
  const lab = setup();
  lab.deps.attach.image = async () => { throw new Error('없음'); };
  const row = lab.row(mine({ attachments: [{ id: 'x1', name: 'a.png', kind: 'image' }] }));
  lab.appear();
  await settle();
  assert.equal(text(row, 'attachment-chip'), '사진을 불러오지 못했어요');
  const other = lab.row(mine({ attachments: [{ id: 'x1', name: 'a.png', kind: 'image' }] }));
  other.destroy();
  assert.equal(lab.watched.at(-1).isOn, false);
});

// ── 하는 일 ──

test('진행 중: 도는 단계와 끝난 최근 3개, 남은 수, 경과 시간을 보인다', () => {
  const lab = setup();
  const row = lab.row(agent({ state: 'streaming', text: '', activities: [
    activity('a', 'terminal'), activity('b', 'read_file'), activity('t', 'think', 'running', { kind: 'thinking', label: '' }),
    activity('c', 'skill_view', 'done', { context: `${'가'.repeat(50)} → a/b.md` }), activity('d', 'patch', 'failed', { context: 'a.js' }),
    activity('e', 'web_search', 'running', { context: '날씨' }),
  ] }));
  assert.equal(one(row, 'message-text'), null, '빈 답에는 말풍선이 없다');
  assert.equal(byClass(row, 'chatrow-earlier')[0].textContent, '이전 1단계');
  assert.deepEqual(byClass(row, 'chatrow-step').map((step) => [step.dataset.state, step.childNodes[1].textContent, step.childNodes[2].textContent]), [
    ['done', '파일 읽기', '2초'], ['done', '스킬 읽기', '2초'],
    ['failed', '파일 수정', '실패 · 2초'], ['running', '웹 검색 중', ''],
  ]);
  assert.deepEqual(byClass(row, 'chatrow-gate').map((gate) => gate.getAttribute('aria-label')), ['2단계 완료', '3단계 완료', '4단계 실패', '5단계 실행 중']);
  assert.equal(text(row, 'message-state'), '작업 중');
  lab.pass(65_100);
  assert.equal(byClass(row, 'chatrow-clock')[0].textContent, '1분 5초');
  const fold = byClass(row, 'chatrow-fold')[0];
  fold.click();
  assert.equal(byClass(row, 'chatrow-step').length, 0);
  assert.equal(text(row, 'message-state'), '웹 검색 중');
  assert.equal(fold.getAttribute('aria-label'), '단계 펼치기');
});

test('도구를 쓰지 않는 동안의 글', () => {
  const { row: open } = setup();
  const state = (more) => text(open(agent({ state: 'streaming', ...more })), 'message-state');
  assert.equal(state({ text: '' }), '답변을 준비하고 있습니다');
  assert.equal(state({ text: '쓰는' }), '답변을 작성하고 있습니다');
  assert.equal(state({ text: '', activities: [activity('t', 'think', 'running', { kind: 'thinking', label: '' })] }), '생각 중');
});

test('단계가 바뀌어도 같은 활동의 노드를 이어 쓴다', () => {
  const { row: open } = setup();
  const row = open(agent({ state: 'streaming', activities: [activity('a', 'terminal', 'running')] }));
  const [step] = byClass(row, 'chatrow-step');
  row.update(agent({ state: 'streaming', activities: [activity('a', 'terminal'), activity('b', 'patch', 'running')] }), CONTEXT);
  assert.equal(byClass(row, 'chatrow-step')[0], step);
  assert.equal(step.dataset.state, 'done');
  assert.equal(byClass(row, 'chatrow-step').length, 2);
});

test('끝나면 작업 완료, DEPARTED를 거쳐 쓴 도구 한 줄이 남는다', () => {
  const lab = setup();
  const row = lab.row(agent({ state: 'streaming', activities: [activity('a', 'terminal', 'running')] }));
  const used = [activity('a', 'terminal'), activity('b', 'patch'), activity('c', 'skill_view')];
  row.update(agent({ activities: used }), CONTEXT);
  assert.equal(text(row, 'message-state'), '작업 완료');
  lab.pass(640);
  assert.equal(text(row, 'message-state'), 'DEPARTED');
  row.update(agent({ activities: used, rating: 'good' }), CONTEXT);
  assert.equal(text(row, 'message-state'), 'DEPARTED', '그 사이에 다시 그려도 처음부터 하지 않는다');
  lab.pass(1500);
  assert.equal(one(row, 'message-state'), null);
  assert.equal(text(row, 'message-activity'), '도구 2개 · 스킬 1개 사용');
  assert.equal(lab.waiting.size, 0);
});

test('움직임을 줄였거나 실패한 답은 바로 한 줄로 바뀐다. 지난 답에는 시계가 없다', () => {
  const lab = setup();
  const activities = [activity('a', 'terminal')];
  lab.row(agent({ activities }));
  assert.equal(lab.waiting.size, 0);
  const failed = lab.row(agent({ state: 'streaming', activities }));
  failed.update(agent({ state: 'failed', activities }), CONTEXT);
  assert.equal(text(failed, 'message-activity'), '도구 1개 사용');
  lab.isCalm = true;
  const calm = lab.row(agent({ state: 'streaming', activities }));
  calm.update(agent({ activities }), CONTEXT);
  assert.equal(text(calm, 'message-activity'), '도구 1개 사용');
  assert.equal(lab.waiting.size, 0);
  assert.equal(one(lab.row(agent()), 'message-activity'), null, '쓴 도구가 없으면 줄도 없다');
});

test('쓴 도구 한 줄을 누르면 한 일이 펼쳐지고 다시 누르면 접힌다', () => {
  const { row: open } = setup();
  const row = open(agent({ activities_truncated: true, activities: [
    activity('t', 'think', 'done', { kind: 'thinking', label: '' }), activity('a', 'terminal', 'failed', { label: '명령', context: 'ls' }),
    activity('b', 'patch', 'done', { ended_at: '2026-12-23T13:00:00Z' }),
  ] }));
  const toggle = () => one(row, 'message-activity').firstChild;
  assert.equal(toggle().getAttribute('aria-expanded'), 'false');
  toggle().click();
  assert.equal(toggle().getAttribute('aria-expanded'), 'true');
  assert.deepEqual(byClass(row, 'chatrow-used').map((line) => line.textContent), ['생각완료 · 2초', '명령 실행실패 · 2초', '파일 수정완료 · 1초 미만']);
  assert.ok(one(row, 'message-activity').textContent.endsWith('오래된 활동은 생략됐어요'));
  toggle().click();
  assert.equal(byClass(row, 'chatrow-used').length, 0);
});

test('브라우저에 입력한 글과 저장된 로그인·카드의 설명은 단계 줄에도 사용 목록에도 보이지 않는다', () => {
  const { row: open } = setup();
  const activities = (state) => [
    activity('a', 'browser_type', state, { context: '홍길동' }), activity('b', 'browser_vault', state, { context: '내 카드' }),
    activity('c', 'browser_exec', state, { context: '날짜 고르기' }), activity('d', 'terminal', state, { context: 'ls' }),
  ];
  const steps = (state) => {
    const row = open(agent({ state: 'streaming', activities: activities(state) }));
    assert.doesNotMatch(row.node.textContent, /홍길동|내 카드/);
    return byClass(row, 'chatrow-step-text').map((node) => node.textContent);
  };
  assert.deepEqual(steps('running'), ['브라우저 조작 중 · 화면에 글 입력', '저장된 로그인·카드 입력 중', '브라우저 조작 중 · 브라우저 명령 실행', '명령 실행 중']);
  assert.deepEqual(steps('done'), ['저장된 로그인·카드 입력', '브라우저 조작 · 브라우저 명령 실행', '명령 실행'], '끝난 단계는 최근 3개다');

  for (const [item, title] of [[activities('running')[0], '브라우저 조작 중 · 화면에 글 입력'], [activities('running')[1], '저장된 로그인·카드 입력 중']]) {
    const folded = open(agent({ state: 'streaming', activities: [item] }));
    byClass(folded, 'chatrow-fold')[0].click();
    assert.equal(text(folded, 'message-state'), title, '단계를 접은 상태 글도 같다');
  }

  const used = open(agent({ activities: activities('done') }));
  one(used, 'message-activity').firstChild.click();
  assert.deepEqual(byClass(used, 'chatrow-used-text').map((node) => node.childNodes.map((line) => line.textContent)),
    [['브라우저 조작', '화면에 글 입력'], ['저장된 로그인·카드 입력'], ['브라우저 조작', '브라우저 명령 실행'], ['명령 실행']]);
});

/** 브라우저 단계 하나가 단계 줄, 접은 상태 글, 사용 목록에 보이는 글. */
function browserTexts(context, name = 'browser_exec') {
  const { row: open } = setup();
  const running = open(agent({ state: 'streaming', activities: [activity('a', name, 'running', { context })] }));
  const step = byClass(running, 'chatrow-step-text')[0].textContent;
  byClass(running, 'chatrow-fold')[0].click();
  const used = open(agent({ activities: [activity('a', name, 'done', { context })] }));
  one(used, 'message-activity').firstChild.click();
  return { step, folded: text(running, 'message-state'), used: byClass(used, 'chatrow-used-text')[0].childNodes.map((line) => line.textContent) };
}
const summarized = (summary) => ({
  step: `브라우저 조작 중 · ${summary}`, folded: `브라우저 조작 중 · ${summary}`, used: ['브라우저 조작', summary],
});

test('브라우저 단계와 사용 목록은 코드·주소·선택자·자유형 설명 대신 고정 동작을 표시한다', () => {
  for (const context of [
    'https://example.com', 'example.com', 'example.com/path?q=1', '예약 화면 example.com/path 열기', '127.0.0.1:80/a', 'localhost:8080',
    'about:blank', '# https://example.com/path', "new_tab('https://example.com')", 'print(page_info())', 'x = 3', 'a; b', 'wait_for_load',
    'document.title[0]', '"확인"', '#submit', '.price', '@e5', 'button#submit', '//div/a', '  ', '#', null,
    '날짜 고르는 중', '3월 5일 (왕복) 선택', "'다음' 버튼 누르기", 'KTX(서울) 예매 화면 여는 중', 'example.com에서 가격 비교', '[MacBook] 날짜 고르는 중',
    'Pick a date', "Check today's price", '# 날짜 고르기', '## 날짜 고르기', '// 날짜 고르기', '  날짜\n 고르는\t중 ',
  ]) assert.deepEqual(browserTexts(context), summarized('브라우저 명령 실행'));
  assert.deepEqual(browserTexts('https://example.com/path', 'browser_navigate'), summarized('페이지 열기'));
});

test('활동의 시작·결과에서 알 수 없는 이름과 민감한 값이 화면 글이나 속성에 나타나지 않는다', () => {
  const { row: open } = setup();
  const starts = [
    activity('a', 'read_file', 'running', { label: 'sample-private-label', context: '/tmp/sample-private-file' }),
    activity('b', 'skill_view', 'running', { context: 'sample-private-skill → refs/sample-private.md' }),
    activity('c', 'browser_sample-private', 'running', { context: '다음 줄\nsample-private-code' }),
  ];
  const row = open(agent({ state: 'streaming', activities: starts }));
  const states = () => byClass(row, 'chatrow-gate').map((gate) => gate.getAttribute('aria-label'));
  const titles = () => byClass(row, 'chatrow-step-text').map((line) => line.textContent);
  const displayed = () => [row.node.textContent, ...[...within(row.node)].flatMap((node) =>
    node.getAttributeNames().map((name) => node.getAttribute(name)))].join(' ');
  assert.deepEqual(titles(), ['파일 읽기 중', '스킬 읽기 중', '도구 사용 중']);
  assert.deepEqual(states(), ['1단계 실행 중', '2단계 실행 중', '3단계 실행 중']);
  assert.doesNotMatch(displayed(), /sample-private/);

  const ends = starts.map((item, index) => ({ ...item, state: index === 1 ? 'failed' : 'done',
    ended_at: '2026-12-23T13:00:02Z', context: 'sample-private-result' }));
  row.update(agent({ state: 'streaming', activities: ends }), CONTEXT);
  assert.deepEqual(titles(), ['파일 읽기', '스킬 읽기', '도구 사용']);
  assert.deepEqual(states(), ['1단계 완료', '2단계 실패', '3단계 완료']);
  assert.doesNotMatch(displayed(), /sample-private/);

  const completed = open(agent({ activities: ends }));
  one(completed, 'message-activity').firstChild.click();
  assert.deepEqual(byClass(completed, 'chatrow-used').map((line) => line.textContent),
    ['파일 읽기완료 · 2초', '스킬 읽기실패 · 2초', '도구 사용완료 · 2초']);
  assert.doesNotMatch(completed.node.textContent, /sample-private/);
});

test('destroy는 남은 타이머를 모두 거둔다', async () => {
  const lab = setup();
  const running = lab.row(agent({ state: 'streaming' }));
  const landing = lab.row(agent({ state: 'streaming' }));
  landing.update(agent(), CONTEXT);
  const copied = lab.row(agent());
  one(copied, 'message-copy').click();
  await settle();
  assert.equal(lab.waiting.size, 3);
  for (const row of [running, landing, copied]) row.destroy();
  assert.equal(lab.waiting.size, 0);
});
