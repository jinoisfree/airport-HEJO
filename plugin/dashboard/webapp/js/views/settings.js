// 입력창 아래의 모델·추론 칩과 사용량 원, 그리고 각각이 여는 직원 설정 창과 사용량 창. 사용량 창의 모양과 문구는 맥의 ContextPopover와 같다.
import { draftKey, isEditable } from '../newtopic.js';
import { errorText } from '../contract.js';
import { h, icon } from '../dom.js';
import {
  REASONING, RESET_TITLE, chipFace, contextSummary, currentChoice, isAnswering, modelGlyph, modelRows, openedFamily, permissionRows,
  settingErrorText, settingKey,
} from '../settings.js';

const LAST_LEVEL = REASONING.length - 1;
const SETTLE_MS = 400; // 두 번 누름의 두 번째가 올 수 있는 동안
const GLYPH = {
  claude: () => icon('claude'), codex: () => icon('codex'), cpu: () => icon('cpu'), undo: () => icon('undo'),
  shield: () => icon('shield'), 'shield-check': () => icon('shield-check'), 'shield-off': () => icon('shield-off'),
};

/** 화면이 쓰는 가지만 꺼낸다. 이 값들의 참조가 그대로면 다시 그리지 않는다. */
const look = (state, { topicId, profile, projectId }) => {
  if (projectId) return {
    draft: true, picked: state.drafts[draftKey(projectId)]?.settings?.[profile],
    models: state.models[profile], locked: !isEditable(state, projectId),
  };
  const key = settingKey(topicId, profile);
  return { setting: state.settings[key], models: state.models[profile], context: state.context[key], answering: isAnswering(state, topicId, profile) };
};
const isUnchanged = (a, b) => a !== null && Object.keys(b).every((name) => a[name] === b[name]);
function choiceOf(view) {
  if (!view.draft) return currentChoice(view.setting?.value, view.models);
  const { model = null, reasoning = null, permission = 'Ask' } = view.picked ?? {};
  return currentChoice({ model: { value: model }, reasoning: { value: reasoning }, permission: { value: permission } }, view.models);
}

const saveChoice = (settings, { projectId, topicId, profile }, change) => projectId
  ? settings.saveStart(projectId, profile, change) : settings.save(topicId, profile, change);

/** 설정 실패를 먼저, 다음으로 한 번도 읽지 못한 모델 목록의 실패를 알린다. 컨텍스트만 실패하면 원이 비어 있을 뿐이다. */
function problemText({ setting, models }) {
  if (setting?.error) return settingErrorText(setting.error);
  return models?.error && !models.items.length ? errorText(models.error) : '';
}
const noticeText = ({ setting, answering }) => (answering && setting?.notice) || '';

/** 오류와 안내 줄. 글이 있을 때만 자리를 차지한다. */
function createLines(onRetry) {
  const problem = h('span');
  const retry = h('button', { class: 'setting-retry press tap', type: 'button', on: { click: onRetry } }, '다시 읽기');
  const error = h('p', { class: 'setting-error', testid: 'setting-error' }, problem, retry);
  const notice = h('p', { class: 'setting-notice', testid: 'setting-notice' });
  const node = h('div', { class: 'setting-lines', 'aria-live': 'polite' });
  const show = (line, isShown) => {
    if (isShown && !line.isConnected) node.append(line);
    else if (!isShown) line.remove();
  };
  return {
    node,
    update({ error: text = '', notice: note = '', canRetry = true }) {
      problem.textContent = text;
      notice.textContent = note;
      retry.hidden = !canRetry;
      show(error, text !== '');
      show(notice, note !== '');
    },
  };
}

// ---- 칩 ----

/** 모델의 그림과 이름. 그림은 바뀔 때만 `host`의 맨 앞에 새로 넣는다. */
function createFace(host, label) {
  let glyph = null;
  return (nextGlyph, title) => {
    if (glyph !== nextGlyph) {
      if (glyph !== null) host.firstChild.remove();
      host.prepend(GLYPH[nextGlyph]());
      glyph = nextGlyph;
    }
    label.textContent = title;
  };
}

