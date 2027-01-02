"""계약 10절 저장 관계: `$HERMES_HOME/hejo_app/hejo.db`(SQLite, 시작 프로필 기준 고정), 스키마 버전 테이블.

- 이름이 확정된 표(`topic_sessions`·`messages`·`deliveries`)의 컬럼 이름은 계약 그대로이고, 컬럼 추가는 자유다.
- 이행(migration)이 실패하거나 코드보다 새 DB를 만나면 DB를 건드리지 않고 `StoreError`를 올린다(조용한 초기화 금지).
- 모든 접근은 이벤트 루프 스레드 하나에서 일어난다고 가정하고 연결 하나를 쓴다(`check_same_thread=False` + 잠금).
"""

from __future__ import annotations

import hashlib
import secrets
import sqlite3
import threading
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterator

from .clock import Clock, format_ts

SCHEMA_VERSION = 4

_SCHEMA_V1 = """
CREATE TABLE schema_version (version INTEGER NOT NULL, applied_at TEXT NOT NULL);
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

CREATE TABLE projects (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  lead_profile TEXT,
  next_flight_no INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE project_members (
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  profile TEXT NOT NULL,
  display_name TEXT NOT NULL,
  role TEXT,
  joined_at TEXT NOT NULL,
  PRIMARY KEY (project_id, profile)
);
CREATE TABLE topics (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  flight_no INTEGER NOT NULL,
  title TEXT NOT NULL,
  archived INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  last_message_at TEXT,
  announced TEXT,
  UNIQUE (project_id, flight_no)
);
CREATE TABLE topic_sessions (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  profile TEXT NOT NULL,
  hermes_session_id TEXT,
  last_seen_seq INTEGER NOT NULL DEFAULT 0,
  context_used INTEGER,
  context_limit INTEGER,
  context_percent INTEGER,
  context_updated_at TEXT,
  created_at TEXT NOT NULL,
  UNIQUE (topic_id, profile)
);
CREATE TABLE messages (
  id TEXT PRIMARY KEY,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  seq INTEGER NOT NULL,
  author_kind TEXT NOT NULL,
  author_profile TEXT,
  delivery_id TEXT,
  text TEXT NOT NULL DEFAULT '',
  state TEXT NOT NULL,
  error_code TEXT,
  error_message TEXT,
  recipients TEXT,
  cleared INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  completed_at TEXT,
  completed_ord INTEGER,
  UNIQUE (topic_id, seq)
);
CREATE TABLE deliveries (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  project_id TEXT NOT NULL,
  recipient_profile TEXT NOT NULL,
  topic_session TEXT NOT NULL REFERENCES topic_sessions(id) ON DELETE CASCADE,
  state TEXT NOT NULL,
  reply_message_id TEXT,
  error_code TEXT,
  error_message TEXT,
  created_at TEXT NOT NULL,
  started_at TEXT,
  finished_at TEXT,
  finished_ord INTEGER
);
CREATE INDEX deliveries_state ON deliveries(state);
CREATE INDEX deliveries_topic ON deliveries(topic_id);
CREATE TABLE pending (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  kind TEXT NOT NULL,
  project_id TEXT NOT NULL,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  delivery_id TEXT NOT NULL,
  profile TEXT NOT NULL,
  hermes_request_id TEXT,
  payload TEXT NOT NULL,
  state TEXT NOT NULL,
  resolution TEXT,
  resolved_by TEXT,
  created_at TEXT NOT NULL,
  resolved_at TEXT
);
CREATE INDEX pending_state ON pending(state);
CREATE TABLE topic_grants (
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  pattern_key TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (topic_id, pattern_key)
);
CREATE TABLE agent_settings (
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  profile TEXT NOT NULL,
  model_provider TEXT,
  model_id TEXT,
  reasoning TEXT,
  permission TEXT NOT NULL DEFAULT 'Ask',
  apply_report TEXT,
  updated_at TEXT NOT NULL,
  PRIMARY KEY (topic_id, profile)
);
CREATE TABLE agent_status (
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  profile TEXT NOT NULL,
  status TEXT NOT NULL,
  PRIMARY KEY (project_id, profile)
);
CREATE TABLE hired_profiles (
  name TEXT PRIMARY KEY,
  display_name TEXT NOT NULL,
  role TEXT,
  created_at TEXT NOT NULL
);
CREATE TABLE events (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL,
  data TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE TABLE topic_departures (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  topic_id TEXT NOT NULL,
  project_id TEXT NOT NULL,
  departed_at TEXT NOT NULL
);
"""

# 6단계(1→2): 첨부·활동·전송 멱등 키. 기존 표의 데이터는 그대로 두고(제자리 이전) 표와 컬럼만 더한다.
_SCHEMA_V2 = """
CREATE TABLE attachments (
  id TEXT PRIMARY KEY,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  mime TEXT NOT NULL,
  size INTEGER NOT NULL,
  kind TEXT NOT NULL,
  path TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX attachments_topic ON attachments(topic_id);
CREATE TABLE message_activities (
  ord INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  name TEXT NOT NULL,
  label TEXT NOT NULL,
  context TEXT,
  state TEXT NOT NULL,
  started_at TEXT NOT NULL,
  ended_at TEXT
);
CREATE INDEX message_activities_message ON message_activities(message_id);
CREATE TABLE client_messages (
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  client_message_id TEXT NOT NULL,
  response TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (topic_id, client_message_id)
);
ALTER TABLE messages ADD COLUMN attachment_ids TEXT;
ALTER TABLE messages ADD COLUMN activities_truncated INTEGER NOT NULL DEFAULT 0;
ALTER TABLE deliveries ADD COLUMN steer_of TEXT;
ALTER TABLE projects ADD COLUMN workspace_path TEXT;
ALTER TABLE topic_sessions ADD COLUMN cwd TEXT
"""

# 10단계(2→3): 고객 채널(+ 보완 1의 `projects.customer_connected_at`: 번호는 3 그대로이고 이미 3인 DB에는 `_ensure_customer_connected_at`이
# 열만 더한다). 새 열은 모두 NULL 허용이고 기존 행은 그대로다(연결 없음·출처 없음·카드 없음). UNIQUE는 SQLite가 ADD COLUMN에
# 붙이지 못하므로 유일 인덱스로 둔다(NULL은 여럿 허용).
_SCHEMA_V3 = """
ALTER TABLE projects ADD COLUMN customer_channel TEXT;
ALTER TABLE projects ADD COLUMN customer_connected_at TEXT;
ALTER TABLE topics ADD COLUMN origin TEXT;
ALTER TABLE topics ADD COLUMN origin_session_id TEXT;
ALTER TABLE messages ADD COLUMN card TEXT;
ALTER TABLE messages ADD COLUMN hermes_message_uid TEXT;
CREATE UNIQUE INDEX topics_origin_session_id ON topics(origin_session_id);
CREATE UNIQUE INDEX messages_topic_hermes_uid ON messages(topic_id, hermes_message_uid)
""".strip()

