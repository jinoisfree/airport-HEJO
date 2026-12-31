import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import {
  REASONING, RESET_TITLE, chipFace, contextSummary, createSettings, currentChoice, modelDetail, modelGlyph, modelName, modelRows, modelSections,
  openedFamily, permissionRows, settingErrorText,
} from '../../dashboard/webapp/js/settings.js';
import { sheets } from '../../dashboard/webapp/js/views/settings.js';

const example = (name) => JSON.parse(readFileSync(new URL(`../../../docs/api-examples/plugin/${name}.json`, import.meta.url), 'utf8'));
const settle = () => new Promise((resolve) => setImmediate(resolve));

// ---- 모델 목록과 이름: 맥 ModelCatalogTests.swift·ComposerPickerTests.swift의 입력과 기대값이다. 모델 이름은 가상의 시험 입력이다 ----

const ref = (id, provider = 'anthropic') => ({ provider, id });
const source = (id, provider = 'anthropic', more = {}) => ({ provider, id, label: id, context_window: null, subscription_route: true, ...more });
const claude = (...ids) => ids.map((id) => source(id));
const codex = (...ids) => ids.map((id) => source(id, 'openai-codex'));
const ids = (items) => items.map((item) => item.id);
const allOf = (sections) => sections.flatMap((item) => [...item.latest, ...item.previous]);

test('모델 이름은 계열·버전·별칭을 읽고 규칙 밖의 ID는 그대로 둔다', () => {
  for (const [id, expected] of [
    ['claude-opus-5-5', 'Opus 5.5'], ['claude-opus-4-8-20260101', 'Opus 4.8'], ['claude-sonnet-5-10', 'Sonnet 5.10'],
    ['claude-haiku-4-5-20251001', 'Haiku 4.5'], ['claude-3-5-sonnet-20241022', 'Sonnet 3.5'], ['claude-3-haiku-20240307', 'Haiku 3'],
    ['claude-sonnet-5-5[1m]', 'Sonnet 5.5'], ['sonnet', 'Sonnet'], ['sonnet[1m]', 'Sonnet'], ['o3[1m]', 'o3'],
    ['gpt-5', 'GPT-5'], ['gpt-5.6-codex', 'GPT-5.6 Codex'], ['gpt-5.1-codex-max', 'GPT-5.1 Codex Max'], ['gpt-6.1-terra-900k', 'GPT-6.1 Terra 900K'],
    ['codex-mini-1.5m-12', 'Codex Mini 1.5M 12'], ['gpt-6-1m-3b', 'GPT-6 1M 3b'], ['gpt-4o-mini', 'GPT-4o Mini'], ['gpt-5.6-20260101', 'GPT-5.6'],
    ['gpt-5.6-codex[fast]', 'GPT-5.6 Codex [fast]'], ['codex-mini-latest', 'Codex Mini Latest'], ['claude-new-123-456', 'New 123.456'],
  ]) assert.equal(modelName(id), expected, id);
  for (const id of ['model-example-1', 'o3', 'x[', 'x]', '', 'claude-new-1234', 'gpt-1.2345', 'o3[fast]']) assert.equal(modelName(id), id);
});

test('보조 글에는 날짜와 아는 문맥 한도만 남는다', () => {
  assert.equal(modelDetail({ id: 'claude-haiku-4-5-20251001', context_window: 200000 }), '2025.10.01 · 200K');
  assert.equal(modelDetail({ id: 'claude-haiku-4-5-20251001[1m]', context_window: null }), '2025.10.01');
  assert.equal(modelDetail({ id: 'gpt-5.6-2026-01-02', context_window: 272000 }), '2026.01.02 · 272K');
  for (const item of [{ id: 'claude-opus-5-5', context_window: 1000000 }, { id: 'sonnet[1m]', context_window: 200000 }, { id: 'opus', context_window: null }]) {
    assert.equal(modelDetail(item), '');
  }
});

test('같은 계열에서 버전이 가장 큰 하나만 최신이다', () => {
  const split = (models) => modelSections(models, null).map((item) => [item.title, ids(item.latest), ids(item.previous)]);
  assert.deepEqual(split(claude('claude-opus-5-5', 'claude-opus-5-1', 'claude-opus-4-8-20260101', 'claude-sonnet-5-5', 'claude-sonnet-5-0', 'claude-haiku-5-5')),
    [['Claude', ['claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-5-5'], ['claude-opus-5-1', 'claude-opus-4-8-20260101', 'claude-sonnet-5-0']]]);
  assert.deepEqual(split(codex('gpt-5.6-codex', 'gpt-5.5-codex', 'gpt-5.6')), [['Codex', ['gpt-5.6-codex', 'gpt-5.6'], ['gpt-5.5-codex']]]);
  assert.deepEqual(split(codex('codex-mini', 'codex-max', 'gpt-5.6', 'gpt-5.5')), [['Codex', ['codex-mini', 'codex-max', 'gpt-5.6'], ['gpt-5.5']]]);
  // 글자가 아니라 숫자로 비교하고, 날짜 꼬리가 없는 것, 날짜가 늦은 것이 최신이다. 온 차례와 상관없다.
  for (const [newer, older] of [['claude-opus-5-10', 'claude-opus-5-9'], ['claude-opus-4-8', 'claude-opus-4-8-20260101'], ['claude-opus-4-8-20260301', 'claude-opus-4-8-20260101']]) {
    for (const pair of [[newer, older], [older, newer]]) assert.deepEqual(split(claude(...pair)), [['Claude', [newer], [older]]]);
  }
});

