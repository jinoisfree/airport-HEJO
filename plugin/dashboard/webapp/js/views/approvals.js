// 지금 주제에서 답을 기다리는 허락·질문 카드. 답을 보내는 규칙과 결과는 session이 가진다.
import { CHOICE_LABEL, PAYMENT_PATTERN_KEY } from '../contract.js';
import { h } from '../dom.js';

// 카드가 나타나거나 자리가 바뀐 직후의 누름은 다른 것을 누르려던 것일 수 있어 잠시 받지 않는다.
const ARM_MS = 400;

// 보이지 않거나 글자 순서를 바꾸거나 보통 빈칸처럼 보이는 글자. 줄바꿈과 탭은 그대로 둔다.
const HIDDEN = /(?![\n\t ])[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Z}\p{Default_Ignorable_Code_Point}\u2800]/gu;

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

const byCreated = (a, b) => {
  if (a.created_at !== b.created_at) return a.created_at < b.created_at ? -1 : 1;
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
};

function visibleItems({ topicId, pending }) {
  if (!topicId) return [];
  return pending.filter((item) => item.topic_id === topicId || item.origin?.topic_id === topicId).sort(byCreated);
}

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

function approvalBody(item, send) {
  const choices = item.choices || [];
  const button = (choice, look) => choices.includes(choice) && h('button', {
    class: `btn ${look}`, type: 'button', testid: `approval-${choice}`, on: { click: () => send({ choice }) },
  }, CHOICE_LABEL[choice]);

  // 맥 앱과 같은 판정: 금고 도구의 요청도 여기서는 거절만 할 수 있다.
  if (item.pattern_key === PAYMENT_PATTERN_KEY || item.tool_name === 'browser_vault') {
    const deny = button('deny', 'btn-danger');
    return {
      nodes: [h('p', { class: 'approval-title', testid: 'payment-guide' }, '결제 허락은 맥 앱에서 해 주세요'),
        deny && h('div', { class: 'approval-actions' }, deny)],
      update() {},
    };
  }

  const command = item.command || '';
  const lines = command.split('\n').length;
  const always = button('allow_always_topic', 'approval-quiet');
  const main = [button('deny', 'btn-danger'), button('allow_once', 'btn-primary')].filter(Boolean);
  return {
    nodes: [
      h('p', { class: 'approval-title' }, item.description || '명령을 실행해도 될까요?'),
      command && h('pre', { class: 'approval-command', tabindex: '0', role: 'group', 'aria-label': '실행할 명령' }, commandParts(command)),
      // 아이폰은 스크롤 막대를 숨기므로, 아래에 더 있을 수 있음을 글로 알린다.
      (lines > 1 || command.length > 120)
        && h('p', { class: 'dim-text' }, `명령 ${lines}줄 · ${command.length}자. 칸 안을 밀면 전체가 보여요.`),
      main.length > 0 && h('div', { class: 'approval-actions' }, main),
      always && h('div', { class: 'approval-apart' }, always),
      !main.length && !always && h('p', { class: 'dim-text' }, '여기서 답할 수 없는 요청이에요. 맥 앱에서 확인해 주세요.'),
    ],
    update({ away }) {
      // 다른 주제의 요청이면 '이 주제'가 지금 보는 주제로 읽힌다.
      if (always) setText(always, away ? `${item.flight_code}에서 계속 허락` : CHOICE_LABEL.allow_always_topic);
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
    class: 'btn approval-choice', type: 'button', testid: 'question-choice', 'aria-pressed': 'false', data: { qid: entry.qid },
    on: { click: () => {
      if (!entry.multi_select) picked = [index];
      else picked = picked.includes(index) ? picked.filter((one) => one !== index) : [...picked, index];
      changed();
    } },
  }, choice));
  const hint = h('p', { class: 'dim-text', role: 'status', hidden: true });

  function changed() {
    buttons.forEach((button, index) => button.setAttribute('aria-pressed', String(picked.includes(index) && !replaced())));
    setText(hint, replaced() ? '직접 쓴 답을 보내요. 고른 답을 보내려면 글을 지워 주세요.' : '');
    onChange();
  }

  return {
    qid: entry.qid,
    input,
    node: h('div', { class: 'approval-question', role: 'group', 'aria-label': entry.question },
      h('p', { class: 'approval-title' }, entry.question),
      entry.multi_select && choices.length > 0 && h('p', { class: 'dim-text' }, '여러 개를 고를 수 있어요.'),
      buttons.length > 0 && h('div', { class: 'approval-choices' }, buttons),
      input, hint),
    answer() {
      const text = written();
      const values = replaced() ? [text] : [...picked.map((index) => choices[index]), text];
      return values.filter(Boolean).join(', ') || null;
    },
  };
}

function questionBody(item, send, refresh) {
  const fields = (item.questions || []).map((entry) => questionField(entry, refresh));
  const answers = (read) => ({ answers: Object.fromEntries(fields.map((field) => [field.qid, read(field)])) });
  const submit = h('button', {
    class: 'btn btn-primary', type: 'button', testid: 'question-submit', on: { click: () => send(answers((field) => field.answer())) },
  }, '답 보내기');
  const skip = h('button', {
    class: 'btn approval-quiet', type: 'button', testid: 'question-skip', on: { click: () => send(answers(() => null)) },
  }, '건너뛰기');
  return {
    nodes: [fields.map((field) => field.node), h('div', { class: 'approval-actions' }, submit), h('div', { class: 'approval-apart' }, skip)],
    update({ locked, sending }) {
      submit.disabled = locked || !fields.some((field) => field.answer() !== null);
      for (const field of fields) field.input.readOnly = sending;
    },
  };
}

