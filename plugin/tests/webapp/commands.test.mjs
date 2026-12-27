import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';
import { COMMANDS, createCommands, parseCommand, skillText, suggest } from '../../dashboard/webapp/js/commands.js';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { createMenu } from '../../dashboard/webapp/js/views/menu.js';

const NAMES = [
  ['새주제', 'new'], ['프로젝트', 'project'], ['모델', 'model'], ['추론', 'effort'], ['권한', 'permission'], ['중지', 'stop'],
  ['사용량', 'context'], ['압축', 'compress'], ['제목', 'rename'], ['복사', 'copy'], ['통화', 'call'], ['보관', 'archive'], ['도움말', 'help'],
  ['스킬', 'skills'],
];
const MEMBERS = [
  { profile: 'atlas', display_name: '아틀라스' }, { profile: 'mira', display_name: '미라' }, { profile: 'nova', display_name: 'Nova Atlas' },
];
const SKILLS = [{ name: 'code-review', description: '코드 살펴보기' }, { name: 'weekly-report', description: '' }];
const ids = (found) => found?.items.map((item) => item.id) ?? null;

// ---- 명령인지 아닌지 ----

test('명령 13개와 스킬은 한글과 영어 이름이 모두 같은 명령이다', () => {
  assert.deepEqual(COMMANDS.map(({ name, id }) => [name, id]), NAMES);
  for (const [korean, english] of NAMES) {
    for (const text of [`/${korean}`, `/${english}`, `/${english.toUpperCase()}`, `/${korean.normalize('NFD')}`, `/${korean} \n`]) {
      assert.deepEqual(parseCommand(text), { name: english, arg: '' }, text);
    }
  }
  assert.deepEqual(parseCommand('/commands'), { name: 'help', arg: '' });
});

test('글을 붙일 수 있는 명령은 제목과 스킬뿐이다', () => {
  assert.deepEqual(parseCommand('/제목  회의  정리 '), { name: 'rename', arg: '회의  정리' });
  assert.deepEqual(parseCommand('/rename new title'), { name: 'rename', arg: 'new title' });
  assert.deepEqual(parseCommand('/skills code-review'), { name: 'skills', arg: 'code-review' });
  assert.equal(parseCommand('/압축 파일을 풀어 줘'), null);
});

test('명령이 아닌 글은 평소 메시지다', () => {
  for (const text of ['', '/', '//', '/usr/local', '/usr/local/bin 정리해 줘', '/알 수 없는말', '/모델들', '/new/path', '/constructor', ' /모델', '모델', '이건 /모델', '/ 모델',
    '/제목 첫 줄\n둘째 줄', '/모델\n바꿔 줘', '😀/모델']) assert.equal(parseCommand(text), null, JSON.stringify(text));
});

// ---- 목록 ----

test('/만 치면 모두, 이름을 다 치면 그 명령이 맨 앞에 온다', () => {
  const all = suggest('/', 1);
  assert.deepEqual([all.kind, all.range, ids(all)], ['command', [0, 1], NAMES.map(([, id]) => id)]);
  assert.deepEqual(all.items[0], { id: 'new', label: '/새주제', alias: '/new', detail: '새 주제 카드', run: 'new' });
  for (const [korean, english] of NAMES) {
    for (const text of [`/${korean}`, `/${english}`]) assert.equal(suggest(text, text.length).items[0].id, english, text);
  }
  assert.deepEqual(ids(suggest('/commands', 9)), ['help']);
});

test('앞이 같은 것 다음에 글자가 들어 있는 것이 온다', () => {
  assert.deepEqual(ids(suggest('/co', 3)), ['context', 'compress', 'copy', 'help']);
  assert.deepEqual(ids(suggest('/pr', 3)), ['project', 'compress']);
  assert.deepEqual(ids(suggest('/usr', 4)), null);
  assert.deepEqual(ids(suggest('/usr/local', 10)), null);
});

test('한글을 치는 도중의 글자와 초성으로도 찾는다', () => {
  for (const text of ['/ㅅ', '/새', '/샞', '/새주', '/새줒', '/새주제', '/ㅅㅈㅈ']) assert.equal(ids(suggest(text, text.length))?.[0], 'new', text);
  for (const text of ['/ㅂㅅ', '/ㅄ', '/복', '/볷']) assert.equal(ids(suggest(text, text.length))?.[0], 'copy', text);
  assert.deepEqual(ids(suggest('/ㅎㅎ', 3)), null);
  assert.deepEqual(ids(suggest('@ㅇㅌ', 3, { members: MEMBERS })), ['atlas']);
});

