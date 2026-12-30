// '이 아이폰에서 푸시 허용' 창. 상태를 보이고 지금 할 일 하나를 버튼으로 둔다. 규칙은 signing.js가 가지고, 모양은 알림 창(notify.css)과 같다.
import { h, icon, setText } from '../dom.js';
import { isPasskeyAddress } from '../passkey.js';

/** 상태마다 그림, 제목, 안내, 버튼. */
const STATE = Object.freeze({
  blocked: ['shield-off', '사용 불가', '지금 주소에서는 푸시를 허용할 수 없어요. https로 시작하고 숫자(IP)가 아닌 이름으로 된 주소로 HEJO를 열어 주세요.'],
  checking: ['shield', '확인 중', '허용된 아이폰인지 확인하고 있어요.'],
  failed: ['warning', '확인하지 못했어요', '허용된 아이폰인지 아직 몰라요.', '다시 확인'],
  off: ['shield', '허용 전', '헤드에게 말로 푸시를 지시하면 이 아이폰에 내용을 보여 주고 Face ID로 확인해요. 등록은 처음 한 번만 해요.', '이 아이폰에서 푸시 허용'],
  made: ['shield', '등록이 남았어요', '등록 값을 복사해 맥 앱의 설정 > 에이전트 관리 > 개발팀장 화면에서 ‘아이폰 등록 값’에 붙여 넣으세요. 등록을 마친 뒤 이 창을 다시 열면 ‘허용됨’으로 바뀌어요.', '등록 값 복사'],
  on: ['shield-check', '허용됨', '헤드에게 말로 푸시를 지시하면 내용을 보여 주고 Face ID로 확인해요. 다른 아이폰에서만 허용했다면 이 아이폰도 허용해 주세요.', '이 아이폰도 허용'],
});

function stateOf({ keys, value, error }, location) {
  if (!isPasskeyAddress(location)) return 'blocked';
  const isRegistered = keys?.some((key) => value?.split(' ')[2] === key.credential_id);
  if (value && !isRegistered) return 'made';
  if (keys === null) return error ? 'failed' : 'checking';
  return keys.length ? 'on' : 'off';
}

function mountPasskey(body, _arg, { store, signing, ui, window }) {
  const symbol = h('span', { class: 'notify-symbol' });
  const title = h('h3', { class: 'notify-title' });
  const guide = h('p', { class: 'notify-guide' });
  const card = h('section', { class: 'notify-state', testid: 'passkey-state' }, symbol, h('div', { class: 'notify-words' }, title, guide));
  const result = h('p', { class: 'notify-result', testid: 'passkey-result', role: 'status', data: { tone: 'error' } });
  const action = h('button', { class: 'btn btn-primary press', type: 'button', testid: 'passkey-action', on: { click: () => ACTION[name]() } });
  const ACTION = { failed: signing.refresh, off: signing.allow, on: signing.allow, made: copy };
  let name = null;

  /** 클립보드 쓰기는 누름 안에서 바로 시작해야 사파리가 받아들인다. */
  async function copy() {
    try {
      await window.navigator.clipboard.writeText(store.get().signing.value);
    } catch {
      ui.toast('복사하지 못했어요. 다시 눌러 주세요.', { tone: 'error' });
      return;
    }
    ui.toast('등록 값을 복사했어요');
  }

  function render() {
    const { signing: state } = store.get();
    const next = stateOf(state, window.location);
    const [drawing, head, text, label] = STATE[next];
    if (next !== name) {
      name = next;
      card.dataset.state = name;
      symbol.replaceChildren(icon(drawing));
      setText(title, head);
      setText(guide, text);
      action.hidden = !label;
    }
    setText(action, state.making ? 'Face ID 확인 중…' : label ?? '');
    action.disabled = state.making;
    setText(result, state.error ?? '');
  }

  body.append(h('div', { class: 'notify-sheet' }, card, result, action));
  signing.refresh();
  render();
  return store.subscribe(render);
}

export const sheets = { passkey: { title: '이 아이폰에서 푸시 허용', kind: 'sheet', mount: mountPasskey } };
