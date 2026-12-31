// 새 주제 시작. 규칙은 맥 TopicStartCard.swift, TopicStart.swift(classify), RecipientDisplay.swift와 같다.
// 결과를 모르면 처음 보낸 요청의 사본을 같은 client_message_id로만 다시 보낸다. 그래야 주제가 두 개 생기지 않는다(계약 6절 멱등).
import { LIMITS, TIMING } from './contract.js';

const DELETED_TEXT = '이 요청으로 만든 주제가 이미 삭제되어 목록을 다시 불러왔어요.';
const BAD_RESPONSE = Object.freeze({ kind: 'server', code: 'bad_response' });
const MENTION = /(?:^|\s)@([^\s,.;:!?()[\]{}<>"']+)/g;

export const draftKey = (projectId) => `new:${projectId}`;

/** 서버(파이썬 len)와 같은 코드 포인트 수. */
export function countChars(text) {
  let count = text.length;
  for (let at = 0; at < text.length; at += 1) {
    if (text.codePointAt(at) > 0xffff) {
      count -= 1;
      at += 1;
    }
  }
  return count;
}

export function isSendable(text) {
  const trimmed = text.trim();
  return trimmed !== '' && (trimmed.length <= LIMITS.sendTextChars || countChars(trimmed) <= LIMITS.sendTextChars);
}

/** 글을 쓰고 고칠 수 있는가. 확정된 거절 뒤도 그렇다. */
export const isEditable = (state, projectId) => ['failed', undefined].includes(state.starts[projectId]?.state);

/** 작성 중인 글이나 첨부, 직원별 선택이 있는가. */
export const hasContent = (state, projectId) =>
  Boolean(state.drafts[draftKey(projectId)]?.text || state.drafts[draftKey(projectId)]?.settings || state.uploads[draftKey(projectId)]?.length);

/** 시크릿 모드를 켰는가. 초안과 같은 칸에 있어 초안을 버리면 함께 꺼진다. */
export const isSecret = (state, projectId) => state.drafts[draftKey(projectId)]?.secret === true;

/** 시크릿 대화에는 첨부를 붙일 수 없다. 먼저 붙인 것은 버리지 않고, 뺄 때까지 보내지 않는다. */
export const hasSecretFiles = (state, projectId) => isSecret(state, projectId) && Boolean(state.uploads[draftKey(projectId)]?.length);

const fold = (text) => text.normalize('NFC').toLowerCase();

function findMember(token, members) {
  const typed = fold(token);
  let best = null;
  let length = 0;
  for (const member of members) {
    for (const name of [member.profile, member.display_name]) {
      const wanted = fold(name || '');
      // 한글 조사가 붙은 것(@아틀라스에게)은 같은 이름이고, 영문·숫자가 이어지면(@Atlasia) 다른 이름이다.
      if (wanted.length <= length || !typed.startsWith(wanted) || /^[\w-]/.test(typed.slice(wanted.length))) continue;
      best = member;
      length = wanted.length;
    }
  }
  return best;
}

/**
 * 받는 직원. 글의 @이름이 유일한 지정이고 없으면 프로젝트 담당이다. members가 비면 보낼 수 없다.
 * @returns {{state: 'mentioned'|'lead'|'unknown'|'none', members: import('./contract.js').Member[]}}
 */
export function recipientOf(text, project) {
  const crew = project?.members || [];
  const found = new Set();
  for (const [, token] of text.matchAll(MENTION)) {
    const member = findMember(token, crew);
    if (!member) return { state: 'unknown', members: [] };
    found.add(member);
  }
  if (found.size) return { state: 'mentioned', members: [...found] };
  const lead = crew.find((member) => member.profile === project?.lead_profile);
  return lead ? { state: 'lead', members: [lead] } : { state: 'none', members: [] };
}

const draftRecipient = (state, projectId) =>
  recipientOf(state.drafts[draftKey(projectId)]?.text || '', state.projects.find((item) => item.id === projectId));

/** 카드를 연 때의 헤드(owner)와 지금 헤드가 다르면 보낼 수 없는 이유. 새 헤드를 직접 지정한 글은 보낼 수 있다. */
export function headWarning(state, projectId, owner) {
  const { head } = state;
  if (!owner || !head.profile || head.profile === owner || head.projectId !== projectId || !hasContent(state, projectId)) return null;
  const { state: rule, members } = draftRecipient(state, projectId);
  if (rule === 'mentioned' && members.length === 1 && members[0].profile === head.profile) return null;
  if (state.starts[projectId]?.state === 'unknown') return '헤드가 바뀌어 재전송할 수 없어요. 이전 요청 결과를 확인하세요.';
  return `헤드가 바뀌었어요. 이 초안을 보내려면 @${head.profile}로 받는 직원을 지정하세요.`;
}

/** 모델 조회 실패는 이번 생성만 막는다. 같은 번호로 먼저 보낸 요청은 아직 끝나지 않았을 수 있다. */
const isRejected = (failure, attempts) => failure?.contract === true && (
  (failure.status >= 400 && failure.status < 500) ||
  (attempts === 1 && (
    (failure.status === 503 && failure.code === 'hermes_unavailable') ||
    (failure.status === 502 && failure.code === 'hermes_error')
  ))
);

const isStarted = (value) =>
  typeof value?.topic?.id === 'string' && typeof value.message?.id === 'string' && Array.isArray(value.deliveries);

export function createStarts({ api, store, session, ui, attach, newId, now }) {
  /** 프로젝트 id → 보낸 요청의 사본. 첨부 원본이 들어 있어 상태에 두지 않는다. */
  const runs = new Map();
  session.onForget(() => runs.clear());

  const isCurrent = (run) => runs.get(run.projectId) === run;

  function show({ projectId, clientId, firstSentAt }, state, error = null) {
    store.update((before) => ({ ...before, starts: { ...before.starts, [projectId]: { state, clientId, firstSentAt, error } } }));
  }

  /** 내용을 두고 고칠 수 있게 한다. 사본을 버렸으므로 다음 시도는 새 번호를 쓴다. */
  function fail(run, error) {
    runs.delete(run.projectId);
    show(run, 'failed', { kind: error?.kind || 'invalid', code: error?.code ?? null });
  }

  function closeCard(projectId) {
    const { sheet } = store.get();
    if (sheet?.name === 'newtopic' && sheet.arg?.projectId === projectId) ui.close();
  }

  /** 빈 카드의 오류나 전송이 끝난 요청, 취소한 요청의 상태를 정리한다. */
  function discard(projectId) {
    runs.delete(projectId);
    closeCard(projectId);
    store.update((state) => {
      const { [projectId]: _, ...starts } = state.starts;
      return { ...state, starts };
    });
    session.setDraft(draftKey(projectId), null);
    attach.clear(draftKey(projectId));
  }

  async function send(run, current) {
    let failure = null;
    const { ok, stale, value, error } = await session.request(async () => {
      try {
        run.attempts += 1;
        return await api.startTopic(run.projectId, run.body);
      } catch (reason) {
        failure = reason; // request의 error에는 계약 오류였는지가 남지 않는다.
        throw reason;
      }
    });
    // 그 사이 카드를 닫았으면 결과를 버린다. 만들어진 주제는 이벤트로 목록에 나타난다.
    if (stale || !isCurrent(run)) return;
    if (ok && isStarted(value)) {
      discard(run.projectId);
      // 응답을 기다리다 사용자가 Chat이나 다른 주제로 옮겼으면 새 입력을 가로채지 않는다.
      if (!current || current()) session.selectTopic(value.topic.id);
      session.noteDeliveries(value.deliveries);
    } else if (!isRejected(failure, run.attempts)) {
      show(run, 'unknown', error ?? BAD_RESPONSE);
    } else if (failure.code === 'topic_deleted') {
      discard(run.projectId);
      ui.toast(DELETED_TEXT, { tone: 'error' });
      session.reload();
    } else {
      if (failure.details?.field === 'model') {
        return fail(run, { kind: failure.kind, code: run.body.secret ? 'start_secret_model' : 'start_model_rejected' });
      }
      if (run.body.settings && ['settings', 'reasoning', 'permission'].includes(failure.details?.field)) {
        return fail(run, { kind: failure.kind, code: 'start_settings_rejected' });
      }
      fail(run, failure.details?.field === 'secret' ? { kind: failure.kind, code: 'secret_unsupported' } : failure);
    }
  }

  return {
    async start(projectId, current) {
      const state = store.get();
      const text = state.drafts[draftKey(projectId)]?.text || '';
      const secret = isSecret(state, projectId);
      const { state: rule, members } = draftRecipient(state, projectId);
      if (!isEditable(state, projectId) || !isSendable(text) || !members.length || hasSecretFiles(state, projectId)) return;
      const run = { projectId, clientId: newId(), firstSentAt: now(), attempts: 0, body: null };
      runs.set(projectId, run);
      show(run, 'sending');
      let attachments;
      try {
        attachments = await attach.inline(draftKey(projectId));
      } catch (error) {
        if (isCurrent(run)) fail(run, error);
        return;
      }
      if (!isCurrent(run)) return;
      run.body = { text: text.trim(), client_message_id: run.clientId };
      if (rule === 'mentioned') run.body.to = members.map((member) => member.profile); // 없으면 서버가 담당에게 보낸다.
      if (attachments.length) run.body.attachments = attachments;
      if (secret) run.body.secret = true;
      const choices = state.drafts[draftKey(projectId)]?.settings;
      if (choices) {
        const recipients = new Set(members.map((member) => member.profile));
        const selected = Object.entries(choices).filter(([profile]) => recipients.has(profile));
        if (selected.length) run.body.settings = Object.fromEntries(selected);
      }
      await send(run, current);
    },

    async retry(projectId, current) {
      const run = runs.get(projectId);
      if (store.get().starts[projectId]?.state !== 'unknown' || !run) return;
      if (now() - run.firstSentAt >= TIMING.startRetryMs) {
        runs.delete(projectId);
        show(run, 'expired');
        session.reload();
        return;
      }
      show(run, 'sending');
      await send(run, current);
    },

    cancel(projectId) {
      const state = store.get();
      if (isEditable(state, projectId) && hasContent(state, projectId)) closeCard(projectId);
      else discard(projectId);
    },
  };
}
