// 지금 주제에서 답을 기다리는 허락·질문 카드(맥 PendingCard). 답을 보내는 규칙과 결과는 session이 가진다.
import { PAYMENT_PATTERN_KEY } from '../contract.js';
import { h, icon } from '../dom.js';
import { isAnswerableIn } from '../store.js';

// 카드가 나타나거나 자리가 바뀐 직후의 누름은 다른 것을 누르려던 것일 수 있어 잠시 받지 않는다.
const ARM_MS = 400;
const LEAVE_MS = 120;
const REVEAL_MARGIN = 8;

// 보이지 않거나 글자 순서를 바꾸거나 보통 빈칸처럼 보이는 글자. 줄바꿈과 탭은 그대로 둔다.
const HIDDEN = /(?![\n\t ])[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Z}\p{Default_Ignorable_Code_Point}\u2800]/gu;

const CHOICE_LOOK = Object.freeze({ allow_once: 'approval-primary', allow_always_topic: '', deny: 'approval-danger' });

function escapeChar(char) {
  const hex = char.codePointAt(0).toString(16).toUpperCase();
  return hex.length > 4 ? `\\u{${hex}}` : `\\u${hex.padStart(4, '0')}`;
}

/** 명령 원문을 글자 조각으로. 숨은 글자는 표기로 바꾸고, 원래 있던 같은 글자와 구별되게 따로 감싼다. */
function commandParts(command) {
  const parts = [];
  let from = 0;
  for (const match of command.matchAll(HIDDEN)) {
    parts.push(command.slice(from, match.index), h('span', { class: 'approval-escape' }, escapeChar(match[0])));
    from = match.index + match[0].length;
  }
  parts.push(command.slice(from));
  return parts;
}

const contentKey = (item) => JSON.stringify(
  [item.kind, item.description, item.command, item.tool_name, item.pattern_key, item.choices, item.questions]);
const showsSame = (card, item) => card.item === item || card.key === contentKey(item);

const byCreated = (a, b) => {
  if (a.created_at !== b.created_at) return a.created_at < b.created_at ? -1 : 1;
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
};

function visibleItems({ topicId, pending }) {
  if (!topicId) return [];
  return pending.filter((item) => isAnswerableIn(item, topicId)).sort(byCreated);
}

const isCovered = (state) => state.phase !== 'ready' || state.expired || Boolean(state.sheet || state.confirm || state.artifact);

function staffName(projects, item) {
  const own = projects.filter((project) => project.id === item.project_id);
  for (const project of [...own, ...projects]) {
    const member = (project.members || []).find((one) => one.profile === item.profile);
    if (member?.display_name) return member.display_name;
  }
  return item.profile;
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
  node.hidden = !text;
}

/** 답할 수 없는 이유가 있을 때만 흐리게 한다. 잠깐의 누름 방지까지 흐리면 카드가 바뀔 때마다 깜빡인다. */
function setButton(button, off, armed) {
  button.disabled = off || !armed;
  button.classList.toggle('approval-off', off);
}

/** 맥처럼 한 줄에 다 들어가지 않으면 모두 세로로 쌓는다. */
function stackRows(node) {
  const rows = [...node.querySelectorAll('.approval-row')];
  for (const row of rows) row.classList.remove('approval-stack');
  const wide = rows.filter((row) => row.scrollWidth > row.clientWidth);
  for (const row of wide) row.classList.add('approval-stack');
}