# 헤드 기억(계약 10절 '스키마 3 안의 추가(헤드 기억)'). 번호를 올리지 않고 시작할 때 없으면 만든다(`Store._ensure_head`).
# 주제·프로젝트가 지워지면 그 기억·출처·정리 위치가 함께 지워진다(CASCADE). `head_memory.seq`는 색인의 rowid다.
_HEAD_TABLES = """
CREATE TABLE IF NOT EXISTS head_memory (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  kind TEXT NOT NULL,
  project_id TEXT REFERENCES projects(id) ON DELETE CASCADE,
  topic_id TEXT REFERENCES topics(id) ON DELETE CASCADE,
  line TEXT NOT NULL,
  body TEXT NOT NULL DEFAULT '',
  keywords TEXT NOT NULL DEFAULT '',
  sensitive INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'active',
  valid_from TEXT,
  valid_to TEXT,
  superseded_by TEXT,
  user_confirmed INTEGER NOT NULL DEFAULT 0,
  use_count INTEGER NOT NULL DEFAULT 0,
  last_used_at TEXT,
  version INTEGER NOT NULL DEFAULT 1,
  gen INTEGER NOT NULL DEFAULT 1,
  rewrites INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  zone TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS head_memory_topic ON head_memory(topic_id);
CREATE INDEX IF NOT EXISTS head_memory_status ON head_memory(status, kind);
CREATE TABLE IF NOT EXISTS head_memory_sources (
  memory_id TEXT NOT NULL REFERENCES head_memory(id) ON DELETE CASCADE,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  seq_from INTEGER NOT NULL,
  seq_to INTEGER NOT NULL,
  profiles TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX IF NOT EXISTS head_memory_sources_memory ON head_memory_sources(memory_id);
CREATE TABLE IF NOT EXISTS head_memory_links (
  from_id TEXT NOT NULL REFERENCES head_memory(id) ON DELETE CASCADE,
  to_id TEXT NOT NULL REFERENCES head_memory(id) ON DELETE CASCADE,
  relation TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (from_id, to_id, relation)
);
CREATE TABLE IF NOT EXISTS head_memory_history (
  ord INTEGER PRIMARY KEY AUTOINCREMENT,
  memory_id TEXT NOT NULL REFERENCES head_memory(id) ON DELETE CASCADE,
  version INTEGER NOT NULL,
  snapshot TEXT NOT NULL,
  run_id TEXT,
  reason TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS head_memory_history_memory ON head_memory_history(memory_id);
CREATE INDEX IF NOT EXISTS head_memory_history_run ON head_memory_history(run_id);
CREATE TABLE IF NOT EXISTS head_cursor (
  topic_id TEXT PRIMARY KEY REFERENCES topics(id) ON DELETE CASCADE,
  last_seq INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS head_jobs (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  kind TEXT NOT NULL,
  target TEXT NOT NULL DEFAULT '',
  state TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  error_code TEXT,
  request_id TEXT,
  digest TEXT,
  not_before TEXT,
  result TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS head_jobs_state ON head_jobs(state, not_before);
CREATE UNIQUE INDEX IF NOT EXISTS head_jobs_request ON head_jobs(request_id);
CREATE TABLE IF NOT EXISTS head_scope (
  profile TEXT PRIMARY KEY,
  managed INTEGER NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS head_files (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  mime TEXT NOT NULL,
  size INTEGER NOT NULL,
  kind TEXT NOT NULL,
  source TEXT NOT NULL,
  origin_topic_id TEXT,
  origin_message_id TEXT,
  attachment_id TEXT UNIQUE,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS head_files_message ON head_files(origin_message_id);
CREATE TABLE IF NOT EXISTS head_delegations (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  head_profile TEXT NOT NULL,
  origin_topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  origin_message_id TEXT NOT NULL,
  origin_delivery_id TEXT NOT NULL,
  origin_session_id TEXT NOT NULL,
  target_profile TEXT NOT NULL,
  target_topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  target_message_id TEXT NOT NULL,
  target_delivery_id TEXT NOT NULL UNIQUE,
  created_topic INTEGER NOT NULL DEFAULT 0,
  digest TEXT NOT NULL,
  round INTEGER NOT NULL DEFAULT 1,
  state TEXT NOT NULL,
  report_delivery_id TEXT,
  report_attempts INTEGER NOT NULL DEFAULT 0,
  stopped_by_user INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  reported_at TEXT
);
CREATE INDEX IF NOT EXISTS head_delegations_origin ON head_delegations(origin_delivery_id);
CREATE INDEX IF NOT EXISTS head_delegations_report ON head_delegations(report_delivery_id);
CREATE INDEX IF NOT EXISTS head_delegations_state ON head_delegations(state);
CREATE TABLE IF NOT EXISTS payment_screens (
  delegation_id TEXT PRIMARY KEY NOT NULL REFERENCES head_delegations(id) ON DELETE CASCADE,
  attachment_id TEXT UNIQUE NOT NULL REFERENCES attachments(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS head_reminders (
  memory_id TEXT PRIMARY KEY REFERENCES head_memory(id) ON DELETE CASCADE,
  due_at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending',
  requested INTEGER NOT NULL DEFAULT 0,
  attempts INTEGER NOT NULL DEFAULT 0,
  wake_id TEXT,
  sent_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS head_reminders_due ON head_reminders(state, due_at);
CREATE TABLE IF NOT EXISTS head_setting_changes (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  card_id TEXT,
  head_profile TEXT NOT NULL,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  delivery_id TEXT NOT NULL,
  origin_key TEXT NOT NULL,
  digest TEXT NOT NULL,
  key TEXT NOT NULL,
  area TEXT NOT NULL,
  at TEXT NOT NULL,
  label TEXT NOT NULL,
  target_label TEXT NOT NULL DEFAULT '',
  before_value TEXT,
  after_value TEXT NOT NULL,
  before_label TEXT NOT NULL,
  after_label TEXT NOT NULL,
  note TEXT,
  mac_only INTEGER NOT NULL DEFAULT 0,
  undoable INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL,
  created_at TEXT NOT NULL,
  sent_at TEXT,
  resolved_at TEXT,
  UNIQUE(topic_id, origin_key, digest)
);
CREATE INDEX IF NOT EXISTS head_setting_changes_delivery ON head_setting_changes(delivery_id);
CREATE INDEX IF NOT EXISTS head_setting_changes_state ON head_setting_changes(state);
CREATE TABLE IF NOT EXISTS app_settings (
  kind TEXT NOT NULL CHECK(kind IN ('want', 'mac')),
  id TEXT NOT NULL,
  revision INTEGER NOT NULL DEFAULT 0,
  body TEXT NOT NULL,
  seen_at TEXT NOT NULL,
  PRIMARY KEY(kind, id)
);
CREATE TABLE IF NOT EXISTS head_sms_cards (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  head_profile TEXT NOT NULL,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  delivery_id TEXT NOT NULL,
  origin_key TEXT NOT NULL,
  target TEXT NOT NULL,
  name TEXT NOT NULL,
  handle TEXT NOT NULL,
  is_group INTEGER NOT NULL DEFAULT 0,
  text TEXT NOT NULL,
  note TEXT,
  state TEXT NOT NULL,
  created_at TEXT NOT NULL,
  resolved_at TEXT
);
CREATE INDEX IF NOT EXISTS head_sms_cards_delivery ON head_sms_cards(delivery_id);
CREATE INDEX IF NOT EXISTS head_sms_cards_topic ON head_sms_cards(topic_id, origin_key);
CREATE INDEX IF NOT EXISTS head_sms_cards_state ON head_sms_cards(state);
CREATE TABLE IF NOT EXISTS head_sms_state (
  id INTEGER PRIMARY KEY CHECK(id = 1),
  enabled INTEGER NOT NULL DEFAULT 0,
  alerts INTEGER NOT NULL DEFAULT 0,
  cursor INTEGER,
  generation TEXT,
  batch TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  last_wake_at TEXT,
  retry_at TEXT
);
CREATE TABLE IF NOT EXISTS head_sms_reminders (
  message_id INTEGER PRIMARY KEY,
  chat_id INTEGER NOT NULL,
  remind_at TEXT NOT NULL,
  requested INTEGER NOT NULL DEFAULT 0,
  count INTEGER NOT NULL DEFAULT 0,
  wake_id TEXT,
  created_at TEXT NOT NULL
)
""".strip()

