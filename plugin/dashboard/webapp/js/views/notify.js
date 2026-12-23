// 알림 창과 위쪽 안내(앱 안 배너, 짧은 안내). 등록과 배너의 규칙은 push.js가 가진다.
import { h, icon } from '../dom.js';
import { KINDS, bannerOf } from '../push.js';

const LEAVE_MS = 180;
const KIND_LABEL = Object.freeze({ approval: '허락 대기', question: '질문', completed: '답 완료', failed: '실패' });
const BANNER_ICON = Object.freeze({
  approval: 'shield', question: 'question', completed: 'check', failed: 'warning', lost: 'bell-off', open: 'bell',
});

/** 창의 상태마다 그림, 제목, 안내. 제목의 낱말은 프로젝트 창의 알림 줄과 같다. */
const STATE = Object.freeze({
  on: ['bell', '켜짐', '앱을 닫거나 화면을 잠가도 이 아이폰으로 알려 드려요.'],
  off: ['bell-off', '꺼짐', '켜면 앱을 닫거나 화면을 잠가도 이 아이폰으로 알려 드려요.'],
  checking: ['bell', '확인 중', '알림 상태를 확인하고 있어요.'],
  install: ['bell-off', '꺼짐', '홈 화면에 추가해야 알림을 받을 수 있어요. 사파리에서 공유 버튼을 누르고 ‘홈 화면에 추가’를 고른 뒤, 홈 화면의 HEJO를 열어 여기에서 켜 주세요. iOS 16.4부터 돼요.'],
  unsupported: ['bell-off', '사용 불가', '이 기기에서는 알림을 쓸 수 없어요. iOS 16.4부터 돼요. 설정 앱의 일반 → 소프트웨어 업데이트를 확인해 주세요.'],
  denied: ['bell-off', '거부됨', '아이폰이 HEJO의 알림을 막고 있어요. 설정 앱의 알림 → HEJO에서 ‘알림 허용’을 켠 뒤 돌아와 주세요.'],
  unavailable: ['warning', '사용 불가', '서버에서 알림을 쓸 수 없어요. 서버 Mac에서 HEJO 플러그인의 알림 준비를 확인해 주세요.'],
});

function stateOf({ installed, supported, available, permission, enabled, unsure }) {
  if (!installed) return 'install';
  if (!supported) return 'unsupported';
  if (available === false) return 'unavailable';
  if (permission === 'denied') return 'denied';
  if (enabled) return 'on';
  return available === null || unsure ? 'checking' : 'off';
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}

// ---- 알림 창 ----

function mountNotify(body, _arg, { store, push }) {
  const symbol = h('span', { class: 'notify-symbol' });
  const title = h('h3', { class: 'notify-title' });
  const guide = h('p', { class: 'notify-guide' });
  const card = h('section', { class: 'notify-state', testid: 'notify-state' }, symbol, h('div', { class: 'notify-words' }, title, guide));
  const result = h('p', { class: 'notify-result', testid: 'notify-result', role: 'status' });
  const enable = h('button', { class: 'btn btn-primary press', type: 'button', testid: 'notify-enable', on: { click: () => push.enable() } });
  const switches = KINDS.map((kind) => h('button', {
    class: 'notify-kind press-row', type: 'button', role: 'switch', testid: 'notify-kind', data: { kind },
    on: { click: (event) => push.setKind(kind, event.currentTarget.getAttribute('aria-checked') !== 'true') },
  }, KIND_LABEL[kind], h('span', { class: 'notify-switch', 'aria-hidden': 'true' })));
  const kinds = h('section', { class: 'notify-group', 'aria-label': '알려 줄 일' },
    h('h3', { class: 'notify-heading' }, '알려 줄 일'),
    h('div', { class: 'notify-kinds' }, switches),
    h('p', { class: 'notify-note' }, 'HEJO가 앞에 있을 때는 아이폰 알림 대신 앱 안에서 보여 줘요. 소리와 진동은 설정 앱에서 바꿔요.'));
  const test = h('button', { class: 'btn press', type: 'button', testid: 'notify-test', on: { click: () => push.test() } });
  const disable = h('button', { class: 'btn press', type: 'button', testid: 'notify-disable', on: { click: () => push.disable() } }, '알림 끄기');
  const pair = h('div', { class: 'notify-pair' }, test, disable);
  const all = h('button', { class: 'btn btn-danger press', type: 'button', testid: 'notify-disable-all', on: { click: () => push.disableAll() } });

  let shown = null;
  let shownState = null;
  function render() {
    const state = store.get().push;
    if (state === shown) return;
    shown = state;
    const name = stateOf(state);
    if (name !== shownState) {
      shownState = name;
      const [drawing, head, text] = STATE[name];
      card.dataset.state = name;
      symbol.replaceChildren(icon(drawing));
      setText(title, head);
      setText(guide, text);
    }
    const message = state.error ?? state.notice ?? state.test ?? '';
    setText(result, message);
    result.dataset.tone = state.error ? 'error' : 'info';

    const isBusy = Boolean(state.busy);
    const isOn = name === 'on';
    enable.hidden = name !== 'off' && (name !== 'checking' || state.unsure);
    enable.disabled = isBusy || Boolean(state.checking) || name !== 'off';
    // 허용을 이미 받은 아이폰은 전에 켠 적이 있다.
    setText(enable, state.busy === 'enable' ? '켜는 중…' : state.permission === 'granted' ? '다시 켜기' : '알림 켜기');
    kinds.hidden = !isOn;
    for (const item of switches) {
      item.setAttribute('aria-checked', String(state.kinds.includes(item.dataset.kind)));
      item.disabled = isBusy;
    }
    pair.hidden = !state.enabled;
    test.hidden = !isOn;
    test.disabled = isBusy || Boolean(state.testing);
    setText(test, state.testing ? '보내는 중…' : '시험 알림 보내기');
    disable.disabled = isBusy;
    all.disabled = isBusy;
    setText(all, state.busy === 'all' ? '끄는 중…' : state.allFailed ? '다시 시도' : '모든 기기 알림 끄기');
  }

  body.append(h('div', { class: 'notify-sheet' }, card, result, enable, kinds, pair,
    h('section', { class: 'notify-all' }, all, h('p', { class: 'notify-note' }, '잃어버린 아이폰의 알림도 여기에서 끌 수 있어요. 다시 받으려면 그 아이폰에서 직접 켜야 해요.'))));
  push.refresh();
  render();
  return store.subscribe(render);
}

