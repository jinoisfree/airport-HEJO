// 웹앱 모듈이 함께 쓰는 상수와 자료 모양. API 자료의 원본은 docs/api-contract.md 5절이다.

export const PLUGIN_ID = 'hejo_app';

export const LIMITS = Object.freeze({
  projects: 50,
  topics: 30,
  messages: 30,
  sendTextChars: 20000,
  renderPlainChars: 20000,
  // 결과물을 찾는 기준. 서버의 ARTIFACT_*(계약 3절)와 같은 값이다.
  artifactChars: 100000,
  artifactsPerReply: 10,
  artifactTitleChars: 120,
  artifactNoteChars: 120,
  // 표 하나를 그리는 크기(줄 × 칸). 브라우저는 표를 줄 × 칸만큼의 격자로 계산하므로 글이 짧아도 여기서 막는다.
  tableCells: 20000,
  tableColumns: 200,
});

export const TIMING = Object.freeze({
  requestMs: 20000,
  fileMs: 120000,                    // 파일 사본은 16 MiB까지다
  streamSilenceMs: 35000,            // 서버 keepalive는 15초
  streamStaleMs: 20000,              // 화면 복귀 때 이보다 오래 조용했으면 다시 연결한다
  reconnectMs: Object.freeze([1000, 2000, 4000, 8000, 16000, 30000]),
  resendWindowMs: 23 * 60 * 60 * 1000, // 서버의 client_message_id 보관은 24시간
});

/** 시안 v23의 상태 단어. tone은 색 토큰(base.css의 .tone-*)을 고른다. */
export const STATUS_TONE = Object.freeze({
  HOLDING: 'waiting', PAGING: 'waiting', BOARDING: 'running', DELAYED: 'error',
  DEPARTED: 'idle', STANDBY: 'idle', OPEN: 'idle',
});

/** 결제 허락의 pattern_key. 웹앱에서는 허락하지 않는다(서버도 거절한다). */
export const PAYMENT_PATTERN_KEY = 'vault-payment';

export const CHOICE_LABEL = Object.freeze({
  allow_once: '이번만 허락',
  allow_always_topic: '이 주제에서 계속 허락',
  deny: '거절',
});

/** 결과물(아티팩트)의 종류와 이름. 이름은 맥 앱과 같다. */
export const ARTIFACT_KIND = Object.freeze({ document: '문서', table: '표', web: '웹페이지', image: '그림', file: '파일' });

/** 다시 보낼 수 있는 전송 실패. */
export const RETRYABLE_KINDS = Object.freeze(['network', 'server', 'unauthorized']);

const ERROR_TEXT = Object.freeze({
  network: '서버에 연결하지 못했어요. 네트워크와 Tailscale 연결을 확인해 주세요.',
  unauthorized: '로그인이 만료됐어요. 다시 로그인해 주세요.',
  forbidden: '이 요청은 허용되지 않았어요.',
  plugin_off: 'Hermes에서 HEJO 플러그인이 꺼져 있어요.',
  expired: '목록이 오래돼 다시 읽어야 해요.',
  conflict: '다른 작업과 겹쳤어요. 다시 확인해 주세요.',
  not_found: '대상을 찾지 못했어요. 지워졌을 수 있어요.',
  invalid: '요청을 처리할 수 없어요.',
  rate_limited: '요청이 많아요. 잠시 뒤 다시 시도해 주세요.',
  server: '서버에서 오류가 났어요. 잠시 뒤 다시 시도해 주세요.',
});

const CODE_TEXT = Object.freeze({
  invalid_credentials: '아이디나 비밀번호가 맞지 않아요.',
  already_resolved: '이미 처리됐어요.',
  no_recipient: '받을 직원을 골라 주세요.',
  topic_archived: '보관된 주제에는 보낼 수 없어요.',
  not_a_member: '이 프로젝트에 없는 직원이에요.',
  expired_send: '보낸 지 오래돼 다시 보내지 않았어요. 대화에서 전달됐는지 확인해 주세요.',
});

/** 화면에 보일 한국어 오류 문구. `error`는 ApiError 또는 {kind, code}. */
export function errorText(error) {
  if (!error) return '';
  return CODE_TEXT[error.code] || ERROR_TEXT[error.kind] || ERROR_TEXT.server;
}

