// 입력칸, 받는 직원, 보내는 중인 글. textarea는 한 번만 만든다(다시 만들면 한글 조합이 깨진다).
import { LIMITS, RETRYABLE_KINDS, errorText } from '../contract.js';
import { h } from '../dom.js';

const EMPTY_DRAFT = Object.freeze({ text: '', to: Object.freeze([]) });

/** 서버(파이썬 len)와 같은 코드 포인트 수. */
const countChars = (text) => (text.length <= LIMITS.sendTextChars ? text.length : [...text].length);

/**
 * 이 주제의 받는 직원. known이 false면 목록에서 주제를 찾지 못한 것이라 서버 규칙에 맡긴다.
 * to는 보낼 때 쓸 값이고 비어 있으면 서버의 기본 받는 직원에게 간다.
 */
function recipientsOf(state, topic, draft) {
  const project = topic && state.projects.find((item) => item.id === topic.project_id);
  if (!project) return { known: false, members: [], to: draft.to, defaultName: null, missing: false };
  const members = project.members || [];
  const chosen = members.filter((member) => draft.to.includes(member.profile)).map((member) => member.profile);
  const fallback = members.find((member) => member.profile === topic.default_recipient?.profile);
  const to = !chosen.length && !fallback && members.length === 1 ? [members[0].profile] : chosen;
  return { known: true, members, to, defaultName: fallback?.display_name ?? null, missing: !to.length && !fallback };
}

function outboxItem(send, outbox) {
  const failed = send.state === 'failed';
  return h('li', { class: 'composer-item', testid: 'outbox-item', data: { state: send.state } },
    send.maybeDelivered ? null : h('p', { class: 'composer-item-text' }, send.text),
    h('div', { class: 'composer-item-row' },
      h('div', { class: 'composer-item-state', role: 'status' },
        send.maybeDelivered && h('p', { class: 'dim-text' }, '전달 확인 중'),
        !send.maybeDelivered && !failed && h('p', { class: 'dim-text' }, '보내는 중…'),
        failed && h('p', { class: 'error-text' }, errorText(send.error)),
        failed && send.maybeDelivered && h('p', { class: 'dim-text' }, '지워도 여기서만 사라져요. 보낸 글은 취소되지 않아요.')),
      failed && RETRYABLE_KINDS.includes(send.error?.kind) && h('button', {
        class: 'btn composer-small', type: 'button', testid: 'outbox-retry', on: { click: () => outbox.retry(send.id) },
      }, '다시 보내기'),
      failed && h('button', {
        class: 'btn composer-small', type: 'button', testid: 'outbox-discard', on: { click: () => outbox.discard(send.id) },
      }, '지우기')));
}