function approvalBody(item, send) {
  // 맥 앱과 같은 판정: 금고 도구의 요청도 여기서는 거절만 할 수 있다.
  const denyOnly = item.pattern_key === PAYMENT_PATTERN_KEY || item.tool_name === 'browser_vault';
  const choices = (item.choices || []).filter((choice) => (denyOnly ? choice === 'deny' : Object.hasOwn(CHOICE_LOOK, choice)));
  const buttons = choices.map((choice) => h('button', {
    class: `approval-btn press tap ${CHOICE_LOOK[choice]}`, type: 'button', testid: `approval-${choice}`, on: { click: () => send({ choice }) },
  }));
  const row = buttons.length > 0 && h('div', { class: 'approval-row' }, buttons);
  const command = item.command || '';
  const lines = command.split('\n').length;
  const titles = (away) => ({
    allow_once: '한 번 허락',
    // 다른 주제의 요청이면 '이 주제'가 지금 보는 주제로 읽힌다.
    allow_always_topic: away ? `${item.flight_code}에서 항상` : '이 주제에서 항상',
    deny: '거절',
  });
  return {
    hint: buttons.length > 0 && !denyOnly ? '아래 작업을 여기서 허락하거나 거절할 수 있어요.' : '',
    nodes: denyOnly ? [
      h('p', { class: 'approval-title', testid: 'payment-guide' }, '결제 허락은 맥 앱에서 해 주세요'),
      row && h('p', { class: 'approval-note' }, '여기서는 거절만 할 수 있어요.'),
      row,
    ] : [
      h('p', { class: 'approval-title' }, item.description || '명령을 실행해도 될까요?'),
      command && h('pre', { class: 'approval-command', tabindex: '0', role: 'group', 'aria-label': '실행할 명령' }, commandParts(command)),
      // 아이폰은 스크롤 막대를 숨기므로, 아래에 더 있을 수 있음을 글로 알린다.
      (lines > 1 || command.length > 120)
        && h('p', { class: 'approval-note' }, `명령 ${lines}줄 · ${command.length}자. 칸 안을 밀면 전체가 보여요.`),
      row || h('p', { class: 'approval-note' }, '여기서 답할 수 없는 요청이에요. 맥 앱에서 확인해 주세요.'),
    ],
    update({ away, sending, armed }) {
      const title = titles(away);
      buttons.forEach((button, index) => {
        setText(button, title[choices[index]]);
        setButton(button, sending, armed);
      });
    },
  };
}

function questionField(entry, onChange) {
  const choices = entry.choices || [];
  let picked = []; // 고른 순서의 choices 번호. 맥 앱처럼 누른 순서대로 잇는다.
  const input = h('textarea', {
    class: 'approval-input', testid: 'question-answer', rows: '1', data: { qid: entry.qid }, autocomplete: 'off',
    'aria-label': `직접 입력: ${entry.question}`, placeholder: choices.length ? '직접 입력' : '답', on: { input: () => changed() },
  });
  const written = () => (input.value.trim() ? input.value : '');
  const replaced = () => !entry.multi_select && picked.length > 0 && written() !== '';
  const buttons = choices.map((choice, index) => h('button', {
    class: 'approval-btn approval-choice press tap', type: 'button', testid: 'question-choice', 'aria-pressed': 'false', data: { qid: entry.qid },
    on: { click: () => {
      if (!entry.multi_select) picked = [index];
      else picked = picked.includes(index) ? picked.filter((one) => one !== index) : [...picked, index];
      changed();
    } },
  }, choice));
  const hint = h('p', { class: 'approval-note', role: 'status', hidden: true });

  function changed() {
    buttons.forEach((button, index) => button.setAttribute('aria-pressed', String(picked.includes(index) && !replaced())));
    setText(hint, replaced() ? '직접 쓴 답을 보내요. 고른 답을 보내려면 글을 지워 주세요.' : '');
    onChange();
  }

  return {
    qid: entry.qid,
    node: h('div', { class: 'approval-question', role: 'group', 'aria-label': entry.question },
      h('p', { class: 'approval-title' }, entry.question),
      entry.multi_select && choices.length > 0 && h('p', { class: 'approval-note' }, '여러 개를 고를 수 있어요.'),
      buttons.length > 0 && h('div', { class: 'approval-row' }, buttons),
      input, hint),
    answer() {
      const text = written();
      const values = replaced() ? [text] : [...picked.map((index) => choices[index]), text];
      return values.filter(Boolean).join(', ') || null;
    },
    update({ sending, armed }) {
      input.readOnly = sending;
      for (const button of buttons) setButton(button, sending, armed);
    },
  };
}

function questionBody(item, send, refresh) {
  const fields = (item.questions || []).map((entry) => questionField(entry, refresh));
  const answers = (read) => ({ answers: Object.fromEntries(fields.map((field) => [field.qid, read(field)])) });
  const submit = h('button', {
    class: 'approval-btn approval-primary press tap', type: 'button', testid: 'question-submit',
    on: { click: () => send(answers((field) => field.answer())) },
  }, '답하기');
  const skip = h('button', {
    class: 'approval-btn approval-skip press tap', type: 'button', testid: 'question-skip', on: { click: () => send(answers(() => null)) },
  }, '건너뛰기');
  return {
    hint: '작업에 필요한 질문에 여기서 답할 수 있어요.',
    nodes: [fields.map((field) => field.node), h('div', { class: 'approval-foot' }, submit, skip)],
    update(view) {
      for (const field of fields) field.update(view);
      setButton(submit, view.sending || !fields.some((field) => field.answer() !== null), view.armed);
      setButton(skip, view.sending, view.armed);
    },
  };
}

