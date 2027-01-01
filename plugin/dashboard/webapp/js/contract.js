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
  // 첨부 한도. 서버의 ATTACHMENT_*(계약 3절)와 같은 값이다.
  attachImages: 10,
  attachTotal: 20,
  attachBytes: 16 * 1024 * 1024,
  topicTitleChars: 120,
  topicPages: 20,                    // 진행 중 개수를 확정하려고 이어 읽는 주제 목록의 최대 쪽 수
  recentTopics: 10,                  // 대화를 메모리에 남겨 두는 주제 수
  recents: 30,                       // 서랍의 최근 대화
  found: 100,                        // 서랍의 프로젝트 안 목록과 검색 결과. 서버의 TOPICS_LIMIT_MAX와 같다
  fullRows: 300,                     // 묶음 화면에서 주제 전체를 가지는 수. 넘으면 그리고 찾는 데 쓰는 값만 남긴다
  groupNameChars: 14,                // 서버의 TOPIC_GROUP_*(계약 3절)와 같은 값이다
  groupMove: 200,
  groupBatch: 20,
  signable: 20,                      // 푸시 승인 기록과 함께 기억하는 보낸 글. 넘으면 오래된 것부터 잊는다
});

export const TIMING = Object.freeze({
  requestMs: 20000,
  fileMs: 120000,                    // 파일 사본은 16 MiB까지다
  uploadMs: 120000,                  // 첨부 올리기, 새 주제
  compressMs: 720000,                // 압축. 서버가 705초까지 기다린다
  settingMs: 120000,                 // 설정 카드. 서버가 한 줄씩 적용한다
  smsMs: 60000,                      // 문자 카드. 서버가 문자 도우미를 30초까지 기다린다
  approvalMs: 120000,                // 푸시. 서버가 검사를 다시 하고 보낸 뒤에 답한다
  voiceMs: 45000,                    // 통화 연결
  streamSilenceMs: 35000,            // 서버 keepalive는 15초
  streamStaleMs: 20000,              // 화면 복귀 때 이보다 오래 조용했으면 다시 연결한다
  reconnectMs: Object.freeze([1000, 2000, 4000, 8000, 16000, 30000]),
  resendWindowMs: 23 * 60 * 60 * 1000, // 서버의 client_message_id 보관은 24시간
  startRetryMs: 60 * 60 * 1000,      // 새 주제의 결과를 모를 때 같은 요청을 다시 보낼 수 있는 시간
  groupsMs: 300,                     // 연달아 온 묶음 변경을 이만큼 모아 한 번 읽는다
  listsMs: 1000,                     // 새 글을 이만큼 모아 최근 대화나 새 글 목록을 한 번 읽는다
});

/** 시안 v23의 상태 단어. tone은 색 토큰(base.css의 .tone-*)을 고른다. */
export const STATUS_TONE = Object.freeze({
  HOLDING: 'waiting', PAGING: 'waiting', BOARDING: 'running', DELAYED: 'error',
  DEPARTED: 'idle', STANDBY: 'idle', OPEN: 'idle',
});

