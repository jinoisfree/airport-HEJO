// 입력창 아래의 모델·추론·허용 칩과 사용량 원, 그리고 각각의 선택 창. 모양과 문구는 맥의 SharedComposer·ComposerPickers·ContextPopover와 같다.
import { errorText } from '../contract.js';
import { h, icon } from '../dom.js';
import {
  contextSummary, currentChoice, isAnswering, modelGlyph, modelRows, openedFamily, permissionGlyph, permissionRows, reasoningRows,
  settingErrorText, settingKey,
} from '../settings.js';

const GLYPH = {
  claude: () => icon('claude'), codex: () => icon('codex'), cpu: () => icon('cpu'), brain: () => icon('brain'), undo: () => icon('undo'),
  shield: () => icon('shield'), 'shield-check': () => icon('shield-check'), 'shield-off': () => icon('shield-off'),
};

/** 화면이 쓰는 가지만 꺼낸다. 이 값들의 참조가 그대로면 다시 그리지 않는다. */
const look = (state, { topicId, profile }) => {
  const key = settingKey(topicId, profile);
  return { setting: state.settings[key], models: state.models[profile], context: state.context[key], answering: isAnswering(state, topicId, profile) };
};
const isUnchanged = (a, b) => a !== null && Object.keys(b).every((name) => a[name] === b[name]);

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

function createChip(button) {
  const label = h('span', { class: 'setting-label' });
  let glyph = null;
  button.append(label, icon('chevron-down'));
  return (nextGlyph, title, name) => {
    if (glyph !== nextGlyph) {
      if (glyph !== null) button.firstChild.remove();
      button.prepend(GLYPH[nextGlyph]());
      glyph = nextGlyph;
    }
    label.textContent = title;
    button.setAttribute('aria-label', name);
  };
}

/** `read() → {topicId, profile}|null`은 입력창이 지금 가리키는 주제와 직원이다. */
export function mountSettingChips(root, { store, ui, settings }, read) {
  let target = null;
  let seen = null;
  let wasLive = false;
  let isCut = false;

  const open = (name) => () => ui.open(name, target);
  const model = h('button', { class: 'chip press tap setting-chip setting-model', type: 'button', testid: 'setting-model', 'aria-haspopup': 'dialog', on: { click: open('model') } });
  const reasoning = h('button', { class: 'chip press tap setting-chip setting-wide', type: 'button', testid: 'setting-reasoning', 'aria-haspopup': 'dialog', on: { click: open('reasoning') } });
  const permission = h('button', { class: 'chip press tap setting-chip setting-wide', type: 'button', testid: 'setting-permission', 'aria-haspopup': 'dialog', on: { click: open('permission') } });
  const options = h('button', { class: 'chip press tap setting-options', type: 'button', testid: 'setting-options', 'aria-haspopup': 'dialog', on: { click: open('options') } }, icon('sliders'));
  const ring = h('span', { class: 'setting-ring' });
  const context = h('button', { class: 'chip press tap setting-context', type: 'button', testid: 'setting-context', 'aria-haspopup': 'dialog', on: { click: open('context') } }, ring);
  const buttons = [model, reasoning, permission, options, context];
  const drawModel = createChip(model);
  const drawReasoning = createChip(reasoning);
  const drawPermission = createChip(permission);
  const lines = createLines(() => target && readAll());

  function readAll({ quiet = false } = {}) {
    const { topicId, profile } = target;
    settings.load(topicId, profile, { quiet });
    settings.loadModels(profile);
    settings.loadContext(topicId, profile);
  }

  function follow() {
    const next = read();
    if (next?.topicId === target?.topicId && next?.profile === target?.profile) return;
    target = next && { topicId: next.topicId, profile: next.profile };
    seen = null;
    if (!target) return;
    const { topicId, profile } = target;
    settings.load(topicId, profile);
    settings.loadContext(topicId, profile);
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
    const view = target ? look(store.get(), target) : {};
    if (isUnchanged(seen, view)) return;
    seen = view;
    const choice = currentChoice(view.setting?.value, view.models);
    drawModel(modelGlyph(view.models, choice.model), choice.modelTitle, `AI 모델 ${choice.modelTitle}`);
    drawReasoning('brain', choice.reasoningTitle, `추론 능력 ${choice.reasoningTitle}`);
    drawPermission(permissionGlyph(choice.permission), choice.permissionTitle, `허용 정도 ${choice.permissionTitle}`);
    options.setAttribute('aria-label', `추론 ${choice.reasoningTitle} · 권한 ${choice.permissionTitle}`);
    const { percent, percentText } = contextSummary(view.context?.value);
    ring.style.setProperty('--used', String(percent ?? 0));
    ring.classList.toggle('is-empty', !percent);
    context.setAttribute('aria-label', `컨텍스트 ${percentText}`);
    for (const button of buttons) button.disabled = target === null;
    if (choice.permission === null) permission.disabled = true;
    lines.update({ error: problemText(view), notice: noticeText(view) });
  }

  const bar = h('div', { class: 'setting-bar' }, model, reasoning, permission, options, context);
  root.classList.add('setting-root');
  root.replaceChildren(lines.node, bar);
  render();
  const off = store.subscribe(render);
  return () => {
    off();
    root.classList.remove('setting-root');
    root.replaceChildren();
  };
}

