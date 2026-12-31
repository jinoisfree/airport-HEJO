// 주제·직원마다의 모델·추론·허용과 컨텍스트 사용량. 목록과 이름의 규칙은 맥의 ModelCatalog.swift·ComposerPickers.swift·TerminalFormat.swift와 같다.
import { errorText } from './contract.js';
import { draftKey, isEditable } from './newtopic.js';

const DEFAULT_MARK = ' (기본)';
const NEXT_TURN = '다음 답부터 적용돼요';
const BUSY = Object.freeze({ kind: 'conflict', code: 'agent_busy' });
const BYPASS = Object.freeze({
  title: 'Bypass로 바꿀까요?', body: '이 주제에서 이 직원은 위험한 명령도 묻지 않고 실행해요.', action: '바꾸기', danger: true,
});

export const settingKey = (topicId, profile) => `${topicId}/${profile}`;

/** 이 직원이 이 주제에서 답을 쓰고 있는가. 압축은 세션(주제, 직원)마다 막힌다(계약 6절). */
export const isAnswering = ({ chat }, topicId, profile) =>
  chat.topicId === topicId && chat.items.some((item) => item.state === 'streaming' && item.author_profile === profile);

// ---- 모델 이름과 목록 ----

const FAMILIES = Object.freeze([
  { family: 'claude', title: 'Claude', owns: (slug) => slug === 'anthropic' || slug === 'claude' || slug.startsWith('claude-') },
  { family: 'codex', title: 'Codex', owns: (slug) => slug === 'openai-codex' || slug === 'codex' || slug.startsWith('codex-') },
]);

const familyOf = (slug) => FAMILIES.find((item) => item.owns(slug))?.family ?? null;
const capitalize = (word) => word.slice(0, 1).toUpperCase() + word.slice(1).toLowerCase();
const visibleId = (id) => (id.toLowerCase().endsWith('[1m]') ? id.slice(0, -4) : id);

function splitVariant(id) {
  const match = /\[[^[\]]*\]$/.exec(id);
  return match && match.index > 0 ? [id.slice(0, match.index), match[0]] : [id, null];
}

function splitDate(base) {
  const dashed = /-(\d{4})-(\d{2})-(\d{2})$/.exec(base);
  if (dashed) return [base.slice(0, dashed.index), dashed.slice(1).join('')];
  const plain = /[-_.](\d{8})$/.exec(base);
  return plain ? [base.slice(0, plain.index), plain[1]] : [base, null];
}

function baseName(id) {
  if (/^[A-Za-z]+$/.test(id)) return capitalize(id);
  let match = /^claude-([A-Za-z]+)-([0-9]{1,3}(?:-[0-9]{1,3})*)$/.exec(id);
  if (match) return `${capitalize(match[1])} ${match[2].replaceAll('-', '.')}`;
  match = /^claude-([0-9]{1,3}(?:-[0-9]{1,3})*)-([A-Za-z]+)$/.exec(id);
  if (match) return `${capitalize(match[2])} ${match[1].replaceAll('-', '.')}`;
  match = /^(gpt-[0-9]{1,3}(?:\.[0-9]{1,3})*[a-z]?|codex)((?:-[A-Za-z0-9.]+)*)$/.exec(id);
  if (!match) return null;
  const words = [match[1] === 'codex' ? 'Codex' : `GPT-${match[1].slice(4)}`];
  for (const token of match[2].split('-').filter(Boolean)) {
    if (/^[A-Za-z][A-Za-z0-9]*$/.test(token)) words.push(capitalize(token));
    else if (/^[0-9]+(?:\.[0-9]+)?[kKmM]$/.test(token)) words.push(token.toUpperCase());
    else if (/^[0-9]+(?:\.[0-9]+)*[A-Za-z0-9]*$/.test(token)) words.push(token);
    else return null;
  }
  return words.join(' ');
}

/** 'claude-opus-5-6' → 'Opus 5.6'. 규칙 밖의 ID는 그대로 보인다. */
export function modelName(id) {
  const visible = visibleId(id);
  const [base, variant] = splitVariant(visible);
  const name = baseName(splitDate(base)[0]);
  return name === null ? visible : name + (variant ? ` ${variant}` : '');
}