test('목록은 커서 바로 앞의 단어로만 정한다', () => {
  assert.equal(suggest('/모델', 0), null);
  assert.deepEqual(suggest('/모델', 1).range, [0, 1 + 2], '명령 이름 가운데에서는 남은 글자까지 지운다');
  assert.deepEqual(suggest('/모델회의 정리', 3).range, [0, 3], '붙어 있는 다른 글은 남긴다');
  assert.equal(suggest('/모델 회의', 4), null);
  assert.equal(suggest('글 /모', 4), null);
  assert.equal(suggest('/제목 새 이름', 8), null);
  assert.equal(suggest('/모', 99).range[1], 2);
});

test('@는 글 맨 앞이나 빈칸 뒤에서만 직원을 찾는다', () => {
  const at = (text, caret = text.length) => ids(suggest(text, caret, { members: MEMBERS }));
  assert.deepEqual(at('@'), ['atlas', 'mira', 'nova']);
  assert.deepEqual(at('안녕 @AT'), ['atlas', 'nova'], '앞이 같은 직원이 먼저다');
  assert.deepEqual(at('줄\n@미'), ['mira']);
  assert.deepEqual(at('전각　@미'), ['mira']);
  assert.deepEqual(at('/모델 @미'), ['mira']);
  for (const text of ['name@mi', '@@mi', '@mi@', '@mi ra', '@없는', '미라']) assert.equal(at(text), null, text);
  assert.deepEqual(at('@mi뒤', 3), ['mira']);
  assert.equal(at('@mi', 0), null);
  assert.equal(suggest('@', 1), null);
});

test('직원을 고르면 @프로필과 빈칸이 들어가고 이미 있는 빈칸은 겹치지 않는다', () => {
  const apply = (text, caret) => {
    const { range: [start, end], items: [{ insert }] } = suggest(text, caret, { members: MEMBERS });
    return [text.slice(0, start) + insert + text.slice(end), start + insert.length];
  };
  assert.deepEqual(apply('안녕 @아', 5), ['안녕 @atlas ', 10]);
  assert.deepEqual(apply('😀 @아 뒤', 5), ['😀 @atlas 뒤', 10]);
  assert.deepEqual(apply('@아\n뒤', 2), ['@atlas\n뒤', 7]);
  assert.deepEqual(apply('@아뒤', 2), ['@atlas 뒤', 7]);
});

test('/스킬 뒤에서는 켜진 스킬을 찾아 맥과 같은 문장으로 바꾼다', () => {
  for (const word of ['스킬', 'skills']) {
    const text = `/${word} `;
    const found = suggest(text, text.length, { skills: SKILLS });
    assert.deepEqual([found.kind, found.range, ids(found)], ['skill', [0, text.length], ['code-review', 'weekly-report']]);
  }
  assert.deepEqual(suggest('/스킬 rep', 7, { skills: SKILLS }).items, [
    { id: 'weekly-report', label: 'weekly-report', detail: '', insert: 'weekly-report 스킬을 써서 도와줘' },
  ]);
  assert.equal(suggest('/스킬 ', 4), null);
  assert.equal(suggest('/모델 code', 8, { skills: SKILLS }), null);
});

test('새 주제 카드에서는 @만 뜬다', () => {
  const options = { members: MEMBERS, skills: SKILLS, commands: false };
  assert.equal(suggest('/모', 2, options), null);
  assert.equal(suggest('/스킬 ', 4, options), null);
  assert.deepEqual(ids(suggest('@미', 2, options)), ['mira']);
});

// ---- 실행 ----

const WHERE = { topicId: 't1', profile: 'atlas' };

