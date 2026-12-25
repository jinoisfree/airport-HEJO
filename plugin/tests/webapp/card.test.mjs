// 고객 카드의 화면(보이는 칸과 순서, 누르면 부르는 것)과 답장 미리보기 창. 브라우저는 작은 대역으로 채운다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

class FakeNode {
  constructor() { this.childNodes = []; this.parentNode = null; }
  append(...nodes) {
    for (const item of nodes) {
      const node = item instanceof FakeNode ? item : new FakeText(item);
      node.parentNode = this;
      this.childNodes.push(node);
    }
  }
  replaceChildren(...nodes) {
    for (const child of this.childNodes) child.parentNode = null;
    this.childNodes = [];
    this.append(...nodes);
  }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); }
  get textContent() { return this.data; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    Object.assign(this, { tag, attributes: {}, dataset: {}, className: '', listeners: {}, disabled: false });
    this.classList = { toggle: (name, on) => { this.className = [...this.className.split(' ').filter((item) => item && item !== name), ...(on ? [name] : [])].join(' '); } };
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { (this.listeners[name] ??= []).push(fn); }
  focus() { throw new Error('초점을 옮기지 않는다'); }
  click() { if (!this.disabled && !this.hidden) for (const fn of this.listeners.click ?? []) fn({ target: this }); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: ({ name }) => { const node = new FakeElement('svg'); node.dataset.icon = name; return node; },
  getElementById: () => ({ content: { querySelector: (selector) => ({ name: /data-icon="(.+)"/.exec(selector)[1] }) } }),
};

const { createCard, sheets } = await import('../../dashboard/webapp/js/views/card.js');

// ── 도우미 ──

const example = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-card.json', import.meta.url), 'utf8')).response.items;
const CARD = example[1].card;
const REPLY = '안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다.';
const LABELS = ['승인', '거절', '의견', '종결'];
const ON = { visible: true, enabled: true, labels: LABELS };
const LONG = { cards: [{ type: 'composed', sections: [{ items: [{ kind: 'text', role: 'body', text: '가\n'.repeat(11) }] }] }], next: [], markdown: '' };

function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement) { yield child; yield* within(child); }
}
const all = (node, id) => [...within(node)].filter((item) => item.dataset.testid === id && !item.hidden);
const one = (node, id) => all(node, id)[0] ?? null;
const byClass = (node, name) => [...within(node)].filter((item) => item.className.split(' ').includes(name));
const settle = () => new Promise((resolve) => { setImmediate(resolve); });

function setup(view = {}) {
  const calls = [];
  const card = createCard({ onPress: (label) => calls.push(['press', label]), onReply: (text) => calls.push(['reply', text]) });
  const lab = { ...card, calls, update: (more = {}) => card.update({ card: CARD, buttons: ON, isInstagram: true, ...view, ...more }) };
  lab.update();
  return lab;
}

// ── 카드 ──

test('배지, 작은 글씨, 구분선, 본문을 카드의 순서대로 그린다', () => {
  const { body } = setup();
  const [content] = body.childNodes;
  assert.deepEqual(content.childNodes.map((section) => [section.className, section.childNodes.map((item) => [item.className, item.textContent])]), [
    ['card-row', [['card-badge card-tone-warning', '승인 대기'], ['card-caption', '인스타그램 DM · 고객 A']]],
    ['card-column', [['card-caption', '고객 (1개)'], ['card-body', '배송은 언제 시작되나요?']]],
    ['card-column', [['card-divider', ''], ['card-caption', '보낼 답장'], ['card-body', REPLY]]],
    ['card-column', [['card-caption', '근거: 배송 안내 문서 3항']]],
  ]);
  assert.deepEqual(body.childNodes.slice(1).map((node) => node.dataset.testid), ['card-fold', 'card-reply'], '접기와 미리보기는 글 아래에 있다');
});

test('카드는 이름이 있는 묶음이다', () => {
  const { body } = setup();
  assert.equal(body.hidden, false);
  assert.equal(body.getAttribute('role'), 'group');
  assert.equal(body.getAttribute('aria-label'), `고객 카드, 인스타그램 DM · 고객 A, 승인 대기, 고객 (1개), 배송은 언제 시작되나요?`);
});

test('카드 글은 태그처럼 생겨도 글자로만 들어간다', () => {
  const text = '<img src=x onerror=alert(1)>&lt;';
  const { body } = setup({ card: { cards: [{ type: 'composed', sections: [{ items: [{ kind: 'text', role: 'heading', tone: 'accent" x', text }] }] }], markdown: '' } });
  const [node] = byClass(body, 'card-heading');
  assert.deepEqual(node.childNodes.map((child) => [child.constructor, child.data]), [[FakeText, text]]);
  assert.equal(node.className, 'card-heading');
});

test('그릴 수 없는 카드는 자리를 비우고, 다시 그릴 수 있으면 나타난다', () => {
  const lab = setup();
  for (const card of [null, undefined, 'x', [], { cards: [{ type: 'gallery' }], markdown: '글' }]) {
    lab.update({ card, buttons: null });
    assert.equal(lab.body.hidden, true);
    assert.equal(lab.actions.hidden, true);
    assert.equal(one(lab.body, 'card-reply'), null);
  }
  lab.update();
  assert.equal(lab.body.hidden, false);
  assert.equal(all(lab.actions, 'card-next').length, 4);
});

// ── 접기 ──

