// 입력창 위의 보안 입력 카드. 모양과 문구는 맥 SecureInputCard와 같고, 보내는 규칙과 결과는 secure.js가 가진다.
// 입력값은 입력칸에만, 고른 그림 키는 카드의 변수에만 있다. 보내는 순간 둘 다 지운다.
import { h, icon } from '../dom.js';
import { PAD_SLOTS, PICKS, isExpired, isValidValue, remainingText } from '../secure.js';

const TICK_MS = 1000;
const IMAGE_MS = 2000;      // 대기 카드의 그림(QR 등)을 다시 읽는 간격
// 맥 숫자판의 칸 52×40, 간격 6, 그림 안쪽 여백 4
const CELL = { width: 52, height: 40, gap: 6, inset: 4 };
const PAD = { width: CELL.width * 3 + CELL.gap * 2, height: CELL.height * 4 + CELL.gap * 3 };

const TEXT = {
  privacy: 'HEJO는 입력값을 AI에 전달하거나 대화에 저장하지 않습니다. 사이트 화면에는 값이 보일 수 있습니다.',
  picture: '사이트 숫자판과 같은 그림을 순서대로 고르세요. 보내기 전에는 사이트에 아무것도 누르지 않습니다.',
  wait: '다른 곳(휴대폰·메일 등)에서 인증을 마친 뒤 완료를 누르세요. 완료는 인증 성공을 뜻하지 않으며 헤드가 사이트에서 확인합니다.',
  loading: '그림을 불러오는 중',
  failed: '그림을 불러올 수 없습니다',
};

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
  node.hidden = !text;
}

const button = ({ look = '', ...props }, ...children) => h('button', { type: 'button', class: `secure-button press tap ${look}`, ...props }, ...children);
const cancelButton = (item, { secure }) => button({ testid: 'secure-cancel', on: { click: () => secure.cancel(item.id) } }, '취소');
const slotClass = (slot) => (slot === 10 ? 'secure-key secure-middle' : 'secure-key');
const placeOf = (slot) => ({ left: (slot % 3) * (CELL.width + CELL.gap), top: Math.floor(slot / 3) * (CELL.height + CELL.gap) });

// ---- 글자와 숫자판 ----

function valueBody(item, deps) {
  const isPad = item.mode === 'keypad';
  const prompt = isPad ? '숫자 입력' : '값 입력';
  let isLocked = false;
  // one-time-code로 두어야 사파리가 문자로 온 번호를 제안하고, 비밀번호로 저장하자고 묻지 않는다.
  const input = h('input', {
    class: 'secure-field', testid: 'secure-input', type: 'password', autocomplete: 'one-time-code', autocapitalize: 'off', autocorrect: 'off',
    spellcheck: 'false', enterkeyhint: 'send', inputmode: isPad ? 'none' : null, placeholder: prompt, 'aria-label': `${item.label} ${prompt}`,
    on: { input: refresh, keydown: (event) => { if (event.key === 'Enter' && !event.isComposing) submit(); } },
  });
  const send = button({ look: 'secure-primary', testid: 'secure-submit', on: { click: submit } }, '입력');
  const cancel = cancelButton(item, deps);
  const hint = h('p', { class: 'secure-note', role: 'status', hidden: true });
  const digits = isPad ? PAD_SLOTS.map((slot) => {
    const digit = String((slot + 1) % 11);
    return padKey(digit, null, slotClass(slot), () => write(input.value + digit), digit);
  }) : [];
  const erase = isPad ? padKey('delete', '한 자리 지우기', 'secure-key', () => write(input.value.slice(0, -1)), icon('backspace')) : null;

  function write(value) {
    input.value = value;
    refresh();
  }

  function refresh() {
    const { value } = input;
    const isValid = isValidValue(value, item.mode);
    input.disabled = isLocked;
    send.disabled = isLocked || !isValid;
    for (const key of digits) key.disabled = isLocked || value.length >= 12;
    if (erase) erase.disabled = isLocked || value === '';
    setText(hint, value === '' || isValid ? '' : isPad ? '숫자 0~9만 1~12자리 입력하세요.' : '제어 문자 없이 1~64자로 입력하세요.');
  }

  function submit() {
    if (send.disabled) return;
    const { value } = input;
    write('');
    deps.secure.submit(item.id, value);
  }

  return {
    nodes: isPad
      ? [h('div', { class: 'secure-split' }, h('div', { class: 'secure-pad' }, digits, erase), h('div', { class: 'secure-side' }, input, send, cancel)), hint]
      : [input, h('div', { class: 'secure-actions' }, send, cancel), hint],
    update({ busy, expired }) {
      cancel.disabled = busy;
      isLocked = busy || expired;
      refresh();
    },
    destroy() { input.value = ''; },
  };
}