/**
 * @typedef {'network'|'unauthorized'|'forbidden'|'plugin_off'|'expired'|'conflict'|'not_found'|'invalid'|'rate_limited'|'server'} ErrorKind
 * @typedef {{kind: ErrorKind, code: string|null}} ErrorInfo  상태에 넣는 오류. 서버의 message는 넣지 않는다.
 *
 * @typedef {{profile: string, display_name: string, role: string|null, status: string}} Member
 * @typedef {{id: string, name: string, kind: string, lead_profile: string|null, status: string, members: Member[]}} Project
 * @typedef {{id: string, project_id: string, title: string, flight_code: string, status: string, archived: boolean,
 *   default_recipient: {profile: string, reason: string}|null, pending_count: number, updated_at: string}} Topic
 * @typedef {{id: string, name: string, mime: string, size: number, kind: 'image'|'file'}} Attachment
 * @typedef {{id: string, kind: string, name: string, label: string, context: string|null, state: 'running'|'done'|'failed'}} Activity
 * @typedef {{id: string, topic_id: string, seq: number, author_kind: 'user'|'agent', author_profile: string|null, text: string,
 *   state: 'completed'|'streaming'|'failed'|'cancelled', recipients: string[]|null, cleared: boolean,
 *   error: {code: string, message: string}|null, created_at: string, completed_at: string|null,
 *   activities: Activity[], attachments?: Attachment[], artifacts?: MessageArtifact[], route?: object, card: object|null}} Message
 * @typedef {{id: string, kind: 'approval'|'question', project_id: string, topic_id: string, flight_code: string, profile: string,
 *   tool_name?: string|null, command?: string, description?: string, pattern_key?: string|null, choices?: string[],
 *   questions?: {qid: string, question: string, choices: string[]|null, multi_select: boolean}[],
 *   origin?: {topic_id: string, project_id: string, message_id: string}, created_at: string}} Pending
 * @typedef {{items: any[], page: {limit: number, before: string|null, after: string|null}}} Page
 *
 * @typedef {{id: string, topicId: string, text: string, to: string[], state: 'sending'|'failed', maybeDelivered: boolean,
 *   error: ErrorInfo|null, createdAt: number, messageId?: string}} Send  id가 client_message_id다. messageId는 짝지은 서버 글의 id다.
 *
 * @typedef {{artifact_id: string, version: number, slug: string, kind: string, title: string}} MessageArtifact
 * @typedef {{state: 'saved'|'making'|'missing', kind: string, title: string, id?: string, version?: number}} ArtifactChip
 *   id와 version은 saved에만 있다.
 * @typedef {{artifact_id: string, version: number, kind: string, content: string, file: {name: string, mime: string, size: number}|null,
 *   file_preview: {rows?: string[][], paragraphs?: string[]}|null}} ArtifactContent
 *
 * @typedef {object} State
 * @property {'boot'|'login'|'ready'|'blocked'} phase
 * @property {null|'gate_off'|'plugin_off'|'network'|'server'} blockedReason
 * @property {boolean} expired            세션 만료. 로그인 창을 대화 위에 덮는다(phase는 'ready' 그대로)
 * @property {boolean} logoutUnconfirmed  로그아웃 응답을 받지 못함. 로그인 화면에서 session.logout()을 다시 부르게 한다
 * @property {number} epoch               세션 세대. clearPrivate만 1 올린다. 비동기 응답은 부를 때의 값과 다르면 버린다
 * @property {{user_id: string, display_name: string}|null} user
 * @property {'connecting'|'live'|'reconnecting'|'stopped'} stream
 * @property {Project[]} projects         헤드 프로젝트가 있으면 맨 앞
 * @property {string|null} headProjectId
 * @property {string|null} projectId
 * @property {string|null} topicId
 * @property {boolean} listOpen
 * @property {{items: Topic[], after: string|null, loading: boolean, error: ErrorInfo|null}} topics
 * @property {{topicId: string|null, items: Message[], before: string|null, loading: boolean, loadingOlder: boolean, error: ErrorInfo|null}} chat
 * @property {{run: number, id: string, version: number, title: string, kind: string, content: ArtifactContent|null,
 *   error: ErrorInfo|null, saving: boolean, saveError: ErrorInfo|null}|null} artifact  열린 결과물. content와 error가 모두 null이면 읽는 중
 * @property {Pending[]} pending
 * @property {string[]} cardTopicIds
 * @property {Object<string, true>} responding
 * @property {Object<string, string>} notices   대기 id → 알림 문구. 카드가 사라진 뒤에도 남고 session.dismissNotice나 주제 전환으로 지운다
 * @property {Send[]} sends
 * @property {Object<string, {text: string, to: string[]}>} drafts
 */

/** @returns {State} */
export function initialState() {
  return {
    phase: 'boot', blockedReason: null, expired: false, logoutUnconfirmed: false, epoch: 0, user: null, stream: 'stopped',
    projects: [], headProjectId: null, projectId: null, topicId: null, listOpen: false,
    topics: { items: [], after: null, loading: false, error: null },
    chat: { topicId: null, items: [], before: null, loading: false, loadingOlder: false, error: null },
    artifact: null, pending: [], cardTopicIds: [], responding: {}, notices: {}, sends: [], drafts: {},
  };
}