function createCard(item, { send, refresh }) {
  const question = item.kind === 'question';
  const body = question ? questionBody(item, send, refresh) : approvalBody(item, send);
  const origin = h('p', { class: 'approval-origin' });
  const label = h('p', { class: 'approval-label' });
  const sending = h('p', { class: 'dim-text', role: 'status', hidden: true });
  const notice = h('p', { class: 'error-text', role: 'status', hidden: true });
  const node = h('section', {
    class: 'approval-card', role: 'group', testid: question ? 'question-card' : 'approval-card', data: { pendingId: item.id },
  }, origin, label, body.nodes, sending, notice);
  const buttons = [...node.querySelectorAll('button')];
  return {
    node,
    key: contentKey(item),
    update(view) {
      const kind = question ? '질문' : '허락 요청';
      node.setAttribute('aria-label', `${view.name}의 ${kind}`);
      setText(origin, view.away ? `${view.name} · ${item.flight_code}에서 요청` : '');
      setText(label, view.away ? kind : `${kind} · ${view.name}`);
      setText(sending, view.sending ? '보내는 중…' : '');
      setText(notice, view.notice || '');
      for (const button of buttons) button.disabled = view.locked;
      body.update(view);
    },
  };
}

export function mountApprovals(root, { store, session }) {
  const summary = h('p', { role: 'status' });
  const noticeList = h('div', { class: 'approval-notices' });
  const cardList = h('div', { class: 'approval-list' });
  root.setAttribute('role', 'region');
  root.setAttribute('aria-label', '허락과 질문');
  root.replaceChildren(summary, noticeList, cardList);

  // 다른 주제를 보는 동안에도 카드를 버리지 않아야 쓰던 답이 남는다. 이 메모리 밖에는 두지 않는다.
  const cards = new Map();
  const inFlight = new Set();
  let epoch = store.get().epoch;
  let topicId = null;
  let layout = null;
  let mounted = true;
  let armed = false;
  let timer = null;
  let seen = [];

  function arm() {
    armed = false;
    clearTimeout(timer);
    timer = setTimeout(() => { armed = true; render(); }, ARM_MS);
  }

  function send(id, body) {
    const state = store.get();
    const item = visibleItems(state).find((one) => one.id === id);
    // 알림은 한 프레임 늦을 수 있다. 화면에 보이던 요청과 지금 요청이 같을 때만 보낸다.
    const same = item && state.epoch === epoch && cards.get(id)?.key === contentKey(item);
    if (!armed || !same || inFlight.has(id) || state.responding[id]) return render();
    inFlight.add(id);
    const done = () => { inFlight.delete(id); render(); };
    Promise.resolve(session.respond(id, body)).then(done, done);
    render();
  }

  function cardFor(item) {
    const known = cards.get(item.id);
    if (known?.key === contentKey(item)) return known;
    known?.node.remove();
    const card = createCard(item, { send: (body) => send(item.id, body), refresh: () => render() });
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

  function renderNotices(state, shown) {
    const entries = Object.entries(state.notices).filter(([id, text]) => text && !shown.has(id));
    const key = JSON.stringify(entries);
    if (noticeList.dataset.key === key) return;
    noticeList.dataset.key = key;
    noticeList.replaceChildren(...entries.map(([id, text]) => h('div', { class: 'approval-notice', testid: 'pending-notice', role: 'status' },
      h('p', {}, text),
      h('button', { class: 'btn approval-quiet', type: 'button', on: { click: () => session.dismissNotice(id) } }, '닫기'))));
  }

  function render() {
    if (!mounted) return; // 떼어 낸 뒤에 끝난 응답
    const state = store.get();
    if (state.epoch !== epoch) {
      epoch = state.epoch;
      cards.clear();
      inFlight.clear();
    }
    const alive = new Set(state.pending.map((item) => item.id));
    for (const id of cards.keys()) if (!alive.has(id)) cards.delete(id);

    const items = visibleItems(state);
    const shown = items.map(cardFor);
    placeCards(shown.map((card) => card.node));
    if (state.topicId !== topicId) {
      topicId = state.topicId;
      root.scrollTop = 0;
    }
    const covered = state.phase !== 'ready' || state.expired || state.listOpen;
    const nextLayout = JSON.stringify([topicId, epoch, covered, items.map((item, index) => [item.id, shown[index].key])]);
    if (nextLayout !== layout) {
      layout = nextLayout;
      if (items.length) arm();
    }

    items.forEach((item, index) => {
      const sending = Boolean(state.responding[item.id]) || inFlight.has(item.id);
      shown[index].update({
        name: staffName(state.projects, item), away: item.topic_id !== topicId,
        sending, locked: sending || !armed, notice: state.notices[item.id],
      });
    });
    renderNotices(state, new Set(items.map((item) => item.id)));
    const count = items.length ? `답을 기다리는 요청 ${items.length}건` : '';
    if (summary.textContent !== count) summary.textContent = count;
    summary.className = items.length > 1 ? 'approval-summary' : 'sr-only';
  }

  function onState(state) {
    // 답이 조각으로 들어오는 동안에는 카드와 상관없는 알림이 잦다.
    const next = [state.epoch, state.phase, state.expired, state.listOpen, state.topicId, state.pending, state.projects, state.responding, state.notices];
    if (next.every((value, index) => value === seen[index])) return;
    seen = next;
    render();
  }

  onState(store.get());
  const unsubscribe = store.subscribe(onState);
  return () => {
    unsubscribe();
    clearTimeout(timer);
    mounted = false;
    cards.clear();
    root.replaceChildren();
  };
}