function createCard(item, { send, refresh, visit }) {
  const question = item.kind === 'question';
  const body = question ? questionBody(item, send, refresh) : approvalBody(item, send);
  const from = h('p', {});
  const visitButton = h('button', {
    class: 'approval-visit press tap', type: 'button', testid: 'approval-origin', data: { topicId: item.topic_id }, on: { click: () => visit(item.topic_id) },
  }, '그 대화 보기');
  const origin = h('div', { class: 'approval-from', hidden: true }, from, visitButton);
  const hint = h('p', { class: 'approval-hint', hidden: true });
  const label = h('p', { class: 'approval-label' });
  // 이름 줄 안에 두어 보내는 동안 카드 높이가 바뀌지 않는다. 바뀌면 위의 대화가 함께 움직인다.
  const progress = h('p', { class: 'approval-note', role: 'status' });
  const notice = h('p', { class: 'approval-error', role: 'status', hidden: true });
  const node = h('section', {
    class: 'approval-card', role: 'group', tabindex: '-1', testid: question ? 'question-card' : 'approval-card', data: { pendingId: item.id },
  }, origin, hint, h('div', { class: 'approval-head' }, label, progress), body.nodes, notice);
  return {
    node,
    item,
    key: contentKey(item),
    update(view) {
      node.setAttribute('aria-label', `${view.name}의 ${question ? '질문' : '허락 요청'}`);
      node.setAttribute('aria-busy', String(view.sending));
      origin.hidden = !view.away;
      setText(from, `${view.name} · ${item.flight_code}에서 요청`);
      setButton(visitButton, false, view.armed);
      setText(hint, view.away ? body.hint : '');
      setText(label, question ? `PAGING · ${view.name}의 질문` : `CLEARANCE REQUEST · ${view.name}`);
      setText(progress, view.sending ? '보내는 중…' : '');
      setText(notice, view.notice || '');
      body.update(view);
    },
  };
}