/** 결제 허락의 pattern_key. 웹앱에서는 허락하지 않는다(서버도 거절한다). */
export const PAYMENT_PATTERN_KEY = 'vault-payment';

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
  no_recipient: '받을 직원이 없어요. @직원으로 지정하거나 프로젝트 담당을 정해 주세요.',
  topic_archived: '보관된 주제예요.',
  groups_loading: '묶음을 읽고 있어요. 잠시 뒤 다시 해 주세요.',
  revision_conflict: '그 사이 묶음이 바뀌었어요. 새 내용을 확인하고 다시 해 주세요.',
  topic_pin_limit: '프로젝트마다 주제를 3개까지 고정할 수 있어요.',
  not_a_member: '이 프로젝트에 없는 직원이에요.',
  expired_send: '보낸 지 오래돼 다시 보내지 않았어요. 대화에서 전달됐는지 확인해 주세요.',
  attachment_too_large: '파일이 너무 커요. 16MB까지 보낼 수 있어요.',
  too_many_attachments: '사진은 10장, 파일은 모두 20개까지 보낼 수 있어요.',
  attachment_not_found: '첨부를 찾지 못했어요. 보관 기간(7일)이 지났을 수 있어요.',
  topic_busy: '진행 중인 일이 있어 지금은 할 수 없어요. 끝난 뒤 다시 해 주세요.',
  topic_deleted: '지워진 주제예요. 목록을 다시 확인해 주세요.',
  agent_busy: '답하는 중에는 압축할 수 없어요. 답이 끝난 뒤 다시 해 주세요.',
  delivery_not_retryable: '다시 시도할 수 없는 글이에요. 대화를 다시 확인해 주세요.',
  head_not_assigned: '헤드가 지정되지 않았어요. 맥 앱 설정에서 헤드를 정해 주세요.',
  secret_compress: '압축하지 못했어요. 이 직원의 설정으로는 시크릿 대화를 할 수 없게 됐을 수 있어요. 글을 보내면 까닭이 보여요.', // 웹앱이 붙이는 코드(settings.js)
  start_settings_rejected: '서버가 새 주제 설정을 받지 못했어요. 받는 직원을 확인하거나 직원 기본값으로 되돌려 다시 보내세요.',
  start_secret_model: '시크릿 대화에서 사용할 수 없거나 목록에 없는 모델이에요. 다른 모델을 고르거나 직원 기본값으로 되돌려 다시 보내세요.',
  start_model_rejected: '사용할 수 없는 모델이에요. 다른 모델을 고르거나 직원 기본값으로 되돌려 다시 보내세요.',
  secret_unsupported: '서버의 HEJO를 업데이트하면 쓸 수 있어요. 글은 보내지 않았어요.', // 웹앱이 붙이는 코드(newtopic.js)
  setting_conflict: '이미 처리됐거나 그 사이 값이 바뀌어 되돌릴 수 없어요.',
  setting_not_found: '이 설정 변경을 찾지 못했어요. 지워졌을 수 있어요.',
  sms_card_not_found: '이 문자 카드를 찾지 못했어요. 지워졌을 수 있어요.',
  hermes_unavailable: 'Hermes에 연결하지 못했어요. 서버를 확인해 주세요.',
  hermes_error: 'Hermes에서 오류가 났어요. 잠시 뒤 다시 시도해 주세요.',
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
 *   default_recipient: {profile: string, reason: string}|null, pending_count: number, created_at: string, updated_at: string,
 *   last_message_at: string|null, origin: {kind: string}|null, pin_order?: number, setting_waiting?: boolean, group_id?: string|null, isPartial?: true, secret?: true, offers?: PushRecord[],
 *   continued_from?: string, sign_request?: {message_id: string, approval_id: string}}} Topic
 *   continued_from은 소유자에게 실시간으로 오는 후속 주제 생성 이벤트에만 있는 관제실 원본 주제 ID다.
 *   offers는 이 대화에 보여 준 유효한 푸시 승인 기록, sign_request는 그 글로 지시한 푸시가 서명을 기다린다는 뜻이다.
 * @typedef {{approval_id: string, kind: 'push', job_id: string, developer: string, flight: string|null, topic_id: string|null, title: string,
 *   target: string, remote: string, branch: string, commit: string, base: string|null, checks_sha256: string, shown_at: number}} PushRecord
 *   열네 키 그대로 서명하므로 키를 더하거나 빼지 않는다.
 * @typedef {{id: string, name: string, mime: string, size: number, kind: 'image'|'file'}} Attachment
 * @typedef {{id: string, kind: string, name: string, label: string, context: string|null, state: 'running'|'done'|'failed'}} Activity
 * @typedef {{id: string, topic_id: string, seq: number, author_kind: 'user'|'agent', author_profile: string|null, text: string,
 *   state: 'completed'|'streaming'|'failed'|'cancelled', recipients: string[]|null, cleared: boolean,
 *   error: {code: string, message: string}|null, created_at: string, completed_at: string|null,
 *   preludes?: {index: number, text: string, in_text: boolean}[],
 *   activities: Activity[], attachments?: Attachment[], artifacts?: MessageArtifact[], route?: object, card: object|null,
 *   setting_changes?: SettingChange[], sms_cards?: SmsCard[], choice_cards?: ChoiceCard[], choice_reply?: true}} Message
 * @typedef {{id: string, question: string, summary?: string, options: {id: string, label: string}[],
 *   state: 'waiting'|'answered'|'expired'|'stale', selected_id: string|null, created_at: string, expires_at: string,
 *   resolved_at: string|null}} ChoiceCard
 * @typedef {{id: string, name: string, handle: string, is_group: boolean, text: string, state: string, note?: string,
 *   created_at: string, resolved_at: string|null}} SmsCard
 * @typedef {{id: string, card_id: string|null, key: string, label: string, target_label: string, before_label: string, after_label: string,
 *   area: string, state: string, can_undo: boolean, mac_only?: true, note?: string}} SettingChange
 * @typedef {{id: string, kind: 'approval'|'question', project_id: string, topic_id: string, flight_code: string, profile: string,
 *   tool_name?: string|null, command?: string, description?: string, pattern_key?: string|null, choices?: string[],
 *   questions?: {qid: string, question: string, choices: string[]|null, multi_select: boolean}[],
 *   origin?: {topic_id: string, project_id: string, message_id: string}, created_at: string}} Pending
 * @typedef {{items: any[], page: {limit: number, before: string|null, after: string|null}}} Page
 *
 * @typedef {{id: string, topicId: string, text: string, to: string[], state: 'sending'|'failed', maybeDelivered: boolean,
 *   error: ErrorInfo|null, createdAt: number, attachments: Attachment[], mode: 'queue'|'steer', offers: PushRecord[], isOnce: boolean, messageId?: string|null}} Send  id가 client_message_id다. isOnce(카드 버튼)는 다시 보내지 않는다. messageId는 짝지은 서버 글의 id다. offers는 입력칸에서 보낼 때의 Topic.offers다.
 *
 * @typedef {{artifact_id: string, version: number, slug: string, kind: string, title: string}} MessageArtifact
 * @typedef {{state: 'saved'|'making'|'missing', kind: string, title: string, id?: string, version?: number}} ArtifactChip
 *   id와 version은 saved에만 있다.
 * @typedef {{artifact_id: string, version: number, kind: string, content: string, file: {name: string, mime: string, size: number}|null,
 *   file_preview: {rows?: string[][], paragraphs?: string[]}|null}} ArtifactContent
 *
 * @typedef {{id: string, name: string, color_key: string, position: number, count: number}} TopicGroup
 * @typedef {{projectId: string, supported: boolean|null, revision: number, groups: TopicGroup[], ungrouped: number, eligible: number,
 *   job: {request_id: string, state: 'running'|'done'|'stopped', total: number, processed: number, assigned: number, failed: number}|null,
 *   rows: Topic[], after: string|null, complete: boolean, loading: boolean, error: ErrorInfo|null}} Grouping
 *   supported는 묶음을 쓸 수 있는지(아직 모르면 null, 옛 서버와 금융은 false), rows는 순서 없는 줄, after는 읽다 만 쪽이다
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
 * @property {{state: 'loading'|'ready'|'missing'|'error', profile: string|null, projectId: string|null}} head
 * @property {Object<string, string|null>} photos   직원 → avatar_version. 모르거나 null이면 이니셜
 * @property {string|null} projectId
 * @property {string|null} topicId
 * @property {{items: Topic[], after: string|null, loading: boolean, error: ErrorInfo|null, complete: boolean}} topics  complete는 끝까지 읽음
 * @property {{items: Topic[], truncated: boolean, loaded: boolean, loading: boolean, error: ErrorInfo|null}} recents
 *   모든 프로젝트의 최근 대화. 표시 순서는 서랍이 정한다. loaded는 한 번이라도 읽음이고, 다시 읽는 동안과 실패한 뒤에도 줄은 남는다
 * @property {{projectId: string|null, q: string, items: Topic[], truncated: boolean, loading: boolean, error: ErrorInfo|null}|null} found
 *   프로젝트 안 목록이나 검색 결과. 순서는 recents와 같다
 * @property {Grouping|null} grouping     groups.js. 마지막으로 연 프로젝트의 묶음과 주제 전부
 * @property {{topicId: string|null, items: Message[], before: string|null, loading: boolean, loadingOlder: boolean, error: ErrorInfo|null}} chat
 * @property {{run: number, id: string, version: number, title: string, kind: string, content: ArtifactContent|null,
 *   error: ErrorInfo|null, saving: boolean, saveError: ErrorInfo|null}|null} artifact  열린 결과물. content와 error가 모두 null이면 읽는 중
 * @property {Pending[]} pending
 * @property {Object<string, string>} cardProjects   카드 대기가 있는 주제(cardTopicIds) → 프로젝트 id. 모르면 없다
 * @property {Object<string, string>} cardCreatedAt  주제 목록 밖의 카드 대기도 순서에 넣기 위한 주제별 생성 시각
 * @property {{loaded: boolean, truncated: boolean, loading?: boolean}} pendingInfo
 * @property {string[]} cardTopicIds
 * @property {Object<string, true>} responding
 * @property {Object<string, string>} notices   대기 id → 알림 문구. 카드가 사라진 뒤에도 남고 session.dismissNotice나 주제 전환으로 지운다
 * @property {Send[]} sends
 * @property {Object<string, {text: string, to: string[], secret?: true, owner?: string, settings?: Object<string, object>}>} drafts   열쇠는 draftKey(주제 id 또는 'new:<projectId>'). owner는 새 초안을 시작할 때의 헤드다.
 *   secret은 새 주제 카드의 시크릿 모드
 *
 * 아래 가지는 적힌 모듈 하나만 쓴다.
 * @property {Object<string, number>} sentSeq                    outbox.js. 주제 id → 내가 보낸 마지막 글의 seq
 * @property {boolean} unreadLoaded   최신 새 글 목록을 다 읽었는지
 * @property {Object<string, {projectId: string|null}>} unread   session.js. 주제 id → 새 글이 있는 주제. projectId는 아직 모르면 null
 * @property {string|null} focusPending                          session.js. '확인 필요'에서 연 주제
 * @property {Object<string, object[]>} deliveries               session.js. 메시지 id → 전달(계약 5절 Delivery)
 * @property {Object<string, {value: string|null, saving: boolean, error: ErrorInfo|null}>} ratings   session.js
 * @property {Object<string, {skipped: string[], sending: boolean, undoSent: boolean}>} settingAnswers   session.js. 열쇠는 설정 카드 id(답하기) 또는 변경 id(되돌리기).
 *   skipped는 카드에서 체크를 끈 줄, undoSent는 맥 앱에 되돌리기를 보내고 결과를 기다림
 * @property {Object<string, 'send'|'deny'>} smsAnswers           session.js. 문자 카드 id → 눌러서 결과를 기다리는 단추
 * @property {Object<string, 'sending'|'checking'>} choiceAnswers  session.js. 고르기 카드 id → 응답 중 또는 결과 확인 중
 * @property {{name: string, arg: any}|null} sheet               ui.js
 * @property {'left'|'right'|false} drawer                       ui.js. 열려 있는 서랍의 쪽
 * @property {{id: number, text: string, tone: 'info'|'error'}|null} toast   ui.js
 * @property {{id: number, title: string, body: string, action: string, danger: boolean}|null} confirm   ui.js
 * @property {Object<string, {value: object|null, loading: boolean, saving: boolean, error: (ErrorInfo & {step: 'save'|'load'})|null, notice: string|null}>} settings   settings.js. 열쇠는 'topicId/profile'
 * @property {Object<string, {items: object[], current: object|null, config: {model: object|null, reasoning: string|null}|null, loading: boolean, error: ErrorInfo|null}>} models   settings.js
 * @property {Object<string, {value: object|null, loading: boolean, compressing: boolean, error: ErrorInfo|null}>} context   settings.js. 열쇠는 'topicId/profile'
 * @property {Object<string, {items: {name: string, description: string}[], loading: boolean, error: ErrorInfo|null}>} skills   commands.js
 * @property {Object<string, Upload[]>} uploads                  attach.js. 열쇠는 draftKey
 * @property {Object<string, {state: 'sending'|'failed'|'unknown'|'expired', clientId: string, firstSentAt: number, error: ErrorInfo|null}>} starts   newtopic.js
 * @property {{topicId: string|null, items: object[], busy: Object<string, true>, notices: Object<string, string>}} secure   secure.js. 입력값은 넣지 않는다
 * @property {{id: string, state: 'connecting'|'waiting'|'preview'|'confirm'|'live'|'ended', origin: string|null, sending: boolean, error: string|null}|null} secureScreen   securescreen.js
 * @property {Voice} voice                                       voice/call.js
 * @property {Push} push                                         push.js
 * @property {{keys: {id: string, credential_id: string}[]|null, making: boolean, value: string|null, error: string|null}} signing   signing.js
 *   keys는 이 주소로 등록된 열쇠(아직 모르면 null), value는 이 화면에서 만든 열쇠의 등록 값이다. 보낸 글의 사본은 넣지 않는다
 *
 * @typedef {{id: string, name: string, mime: string, size: number, kind: 'image'|'file',
 *   state: 'reading'|'uploading'|'ready'|'failed', attachmentId: string|null, error: ErrorInfo|null}} Upload
 * @typedef {{phase: 'idle'|'needsSetup'|'connecting'|'listening'|'thinking'|'speaking'|'asking'|'failed', need: string|null, failure: string|null,
 *   topicId: string|null, startedAt: number|null, muted: boolean, deepNext: boolean, deep: boolean,
 *   caption: {role: 'user'|'assistant', text: string, final: boolean}|null,
 *   ended: {topicId: string, endedAt: number, duration: number, reason: string}|null, settings: object|null, enabling: boolean}} Voice
 *   값 이름은 맥 VoiceContracts.swift와 같다. 시각과 길이는 밀리초다.
 * @typedef {{supported: boolean, installed: boolean, permission: 'default'|'granted'|'denied', available: boolean|null, enabled: boolean,
 *   kinds: string[], saving: boolean, error: string|null, lost: boolean, test: string|null}} Push
 *   available은 서버가 알림을 보낼 수 있는지(아직 모르면 null), lost는 켜 둔 등록이 서버에서 사라져 꺼진 것을 아직 알리지 않았음이다.
 */