test('긴 카드는 접혀 있고 버튼으로 펼치고 접는다', () => {
  const { body } = setup({ card: LONG });
  const fold = one(body, 'card-fold');
  const look = () => [byClass(body, 'card-folded').length, fold.getAttribute('aria-expanded'), fold.textContent, fold.getAttribute('aria-label')];
  assert.deepEqual(look(), [1, 'false', '더 보기', '고객 카드 더 보기']);
  fold.click();
  assert.deepEqual(look(), [0, 'true', '접기', '고객 카드 접기']);
  fold.click();
  assert.deepEqual(look(), [1, 'false', '더 보기', '고객 카드 더 보기']);
});

test('짧은 카드에는 접기 버튼이 없다', () => {
  const { body } = setup();
  assert.equal(one(body, 'card-fold'), null);
  assert.equal(byClass(body, 'card-folded').length, 0);
});

test('버튼 상태가 바뀌거나 같은 카드가 다시 와도 펼친 채이고 다시 만들지 않는다', () => {
  const lab = setup({ card: LONG });
  const fold = one(lab.body, 'card-fold');
  fold.click();
  const [content] = lab.body.childNodes;
  const [section] = content.childNodes;
  const buttons = all(lab.actions, 'card-next');
  lab.update({ buttons: { ...ON, enabled: false } });
  lab.update({ card: structuredClone(LONG), buttons: { ...ON, labels: [...LABELS] } });
  assert.equal(content.childNodes[0], section);
  assert.equal(one(lab.body, 'card-fold'), fold);
  assert.equal(fold.getAttribute('aria-expanded'), 'true');
  assert.deepEqual(all(lab.actions, 'card-next'), buttons);
});

// ── 버튼 ──

test('next 버튼은 카드 밖의 줄에 순서대로 있고 누르면 글자 그대로 알린다', () => {
  const { body, actions, calls } = setup();
  const buttons = all(actions, 'card-next');
  assert.equal(one(body, 'card-next'), null);
  assert.deepEqual(buttons.map((button) => button.textContent), LABELS);
  assert.deepEqual(buttons.map((button) => button.getAttribute('aria-label')), LABELS.map((label) => `고객 카드 버튼 ${label}`));
  for (const button of buttons) button.click();
  assert.deepEqual(calls, LABELS.map((label) => ['press', label]));
});

test('꺼진 버튼은 보이지만 눌리지 않고, 보이지 않을 때는 줄을 감춘다', () => {
  const lab = setup({ buttons: { ...ON, enabled: false } });
  const buttons = all(lab.actions, 'card-next');
  assert.equal(lab.actions.hidden, false);
  assert.deepEqual(buttons.map((button) => button.disabled), [true, true, true, true]);
  for (const button of buttons) button.click();
  assert.deepEqual(lab.calls, []);
  lab.update({ buttons: ON });
  assert.deepEqual(buttons.map((button) => button.disabled), [false, false, false, false]);
  lab.update({ buttons: { visible: false, enabled: false, labels: [] } });
  assert.equal(lab.actions.hidden, true);
  assert.equal(lab.actions.childNodes.length, 0);
});

test('누르는 자리는 모두 tap이다', () => {
  const { body, actions } = setup();
  const buttons = [...within(body), ...within(actions)].filter(({ tag }) => tag === 'button');
  assert.equal(buttons.length, 6);
  for (const button of buttons) assert.ok(button.className.split(' ').includes('tap'), button.dataset.testid);
});

// ── 답장 미리보기 ──

test('인스타그램 주제의 답장이 있는 카드에만 미리보기 버튼이 있다', () => {
  const lab = setup();
  const button = one(lab.body, 'card-reply');
  assert.equal(button.textContent, 'DM 미리보기');
  button.click();
  assert.deepEqual(lab.calls, [['reply', REPLY]]);
  lab.update({ isInstagram: false });
  assert.equal(one(lab.body, 'card-reply'), null, '톡톡 주제');
  lab.update({ card: { ...CARD, markdown: '다른 글' } });
  assert.equal(one(lab.body, 'card-reply'), null, '원문을 확인할 수 없는 카드');
  lab.update();
  assert.notEqual(one(lab.body, 'card-reply'), null);
});

function openSheet(text, writeText) {
  const calls = [];
  const body = new FakeElement('div');
  const ui = { toast: (...values) => calls.push(['toast', ...values]) };
  const clipboard = writeText && { writeText: (value) => { calls.push(['write', value]); return writeText(); } };
  sheets.cardreply.mount(body, { text }, { ui, window: { navigator: { clipboard } } });
  return { body, calls };
}

test('미리보기 창은 답장 원문을 보이고 누르는 순간 복사한다', async () => {
  assert.equal(sheets.cardreply.title, '인스타그램 DM 미리보기');
  assert.equal(sheets.cardreply.kind, 'sheet');
  const reply = '안녕하세요 👋\n\n    **내일** 출발합니다.';
  const { body, calls } = openSheet(reply, async () => {});
  assert.equal(one(body, 'card-reply-text').textContent, reply);
  assert.deepEqual(calls, []);
  one(body, 'card-reply-copy').click();
  assert.deepEqual(calls, [['write', reply]], '기다리지 않고 바로 쓴다');
  await settle();
  assert.deepEqual(calls[1], ['toast', '답장을 복사했어요']);
});

test('복사가 막히면 알린다', async () => {
  for (const write of [async () => { throw new Error('막힘'); }, null]) {
    const { body, calls } = openSheet('답장', write);
    one(body, 'card-reply-copy').click();
    await settle();
    assert.deepEqual(calls.at(-1), ['toast', '복사하지 못했어요. 글자를 길게 눌러 복사해 주세요.', { tone: 'error' }]);
  }
});