export function mountApprovals(root, { store, session, window }) {
  const summary = h('p', { role: 'status' });
  const noticeList = h('div', { class: 'approval-notices' });
  const cardList = h('div', { class: 'approval-list' });
  const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  root.setAttribute('role', 'region');
  root.setAttribute('aria-label', '허락과 질문');
  root.replaceChildren(summary, noticeList, cardList);

  // 다른 주제를 보는 동안에도 카드를 버리지 않아야 쓰던 답이 남는다. 이 메모리 밖에는 두지 않는다.
  const cards = new Map();
  const inFlight = new Set();
  let epoch = store.get().epoch;
  let topicId = null;
  let shown = [];
  let layout = [];
  let width = 0;
  let mounted = true;
  let armed = false;
  let armTimer = null;
  let leaveTimer = null;
  let seen = [];

  /** 가려진 동안에는 풀지 않는다. 덮은 창을 닫은 누름이 카드까지 이어지지 않게 다시 보인 때부터 센다. */
  function arm(covered) {
    armed = false;
    clearTimeout(armTimer);
    if (!covered) armTimer = setTimeout(() => { armed = true; render(); }, ARM_MS);
  }

  function send(id, body) {
    const state = store.get();
    const item = visibleItems(state).find((one) => one.id === id);
    const card = cards.get(id);
    // 알림은 한 프레임 늦을 수 있다. 화면에 보이던 요청과 지금 요청이 같을 때만 보낸다.
    const same = item && card && state.epoch === epoch && showsSame(card, item);
    if (!armed || !same || inFlight.has(id) || state.responding[id]) return render();
    inFlight.add(id);
    const done = () => { inFlight.delete(id); render(); };
    Promise.resolve(session.respond(id, body)).then(done, done);
    render();
  }

  function cardFor(item) {
    const known = cards.get(item.id);
    if (known && showsSame(known, item)) {
      known.item = item;
      return known;
    }
    known?.node.remove();
    const card = createCard(item, {
      send: (body) => send(item.id, body), refresh: () => render(), visit: (id) => session.selectTopic(id),
    });
    cards.set(item.id, card);
    return card;
  }

  function placeCards(nodes) {
    for (const node of [...cardList.children]) if (!nodes.includes(node)) node.remove();
    // 이미 있는 카드는 옮기지 않는다. 옮기면 입력 중이던 한글 조합과 초점이 끊긴다.
    let cursor = cardList.firstChild;
    for (const node of nodes) {
      if (node === cursor) cursor = cursor.nextSibling;
      else cardList.insertBefore(node, cursor);
    }
  }

  /** 답한 카드는 제자리에서 흐려진다. 자리, 개수, 알림 줄은 끝난 뒤 한 번에 바꾸어 위의 대화가 한 번만 움직인다. */
  function fadeOut(nodes) {
    for (const node of nodes) {
      node.inert = true;
      node.classList.add('approval-leaving');
      for (const named of [node, ...node.querySelectorAll('[data-testid]')]) named.removeAttribute('data-testid');
    }
    leaveTimer = setTimeout(() => {
      leaveTimer = null;
      for (const node of nodes) node.remove();
      render();
    }, LEAVE_MS);
  }

  function renderNotices(state, ids) {
    const entries = Object.entries(state.notices).filter(([id, text]) => text && !ids.has(id));
    const key = JSON.stringify(entries);
    if (noticeList.dataset.key === key) return;
    noticeList.dataset.key = key;
    noticeList.replaceChildren(...entries.map(([id, text]) => h('div', { class: 'approval-notice', testid: 'pending-notice', role: 'status' },
      h('p', { class: 'approval-error' }, text),
      h('button', { class: 'approval-dismiss press tap', type: 'button', 'aria-label': '알림 닫기', on: { click: () => session.dismissNotice(id) } }, icon('close')))));
  }

  /** '확인 필요'에서 온 주제의 첫 카드로 옮긴다. 카드가 하나도 없는 주제의 표시는 보안 입력 목록까지 본 secure.js가 지운다. */
  function reveal() {
    if (!shown.length) return;
    const [{ node }] = shown;
    const scroller = root.parentElement;
    scroller.scrollTop += node.getBoundingClientRect().top - scroller.getBoundingClientRect().top - REVEAL_MARGIN;
    node.focus({ preventScroll: true });
    session.clearFocus(topicId);
  }

  function render() {
    if (!mounted) return; // 떼어 낸 뒤에 끝난 응답
    const state = store.get();
    const switched = state.epoch !== epoch || state.topicId !== topicId;
    if (leaveTimer !== null) {
      if (!switched) return;
      clearTimeout(leaveTimer);
      leaveTimer = null;
    }
    if (state.epoch !== epoch) {
      epoch = state.epoch;
      cards.clear();
      inFlight.clear();
    }
    const alive = new Set(state.pending.map((item) => item.id));
    for (const id of cards.keys()) if (!alive.has(id)) cards.delete(id);

    const items = visibleItems(state);
    const next = items.map(cardFor);
    const nodes = next.map((card) => card.node);
    const gone = [...cardList.children].filter((node) => !nodes.includes(node));
    if (gone.length && !switched && !reducedMotion.matches) return fadeOut(gone);

    shown = next;
    placeCards(nodes);
    if (switched) {
      topicId = state.topicId;
      root.parentElement.scrollTop = 0;
    }
    const covered = isCovered(state);
    const nextLayout = [topicId, epoch, covered, ...shown];
    const moved = nextLayout.length !== layout.length || nextLayout.some((value, index) => value !== layout[index]);
    layout = nextLayout;
    if (moved) arm(covered || !shown.length);

    items.forEach((item, index) => {
      shown[index].update({
        name: staffName(state.projects, item), away: item.topic_id !== topicId,
        sending: Boolean(state.responding[item.id]) || inFlight.has(item.id), armed, notice: state.notices[item.id],
      });
    });
    renderNotices(state, new Set(items.map((item) => item.id)));
    const count = items.length ? `답을 기다리는 요청 ${items.length}건` : '';
    if (summary.textContent !== count) summary.textContent = count;
    summary.className = items.length > 1 ? 'approval-summary' : 'sr-only';
    if (moved && shown.length) fitRows();
    if (topicId !== null && state.focusPending === topicId && !covered) reveal();
  }

  function fitRows() {
    width = root.clientWidth;
    for (const card of shown) stackRows(card.node);
  }

  function onResize() {
    if (shown.length && root.clientWidth !== width) fitRows();
  }

  function onState(state) {
    // 답이 조각으로 들어오는 동안에는 카드와 상관없는 알림이 잦다.
    const next = [state.epoch, isCovered(state), state.topicId, state.pending, state.pendingInfo, state.projects, state.responding, state.notices, state.focusPending];
    if (next.every((value, index) => value === seen[index])) return;
    seen = next;
    render();
  }

  onState(store.get());
  const unsubscribe = store.subscribe(onState);
  window.addEventListener('resize', onResize);
  return () => {
    unsubscribe();
    window.removeEventListener('resize', onResize);
    clearTimeout(armTimer);
    clearTimeout(leaveTimer);
    mounted = false;
    cards.clear();
    root.replaceChildren();
  };
}
