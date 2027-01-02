"""계약 3절 상수 표. 이름과 값이 계약이다(B와 C가 같은 이름·값을 쓴다). 다른 곳에서 값을 다시 정의하지 않는다."""

PROJECTS_LIMIT_DEFAULT = 20
PROJECTS_LIMIT_MAX = 50
TOPICS_LIMIT_DEFAULT = 30
TOPICS_LIMIT_MAX = 100
TOPIC_PIN_LIMIT = 3
TOPIC_GROUP_NAME_MAX_CHARS = 14
TOPIC_GROUP_MOVE_MAX = 200
TOPIC_GROUP_BATCH = 20
TOPIC_GROUP_TITLE_CHARS = 60
MESSAGES_LIMIT_DEFAULT = 30
MESSAGES_LIMIT_MAX = 100
PAGE_MAX_BYTES = 262144
CURSOR_TTL_SECONDS = 3600
PENDING_MAX_ITEMS = 200
SEND_TEXT_MAX_CHARS = 20000
PROJECT_NAME_MAX_CHARS = 60
TOPIC_TITLE_MAX_CHARS = 120
CONTEXT_ATTACH_MAX_CHARS = 4000
EVENT_RETENTION_COUNT = 5000
SSE_KEEPALIVE_SECONDS = 15
SSE_RETRY_MS = 3000

# 6단계(SPEC 2·4절)
ATTACHMENT_MAX_BYTES = 16 * 1024 * 1024
ATTACHMENT_MAX_IMAGES = 10
ATTACHMENT_MAX_TOTAL = 20
ATTACHMENT_RETENTION_DAYS = 7
ACTIVITY_CONTEXT_MAX_CHARS = 120
ACTIVITIES_MAX = 50
CLIENT_MESSAGE_ID_MAX_CHARS = 64
CLIENT_MESSAGE_TTL_SECONDS = 24 * 3600
FS_COMPLETE_MAX_ITEMS = 20
AVATAR_MAX_BYTES = 1024 * 1024  # 직원 사진 파일 크기 상한. 넘으면 사진이 없는 것으로 본다(계약 6절 직원 사진)

# hejo-v1-2(주제와 첫 글 한 번에 만들기, 계약 3절·6절·9.5절)
TOPIC_DERIVED_TITLE_MAX_CHARS = 40   # 시작 경로의 임시 제목 최대 글자 수(유니코드 코드포인트)
TITLE_MARK_SCAN_MAX_CHARS = 200      # 직원 답에서 제목 표식 줄을 찾는 범위(답의 앞 글자 수)

# 그 밖의 고정 값(계약 본문에서 온 것)
PROFILE_NAME_PATTERN = r"^[a-z0-9][a-z0-9_-]{0,63}$"   # 3절 id/프로필 이름 규칙(Hermes 규칙)
MEMBERS_ADD_MAX = 20                                   # 6절 members: 1~20개
SUMMARY_OFFSET_MIN = -840
SUMMARY_OFFSET_MAX = 840

# 8절 상태 단어
TOPIC_STATUSES = ("HOLDING", "PAGING", "BOARDING", "DELAYED", "DEPARTED")
ACTIVE_TOPIC_STATUSES = ("HOLDING", "PAGING", "BOARDING", "DELAYED")
AGENT_STATUSES = ("HOLDING", "PAGING", "BOARDING", "DELAYED", "STANDBY")
# 프로젝트 요약 상태 우선순위(앞이 높음). 보관 안 된 주제가 없으면 OPEN.
PROJECT_STATUS_PRIORITY = ("HOLDING", "PAGING", "DELAYED", "BOARDING", "DEPARTED")

# 6절 설정 허용 집합
REASONING_VALUES = ("Low", "Medium", "High", "Max")
PERMISSION_VALUES = ("Ask", "Accept edits", "Plan", "Bypass")
PERMISSION_DEFAULT = "Ask"
# 1.6절: Hermes에 대응 개념이 없는 허용 정도(U1). 저장은 하되 applied=false.
PERMISSION_UNSUPPORTED = ("Accept edits", "Plan")
UNSUPPORTED_REASON = "unsupported_by_hermes"