export const sheets = { notify: { title: '알림', kind: 'sheet', mount: mountNotify } };

// ---- 위쪽 안내 ----

/** 한 자리에 하나만 보인다. 바뀌면 새것이 들어오고, 없어지면 사라지는 움직임 뒤에 치운다. */
function createSlot(node) {
  let current = null;
  const leave = (item) => {
    item.inert = true;
    item.dataset.leaving = '';
    setTimeout(() => item.remove(), LEAVE_MS);
  };
  return (next) => {
    if (current) {
      if (next) current.remove();
      else leave(current);
    }
    current = next;
    if (next) node.append(next);
  };
}

export function mountBanner(root, { store, push }) {
  const bannerPlace = h('div', { class: 'notify-place', 'aria-live': 'polite' });
  const toastPlace = h('div', { class: 'notify-place', 'aria-live': 'polite' });
  const showBanner = createSlot(bannerPlace);
  const showToast = createSlot(toastPlace);
  const stack = h('div', { class: 'notify-stack' }, bannerPlace, toastPlace);
  let banner = null;
  let toast = null;

  function render() {
    const state = store.get();
    // 창과 결과물 보기의 머리에는 닫기와 '내 답 필요'가 있다. 그 아래에 띄운다.
    stack.toggleAttribute('data-low', Boolean(state.sheet || state.artifact));
    const nextBanner = bannerOf(state.push);
    if (nextBanner !== banner) {
      banner = nextBanner;
      showBanner(banner && bannerNode(banner));
    }
    if (state.toast !== toast) {
      toast = state.toast;
      showToast(toast && h('p', { class: 'notify-toast', testid: 'toast', data: { tone: toast.tone } }, toast.text));
    }
  }

  /** 보이는 것이 하나라 누름은 언제나 지금 배너의 것이다. */
  const bannerNode = ({ kind, title, body }) => h('section', { class: 'notify-banner', testid: 'banner', data: { kind }, 'aria-label': '알림' },
    h('button', { class: 'notify-open press-row', type: 'button', testid: 'banner-open', on: { click: () => push.openBanner() } },
      h('span', { class: 'notify-mark' }, icon(BANNER_ICON[kind])),
      h('span', { class: 'notify-words' }, h('strong', {}, title), h('span', { class: 'notify-body' }, body)),
      h('span', { class: 'notify-action' }, kind === 'lost' ? '다시 켜기' : '열기')),
    h('button', { class: 'notify-close press tap', type: 'button', testid: 'banner-close', 'aria-label': '닫기', on: { click: () => push.dismissBanner() } }, icon('close')));

  root.append(stack);
  render();
  const off = store.subscribe(render);
  return () => {
    off();
    root.replaceChildren();
  };
}