function padKey(name, label, look, press, ...children) {
  return h('button', { class: `${look} press tap`, type: 'button', testid: 'secure-key', data: { key: name }, 'aria-label': label, on: { click: press } }, ...children);
}

// ---- 그림 ----

/** 그림을 한 번에 하나씩 읽는다. 카드가 사라졌거나 보내는 중에 온 것은 버린다. 그린 그림은 바로 놓는다. */
function pictureLoader(item, { secure, store }, status, onPicture) {
  let isLoading = false;
  let isAlive = true;
  return {
    async load() {
      if (isLoading) return;
      isLoading = true;
      if (!status.textContent) setText(status, TEXT.loading);
      const picture = await secure.picture(item.id);
      isLoading = false;
      if (isAlive && !store.get().secure.busy[item.id]) {
        setText(status, picture ? '' : TEXT.failed);
        onPicture(picture);
      }
      for (const { image } of picture?.keys ?? (picture ? [picture] : [])) image.close();
    },
    stop() { isAlive = false; },
  };
}

function pictureBody(item, deps) {
  let keys = null;       // 자리 → 키 번호. 그림이 없으면 null
  let picked = [];       // 고른 차례의 키 번호
  let view = { busy: false, expired: false };
  let hasFailed = false;

  // 화면에는 그림 하나로 보인다. 그 안의 버튼은 화면에 나오지 않고 화면 읽기와 키보드가 쓴다.
  const slots = PAD_SLOTS.map((slot) => h('button', { type: 'button', on: { click: () => choose(slot) } }, `그림 키 ${Math.floor(slot / 3) + 1}줄 ${(slot % 3) + 1}칸`));
  const canvas = h('canvas', {
    class: 'secure-picture', testid: 'secure-picture', width: 0, height: 0,
    on: {
      click: (event) => { if (event.target === canvas) choose(slotAt(event)); },
      pointerdown: showPress, pointerup: hidePress, pointercancel: hidePress, pointerleave: hidePress,
    },
  }, slots);
  const press = h('span', { class: 'secure-press', 'aria-hidden': 'true' });
  const pad = h('div', { class: 'secure-pad' }, PAD_SLOTS.map((slot) => h('span', { class: slotClass(slot), 'aria-hidden': 'true' })), canvas, press);
  const status = h('p', { class: 'secure-mono', role: 'status', hidden: true });
  const reload = button({ on: { click: () => { hasFailed = false; setText(status, ''); loader.load(); refresh(); } } }, '다시 불러오기');
  const dots = Array.from({ length: PICKS }, () => h('span', { class: 'secure-dot', 'aria-hidden': 'true' }));
  const count = h('span', { class: 'sr-only' });
  const send = button({ look: 'secure-primary', testid: 'secure-submit', on: { click: submit } }, '보내기');
  const undo = button({ testid: 'secure-key', data: { key: 'delete' }, on: { click: () => { picked.pop(); refresh(); } } }, '한 자리 지우기');
  const cancel = cancelButton(item, deps);
  const loader = pictureLoader(item, deps, status, (picture) => {
    hasFailed = !picture;
    if (picture) draw(picture.keys);
    refresh();
  });

  function draw(list) {
    const ratio = Math.min(deps.window.devicePixelRatio || 1, 3);
    canvas.width = PAD.width * ratio;
    canvas.height = PAD.height * ratio;
    const context = canvas.getContext('2d');
    context.scale(ratio, ratio);
    context.imageSmoothingQuality = 'high';
    keys = new Map();
    for (const { id, slot, image } of list) {
      const { left, top } = placeOf(slot);
      const scale = Math.min((CELL.width - CELL.inset * 2) / image.width, (CELL.height - CELL.inset * 2) / image.height);
      const [width, height] = [image.width * scale, image.height * scale];
      context.drawImage(image, left + (CELL.width - width) / 2, top + (CELL.height - height) / 2, width, height);
      keys.set(slot, id);
    }
  }

  function clear() {
    keys = null;
    picked = [];
    canvas.width = 0;
  }

  /** 누른 자리의 칸. 칸 사이의 틈은 가까운 칸으로 본다. */
  function slotAt({ offsetX, offsetY }) {
    const at = (offset, size, last) => Math.min(Math.max(Math.floor((offset + CELL.gap / 2) / (size + CELL.gap)), 0), last);
    return at(offsetY, CELL.height, 3) * 3 + at(offsetX, CELL.width, 2);
  }

  const canPick = (slot) => Boolean(keys?.has(slot)) && !view.busy && !view.expired && picked.length < PICKS;

  function choose(slot) {
    if (!canPick(slot)) return;
    picked.push(keys.get(slot));
    refresh();
  }

  /** 고른 키는 표시하지 않고 누르는 동안만 보인다. */
  function showPress(event) {
    const slot = slotAt(event);
    if (!canPick(slot)) return;
    const { left, top } = placeOf(slot);
    press.style.setProperty('transform', `translate(${left}px, ${top}px)`);
    press.dataset.on = '';
  }

  function hidePress() { delete press.dataset.on; }

  function submit() {
    const chosen = picked;
    clear();
    refresh();
    deps.secure.submit(item.id, chosen);
  }

  function refresh() {
    const isLocked = view.busy || view.expired;
    pad.hidden = keys === null;
    reload.hidden = !hasFailed;
    reload.disabled = isLocked;
    dots.forEach((dot, index) => dot.classList.toggle('secure-filled', index < picked.length));
    setText(count, `${PICKS}자리 중 ${picked.length}자리 고름`);
    send.disabled = isLocked || picked.length !== PICKS;
    undo.disabled = isLocked || !picked.length;
    cancel.disabled = view.busy;
    slots.forEach((slot, index) => { slot.disabled = !canPick(PAD_SLOTS[index]); });
  }

  return {
    nodes: [
      h('p', { class: 'secure-note' }, TEXT.picture),
      h('div', { class: 'secure-split' }, h('div', { class: 'secure-frame' }, pad, status, reload),
        h('div', { class: 'secure-side' }, h('p', { class: 'secure-dots', role: 'status' }, dots, count), send, undo, cancel)),
    ],
    update(next) {
      // 보내거나 취소하는 순간 그림과 고른 차례를 버린다. 카드가 남으면 그림을 새로 받는다.
      if (next.busy && !view.busy) clear();
      view = next;
      if (!view.busy && !view.expired && keys === null && !hasFailed) loader.load();
      refresh();
    },
    destroy() {
      loader.stop();
      clear();
    },
  };
}