test('구독 경로가 확인된 모델과 지금 제공자의 모델만 보인다', () => {
  const candidate = (route) => source('gpt-5.6', 'openai-codex', { subscription_route: route });
  for (const [current, route, isShown] of [
    [ref('gpt-5.5', 'openai-codex'), true, true], [ref('gpt-5.5', 'openai-codex'), false, true],
    [ref('claude-opus-5-5'), true, true], [ref('claude-opus-5-5'), false, false], [ref('claude-opus-5-5'), undefined, false], [null, false, false],
  ]) {
    const found = modelSections([...claude('claude-opus-5-5'), candidate(route)], current);
    assert.equal(found.some((item) => item.family === 'codex'), isShown, `${current?.id} ${route}`);
  }
  assert.deepEqual(modelSections([...codex('gpt-5.6'), source('model-example-1', 'example-provider'), ...claude('claude-opus-5-5')], null).map((item) => item.title), ['Claude', 'Codex']);
  assert.deepEqual(modelSections([source('claude-opus-5-5', 'my-claude')], null), []);
});

test('구역마다 제공자는 하나다: 지금 제공자, 아니면 모델이 많은 쪽, 같으면 앞선 쪽', () => {
  const own = 'claude-example';
  const models = [...claude('claude-sonnet-5-5', 'claude-opus-5-5'), ...['claude-sonnet-5-5', 'claude-opus-5-5', 'opus'].map((id) => source(id, own))];
  const slugOf = (list, current) => modelSections(list, current)[0].latest[0].provider;
  assert.equal(slugOf(models, ref('opus', own)), own);
  assert.equal(slugOf(models, ref('claude-opus-5-5')), 'anthropic');
  assert.equal(slugOf(models, null), own);
  assert.equal(slugOf([source('claude-opus-5-5'), source('claude-opus-5-5', own)], null), 'anthropic');
  assert.equal(slugOf([source('claude-opus-5-5', own), source('claude-opus-5-5')], null), own);
});

test('문맥만 다른 같은 모델은 하나만 보이고, 고른 변형의 ID가 남는다', () => {
  const [plain, variant] = ['claude-sonnet-5-5', 'claude-sonnet-5-5[1m]'];
  for (const models of [claude(plain, variant), claude(variant, plain)]) {
    assert.deepEqual(ids(allOf(modelSections(models, ref(variant)))), [variant]);
    for (const current of [null, ref(plain), ref(variant, 'example-provider')]) assert.deepEqual(ids(allOf(modelSections(models, current))), [plain]);
  }
});

// ---- 지금 값과 줄 ----

const settingsOf = ({ model = null, reasoning = null, permission = 'Ask', applied = true } = {}) => ({
  topic_id: 't1', profile: 'atlas', model: { value: model, applied: true }, reasoning: { value: reasoning, applied: true },
  permission: { value: permission, applied }, updated_at: '2026-01-01T00:00:00Z',
});
const listOf = (items, more = {}) => ({ items, current: null, loading: false, error: null, config: null, ...more });
const describeRows = (rows) => rows.map((row) => {
  if (row.kind === 'option') return row.title + (row.isCurrent ? ' ✓' : '');
  if (row.kind === 'toggle') return `${row.isOpen ? 'v' : '>'} ${row.title}`;
  return row.kind === 'section' ? `[${row.title}]` : row.title;
});

test('칩의 이름은 주제에 고른 값, 직원 기본값, Hermes의 현재 값 차례로 정해진다', () => {
  const list = listOf([], { current: ref('claude-haiku-5-5') });
  const config = { model: ref('claude-opus-5-6'), reasoning: 'xhigh' };
  const titles = (settings, models) => {
    const choice = currentChoice(settings, models);
    return [choice.modelTitle, choice.reasoningTitle, choice.permissionTitle];
  };
  assert.deepEqual(titles(null, undefined), ['모델', 'Hermes 기본', '미확인']);
  assert.deepEqual(titles(settingsOf(), list), ['Haiku 5.5 (기본)', 'Hermes 기본', 'Ask']);
  assert.deepEqual(titles(settingsOf(), { ...list, config }), ['Opus 5.6 (기본)', 'Extra High (기본)', 'Ask']);
  assert.deepEqual(titles(settingsOf({ model: ref('gpt-6-luna', 'openai-codex'), reasoning: 'Max' }), { ...list, config }), ['GPT-6 Luna', 'Max', 'Ask']);
  assert.equal(currentChoice(settingsOf(), { ...list, config: { model: null, reasoning: 'none' } }).reasoningTitle, '추론 끔 (기본)');
  assert.equal(currentChoice(example('settings-put-unsupported').response, list).permissionTitle, 'Plan (미적용)');
});