/**
 * 직원 설정 창을 여는 칩과 사용량 원을 root에 그린다.
 * read()는 현재 직원과 주제 id 또는 새 주제 초안의 프로젝트 id를 준다. 미리보기는 저장된 값만 그린다.
 * @returns {{destroy: () => void}}
 */
export function mountSettingChips(root, { store, ui, settings }, read, { draft = false, preview = false } = {}) {
  let target = null;
  let seen = null;
  let wasLive = false;
  let isCut = false;

  const open = (name) => () => ui.open(name, target);
  const label = h('span', { class: 'setting-label' });
  const level = h('span', { class: 'setting-level' });
  const permission = draft && h('span', { class: 'setting-permission', hidden: true });
  const chip = h('button', { class: 'chip press tap setting-chip', type: 'button', testid: 'setting-model', 'aria-haspopup': 'dialog', on: { click: open('agent') } }, label, level, permission, icon('chevron-down'));
  const ring = h('span', { class: 'setting-ring' });
  const context = h('button', { class: 'chip press tap setting-context', type: 'button', testid: 'setting-context', 'aria-haspopup': 'dialog', on: { click: open('context') } }, ring);
  const drawModel = createFace(chip, label);
  const lines = createLines(() => target && readAll());

  function readAll({ quiet = false } = {}) {
    const { topicId, profile } = target;
    if (draft) return settings.loadModels(profile);
    settings.load(topicId, profile, { quiet });
    settings.loadModels(profile);
    settings.loadContext(topicId, profile);
  }

  function follow() {
    const next = read();
    if (next?.topicId === target?.topicId && next?.projectId === target?.projectId && next?.profile === target?.profile) return;
    target = next;
    seen = null;
    if (!target || preview) return;
    const { topicId, profile } = target;
    if (!draft) {
      settings.load(topicId, profile);
      settings.loadContext(topicId, profile);
    }
    // 같은 직원의 목록은 주제가 바뀌어도 같고, 선택 창을 열 때마다 새로 읽는다.
    if (!store.get().models[profile]?.items.length) settings.loadModels(profile);
  }

  /** 끊긴 동안 다른 기기에서 바꾼 값을 다시 읽는다. */
  function catchUp({ stream }) {
    if (stream !== 'live') {
      isCut = wasLive;
      return;
    }
    if (isCut && target) readAll({ quiet: true });
    wasLive = true;
    isCut = false;
  }

  function render() {
    follow();
    catchUp(store.get());
    const view = target ? look(store.get(), target) : { locked: true };
    if (isUnchanged(seen, view)) return;
    seen = view;
    const choice = choiceOf(view);
    const face = chipFace(choice);
    if (draft) {
      if (!choice.model) face.model = '직원 기본';
      else if (!choice.isModelPicked && (choice.reasoning || !choice.level)) face.model += ' (기본)';
      if (choice.model && choice.level && !choice.reasoning) face.level += ' (기본)';
    }
    drawModel(modelGlyph(view.models, choice.model), `${face.model} · `);
    level.textContent = face.level;
    chip.setAttribute('aria-label', face.name);
    if (draft) {
      const value = choice.permission;
      permission.hidden = !value || value === 'Ask';
      permission.textContent = permission.hidden ? '' : value;
      permission.dataset.permission = value || '';
      chip.disabled = Boolean(view.locked);
      return;
    }
    const { percent, percentText } = contextSummary(view.context?.value);
    ring.style.setProperty('--used', String(percent ?? 0));
    ring.classList.toggle('is-empty', !percent);
    context.setAttribute('aria-label', `컨텍스트 ${percentText}`);
    for (const button of [chip, context]) button.disabled = target === null;
    lines.update({ error: problemText(view), notice: noticeText(view) });
  }

  const bar = h('div', { class: 'setting-bar' }, chip, !draft && context);
  root.classList.add('setting-root');
  root.replaceChildren(lines.node, bar);
  render();
  if (preview) return;
  const off = store.subscribe(render);
  return {
    destroy() {
      off();
      root.classList.remove('setting-root');
      root.replaceChildren();
    },
  };
}