function setup(change = {}) {
  let state = {
    ...initialState(), projectId: 'p1', topicId: 't1', head: { state: 'ready', profile: 'atlas', projectId: 'p1' },
    topics: { ...initialState().topics, items: [{ id: 't1', project_id: 'p1', title: '회의', flight_code: 'HJ001', status: 'DEPARTED' }] },
    ...change,
  };
  const env = { calls: [], toasts: [], text: '', clock: 1000, answer: true, result: { ok: true, error: null }, compressed: { ok: true, error: null, value: { compressed: true } } };
  const log = (name, value) => (...args) => {
    env.calls.push([name, ...args]);
    return typeof value === 'function' ? value() : value;
  };
  const skills = [{ name: 'code-review', enabled: true }, { name: 'off', enabled: false }];
  env.api = {
    agentConfig: log('agentConfig', async () => ({ skills })),
    headSkills: log('headSkills', async () => ({ items: [{ name: 'code-review', description: '코드 살펴보기' }, { name: 'off', description: '꺼짐' }] })),
  };
  env.store = { get: () => state, update: (fn) => { state = fn(state); } };
  const deps = {
    api: env.api, store: env.store, now: () => env.clock, window: {},
    ui: { open: log('open'), openDrawer: log('openDrawer'), toast: (text, { tone = 'info' } = {}) => env.toasts.push([tone, text]), confirm: log('confirm', async () => env.answer) },
    session: {
      onForget: (fn) => { env.forget = fn; },
      topicOf: (id) => state.topics.items.find((topic) => topic.id === id) ?? null,
      async request(call) {
        const { epoch } = state;
        const result = { ok: false, stale: false, value: null, error: null };
        try { Object.assign(result, { value: await call(), ok: true }); } catch (error) { result.error = error; }
        return { ...result, stale: state.epoch !== epoch };
      },
      interrupt: log('interrupt', async () => env.result), renameTopic: log('renameTopic', async () => env.result), archiveTopic: log('archiveTopic', async () => env.result),
    },
    settings: { compress: log('compress', async () => env.compressed) },
    voice: { start: log('voice') },
  };
  env.deps = deps;
  env.commands = createCommands({ deps });
  deps.composer = {
    text: () => env.text, focus: log('focus'), setText: (text) => { env.text = text; },
    insert: ([start, end], text) => { env.text = env.text.slice(0, start) + text + env.text.slice(end); },
  };
  return env;
}

test('창을 여는 명령은 그 창을 연다', async () => {
  const env = setup();
  for (const id of ['new', 'project', 'model', 'effort', 'permission', 'context', 'rename', 'help', 'skills']) await env.commands.run(id, '', WHERE);
  assert.deepEqual(env.calls, [
    ['open', 'newtopic', { projectId: 'p1' }], ['openDrawer'], ['open', 'agent', { ...WHERE, page: 'models' }], ['open', 'agent', WHERE], ['open', 'agent', WHERE],
    ['open', 'context', WHERE], ['open', 'rename', { topicId: 't1' }], ['open', 'help', WHERE], ['open', 'skills', WHERE],
  ]);
  assert.deepEqual(env.toasts, []);
});

test('주제나 받는 직원이 없으면 아무 일도 없는 대신 안내한다', async () => {
  const env = setup();
  for (const id of ['model', 'effort', 'permission', 'context', 'compress', 'stop', 'rename', 'copy', 'archive']) await env.commands.run(id);
  for (const id of ['model', 'effort', 'permission', 'context', 'compress', 'skills']) await env.commands.run(id, '', { topicId: 't1', profile: null });
  assert.deepEqual(env.calls, []);
  assert.deepEqual(env.toasts, [...Array(9).fill(['error', '주제를 먼저 열어 주세요.']), ...Array(6).fill(['error', '받을 직원이 없어요. @직원으로 지정하거나 프로젝트 담당을 정해 주세요.'])]);
});

test('중지는 답을 쓰는 중일 때만 요청한다', async () => {
  const idle = setup();
  await idle.commands.run('stop', '', WHERE);
  assert.deepEqual([idle.calls, idle.toasts], [[], [['info', '지금 쓰고 있는 답이 없어요.']]]);

  const items = [{ id: 'm1', author_kind: 'agent', state: 'streaming' }];
  const busy = setup({ chat: { ...initialState().chat, topicId: 't1', items } });
  await busy.commands.run('stop', '', WHERE);
  assert.deepEqual([busy.calls, busy.toasts], [[['interrupt', 't1']], []]);
  busy.result = { ok: false, error: { kind: 'network', code: null } };
  await busy.commands.run('stop', '', WHERE);
  assert.equal(busy.toasts[0][0], 'error');
});

test('압축은 시작과 끝을 알리고, 실패는 settings.js에 맡긴다', async () => {
  const env = setup();
  await env.commands.run('compress', '', WHERE);
  assert.deepEqual(env.calls, [['compress', 't1', 'atlas']]);
  assert.deepEqual(env.toasts.map(([, text]) => text), ['대화를 압축하고 있어요…', '대화를 압축했어요.']);
  for (const compressed of [{ ok: true, error: null, value: { compressed: false } }, { ok: false, error: { kind: 'conflict', code: 'agent_busy' }, value: null }]) {
    env.toasts.length = 0;
    env.compressed = compressed;
    await env.commands.run('compress', '', WHERE);
    assert.equal(env.toasts.length, 1);
  }
});