test('칩은 모델과 추론의 값만 쓰고, 적용되지 않은 값이 있으면 추론 자리에 미적용이라고만 쓴다', () => {
  const opus = ref('claude-opus-5-6');
  const face = (options, config = { model: opus, reasoning: 'high' }, unapplied = []) => {
    const settings = settingsOf(options);
    for (const name of unapplied) settings[name].applied = false;
    const { model, level, name } = chipFace(currentChoice(settings, listOf([], { config })));
    return [`${model} · ${level}`, name];
  };
  assert.deepEqual(face(), ['Opus 5.6 · High', '모델 Opus 5.6 (기본), 추론 High (기본), 허용 Ask']);
  assert.deepEqual(face({ model: opus, reasoning: 'High' }), ['Opus 5.6 · High', '모델 Opus 5.6, 추론 High, 허용 Ask']);
  assert.equal(face({}, { model: opus, reasoning: 'xhigh' })[0], 'Opus 5.6 · Extra High');
  assert.deepEqual(face({}, { model: opus, reasoning: null }), ['Opus 5.6 · 추론 기본', '모델 Opus 5.6 (기본), 추론 Hermes 기본, 허용 Ask']);
  assert.deepEqual(face({ model: opus, reasoning: 'Max' }, undefined, ['model']), ['Opus 5.6 · 미적용', '모델 Opus 5.6 (미적용), 추론 Max, 허용 Ask']);
  assert.deepEqual(face({ model: opus, reasoning: 'Max' }, undefined, ['reasoning']), ['Opus 5.6 · 미적용', '모델 Opus 5.6, 추론 Max (미적용), 허용 Ask']);
  assert.deepEqual(face({ permission: 'Plan' }, undefined, ['permission']), ['Opus 5.6 · High', '모델 Opus 5.6 (기본), 추론 High (기본), 허용 Plan (미적용)']);
});

test('모델 칩의 기호는 보이는 목록에 있는 모델만 제공자 모양이다', () => {
  const list = listOf([...claude('claude-opus-5-5'), ...codex('gpt-5.6')]);
  assert.equal(modelGlyph(list, ref('claude-opus-5-5')), 'claude');
  assert.equal(modelGlyph(list, ref('gpt-5.6', 'openai-codex')), 'codex');
  assert.equal(modelGlyph(list, ref('model-example-1', 'example-provider')), 'cpu');
  assert.equal(modelGlyph(undefined, ref('claude-opus-5-5')), 'claude');
  assert.equal(modelGlyph(list, null), 'cpu');
});

test('모델 창의 줄은 맥과 같은 차례이고 고를 값은 PUT 본문 그대로다', () => {
  const list = listOf([...claude('claude-opus-5-5', 'claude-opus-5-1', 'claude-sonnet-5-5'), ...codex('gpt-5.6-codex')], { current: ref('claude-opus-5-5') });
  const rows = (settings, query = '', open = []) => modelRows(list, currentChoice(settings, list), query, new Set(open));
  assert.deepEqual(describeRows(rows(settingsOf())), ['[Claude]', 'Opus 5.5 ✓', 'Sonnet 5.5', '> 이전 모델 (1)', '[Codex]', 'GPT-5.6 Codex']);
  assert.deepEqual(describeRows(rows(settingsOf(), '', ['claude'])), ['[Claude]', 'Opus 5.5 ✓', 'Sonnet 5.5', 'v 이전 모델 (1)', 'Opus 5.1', '[Codex]', 'GPT-5.6 Codex']);
  assert.deepEqual(rows(settingsOf()).at(-1).change, { model: { provider: 'openai-codex', id: 'gpt-5.6-codex' } });
  // 검색에는 이전 모델도 바로 나온다. 이름과 ID를 대소문자 없이 본다.
  assert.deepEqual(describeRows(rows(settingsOf(), ' OPUS ')), ['[Claude]', 'Opus 5.5 ✓', 'Opus 5.1']);
  assert.deepEqual(describeRows(rows(settingsOf(), 'opus-5-1')), ['[Claude]', 'Opus 5.1']);
  assert.deepEqual(describeRows(rows(settingsOf(), '없는 모델')), ['맞는 모델이 없습니다']);
  // 고른 모델이 목록 밖이면 맨 위에 글로만 보인다. 고른 값이 있을 때만 되돌리는 줄이 있다.
  const outside = rows(settingsOf({ model: ref('claude-sonnet-5-5', 'example-provider') }));
  assert.equal(describeRows(outside)[0], '현재: Sonnet 5.5');
  assert.deepEqual([outside.at(-1).title, outside.at(-1).detail, outside.at(-1).change], ['직원 기본값으로', 'Opus 5.5', { model: null }]);
  assert.equal(openedFamily(list, ref('claude-opus-5-1')), 'claude');
  assert.equal(openedFamily(list, ref('claude-opus-5-5')), null);
});