// ---- 선택 창 ----

function createOption(first, onPick) {
  let row = first;
  const title = h('span', { class: 'setting-name' });
  const detail = h('span', { class: 'setting-detail' });
  const node = h('button', {
    class: 'setting-row press-row', type: 'button', data: { value: row.value },
    testid: row.group === 'model' ? 'model-option' : row.group === 'reasoning' ? 'reasoning-option' : 'permission-option',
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
const windowOf = (title, build) => ({
  title, kind: 'popover',
  mount(body, arg, deps) {
    if (!arg?.topicId || !arg.profile) {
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

/** 어느 세션의 사용량인지: 편명 · 직원 이름 */
function sessionText({ topics, projects }, { topicId, profile }) {
  const topic = topics.items.find((item) => item.id === topicId);
  const member = projects.find((item) => item.id === topic?.project_id)?.members.find((item) => item.profile === profile);
  return [topic?.flight_code, member?.display_name || profile].filter(Boolean).join(' · ');
}

const choiceOf = (view) => currentChoice(view.setting?.value, view.models);

function buildModels(body, { topicId, profile }, { ui, settings }) {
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
      ui.close();
      settings.save(topicId, profile, change);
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
  settings.load(topicId, profile, { quiet: true });
  settings.loadModels(profile);
  return draw;
}

/** 추론·허용 창. 하나만 고르는 창은 고르면 닫히고, 함께 고르는 창은 열어 둔다. */
const buildChoices = (rowsOf, { staysOpen = false } = {}) => (body, { topicId, profile }, { ui, settings }) => {
  const lines = createLines(() => {
    settings.load(topicId, profile);
    settings.loadModels(profile);
  });
  const rows = createRows({
    onPick({ change }) {
      if (!staysOpen) ui.close();
      settings.save(topicId, profile, change);
    },
  });
  body.append(rows.node, lines.node);
  settings.load(topicId, profile, { quiet: true });
  return (view) => {
    rows.update(rowsOf(choiceOf(view)));
    lines.update({ error: problemText(view), notice: noticeText(view) });
  };
};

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

/** 고를 줄에 없는 값(직원 기본값, 아직 읽지 못함)은 모델 창처럼 맨 위에 글로 보인다. */
const currentText = (value, title) => (value === null ? [{ id: 'outside', kind: 'text', title: `현재: ${title}` }] : []);

export const sheets = {
  model: windowOf('AI 모델', buildModels),
  reasoning: windowOf('추론 능력', buildChoices((choice) => [...currentText(choice.reasoning, choice.reasoningTitle), ...reasoningRows(choice)])),
  permission: windowOf('허용 정도', buildChoices((choice) => [...currentText(choice.permission, choice.permissionTitle), ...permissionRows(choice)])),
  options: windowOf('추론 · 권한', buildChoices((choice) => [
    { id: 'section:reasoning', kind: 'section', title: `추론 능력 · ${choice.reasoningTitle}` }, ...reasoningRows(choice),
    { id: 'section:permission', kind: 'section', title: `허용 정도 · ${choice.permissionTitle}` }, ...permissionRows(choice),
  ], { staysOpen: true })),
  context: windowOf('컨텍스트', buildContext),
};