# (표, 열, 정의). `messages.head_route`는 연결된 글의 `route`(JSON), `messages.head_brief`는 그 글의 전달에만 붙는 브리핑이다.
# `topic_sessions.head_*`는 헤드 안내·목차를 붙인 시각, 기억별 마지막으로 붙인 턴(JSON), 이 세션의 헤드 턴 번호다.
_HEAD_COLUMNS = (
    ("messages", "head_route", "TEXT"),
    ("messages", "head_brief", "TEXT"),
    ("topic_sessions", "head_guide_sent_at", "TEXT"),
    ("topic_sessions", "head_index_sent_at", "TEXT"),
    ("topic_sessions", "head_recall", "TEXT"),
    ("topic_sessions", "head_turn_no", "INTEGER NOT NULL DEFAULT 0"),
    ("deliveries", "head_relay", "TEXT"),  # 보고 전달에만: 위임 기록 id(V7.7). 그 턴의 글은 `Relay.text`로 만든다
    ("deliveries", "head_wake", "TEXT"),   # 깨우기 전달에만: 깨우기 id(V7.8). 그 턴의 글은 `Head.wake_text`로 만든다
    ("deliveries", "follow_up_of", "TEXT"),  # 후속 전달에만: 그 세션에서 바로 앞에 실행된 일반 전달 id(6절 **후속 답**)
    ("head_memory", "zone", "TEXT NOT NULL DEFAULT ''"),  # 「HEJO 개발」 구역의 소속(`head/types.py`의 `ZONE_*`). 기존 행은 빈 글(미분류)
)

# 헤드가 개발 기억 구역에서 뺀 항목만 담는 작은 색인. 구역 판정이 항목마다 "같은 종류의 뺀 항목과 출처가 겹치는가"를 묻는다
_HEAD_ZONE_OUT_INDEX = "CREATE INDEX IF NOT EXISTS head_memory_zone_out ON head_memory(kind) WHERE zone = 'out'"

# 글자 조각 색인. FTS5 가상 표는 CASCADE로 지워지지 않으므로 `head_memory` 행의 추가·수정·삭제에 맞춰 트리거가 고친다.
_HEAD_FTS = "CREATE VIRTUAL TABLE IF NOT EXISTS head_memory_fts USING fts5(line, body, keywords, tokenize='trigram')"
_HEAD_FTS_TRIGGERS = (
    "CREATE TRIGGER IF NOT EXISTS head_memory_fts_ai AFTER INSERT ON head_memory BEGIN "
    "INSERT INTO head_memory_fts(rowid, line, body, keywords) VALUES (new.seq, new.line, new.body, new.keywords); END",
    "CREATE TRIGGER IF NOT EXISTS head_memory_fts_ad AFTER DELETE ON head_memory BEGIN "
    "DELETE FROM head_memory_fts WHERE rowid = old.seq; END",
    "CREATE TRIGGER IF NOT EXISTS head_memory_fts_au AFTER UPDATE OF line, body, keywords ON head_memory BEGIN "
    "UPDATE head_memory_fts SET line = new.line, body = new.body, keywords = new.keywords WHERE rowid = old.seq; END",
)

# (버전, SQL). 새 버전은 뒤에 더한다. 이행은 한 트랜잭션이고 실패하면 되돌린다.
_SCHEMA_V4 = """
CREATE TABLE IF NOT EXISTS answer_ratings (
  message_id TEXT PRIMARY KEY NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  is_head INTEGER NOT NULL DEFAULT 0 CHECK(is_head IN (0, 1)),
  memory_ids TEXT NOT NULL DEFAULT '[]',
  rating TEXT CHECK(rating IN ('good', 'neutral', 'bad')),
  rated_at TEXT,
  revision INTEGER NOT NULL DEFAULT 0,
  notified_revision INTEGER NOT NULL DEFAULT 0
);
"""

# 계약 10절 '스키마 4 안의 추가(아티팩트)'. 번호는 올리지 않는다. 이 표에 닿는 모듈은 `artifacts/repo.py`뿐이다.
_ARTIFACT_TABLES = """
CREATE TABLE IF NOT EXISTS artifacts (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  topic_id TEXT REFERENCES topics(id) ON DELETE SET NULL,
  project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
  project_name TEXT NOT NULL DEFAULT '',
  flight_code TEXT NOT NULL DEFAULT '',
  profile TEXT NOT NULL,
  slug TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('document', 'table', 'web', 'image', 'file')),
  title TEXT NOT NULL,
  title_by_user INTEGER NOT NULL DEFAULT 0,
  version INTEGER NOT NULL DEFAULT 1,
  opened_version INTEGER NOT NULL DEFAULT 0,
  told_version INTEGER NOT NULL DEFAULT 1,
  pinned INTEGER NOT NULL DEFAULT 0,
  protected INTEGER NOT NULL DEFAULT 0,
  trashed_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  updated_ord INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS artifacts_slug ON artifacts(topic_id, slug) WHERE trashed_at IS NULL;
CREATE INDEX IF NOT EXISTS artifacts_recent ON artifacts(updated_ord);
CREATE INDEX IF NOT EXISTS artifacts_project ON artifacts(project_id);
CREATE TABLE IF NOT EXISTS artifact_versions (
  artifact_id TEXT NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
  version INTEGER NOT NULL,
  kind TEXT NOT NULL,
  content TEXT NOT NULL DEFAULT '',
  origin TEXT NOT NULL CHECK(origin IN ('agent', 'user', 'revert')),
  note TEXT NOT NULL DEFAULT '',
  message_id TEXT REFERENCES messages(id) ON DELETE SET NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (artifact_id, version)
);
CREATE INDEX IF NOT EXISTS artifact_versions_message ON artifact_versions(message_id);
CREATE TABLE IF NOT EXISTS artifact_repeats (
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  artifact_id TEXT NOT NULL,
  version INTEGER NOT NULL,
  PRIMARY KEY (message_id, artifact_id),
  FOREIGN KEY (artifact_id, version) REFERENCES artifact_versions(artifact_id, version) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS artifact_repeats_version ON artifact_repeats(artifact_id, version);
CREATE TABLE IF NOT EXISTS artifact_blobs (
  artifact_id TEXT NOT NULL,
  version INTEGER NOT NULL,
  name TEXT NOT NULL,
  mime TEXT NOT NULL,
  size INTEGER NOT NULL,
  bytes BLOB NOT NULL,
  PRIMARY KEY (artifact_id, version),
  FOREIGN KEY (artifact_id, version) REFERENCES artifact_versions(artifact_id, version) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS artifact_collections (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS artifact_collection_items (
  collection_id TEXT NOT NULL REFERENCES artifact_collections(id) ON DELETE CASCADE,
  artifact_id TEXT NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
  PRIMARY KEY (collection_id, artifact_id)
);
CREATE INDEX IF NOT EXISTS artifact_items_artifact ON artifact_collection_items(artifact_id);
CREATE TABLE IF NOT EXISTS artifact_requests (
  message_id TEXT PRIMARY KEY NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
  mode TEXT NOT NULL CHECK(mode IN ('create', 'revise')),
  artifact_id TEXT REFERENCES artifacts(id) ON DELETE CASCADE,
  version INTEGER,
  quote TEXT,
  dismissed_at TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS artifact_requests_artifact ON artifact_requests(artifact_id);
"""

