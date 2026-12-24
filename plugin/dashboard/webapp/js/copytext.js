// 대화 전체를 일반 글로 만들어 클립보드에 넣는다. 글의 모양은 맥 ConversationExport.swift와 같다.
import { errorText } from './contract.js';

const PAGE = 100; // 서버가 한 번에 주는 최대(계약의 MESSAGES_LIMIT_MAX)
const MARK = Object.freeze({ failed: '(실패)', cancelled: '(중지됨)' });
const BLOCKED = Object.freeze({ kind: 'forbidden', code: 'clipboard_blocked' });
const REPEATED = Object.freeze({ kind: 'server', code: 'bad_response' });

const watchers = new Set();
let isCopying = false;

const two = (value) => String(value).padStart(2, '0');

/** 이 기기 시각의 'YYYY-MM-DD HH:mm'. 읽을 수 없는 시각은 받은 그대로 둔다. */
function stamp(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ${two(date.getHours())}:${two(date.getMinutes())}`;
}

/** 복사할 글만 seq 순서로. 쓰는 중인 답은 빼고 겹쳐 온 글은 한 번만 넣는다. */
function finished(messages) {
  const found = new Map();
  for (const message of messages) if (message.state !== 'streaming' && !found.has(message.id)) found.set(message.id, message);
  return [...found.values()].sort((a, b) => a.seq - b.seq);
}

function authorOf(message, nameOf) {
  if (message.author_kind === 'user') return '나';
  return message.author_profile ? nameOf(message.author_profile) : '직원';
}

/**
 * @param {{topic: import('./contract.js').Topic, projectName?: string, messages: import('./contract.js').Message[],
 *   nameOf: (profile: string) => string}} options
 */
export function conversationText({ topic, projectName = '', messages, nameOf }) {
  const project = projectName.trim();
  const lines = finished(messages).map((message) => {
    const body = [message.card?.markdown || message.text, MARK[message.state]].filter(Boolean).join(' ');
    return `[${stamp(message.created_at)}] ${authorOf(message, nameOf)}: ${body}`;
  });
  return [`${topic.flight_code} ${project ? `${project} ` : ''}→ ${topic.title}`, '', ...lines].join('\n');
}

/** 최신 쪽부터 맨 앞까지 모두 읽어 글로 만든다. 실패한 까닭은 run.error에 남긴다. */
async function read({ api, store, session }, run) {
  const { topicId } = run;
  const ask = async (call) => {
    const result = await session.request(call);
    if (result.ok && !result.stale && !run.isOver) return result.value;
    run.error = result.stale ? null : result.error;
    throw new Error('대화를 읽지 못했다');
  };
  const topic = store.get().topics.items.find((item) => item.id === topicId) ?? await ask(() => api.topic(topicId));
  const messages = [];
  const cursors = new Set();
  let before = null;
  do {
    const cursor = before;
    const page = await ask(() => api.messages(topicId, { before: cursor, limit: PAGE }));
    messages.push(...page.items);
    before = page.page.before;
    if (cursors.has(before)) {
      run.error = REPEATED;
      throw new Error('같은 쪽이 되풀이된다');
    }
    cursors.add(before);
  } while (before !== null);
  run.count = finished(messages).length;
  const project = store.get().projects.find((item) => item.id === topic.project_id);
  const nameOf = (profile) => project?.members.find((item) => item.profile === profile)?.display_name || profile;
  return conversationText({ topic, projectName: project?.name, messages, nameOf });
}

/** 글이 아직 없어도 쓰기를 바로 시작한다. 글의 약속을 받지 못하는 브라우저에서는 다 읽은 뒤에 쓴다. */
function write({ navigator, ClipboardItem, Blob }, text) {
  const blob = text.then((value) => new Blob([value], { type: 'text/plain' }));
  blob.catch(() => {}); // 쓰기가 먼저 실패하면 읽기의 실패를 받을 곳이 없다.
  const { clipboard } = navigator;
  if (!clipboard) throw new Error('클립보드를 쓸 수 없다');
  let item;
  try {
    item = new ClipboardItem({ 'text/plain': blob });
  } catch {
    return text.then((value) => clipboard.writeText(value));
  }
  return clipboard.write([item]);
}

const tell = (event) => { for (const fn of [...watchers]) fn(event); };

/**
 * 누름 처리 안에서 다른 것을 기다리지 않고 불러야 한다. 사파리는 누른 그 순간에 시작한 쓰기만 허락한다.
 * 이미 복사 중이거나 사용자가 바뀌었으면 `error` 없이 `ok: false`다. 결과는 대화 카드 머리가 보인다.
 * @returns {Promise<{ok: boolean, count: number, error: import('./contract.js').ErrorInfo|null}>}
 */
export async function copyConversation(deps, topicId) {
  if (isCopying) return { ok: false, count: 0, error: null };
  const run = { topicId, count: 0, error: BLOCKED, isOver: false };
  let result;
  isCopying = true;
  tell({ topicId, result: null });
  try {
    await write(deps.window, read(deps, run));
    result = { ok: true, count: run.count, error: null };
  } catch {
    result = { ok: false, count: 0, error: run.error };
  }
  run.isOver = true;
  isCopying = false;
  tell({ topicId, result });
  return result;
}

/** 복사가 시작되면 `result: null`, 끝나면 결과로 부른다. 명령으로 시작한 복사도 알린다. */
export function watchCopy(fn) {
  watchers.add(fn);
  return () => { watchers.delete(fn); };
}

/** 결과 안내. 알릴 것이 없으면 빈 글자다. */
export function copyNotice({ ok, count, error }) {
  if (ok) return `대화 ${count}개를 복사했어요`;
  if (!error) return '';
  const reason = error.code === BLOCKED.code ? '브라우저가 클립보드 쓰기를 막았어요. 다시 눌러 주세요.' : errorText(error);
  return `대화를 복사하지 못했어요: ${reason}`;
}