// ---- 선택 창 ----

function createOption(first, onPick) {
  let row = first;
  const title = h('span', { class: 'setting-name' });
  const detail = h('span', { class: 'setting-detail' });
  const node = h('button', {
    class: 'setting-row press-row', type: 'button', data: { value: row.value },
    testid: row.group === 'model' ? 'model-option' : 'permission-option',
    on: { click: () => onPick(row) },
  }, GLYPH[row.glyph](), title, detail, h('span', { class: 'setting-check' }, icon('check')));
  return {
    node,
    update(next) {
      row = next;
      title.textContent = row.title;
      detail.textContent = row.detail;
      node.disabled = Boolean(row.isDisabled);
      node.setAttribute('aria-pressed', String(row.isCurrent));
      node.setAttribute('aria-label', row.detail ? `${row.title}, ${row.detail}` : row.title);
    },
  };
}

function createToggle({ family }, onToggle) {
  const title = h('span');
  const node = h('button', { class: 'setting-toggle press-row', type: 'button', on: { click: () => onToggle(family) } }, icon('chevron-right'), title);
  return {
    node,
    update(row) {
      title.textContent = row.title;
      node.setAttribute('aria-expanded', String(row.isOpen));
    },
  };
}

function createText({ kind }) {
  const node = h(kind === 'section' ? 'h3' : 'p', { class: kind === 'section' ? 'setting-section' : 'setting-text' });
  return { node, update(row) { node.textContent = row.title; } };
}

/** 같은 id의 줄은 노드를 다시 쓴다. 누르는 중에 새 목록이 와도 누름과 초점이 끊기지 않는다. */
function createRows({ onPick, onToggle }) {
  const node = h('div', { class: 'setting-rows' });
  const lines = new Map();
  const create = (row) => {
    if (row.kind === 'option') return createOption(row, onPick);
    return row.kind === 'toggle' ? createToggle(row, onToggle) : createText(row);
  };
  return {
    node,
    update(rows) {
      const ids = new Set(rows.map((row) => row.id));
      for (const [id, line] of lines) {
        if (ids.has(id)) continue;
        line.node.remove();
        lines.delete(id);
      }
      rows.forEach((row, index) => {
        if (!lines.has(row.id)) lines.set(row.id, create(row));
        const line = lines.get(row.id);
        line.update(row);
        if (node.children[index] !== line.node) node.insertBefore(line.node, node.children[index] ?? null);
      });
    },
  };
}

/** `build`는 `draw(view, state)`를 돌려준다. 쓰는 가지가 바뀔 때만 부른다. */
const windowOf = (title, kind, build) => ({
  title, kind,
  mount(body, arg, deps) {
    if ((!arg?.topicId && !arg?.projectId) || !arg.profile) {
      body.append(h('p', { class: 'setting-text' }, '받을 직원이 없어요 · @직원으로 지정하세요'));
      return null;
    }
    const { store } = deps;
    const draw = build(body, arg, deps);
    let seen = null;
    const render = () => {
      const state = store.get();
      const view = { ...look(state, arg), session: sessionText(state, arg) };
      if (isUnchanged(seen, view)) return;
      seen = view;
      draw(view);
    };
    render();
    return store.subscribe(render);
  },
});

const topicOf = ({ topics }, { topicId }) => topics.items.find((item) => item.id === topicId);

function agentName(state, arg) {
  const project = state.projects.find((item) => item.id === (arg.projectId ?? topicOf(state, arg)?.project_id));
  return project?.members.find((item) => item.profile === arg.profile)?.display_name || arg.profile;
}

/** 어느 세션의 사용량인지: 편명 · 직원 이름 */
const sessionText = (state, arg) => [topicOf(state, arg)?.flight_code, agentName(state, arg)].filter(Boolean).join(' · ');