_ARTIFACT_COLUMNS = (
    ("topic_sessions", "artifact_guide_sent_at", "TEXT"),
    ("daily_jobs", "artifact_id", "TEXT REFERENCES artifacts(id) ON DELETE CASCADE"),
)

# 삭제 규칙의 유일한 판정: 주제가 지워질 때(프로젝트 연쇄 삭제 포함) 고정하지 않은 것과 지운 것은 함께 사라지고 고정한 것만 남는다.
# 남는 것에는 그 주제의 개인 기억 보호 표시를 옮긴다. 트리거라서 옛 플러그인으로 되돌려도 지켜진다.
_ARTIFACT_TRIGGER = (
    "CREATE TRIGGER IF NOT EXISTS artifacts_topic_delete BEFORE DELETE ON topics BEGIN "
    "DELETE FROM artifacts WHERE topic_id = OLD.id AND (pinned = 0 OR trashed_at IS NOT NULL); "
    "UPDATE artifacts SET protected = 1 WHERE topic_id = OLD.id "
    "AND EXISTS (SELECT 1 FROM meta WHERE key = 'recall.topic.' || OLD.id); END"
)

# 계약 10절 **예약**. 번호는 올리지 않는다. 이 두 표에 닿는 모듈은 `schedules/book.py`뿐이다.
_SCHEDULE_TABLES = """
CREATE TABLE IF NOT EXISTS schedule_jobs (
  key               TEXT PRIMARY KEY,
  profile           TEXT NOT NULL,
  job_id            TEXT,
  owner             TEXT NOT NULL CHECK (owner IN ('chat','head','app')),
  state             TEXT NOT NULL CHECK (state IN ('making','created','ready')),
  name              TEXT NOT NULL,
  draft             TEXT,
  wants_topic       INTEGER NOT NULL DEFAULT 0,
  topic_id          TEXT REFERENCES topics(id) ON DELETE SET NULL,
  since             TEXT NOT NULL,
  pause_note        TEXT,
  paused_at         TEXT,
  seen_execution_id TEXT,
  UNIQUE(profile, job_id)
);
CREATE TABLE IF NOT EXISTS schedule_results (
  profile    TEXT NOT NULL,
  run_key    TEXT NOT NULL,
  job_id     TEXT NOT NULL,
  topic_id   TEXT REFERENCES topics(id) ON DELETE CASCADE,
  message_id TEXT,
  name       TEXT NOT NULL,
  ok         INTEGER NOT NULL,
  at         TEXT NOT NULL,
  PRIMARY KEY (profile, run_key)
);
CREATE INDEX IF NOT EXISTS schedule_results_message ON schedule_results(message_id);
CREATE INDEX IF NOT EXISTS schedule_results_topic ON schedule_results(topic_id);
"""

# 계약 10절 **아이폰 알림 등록**. 번호는 올리지 않는다. 이 표에 닿는 모듈은 `push/book.py`뿐이다.
_PUSH_TABLE = """
CREATE TABLE IF NOT EXISTS push_subscriptions (
  id TEXT PRIMARY KEY,
  endpoint TEXT NOT NULL UNIQUE,
  p256dh TEXT NOT NULL,
  auth TEXT NOT NULL,
  key_id TEXT NOT NULL,
  kinds TEXT NOT NULL,
  rev INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL,
  seen_at TEXT NOT NULL,
  last_ok_at TEXT,
  last_error TEXT
)
"""

MIGRATIONS: list[tuple[int, str]] = [(1, _SCHEMA_V1), (2, _SCHEMA_V2), (3, _SCHEMA_V3), (4, _SCHEMA_V4)]


_TOPIC_GROUP_TABLES = (
    "CREATE UNIQUE INDEX IF NOT EXISTS topics_project_id ON topics(project_id, id)",  # 아래 복합 외래 키가 가리킨다
    "CREATE TABLE IF NOT EXISTS topic_groups ("
    "id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, code TEXT, name TEXT NOT NULL, "
    "name_key TEXT NOT NULL, color_key TEXT NOT NULL, position INTEGER NOT NULL, "
    "UNIQUE(project_id, name_key), UNIQUE(project_id, code), UNIQUE(project_id, id))",
    "CREATE TABLE IF NOT EXISTS topic_group_members ("
    "topic_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, group_id TEXT, source TEXT NOT NULL CHECK (source IN ('auto', 'manual')), "
    "FOREIGN KEY (project_id, topic_id) REFERENCES topics(project_id, id) ON DELETE CASCADE, "
    "FOREIGN KEY (project_id, group_id) REFERENCES topic_groups(project_id, id) ON DELETE CASCADE)",
    "CREATE INDEX IF NOT EXISTS topic_group_members_group ON topic_group_members(project_id, group_id)",
    "CREATE TABLE IF NOT EXISTS topic_group_state ("
    "project_id TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, revision INTEGER NOT NULL, request_id TEXT, state TEXT, "
    "total INTEGER NOT NULL DEFAULT 0, processed INTEGER NOT NULL DEFAULT 0, assigned INTEGER NOT NULL DEFAULT 0, "
    "failed INTEGER NOT NULL DEFAULT 0)",
    "CREATE TABLE IF NOT EXISTS topic_group_queue ("
    "topic_id TEXT PRIMARY KEY REFERENCES topics(id) ON DELETE CASCADE, "
    "project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, request_id TEXT NOT NULL, title_digest TEXT NOT NULL)",
)


class StoreError(Exception):
    """DB를 열 수 없거나 이행할 수 없음. API에서는 503 `db_unavailable`."""


@dataclass(frozen=True)
class ExecutingTurn:
    """지금 Hermes가 실행 중인 차례의 전달. `relay_id`·`wake_id`는 후속 전달이면 `follow_up_of` 전달의 값이다."""

    id: str
    message_id: str
    topic_session: str
    topic_id: str
    reply_message_id: str | None
    follow_up_of: str | None
    relay_id: str | None
    wake_id: str | None