// ---- 대기와 화면 조작 ----

function waitBody(item, deps) {
  const { secure, timers, window } = deps;
  let view = { busy: false, expired: false };
  let timer = null;
  let isAlive = true;
  const done = button({ look: 'secure-primary', testid: 'secure-done', on: { click: () => secure.done(item.id) } }, '완료');
  const cancel = cancelButton(item, deps);
  const actions = [done, cancel];
  const canvas = h('canvas', { class: 'secure-image', testid: 'secure-picture', role: 'img', 'aria-label': '인증 그림', width: 0, height: 0, hidden: true });
  const status = h('p', { class: 'secure-mono', role: 'status', hidden: true });
  const loader = pictureLoader(item, deps, status, (picture) => {
    canvas.hidden = !picture;
    canvas.width = picture?.image.width ?? 0;
    canvas.height = picture?.image.height ?? 0;
    if (picture) canvas.getContext('2d').drawImage(picture.image, 0, 0);
  });

  /** 사이트가 QR을 바꾸므로 보이는 동안 다시 받는다. */
  async function follow() {
    if (!view.busy && window.document.visibilityState !== 'hidden') await loader.load();
    if (isAlive) timer = timers.set(follow, IMAGE_MS);
  }
  if (item.image) follow();

  return {
    nodes: [
      h('p', { class: 'secure-note' }, TEXT.wait),
      item.image
        ? h('div', { class: 'secure-split' }, h('div', { class: 'secure-frame' }, canvas, status), h('div', { class: 'secure-side' }, actions))
        : h('div', { class: 'secure-actions' }, actions),
    ],
    update(next) {
      view = next;
      done.disabled = view.busy || view.expired;
      cancel.disabled = view.busy;
    },
    destroy() {
      isAlive = false;
      timers.clear(timer);
      loader.stop();
      canvas.width = 0;
    },
  };
}