test('제목은 글이 붙어 있으면 바로 바꾼다', async () => {
  const env = setup();
  await env.commands.run('rename', '새 이름', WHERE);
  assert.deepEqual([env.calls, env.toasts], [[['renameTopic', 't1', '새 이름']], [['info', '제목을 바꿨어요.']]]);
  await env.commands.run('rename', '가'.repeat(121), WHERE);
  assert.equal(env.calls.length, 1);
  assert.equal(env.toasts[1][0], 'error');
  env.result = { ok: false, error: { kind: 'conflict', code: 'topic_archived' } };
  await env.commands.run('rename', '또', WHERE);
  assert.deepEqual(env.toasts[2], ['error', '보관된 주제예요.']);
});

test('보관은 확인한 뒤에만 한다', async () => {
  const env = setup();
  env.answer = false;
  await env.commands.run('archive', '', WHERE);
  assert.deepEqual(env.calls.map(([name]) => name), ['confirm']);
  assert.match(env.calls[0][1].body, /^HJ001 · 회의\n/);
  env.answer = true;
  await env.commands.run('archive', '', WHERE);
  assert.deepEqual(env.calls.at(-1), ['archiveTopic', 't1']);
});

test('복사와 통화는 부른 그 순간에 시작한다', () => {
  const env = setup();
  let written = 0;
  env.deps.window = {
    navigator: { clipboard: { write: async () => { written += 1; } } },
    ClipboardItem: class {}, Blob,
  };
  env.api.messages = async () => ({ items: [], page: { before: null } });
  env.commands.run('copy', '', WHERE);
  assert.equal(written, 1);
  env.commands.run('call', '', WHERE);
  assert.deepEqual(env.calls.at(-1), ['voice']);
});

test('통화 중에는 다시 걸지 않고 안내한다', async () => {
  const env = setup({ voice: { ...initialState().voice, phase: 'listening' } });
  await env.commands.run('call', '', WHERE);
  assert.deepEqual([env.calls, env.toasts], [[], [['info', '이미 통화하고 있어요.']]]);
});

test('스킬은 켜진 것만 읽고, 설명은 헤드에게만 있다', async () => {
  const env = setup();
  await env.commands.loadSkills('atlas');
  assert.deepEqual(env.store.get().skills.atlas, { items: [{ name: 'code-review', description: '코드 살펴보기' }], loading: false, error: null });
  assert.deepEqual(env.calls, [['agentConfig', 'atlas'], ['headSkills']]);
  env.calls.length = 0;
  await env.commands.loadSkills('mira');
  assert.deepEqual(env.calls, [['agentConfig', 'mira']]);
  assert.deepEqual(env.store.get().skills.mira.items, [{ name: 'code-review', description: '' }]);
});

test('칠 때마다 불러도 스킬 요청은 되풀이되지 않는다', async () => {
  const env = setup();
  env.api.agentConfig = async () => { env.calls.push(['config']); throw { kind: 'network', code: null }; };
  await Promise.all([env.commands.loadSkills('mira'), env.commands.loadSkills('mira', { again: true })]);
  await env.commands.loadSkills('mira');
  assert.equal(env.calls.length, 1);
  assert.deepEqual(env.store.get().skills.mira, { items: [], loading: false, error: { kind: 'network', code: null } });
  await env.commands.loadSkills('mira', { again: true });
  assert.equal(env.calls.length, 2);
  env.clock += 60000;
  await env.commands.loadSkills('mira');
  assert.equal(env.calls.length, 3);
  env.forget();
  await env.commands.loadSkills('mira');
  assert.equal(env.calls.length, 4);
});

/** 두 세션의 스킬 읽기가 끝날 수 있는 모든 차례. 로그아웃, 로그인, 새 요청의 답은 이 차례로만 온다. */
const orders = (steps) => (steps.length ? steps.flatMap((step) => orders(steps.filter((item) => item !== step)).map((rest) => [step, ...rest])) : [[]]);
const SKILL_ORDERS = orders(['old config', 'old guide', 'logout', 'login', 'new config', 'new guide']).filter((order) => {
  const at = (step) => order.indexOf(step);
  return at('logout') < at('login') && at('login') < Math.min(at('new config'), at('new guide'));
});