# 7단계(설정 창) 직원 설정 허용 집합(SPEC 12절)
APPROVAL_MODES = ("manual", "smart", "off")
APPROVAL_TIMEOUT_MIN = 1
APPROVAL_TIMEOUT_MAX = 3600
APPROVAL_MODE_DEFAULT = "smart"        # Hermes config_defaults: approvals.mode
APPROVAL_TIMEOUT_DEFAULT = 300         # Hermes config_defaults: approvals.timeout (초)
# `PUT /agents/{profile}/config`의 `reasoning` 허용 집합: Hermes `hermes_constants.VALID_REASONING_EFFORTS` + `none`(추론 끔).
# `none`은 `parse_reasoning_effort`가 `{"enabled": False}`로 받는 값이고 `PUT /api/config`는 문자열을 그대로 저장한다(8단계 확인).
AGENT_REASONING_VALUES = ("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra")
WORKSPACE_ROOT_META_KEY = "workspace_root"
FORMAT_GUIDE_META_KEY = "format_guide"  # 앱 공통 설정(10단계 추가 7): "0"이면 끔, 없거나 그 밖이면 켬(기본 true)
FORMAT_GUIDE_MARKER = "[HEJO 서식 안내]"   # 첫 전달 서식 안내의 첫 줄(계약 9.4절)
FORMAT_GUIDE_MAX_LINES = 8                  # 마커 줄 포함 최대 줄 수
FORMAT_SKILL_NAME = "hejo_app:format"       # 공용 서식 스킬의 부르는 이름(`register_skill`에는 접두 없는 `format`을 넘긴다)

# 금융 총괄 대화(계약 1.9.1절·6절·9.6절·17절)
FINANCE_TOOLSET = "hejo_finance"                 # 도구·툴셋 이름(금융 총괄로 지정된 프로필에만 켠다)
FINANCE_PROJECT_KIND = "finance"                 # 내장 금융 공간의 `projects.kind`
FINANCE_PROJECT_NAME = "금융"
FINANCE_PROJECT_META_KEY = "finance_project_id"  # 내장 금융 공간의 프로젝트 id(`meta`)
HEAD_PROJECT_KIND = "head"                       # 관제실(헤드 전용 내장 프로젝트, V7.6)의 `projects.kind`
HEAD_PROJECT_NAME = "관제실"
HEAD_PROJECT_META_KEY = "head_project_id"        # 관제실의 프로젝트 id(`meta`)
FINANCE_GUIDE_MARKER = "[HEJO 금융 안내]"        # 금융 역할 안내의 첫 줄(9.6절)
FINANCE_GUIDE_MAX_LINES = 8
FINANCE_CONTEXT_MARKER = "[금융 화면]"           # 화면 맥락 한 줄의 시작(9.6절)
FINANCE_FOCUS_ID_MAX_CHARS = 128
FINANCE_CHANGE_UNDO_MAX = 20                     # 바뀌기 전 값을 함께 보관하는(되돌릴 수 있는) 최근 변경 기록 수
FINANCE_CHANGE_LOG_MAX = 200                     # 요약만 남은 것을 포함한 변경 기록 전체 수

