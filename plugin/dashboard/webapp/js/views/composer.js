// 입력 카드: 글, 받는 직원, 더하기 목록(첨부·지난 글), 모델·추론과 사용량, 보내기와 정지, 보내는 중인 글.
// textarea는 한 번만 만든다(다시 만들면 한글 조합이 깨진다).
import { parseCommand } from '../commands.js';
import { LIMITS, errorText } from '../contract.js';
import { bindSend, h, icon, setText } from '../dom.js';
import { countChars, draftKey, hasContent, isEditable } from '../newtopic.js';
import { canRetry } from '../outbox.js';
import { bindComposerSwipe } from '../swipe.js';
import { mountStrip } from './attachments.js';
import { createMenu } from './menu.js';
import { mountTopicStart } from './newtopic.js';
import { mountSettingChips } from './settings.js';

const STOP_GUARD_MS = 500;
const LONG_PRESS_MS = 450;
const PLUS_MIN_PX = 120; // 카드 위에 더하기 목록이 두 줄 반도 못 들어가면 카드를 덮고 띄운다
const HISTORY_MAX = 50;
const CHAT_HINT = '이어서 대화하기'; // 폰에서 이어 쓰는 쪽을 부르는 이름. 새 주제 쪽은 'New topic'이다
const EMPTY_DRAFT = Object.freeze({ text: '', to: Object.freeze([]) });
const NOBODY = Object.freeze({ known: false, members: [], mentioned: [], unknown: [], chosen: [], to: [], fallback: null, missing: false, profile: null, title: '' });

const nameOf = (member) => member.display_name || member.profile;

// -- 순수한 계산 ---------------------------------------------------------------------------------------------------

/** `아틀라스에게`처럼 이름 뒤에 한글 조사가 붙어도 같은 직원이다. 영문·숫자가 이어지면 다른 이름이다. */
function memberNamed(token, members) {
  const word = token.toLowerCase();
  let best = null;
  let length = 0;
  for (const member of members) {
    for (const name of [member.profile, member.display_name]) {
      if (!name || name.length <= length || !word.startsWith(name.toLowerCase())) continue;
      if (/^[a-z0-9_-]/.test(word.slice(name.length))) continue;
      best = member;
      length = name.length;
    }
  }
  return best;
}