/** 헤드의 스킬 읽기. 요청의 답은 `answer`를 불러야 온다. */
function setupSkillReads() {
  const env = setup();
  const waiting = { config: [], guide: [] };
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  const later = (name) => () => new Promise((resolve, reject) => { waiting[name].push({ resolve, reject }); });
  Object.assign(env.api, { agentConfig: later('config'), headSkills: later('guide') });
  return {
    get skills() { return env.store.get().skills; },
    login() {
      env.store.update((state) => ({ ...state, head: { state: 'ready', profile: 'atlas', projectId: 'p1' } }));
      env.commands.loadSkills('atlas');
    },
    logout() {
      env.store.update((state) => ({ ...initialState(), epoch: state.epoch + 1 }));
      env.forget();
    },
    async answer(name, index, value) {
      if (value) waiting[name][index].resolve(value);
      else waiting[name][index].reject({ kind: 'server', code: null });
      await settle();
    },
  };
}

test('스킬 읽기의 두 답이 로그아웃과 어떤 차례로 끝나도 새 세션의 스킬 상태가 바뀌지 않는다', async () => {
  const answers = {
    'old config': { skills: [{ name: 'old-skill', enabled: true }] }, 'old guide': { items: [{ name: 'old-skill', description: '옛 설명' }] },
    'new config': { skills: [{ name: 'code-review', enabled: true }] }, 'new guide': { items: [{ name: 'code-review', description: '코드 살펴보기' }] },
  };
  assert.equal(SKILL_ORDERS.length, 60);
  for (const failed of [[], ['old config'], ['old guide'], ['old config', 'old guide']]) {
    for (const order of SKILL_ORDERS) {
      // 견줄 쪽에는 옛 요청의 답이 끝내 오지 않는다.
      const [env, control] = [setupSkillReads(), setupSkillReads()];
      for (const target of [env, control]) target.login();
      const seen = [];
      for (const step of order) {
        seen.push(step);
        const [age, name] = step.split(' ');
        for (const target of age === 'old' ? [env] : [env, control]) {
          if (step === 'logout' || step === 'login') target[step]();
          else await target.answer(name, age === 'old' ? 0 : 1, failed.includes(step) ? null : answers[step]);
        }
        const where = `${seen.join(' → ')} (실패: ${failed.join(', ') || '없음'})`;
        if (seen.includes('logout')) assert.deepEqual(env.skills, control.skills, where);
      }
      assert.deepEqual(env.skills, { atlas: { items: [{ name: 'code-review', description: '코드 살펴보기' }], loading: false, error: null } }, order.join(' → '));
    }
  }
});

test('이름을 붙인 /스킬은 바로 넣고, 모르는 이름이면 창을 연다', async () => {
  const env = setup();
  await env.commands.loadSkills('atlas');
  env.calls.length = 0;
  const done = env.commands.run('skills', 'Code-Review', WHERE);
  env.text = ''; // 보낸 입력칸은 부른 쪽이 비운다.
  await done;
  assert.equal(env.text, skillText('code-review'));
  env.commands.insertSkill('code-review');
  assert.equal(env.text, 'code-review 스킬을 써서 도와줘 code-review 스킬을 써서 도와줘');
  await env.commands.run('skills', 'off', WHERE);
  assert.deepEqual(env.calls.at(-1), ['open', 'skills', WHERE]);
});

// ---- 뜨는 목록의 키와 누름 ----

class FakeNode {
  constructor() {
    Object.assign(this, { dataset: {}, children: [], attributes: {}, handlers: {}, style: { setProperty() {} }, parent: null, scrollTop: 0 });
  }
  setAttribute(name, value) { this.attributes[name] = value; }
  removeAttribute(name) { delete this.attributes[name]; }
  addEventListener(name, fn) { this.handlers[name] = fn; }
  append(...nodes) { for (const node of nodes) { this.children.push(node); node.parent = this; } }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  remove() { this.parent.children = this.parent.children.filter((node) => node !== this); }
  contains() { return true; }
}