test('모델 목록이 없을 때 읽는 중·구독 없음·실패를 가린다', () => {
  const rows = (models) => describeRows(modelRows(models, currentChoice(null, models), '', new Set()));
  assert.deepEqual(rows(undefined), ['모델 목록을 읽는 중…']);
  assert.deepEqual(rows(listOf([], { loading: true })), ['모델 목록을 읽는 중…']);
  assert.deepEqual(rows(listOf([])), ['구독 로그인을 확인할 수 없어요.\n모델 선택 창을 다시 열면 목록을 갱신해요.']);
  assert.deepEqual(rows(listOf([], { error: { kind: 'network' } })), []);
});

test('추론의 단계와 되돌리기 글, 허용의 줄과 읽기 전의 잠금', () => {
  const unset = currentChoice(settingsOf(), undefined);
  assert.deepEqual(REASONING.map(({ value }) => value), ['Low', 'Medium', 'High', 'Max']);
  assert.equal(RESET_TITLE, '직원 기본값으로');
  assert.deepEqual(permissionRows(unset).map((row) => [row.title, row.detail, row.glyph, row.isDisabled]), [
    ['Ask', '명령·파일 쓰기마다 허락 요청', 'shield-check', false], ['Accept edits', '파일 수정은 자동, 명령은 허락', 'shield', false],
    ['Plan', '계획만 세우고 실행 안 함', 'shield', false], ['Bypass', '허락 없이 모두 실행', 'shield-off', false],
  ]);
  assert.ok(permissionRows(currentChoice(null, undefined)).every((row) => row.isDisabled && !row.isCurrent));
  // 저장만 된 값은 고른 줄에만 표시가 붙고, 고르는 값은 그대로다.
  const plan = permissionRows(currentChoice(example('settings-put-unsupported').response, undefined));
  assert.deepEqual(describeRows(plan), ['Ask', 'Accept edits', 'Plan (미적용) ✓', 'Bypass']);
  assert.deepEqual(plan[2].change, { permission: 'Plan' });
});

test('모델, 추론, 허용은 직원 이름이 붙은 창 하나에 있다', () => {
  assert.deepEqual(Object.entries(sheets).map(([name, { kind }]) => [name, kind]), [['agent', 'sheet'], ['context', 'popover']]);
  assert.equal(sheets.context.title, '컨텍스트');
  const state = { ...initialState(), projects: [{ id: 'p1', members: [{ profile: 'atlas', display_name: '아틀라스' }, { profile: 'nova', display_name: null }] }] };
  state.topics = { ...state.topics, items: [{ id: 't1', project_id: 'p1' }] };
  const titleOf = (profile) => sheets.agent.title({ topicId: 't1', profile }, { store: { get: () => state } });
  assert.deepEqual([titleOf('atlas'), titleOf('nova')], ['아틀라스 설정', 'nova 설정']);
});

test('사용량은 percent를 먼저 쓰고 모르는 값은 알 수 없음이다', () => {
  const ok = contextSummary(example('context-ok').response);
  assert.deepEqual([ok.percent, ok.percentText, ok.usedText, ok.leftText, ok.isEstimated], [6, '6%', '12.8K / 200K 토큰', '187.2K 토큰', false]);
  const unknown = contextSummary(example('context-unknown').response);
  assert.deepEqual([unknown.percent, unknown.percentText, unknown.usedText, unknown.leftText], [null, '알 수 없음', '알 수 없음', null]);
  assert.equal(contextSummary({ used: 500000, limit: 1000000, percent: null }).percent, 50);
  assert.equal(contextSummary({ used: 300, limit: 200, percent: null }).percent, 100);
  assert.deepEqual(contextSummary({ used: null, limit: 1000000, percent: null }).usedText, '알 수 없음 / 1M 토큰');
  assert.equal(contextSummary(undefined).percent, null);
});

// ---- 동작 ----

const KEY = 't1/atlas';