/** 날짜 꼬리와 문맥 한도. */
export function modelDetail({ id, context_window: limit }) {
  const [, date] = splitDate(splitVariant(id)[0]);
  const parts = date ? [`${date.slice(0, 4)}.${date.slice(4, 6)}.${date.slice(6)}`] : [];
  if (visibleId(id) === id && limit > 0 && limit !== 1_000_000) parts.push(tokenText(limit));
  return parts.join(' · ');
}

function versionOf(id) {
  const [base, variant] = splitVariant(visibleId(id));
  const [rest, date] = splitDate(base);
  const version = [];
  const shape = rest.replace(/\d+(?:[-.]\d+)*/g, (run) => {
    version.push(...run.split(/[-.]/).map(Number));
    return '\u0001';
  });
  return { family: `${date || version.length ? 'v' : 'n'}:${shape}${variant ?? ''}`, version, date };
}

function isNewer(a, b) {
  for (let i = 0; i < Math.max(a.version.length, b.version.length); i += 1) {
    const gap = (a.version[i] ?? 0) - (b.version[i] ?? 0);
    if (gap) return gap > 0;
  }
  if (a.date === null || b.date === null) return a.date === null && b.date !== null;
  return a.date > b.date;
}

/** 문맥만 다른 같은 모델([1m])은 하나만 보인다. 지금 고른 것, 없으면 일반형이 앞선다. */
function representatives(models, currentId) {
  const chosen = new Map();
  models.forEach((model, index) => {
    const base = visibleId(model.id);
    const known = models[chosen.get(base)];
    if (known && (known.id === currentId || (model.id !== base && model.id !== currentId))) return;
    chosen.set(base, index);
  });
  return [...chosen.values()].sort((a, b) => a - b).map((index) => models[index]);
}

/**
 * Hermes 목록에서 보일 모델. 구독 경로가 확인된 모델과 지금 모델과 같은 제공자의 모델만 남긴다(계약 6절 모델).
 * 구역(Claude, Codex)마다 제공자는 하나이고, 같은 계열에서 버전이 가장 큰 하나만 최신이다.
 * @returns {{family: string, title: string, latest: object[], previous: object[]}[]}
 */
export function modelSections(models, current) {
  const usable = models.filter((item) => item.subscription_route === true || item.provider === current?.provider);
  return FAMILIES.flatMap(({ family, title, owns }) => {
    const counts = new Map();
    for (const { provider } of usable) if (owns(provider)) counts.set(provider, (counts.get(provider) ?? 0) + 1);
    if (!counts.size) return [];
    const isMine = counts.has(current?.provider);
    const slug = isMine ? current.provider : [...counts].reduce((best, item) => (item[1] > best[1] ? item : best))[0];
    const newest = new Map();
    const entries = representatives(usable.filter((item) => item.provider === slug), isMine ? current.id : null).map((item) => {
      const version = versionOf(item.id);
      const best = newest.get(version.family);
      if (!best || isNewer(version, best)) newest.set(version.family, version);
      return { family, provider: slug, id: item.id, name: modelName(item.id), detail: modelDetail(item), version };
    });
    const isLatest = ({ version }) => newest.get(version.family) === version;
    return [{ family, title, latest: entries.filter(isLatest), previous: entries.filter((item) => !isLatest(item)) }];
  });
}

// ---- 지금 값 ----

function reasoningName(value) {
  const known = { none: '추론 끔', xhigh: 'Extra High' }[value.toLowerCase()];
  return known ?? value.slice(0, 1).toUpperCase() + value.slice(1);
}

/** 저장은 됐지만 Hermes가 지원하지 않는 값(계약 6절 설정). */
const unapplied = (setting) => (setting?.applied === false ? ' (미적용)' : '');

/** 칩과 선택 창이 함께 쓰는 지금 값. 이 주제에 고른 값, 직원 기본값, Hermes 목록의 현재 값 차례로 찾는다. */
export function currentChoice(settings, models) {
  const base = models?.config?.model ?? models?.current ?? null;
  const picked = settings?.model.value ?? null;
  const model = picked ?? base;
  const level = settings?.reasoning.value ?? null;
  const baseLevel = models?.config?.reasoning ? reasoningName(models.config.reasoning) : null;
  const modelBase = base ? modelName(base.id) : '';
  const levelTitle = level ?? (baseLevel ? baseLevel + DEFAULT_MARK : 'Hermes 기본');
  return {
    model, isModelPicked: picked !== null, modelBase,
    modelTitle: (model ? modelName(model.id) + (picked ? '' : DEFAULT_MARK) : '모델') + unapplied(settings?.model),
    reasoning: level, level: level ?? baseLevel, reasoningTitle: levelTitle + unapplied(settings?.reasoning),
    permission: settings?.permission.value ?? null,
    permissionTitle: settings ? settings.permission.value + unapplied(settings.permission) : '미확인',
    isApplied: settings?.model.applied !== false && settings?.reasoning.applied !== false,
  };
}