function openMenu(text, options = {}) {
  const env = { text, caret: text.length, log: [], anchor: new FakeNode() };
  env.menu = createMenu(env.anchor, {
    read: () => ({ text: env.text, caret: env.caret, members: MEMBERS, skills: SKILLS, topicId: 't1', profile: null, commands: true, ...options }),
    replace(range, value) {
      env.log.push(['replace', range, value]);
      env.text = env.text.slice(0, range[0]) + value + env.text.slice(range[1]);
      env.caret = range[0] + value.length;
      env.menu.update();
    },
    run: (name, arg) => env.log.push(['run', name, arg]),
  });
  env.key = (key, extra = {}) => {
    const event = { key, keyCode: 0, prevented: false, preventDefault() { this.prevented = true; }, ...extra };
    const used = env.menu.handleKey(event);
    assert.equal(event.prevented, used, '쓴 키만 기본 동작을 막는다');
    return used;
  };
  env.type = (value, caret = value.length) => { Object.assign(env, { text: value, caret }); env.menu.update(); };
  env.rows = () => env.anchor.children[0]?.children ?? [];
  env.current = () => env.rows().find((row) => row.attributes['aria-current'])?.dataset.id ?? null;
  env.menu.update();
  return env;
}

beforeEach(() => {
  globalThis.Node = FakeNode;
  globalThis.document = {
    createElement: () => new FakeNode(), createTextNode: () => new FakeNode(), getElementById: () => new FakeNode(),
    addEventListener() {}, removeEventListener() {},
  };
  globalThis.ResizeObserver = class { observe() {} disconnect() {} };
});

test('화살표로 돌며 고르고 Return과 Tab으로 넣는다', () => {
  const env = openMenu('@');
  assert.equal(env.current(), 'atlas');
  assert.ok(env.key('ArrowUp'));
  assert.equal(env.current(), 'nova');
  assert.ok(env.key('ArrowDown') && env.key('ArrowDown'));
  assert.equal(env.current(), 'mira');
  assert.ok(env.key('Enter'));
  assert.deepEqual(env.log, [['replace', [0, 1], '@mira ']]);
  assert.equal(env.rows().length, 0);
  assert.equal(env.key('Enter'), false, '닫힌 뒤의 Return은 입력칸의 것이다');

  const tab = openMenu('/모');
  assert.ok(tab.key('Tab'));
  assert.deepEqual(tab.log, [['replace', [0, 2], ''], ['run', 'model', '']], '친 글을 지운 다음 실행한다');
});

test('글자를 더 치면 고른 줄이 맨 위로 돌아간다', () => {
  const env = openMenu('/');
  env.key('ArrowDown');
  env.menu.update();
  assert.equal(env.current(), 'project', '글이 그대로면 고른 줄도 그대로다');
  env.type('/c');
  assert.equal(env.current(), 'context');
});

test('조합 중인 키와 조합키는 가로채지 않는다', () => {
  const env = openMenu('/ㅅ');
  for (const extra of [{ isComposing: true }, { keyCode: 229 }]) {
    for (const key of ['Enter', 'ArrowDown', 'Escape', 'Tab']) assert.equal(env.key(key, extra), false);
  }
  for (const extra of [{ metaKey: true }, { altKey: true }, { shiftKey: true }, { ctrlKey: true }]) {
    for (const key of ['Enter', 'ArrowDown', 'Tab']) assert.equal(env.key(key, extra), false);
  }
  assert.equal(env.key('a'), false);
  assert.deepEqual([env.log, env.current()], [[], 'new']);
});

test('Esc로 닫으면 글이 바뀔 때까지 다시 뜨지 않는다', () => {
  const env = openMenu('/모');
  assert.ok(env.key('Escape'));
  env.menu.update();
  assert.equal(env.rows().length, 0);
  assert.equal(env.key('Escape'), false);
  env.type('/모델');
  assert.equal(env.current(), 'model');
});

test('누르면 그때의 글에서 자리를 다시 찾는다', () => {
  const env = openMenu('안녕 @아');
  Object.assign(env, { text: '안녕  @아틀', caret: 7 }); // 누르는 순간 조합이 확정됐지만 아직 update가 오지 않았다.
  env.rows()[0].handlers.click();
  assert.deepEqual(env.log, [['replace', [4, 7], '@atlas ']]);
  assert.equal(env.text, '안녕  @atlas ');
  const down = { prevented: 0, preventDefault() { this.prevented += 1; } };
  const again = openMenu('@');
  const list = again.anchor.children[0];
  list.handlers.pointerdown(down);
  list.handlers.mousedown(down);
  assert.equal(down.prevented, 2, '입력칸의 초점을 빼앗지 않는다');
});

test('새 주제 카드의 목록은 /에 뜨지 않는다', () => {
  const env = openMenu('/', { commands: false });
  assert.equal(env.rows().length, 0);
  assert.equal(env.key('Enter'), false);
});