# 10단계(고객 채널, 계약 3절)
CUSTOMER_POLL_SECONDS = 5
CUSTOMER_TITLE_ID_CHARS = 6
CUSTOMER_CARD_UNREADABLE_TEXT = "카드를 읽지 못했어요"
CUSTOMER_CHANNEL_SOURCES = ("instagram", "naver_talk")
CUSTOMER_TOOL_NAME = "customer_card_show"
CUSTOMER_TOOL_NAMES = (CUSTOMER_TOOL_NAME, "conduit_show")  # 계약 1.9절. 옛 기록은 읽기만 한다.
CUSTOMER_DELIVERY_KEY = "customer_delivery_id"      # 고객 채널이 턴 밖에서 붙인 행의 `display_metadata` 키(계약 1.9절)
CUSTOMER_CARD_ASK_LABELS = ("승인", "의견")         # 고객 카드 대기(계약 8절)를 가르는 `card.next`의 버튼 글자. 하나라도 있으면 대기다
CUSTOMER_RESULT_GRACE_SECONDS = 60                 # 사장의 글을 처리한 뒤 결과 카드를 기다리는 시간. 지나도 새 카드가 없으면 대기로 돌아온다(계약 8절)
CUSTOMER_WAIT_RETURN_DAYS = 7                      # 처리되지 않은 카드가 대기로 돌아오는 기간(카드의 시각부터, 계약 8절)
# `승인`·`의견` 버튼이 없어도 아이폰으로 알리는 카드의 첫 표지 → 알림 종류(계약 6절)
CUSTOMER_CARD_ALERT_BADGES = {"확인 필요": "question", "못 보냄": "failed", "장애": "failed", "소식": "completed"}
CUSTOMER_ALERT_MAX_CHARS = 140                     # 고객 채널 카드 알림에 넣는 앞부분의 글자 수(계약 6절)

# 앱 자체 갱신(계약 3절·6절·10절)
APP_RELEASE_MAX_BYTES = 209715200                  # 게시된 압축 파일 하나의 크기 상한(200 MiB)
APP_RELEASES_DIR_NAME = "app-releases"             # `$HERMES_HOME/hejo_app/` 아래 릴리스 폴더(게시 스크립트 소유, 플러그인은 읽기만)
APP_RELEASE_MANIFEST_NAME = "latest.json"
APP_RELEASE_MANIFEST_MAX_BYTES = 65536             # 게시 기록을 읽는 상한(그보다 크면 올바르지 않은 기록)
APP_RELEASE_BUILD_PATTERN = r"[0-9]{1,12}"         # `build` 전체 일치
APP_RELEASE_SHA256_PATTERN = r"[0-9a-f]{64}"       # `sha256` 전체 일치(소문자)
APP_RELEASE_CHUNK_BYTES = 1024 * 1024              # 내려받기 본문 조각 크기

# 헤드 에이전트와 헤드 기억(계약 1.9.1절·3절·6절·9.7절·10절)
HEAD_TOOLSET = "hejo_head"                       # 도구·툴셋 이름(헤드로 지정된 프로필에만 켠다)
HEAD_META_KEY = "head"                           # `meta`의 헤드 지정·정리 상태(JSON)
HIRE_TEMPLATE_META_KEY = "hire_template"         # `meta`의 고용 템플릿 프로필 이름("" 또는 없음 = 전용 원본 `hejo-hire`)
HEAD_GUIDE_MARKER = "[HEJO 헤드 안내]"           # 헤드 안내의 첫 줄(9.7절)
HIRE_PROFILE = "hejo-hire"
MEMORY_PROFILE = "hejo-memory"
HEAD_USAGE_DAYS = 30
RATING_DAYS = 90
RATING_MIN_COUNT = 10

# 예약(계약 6절 **예약**)
SCHEDULE_POLL_SECONDS = 30                       # 예약 만들기·재개·신호·끝난 실행의 점검 간격
SCHEDULE_NOTE_KEY_MAX_CHARS = 128
SCHEDULE_NOTE_MAX_BYTES = 16384
SCHEDULE_REASON_MAX_CHARS = 200
SCHEDULE_MOVE_GUARD_MINUTES = 10                 # 예정 시각 앞뒤 이만큼은 매일 예약을 옮기지 않는다

