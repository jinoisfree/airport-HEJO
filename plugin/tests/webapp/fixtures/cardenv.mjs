// 문자·고르기 카드 시험 공용. 진짜 store·session·api와 말풍선 한 줄에 서버와 DOM만 대역으로 붙인다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createApi } from '../../../dashboard/webapp/js/api.js';
import { createSession } from '../../../dashboard/webapp/js/session.js';
import { createStore } from '../../../dashboard/webapp/js/store.js';

class FakeNode {
  constructor() { this.childNodes = []; this.parentNode = null; }
  append(...nodes) {
    for (const item of nodes) {
      const node = item instanceof FakeNode ? item : new FakeText(item);
      node.remove();
      node.parentNode = this;
      this.childNodes.push(node);
    }
  }
  remove() {
    if (this.parentNode) this.parentNode.childNodes = this.parentNode.childNodes.filter((node) => node !== this);
    this.parentNode = null;
  }
  replaceWith(node) {
    const { parentNode: parent } = this;
    parent.childNodes[parent.childNodes.indexOf(this)] = node;
    node.parentNode = parent;
    this.parentNode = null;
  }
  replaceChildren(...nodes) { this.childNodes = []; this.append(...nodes); }
  get firstChild() { return this.childNodes[0] ?? null; }
  get lastChild() { return this.childNodes.at(-1) ?? null; }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(...(value === '' ? [] : [new FakeText(value)])); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); }
  get textContent() { return this.data; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    Object.assign(this, { nodeName: tag.toUpperCase(), attributes: {}, dataset: {}, listeners: {}, disabled: false, className: '' });
    this.classList = { toggle() {}, add() {}, remove() {} };
  }
  /** 이 시험의 글에는 표가 없다. */
  querySelector() { return null; }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  removeAttribute(name) { delete this.attributes[name]; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { this.listeners[name] = fn; }
  /** 꺼진 단추는 눌러지지 않는다. */
  click() { if (!this.disabled) this.listeners.click(); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: () => new FakeElement('svg'),
  getElementById: () => ({ content: { querySelector: () => ({}) } }),
};
const { createRow } = await import('../../../dashboard/webapp/js/views/chatrow.js');

// ── 도우미 ──

const example = (name) => JSON.parse(readFileSync(new URL(`../../../../docs/api-examples/plugin/${name}.json`, import.meta.url), 'utf8'));
const [ASK, ANSWER] = example('messages-list-sms').response.items;
const SENT = example('head-sms-card-send-ok').response;
const DONE_TOPIC = SENT.topic;
const TOPIC = { ...DONE_TOPIC, setting_waiting: true };
const LOCAL = 'https://example.com/api/plugins/hejo_app';

const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
function deferred() {
  const own = {};
  own.promise = new Promise((resolve, reject) => { Object.assign(own, { resolve, reject }); });
  return own;
}
function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement && !child.hidden) { yield child; yield* within(child); }
}

/** 카드가 기다리는 주제를 연 화면. `on.post`가 카드 요청의 답 [상태, 본문]이고, 던지면 연결이 끊긴 것이다. */
async function setup({ answer = ANSWER, on = {} } = {}) {
  const calls = [];
  const server = { items: [ASK, answer], topic: TOPIC, post: () => [500, {}], messages: null, ...on };
  const page = (list, before = null) => ({ items: list, page: { limit: 30, before, after: null } });
  const routes = [
    [/\/api\/status$/, () => ({ auth_required: true })],
    [/\/api\/auth\/me$/, () => ({ user_id: 'user_example_1', display_name: 'Example User' })],
    [/\/projects$/, () => page([])],
    [/\/projects\/[^/]+$/, () => ({ id: TOPIC.project_id, name: '관제실', kind: 'head', members: [] })],
    [/\/topics$/, () => page([server.topic])],
    [/\/messages$/, (query) => (server.messages ? server.messages(query, page) : page(server.items))],
    [/\/topics\/[^/]+$/, () => server.topic],
    [/\/pending$/, () => ({ items: [], truncated: false, card_topics: server.topic.setting_waiting ? [{ topic_id: TOPIC.id, project_id: TOPIC.project_id }] : [] })],
    [/\/unread-topics$/, () => ({ items: [] })],
    [/\/agents$/, () => ({ items: [] })],
    [/\/head$/, () => ({ profile: 'default', project_id: TOPIC.project_id })],
  ];
  const fetch = async (url, { method, body }) => {
    const { pathname, searchParams } = new URL(url);
    calls.push({ method, path: url.replace(LOCAL, ''), body: body && JSON.parse(body) });
    const [status, value] = method === 'POST' ? await server.post() : [200, await routes.find(([pattern]) => pattern.test(pathname))[1](searchParams)];
    return new Response(JSON.stringify(value), { status });
  };
  const store = createStore();
  let stream = null;
  const session = createSession({
    store, api: createApi({ fetch, base: 'https://example.com' }),
    createEventStream: (handlers) => { stream = handlers; return { start() {}, stop() {}, wake() {} }; },
  });
  const toasts = [];
  const row = createRow(ANSWER, {
    store, session, ui: { toast: (text, options) => toasts.push([text, options.tone]) }, now: Date.now, timers: { set() {}, clear() {} },
    window: { matchMedia: () => ({ matches: true }), IntersectionObserver: class { observe() {} disconnect() {} } },
  });
  const env = {
    server, session, store, toasts, row,
    get state() { return store.get(); },
    get answer() { return env.state.chat.items.find(({ id }) => id === ANSWER.id); },
    show(message, changes = {}) {
      const { projects, projectId, smsAnswers, choiceAnswers } = env.state;
      row.update(message, { projects, projectId, photo: null, buttons: null, isInstagram: false, isLatest: true, isSolo: true, rating: null, deliveries: [], retryable: false, smsAnswers, choiceAnswers, ...changes });
    },
    draw() { if (env.answer) env.show(env.answer); },
    async wait() { await settle(); env.draw(); },
    all: (id) => [...within({ childNodes: [row.node] })].filter((node) => node.dataset.testid === id),
    one: (id) => env.all(id)[0] ?? null,
    byClass: (name) => [...within(row.node)].filter((node) => node.className === name).map((node) => node.textContent),
    /** [상태 글, 보이는 단추들] */
    get look() { return [env.one('sms-state').textContent, ['sms-send', 'sms-deny'].flatMap(env.all).map((node) => node.textContent)]; },
    get posts() { return calls.filter(({ method }) => method === 'POST').map(({ path, body }) => [path, body]); },
    get reads() { return calls.filter(({ path }) => path.includes('/messages')).length; },
    async press(id) { env.one(id).click(); env.draw(); await env.wait(); },
    emit(event) { stream.onEvent(event); },
    async event(topic) {
      stream.onEvent({ id: null, type: 'topic.updated', data: { topic, previous_status: topic.status, reason: 'status', takeoff: false } });
      await env.wait();
    },
  };
  await session.boot();
  stream.onState('live');
  stream.onReady({ resumed: false });
  await env.wait();
  assert.equal(env.state.topicId, TOPIC.id);
  return env;
}

export { ASK, ANSWER, TOPIC, DONE_TOPIC, SENT, deferred, example, settle, setup, within };
