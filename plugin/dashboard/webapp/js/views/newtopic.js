// 새 주제 카드 "무엇을 할까요?"(맥 TopicStartCardView). 입력칸은 한 번만 만든다(다시 만들면 한글 조합이 깨진다).
import { LIMITS, errorText } from '../contract.js';
import { bindSend, h, icon, setText } from '../dom.js';
import { countChars, draftKey, hasContent, hasSecretFiles, headWarning, isEditable, isSecret, isSendable, recipientOf } from '../newtopic.js';
import { mountStrip } from './attachments.js';
import { mountSettingChips } from './settings.js';
import { createMenu } from './menu.js';

const REASON = Object.freeze({ mentioned: '멘션', lead: '프로젝트 담당', unknown: '멤버가 아님', none: '받는 직원 없음' });
const UNKNOWN_TEXT = '결과를 확인하지 못했어요';
const EXPIRED_TEXT = '시간이 지나 다시 보낼 수 없어요. 주제 목록에서 주제가 만들어졌는지 확인해 주세요';
const SECRET_TEXT = '이미 아는 기억은 쓰지만 이 대화는 새로 기억하지 않아요. 대화와 웹 검색만 되고, 파일과 사진은 붙일 수 없어요.';
const SECRET_FILES_TEXT = '시크릿 대화에는 파일과 사진을 붙일 수 없어요.';

const namesOf = (members) => members.map((member) => member.display_name || member.profile).join(', ');

function noticeOf(start, text, projectId, hasRefusedFiles) {
  if (projectId === null) return '프로젝트를 먼저 골라 주세요';
  if (start?.state === 'unknown') return UNKNOWN_TEXT;
  if (start?.state === 'expired') return EXPIRED_TEXT;
  if (hasRefusedFiles) return SECRET_FILES_TEXT;
  const count = countChars(text.trim());
  if (count > LIMITS.sendTextChars) {
    return `${LIMITS.sendTextChars.toLocaleString('ko')}자까지 보낼 수 있어요. 지금 ${count.toLocaleString('ko')}자예요.`;
  }
  return start?.state === 'failed' ? errorText(start.error) : '';
}