/** 설정 창 안의 모델 목록. 만들 때마다 목록을 새로 읽는다. `leave`는 설정으로 돌아간다. */
function buildModels(body, arg, { settings }, leave) {
  const { profile } = arg;
  const expanded = new Set();
  let items = null;
  let view = null;
  const search = h('input', {
    class: 'setting-search', type: 'search', placeholder: '모델 검색…', 'aria-label': '모델 검색', autocomplete: 'off', autocapitalize: 'off',
    spellcheck: 'false', enterkeyhint: 'search', on: { input: () => draw(view) },
  });
  const lines = createLines(() => settings.loadModels(profile));
  const rows = createRows({
    onPick({ change }) {
      leave();
      saveChoice(settings, arg, change);
    },
    onToggle(family) {
      if (!expanded.delete(family)) expanded.add(family);
      draw(view);
    },
  });
  function draw(next) {
    view = next;
    const { models } = view;
    const choice = choiceOf(view);
    if (models?.items !== items) {
      items = models?.items;
      const family = openedFamily(models, choice.model);
      if (family) expanded.add(family);
    }
    const hasList = Boolean(items?.length);
    const failure = hasList ? '모델 목록을 새로 읽지 못했어요 · 앞 목록을 보여 줘요' : `모델 목록을 읽지 못했어요: ${errorText(models?.error)}`;
    lines.update({ error: models?.error ? failure : '' });
    rows.update(modelRows(models, choice, search.value, expanded));
  }
  body.append(h('div', { class: 'setting-top' }, search, lines.node), rows.node);
  settings.loadModels(profile);
  return draw;
}

/**
 * 추론 막대. 손가락과 마우스는 바깥 상자가 직접 받고, 안의 range는 키보드와 화면 읽기만 쓴다. 누름을 range에 맡기면
 * 고른 값이 없을 때 이미 서 있는 단계를 고를 수 없고, 세로로 밀어 창을 스크롤해도 저장된다.
 * `now`는 저장소의 지금 값이다. 화면은 다음 프레임에 그려지므로 그려 둔 값과 견주면 두 번 저장된다.
 */
function createSlider(now, save) {
  let held = null; // 누르고 있는 손가락. 떼기 전에는 서버에서 온 값이 막대를 움직이지 않는다.
  let isRead = false; // 허용 정도의 줄과 같이, 지금 값을 읽기 전에는 고를 수 없다.
  const text = h('span', { class: 'agent-value' });
  const dots = REASONING.map(() => h('i'));
  const range = h('input', {
    class: 'agent-range', type: 'range', min: '0', max: String(LAST_LEVEL), 'aria-label': '추론', testid: 'agent-reasoning',
    on: { keydown, change: () => pick(Number(range.value)) },
  });
  const bar = h('div', { class: 'agent-bar', on: { pointerdown: hold, pointermove: move, pointerup: release, pointercancel: release } },
    h('span', { class: 'agent-fill' }), h('span', { class: 'agent-dots' }, dots), h('span', { class: 'agent-knob' }), range);
  const reset = h('button', {
    class: 'agent-reset press tap', type: 'button', testid: 'agent-reasoning-reset',
    on: { click() { save({ reasoning: null }); range.focus({ preventScroll: true }); } },
  }, RESET_TITLE);
  const node = h('div', { class: 'agent-group agent-level' },
    h('div', { class: 'agent-line' }, icon('brain'), h('span', { class: 'agent-name' }, '추론'), text), bar,
    h('div', { class: 'agent-line agent-ends' }, h('span', {}, REASONING[0].value), reset, h('span', {}, REASONING[LAST_LEVEL].value)));

  const clamp = (index) => Math.max(0, Math.min(LAST_LEVEL, index));
  const indexOf = (value) => REASONING.findIndex((level) => level.value === value); // 네 단계 밖이면 -1

  /** 손잡이의 가운데가 다니는 길은 막대의 양 끝에서 반지름만큼 안쪽이다. */
  function levelAt({ clientX }) {
    const { left, width, height } = bar.getBoundingClientRect();
    return clamp(Math.round((clientX - left - height / 2) / (width - height) * LAST_LEVEL));
  }

  function pick(index) {
    const { value } = REASONING[index];
    if (now().reasoning !== value) save({ reasoning: value });
  }

  function show(index, title, isPicked) {
    const at = Math.max(0, index);
    bar.dataset.state = index < 0 ? 'none' : isPicked ? 'picked' : 'base';
    bar.style.setProperty('--at', String(at / LAST_LEVEL));
    dots.forEach((dot, order) => dot.classList.toggle('is-on', order <= index));
    text.textContent = isPicked ? `${title} · ${REASONING[index].detail}` : title;
    range.value = String(at);
    range.setAttribute('aria-valuetext', text.textContent);
  }

  function update(choice) {
    isRead = choice.permission !== null;
    range.disabled = !isRead;
    reset.hidden = choice.reasoning === null;
    if (!isRead) show(-1, '미확인', false);
    else if (held === null) show(indexOf(choice.level), choice.reasoningTitle, choice.reasoning !== null);
  }

  function hold(event) {
    if (!isRead || held !== null || event.button) return;
    held = event.pointerId;
    bar.setPointerCapture(held);
    move(event);
  }

  function move(event) {
    if (event.pointerId !== held) return;
    const index = levelAt(event);
    show(index, REASONING[index].value, true);
  }

  /** 스크롤로 넘어가면 브라우저가 누름을 취소한다. 그때는 저장하지 않는다. */
  function release(event) {
    if (event.pointerId !== held) return;
    held = null;
    if (event.type === 'pointerup') pick(levelAt(event));
    update(now());
  }

  function keydown(event) {
    const from = indexOf(now().level);
    const to = { ArrowLeft: from - 1, ArrowDown: from - 1, ArrowRight: from + 1, ArrowUp: from + 1, Home: 0, End: LAST_LEVEL }[event.key];
    if (to === undefined) return;
    event.preventDefault();
    pick(clamp(to));
  }

  return { node, update };
}