function setup() {
  let state = initialState();
  const listeners = { event: [], forget: [] };
  const calls = [];
  const env = {
    toasts: [], asked: [], answer: true,
    store: { get: () => state, update(fn) { state = fn(state); } },
    get setting() { return state.settings[KEY]; },
    get context() { return state.context[KEY]; },
    get models() { return state.models.atlas; },
    set: (values) => { state = { ...state, ...values }; },
    /** 이름이 같은 요청 가운데 `index`번째(뒤에서부터는 음수). */
    call: (name, index = -1) => calls.filter((item) => item.name === name).at(index),
    count: (name) => calls.filter((item) => item.name === name).length,
    bodies: () => calls.filter((item) => item.name === 'put').map((item) => item.args[2]),
    async emit(event) { for (const fn of listeners.event) fn(event); await settle(); },
    // 로그아웃·다른 사용자: 세대를 올리고 비운다.
    async forget() { state = { ...initialState(), epoch: state.epoch + 1 }; for (const fn of listeners.forget) fn(); await settle(); },
  };
  const api = {};
  for (const [method, name] of Object.entries({ agentSettings: 'get', putAgentSettings: 'put', models: 'models', agentConfig: 'config', context: 'context', compress: 'compress' })) {
    api[method] = (...args) => new Promise((resolve, reject) => {
      calls.push({
        name, args, ok: async (value) => { resolve(value); await settle(); },
        fail: async (kind, code = null) => { reject(Object.assign(new Error(kind), { kind, code })); await settle(); },
      });
    });
  }
  const session = {
    setDraft(key, draft) { env.set({ drafts: { ...state.drafts, [key]: draft } }); },
    async request(call) {
      const { epoch } = state;
      const result = { ok: false, stale: false, value: null, error: null, events: [] };
      try { Object.assign(result, { value: await call(), ok: true }); } catch ({ kind, code }) { result.error = { kind, code }; }
      return { ...result, stale: state.epoch !== epoch };
    },
    onEvent: (fn) => { listeners.event.push(fn); }, onForget: (fn) => { listeners.forget.push(fn); },
    topicOf: (id) => state.topics.items.find((item) => item.id === id),
  };
  const ui = {
    toast: (text, { tone = 'info' } = {}) => env.toasts.push([text, tone]),
    confirm: async (question) => { env.asked.push(question); return env.answer; },
  };
  env.settings = createSettings({ api, store: env.store, session, ui });
  env.open = async (value = settingsOf()) => {
    env.settings.load('t1', 'atlas');
    await env.call('get').ok(value);
  };
  env.answering = (isOn) => env.set({ chat: { ...state.chat, topicId: 't1', items: isOn ? [{ id: 'm1', author_profile: 'atlas', state: 'streaming' }] : [] } });
  return env;
}

const completed = (context = null) => ({
  type: 'message.completed', data: { topic_id: 't1', message: { id: 'm1', author_kind: 'agent', author_profile: 'atlas', state: 'completed' }, delivery: {}, context },
});

test('읽은 설정을 두고, 앞선 읽기의 늦은 답은 버린다', async () => {
  const env = setup();
  env.settings.load('t1', 'atlas');
  assert.deepEqual(env.setting, { value: null, loading: true, saving: false, error: null, notice: null });
  env.settings.load('t1', 'atlas');
  await env.call('get', 1).ok(example('settings-get-ok').response);
  await env.call('get', 0).ok(settingsOf({ reasoning: 'Low' }));
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.loading], ['High', false]);
});

test('고른 항목만 한 번 보내고 답을 기다리는 동안에도 고른 값이 보인다', async () => {
  const env = setup();
  await env.open();
  const saved = env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.saving], ['Max', true]);
  assert.deepEqual(env.call('put').args, ['t1', 'atlas', { reasoning: 'Max' }]);
  await env.call('put').ok(settingsOf({ reasoning: 'Max' }));
  assert.deepEqual(await saved, { ok: true, error: null });
  assert.deepEqual([env.setting.saving, env.setting.error, env.setting.notice, env.count('put')], [false, null, null, 1]);
});

test('기본값으로 되돌리기는 null을 보낸다', async () => {
  const env = setup();
  await env.open(settingsOf({ model: ref('claude-opus-5-5'), reasoning: 'Max' }));
  env.settings.save('t1', 'atlas', { model: null });
  assert.deepEqual(env.bodies(), [{ model: null }]);
  assert.equal(env.setting.value.model.value, null);
  await env.call('put').ok(example('settings-put-reset').response);
  assert.equal(env.setting.value.reasoning.value, null);
});

test('저장 중에 또 고르면 마지막 값만 이어서 보내고, 앞의 늦은 답이 되돌리지 않는다', async () => {
  const env = setup();
  await env.open();
  env.settings.save('t1', 'atlas', { reasoning: 'Low' });
  env.settings.save('t1', 'atlas', { reasoning: 'High' });
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  env.settings.save('t1', 'atlas', { model: ref('claude-opus-5-5') });
  assert.equal(env.count('put'), 1);
  await env.call('put', 0).ok(settingsOf({ reasoning: 'Low' }));
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.value.model.value.id, env.setting.saving], ['Max', 'claude-opus-5-5', true]);
  assert.deepEqual(env.bodies(), [{ reasoning: 'Low' }, { reasoning: 'Max', model: ref('claude-opus-5-5') }]);
  await env.call('put', 1).ok(settingsOf({ reasoning: 'Max', model: ref('claude-opus-5-5') }));
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.saving, env.count('put')], ['Max', false, 2]);
});

test('저장 전에 시작한 읽기가 늦게 와도 저장한 값을 되돌리지 않는다', async () => {
  const env = setup();
  await env.open();
  env.settings.load('t1', 'atlas', { quiet: true });
  env.settings.save('t1', 'atlas', { permission: 'Plan' });
  await env.call('put').ok(example('settings-put-unsupported').response);
  await env.call('get').ok(settingsOf());
  assert.deepEqual([env.setting.value.permission.value, env.setting.value.permission.applied, env.setting.loading], ['Plan', false, false]);
});