/** 입력창 아래 칩의 글자와 읽는 이름. 적용되지 않은 값이 있으면 추론 자리에 그것만 알린다. 어느 값인지는 이름과 창이 말한다. */
export const chipFace = ({ model, level, isApplied, modelTitle, reasoningTitle, permissionTitle }) => ({
  model: model ? modelName(model.id) : '모델',
  level: isApplied ? level ?? '추론 기본' : '미적용',
  name: `모델 ${modelTitle}, 추론 ${reasoningTitle}, 허용 ${permissionTitle}`,
});

const isSame = (a, b) => a !== null && b !== null && a.provider === b.provider && a.id === b.id;
const entriesOf = (sections) => sections.flatMap((section) => [...section.latest, ...section.previous]);

/** 모델 칩의 기호: 목록에 보이는 모델의 계열, 아니면 'cpu'. 목록을 읽기 전에는 제공자로 정한다. */
export function modelGlyph(models, current) {
  if (!current) return 'cpu';
  if (!models?.items.length) return familyOf(current.provider) ?? 'cpu';
  return entriesOf(modelSections(models.items, current)).find((item) => isSame(item, current))?.family ?? 'cpu';
}

/** 지금 모델이 이전 모델이면 그 구역은 펼친 채로 연다. */
export function openedFamily(models, current) {
  const sections = modelSections(models?.items ?? [], current);
  return sections.find((section) => section.previous.some((item) => isSame(item, current)))?.family ?? null;
}

// ---- 선택 창의 줄 ----
// {id, kind: 'section'|'text'|'toggle'|'option', title, …}. option의 change는 PUT 본문 그대로다.

export const RESET_TITLE = '직원 기본값으로';

/** @param {Set<string>} expanded 이전 모델을 펼친 구역 */
export function modelRows(models, choice, query, expanded) {
  const rows = [];
  const needle = query.trim().toLowerCase();
  const option = ({ provider, id, family, name, detail }) => ({
    id: `model:${provider}/${id}`, kind: 'option', group: 'model', value: `${provider}/${id}`, glyph: family, title: name, detail,
    isCurrent: isSame({ provider, id }, choice.model), change: { model: { provider, id } },
  });
  if (!models?.items.length && !models?.error && models?.loading !== false) {
    rows.push({ id: 'text', kind: 'text', title: '모델 목록을 읽는 중…' });
  } else if (models.items.length || !models.error) {
    const all = modelSections(models.items, choice.model);
    if (choice.model && !entriesOf(all).some((item) => isSame(item, choice.model))) {
      rows.push({ id: 'outside', kind: 'text', title: `현재: ${modelName(choice.model.id)}` });
    }
    const matches = (item) => !needle || item.name.toLowerCase().includes(needle) || item.id.toLowerCase().includes(needle);
    const found = all.map((section) => ({ ...section, latest: section.latest.filter(matches), previous: section.previous.filter(matches) }))
      .filter((section) => section.latest.length || section.previous.length);
    if (!found.length) {
      const title = all.length ? '맞는 모델이 없습니다' : '구독 로그인을 확인할 수 없어요.\n모델 선택 창을 다시 열면 목록을 갱신해요.';
      rows.push({ id: 'text', kind: 'text', title });
    }
    for (const { family, title, latest, previous } of found) {
      const isOpen = Boolean(needle) || expanded.has(family);
      rows.push({ id: `section:${family}`, kind: 'section', title }, ...latest.map(option));
      if (previous.length && !needle) rows.push({ id: `previous:${family}`, kind: 'toggle', family, title: `이전 모델 (${previous.length})`, isOpen });
      if (isOpen) rows.push(...previous.map(option));
    }
  }
  if (choice.isModelPicked && !needle) {
    rows.push({ id: 'model:default', kind: 'option', group: 'model', value: 'default', glyph: 'undo', title: RESET_TITLE, detail: choice.modelBase, isCurrent: false, change: { model: null } });
  }
  return rows;
}