/** @returns {State} */
export function initialState() {
  return {
    phase: 'boot', blockedReason: null, expired: false, logoutUnconfirmed: false, epoch: 0, user: null, stream: 'stopped',
    projects: [], head: { state: 'loading', profile: null, projectId: null }, photos: {}, projectId: null, topicId: null,
    topics: { items: [], after: null, loading: false, error: null, complete: false },
    recents: { items: [], truncated: false, loaded: false, loading: false, error: null }, found: null, grouping: null,
    chat: { topicId: null, items: [], before: null, loading: false, loadingOlder: false, error: null },
    artifact: null, pending: [], pendingInfo: { loaded: false, truncated: false }, cardTopicIds: [], cardProjects: {}, cardCreatedAt: {}, responding: {}, notices: {},
    sends: [], sentSeq: {}, drafts: {}, unread: {}, unreadLoaded: false, focusPending: null, deliveries: {}, ratings: {}, settingAnswers: {}, smsAnswers: {}, choiceAnswers: {},
    sheet: null, drawer: false, toast: null, confirm: null,
    settings: {}, models: {}, context: {}, skills: {}, uploads: {}, starts: {},
    secure: { topicId: null, items: [], busy: {}, notices: {} }, secureScreen: null,
    voice: {
      phase: 'idle', need: null, failure: null, topicId: null, startedAt: null, muted: false, deepNext: false, deep: false,
      caption: null, ended: null, settings: null, enabling: false,
    },
    push: {
      supported: false, installed: false, permission: 'default', available: null, enabled: false, kinds: [], saving: false,
      error: null, lost: false, test: null, banner: null, notice: null, busy: null,
      checking: false, unsure: false, allFailed: false, testing: false,
    },
    signing: { keys: null, making: false, value: null, error: null },
  };
}