/** 본문의 @이름(맥 RecipientResolver). @는 글 맨 앞이나 공백 바로 뒤에 있을 때만 부르는 말이다. */
export function mentionsIn(text, members) {
  const profiles = new Set();
  const unknown = new Set();
  for (const [, token] of text.matchAll(/(?:^|\s)@([^\s,.;:!?()[\]{}<>"']+)/g)) {
    const member = memberNamed(token, members);
    if (member) profiles.add(member.profile);
    else unknown.add(token);
  }
  return { profiles: [...profiles], unknown: [...unknown] };
}

/**
 * 받는 직원. 고른 직원과 본문의 @직원을 합치고, 없으면 서버의 기본 받는 직원에게 간다(to가 빈 배열).
 * known이 false면 목록에서 주제를 찾지 못한 것이라 서버 규칙에 맡긴다.
 */
export function recipientsOf(state, topic, { text, to: picked }) {
  const project = topic && state.projects.find((item) => item.id === topic.project_id);
  if (!project) return { ...NOBODY, chosen: [...picked], to: [...picked], profile: picked[0] ?? null };
  const members = project.members || [];
  const { profiles: mentioned, unknown } = mentionsIn(text, members);
  const isMember = (profile) => members.some((member) => member.profile === profile);
  const chosen = [...new Set([...picked.filter(isMember), ...mentioned])];
  const fallback = members.find((member) => member.profile === topic.default_recipient?.profile) ?? null;
  const to = !chosen.length && !fallback && members.length === 1 ? [members[0].profile] : chosen;
  const receivers = to.length ? to.map((profile) => members.find((member) => member.profile === profile)) : [fallback].filter(Boolean);
  return {
    known: true, members, mentioned, unknown, chosen, to, fallback, missing: !receivers.length,
    profile: receivers[0]?.profile ?? null, title: receivers.map(nameOf).join(', '),
  };
}

/** 헤드를 해제해 남은 관제실. 지난 대화만 읽는다. */
const isHeadless = (topic, head) => head.state === 'missing' && topic?.project_id === head.projectId;

// 서랍에서 둘러보는 프로젝트가 아니라 열린 대화의 프로젝트에만 새 주제를 만든다.
export function startProject(state, topic) {
  if (!topic || topic.id !== state.topicId || topic.archived || topic.origin?.kind === 'customer') return null;
  const project = state.projects.find((item) => item.id === topic.project_id);
  if (!project || isHeadless(topic, state.head) || (project.kind === 'head' && state.head.state !== 'ready')) return null;
  return project.id;
}

export function placeholderFor(topic, { known, missing, title }, head, isPhone = false) {
  if (topic?.archived) return '보관된 주제예요';
  if (isHeadless(topic, head)) return '헤드가 지정되지 않아 보낼 수 없어요 · 지난 대화는 볼 수 있어요';
  if (missing) return '받을 직원이 없어요 · @직원으로 지정하세요';
  if (isPhone) return CHAT_HINT;
  return `${known ? `${title}에게 ` : ''}메시지`;
}

/** 보낼 수 없는 이유. 없으면 빈 글. owner는 이 초안을 쓰기 시작할 때의 헤드다. */
export function blockReason({ text, topic, recipients, head, owner = null }) {
  const count = countChars(text);
  if (count > LIMITS.sendTextChars) {
    return `${LIMITS.sendTextChars.toLocaleString('ko')}자까지 보낼 수 있어요. 지금 ${count.toLocaleString('ko')}자예요.`;
  }
  if (topic?.archived) return text ? '보관된 주제에는 보낼 수 없어요.' : '';
  if (isHeadless(topic, head)) return '헤드가 없어 관제실은 읽기 전용이에요';
  const isHeadTopic = topic && topic.project_id === head.projectId;
  if (isHeadTopic && owner && head.profile && owner !== head.profile && recipients.chosen.join() !== head.profile) {
    return `헤드가 바뀌었어요. 이 초안을 보내려면 @${head.profile}로 받는 직원을 지정하세요.`;
  }
  if (recipients.unknown.length) return '멤버가 아님';
  return recipients.missing ? '받는 직원 없음' : '';
}

/** 커서 앞에서 직원 이름을 쓰는 중인가. 다 쓰기 전에 '멤버가 아님'을 보이면 글자마다 안내가 깜빡인다. */
export function isTypingMention(text, caret, members) {
  const token = /(?:^|\s)@(\S+)$/.exec(text.slice(0, caret))?.[1].toLowerCase();
  return Boolean(token) && members.some((member) => [member.profile, member.display_name].some((name) => name?.toLowerCase().startsWith(token)));
}

/**
 * 답하는 중에는 글 유무로 동작을 고른다. 첨부 준비 여부는 보내기 활성화에만 쓰인다.
 * 명령은 첨부나 받는 직원과 관계없이 바로 실행한다.
 */
export function sendState({ text, isRunning, isBlocked, isReady, isCommand }) {
  const hasText = text.trim() !== '';
  const canSend = isCommand || (hasText && !isBlocked && isReady);
  const showsStop = isRunning && !hasText;
  return { canSend, showsSend: !showsStop, showsStop, mode: isRunning && !isCommand ? 'queue' : 'send' };
}

/** 이 주제에서 내가 보낸 글. 오래된 것부터, 이어진 같은 글은 하나로. */
export function pastTexts(messages) {
  const texts = [];
  for (const message of messages) {
    const text = message.author_kind === 'user' ? message.text.trim() : '';
    if (text && text !== texts.at(-1)) texts.push(text);
  }
  return texts.slice(-HISTORY_MAX);
}

/** 붙여넣은 것 중 첨부할 파일. 문서에서 복사해 글과 그림이 함께 왔으면 맥처럼 글만 넣는다. */
export function pastedFiles(clipboard) {
  const files = [...(clipboard?.files ?? [])];
  if (files.every((file) => file.type.startsWith('image/')) && clipboard?.getData('text/plain')) return [];
  return files.map((file) => (file.name === 'image.png' ? new File([file], '붙여넣은 이미지.png', { type: file.type }) : file));
}

/**
 * 조합 중에도 글자가 빠지거나 겹치지 않게 입력칸의 글을 바꾼다. field는 textarea다.
 * 조합 중에 코드가 글을 바꾸면 브라우저가 확정된 글자를 늦게 다시 넣기도 한다. 새 조합 없이 온 조합 글자는 버리고 바꾼 글로 되돌린다.
 */
export function createTyping(field) {
  let composing = false;
  let settled = null; // {text, caret} 조합을 끊은 뒤 있어야 할 글

  function write(text, caret = null) {
    field.value = text;
    if (caret !== null) field.setSelectionRange(caret, caret);
    if (settled) settled = { text, caret };
  }

  /** 조합 중인 글자를 확정한다. 같은 동작 안에서 초점을 돌려주면 키보드는 닫히지 않는다. */
  function commit({ keepsFocus = true } = {}) {
    if (!composing) return;
    field.blur();
    if (keepsFocus) field.focus({ preventScroll: true });
    composing = false;
    settled = { text: field.value, caret: field.selectionStart };
  }

  return {
    write,
    commit,
    get composing() { return composing; },
    start() {
      composing = true;
      settled = null;
    },
    end() { composing = false; },
    input(inputType) {
      if (settled && /composition/i.test(inputType || '')) write(settled.text, settled.caret);
      else settled = null;
    },
    /** 고른 범위를 바꾸고 커서를 그 뒤에 둔다. */
    replace([start, end], text, keepsFocus = true) {
      const before = field.value.length;
      commit({ keepsFocus });
      const { value } = field;
      write(value.slice(0, start) + text + value.slice(end + value.length - before), start + text.length);
    },
  };
}

// -- 화면 ----------------------------------------------------------------------------------------------------------

function outboxItem(send, outbox, previous) {
  const failed = send.state === 'failed';
  const count = send.attachments?.length;
  return h('li', { class: 'composer-item', testid: 'outbox-item', data: { state: send.state } },
    previous && h('p', { class: 'composer-item-note' }, '이전 대화 전송 실패 · 다시 보내면 이전 대화로 전송됩니다.'),
    previous || send.maybeDelivered ? null : h('p', { class: 'composer-item-text' }, send.text),
    h('div', { class: 'composer-item-row' },
      h('div', { class: 'composer-item-state', role: 'status' },
        send.maybeDelivered && h('p', { class: 'composer-item-note' }, '전달 확인 중'),
        !send.maybeDelivered && !failed && h('p', { class: 'composer-item-note' }, '보내는 중…'),
        failed && h('p', { class: 'error-text' }, errorText(send.error)),
        failed && send.maybeDelivered && h('p', { class: 'composer-item-note' }, '지워도 여기서만 사라져요. 보낸 글은 취소되지 않아요.'),
        failed && send.isOnce && !send.maybeDelivered && h('p', { class: 'composer-item-note' }, '지운 뒤 카드의 버튼을 다시 눌러 주세요.'),
        count > 0 && !send.maybeDelivered && h('p', { class: 'composer-item-note' }, `첨부 ${count}개`)),
      canRetry(send) && h('button', {
        class: 'btn composer-small', type: 'button', testid: 'outbox-retry', on: { click: () => outbox.retry(send.id) },
      }, '다시 보내기'),
      failed && h('button', {
        class: 'btn composer-small', type: 'button', testid: 'outbox-discard', on: { click: () => outbox.discard(send.id) },
      }, '지우기')));
}

const setAttr = (node, name, value) => { if (node.getAttribute(name) !== value) node.setAttribute(name, value); };

export function mountComposer(root, deps) {
  const { store, session, outbox, attach, commands, ui } = deps;
  let epoch = store.get().epoch;
  let topicId = null;       // 지금 입력칸에 담긴 글의 주제
  let topic = null;         // 다른 프로젝트 목록을 보는 동안에도 열린 주제의 정보를 기억한다
  let view = null;          // 지금 보이는 것의 계산 결과
  let recalled = 0;         // 불러온 지난 글의 차례. 1이 가장 최근, 0이면 보고 있지 않다
  let popup = null;         // 열린 것 하나: 'picker'(받는 직원), 'steer'(끼워 넣기), 'plus'(더하기 목록)
  let beforePlus = null;    // 더하기 목록을 열 때 초점이 있던 곳
  let pointed = false;      // 마지막에 더하기 버튼을 손가락이나 마우스로 눌렀다
  let stopping = null;    // 멈추기를 요청한 주제
  let holdTimer = null;
  let stopAfter = 0;
  let press = null;
  let seen = [];
  let shownSends = null;
  const previousSends = new Set();
  let shownMembers = null;
  let shownMenu = [];
  const items = new Map();  // 보내기 id → {send, node}
  const chips = new Map();  // 직원 → 고르기 버튼. ''는 기본 받는 직원
  const owners = new Map(); // 주제 → 초안을 쓰기 시작할 때의 헤드

  const list = h('ul', { class: 'composer-outbox', hidden: true });
  const notice = h('p', { class: 'composer-notice', testid: 'composer-notice', role: 'status' });
  const only = h('span', { class: 'sr-only', testid: 'recipient', hidden: true });
  const pillText = h('span', { class: 'composer-pill-text' });
  const pill = h('button', {
    class: 'composer-pill press tap', type: 'button', testid: 'recipient', hidden: true,
    on: { click: () => show(popup === 'picker' || view.recipients.missing ? null : 'picker') },
  }, h('span', { class: 'composer-pill-label' }, '받는 직원'), pillText, icon('chevron-down'));
  const picker = h('div', { class: 'composer-picker', role: 'group', 'aria-label': '받는 직원 고르기', hidden: true });
  const stripRoot = h('div', { class: 'composer-strip' });
  const input = h('textarea', { class: 'composer-input', testid: 'composer-input', rows: 1, 'aria-label': '메시지 입력', enterkeyhint: 'enter' });
  const field = h('div', { class: 'composer-field' }, input);
  const plusButton = h('button', {
    class: 'composer-plus press tap', type: 'button', testid: 'composer-plus', 'aria-label': '더하기', 'aria-haspopup': 'menu', 'aria-expanded': 'false',
    on: { click: togglePlus },
  }, icon('plus'));
  const attachButton = h('button', {
    class: 'composer-plus-item press-row', type: 'button', role: 'menuitem', tabindex: '-1', testid: 'composer-attach', on: { click: () => strip.pick() },
  }, icon('attach'), h('span', { class: 'composer-plus-name' }, '파일 첨부'));
  const recallButton = h('button', {
    class: 'composer-plus-item press-row', type: 'button', role: 'menuitem', tabindex: '-1', testid: 'composer-recall', on: { click: recall },
  }, icon('history'), h('span', { class: 'composer-plus-name' }, '지난 글 불러오기'));
  const plusList = h('div', { class: 'composer-plus-list', role: 'menu', 'aria-label': '더하기', hidden: true, on: { click: chosen } }, attachButton, recallButton);
  const plusSize = new ResizeObserver(placePlus);
  const settingsRoot = h('div', { class: 'composer-settings' });
  const steerButton = h('button', {
    class: 'composer-steer press', type: 'button', testid: 'composer-steer', hidden: true,
  }, h('span', {}, '지금 끼워 넣기'), h('span', { class: 'composer-steer-note' }, '현재 답에 반영되지 않을 수 있어요'));
  const action = h('button', { class: 'composer-round composer-action press tap', type: 'button' }, icon('send'), icon('stop'));
  const actions = h('div', { class: 'composer-actions' }, steerButton, action);
  const people = h('div', { class: 'composer-chat-people' }, pill);
  const card = h('div', { class: 'composer-face' }, notice, only, people, picker, h('div', {}, stripRoot, field),
    h('div', { class: 'composer-row' }, plusButton, plusList, settingsRoot, actions));
  const sideButton = (side, title) => h('button', {
    type: 'button', data: { side }, on: { click: () => switchTo(side) },
  }, title);
  const fresh = sideButton('new', 'New topic');
  const chat = sideButton('chat', 'Chat');
  const sides = h('div', { class: 'composer-sides', role: 'group', 'aria-label': '입력창 전환' }, fresh, chat);
  const phone = globalThis.matchMedia?.('(max-width: 560px), (pointer: coarse) and (orientation: landscape) and (max-height: 520px)');
  // 폰에서는 밀어서 바꾼다. 화면 읽기로는 밀 수 없어 보이지 않는 단추를 남긴다. 자판의 초점은 받지 않는다.
  const flip = h('button', { type: 'button', class: 'sr-only composer-spoken', testid: 'composer-switch', tabindex: '-1', hidden: true,
    on: { click: () => switchTo(inline ? 'chat' : 'new') } });
  const start = h('div', { hidden: true });
  const frame = h('div', { class: 'composer-card' }, sides, card, start);
  const announcement = h('span', { class: 'sr-only', role: 'status' });
  const panel = h('div', { class: 'composer', hidden: true, role: 'group', 'aria-label': '메시지 작성', tabindex: '-1' },
    list, flip, frame, announcement);
  root.replaceChildren(panel);

  const typing = createTyping(input);
  const draftOf = (state) => state.drafts[topicId] || EMPTY_DRAFT;
  const positions = new WeakMap();
  let inline = null;
  let swipe = null;

  function swipeState() {
    const state = store.get();
    const project = startProject(state, topic);
    // state.drawer는 닫히기 시작할 때 비워진다. 판이 다 들어갈 때까지는 서랍의 것이다.
    const drawer = state.drawer || document.querySelector('.drawer[data-shown]');
    return {
      key: inline ?? topicId,
      blocked: state.epoch !== epoch || state.topicId !== topicId || state.sheet || drawer || state.confirm ||
        state.artifact || state.secureScreen || typing.composing || inline?.isComposing(),
      locked: !project || state.starts[project]?.state === 'sending' ||
        state.sends.some((item) => item.topicId === topicId && item.state === 'sending'),
    };
  }

  function previewSide() {
    if (inline) {
      const copy = card.cloneNode(true);
      // cloneNode는 canvas의 픽셀을 복사하지 않는다.
      const photos = card.querySelectorAll('canvas.attach-thumb');
      copy.querySelectorAll('canvas.attach-thumb').forEach((canvas, index) => {
        canvas.getContext('2d').drawImage(photos[index], 0, 0);
      });
      return copy;
    }
    const body = document.createElement('div');
    const preview = { preview: true, isPhone: () => true };
    mountTopicStart(body, { projectId: startProject(store.get(), topic), inline: preview }, deps);
    const { secret, slot } = preview.rows;
    if (panel.classList.contains('composer-solo')) slot.append(secret);
    return body.firstElementChild;
  }

  function leaveStart() {
    if (!inline) return;
    inline.destroy();
    inline = null;
    start.replaceChildren();
    start.hidden = true;
    card.hidden = false;
  }

  function switchTo(side) {
    const state = store.get();
    const projectId = startProject(state, topic);
    if (!projectId || state.sheet || state.epoch !== epoch || typing.composing || inline?.isComposing()) return;
    const compact = phone?.matches;
    if (compact && swipeState().locked) {
      setText(announcement, '전송 중에는 입력창을 바꿀 수 없어요.');
      return;
    }
    const previous = inline ? start.querySelector('textarea') : input;
    const focusEditor = !compact || document.activeElement === previous;
    if ((side === 'new') === Boolean(inline)) {
      previous.focus({ preventScroll: true });
      return;
    }
    const draft = state.drafts[inline ? draftKey(projectId) : topicId];
    if (compact && draft) positions.set(draft, [previous.selectionStart, previous.selectionEnd, previous.scrollTop]);
    if (side === 'chat') {
      leaveStart();
      if (focusEditor) input.focus({ preventScroll: true });
    } else {
      popup = null;
      release();
      menu.close();
      card.hidden = true;
      start.hidden = false;
      const face = {
        anchor: frame,
        focusTarget: panel,
        focusEditor,
        isPhone: () => Boolean(phone?.matches),
        current: () => {
          const now = store.get();
          const open = now.topics.items.find((item) => item.id === topicId) || session.currentTopic() || topic;
          return inline === face && now.epoch === epoch && !now.sheet && startProject(now, open) === projectId;
        },
        close: () => switchTo('chat'),
      };
      inline = face;
      face.destroy = mountTopicStart(start, { projectId, inline: face }, deps);
    }
    render();
    if (compact) {
      const editor = inline ? start.querySelector('textarea') : input;
      const saved = positions.get(state.drafts[inline ? draftKey(projectId) : topicId]);
      if (saved) {
        editor.setSelectionRange(saved[0], saved[1]);
        editor.scrollTop = saved[2];
      }
      setText(announcement, inline ? 'New topic, 새 주제 시작' : CHAT_HINT);
    } else if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
      const target = inline ? start.firstChild : card;
      target.animate?.([{ transform: `perspective(1050px) rotateX(${inline ? -85 : 85}deg)`, opacity: 0.3 },
        { transform: 'none', opacity: 1 }], { duration: 160, easing: 'ease-out' });
    }
  }

  function renderSides(state) {
    const projectId = startProject(state, topic);
    if (!projectId || state.sheet?.name === 'newtopic') leaveStart();
    const compact = projectId && phone?.matches;
    if (phone?.matches) frame.dataset.swipe = 'off';
    else delete frame.dataset.swipe;
    sides.hidden = !projectId || compact;
    panel.dataset.side = !projectId ? '' : inline ? 'new' : 'chat';
    const many = state.projects.find((item) => item.id === projectId)?.members?.length > 1;
    panel.classList.toggle('composer-compact', Boolean(compact));
    panel.classList.toggle('composer-solo', Boolean(compact && !many));
    const rows = inline?.rows ?? { people };
    // 직원이 한 명이면 받는 직원 줄이 없다. 시크릿도 아래 도구 줄에 둔다.
    if (rows.secret) {
      const place = compact && !many ? rows.slot : rows.people;
      if (rows.secret.parentNode !== place) place.append(rows.secret);
    }
    flip.hidden = !compact;
    if (!projectId) return;
    const hasNew = hasContent(state, projectId);
    const hasChat = draftOf(state).text || state.uploads[topicId]?.length;
    if (compact) setText(flip, `${inline ? `${CHAT_HINT}로` : 'New topic으로'} 전환${(inline ? hasChat : hasNew) ? ', 초안 있음' : ''}`);
    const mark = (button, selected, saved, label) => {
      setAttr(button, 'aria-pressed', String(selected));
      setAttr(button, 'aria-label', label + (!selected && saved ? ', 초안 있음' : ''));
    };
    mark(fresh, Boolean(inline), hasNew, 'New topic, 새 주제 시작');
    mark(chat, !inline, hasChat, 'Chat, 현재 주제에 이어 쓰기');
  }

  function noteOwner(state) {
    if (!draftOf(state).text && !state.uploads[topicId]?.length) owners.delete(topicId);
    else if (!owners.has(topicId) && topic?.project_id === state.head.projectId && state.head.profile) owners.set(topicId, state.head.profile);
  }

  function saveDraft(change) {
    if (topicId !== null && store.get().epoch === epoch) session.setDraft(topicId, { ...draftOf(store.get()), ...change });
    render();
  }

  /** 입력칸의 글을 코드로 바꾼 뒤 초안과 화면을 맞춘다. */
  function edit(change, past = 0) {
    if (topicId === null) return;
    change();
    recalled = past;
    saveDraft({ text: input.value });
  }

  function insert(range, text, dismiss = false) {
    edit(() => typing.replace(range, text, !dismiss));
    (dismiss ? panel : input).focus({ preventScroll: true });
  }

  function setInput(text, past) {
    edit(() => {
      typing.commit();
      typing.write(text);
    }, past);
  }

  /** 지난 글을 하나씩 거슬러 간다. 끝까지 가면 빈 칸으로 돌아온다. */
  function recall() {
    const texts = pastTexts(store.get().chat.items);
    const next = recalled < texts.length ? recalled + 1 : 0;
    setInput(next ? texts[texts.length - next] : '', next);
  }

  /** 복사와 통화는 누른 그 순간에 시작해야 하므로 기다리지 않고 바로 부른다. */
  const runCommand = (name, arg) => commands.run(name, arg, { topicId, profile: view.recipients.profile });

  function submit(mode, touch = false) {
    if (inline || follow()) return; // 알림은 한 프레임 늦다. 그 사이 주제나 사용자가 바뀌었으면 보던 글이 아니다.
    const restore = touch && typing.composing && document.activeElement === input;
    typing.commit({ keepsFocus: !touch });
    render();
    if (topicId === null || !view.canSend) {
      if (restore) input.focus({ preventScroll: true });
      return;
    }
    const { text, command, recipients } = view;
    if (view.mode === 'queue' && topic?.origin?.kind !== 'customer') mode = 'steer';
    popup = null;
    if (touch) panel.focus({ preventScroll: true });
    if (command) {
      setInput('');
      return runCommand(command.name, command.arg);
    }
    outbox.send(topicId, { text: text.trim(), to: [...recipients.to], attachments: attach.take(topicId), mode, offers: topic?.offers });
    recalled = 0;
    typing.write('');
    saveDraft({ text: '', to: [] });
  }

  async function stop() {
    if (inline || follow()) return;
    const target = topicId;
    stopping = target;
    render();
    const { ok, error } = await session.interrupt(target);
    if (stopping === target) stopping = null;
    render();
    if (!ok && error) ui.toast(`중지하지 못했어요: ${errorText(error)}`, { tone: 'error' });
  }

  function choose(profile) {
    const { to } = draftOf(store.get());
    popup = 'picker'; // 여러 명을 이어서 고를 수 있게 열어 둔다.
    saveDraft({ to: profile === '' ? [] : to.includes(profile) ? to.filter((item) => item !== profile) : [...to, profile] });
  }

  function openSteer() {
    if (view?.mode === 'queue' && view.canSend) show('steer');
  }

  function show(name) {
    popup = name;
    render();
  }

  // -- 더하기 목록 --

  /**
   * 손가락이나 마우스로 열면 초점은 입력칸에 남는다. 키보드로 열면 첫 줄로 간다. pointerdown을 막은 누름은
   * click의 detail이 0이기도 해서 앞서 누른 것이 있었는지로 가른다.
   */
  function togglePlus() {
    show(popup === 'plus' ? null : 'plus');
    if (popup === 'plus' && !pointed) movePlus(1);
    pointed = false;
  }

  function movePlus(step) {
    const rows = [...plusList.children].filter((row) => !row.disabled);
    const at = rows.indexOf(document.activeElement);
    rows[at < 0 ? (step > 0 ? 0 : rows.length - 1) : (at + step + rows.length) % rows.length]?.focus();
  }

  /** 고르면 닫는다. 지난 글은 이어 눌러 더 앞의 글로 가므로 열어 둔다. 줄의 일은 여기보다 먼저 끝난다. */
  function chosen({ target }) {
    if (target !== plusList && !recallButton.contains(target)) show(null);
  }

  /** 목록이 화면 위로 넘치지 않게 딛고 선 자리를 알린다. 크기가 바뀔 때만, 배치가 끝난 뒤 그리기 전에 불린다. */
  function placePlus() {
    const { top } = document.getElementById('app').getBoundingClientRect();
    const box = frame.getBoundingClientRect();
    const stand = (edge) => plusList.style.setProperty('--plus-edge', `${edge - top}px`);
    stand(box.top);
    const isLow = parseFloat(getComputedStyle(plusList).maxHeight) < PLUS_MIN_PX;
    if (isLow) stand(box.bottom);
    plusList.toggleAttribute('data-low', isLow);
  }

  function plusKey(event) {
    const { key } = event;
    if (key === 'Tab') return show(null); // 초점이 제자리로 돌아온 뒤 다음 버튼으로 간다.
    if (key !== 'Escape' && key !== 'ArrowDown' && key !== 'ArrowUp') return;
    event.preventDefault();
    event.stopPropagation();
    if (key === 'Escape') show(null);
    else movePlus(key === 'ArrowDown' ? 1 : -1);
  }

  // -- 그리기 --

  function renderSends(state) {
    if (state.sends === shownSends) return;
    shownSends = state.sends;
    for (const id of previousSends) if (!state.sends.some(send => send.id === id)) previousSends.delete(id);
    const mine = state.sends.filter(send => send.topicId === topicId || (previousSends.has(send.id) && send.state === 'failed'));
    const added = mine.some((send) => !items.has(send.id));
    if (!mine.length && !items.size) return;
    const scrollTop = list.scrollTop;
    for (const id of [...items.keys()]) if (!mine.some((send) => send.id === id)) items.delete(id);
    for (const send of mine) {
      const previous = send.topicId !== topicId;
      const cached = items.get(send.id);
      if (cached?.send !== send || cached.previous !== previous) {
        items.set(send.id, { send, previous, node: outboxItem(send, outbox, previous) });
      }
    }
    list.replaceChildren(...mine.map((send) => items.get(send.id).node));
    list.hidden = !mine.length;
    list.scrollTop = added ? list.scrollHeight : scrollTop;
  }

  /** 맥은 받는 직원을 안내 글로만 알린다. 직원이 여럿인 프로젝트에서만 고르는 버튼을 더 보인다. */
  function renderRecipients({ members, mentioned, to, fallback, missing, title }) {
    const isMany = members.length > 1;
    const isOpen = isMany && (popup === 'picker' || missing);
    only.hidden = isMany || !title;
    setText(only, isMany || !title ? '' : `받는 직원 ${title}`);
    pill.hidden = !isMany;
    setText(pillText, isMany ? title || '고르기' : '');
    setAttr(pill, 'aria-expanded', String(isOpen));
    picker.hidden = !isOpen;
    if (members !== shownMembers || chips.has('') !== Boolean(fallback)) {
      shownMembers = members;
      chips.clear();
      const chip = (profile, name) => chips.set(profile, h('button', {
        class: 'composer-chip', type: 'button', testid: 'recipient-option', data: { profile }, on: { click: () => choose(profile) },
      }, name));
      if (fallback) chip('', `기본: ${nameOf(fallback)}`);
      if (isMany) for (const member of members) chip(member.profile, nameOf(member));
      picker.replaceChildren(...chips.values());
    }
    for (const [profile, node] of chips) {
      setAttr(node, 'aria-pressed', String(profile === '' ? !to.length : to.includes(profile)));
      node.disabled = mentioned.includes(profile); // 본문의 @직원은 글에서 지운다.
    }
  }

  function renderMenu(state) {
    const now = [topicId, input.value, input.selectionStart, view.recipients.members, view.recipients.profile, state.skills];
    if (now.every((value, index) => value === shownMenu[index])) return;
    shownMenu = now;
    if (popup !== 'plus') menu.update();
  }

  function renderPlus() {
    const isOpen = popup === 'plus';
    if (isOpen !== plusList.hidden) return;
    if (isOpen) {
      beforePlus = document.activeElement;
      menu.close();
      plusSize.observe(frame);
      plusSize.observe(document.getElementById('app'));
    } else {
      plusSize.disconnect();
      if (plusList.contains(document.activeElement)) beforePlus?.focus({ preventScroll: true });
    }
    plusList.hidden = !isOpen;
    setAttr(plusButton, 'aria-expanded', String(isOpen));
  }

  /** 열린 주제나 사용자가 바뀌었으면 입력칸을 그 주제의 초안으로 바꾼다. @returns {boolean} 바뀌었는지 */
  function follow(source) {
    const state = store.get();
    if (state.epoch === epoch && state.topicId === topicId) return false;
    swipe?.cancel();
    // 새 주제 응답을 기다리는 동안 다른 곳으로 옮긴 초점은 빼앗지 않는다.
    const keepTyping = inline?.keepTyping && state.epoch === epoch && state.topicId !== null &&
      document.activeElement === start.querySelector('textarea') && !state.drafts[draftKey(topic?.project_id)];
    const continuing = source && source === topicId && state.epoch === epoch;
    if (continuing) {
      for (const send of state.sends) if (send.topicId === source) previousSends.add(send.id);
    } else previousSends.clear();
    // 같은 관제실의 새 주제 작성칸은 프로젝트 소속이다. 편집 중인 노드와 초점을 유지한다.
    if (!continuing || !isEditable(state, topic?.project_id)) leaveStart();
    if (state.epoch !== epoch) {
      topicId = null; // 이전 사용자의 조합 중 글자가 새 초안에 저장되지 않게 먼저 끊는다.
      owners.clear();
    }
    typing.commit({ keepsFocus: false }); // 확정된 글자는 아직 이전 주제의 초안으로 들어간다.
    epoch = state.epoch;
    topicId = state.topicId;
    topic = null;
    recalled = 0;
    popup = null;
    shownSends = null;
    typing.write(draftOf(store.get()).text);
    if (!inline && keepTyping) input.focus({ preventScroll: true });
    return true;
  }

  function look(state) {
    const text = input.value;
    const recipients = recipientsOf(state, topic, { text, to: draftOf(state).to });
    const reason = blockReason({ text, topic, recipients, head: state.head, owner: owners.get(topicId) });
    const isReady = attach.ready(topicId);
    const messages = state.chat.topicId === topicId ? state.chat.items : [];
    const isRunning = messages.some((message) => message.author_kind === 'agent' && message.state === 'streaming');
    const command = parseCommand(text);
    const isTyping = recipients.unknown.length > 0 && isTypingMention(text, input.selectionStart, recipients.members);
    const needsText = !topic?.archived && !text.trim() && isReady && state.uploads[topicId]?.length > 0;
    return {
      text, recipients, command,
      ...sendState({ text, isRunning, isBlocked: reason !== '', isReady, isCommand: command !== null }),
      notice: isTyping || command ? '' : reason || (needsText ? '파일과 함께 보낼 메시지를 입력해 주세요.' : ''),
      isError: reason !== '' && !isHeadless(topic, state.head),
      canAttach: !topic?.archived && !isHeadless(topic, state.head),
      canRecall: !topic?.archived && (recalled > 0 || !text) && messages.some((message) => message.author_kind === 'user' && message.text.trim()),
    };
  }

  function render() {
    follow();
    const state = store.get();
    panel.hidden = topicId === null;
    renderSends(state);
    if (topicId === null) {
      field.dataset.text = '';
      setText(notice, '');
      renderRecipients(NOBODY);
      renderPlus();
      menu?.close();
      return;
    }
    topic = state.topics.items.find((item) => item.id === topicId) || session.currentTopic() || topic;
    renderSides(state);
    noteOwner(state);
    view = look(state);
    if (popup === 'steer' && !(view.mode === 'queue' && view.canSend)) popup = null;

    if (field.dataset.text !== view.text) field.dataset.text = view.text;
    setAttr(input, 'placeholder', placeholderFor(topic, view.recipients, state.head, phone?.matches));
    input.readOnly = Boolean(topic?.archived);
    renderRecipients(view.recipients);
    setText(notice, view.notice);
    notice.classList.toggle('composer-hint', !view.isError);
    attachButton.disabled = !view.canAttach;
    recallButton.disabled = !view.canRecall;
    renderPlus();
    const kind = view.showsStop ? 'stop' : 'send';
    if (action.dataset.action !== kind) {
      if (press) press.cancelled = true;
      if (view.showsStop) stopAfter = performance.now() + STOP_GUARD_MS;
      Object.assign(action.dataset, { action: kind, testid: view.showsStop ? 'composer-stop' : 'composer-send' });
      action.classList.toggle('composer-send', view.showsSend);
      setAttr(action, 'aria-label', view.showsStop ? '정지' : '보내기');
    }
    action.disabled = view.showsStop ? stopping === topicId : !view.canSend;
    action.dataset.mode = view.mode;
    if (view.showsSend && view.mode === 'queue' && topic?.origin?.kind === 'customer') setAttr(action, 'aria-description', '길게 누르면 끼워 넣기');
    else action.removeAttribute('aria-description');
    steerButton.hidden = popup !== 'steer';
    if (menu && !inline) renderMenu(state);
  }

  /** 쓰는 가지가 바뀌었을 때만 그린다. 답이 써지는 동안에는 알림이 프레임마다 온다. */
  function refresh() {
    const { epoch: age, topicId: open, topics, projects, head, drafts, sends, chat, uploads, skills, sheet } = store.get();
    const key = draftKey(topic?.project_id);
    const now = [age, open, topics.items, projects, head, drafts[topicId], sends, chat.items, uploads[topicId], skills,
      drafts[key], uploads[key], sheet];
    if (now.every((value, index) => value === seen[index])) return;
    seen = now;
    render();
  }

  input.addEventListener('compositionstart', typing.start);
  input.addEventListener('compositionend', typing.end);
  input.addEventListener('input', (event) => {
    if (popup === 'plus') popup = null; // 다시 쓰기 시작했다.
    edit(() => typing.input(event.inputType));
  });
  input.addEventListener('keydown', (event) => {
    if (typing.composing || event.isComposing || event.keyCode === 229) return; // 조합 중에는 어떤 키도 가로채지 않는다.
    if (menu.handleKey(event) || event.key !== 'Enter' || !(event.metaKey || event.ctrlKey)) return;
    event.preventDefault();
    if (!event.repeat) submit('queue');
  });
  input.addEventListener('paste', (event) => {
    const files = topicId !== null && view.canAttach ? pastedFiles(event.clipboardData) : [];
    if (!files.length) return;
    event.preventDefault();
    attach.add(topicId, files);
  });
  const caretMoved = () => { if (document.activeElement === input && topicId !== null) renderMenu(store.get()); };
  document.addEventListener('selectionchange', caretMoved);

  const release = () => clearTimeout(holdTimer);
  // 보호 시간 안에 시작한 누름은 손을 늦게 떼어도 무시한다. 버튼의 외관과 초점은 유지한다.
  const guarded = () => view.showsStop && performance.now() < stopAfter;
  function beginPress() {
    release();
    press = { cancelled: guarded(), topicId };
  }
  action.addEventListener('keydown', (event) => {
    if (event.key !== ' ' && event.key !== 'Enter') return;
    if (event.repeat) event.preventDefault();
    else beginPress();
  });
  action.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || !event.isPrimary) return;
    beginPress();
    if (view.showsStop || view.mode !== 'queue') return;
    holdTimer = setTimeout(() => {
      if (!press || press.cancelled || press.topicId !== topicId) return;
      press.cancelled = true;
      openSteer();
    }, LONG_PRESS_MS);
  });
  for (const type of ['pointerup', 'pointercancel', 'pointerleave']) action.addEventListener(type, release);
  bindSend(steerButton, (touch) => submit('steer', touch));
  bindSend(action, (touch) => {
    const started = press;
    press = null;
    if (started && (started.cancelled || started.topicId !== topicId)) return;
    if (view.showsStop) {
      if (!guarded()) stop();
    } else submit('queue', touch);
  });
  action.addEventListener('contextmenu', (event) => {
    event.preventDefault();
    if (press) press.cancelled = true;
    openSteer();
  });
  /** 끼워 넣기와 더하기 목록은 바깥을 누르면 닫힌다. */
  const pressed = ({ target }) => {
    pointed = plusButton.contains(target);
    if (popup === 'steer' && !actions.contains(target)) show(null);
    else if (popup === 'plus' && !plusList.contains(target) && !plusButton.contains(target)) show(null);
  };
  const typed = (event) => {
    pointed = false;
    if (event.isComposing || event.keyCode === 229) return;
    if (popup === 'plus') plusKey(event);
    else if (popup === 'steer' && event.key === 'Escape') show(null);
  };
  // 자판이 내려가며 보내기 자리에 온 대화 글을 두 번째 탭이 선택하지 않게 한다.
  const secondTap = (event) => {
    if (event.detail === 2 && document.activeElement === panel && event.target.closest('.chat-body')) event.preventDefault();
  };
  document.addEventListener('mousedown', secondTap, true);
  document.addEventListener('pointerdown', pressed, true);
  document.addEventListener('keydown', typed, true);

  // 버튼을 눌러도 입력칸의 초점과 키보드를 유지한다. 대기 글의 본문은 골라 복사할 수 있게 둔다.
  const keepFocus = (event) => {
    if (!event.target.closest?.('textarea, .composer-item-text') && event.target !== input) event.preventDefault();
  };
  panel.addEventListener('pointerdown', keepFocus);
  panel.addEventListener('mousedown', keepFocus);

  let menu = null;
  if (phone) swipe = bindComposerSwipe(frame, {
    phone, read: swipeState, previewSide, flip: () => switchTo(inline ? 'chat' : 'new'), releaseHold: release,
  });
  render();
  const stopContinuation = session.onContinuation?.(source => {
    follow(source);
    render();
  });
  const unsubscribe = store.subscribe(refresh); // 아래 부품들보다 먼저 그려 그들이 새 view를 읽게 한다.
  const turned = () => {
    render();
    inline?.render();
  };
  phone?.addEventListener('change', turned);
  const strip = mountStrip(stripRoot, deps, () => topicId);
  const chosenSettings = mountSettingChips(settingsRoot, deps, () => {
    const profile = topicId === null ? null : view.recipients.profile;
    return profile === null ? null : { topicId, profile };
  });
  menu = createMenu(frame, {
    read: () => ({
      text: input.value, caret: input.selectionStart, members: view?.recipients.members ?? [],
      skills: store.get().skills[view?.recipients.profile]?.items ?? [], topicId, profile: view?.recipients.profile ?? null, commands: true,
    }),
    replace: insert,
    run: runCommand,
  });

  return {
    focus: () => input.focus({ preventScroll: true }),
    insert,
    setText: (text) => setInput(text),
    text: () => input.value,
    destroy() {
      swipe?.destroy();
      leaveStart();
      phone?.removeEventListener('change', turned);
      stopContinuation?.();
      unsubscribe();
      release();
      menu.destroy();
      strip.destroy();
      chosenSettings.destroy();
      plusSize.disconnect();
      document.removeEventListener('selectionchange', caretMoved);
      document.removeEventListener('mousedown', secondTap, true);
      document.removeEventListener('pointerdown', pressed, true);
      document.removeEventListener('keydown', typed, true);
      root.replaceChildren();
    },
  };
}