/** 추론 막대의 단계. 왼쪽부터다. */
export const REASONING = Object.freeze([
  { value: 'Low', detail: '짧게 생각' }, { value: 'Medium', detail: '보통' }, { value: 'High', detail: '깊게 생각' }, { value: 'Max', detail: '최대한 깊게' },
]);

const PERMISSION = [
  ['Ask', '명령·파일 쓰기마다 허락 요청'], ['Accept edits', '파일 수정은 자동, 명령은 허락'],
  ['Plan', '계획만 세우고 실행 안 함'], ['Bypass', '허락 없이 모두 실행'],
];

const permissionGlyph = (mode) => ({ 'Accept edits': 'shield', Plan: 'shield', Bypass: 'shield-off' }[mode] ?? 'shield-check');

/** 읽기 전에는 지금 값을 모르므로 고를 수 없다. 고른 줄은 적용되지 않은 것도 이름에 보인다. */
export const permissionRows = (choice) => PERMISSION.map(([value, detail]) => ({
  id: `permission:${value}`, kind: 'option', group: 'permission', value, glyph: permissionGlyph(value), detail,
  title: value === choice.permission ? choice.permissionTitle : value,
  isCurrent: value === choice.permission, isDisabled: choice.permission === null, change: { permission: value },
}));

// ---- 컨텍스트 ----

/** 72000 → '72K'. */
function tokenText(value) {
  if (value === null || value === undefined) return '알 수 없음';
  const short = (number) => String(Math.round(number * 10) / 10);
  if (value >= 1_000_000) return `${short(value / 1_000_000)}M`;
  return value >= 1_000 ? `${short(value / 1_000)}K` : String(value);
}

export function contextSummary(context) {
  const { used = null, limit = null, percent = null, estimated = null } = context ?? {};
  let share = percent;
  if (share === null && used !== null && limit > 0) share = Math.round((used / limit) * 100);
  if (share !== null) share = Math.min(100, Math.max(0, share));
  return {
    percent: share,
    percentText: share === null ? '알 수 없음' : `${share}%`,
    usedText: used === null && limit === null ? '알 수 없음' : `${tokenText(used)} / ${tokenText(limit)} 토큰`,
    leftText: used !== null && used >= 0 && limit > 0 ? `${tokenText(Math.max(0, limit - used))} 토큰` : null,
    isEstimated: estimated === true,
  };
}

/** 입력창과 선택 창에 보이는 설정 오류. */
export const settingErrorText = (error) =>
  (error?.step === 'save' ? `설정을 저장하지 못했어요: ${errorText(error)}` : errorText(error));

// ---- 동작 ----

const EMPTY = Object.freeze({
  settings: { value: null, loading: false, saving: false, error: null, notice: null },
  // config는 직원 기본값 {model, reasoning}이다. 칩의 '(기본)'은 이것을 current보다 먼저 쓴다.
  models: { items: [], current: null, loading: false, error: null, config: null },
  context: { value: null, loading: false, compressing: false, error: null },
});