test('저장에 실패하면 앞의 값으로 돌아가고 이유를 알린다', async () => {
  const env = setup();
  await env.open(settingsOf({ reasoning: 'Low' }));
  const saved = env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  await env.call('put').fail('network', 'timeout');
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.saving], ['Low', false]);
  assert.match(settingErrorText(env.setting.error), /^설정을 저장하지 못했어요: 서버에 연결하지 못했어요/);
  assert.equal((await saved).ok, false);
  assert.deepEqual(env.toasts, []);
  // 뒤에서 새로 읽어도 실패 안내는 남고, 사용자가 다시 읽으면 사라진다.
  env.settings.load('t1', 'atlas', { quiet: true });
  await env.call('get').ok(settingsOf({ reasoning: 'Low' }));
  assert.equal(env.setting.error.step, 'save');
  await env.open();
  assert.equal(env.setting.error, null);
});

test('보이던 값이 없으면 뒤에서 읽다 실패해도 이유를 알린다', async () => {
  const env = setup();
  env.settings.load('t1', 'atlas');
  env.settings.load('t1', 'atlas', { quiet: true }); // 첫 답이 오기 전에 창을 열었다
  await env.call('get', 1).fail('server');
  await env.call('get', 0).ok(settingsOf());
  assert.deepEqual([env.setting.value, env.setting.loading, env.setting.error?.step], [null, false, 'load']);
  // 보이던 값이 있으면 그대로 두고 알리지 않는다.
  await env.open();
  env.settings.load('t1', 'atlas', { quiet: true });
  await env.call('get').fail('server');
  assert.deepEqual([env.setting.value.permission.value, env.setting.error], ['Ask', null]);
});

test('다시 고른 항목의 앞 실패는 알리지 않고, 다른 항목의 실패는 뒤의 성공이 지우지 않는다', async () => {
  const env = setup();
  await env.open();
  env.settings.save('t1', 'atlas', { reasoning: 'Low' });
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  await env.call('put').fail('server');
  await env.call('put').ok(settingsOf({ reasoning: 'Max' }));
  assert.deepEqual([env.setting.error, env.setting.value.reasoning.value], [null, 'Max']);

  env.settings.save('t1', 'atlas', { model: ref('claude-opus-5-5') });
  env.settings.save('t1', 'atlas', { reasoning: 'Low' });
  await env.call('put').fail('server');
  await env.call('put').ok(settingsOf({ reasoning: 'Low' }));
  assert.deepEqual([env.setting.error.step, env.setting.value.model.value, env.setting.value.reasoning.value], ['save', null, 'Low']);
});

test('다른 주제로 옮긴 뒤 실패한 저장은 짧은 안내로 알린다', async () => {
  const env = setup();
  await env.open();
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  env.settings.load('t2', 'atlas');
  await env.call('put').fail('server');
  assert.deepEqual(env.toasts, [['설정을 저장하지 못했어요: 서버에서 오류가 났어요. 잠시 뒤 다시 시도해 주세요.', 'error']]);
});

test('Bypass는 확인한 뒤에만 보내고 취소하면 요청이 없다', async () => {
  const env = setup();
  await env.open();
  env.answer = false;
  const cancelled = env.settings.save('t1', 'atlas', { permission: 'Bypass' });
  await settle(); // 요청 수를 먼저 본다. 잘못 보낸 요청의 답을 기다리면 시험이 끝나지 않는다.
  assert.deepEqual([env.count('put'), env.asked.length, env.asked[0].danger, env.setting.value.permission.value], [0, 1, true, 'Ask']);
  assert.deepEqual(await cancelled, { ok: false, error: null });
  env.answer = true;
  env.settings.save('t1', 'atlas', { permission: 'Bypass' });
  assert.equal(env.count('put'), 0);
  await settle();
  assert.deepEqual(env.bodies(), [{ permission: 'Bypass' }]);
  await env.call('put').ok(settingsOf({ permission: 'Bypass' }));
  env.settings.save('t1', 'atlas', { permission: 'Ask' });
  assert.deepEqual([env.count('put'), env.asked.length], [2, 2]);
});

test('확인하는 사이 로그아웃하면 보내지 않는다', async () => {
  const env = setup();
  await env.open();
  const saved = env.settings.save('t1', 'atlas', { permission: 'Bypass' });
  await env.forget();
  assert.equal(env.count('put'), 0);
  assert.deepEqual(await saved, { ok: false, error: null });
});

test('답하는 중에 바꾸면 다음 답부터 적용된다고 알리고, 그 답이 끝나면 지운다', async () => {
  const env = setup();
  await env.open();
  env.answering(true);
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  assert.equal(env.setting.notice, null);
  await env.call('put').ok(settingsOf({ reasoning: 'Max' }));
  assert.equal(env.setting.notice, '다음 답부터 적용돼요');
  await env.emit(completed());
  assert.equal(env.setting.notice, null);
});