/** 모델, 추론, 허용 정도를 고르는 창. 모델 목록은 같은 창에서 설정과 자리를 바꾸고, `arg.page`가 'models'면 목록부터 연다. */
function buildAgent(body, arg, deps) {
  const { topicId, profile } = arg;
  const { store, settings } = deps;
  const title = body.parentElement.querySelector('.sheet-title');
  const name = title.textContent;
  let list = null;
  let drawModels = null;
  let settling = 0;

  const save = (change) => saveChoice(settings, arg, change);
  const label = h('span');
  const model = h('span', { class: 'agent-value' }, label);
  const drawModel = createFace(model, label);
  const modelRow = h('button', { class: 'agent-model press-row', type: 'button', testid: 'agent-model', on: { click: openModels } },
    h('span', { class: 'agent-name' }, '모델'), model, icon('chevron-right'));
  const slider = createSlider(() => choiceOf(look(store.get(), arg)), save);
  const permissions = createRows({ onPick: ({ change }) => save(change) });
  const lines = createLines(() => {
    if (topicId) settings.load(topicId, profile);
    settings.loadModels(profile);
  });
  const reset = arg.projectId && h('button', { class: 'btn', type: 'button',
    on: { click: () => save({ model: null, reasoning: null, permission: null }) } }, '직원 기본값으로 되돌리기');
  const page = h('div', { class: 'agent-page' },
    h('div', { class: 'agent-group' }, modelRow), slider.node,
    h('div', {}, h('h3', { class: 'agent-heading' }, '허용 정도'), h('div', { class: 'agent-group' }, permissions.node)),
    h('p', { class: 'agent-note' }, '이 대화에서 이 직원에게만 적용돼요.'), reset, lines.node);
  const back = h('button', { class: 'agent-back press tap', type: 'button', testid: 'agent-back', 'aria-label': '뒤로', hidden: true, on: { click: closeModels } }, icon('chevron-right'));
  title.before(back);
  body.append(page);

  /** 초점은 검색칸이 아니라 `뒤로`에 준다. 검색칸에 주면 키보드가 열린다. */
  function turn(isList) {
    page.hidden = isList;
    back.hidden = !isList;
    title.textContent = isList ? '모델' : name;
    body.scrollTop = 0;
    (isList ? back : modelRow).focus({ preventScroll: true });
  }

  function showModels() {
    list = h('div', { class: 'agent-list' });
    drawModels = buildModels(list, arg, deps, closeModels);
    drawModels(look(store.get(), arg));
    body.append(list);
    turn(true);
  }

  /** 목록이 짧아도 창이 줄지 않게 지금 높이에서 시작한다. 최소 높이로 잡으면 키보드가 열릴 때 줄지 못해 아래 모델이 가린다. */
  function openModels() {
    body.style.setProperty('flex-basis', `${body.offsetHeight}px`);
    showModels();
  }

  /** 모델을 빠르게 두 번 누르면 두 번째 누름이 그 자리에 나온 막대나 허용 줄에 닿는다. 그동안은 누름을 받지 않는다. */
  function closeModels() {
    list.remove();
    drawModels = null;
    body.style.removeProperty('flex-basis');
    page.classList.add('is-settling');
    clearTimeout(settling);
    settling = setTimeout(() => page.classList.remove('is-settling'), SETTLE_MS);
    turn(false);
  }

  if (topicId) settings.load(topicId, profile, { quiet: true });
  if (arg.page === 'models') showModels();
  else settings.loadModels(profile);

  return (view) => {
    const choice = choiceOf(view);
    if (reset) reset.hidden = !view.picked;
    drawModels?.(view);
    drawModel(modelGlyph(view.models, choice.model), choice.modelTitle);
    slider.update(choice);
    permissions.update(permissionRows(choice));
    const error = problemText(view);
    lines.update({ error, notice: error ? '' : noticeText(view) });
  };
}