HEAD_GUIDE_GEN = 17                              # 헤드 안내문의 판 번호. 안내문 뜻을 바꿀 때 올린다(저장된 값과 다르면 다시 붙인다)
HEAD_GUIDE_GEN_META_KEY = "head_guide_gen"       # `meta`에 적어 두는, 마지막으로 맞춘 안내문 판 번호
HEAD_SETTING_CARD_HOURS = 24                     # 헤드가 부탁받은 설정의 확인 카드가 유효한 시간. 맥에 보낸 실행의 결과를 기다리는 시간도 같다
HEAD_SETTING_TIMEOUT_SECONDS = 60                # 도구 스레드가 설정 적용을 기다리는 상한(도구 통로 기한 90초보다 짧다)
APP_OPEN_SECONDS = 60                            # 화면 열기 요청이 유효한 시간
APP_OPEN_WAIT_SECONDS = 8                        # settings_open이 맥이 받아 가기를 기다리는 시간
APP_MAC_KEEP_DAYS = 30                           # 맥별 마지막 보고를 두는 날
HEAD_INDEX_MARKER = "[HEJO 기억 목차]"           # 목차 블록의 첫 줄
HEAD_RECALL_MARKER = "[HEJO 기억]"               # 턴별 관련 기억 블록의 첫 줄
HEAD_BRIEF_MARKER = "[HEJO 헤드 브리핑]"         # 연결된 글의 전달에만 붙는 브리핑의 첫 줄
HEAD_MAINT_SESSION_TITLE = "HEJO 기억 정리"      # 정리 전용 Hermes 세션의 제목
HEAD_SUMMARY_WINDOW_SECONDS = 600                # 최초 미처리 입력부터 센 일반 기억 묶음의 상한
HEAD_SUMMARY_DEBOUNCE_SECONDS = 20               # 연달아 끝나는 답을 한 정리 작업으로 합치는 대기
HEAD_JOB_MAX_ATTEMPTS = 3
HEAD_SUMMARY_INPUT_MAX_CHARS = 24000             # 한 정리 물음에 넣는 대화 글자 수. 넘으면 오래된 쪽부터 다음 작업으로 나눈다
HEAD_INDEX_MAX_CHARS = 6000
HEAD_RECALL_MAX_ITEMS = 5
HEAD_RECALL_MAX_CHARS = 2000
HEAD_RECALL_REPEAT_TURNS = 6                     # 같은 기억을 이 턴 수 안에는 다시 붙이지 않는다
HEAD_BRIEF_MAX_CHARS = 2000
HEAD_READ_MAX_CHARS = 6000                       # 도구 `read`가 돌려주는 대화 원문 글자 수 상한
HEAD_SEARCH_LIMIT_DEFAULT = 10
HEAD_SEARCH_LIMIT_MAX = 30
HEAD_MEMORY_LIMIT_DEFAULT = 30                   # `GET /head/memory` 한 쪽 항목 수
HEAD_MEMORY_LIMIT_MAX = 100
HEAD_LINE_MAX_CHARS = 200                        # 기억 항목 목차 한 줄
HEAD_CLAUDE_META_KEY = "head_claude_memory"
# 헤드 음성대화(계약 3절·6절·9.9절)
VOICE_CONTEXT_MAX_CHARS = 6000                   # 메시지 전송 `voice.context`
VOICE_GUIDE_MARKER = "[HEJO 음성대화]"           # 음성 전달에 붙는 블록의 첫 줄
HEAD_VOICE_INSTRUCTIONS_MAX_CHARS = 500
HEAD_VOICES = ("sol", "arbor", "breeze", "cove", "ember", "juniper", "maple", "spruce", "vale")  # Hermes의 ChatGPT 계정용 목록
HEAD_VOICE_PRIOR_META_KEY = "head_voice_prior"   # 켜기 전 값(되돌리기용)의 `meta` 키
HEAD_CLAUDE_MAX_FOLDERS = 8
HEAD_CLAUDE_PATH_MAX_CHARS = 1024
HEAD_CLAUDE_FILE_MAX_BYTES = 64 * 1024
HEAD_CLAUDE_MAX_FILES = 300
HEAD_CLAUDE_SCAN_SECONDS = 30
HEAD_CLAUDE_INDEX_MARKER = "[클로드 기억 목차]"
HEAD_CLAUDE_INDEX_MAX_CHARS = 2000
HEAD_CLAUDE_RECALL_MARKER = "[클로드 기억]"
HEAD_CLAUDE_RECALL_MAX_ITEMS = 3
HEAD_CLAUDE_RECALL_MAX_CHARS = 1200
HEAD_BODY_MAX_CHARS = 2000                       # 기억 항목 본문
HEAD_KEYWORDS_MAX = 20                           # 항목 하나의 키워드 수
HEAD_KEYWORD_MAX_CHARS = 40
HEAD_STALE_AFTER_DAYS = 30                       # 쓰이지 않은 채 이만큼 지나면 낡음
HEAD_ARCHIVE_AFTER_DAYS = 90                     # 쓰이지 않은 채 이만큼 지나면 보관(목차에서 빠진다)
HEAD_CONSOLIDATE_INTERVAL_HOURS = 24
HEAD_CONSOLIDATE_IDLE_MINUTES = 30               # 마지막 전달 뒤 이만큼 조용해야 정리 시간을 자동으로 시작한다
HEAD_MAINT_ROTATE_PERCENT = 60                   # 정리 전용 세션의 컨텍스트 사용률이 이 값을 넘으면 새 세션으로 바꾼다
HEAD_BACKFILL_TOPICS_PER_RUN = 10
HEAD_TURNS_PER_HOUR_MAX = 60                     # 한 시간에 시작하는 정리 턴 수 상한
HEAD_RETRY_BACKOFF_SECONDS = (60, 300, 1800)     # 시도 차수별 다음 시도까지의 대기
HEAD_PAUSE_ON_RATE_LIMIT_MINUTES = 30
HEAD_PAUSE_ON_UNAVAILABLE_MINUTES = 5            # Hermes에 연결되지 않거나 Hermes 쪽에서 끊겼을 때 정리를 쉬는 시간
HEAD_RESUMMARIZE_AFTER_REWRITES = 20             # 마지막 전체 재요약 뒤 고쳐 쓴 횟수가 이 값을 넘으면 원문 전체로 다시 요약한다
HEAD_JOBS_RETENTION_DAYS = 30
HEAD_HISTORY_KEEP_VERSIONS = 10
HEAD_REVERTIBLE_RUNS = 5
HEAD_MEMORY_GEN = 2                              # 정리 방식 세대. 정리 물음이나 답 형식을 바꿀 때 올린다
HEAD_REQUEST_ID_MAX_CHARS = 64
# 헤드 저장소와 위임 보고(V7.7, 계약 3절·6절 **헤드 저장소**·**위임과 자동 보고**)
HEAD_FILES_DIR = "head_files"                    # `$HERMES_HOME/hejo_app/head_files/<file_id>`(폴더 700, 파일 600)
HEAD_FILES_MARKER = "[HEJO 헤드 저장소]"         # 헤드 전달 맥락의 저장소 줄 첫머리
HEAD_FILE_MAX_BYTES = ATTACHMENT_MAX_BYTES       # 저장소 파일 하나의 상한(사본이 첨부 한도를 넘지 않게)
HEAD_FILES_MAX_COUNT = 500                       # 저장소 파일 수 상한
HEAD_FILES_MAX_TOTAL_BYTES = 2 * 1024 * 1024 * 1024  # 저장소 전체 바이트 상한(2 GiB)
HEAD_FILES_LIST_MAX = 100                        # 도구 `files`가 돌려주는 행 수 상한(최근 것부터)
HEAD_INSTRUCTION_MAX_CHARS = 4000                # `connect`의 지시문 글자 수 상한
HEAD_ORIGIN_QUOTE_MAX_CHARS = 1000               # 대신 쓴 글의 브리핑에 넣는 사용자 원문 인용 글자 수 상한
HEAD_RELAY_MARKER = "[HEJO 위임 결과]"           # 보고 턴 글의 첫 줄
HEAD_RELAY_MAX_CHARS = 6000                      # 보고 턴에 넣는 직원 답 글자 수 상한
HEAD_DELEGATE_MAX_ROUNDS = 3                     # 사용자 글 하나에서 자동으로 이어지는 넘기기 차수 상한
HEAD_RELAY_MAX_ATTEMPTS = 3                      # 재시작으로 끊긴 보고를 자동으로 다시 만드는 횟수 상한
HEAD_TIMEZONE = "Asia/Seoul"                     # "서로 다른 날"을 세는 시간대(예약 기능과 같다)
# 먼저 말 걸기(V7.8, 계약 3절·6절 **먼저 말 걸기**·9.7절 9번)
HEAD_WAKE_MARKER = "[HEJO 챙길 일]"              # 깨우기 턴 글의 첫 줄
HEAD_WAKE_TOPIC_TITLE = "챙길 일"                # 깨우기 글이 쌓이는 관제실 주제의 제목
HEAD_WAKE_TOPIC_INTRO = "이 주제에는 다시 볼 날짜가 된 일을 제가 먼저 알려 드립니다. 답하시면 이어서 도와드릴게요."  # 그 주제의 안내 글(헤드가 쓴 글로 넣는다)
HEAD_WAKE_ID_PREFIX = "wake_"                    # 깨우기 id 접두(`deliveries.head_wake`, `head_reminders.wake_id`)
HEAD_WAKE_TICK_SECONDS = 60                      # 깨우기 틱 간격
HEAD_WAKE_MAX_ITEMS = 10                         # 한 깨우기에 묶는 최대 항목 수
HEAD_WAKE_PAGE = 50                              # 후보를 한 번에 읽는 건수(결과를 제한하지 않는다)
HEAD_WAKE_BODY_MAX_CHARS = 200                   # 깨우기 글의 항목 본문 한도
HEAD_WAKE_TEXT_MAX_CHARS = 4000                  # 깨우기 글 전체 한도(넘는 항목은 다음 깨우기로)
HEAD_WAKE_MAX_ATTEMPTS = 3                       # 항목별 실패 허용 횟수
HEAD_WAKE_RETRY_MINUTES = 30                     # 깨우기가 실패로 정산된 뒤 다음 깨우기까지의 간격
HEAD_WAKE_DAILY_LIMIT_DEFAULT = 3                # 하루 한도 기본값
HEAD_WAKE_DAILY_LIMIT_MAX = 20                   # 하루 한도 상한
HEAD_QUIET_START_DEFAULT = "22:00"               # 조용한 시간 시작 기본값(`HEAD_TIMEZONE`)
HEAD_QUIET_END_DEFAULT = "08:00"                 # 조용한 시간 끝 기본값
HEAD_PROACTIVE_META_KEY = "head_proactive"       # `meta`의 먼저 말 걸기 설정(JSON `{revision, enabled, daily_limit, quiet_start, quiet_end}`)
HEAD_SMS_WAKE_PREFIX = "swk_"                    # 문자 알림 전달의 깨우기 id 접두(`deliveries.head_wake`, `ids.new_id("sms_wake")`)
HEAD_SMS_CARD_HOURS = 24                         # 문자 확인 카드가 유효한 시간
HEAD_SMS_SEND_MAX_CHARS = 2000                   # 보낼 문자의 최대 글자 수
HEAD_SMS_READ_DEFAULT = 20                       # 읽기 도구의 기본 건수
HEAD_SMS_READ_MAX = 50                           # 읽기 도구의 최대 건수
HEAD_SMS_TICK_SECONDS = 60                       # 새 문자를 보는 간격
HEAD_SMS_SETTLE_SECONDS = 60                     # 마지막 문자 뒤 기다리는 시간(이어 오는 문자를 한 번에 본다)
HEAD_SMS_SETTLE_MAX_SECONDS = 300                # 처음 문자부터 기다리는 최대 시간
HEAD_SMS_TURN_GAP_SECONDS = 300                  # 문자 알림 턴 사이의 최소 간격
HEAD_SMS_MAX_ITEMS = 20                          # 한 알림 턴에 싣는 최대 문자 수
HEAD_SMS_ITEM_MAX_CHARS = 300                    # 알림 글의 문자 하나 한도
HEAD_SMS_WAKE_MAX_CHARS = 4000                   # 알림 글 전체 한도(넘는 문자는 다음 알림으로)
HEAD_SMS_MAX_AGE_HOURS = 24                      # 이보다 오래된 문자는 알리지 않는다
HEAD_SMS_RETRY_MINUTES = 30                      # 알림 턴이 실패한 뒤 다음 시도까지의 간격
HEAD_SMS_MAX_ATTEMPTS = 3                        # 같은 묶음의 시도 횟수. 넘으면 그 묶음을 넘긴다
HEAD_SMS_REMIND_MAX = 2                          # 헤드가 스스로 정하는 다시 알림의 횟수(문자 하나에)
HEAD_WAKE_TOPIC_META_KEY = "head_wake_topic_id"  # `meta`의 `챙길 일` 주제 id
HEAD_WAKE_DAY_META_KEY = "head_wake_day"         # `meta`의 오늘 한도에 센 수(JSON `{date, count}`)
HEAD_WAKE_RETRY_META_KEY = "head_wake_retry_at"  # `meta`의 실패 뒤 다시 시도할 수 있는 시각(없으면 간격 없음)
HEAD_GUARD_STATE_MODULE = "_hejo_app_tool_guard"  # 관문 준비 상태를 두는 프로세스 공용 자리(`sys.modules`의 이름). 플러그인 등록 쪽과 대시보드 런타임이 모듈 인스턴스가 달라도 같은 집합을 본다
HEAD_HOLD_GUARD = "guard_unavailable"            # `HeadProactive.hold`: 도구 관문이 준비되지 않음
HEAD_HOLD_RETRY = "retry_wait"                   # `HeadProactive.hold`: 실패 뒤 다시 시도까지 기다리는 중