test('답이 끝나면 사용량을 고치고, 다른 기기에서 바꾼 설정을 뒤에서 다시 읽는다', async () => {
  const env = setup();
  await env.open();
  env.settings.loadContext('t1', 'atlas');
  await env.call('context').ok(example('context-ok').response);
  env.settings.loadContext('t1', 'atlas');
  await env.emit(completed({ used: 90000, limit: 200000 }));
  await env.call('context').ok(example('context-ok').response); // 답이 끝나기 전에 읽기 시작한 값
  assert.deepEqual([env.context.value.used, env.context.value.percent, contextSummary(env.context.value).percent, env.context.loading], [90000, null, 45, false]);
  assert.equal(env.count('get'), 2);
  await env.call('get').ok(settingsOf({ permission: 'Bypass' }));
  assert.equal(env.setting.value.permission.value, 'Bypass');
  // 보고 있지 않은 주제의 답은 요청을 만들지 않는다.
  env.settings.load('t2', 'atlas');
  await env.emit(completed());
  assert.equal(env.count('get'), 3);
});

test('모델 목록과 직원 기본값은 따로 실패하고, 실패한 쪽은 앞의 것을 둔다', async () => {
  const env = setup();
  const list = example('models-ok').response;
  env.settings.loadModels('atlas');
  await env.call('config').ok(example('agent-config-get-ok').response);
  await env.call('models').ok(list);
  assert.deepEqual([env.models.items, env.models.current, env.models.config], [list.models, list.current, { model: list.current, reasoning: 'high' }]);
  env.settings.loadModels('atlas');
  await env.call('config').fail('server');
  await env.call('models').fail('server', 'hermes_unavailable');
  assert.deepEqual([env.models.items, env.models.config.reasoning, env.models.error.code, env.models.loading], [list.models, 'high', 'hermes_unavailable', false]);
});

test('만료는 로그인 창이 알리므로 읽기 오류로 남기지 않는다', async () => {
  const env = setup();
  env.settings.load('t1', 'atlas');
  await env.call('get').fail('unauthorized');
  assert.deepEqual([env.setting.error, env.setting.loading], [null, false]);
});

test('압축은 한 번만 보내고 사용량을 바꾼다. 압축 전에 읽던 값은 덮지 않는다', async () => {
  const env = setup();
  env.settings.loadContext('t1', 'atlas');
  const done = env.settings.compress('t1', 'atlas');
  assert.equal(env.context.compressing, true);
  await env.settings.compress('t1', 'atlas');
  assert.deepEqual([env.count('compress'), env.toasts.length], [1, 1]);
  const { response } = example('agent-compress-ok');
  await env.call('compress').ok(response);
  await env.call('context').ok(example('context-ok').response);
  const { compressed, ...value } = response;
  assert.equal(compressed, true);
  assert.deepEqual([env.context.value, env.context.compressing, env.context.loading], [value, false, false]);
  assert.deepEqual(await done, { ok: true, error: null, value: response });
});

test('답하는 중이면 압축을 보내지 않고 agent_busy를 알린다', async () => {
  const env = setup();
  env.answering(true);
  assert.equal((await env.settings.compress('t1', 'atlas')).error.code, 'agent_busy');
  assert.deepEqual([env.count('compress'), env.context.error.code, env.toasts], [0, 'agent_busy', [['답하는 중에는 압축할 수 없어요. 답이 끝난 뒤 다시 해 주세요.', 'error']]]);
  await env.emit(completed());
  assert.equal(env.context.error, null);
});

test('서버의 agent_busy는 열린 사용량 창에만 보이고, 압축할 것이 없으면 짧게 알린다', async () => {
  const env = setup();
  env.set({ sheet: { name: 'context', arg: { topicId: 't1', profile: 'atlas' } } });
  env.settings.compress('t1', 'atlas');
  await env.call('compress').fail('conflict', example('agent-compress-busy').response.error.code);
  assert.deepEqual([env.context.error, env.context.compressing, env.toasts], [{ kind: 'conflict', code: 'agent_busy' }, false, []]);
  env.settings.compress('t1', 'atlas');
  await env.call('compress').ok({ ...example('agent-compress-ok').response, compressed: false });
  assert.deepEqual([env.context.error, env.toasts], [null, [['압축할 대화가 아직 없어요.', 'info']]]);
});

test('시크릿 대화의 압축 거절은 다시 해 보라고 하지 않고 직원의 설정 때문일 수 있다고 알린다', async () => {
  const env = setup();
  const shown = async (topic, code = 'hermes_error') => {
    env.set({ topics: { ...env.store.get().topics, items: [{ id: 't1', ...topic }] } });
    env.settings.compress('t1', 'atlas');
    await env.call('compress').fail('server', code);
    return env.toasts.at(-1)[0];
  };
  assert.match(await shown({ secret: true }), /^압축하지 못했어요\. 이 직원의 설정으로는 시크릿 대화를/);
  assert.match(await shown({}), /^Hermes에서 오류가 났어요/);
  assert.doesNotMatch(await shown({ secret: true }, 'hermes_unavailable'), /시크릿/);
});