function buildContext(body, { topicId, profile }, { settings }) {
  const fill = h('span', { class: 'setting-fill' });
  const meter = h('div', { class: 'setting-meter', role: 'progressbar', 'aria-label': '컨텍스트', 'aria-valuemin': '0', 'aria-valuemax': '100' }, fill);
  const line = (title) => {
    const value = h('dd');
    return { value, node: h('div', {}, h('dt', {}, title), value) };
  };
  const used = line('사용');
  const left = line('남음');
  const share = line('비율');
  const session = line('이 주제 세션');
  const estimated = h('p', { class: 'setting-text' }, '추정값이에요');
  const label = h('span');
  const spinner = h('span', { class: 'setting-spinner', 'aria-hidden': 'true' });
  const button = h('button', { class: 'btn press setting-compress', type: 'button', testid: 'context-compress', on: { click: () => settings.compress(topicId, profile) } }, spinner, label);
  const lines = createLines(() => settings.loadContext(topicId, profile));
  body.append(
    h('div', { class: 'setting-usage', testid: 'context-usage' }, meter, h('dl', {}, used.node, left.node, share.node, session.node), estimated),
    button, lines.node);
  settings.loadContext(topicId, profile);

  return ({ context, answering, session: name }) => {
    const summary = contextSummary(context?.value);
    const isCompressing = Boolean(context?.compressing);
    fill.style.setProperty('transform', `scaleX(${(summary.percent ?? 0) / 100})`);
    meter.setAttribute('aria-valuetext', summary.percentText);
    if (summary.percent === null) meter.removeAttribute('aria-valuenow');
    else meter.setAttribute('aria-valuenow', String(summary.percent));
    used.value.textContent = summary.usedText;
    left.node.hidden = summary.leftText === null;
    left.value.textContent = summary.leftText ?? '';
    share.value.textContent = summary.percentText;
    session.value.textContent = name;
    estimated.hidden = !summary.isEstimated;
    spinner.hidden = !isCompressing;
    label.textContent = isCompressing ? '압축하는 중…' : '대화 압축';
    button.disabled = isCompressing || answering;
    const error = answering ? { kind: 'conflict', code: 'agent_busy' } : context?.error;
    lines.update({ error: errorText(error), canRetry: error?.step === 'load' });
  };
}

export const sheets = {
  agent: windowOf((arg, { store }) => `${agentName(store.get(), arg)} 설정`, 'sheet', buildAgent),
  context: windowOf('컨텍스트', 'popover', buildContext),
};