# 계약 6절 **후속 답**: 백그라운드 작업이 끝나 Hermes가 스스로 시작한 차례의 답을 새 직원 답으로 보여 준다.
FOLLOW_UP_WATCH_HOURS = 24                       # 쉬는 세션의 자동 차례를 듣고, 놓친 답을 채우는 시간
FOLLOW_UP_WATCH_MAX_SESSIONS = 20                # 시작할 때 다시 듣는 세션 수 상한

# 계약 6절 **아티팩트**
ARTIFACT_KINDS = ("document", "table", "web", "image", "file")
ARTIFACT_MAX_CHARS = 100_000                     # 한 판의 내용 최대 글자 수
ARTIFACT_PER_REPLY_MAX = 10                      # 답 하나에서 저장하는 아티팩트 수
ARTIFACT_FILES_PER_REPLY_MAX = 3                 # 답 하나에서 사본을 만드는 파일 수
ARTIFACT_FILE_MAX_BYTES = 16 * 1024 * 1024       # 파일 사본 하나의 크기 상한
ARTIFACT_TITLE_MAX_CHARS = 120
ARTIFACT_NOTE_MAX_CHARS = 120
ARTIFACT_QUOTE_MAX_CHARS = 4000
ARTIFACT_PREVIEW_CHARS = 600                     # 목록의 내용 앞부분
ARTIFACT_SEARCH_MAX_CHARS = 200
ARTIFACT_COLLECTION_NAME_MAX_CHARS = 60
ARTIFACT_BATCH_MAX = 100
ARTIFACTS_LIMIT_DEFAULT = 24
ARTIFACTS_LIMIT_MAX = 40
ARTIFACT_TRASH_DAYS = 30                         # 지운 것을 되살릴 수 있는 날 수
ARTIFACT_DAILY_TIME = "08:00"                    # 매일 새로 만들기 시각(서울)
ARTIFACT_GUIDE_MARKER = "[HEJO 아티팩트 안내]"
ARTIFACT_GUIDE_MAX_LINES = 8

# 계약 6절 **헤드 브라우저 미리보기**: 전달이 브라우저 도구를 시작한 적이 있을 때만 화면을 준다(`deliveries.browser_used`).
# 브라우저 도구는 이름이 `browser_`로 시작하거나 `hejo_secure_input`인 도구다. 이 정의는 여기 한 곳에만 둔다.
BROWSER_TOOL_PREFIX = "browser_"
BROWSER_TOOL_NAMES = ("hejo_secure_input",)


def is_browser_tool(name: str) -> bool:
    """도구 이름이 브라우저 도구인가(`browser_` 접두 또는 `hejo_secure_input`). `hejo_browser`·`browser`는 아니다."""
    return name.startswith(BROWSER_TOOL_PREFIX) or name in BROWSER_TOOL_NAMES