test('로그아웃한 뒤의 늦은 답은 다음 사용자의 상태에 들어가지 않는다', async () => {
  const env = setup();
  await env.open();
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  env.settings.save('t1', 'atlas', { reasoning: 'Low' });
  env.settings.loadModels('atlas');
  env.settings.compress('t1', 'atlas');
  await env.forget();
  await env.call('put').ok(settingsOf({ reasoning: 'Max' }));
  await env.call('models').ok(example('models-ok').response);
  await env.call('config').ok(example('agent-config-get-ok').response);
  await env.call('compress').ok(example('agent-compress-ok').response);
  const { settings, models, context } = env.store.get();
  assert.deepEqual([settings, models, context, env.count('put')], [{}, {}, {}, 1]);
  await env.open(settingsOf({ reasoning: 'High' }));
  assert.equal(env.setting.value.reasoning.value, 'High');
});

/** 두 세션의 모델 읽기가 끝날 수 있는 모든 차례. 로그아웃, 로그인, 새 요청의 답은 이 차례로만 온다. */
const orders = (steps) => (steps.length ? steps.flatMap((step) => orders(steps.filter((item) => item !== step)).map((rest) => [step, ...rest])) : [[]]);
const MODEL_ORDERS = orders(['old models', 'old config', 'logout', 'login', 'new models', 'new config']).filter((order) => {
  const at = (step) => order.indexOf(step);
  return at('logout') < at('login') && at('login') < Math.min(at('new models'), at('new config'));
});

test('모델 읽기의 두 답이 로그아웃과 어떤 차례로 끝나도 새 세션의 모델 상태가 바뀌지 않는다', async () => {
  const list = example('models-ok').response;
  const answers = {
    'old models': { models: claude('claude-opus-4-1'), current: ref('claude-opus-4-1') }, 'old config': { model: ref('claude-opus-4-1'), reasoning: 'low' },
    'new models': list, 'new config': { model: list.current, reasoning: 'high' },
  };
  const loaded = { items: list.models, current: list.current, loading: false, error: null, config: { model: list.current, reasoning: 'high' } };
  assert.equal(MODEL_ORDERS.length, 60);
  for (const failed of [[], ['old models'], ['old config'], ['old models', 'old config']]) {
    for (const order of MODEL_ORDERS) {
      // 견줄 쪽에는 옛 요청의 답이 끝내 오지 않는다.
      const [env, control] = [setup(), setup()];
      for (const { settings } of [env, control]) settings.loadModels('atlas');
      const seen = [];
      for (const step of order) {
        seen.push(step);
        const [age, name] = step.split(' ');
        for (const target of age === 'old' ? [env] : [env, control]) {
          if (step === 'logout') await target.forget();
          else if (step === 'login') target.settings.loadModels('atlas');
          else if (failed.includes(step)) await target.call(name, 0).fail('server', 'hermes_unavailable');
          else await target.call(name, age === 'old' ? 0 : 1).ok(answers[step]);
        }
        const where = `${seen.join(' → ')} (실패: ${failed.join(', ') || '없음'})`;
        if (seen.includes('logout')) assert.deepEqual(env.store.get().models, control.store.get().models, where);
      }
      assert.deepEqual(env.models, loaded, order.join(' → '));
    }
  }
});

test('응답을 잃은 저장이 서버에 되어 있으면 고른 값을 보이고 실패 안내를 거둔다', async () => {
  const env = setup();
  await env.open(settingsOf({ reasoning: 'Low' }));
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  await env.call('put').fail('network', 'timeout');
  assert.equal(env.setting.error.step, 'save');
  await env.call('get').ok(settingsOf({ reasoning: 'Max' }));
  await settle();
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.error, env.count('put')], ['Max', null, 1]);
});

test('응답을 잃은 저장이 되어 있지 않으면 실패 안내가 남는다', async () => {
  const env = setup();
  await env.open(settingsOf({ reasoning: 'Low' }));
  env.settings.save('t1', 'atlas', { reasoning: 'Max' });
  await env.call('put').fail('server');
  await env.call('get').ok(settingsOf({ reasoning: 'Low' }));
  await settle();
  assert.deepEqual([env.setting.value.reasoning.value, env.setting.error.step], ['Low', 'save']);
});

test('새 주제의 기본값 복원은 선택을 지우며 허용 변경은 기존 확인을 거친다', async () => {
  const env = setup();
  const draft = { text: '초안', to: [], secret: true };
  env.set({ drafts: { 'new:p1': draft } });
  const save = (change) => env.settings.saveStart('p1', 'atlas', change);
  const current = () => env.store.get().drafts['new:p1'];
  await save({ model: { provider: 'anthropic', id: 'claude-opus-5-6' } });
  await save({ reasoning: 'High' });
  await save({ model: null });
  assert.deepEqual(current().settings, { atlas: { reasoning: 'High' } });
  await save({ reasoning: null });
  assert.deepEqual(current(), draft);
  env.answer = false;
  await save({ permission: 'Bypass' });
  assert.equal(env.asked.length, 1);
  assert.deepEqual(current(), draft);
  assert.deepEqual(env.bodies(), []);
});