export function mountComposer(root, { store, session, outbox }) {
  let epoch = store.get().epoch;
  let topicId = null;       // 지금 입력칸에 담긴 글의 주제
  let topic = null;         // 다른 프로젝트 목록을 보는 동안에도 열린 주제의 정보를 기억한다
  let composing = false;
  let leftover = false;     // 조합 중에 보냈다. 늦게 확정된 글자가 다음 글에 들어오면 버린다
  let pickerOpen = false;
  let shownSends = null;
  let shownPicker = '';
  const items = new Map();  // 보내기 id → {send, node}

  const list = h('ul', { class: 'composer-outbox', hidden: true });
  const picker = h('div', { class: 'composer-picker', role: 'group', 'aria-label': '받는 직원 고르기', hidden: true });
  const meta = h('div', { class: 'composer-meta' });
  const hint = h('p', { class: 'composer-hint', role: 'status' });
  const input = h('textarea', {
    class: 'composer-input', testid: 'composer-input', rows: 1, placeholder: '메시지 입력', 'aria-label': '메시지',
    enterkeyhint: 'enter',
  });
  const sendButton = h('button', { class: 'btn btn-primary composer-send', type: 'button', testid: 'composer-send' }, '보내기');
  const panel = h('div', { class: 'composer', hidden: true },
    list, picker, h('div', { class: 'composer-info' }, meta, hint), h('div', { class: 'composer-bar' }, input, sendButton));
  root.replaceChildren(panel);

  const draftOf = (state) => state.drafts[topicId] || EMPTY_DRAFT;

  function fit() {
    input.style.setProperty('height', 'auto');
    const border = input.offsetHeight - input.clientHeight;
    if (input.scrollHeight) input.style.setProperty('height', `${input.scrollHeight + border}px`);
  }

  function setText(text) {
    input.value = text;
    fit();
  }

  function saveDraft(change) {
    if (topicId !== null && store.get().epoch === epoch) {
      session.setDraft(topicId, { ...draftOf(store.get()), ...change });
    }
    render();
  }

  /** 조합 중인 글자를 확정한다. 같은 동작 안에서 초점을 돌려줘 키보드는 닫히지 않는다. */
  function commitComposition() {
    if (!composing) return;
    input.blur();
    input.focus({ preventScroll: true });
    composing = false;
    leftover = true;
  }

  function submit() {
    render(); // 알림은 한 프레임 늦다. 그 사이 주제나 사용자가 바뀌었으면 먼저 맞춘다.
    if (topicId === null) return;
    commitComposition();
    const state = store.get();
    const text = input.value;
    const recipients = recipientsOf(state, topic, draftOf(state));
    if (!text.trim() || countChars(text) > LIMITS.sendTextChars || recipients.missing) return;
    outbox.send(topicId, { text, to: [...recipients.to] });
    pickerOpen = false;
    setText('');
    saveDraft({ text: '', to: [] });
  }

  function choose(profiles) {
    pickerOpen = true; // 여러 명을 이어서 고를 수 있게 열어 둔다.
    saveDraft({ to: profiles });
  }

  function renderSends(state) {
    if (state.sends === shownSends) return;
    shownSends = state.sends;
    const mine = state.sends.filter((send) => send.topicId === topicId);
    const added = mine.some((send) => !items.has(send.id));
    const scrollTop = list.scrollTop;
    for (const id of [...items.keys()]) if (!mine.some((send) => send.id === id)) items.delete(id);
    for (const send of mine) {
      if (items.get(send.id)?.send !== send) items.set(send.id, { send, node: outboxItem(send, outbox) });
    }
    list.replaceChildren(...mine.map((send) => items.get(send.id).node));
    list.hidden = !mine.length;
    list.scrollTop = added ? list.scrollHeight : scrollTop;
  }

  function renderRecipients({ known, members, to, defaultName, missing }) {
    const open = members.length > 1 && (pickerOpen || missing);
    const key = JSON.stringify([known, members.map((member) => [member.profile, member.display_name]), to, defaultName, open]);
    if (key === shownPicker) return;
    shownPicker = key;

    const names = members.filter((member) => to.includes(member.profile)).map((member) => member.display_name);
    const label = names.length ? names.join(', ') : defaultName ? `기본: ${defaultName}` : '받는 직원 고르기';
    if (!members.length) meta.replaceChildren();
    else if (members.length === 1) {
      meta.replaceChildren(h('span', { class: 'composer-name', testid: 'recipient' }, `받는 직원 ${members[0].display_name}`));
    } else {
      meta.replaceChildren(h('button', {
        class: 'composer-recipient', type: 'button', testid: 'recipient', 'aria-expanded': String(open),
        'aria-label': `받는 직원 ${label}`, on: { click: () => { pickerOpen = !open; render(); } },
      }, h('span', { class: 'composer-pill' }, h('span', { class: 'composer-pill-text' }, label),
        h('span', { 'aria-hidden': 'true' }, open ? '▾' : '▴'))));
    }

    picker.hidden = !open;
    const chip = (name, pressed, profiles, data) => h('button', {
      class: 'composer-chip', type: 'button', testid: 'recipient-option', data, 'aria-pressed': String(pressed),
      on: { click: () => choose(profiles) },
    }, name);
    picker.replaceChildren(...(open ? [
      defaultName && chip(`기본: ${defaultName}`, !to.length, [], { profile: '' }),
      ...members.map(({ profile, display_name: name }) => {
        const on = to.includes(profile);
        return chip(name, on, on ? to.filter((item) => item !== profile) : [...to, profile], { profile });
      }),
    ].filter(Boolean) : []));
  }

  function hintFor(text, recipients) {
    const count = countChars(text);
    if (count > LIMITS.sendTextChars) {
      return `${LIMITS.sendTextChars.toLocaleString('ko')}자까지 보낼 수 있어요. 지금 ${count.toLocaleString('ko')}자예요.`;
    }
    if (topic?.archived) return '보관된 주제에는 보낼 수 없어요.';
    if (recipients.known && !recipients.members.length) return '이 프로젝트에 받을 직원이 없어요.';
    return recipients.missing ? '받을 직원을 골라 주세요.' : '';
  }

  function render() {
    const state = store.get();
    if (state.epoch !== epoch || state.topicId !== topicId) {
      if (state.epoch !== epoch) topicId = null; // 이전 사용자의 조합 중 글자가 새 초안에 저장되지 않게 먼저 끊는다.
      const unfinished = composing;
      composing = false;
      if (unfinished) input.blur(); // 확정된 글자는 아직 이전 주제의 초안으로 들어간다.
      leftover = false;
      epoch = state.epoch;
      topicId = state.topicId;
      topic = null;
      pickerOpen = false;
      shownSends = null;
      items.clear();
      panel.hidden = topicId === null;
      setText(draftOf(store.get()).text);
    }
    if (topicId === null) {
      list.replaceChildren();
      return;
    }
    topic = state.topics.items.find((item) => item.id === topicId) || topic;
    const recipients = recipientsOf(state, topic, draftOf(store.get()));
    renderSends(state);
    renderRecipients(recipients);
    const reason = hintFor(input.value, recipients);
    if (hint.textContent !== reason) hint.textContent = reason;
    sendButton.disabled = Boolean(reason) || !input.value.trim();
  }

  input.addEventListener('compositionstart', () => { composing = true; leftover = false; });
  input.addEventListener('compositionend', () => { composing = false; });
  input.addEventListener('input', (event) => {
    const late = leftover && /composition/i.test(event.inputType || '');
    leftover = false;
    if (late) setText('');
    fit();
    saveDraft({ text: input.value });
  });
  input.addEventListener('keydown', (event) => {
    if (event.key !== 'Enter' || !(event.metaKey || event.ctrlKey)) return;
    if (event.isComposing || composing || event.keyCode === 229) return;
    event.preventDefault();
    if (!event.repeat) submit();
  });
  sendButton.addEventListener('click', submit);

  // 버튼을 눌러도 입력칸의 초점과 키보드를 유지한다. 대기 글의 본문은 골라 복사할 수 있게 둔다.
  const keepFocus = (event) => {
    if (event.target !== input && !event.target.closest?.('.composer-item-text')) event.preventDefault();
  };
  panel.addEventListener('pointerdown', keepFocus);
  panel.addEventListener('mousedown', keepFocus);
  window.addEventListener('resize', fit);

  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    window.removeEventListener('resize', fit);
    root.replaceChildren();
  };
}