/** 누르기 전에는 화면을 읽지 않는다. 먼저 읽은 기기가 조작 권한을 갖기 때문이다. */
function screenBody(item, deps) {
  const open = button({
    look: 'secure-primary', testid: 'secure-open', 'aria-haspopup': 'dialog',
    on: { click: () => { deps.screen.open(item.id); deps.ui.open('securescreen', { id: item.id }); } },
  }, '화면 열기');
  const cancel = cancelButton(item, deps);
  return {
    nodes: [
      h('p', { class: 'secure-note' }, '화면을 열면 이 기기가 조작 권한을 가져옵니다.'),
      h('div', { class: 'secure-actions' }, open, cancel),
    ],
    update({ busy, expired }) {
      open.disabled = busy || expired;
      cancel.disabled = busy;
    },
    destroy() {},
  };
}

// ---- 카드 ----

const BODIES = { text: valueBody, keypad: valueBody, picture: pictureBody, wait: waitBody, screen: screenBody };

function createCard(item, deps) {
  const { id, mode, label } = item;
  const isScreen = mode === 'screen';
  const title = isScreen ? '도움이 필요해요 · AI 대기 중' : `${mode === 'wait' ? '인증 대기' : '보안 입력'} · ${label}`;
  const remaining = h('span', { class: 'secure-mono secure-remaining' });
  const sending = h('p', { class: 'secure-mono', role: 'status', hidden: true });
  const spinner = h('span', { class: 'secure-spinner', 'aria-hidden': 'true' });
  const progress = h('div', { class: 'secure-progress' }, spinner, sending);
  const body = BODIES[mode](item, deps);
  const node = h('section', { class: 'secure-card', role: 'group', testid: 'secure-card', data: { id, mode }, 'aria-label': isScreen ? `${title}, ${label}` : title },
    h('div', { class: 'secure-head' },
      isScreen ? icon('hand') : mode === 'wait' ? icon('hourglass') : icon('lock'),
      h('p', { class: 'secure-title' }, title), !isScreen && remaining),
    // 주소는 줄이지 않는다. 잘린 뒤쪽에 진짜 사이트 이름이 있을 수 있다.
    isScreen ? h('p', { class: 'secure-note' }, label) : h('p', { class: 'secure-mono' }, item.origin || '출처를 확인할 수 없습니다'),
    body.nodes, progress,
    !isScreen && mode !== 'wait' && h('p', { class: 'secure-note' }, TEXT.privacy));
  return {
    node,
    update(busy) {
      const at = deps.now();
      if (!isScreen) setText(remaining, remainingText(item.expires, at));
      progress.hidden = !busy;
      setText(sending, busy ? '보내는 중' : '');
      body.update({ busy, expired: isExpired(item, at) });
    },
    destroy: body.destroy,
  };
}

/** @param {HTMLElement} root #secure */
export function mountSecure(root, deps) {
  const { store, timers } = deps;
  const list = h('div', { class: 'secure-list' });
  const notices = h('div', { class: 'secure-notices', role: 'status' });
  const cards = new Map();
  let last = {};
  let timer = null;

  /** 남은 시간은 카드가 있을 때만 센다. */
  function tick() {
    timers.clear(timer);
    const { busy } = store.get().secure;
    for (const [id, card] of cards) card.update(Boolean(busy[id]));
    timer = cards.size ? timers.set(tick, TICK_MS) : null;
  }

  function render() {
    const { secure, topicId } = store.get();
    if (last.secure === secure && last.topicId === topicId) return;
    last = { secure, topicId };
    const isHere = topicId !== null && secure.topicId === topicId;
    const items = isHere ? secure.items : [];
    for (const [id, card] of cards) {
      if (items.some((item) => item.id === id)) continue;
      card.destroy();
      card.node.remove();
      cards.delete(id);
    }
    // 이미 있는 카드는 옮기지 않는다. 옮기면 입력하던 초점이 끊긴다.
    for (const item of items) {
      if (cards.has(item.id)) continue;
      const card = createCard(item, deps);
      cards.set(item.id, card);
      list.append(card.node);
    }
    const texts = isHere ? Object.values(secure.notices) : [];
    if (texts.length !== notices.childElementCount || texts.some((text, index) => notices.children[index].textContent !== text)) {
      notices.replaceChildren(...texts.map((text) => h('p', { testid: 'secure-notice' }, text)));
    }
    tick();
  }

  root.replaceChildren(list, notices);
  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    timers.clear(timer);
    for (const card of cards.values()) card.destroy();
    cards.clear();
    root.replaceChildren();
  };
}