export function createSettings({ api, store, session, ui }) {
  let books = new Map();       // 설정 열쇠 → {topicId, profile, base, sending, queued, work, run, saves}
  let modelRuns = new Map();   // 직원 → 마지막 읽기 번호. 앞선 읽기의 늦은 답은 버린다
  let contextRuns = new Map(); // 설정 열쇠 → 마지막 읽기 번호
  let active = null;           // 입력창이 보이는 설정 열쇠

  const patch = (branch, key, values) => store.update((state) => ({
    ...state, [branch]: { ...state[branch], [key]: { ...(state[branch][key] ?? EMPTY[branch]), ...values } },
  }));
  const nextRun = (runs, key) => {
    const run = (runs.get(key) ?? 0) + 1;
    runs.set(key, run);
    return run;
  };
  /** 만료는 로그인 창이 알린다. */
  const readError = ({ error }) => (error && error.kind !== 'unauthorized' ? { ...error, step: 'load' } : null);

  function bookOf(topicId, profile) {
    const key = settingKey(topicId, profile);
    if (!books.has(key)) books.set(key, { key, topicId, profile, base: null, sending: null, queued: null, work: null, run: 0, saves: 0 });
    return books.get(key);
  }

  /** 서버의 값 위에 아직 저장하지 못한 선택을 얹은 것. */
  const shown = ({ base, sending, queued }) => base && Object.entries({ ...sending, ...queued })
    .reduce((value, [name, picked]) => ({ ...value, [name]: { value: picked, applied: true } }), base);

  /** `quiet`는 뒤에서 새로 읽는 것이다. 실패해도 보이던 값이 있으면 그대로 두고, 저장 실패 안내를 지우지 않는다. */
  async function load(topicId, profile, { quiet = false } = {}) {
    const book = bookOf(topicId, profile);
    const run = ++book.run;
    const { saves } = book;
    if (!quiet) active = book.key;
    patch('settings', book.key, { loading: true });
    const result = await session.request(() => api.agentSettings(topicId, profile));
    if (result.stale || run !== book.run) return;
    // 읽는 사이 저장이 끝났으면 저장의 응답이 더 새 값이다.
    if (result.ok && saves === book.saves) book.base = result.value;
    const { error } = store.get().settings[book.key];
    const isKept = quiet && (error?.step === 'save' || (!result.ok && book.base !== null));
    patch('settings', book.key, { loading: false, value: shown(book), error: isKept ? error : readError(result) });
  }

  /**
   * 고른 값을 바로 보이고 하나씩 차례로 저장한다. 저장 중에 또 고르면 항목마다 마지막 값만 이어서 보낸다.
   * @returns {Promise<{ok: boolean, error: object|null}>}
   */
  async function save(topicId, profile, change) {
    const { epoch } = store.get();
    const isBypass = change.permission === 'Bypass' && shown(bookOf(topicId, profile))?.permission.value !== 'Bypass';
    if (isBypass && !await ui.confirm(BYPASS)) return { ok: false, error: null };
    if (store.get().epoch !== epoch) return { ok: false, error: null };
    const book = bookOf(topicId, profile);
    book.queued = { ...book.queued, ...change };
    patch('settings', book.key, { value: shown(book), saving: true, error: null });
    book.work ??= drain(book);
    return book.work;
  }

  // 새 주제는 생성 요청에만 선택을 싣는다. 기본으로 되돌린 항목은 초안에서도 지운다.
  async function saveStart(projectId, profile, change) {
    const key = draftKey(projectId);
    const { epoch, drafts } = store.get();
    const draft = drafts[key];
    if (change.permission === 'Bypass' && draft?.settings?.[profile]?.permission !== 'Bypass' && !await ui.confirm(BYPASS)) return;
    const state = store.get();
    if (state.epoch !== epoch || state.drafts[key] !== draft || !isEditable(state, projectId)) return;
    const settings = { ...draft?.settings };
    const picked = { ...settings[profile], ...change };
    for (const name of Object.keys(picked)) if (picked[name] === null) delete picked[name];
    if (Object.keys(picked).length) settings[profile] = picked;
    else delete settings[profile];
    const next = { text: '', to: [], ...draft };
    if (Object.keys(settings).length) next.settings = settings;
    else delete next.settings;
    session.setDraft(key, next);
  }

  async function drain(book) {
    const { key, topicId, profile } = book;
    let failure = null;
    let sent = null;
    while (book.queued) {
      const sending = book.queued;
      sent = { ...sent, ...sending };
      Object.assign(book, { sending, queued: null });
      const result = await session.request(() => api.putAgentSettings(topicId, profile, sending));
      if (result.stale) return { ok: false, error: null };
      book.sending = null;
      if (result.ok) {
        book.base = result.value;
        book.saves += 1;
      } else if (Object.keys(sending).some((name) => !(name in (book.queued ?? {})))) {
        failure = { ...result.error, step: 'save' }; // 뒤에 다시 고른 항목만 실패했으면 알릴 것이 없다.
      }
      const isNextTurn = result.ok && isAnswering(store.get(), topicId, profile);
      patch('settings', key, { value: shown(book), saving: book.queued !== null, error: failure, ...(isNextTurn && { notice: NEXT_TURN }) });
    }
    book.work = null;
    if (['network', 'server'].includes(failure?.kind)) recheck(book, sent);
    if (failure && key !== active) ui.toast(settingErrorText(failure), { tone: 'error' });
    return { ok: failure === null, error: failure };
  }

  /** 응답을 잃은 저장은 되었을 수 있다. 옛 값을 보인 채 두지 않고 서버의 값을 읽어, 고른 대로면 실패 안내를 거둔다. */
  async function recheck({ key, topicId, profile }, sent) {
    const { epoch, settings: { [key]: { error } } } = store.get();
    await load(topicId, profile, { quiet: true });
    const now = store.get();
    const entry = now.settings[key];
    if (now.epoch !== epoch || !entry || entry.error !== error) return;
    const isSame = (name) => JSON.stringify(entry.value?.[name]?.value ?? null) === JSON.stringify(sent[name] ?? null);
    if (Object.keys(sent).every(isSame)) patch('settings', key, { error: null });
  }

  /** 모델 목록과 직원 기본값을 함께 읽는다. 실패한 쪽은 앞에 읽은 것을 둔다. */
  async function loadModels(profile) {
    const run = nextRun(modelRuns, profile);
    patch('models', profile, { loading: true });
    const [list, config] = await Promise.all([
      session.request(() => api.models(profile)), session.request(() => api.agentConfig(profile)),
    ]);
    // 로그아웃 전에 끝난 답은 stale이 아니므로 둘 다 본다.
    if (list.stale || config.stale || run !== modelRuns.get(profile)) return;
    patch('models', profile, {
      loading: false, error: readError(list),
      ...(list.ok && { items: list.value.models, current: list.value.current }),
      ...(config.ok && { config: { model: config.value.model ?? null, reasoning: config.value.reasoning || null } }),
    });
  }

  async function loadContext(topicId, profile) {
    const key = settingKey(topicId, profile);
    const run = nextRun(contextRuns, key);
    patch('context', key, { loading: true });
    const result = await session.request(() => api.context(topicId, profile));
    if (result.stale || run !== contextRuns.get(key)) return;
    patch('context', key, { loading: false, error: readError(result), ...(result.ok && { value: result.value }) });
  }

  /** 결과는 사용량 창이 보이고, 그 창이 닫혀 있으면 짧은 안내로 알린다. @returns {Promise<{ok: boolean, error: object|null, value: object|null}>} */
  async function compress(topicId, profile) {
    const key = settingKey(topicId, profile);
    const isOpen = () => {
      const { sheet } = store.get();
      return sheet?.name === 'context' && sheet.arg?.topicId === topicId && sheet.arg.profile === profile;
    };
    const fail = (error) => {
      patch('context', key, { compressing: false, error });
      if (!isOpen()) ui.toast(errorText(error), { tone: 'error' });
      return { ok: false, error, value: null };
    };
    if (store.get().context[key]?.compressing) {
      ui.toast('이미 대화를 압축하고 있어요. 끝난 뒤 다시 해 주세요.');
      return { ok: false, error: null, value: null };
    }
    if (isAnswering(store.get(), topicId, profile)) return fail(BUSY);
    patch('context', key, { compressing: true, error: null });
    const result = await session.request(() => api.compress(topicId, profile));
    if (result.stale) return { ok: false, error: null, value: null };
    if (!result.ok) {
      // 시크릿 대화의 압축은 직원의 설정 때문에 거절될 수 있다. 진짜 오류와 코드가 같아 둘 다에 맞는 글을 보인다.
      const isSecret = result.error.code === 'hermes_error' && session.topicOf(topicId)?.secret;
      return fail(isSecret ? { ...result.error, code: 'secret_compress' } : result.error);
    }
    const { compressed, ...value } = result.value;
    nextRun(contextRuns, key); // 압축 전에 읽기 시작한 값이 덮지 않게 한다.
    patch('context', key, { value, loading: false, compressing: false, error: null });
    if (!compressed) ui.toast('압축할 대화가 아직 없어요.');
    return { ok: true, error: null, value: result.value };
  }

  /** 설정만 알리는 이벤트는 계약에 없다. 답이 끝날 때 보이는 설정을 다시 읽어 다른 기기에서 바꾼 값을 반영한다. */
  session.onEvent(({ type, data }) => {
    const profile = data?.message?.author_profile;
    if (type !== 'message.completed' || !profile) return;
    const key = settingKey(data.topic_id, profile);
    const { settings, context } = store.get();
    if (settings[key]?.notice) patch('settings', key, { notice: null });
    if (context[key]) {
      const change = { error: null };
      if (data.context) {
        nextRun(contextRuns, key);
        change.loading = false;
        change.value = { ...context[key].value, topic_id: data.topic_id, profile, ...data.context, percent: null };
      }
      patch('context', key, change);
    }
    if (key === active) load(data.topic_id, profile, { quiet: true });
  });

  session.onForget(() => {
    books = new Map();
    modelRuns = new Map();
    contextRuns = new Map();
    active = null;
  });

  return { load, save, saveStart, loadModels, loadContext, compress };
}