class Store:
    def __init__(self, path: Path | str, clock: Clock):
        self.path = Path(path)
        self.clock = clock
        self._lock = threading.RLock()
        self._depth = 0
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            self.conn = sqlite3.connect(str(self.path), check_same_thread=False, isolation_level=None, timeout=10)
            self.conn.row_factory = sqlite3.Row
            self.conn.execute("PRAGMA foreign_keys = ON")
            self.conn.execute("PRAGMA journal_mode = WAL")
            self.conn.execute("PRAGMA synchronous = NORMAL")
            self._migrate()
        except (sqlite3.Error, OSError) as exc:
            raise StoreError(f"플러그인 DB를 열 수 없습니다: {type(exc).__name__}") from exc

    # -- 이행 ---------------------------------------------------------------------------------------------
    def _migrate(self) -> None:
        has_version = self.conn.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='schema_version'"
        ).fetchone()
        current = 0
        if has_version:
            row = self.conn.execute("SELECT MAX(version) AS v FROM schema_version").fetchone()
            current = int(row["v"] or 0)
        if current > SCHEMA_VERSION:
            raise StoreError(f"DB 스키마({current})가 이 플러그인({SCHEMA_VERSION})보다 새롭습니다. DB를 건드리지 않았습니다.")
        for version, sql in MIGRATIONS:
            if version <= current:
                continue
            try:
                self.conn.execute("BEGIN IMMEDIATE")
                for statement in _split_statements(sql):
                    self.conn.execute(statement)
                self.conn.execute(
                    "INSERT INTO schema_version(version, applied_at) VALUES (?, ?)",
                    (version, format_ts(self.clock.now())),
                )
                if version == 1:
                    self.conn.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', ?)", (secrets.token_hex(4),))
                    self.conn.execute("INSERT INTO meta(key, value) VALUES ('ord', '0')")
                self.conn.execute("COMMIT")
            except sqlite3.Error as exc:
                self.conn.execute("ROLLBACK")
                raise StoreError(f"스키마 이행 실패(버전 {version}): {type(exc).__name__}") from exc
        self._ensure_customer_connected_at()
        # 원본을 다시 연결해도 개별 삭제한 고객 행은 가져오지 않는다. 프로젝트에 종속되지 않는다.
        self.conn.execute(
            "CREATE TABLE IF NOT EXISTS customer_deleted_messages ("
            "profile TEXT NOT NULL, origin_session_id TEXT NOT NULL, hermes_message_uid TEXT NOT NULL, "
            "deleted_at TEXT NOT NULL, PRIMARY KEY (profile, origin_session_id, hermes_message_uid))"
        )
        self._ensure_format_guide_sent_at()
        self._ensure_delivery_tokens()
        self._ensure_delivery_browser_used()
        self._ensure_finance_columns()
        self._ensure_message_voice()
        self._ensure_message_metadata()
        self.conn.execute(
            "CREATE TABLE IF NOT EXISTS daily_jobs ("
            "id TEXT PRIMARY KEY, topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE, "
            "profile TEXT NOT NULL, prompt TEXT NOT NULL, due TEXT NOT NULL, "
            "UNIQUE(topic_id, profile, prompt, due))"
        )
        self.conn.execute("CREATE INDEX IF NOT EXISTS daily_due ON daily_jobs(due)")
        self.conn.execute(
            "CREATE TABLE IF NOT EXISTS agent_photos ("
            "profile TEXT NOT NULL, access_hash BLOB NOT NULL, sealed BLOB NOT NULL, "
            "PRIMARY KEY (profile, access_hash))"
        )
        self.conn.execute(  # 직원 단위 허용. 이 표에 닿는 모듈은 `agent_grants.py`뿐이다
            "CREATE TABLE IF NOT EXISTS agent_grants ("
            "id TEXT PRIMARY KEY, profile TEXT NOT NULL, server TEXT NOT NULL, tool TEXT NOT NULL, "
            "created_at TEXT NOT NULL, UNIQUE(profile, server, tool))"
        )
        self._ensure_head()
        self._ensure_artifacts()
        self._ensure_vault()
        self._ensure_push()
        self._ensure_schedules()
        self._ensure_choices()
        self._ensure_topic_reads()
        self._ensure_secret()
        self._ensure_topic_pins()
        self._ensure_topic_groups()

    def _ensure_topic_groups(self) -> None:
        """계약 10절 **주제 묶음**: 번호를 올리지 않는 표와 색인 추가. 기존 행은 고치지 않는다(모두 미분류로 시작한다). 복합 외래 키가
        주제와 묶음이 같은 프로젝트의 것임을 지킨다. 쓰는 모듈은 `topic_groups.py`뿐이다."""
        try:
            with self.txn():
                for sql in _TOPIC_GROUP_TABLES:
                    self.run(sql)
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(주제 묶음): {type(exc).__name__}") from exc

    def _ensure_topic_pins(self) -> None:
        """계약 10절 주제 고정. 기존 주제는 고정하지 않은 상태(NULL)로 시작하고 스키마 번호는 유지한다.
        이 열을 모르는 옛 판으로 되돌린 동안 보관한 주제에는 고정이 남으므로 시작할 때마다 푼다."""
        try:
            with self.txn():
                if "pin_order" not in {r["name"] for r in self.all("PRAGMA table_info(topics)")}:
                    self.run("ALTER TABLE topics ADD COLUMN pin_order INTEGER")
                self.run("UPDATE topics SET pin_order = NULL WHERE archived = 1 AND pin_order IS NOT NULL")
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(주제 고정): {type(exc).__name__}") from exc

    def _ensure_topic_reads(self) -> None:
        """계약 10절 **읽은 자리**: 번호를 올리지 않는 표 추가. 표를 처음 만들 때만 그때 있던 글을 모두 읽은 것으로 채운다."""
        try:
            with self.txn():
                if self.one("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'topic_reads'"):
                    return
                self.run("CREATE TABLE topic_reads ("
                         "topic_id TEXT PRIMARY KEY REFERENCES topics(id) ON DELETE CASCADE, read_seq INTEGER NOT NULL)")
                self.run("INSERT INTO topic_reads(topic_id, read_seq) "
                         "SELECT t.id, MAX(m.seq) FROM topics t JOIN messages m ON m.topic_id = t.id GROUP BY t.id")
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(읽은 자리 표): {type(exc).__name__}") from exc

    def _ensure_secret(self) -> None:
        """계약 10절 **시크릿 대화**: 번호를 올리지 않는 열과 표 추가. 기존 주제는 0으로 읽힌다. 장부는 주제 행을 가리키지 않아 주제가
        지워져도 남는다. 주인 주제가 없는 줄이 Hermes에서 지울 세션이다."""
        try:
            with self.txn():
                if "secret" not in {r["name"] for r in self.all("PRAGMA table_info(topics)")}:
                    self.run("ALTER TABLE topics ADD COLUMN secret INTEGER NOT NULL DEFAULT 0")
                self.run("CREATE TABLE IF NOT EXISTS secret_sessions ("
                         "profile TEXT NOT NULL, hermes_session_id TEXT NOT NULL, deleted_at TEXT, "
                         "PRIMARY KEY (profile, hermes_session_id))")
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(시크릿 대화): {type(exc).__name__}") from exc

    def _ensure_push(self) -> None:
        """계약 10절 **아이폰 알림 등록**: 번호를 올리지 않는 표 추가. 있는 표와 등록은 건드리지 않는다."""
        try:
            self.conn.execute(_PUSH_TABLE)
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(아이폰 알림 표): {type(exc).__name__}") from exc

    def _ensure_schedules(self) -> None:
        """새 설치와 옛 DB에 같은 세 열을 더한다. 기존 일반 예약은 모두 NULL로 읽힌다."""
        try:
            with self.txn():
                for statement in _SCHEDULE_TABLES.split(";"):
                    if statement.strip():
                        self.conn.execute(statement)
                columns = {r["name"] for r in self.all("PRAGMA table_info(schedule_jobs)")}
                for name, kind in (("signal", "TEXT CHECK(signal IN ('finance','artifact'))"), ("due", "TEXT"),
                                   ("artifact_id", "TEXT REFERENCES artifacts(id) ON DELETE SET NULL")):
                    if name not in columns:
                        self.run(f"ALTER TABLE schedule_jobs ADD COLUMN {name} {kind}")
                self.run("CREATE UNIQUE INDEX IF NOT EXISTS schedule_jobs_artifact ON schedule_jobs(artifact_id) "
                         "WHERE artifact_id IS NOT NULL")
        except sqlite3.Error as exc:
            raise StoreError(f"스키마 이행 실패(예약 표): {type(exc).__name__}") from exc

    def _ensure_choices(self) -> None:
        """기존 예약은 본문 전달을 유지한다. 예약 글과 카드는 같은 트랜잭션에서 순서와 무관하게 쓴다."""
        with self.txn():
            for table, column, definition in (("schedule_jobs", "choice_only", "INTEGER NOT NULL DEFAULT 0"),
                                              ("deliveries", "choice_card_id", "TEXT")):
                if column not in {r[1] for r in self.conn.execute(f"PRAGMA table_info({table})")}:
                    self.conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")
            self.conn.execute("""
                CREATE TABLE IF NOT EXISTS choice_cards (
                  id TEXT PRIMARY KEY, profile TEXT NOT NULL, ref TEXT NOT NULL, revision INTEGER NOT NULL,
                  topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
                  message_id TEXT REFERENCES messages(id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED,
                  source TEXT NOT NULL, job_id TEXT, since TEXT, payload TEXT NOT NULL,
                  state TEXT NOT NULL, selected_id TEXT, created_at TEXT NOT NULL,
                  expires_at TEXT NOT NULL, resolved_at TEXT, UNIQUE(profile, ref, revision)
                )""")
            self.conn.execute("CREATE INDEX IF NOT EXISTS choices_message ON choice_cards(message_id)")
            self.conn.execute("CREATE INDEX IF NOT EXISTS choices_waiting ON choice_cards(state, expires_at, topic_id)")
            self.conn.execute("CREATE INDEX IF NOT EXISTS choices_source ON choice_cards(source, profile, job_id)")
            self.conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS choices_delivery ON deliveries(choice_card_id) "
                              "WHERE choice_card_id IS NOT NULL")
            self.conn.execute("CREATE INDEX IF NOT EXISTS choices_reply ON deliveries(message_id) WHERE choice_card_id IS NOT NULL")
            self.conn.execute("CREATE TABLE IF NOT EXISTS choice_duplicates (profile TEXT, job_id TEXT, source TEXT, "
                              "PRIMARY KEY(profile, job_id, source))")

    def _ensure_vault(self) -> None:
        # 버전 3의 기존 표는 변경하지 않는다. 이름이 같은 다른 구조는 사용하지 않는다.
        schemas = {
            "vault_audit": "id TEXT PRIMARY KEY, profile TEXT NOT NULL, action TEXT NOT NULL, "
                           "decision TEXT NOT NULL, state TEXT NOT NULL, at INTEGER NOT NULL",
            "vault_consumption": "digest BLOB PRIMARY KEY, at INTEGER NOT NULL",
            "vault_backup_policy": "profile TEXT PRIMARY KEY, enabled INTEGER NOT NULL DEFAULT 0, "
                                   "interval_days INTEGER NOT NULL DEFAULT 1, retention_days INTEGER NOT NULL DEFAULT 30, "
                                   "last_run INTEGER, last_state TEXT",
        }
        with self.txn():
            for table, columns in schemas.items():
                definition = f"CREATE TABLE {table} ({columns})"
                existing = self.one("SELECT sql FROM sqlite_master WHERE name=?", (table,))
                if existing is None:
                    self.run(definition)
                elif existing["sql"] != definition:
                    raise StoreError("금고 저장 구조가 일치하지 않습니다.")
            self.run("CREATE INDEX IF NOT EXISTS vault_audit_at ON vault_audit(at)")
            self.expire_vault_history()
            # 이전 프로세스의 외부 요청은 완료 여부를 단정하거나 재전송할 수 없다.
            self.run("UPDATE vault_audit SET state='unknown' WHERE state='running'")

    def expire_vault_history(self) -> None:
        # 미확정 실행의 중복 방지 기록은 감사 이력과 수명이 다르다.
        with self.txn():
            self.run("DELETE FROM vault_audit WHERE at <= ?", (int(self.clock.now().timestamp()) - 30 * 86400,))

    def vault_claim(self, key: str) -> bool:
        """외부 동작 전 원본을 한 번만 선점한다. 미확정 키는 자동 해제하지 않는다."""
        if not key or not isinstance(key, str):
            raise ValueError
        digest = hashlib.sha256(key.encode()).digest()
        with self.txn():
            return self.run("INSERT OR IGNORE INTO vault_consumption(digest, at) VALUES (?, ?)",
                            (digest, int(self.clock.now().timestamp()))).rowcount == 1

    def vault_claimed(self, key: str) -> bool:
        """선점 여부만 읽는다. 결제 카드를 만들기 전에 이미 실행된 거래를 거른다."""
        if not key or not isinstance(key, str):
            raise ValueError
        digest = hashlib.sha256(key.encode()).digest()
        return self.one("SELECT 1 FROM vault_consumption WHERE digest=?", (digest,)) is not None

    def vault_settle(self, id: str, state: str) -> bool:
        """결과 불명인 결제를 제공자 조회 결과로만 확정한다. 다른 상태는 바꾸지 않는다."""
        if state not in ("succeeded", "failed"):
            raise ValueError
        with self.txn():
            return self.run(
                "UPDATE vault_audit SET state=?, at=? WHERE id=? AND action='payment.use' "
                "AND decision='approved' AND state='unknown'",
                (state, int(self.clock.now().timestamp()), id)).rowcount == 1

    def vault_record(self, id: str, profile: str, action: str, decision: str, state: str) -> dict:
        if action not in ("lock", "vault.unlock", "login.use", "password.fill", "payment.use",
                          "manager.auth", "identity.verify", "vault.consent"):
            raise ValueError
        if not ((decision in ("denied", "expired") and state == "not_started")
                or (decision == "approved" and state in ("not_started", "running", "succeeded", "failed", "unknown"))):
            raise ValueError
        at = int(self.clock.now().timestamp())
        with self.txn():
            self.expire_vault_history()
            changed = self.run(
                "INSERT INTO vault_audit(id,profile,action,decision,state,at) VALUES (?,?,?,?,?,?) "
                "ON CONFLICT(id) DO UPDATE SET state=excluded.state, at=excluded.at "
                "WHERE profile=excluded.profile AND action=excluded.action AND decision=excluded.decision "
                "AND state IN ('running','not_started') AND decision='approved'",
                (id, profile, action, decision, state, at))
            if not changed.rowcount:
                raise ValueError
        return dict(id=id, profile=profile, action=action, decision=decision, state=state, at=at)

    def vault_results(self, profiles, *, head: str | None = None) -> list[dict]:
        allowed = sorted(set(profiles) - {head})
        with self.txn():
            self.expire_vault_history()
            marks = ",".join("?" for _ in allowed) or "NULL"
            rows = self.all("SELECT id,profile,action,decision,state,at FROM vault_audit "
                            f"WHERE profile IN ({marks}) OR (profile=? AND action='vault.consent') "
                            "ORDER BY at DESC, rowid DESC LIMIT 100", (*allowed, head))
            return [dict(row) for row in rows]

    def _ensure_customer_connected_at(self) -> None:
        """10단계 보완 1(계약 10절): 번호를 올리지 않는 열 추가. 시작할 때마다 `projects.customer_connected_at`이 있는지 열 유무로 보고
        없으면 더한다. 열을 더한 직후와 그 뒤 시작마다 `customer_channel`이 있는데 열이 `NULL`인 프로젝트는 이 시작 시각으로 채운다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(projects)").fetchall()}
            if "customer_connected_at" not in columns:
                self.conn.execute("ALTER TABLE projects ADD COLUMN customer_connected_at TEXT")
            self.conn.execute(
                "UPDATE projects SET customer_connected_at = ? WHERE customer_channel IS NOT NULL AND customer_connected_at IS NULL",
                (format_ts(self.clock.now()),),
            )
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(고객 연결 시각 열): {type(exc).__name__}") from exc

    def _ensure_format_guide_sent_at(self) -> None:
        """10단계 추가 7(계약 10절): 번호를 올리지 않는 열 추가. 시작할 때마다 `topic_sessions.format_guide_sent_at`(서식 안내를 붙인
        시각, NULL=아직 안 붙임)이 있는지 열 유무로 보고 없으면 더한다. 기존 행은 NULL이라 다음 전달에 안내가 한 번 붙는다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(topic_sessions)").fetchall()}
            if "format_guide_sent_at" not in columns:
                self.conn.execute("ALTER TABLE topic_sessions ADD COLUMN format_guide_sent_at TEXT")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(서식 안내 표시 열): {type(exc).__name__}") from exc

    def _ensure_delivery_tokens(self) -> None:
        """계약 10절 '스키마 3 안의 열 추가': 번호를 올리지 않는 열 추가. 시작할 때마다 `deliveries.tokens`(그 전달이 쓴 토큰 수,
        모르면 NULL, 기본값 없음)가 있는지 열 유무로 보고 없으면 더한다. 기존 행은 NULL로 읽힌다. 열은 지우지 않는다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(deliveries)").fetchall()}
            if "tokens" not in columns:
                self.conn.execute("ALTER TABLE deliveries ADD COLUMN tokens INTEGER")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(전달 토큰 열): {type(exc).__name__}") from exc

    def _ensure_delivery_browser_used(self) -> None:
        """계약 10절 '스키마 3 안의 열 추가': `deliveries.browser_used`(그 전달이 브라우저 도구를 시작한 적이 있으면 1, 기본 0)를
        `tokens`와 같은 방식으로 더한다. 번호는 그대로이고 기존 행은 0으로 읽힌다. 열은 지우지 않는다(계약 6절 헤드 브라우저 미리보기)."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(deliveries)").fetchall()}
            if "browser_used" not in columns:
                self.conn.execute("ALTER TABLE deliveries ADD COLUMN browser_used INTEGER NOT NULL DEFAULT 0")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(전달 브라우저 사용 열): {type(exc).__name__}") from exc

    def _ensure_finance_columns(self) -> None:
        """계약 10절 '스키마 3 안의 열 추가(금융 총괄 대화)': 번호를 올리지 않는 열 추가. 시작할 때마다 `projects.kind`(기존 행은
        `general`), `topic_sessions.finance_guide_sent_at`(금융 역할 안내를 붙인 시각, NULL=아직 안 붙임),
        `messages.finance_context`(그 사용자 글의 금융 화면 맥락 JSON, 없으면 NULL)가 있는지 열 유무로 보고 없으면 더한다."""
        wanted = (
            ("projects", "kind", "TEXT NOT NULL DEFAULT 'general'"),
            ("topic_sessions", "finance_guide_sent_at", "TEXT"),
            ("messages", "finance_context", "TEXT"),
        )
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            for table, column, definition in wanted:
                columns = {r["name"] for r in self.conn.execute(f"PRAGMA table_info({table})").fetchall()}
                if column not in columns:
                    self.conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(금융 총괄 대화 열): {type(exc).__name__}") from exc

    def _ensure_message_voice(self) -> None:
        """계약 10절 '스키마 4 안의 열 추가(헤드 음성대화)': `messages.voice`(사용자 글은 `{route, context?}`, 그 답은 `{route}` JSON,
        음성이 아니면 NULL)를 번호를 올리지 않고 더한다. 시작할 때마다 열 유무를 보고 기존 행은 NULL로 읽힌다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(messages)").fetchall()}
            if "voice" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN voice TEXT")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(음성 표시 열): {type(exc).__name__}") from exc

    def _ensure_message_metadata(self) -> None:
        """계약 10절 글쓴이와 직원 답의 앞말. 버전을 바꾸지 않고 추가하며 기존 행은 NULL이다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            columns = {r["name"] for r in self.conn.execute("PRAGMA table_info(messages)").fetchall()}
            if "written_by" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN written_by TEXT")
            if "preludes" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN preludes TEXT")
            if "reply_part_of" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN reply_part_of TEXT")
            if "follow_input_id" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN follow_input_id TEXT")
            if "customer_card_id" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN customer_card_id TEXT")
            if "customer_card_disconnected" not in columns:
                self.conn.execute("ALTER TABLE messages ADD COLUMN customer_card_disconnected INTEGER NOT NULL DEFAULT 0")
            receipts = {r["name"] for r in self.conn.execute("PRAGMA table_info(client_messages)")}
            if receipts and "customer_card_id" not in receipts:
                self.conn.execute("ALTER TABLE client_messages ADD COLUMN customer_card_id TEXT")
            self.conn.execute(
                "CREATE TABLE IF NOT EXISTS stopped_follow_inputs ("
                "topic_session TEXT NOT NULL REFERENCES topic_sessions(id) ON DELETE CASCADE, "
                "input_id TEXT NOT NULL, PRIMARY KEY(topic_session, input_id))")
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(메시지 표시 열): {type(exc).__name__}") from exc

    def _ensure_artifacts(self) -> None:
        """계약 10절 '스키마 4 안의 추가(아티팩트)': 번호를 올리지 않는 표·열·색인·트리거 추가. 있는 것은 건드리지 않는다."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            for statement in _split_statements(_ARTIFACT_TABLES):
                self.conn.execute(statement)
            for table, column, definition in _ARTIFACT_COLUMNS:
                columns = {r["name"] for r in self.conn.execute(f"PRAGMA table_info({table})").fetchall()}
                if column not in columns:
                    self.conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")
            self.conn.execute(_ARTIFACT_TRIGGER)
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(아티팩트 표): {type(exc).__name__}") from exc

    def _ensure_head(self) -> None:
        """계약 10절 '스키마 3 안의 추가(헤드 기억)': 번호를 올리지 않는 표·열 추가. 표는 없을 때만 만들고 열은 유무를 보고 더한다.
        글자 조각 색인(FTS5 trigram)을 만들 수 없는 SQLite에서는 색인과 그 트리거 없이 시작한다(`head_fts`가 거짓, 검색은 `LIKE`)."""
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            for statement in _split_statements(_HEAD_TABLES):
                self.conn.execute(statement)
            for table, column, definition in _HEAD_COLUMNS:
                columns = {r["name"] for r in self.conn.execute(f"PRAGMA table_info({table})").fetchall()}
                if column not in columns:
                    self.conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")
            self.conn.execute(_HEAD_ZONE_OUT_INDEX)  # 열을 더한 뒤에만 만들 수 있다
            self.conn.execute("COMMIT")
        except sqlite3.Error as exc:
            self.conn.execute("ROLLBACK")
            raise StoreError(f"스키마 이행 실패(헤드 기억 표): {type(exc).__name__}") from exc
        try:
            self.conn.execute("BEGIN IMMEDIATE")
            self.conn.execute(_HEAD_FTS)
            for statement in _HEAD_FTS_TRIGGERS:
                self.conn.execute(statement)
            self.conn.execute("COMMIT")
            self.head_fts = True
        except sqlite3.Error:
            self.conn.execute("ROLLBACK")
            self.head_fts = False

    # -- 기본 접근 ----------------------------------------------------------------------------------------
    @contextmanager
    def txn(self) -> Iterator[None]:
        """쓰기 트랜잭션. 중첩하면 바깥 트랜잭션에 합쳐진다. 예외가 나면 전부 되돌린다."""
        with self._lock:
            outer = self._depth == 0
            if outer:
                self.conn.execute("BEGIN IMMEDIATE")
            self._depth += 1
            try:
                yield
            except BaseException:
                self._depth -= 1
                if outer:
                    self.conn.execute("ROLLBACK")
                raise
            else:
                self._depth -= 1
                if outer:
                    try:
                        self.conn.execute("COMMIT")
                    except BaseException:
                        # 커밋이 실패하면 열린 트랜잭션을 되돌려 요청 전 상태로 둔다(다음 쓰기가 반쯤 남은 트랜잭션에 섞이지 않게).
                        if self.conn.in_transaction:
                            self.conn.execute("ROLLBACK")
                        raise

    def all(self, sql: str, params: tuple | list = ()) -> list[sqlite3.Row]:
        with self._lock:
            return self.conn.execute(sql, params).fetchall()

    def one(self, sql: str, params: tuple | list = ()) -> sqlite3.Row | None:
        with self._lock:
            return self.conn.execute(sql, params).fetchone()

    def run(self, sql: str, params: tuple | list = ()) -> sqlite3.Cursor:
        with self._lock:
            return self.conn.execute(sql, params)

    def scalar(self, sql: str, params: tuple | list = (), default: Any = None) -> Any:
        row = self.one(sql, params)
        if row is None or row[0] is None:
            return default
        return row[0]

    # -- 지금 실행 중인 차례 ------------------------------------------------------------------------------
    def batch_before(self, leader: str) -> list[sqlite3.Row]:
        """뒤에 온 글을 대표로 묶은 전달만 고른다. 실행 중 추가한 글은 대표보다 seq가 크다."""
        return self.all(
            "SELECT s.*, m.text FROM deliveries s JOIN deliveries p ON p.id=s.steer_of "
            "JOIN messages m ON m.id=s.message_id WHERE p.id=? AND s.seq<p.seq AND s.reply_message_id=p.reply_message_id "
            "ORDER BY s.seq", (leader,))

    def executing_turn(self, topic_session: str) -> ExecutingTurn | None:
        """그 주제 세션에서 지금 실행 중인 차례. 판정은 여기 한 곳에만 둔다(계약 6절 **후속 답**).

        Hermes는 한 세션에서 차례를 하나씩만 실행한다. 후속 전달이 실행 중이면 함께 `running`인 일반 전달은 그 뒤에서 기다리는
        것이므로 후속 전달을 고른다. 후속 전달이 없는데 일반 전달이 둘 이상이면 고르지 않는다."""
        rows = self.all(
            "SELECT d.id, d.message_id, d.topic_session, d.topic_id, d.reply_message_id, d.follow_up_of, "
            "COALESCE(d.head_relay, b.head_relay) AS relay_id, COALESCE(d.head_wake, b.head_wake) AS wake_id "
            "FROM deliveries d JOIN topic_sessions s ON s.id = d.topic_session AND s.topic_id = d.topic_id "
            "AND s.profile = d.recipient_profile LEFT JOIN deliveries b ON b.id = d.follow_up_of "
            "WHERE d.topic_session = ? AND d.state = 'running' AND d.steer_of IS NULL "
            "ORDER BY d.follow_up_of IS NULL, d.seq DESC LIMIT 2", (topic_session,))
        if not rows or (rows[0]["follow_up_of"] is None and len(rows) > 1):
            return None
        return ExecutingTurn(**dict(rows[0]))

    def executing_turn_of(self, profile: str, hermes_session_id: str) -> ExecutingTurn | None:
        """(프로필, Hermes 세션)으로 찾는 같은 판정. 여러 주제 세션에 묶였으면 고르지 않는다."""
        if not profile or not hermes_session_id:
            return None
        rows = self.all("SELECT id FROM topic_sessions WHERE profile = ? AND hermes_session_id = ? LIMIT 2",
                        (profile, hermes_session_id))
        return self.executing_turn(rows[0]["id"]) if len(rows) == 1 else None

    # -- 메타 ---------------------------------------------------------------------------------------------
    @property
    def epoch(self) -> str:
        return str(self.scalar("SELECT value FROM meta WHERE key='db_epoch'"))

    @property
    def schema_version(self) -> int:
        return int(self.scalar("SELECT MAX(version) FROM schema_version", default=0))

    def next_ord(self) -> int:
        """완료·종료 순서를 가리는 단조 증가 정수(초 단위 시각의 동률을 푼다). 반드시 트랜잭션 안에서 부른다."""
        self.run("UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key='ord'")
        return int(self.scalar("SELECT value FROM meta WHERE key='ord'"))

    def now_ts(self) -> str:
        return format_ts(self.clock.now())

    def check(self) -> None:
        """DB가 열려 있고 읽을 수 있는지(`/health`)."""
        try:
            self.scalar("SELECT 1")
            self.scalar("SELECT COUNT(*) FROM schema_version")
        except sqlite3.Error as exc:
            raise StoreError(f"DB 점검 실패: {type(exc).__name__}") from exc

    def close(self) -> None:
        with self._lock:
            try:
                self.conn.close()
            except sqlite3.Error:
                pass


def _split_statements(sql: str) -> list[str]:
    return [s.strip() for s in sql.split(";") if s.strip()]