// 질문창과 입력창은 같은 프로젝트 초안과 같은 전송·재시도 절차를 쓴다.
export function mountTopicStart(body, { projectId, inline, resuming }, deps) {
  const { store, session, starts, attach } = deps;
  const key = draftKey(projectId);
  const { head, drafts } = store.get();
  const owner = drafts[key]?.owner ?? (head.projectId === projectId ? head.profile : null);
  let mounted = true;
  const active = () => mounted && (!inline || inline.current());
  let composing = false;
  if (inline) inline.isComposing = () => composing;
  let caret = 0;
  let shown = [];
  let refused = false; // 시크릿 모드에서 파일을 붙이려 했다. 글을 고치거나 시크릿을 바꾸거나 보내면 지운다
  // 시크릿만 켜고 닫은 카드를 새로 열면 꺼져 있다.
  if (!inline && !resuming && !hasContent(store.get(), projectId)) session.setDraft(key, null);

  const editable = () => isEditable(store.get(), projectId);
  const secret = () => isSecret(store.get(), projectId);
  const project = () => store.get().projects.find((item) => item.id === projectId);

  const warning = h('p', { class: 'newtopic-line error-text', role: 'status', hidden: true });
  const placeName = h('span');
  const place = h('p', { class: 'newtopic-place', testid: 'newtopic-place' }, icon('folder'), placeName);
  const recipient = h('p', { class: 'sr-only', testid: 'newtopic-recipient', role: 'status' });
  const chips = h('div', { class: 'newtopic-strip' });
  const input = h('textarea', {
    class: inline ? 'composer-input' : 'newtopic-input', testid: 'newtopic-input', rows: 1,
    'aria-label': inline ? 'New topic, 새 주제 첫 글' : '할 일 입력', enterkeyhint: 'enter',
    value: drafts[key]?.text || '',
  });
  const field = h('div', { class: inline ? 'composer-field' : 'newtopic-field', data: { text: input.value } }, input);
  const notice = h('p', { class: 'newtopic-line error-text', testid: 'newtopic-notice', role: 'status', hidden: true });
  // 스위치의 모양은 알림 창의 것이다(notify.css).
  const secretButton = h('button', { class: 'notify-kind newtopic-secret press-row', type: 'button', role: 'switch',
    'aria-label': '시크릿 모드', testid: 'newtopic-secret' },
    inline && icon('lock'), h('span', { class: 'secret-label' }, '시크릿 모드'), h('span', { class: 'notify-switch', 'aria-hidden': 'true' }));
  const secretGuide = h('p', { class: 'newtopic-line newtopic-guide', testid: 'newtopic-guide', role: 'status' });
  const secretBox = h('div', {}, secretButton, !inline && secretGuide);
  const person = h('span', { class: 'composer-pill-text' });
  const pill = h('button', { class: 'composer-pill press tap', type: 'button', 'aria-expanded': 'false' },
    h('span', { class: 'composer-pill-label' }, '받는 직원'), person, icon('chevron-down'));
  const picker = h('div', { class: 'composer-picker', role: 'group', 'aria-label': '직원 멘션 추가', hidden: true });
  const recipients = inline && h('div', { class: 'composer-recipients' }, pill, secretBox);
  const attachButton = h('button', { class: inline ? 'composer-plus press tap' : 'newtopic-attach press tap', type: 'button', testid: 'newtopic-attach', 'aria-label': '파일 첨부' }, icon('plus'));
  const spinner = h('span', { class: 'newtopic-spinner', role: 'status', hidden: true }, h('span', { class: 'sr-only' }, '보내는 중…'));
  const cancelButton = h('button', { class: 'btn', type: 'button', testid: 'newtopic-cancel' }, '취소');
  const sendButton = h('button', { class: inline ? 'composer-round composer-send press tap' : 'btn btn-primary',
    type: 'button', testid: 'newtopic-send', 'aria-label': inline ? '새 주제에 보내기' : '보내기' }, inline ? icon('send') : '보내기');
  const retryButton = h('button', { class: 'btn btn-primary', type: 'button', testid: 'newtopic-retry', hidden: true }, '다시 보내기');
  const slot = inline && h('div', { class: 'composer-side-slot' });
  if (inline) Object.assign(inline, { render, rows: { people: recipients, slot, secret: secretBox } });
  const settingsRoot = h('div', { class: 'composer-settings' });
  const others = h('div', { class: 'newtopic-others', hidden: true });
  const actions = h('div', { class: inline ? 'composer-row' : 'newtopic-actions' },
    attachButton, inline && settingsRoot,
    slot, spinner, cancelButton, sendButton, retryButton);
  const card = h('div', { class: inline ? 'composer-face composer-start' : 'newtopic', testid: 'newtopic',
    role: 'group', 'aria-label': '새 주제 작성', tabindex: '-1' },
    warning, !inline && h('h2', { class: 'newtopic-title' }, '무엇을 할까요?'), !inline && place,
    recipient, recipients, inline && picker, inline && secretGuide, h('div', {}, chips, field), notice, others, !inline && settingsRoot, !inline && secretBox, actions);
  body.append(card);

  const target = (profile) => ({
    projectId, profile, returnTo: inline ? null : { name: 'newtopic', arg: { projectId, resuming: true } },
  });
  const choices = mountSettingChips(settingsRoot, deps, () => {
    const profile = recipientOf(input.value, project()).members[0]?.profile;
    return profile ? target(profile) : null;
  }, { draft: true, preview: inline?.preview });
  const strip = mountStrip(chips, deps, () => key);
  // 밀기 장식은 분리된 노드에 한 번만 그린다. 초점·입력·전송·메뉴를 연결하지 않는다.
  if (inline?.preview) {
    render();
    strip.destroy();
    return;
  }
  const menu = createMenu(inline?.anchor ?? field, {
    read() {
      const { members } = recipientOf(input.value, project());
      return {
        text: input.value, caret: input.selectionStart, members: project()?.members || [], skills: [],
        topicId: null, profile: members[0]?.profile ?? null, commands: false,
      };
    },
    replace([start, end], text) {
      if (!editable()) return;
      commitComposition();
      input.setRangeText(text, start, end, 'end');
      changed();
    },
    run() {},
  });

  /** 터치 전송 때는 조합을 확정한 뒤 자판을 다시 열지 않는다. */
  function commitComposition(keepFocus = true) {
    if (!composing) return;
    input.blur();
    if (keepFocus) input.focus({ preventScroll: true });
    composing = false;
  }

  /** 글을 모두 지워도 시크릿 모드는 남는다. */
  function save(isOn) {
    if (!active() || !editable()) return;
    const text = input.value;
    refused = false;
    const settings = store.get().drafts[key]?.settings;
    session.setDraft(key, text || isOn || settings || store.get().uploads[key]?.length
      ? { text, to: [], ...(settings && { settings }), ...(owner && { owner }), ...(isOn && { secret: true }) } : null);
    render();
  }

  function changed() {
    closePicker();
    field.dataset.text = input.value;
    save(secret());
    updateMenu();
  }

  function closePicker() {
    picker.hidden = true;
    pill.setAttribute('aria-expanded', 'false');
  }

  // 기존 질문창과 같은 @멘션으로 지정한다. 이미 적은 다른 직원의 멘션은 지우지 않는다.
  pill.addEventListener('click', () => {
    if (!active() || !editable() || composing) return;
    if (!picker.hidden) return closePicker();
    menu.close();
    const selected = recipientOf(input.value, project());
    picker.replaceChildren(...project().members.map(({ profile, display_name }) => h('button', {
      class: 'composer-chip', type: 'button',
      disabled: selected.state === 'mentioned' && selected.members.some((m) => m.profile === profile),
      on: { click: () => {
        if (!active() || !editable() || composing || !project()?.members.some((m) => m.profile === profile)) return;
        input.setRangeText(`@${profile} `, 0, 0, 'end');
        input.focus({ preventScroll: true });
        changed();
      } },
    }, display_name || profile)));
    picker.hidden = false;
    pill.setAttribute('aria-expanded', 'true');
  });

  /** 시크릿 모드면 붙이지 않고 까닭을 보인다. */
  function refuseFiles() {
    if (!secret()) return false;
    refused = true;
    render();
    return true;
  }

  function updateMenu() {
    caret = input.selectionStart;
    if (editable()) menu.update();
  }

  /** store의 알림은 한 프레임 늦다. 누른 순간의 상태로 막을지 정하고, 보낸 글은 곧바로 잠근다. */
  function submit(button, send, touch = false) {
    if (!active()) return;
    const restore = touch && composing && document.activeElement === input;
    commitComposition(!touch);
    render();
    if (button.disabled || input.value !== store.get().drafts[key]?.text) {
      if (restore) input.focus({ preventScroll: true });
      return;
    }
    if (touch) (inline?.focusTarget ?? card).focus({ preventScroll: true });
    if (inline) inline.keepTyping = !touch && document.activeElement === input;
    menu.close();
    refused = false;
    send(projectId, inline?.current);
    render();
  }

  function render() {
    const state = store.get();
    const start = state.starts[projectId];
    const now = [state.projects, state.head, state.drafts[key], state.uploads[key], start, refused, inline?.isPhone()];
    if (now.every((item, index) => item === shown[index])) return;
    shown = now;

    const canEdit = editable();
    const isOn = secret();
    // 전송 중 다른 면을 거쳐 돌아온 경우 이전 편집기가 보낸 글도 성공하면 비운다.
    if (inline && !state.drafts[key] && input.value && !composing) {
      input.value = '';
      field.dataset.text = '';
    }
    // 글보다 먼저 파일만 붙인 뒤 입력면을 바꿔도 당시 헤드를 잊지 않는다.
    if (!inline?.preview && owner && state.uploads[key]?.length && !state.drafts[key]) session.setDraft(key, { text: '', to: [], owner });
    const hasFiles = hasSecretFiles(state, projectId);
    const text = input.value;
    const { state: rule, members } = recipientOf(text, project());
    // 첫 직원 외에 설정을 골라 둔 수신자도 전송 전에 확인하고 바꿀 수 있다.
    const extra = [];
    for (const { profile, display_name } of members.slice(1)) {
      const picked = state.drafts[key]?.settings?.[profile];
      if (!picked) continue;
      const summary = [display_name || profile, picked.model?.id, picked.reasoning, picked.permission].filter(Boolean);
      extra.push(h('button', { class: 'chip setting-chip newtopic-choice press tap', type: 'button', disabled: !canEdit, 'aria-haspopup': 'dialog',
        data: { permission: picked.permission || '' }, on: { click: () => deps.ui.open('agent', target(profile)) } },
      h('span', {}, summary.join(' · ')), icon('chevron-down')));
    }
    others.replaceChildren(...extra);
    others.hidden = !extra.length;
    const isBlocked = canEdit && !members.length;
    const headChange = headWarning(state, projectId, owner);

    if (inline) {
      setText(person, namesOf(members) || '고르기');
      pill.disabled = !canEdit || !project()?.members.length;
      if (pill.disabled) closePicker();
    }
    setText(placeName, project()?.name ?? '');
    place.hidden = !project();
    setText(warning, headChange || '');
    warning.hidden = !headChange;
    chips.classList.toggle('newtopic-filled', Boolean(state.uploads[key]?.length));
    recipient.className = isBlocked ? 'newtopic-recipient error-text' : 'sr-only';
    recipient.dataset.profile = members.map((member) => member.profile).join(',');
    setText(recipient, isBlocked ? REASON[rule] : `받는 직원 ${namesOf(members)}, ${REASON[rule]}`);
    const ask = inline?.isPhone() ? 'New topic' : `${namesOf(members)}에게 맡길 일이나 질문 · @직원`;
    const placeholder = members.length ? ask : '받을 직원이 없어요 · @직원으로 지정하세요';
    if (input.placeholder !== placeholder) input.placeholder = placeholder;
    const reason = noticeOf(start, text, projectId, hasFiles || refused);
    setText(notice, reason);
    notice.hidden = !reason;

    // 금융 공간에서는 서버가 시크릿 대화를 받지 않는다. 공간을 아직 모르면 보낼 수도 없다.
    secretBox.hidden = !project() || project().kind === 'finance';
    secretButton.setAttribute('aria-checked', String(isOn));
    secretButton.disabled = !canEdit;
    setText(secretGuide, isOn ? SECRET_TEXT : '');

    // 잠긴 글도 골라서 복사할 수 있게 disabled가 아니라 readOnly를 쓴다.
    input.readOnly = !canEdit;
    // 전송 중에는 한 줄 높이만 쓴다. 실패하면 보존한 글에 맞춰 다시 늘린다.
    if (inline) field.dataset.text = start?.state === 'sending' ? '' : text;
    card.classList.toggle('newtopic-locked', ['unknown', 'expired'].includes(start?.state));
    attachButton.disabled = !canEdit;
    attachButton.setAttribute('aria-disabled', String(isOn)); // 막혀 있어도 누르면 까닭을 보인다
    spinner.hidden = start?.state !== 'sending';
    setText(cancelButton, start?.state === 'expired' ? '닫기' : '취소');
    if (inline) cancelButton.hidden = canEdit || start?.state === 'sending';
    sendButton.disabled = !canEdit || !isSendable(text) || !members.length || headChange !== null || !attach.ready(key) || hasFiles;
    retryButton.disabled = start?.state !== 'unknown' || headChange !== null;
    if (start?.state === 'sending') return; // 보내는 동안에는 누른 버튼을 그대로 둔다.
    sendButton.hidden = !canEdit;
    retryButton.hidden = start?.state !== 'unknown';
  }

  input.addEventListener('compositionstart', () => { composing = true; });
  input.addEventListener('compositionend', () => { composing = false; });
  input.addEventListener('input', changed);
  input.addEventListener('keydown', (event) => {
    if (event.isComposing || composing || event.keyCode === 229) return;
    if (!picker.hidden && event.key === 'Escape') {
      event.preventDefault();
      closePicker();
    } else if (menu.handleKey(event)) event.preventDefault();
    else if (event.key === 'Escape') {
      event.preventDefault();
      if (inline) inline.close();
      else starts.cancel(projectId);
    } else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
      event.preventDefault();
      if (!event.repeat) submit(sendButton, starts.start);
    }
  });
  const moved = () => { if (input.selectionStart !== caret) updateMenu(); };
  input.addEventListener('keyup', moved);
  input.addEventListener('click', moved);
  input.addEventListener('paste', (event) => {
    const { files } = event.clipboardData;
    // 글이 함께 있으면 글을 붙인다(맥과 같다).
    if (!active() || !editable() || !files.length || event.clipboardData.getData('text/plain')) return;
    event.preventDefault();
    if (!refuseFiles()) attach.add(key, [...files]);
  });
  // 끌어다 놓은 파일을 브라우저가 열어 카드가 사라지지 않게 한다.
  card.addEventListener('dragover', (event) => { if (secret() && event.dataTransfer.types.includes('Files')) event.preventDefault(); });
  card.addEventListener('drop', (event) => { if (event.dataTransfer.files.length && refuseFiles()) event.preventDefault(); });

  secretButton.addEventListener('click', () => save(!secret()));
  attachButton.addEventListener('click', () => { if (!refuseFiles()) strip.pick(); });
  cancelButton.addEventListener('click', () => {
    if (!active()) return;
    starts.cancel(projectId);
    inline?.close();
  });
  bindSend(sendButton, (touch) => submit(sendButton, starts.start, touch));
  bindSend(retryButton, (touch) => submit(retryButton, starts.retry, touch));
  // 버튼을 눌러도 입력칸의 초점과 키보드를 유지한다.
  const keepFocus = (event) => event.preventDefault();
  for (const node of [secretButton, actions]) {
    node.addEventListener('pointerdown', keepFocus);
    node.addEventListener('mousedown', keepFocus);
  }

  render();
  if (editable() && (!inline || inline.focusEditor)) input.focus({ preventScroll: true });
  const unsubscribe = store.subscribe(render);
  return () => {
    mounted = false;
    unsubscribe();
    choices?.destroy();
    menu.destroy();
    strip.destroy();
  };
}

export const sheets = {
  newtopic: {
    title: '무엇을 할까요?', kind: 'sheet', head: false, mount: mountTopicStart,
    canClose: ({ store }, { projectId }) => isEditable(store.get(), projectId),
    /** 전송 중이거나 결과가 불확실하면 바깥을 눌러도 닫지 않는다. 보내는 중에만 이유를 알린다. */
    onBlocked({ store, ui }, { projectId }) {
      if (store.get().starts[projectId]?.state === 'sending') ui.toast('아직 처리 중이에요. 끝나면 닫을 수 있어요.');
    },
  },
};
