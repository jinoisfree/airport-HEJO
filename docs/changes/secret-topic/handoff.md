# [설계 인계: secret-topic / 시크릿 대화]

## 0. 기준
- 3판(3회차 검증 통과, 권고 두 건 반영), 2026-12-27. 실제 Hermes에서 확인한 뒤 고친 곳은 [plan-review.md](plan-review.md)의 '구현 중에 바뀐 것'에 있다. 진행 방식: 병렬개발. 검토 기록은 [plan-review.md](plan-review.md).
- 원격 main `97b0c4f8`(v0.8.18), 이음매를 확인한 코드 `fix/tool-failures` `2f39720c`, Hermes 소스 `bfc3c81caa`. 그 브랜치의 끝은 그 뒤 `db1dee1d`로 움직였다. 시작할 때 끝을 다시 확인하고, 이음매는 줄 번호가 아니라 이름으로 다시 찾는다.
- **시작 기준:** `fix/tool-failures`가 같은 파일(`engine.py`, `adapter.py`, `runtime.py`, `TerminalModel.swift` 등)을 크게 바꾸고 `data_backup.py`도 그 브랜치에만 있다.
  - 시작할 때 main에 합쳐져 있으면 그 main에서 worktree와 브랜치 `hejo/secret-topic`을 만든다.
  - 아직이면 `fix/tool-failures`의 끝에서 만들어 구현하고, 그 브랜치가 main에 합쳐진 뒤 우리 커밋만 새 main 위로 옮긴다. 남의 커밋을 우리 병합에 실어 보내지 않는다.
  - 옮긴 뒤에는 8절의 병합 전 점검을 **옮긴 커밋에서 처음부터 다시** 돌린다. `engine.py`·`adapter.py`·`runtime.py`에서 충돌을 손으로 풀었으면 그 부분을 구현하지 않은 에이전트가 다시 검토한다.
  - 1판에는 "합쳐진 뒤 시작한다"고 적었다. 계획 담당이 정한 것이었고, 2판에서 기다리지 않도록 바꿨다. main 병합이 그 브랜치 뒤라는 점은 같다.
- 끝: 점검을 마친 커밋을 main에 병합한다(사용자 지시 2026-12-27). 원격 반영은 푸시 승인 화면에서 사용자가 한다. `VERSION`과 릴리스는 범위 밖이다.
- 실제 시작: 2026-12-27에 그 브랜치의 끝 `69742dd8`(아직 main에 없음)에서 만들었다.
- 실제 병합: 2026-12-28까지 `69742dd8`이 main에 없어 사용자에게 물었고 '함께 올리기'를 골랐다. 위의 '실어 보내지 않는다'는 이 결정으로 바뀌었다. `69742dd8` 위에 병합했으므로 커밋을 옮기지 않았고, 합친 내용은 점검한 것과 같다.
- 승인 상태: 방향은 사용자 결정. 호스트의 다른 모델 검증을 3회차에 통과했다. 호스트의 시작 지시를 받으면 구현한다.

## 1. 공식 문서
- 계약 `docs/api-contract.md` 1절(1.1·1.5)·2·4·5·6·9·10·14·15절, 구조 `docs/ARCHITECTURE.md` 3·4·7절, 공개 표면 `plugin/hejo_app/hermes_surface.json`.

## 2. 요구와 수락 기준

사용자 결정
- 새 주제를 시작할 때 토글로 켠다.
- 지우는 때: 사용자가 직접 지울 때만. 자동 삭제는 없다.
- 도구: 대화와 웹 검색만. 직원이 되묻는 도구는 직원의 설정과 상관없이 늘 켠다(구현 중에 물어 정함).
- 기억: 이미 있는 기억은 그대로 갖고 답한다. 그 대화의 내용만 새로 기억하지 않는다.

| ID | 요구 | 수락 기준 |
| --- | --- | --- |
| REQ-1 | 시작할 때 켠다 | AC-1.1 `topics/start`에 `secret: true`를 주면 응답과 목록의 `Topic.secret`이 `true`이고, 안 주면 키가 없다. AC-1.2 만든 뒤에는 바꿀 수 없다. AC-1.3 금융 공간에서는 `400`이고 아무것도 저장하지 않는다. AC-1.4 결과를 모를 때의 '다시 보내기'도 같은 값을 보낸다. AC-1.5 시크릿 주제에 온 음성 글(`voice`)은 `400`이고 저장하지 않는다 |
| REQ-2 | 기존 기억으로 답한다 | AC-2.1 실제 Hermes에서 `MEMORY.md`·`USER.md`·`SOUL.md`의 표식이 모델 입력에 있다. AC-2.2 헤드는 기억 목차와 관련 기억을 받고 `hejo_head`의 읽기 동작을 쓸 수 있다 |
| REQ-3 | 새로 기억하지 않는다 | AC-3.1 모델에게 주는 도구에 기억·스킬·예약·파일·터미널·브라우저·맡기기·웹 페이지 열기·사진 보기가 없다. AC-3.2 턴이 끝난 뒤 기억 파일과 스킬 폴더가 그대로이고 뒤에서 도는 검토 호출이 없다. AC-3.3 헤드 기억 정리·검색·목차·관련 기억·답 평가·아티팩트에 그 대화의 글이 나오지 않는다. AC-3.4 헤드의 쓰기 동작은 거절된다 |
| REQ-4 | 다른 대화가 찾지 못한다 | AC-4.1 같은 직원과 다른 직원의 다른 세션에서 `session_search`로 표식을 찾아도 나오지 않는다 |
| REQ-5 | 지우면 Hermes 기록도 지운다 | AC-5.1 주제나 프로젝트를 지우면 2분 안에 그 세션과 메시지가 Hermes 저장소에서 사라진다. AC-5.2 Hermes가 꺼져 있었거나 답 도중에 죽었어도 다시 연결된 뒤 지운다. AC-5.3 Hermes가 남기는 턴별 마지막 답은 8일 뒤 정리된다. AC-5.4 다른 세션은 하나도 지워지지 않는다. AC-5.5 HEJO의 이벤트 기록에도 그 주제의 글이 남지 않는다. AC-5.6 대화가 길어져 Hermes가 압축한 뒤에 지워도 같다 |
| REQ-6 | 지킬 수 없으면 시작하지 않는다 | AC-6.1 4절 '거절 조건'에 걸린 직원에게는 글을 보내지 않고 이유를 답 자리에 보여 준다. 세션을 연 뒤에 설정이 바뀌어 걸리게 된 때도 같고, 사용자가 누르는 압축도 하지 않는다. AC-6.2 제한된 세션을 열지 못하면 일반 세션으로 대신 열지 않는다. AC-6.3 시크릿 주제에서 외부 실행기 모델은 고를 수 없다 |
| REQ-7 | 화면 | AC-7.1 맥 앱과 웹앱의 새 주제 카드에 토글이 있고 새로 열면 꺼져 있다. AC-7.2 켜면 설명 한 줄이 보인다. AC-7.3 대화 머리와 목록에서 시크릿임을 안다(맥의 관제실 작은 창 포함). AC-7.4 시크릿 주제의 삭제 확인 글이 Hermes 기록까지 지운다고 말한다. 맥의 여러 주제 삭제와 프로젝트 삭제 글도 시크릿 대화는 그렇다고 한 문장으로 알린다(웹앱에는 두 기능이 없다). AC-7.5 파일이나 사진을 붙이려 하면 "시크릿 대화에는 파일과 사진을 붙일 수 없어요."가 보인다 |
| REQ-8 | HEJO 백업에 담기지 않는다 | AC-8.1 `data_backup`의 묶음에 시크릿 주제의 글이 없다 |

## 3. 유지할 계약
- 일반 주제의 동작·응답·Hermes 세션 여는 방식. 스키마 번호 4, 이벤트 종류.
- 진행 중이면 삭제가 `409 topic_busy`인 것. 대화 원본이 플러그인 DB인 것.
- Hermes 본체는 고치지 않고 공개 게이트웨이 메서드만 쓴다.

## 4. 책임과 흐름

**(1) 표시.** `topics.secret INTEGER NOT NULL DEFAULT 0`(기존 `_ensure_*` 방식으로 추가). `POST /projects/{id}/topics/start`에서만 받는다. 제목은 늘 "시크릿 대화"로 만들고 제목 대기 표시를 남기지 않는다. 그래서 알림·목록·관제실 어디에도 내용이 제목으로 새지 않는다. 이름 바꾸기는 그대로 둔다.

**(2) Hermes 세션.** `engine._execute`가 시크릿 주제의 전달마다 이 순서로 한다.
1. `natural`(말로 하는 설정·예약)을 건너뛴다.
2. `Engine.secret_toolsets(직원)`을 부른다. 거절 조건에 걸리면 `HermesError(이유)`가 나고, 이미 있는 `_closing`이 그 글을 답 자리의 실패 이유로 적는다.
3. 세션이 없으면 지우기 확인(`session.prune {ids: []}`)이 되는지 보고 `source: "tool"`, 2번이 돌려준 `toolsets`로 연다. 연 id를 `topic_sessions`와 장부에 한 트랜잭션으로 적는다. `toolsets`는 시크릿일 때만 넘긴다.

| 값 | 까닭(소스 근거) |
| --- | --- |
| `toolsets` 명시 | 허용 목록만 남고 플러그인·MCP 도구가 빠진다(`gateway/session_policy.py:737-817`). `memory` 도구가 없어도 기억 읽기는 그대로다(`agent/system_prompt.py:565`, `agent/agent_init.py:1136`). 기억 검토는 `memory`, 스킬 검토는 `skill_manage`가 있어야 돈다 |
| `source: "tool"` | Hermes가 정한 외부 연동 표지다. 과거 대화 검색의 본문·제목·최근 목록에서 모두 빠진다(`tools/session_search_tool.py:35, 437, 587, 848`) |
| `ignore_rules`는 안 씀 | 성격과 기억까지 꺼져 사용자 결정과 다르다 |

- 도구: 되묻기(`clarify`)는 늘, 나머지는 그 직원에게 켜진 것 가운데 아래만 넘긴다. 이름 하나로 고르는 툴셋이 목록에 없으면(`[]`, `["search"]`) Hermes가 xAI 열쇠가 있는 직원에게 꺼 둔 X 검색을 끼워 넣는다(`tools/toolsets.py`의 `_composite_toolsets`, T-0에서 확인). `clarify`가 있으면 끼워 넣지 않는다.

| 직원에게 켜진 도구 | 시크릿 세션에 넘기는 것 | 까닭 |
| --- | --- | --- |
| `web` | `search` | 검색만 하고 페이지는 열지 않는다. `web`을 그대로 주면 연 페이지의 내용·주소·제목이 `cache/web`에 저장되고 지우는 코드가 없다(`tools/web_result_cache.py:180-193, 313-336`) |
| `x_search` | 그대로 | 읽기뿐이다 |
| `clarify`(꺼져 있어도) | 그대로 | 되묻기뿐이고, 꺼 둔 X 검색이 끼어드는 것을 막는다. 관리자가 Hermes 설정의 `agent.disabled_toolsets`로 막아 두면 Hermes가 세션을 열어 주지 않아 시작하지 못한다 |
| `hejo_head` | 그대로 | 헤드에게만 켜져 있다. 읽기 동작만 받는다(4(4)) |
| 그 밖의 모두 | 넘기지 않음 | 셸·파일·브라우저·사진 보기·기억·스킬·예약·맡기기·다른 `hejo_*`·MCP |

- 거절 조건(그 직원의 Hermes 설정, `load_config`로 읽음). 글을 보낼 때마다, 그리고 사용자가 누르는 압축 직전에 확인한다.
  - `memory.provider`가 외부다(턴마다 대화를 밖으로 보낸다). `context.engine`이 외부다.
  - `model.openai_runtime`이 `codex_app_server`이거나, 모델 경로의 주소가 `acp://`·`acp+tcp://`이거나 제공자가 외부 실행기다(도구 제한을 따르지 않는 별도 실행기). 모델 경로는 기본 모델, 대신 쓰는 모델(`fallback_providers`·`fallback_model`), 제목 짓기·압축 같은 보조 작업(`auxiliary`), 묶음 모델의 프리셋(`moa`)이다. 등록한 제공자(`providers`·`custom_providers`)까지 포함해 `api_mode`나 `transport`가 `codex_app_server`인 것도 같다. 설정에 주소 없이 제공자 이름만 적힌 것은 모델 목록의 `auth_type == "external_process"`로 안다. 기본 제공자가 비었거나 `auto`이면 Hermes가 로그인된 제공자를 스스로 고르므로, 모델 목록에 외부 실행기가 있으면 거절한다(로컬 서버처럼 주소를 적은 직원은 그 주소로 가므로 거절하지 않는다). `model_catalog.excluded_providers`로 숨긴 제공자가 있는데 쓰는 제공자가 모델 목록에 보이지 않으면 알 수 없으므로 거절한다. 묶음 모델은 사용자가 켜서 목록에 나올 때만 이 확인을 한다.
  - MCP 서버의 이름이 이 직원에게 실제로 넘기는 도구 묶음(`search`·`x_search`·`clarify`·`hejo_head` 가운데)과 같다. Hermes가 그 서버의 도구를 묶음에 합친다(`tools/toolsets.py`의 `get_toolset`).
  - `compression.in_place`가 꺼져 있다. 값이 없으면 켜진 것으로 보고, 있으면 Hermes와 같은 참·거짓 규칙으로 읽는다. 꺼져 있으면 압축할 때 세션 번호가 바뀌는데, `tool` 표지의 세션은 바뀐 번호를 이어진 대화로 치지 않는다(`_store/compression.py:38`). 소스대로면 압축이 되돌려져 긴 대화가 막히고(`_store/local_lineage.py:34-43`), 만약 바뀐 번호로 이어지면 지울 때 놓칠 수 있다. 어느 쪽이든 받지 않는다. 세션을 연 뒤에 설정을 바꿔도 다음 턴부터 적용되고(`gateway/run.py:3826-3832`), 사용자가 누르는 압축은 그 순간의 설정을 읽는다(`gateway/session_mutation_compress.py:139`). 그래서 여는 때 한 번이 아니라 위의 두 곳에서 매번 확인한다.
  - 설정을 읽지 못했거나 읽는 함수가 연결되지 않았다.
- 주제별 모델 고르기: 모델 목록의 `auth_type == "external_process"`를 `ModelOption.external`로 옮겨 두고, 시크릿 주제면 `put_settings`가 `400`으로 거절한다. `/models` 응답에는 내보내지 않는다.

**(3) 안내문.** 시크릿 전달의 맥락은 이 차례로만 만든다: 시크릿 안내 → (헤드면) 기억 목차·관련 기억 → 앞선 다른 직원의 글 → 서식 안내.
- 시크릿 안내는 매 턴 맨 앞에 80자 넘게 붙인다. Hermes가 로그에 글의 앞 80자를 적기 때문에(`agent/turn_context.py:1341`) 사용자 글이 로그에 남지 않는다.
- 담을 말: 이미 아는 기억은 써도 됨, 이 대화를 저장하려 하지 말 것, 쓸 수 있는 도구, 다른 일은 일반 대화에서 해 달라고 알릴 것, 화면이 마크다운을 보여 준다는 것(`tool` 표지는 Hermes가 "터미널이라 마크다운이 안 보인다"고 안내한다).
- 헤드 부분은 `Head.delivery_block(..., secret=True)`로 받는다. 역할 안내를 빼고, 엔진이 `message`를 넘기지 않으므로 첨부 저장과 브라우저 안내도 빠진다. 전달된 뒤에는 지금처럼 `head.delivered`를 부른다.
- 제목·아티팩트·도구·문서·음성 안내와 답 평가 줄은 붙이지 않는다. 음성 글은 받을 때 거절하므로 여기까지 오지 않는다.

**(4) HEJO 안에서 막는 곳**

| 곳 | 방법 |
| --- | --- |
| 헤드가 보는 대화 | `MemoryStore`가 시크릿 주제와 그 글을 없는 것으로 본다(`topics`·`topic`과, 글을 읽는 곳이 함께 쓰는 조건 `_DONE_MSG`). 정리 모델이 답에 적은 주제 번호는 거르지 않고 `messages`에 넘어가므로 글을 읽는 조건에서 막는다. `waits`는 걸러진 id로만 불린다. 헤드의 설정 변경(`head_settings/desk.py`)도 시크릿 주제를 없는 주제로 본다 |
| 헤드 도구 | `HeadOps.handle`이 시크릿 주제의 세션이면 `WAKE_ACTIONS`(읽기)만 받는다. 깨우기 턴의 기존 갈림에 조건 하나를 더한다 |
| 끼워 넣기(`mode: steer`) | 시크릿 주제에서는 대기열로 보낸다(`_insert_user_message`의 조건 하나). Hermes가 끼워 넣은 글의 원문을 로그에 적기 때문이다 |
| 음성 글(`voice`) | `send_message`가 `400`으로 거절. 음성대화는 늘 따로 여는 일반 주제를 쓰므로 화면에서 고를 일은 없고, 서버에서 막아 둔다 |
| 사용자가 누르는 압축 | `service.compress`가 시크릿 주제면 `runner.compress` 바로 앞에서 `admin.secret_toolsets(직원)`을 부른다. 거절 조건에 걸리면 압축하지 않고 그 이유를 오류로 돌려준다 |
| 아티팩트 | `_saves_artifacts`가 거짓, `artifact_context`는 `400` |
| 답 평가 | `set_rating`이 거절 |
| 예약 결과 받을 대화 | `schedules/api.check_topic`이 거절 |
| 첨부 | 시작할 때와 대화 중 모두 받지 않는다(`400`, `details.field: "attachments"`). Hermes는 올린 파일의 사본을 치우지 않고, 사진 원본도 게이트웨이를 띄운 직원의 폴더만 치운다(`gateway/session_images.py:28`, `gateway/run.py:4191`). 다른 직원에게 붙인 사진은 기한 없이 남는데 지우는 공개된 방법이 없다 |
| 이벤트 기록 | 프로젝트를 지울 때 `DELETE FROM projects` 전에 그 프로젝트의 시크릿 주제마다 `bus.forget_topic(id)`. 주제 하나를 지우는 경로는 이미 부른다 |
| 백업 | `data_backup`의 메모리 사본에서 `PRAGMA foreign_keys=ON` 뒤 `DELETE FROM topics WHERE secret=1`, `DELETE FROM meta WHERE key LIKE 'topic_start:%'`. 이미 있는 색인 다시 만들기와 `VACUUM`보다 먼저 한다 |

손대지 않는 것: `client_messages`와 `topic_start` 기록은 주제를 지울 때 이미 함께 지워진다. 푸시 알림에는 지금도 내용이 없다.

**(5) 지우기.** 표 `secret_sessions`는 연 시크릿 세션의 장부다. `ensure_background`의 별도 60초 작업이 직원별로 묶어 본다. 한 직원의 실패가 다른 직원을 막지 않는다.
1. `topic_sessions`에 주인이 없는 줄의 id를 모아(한 번에 500개까지) `delete_sessions`를 부른다. 돌려받은 '아직 못 지운 id'는 다음 주기에 다시 하고, 나머지는 `deleted_at`을 적는다.
2. `delete_sessions`는 `session.prune {ids}`를 부른다. 결과의 `skipped_ids`마다 세션을 이어 HEJO가 넣은 대기 접수를 거두고(`_withdraw`) 결과를 모르는 접수를 정리한다(`_clear_unknown`). 게이트웨이가 답 도중 죽으면 그 접수가 남아 영원히 건너뛰기 때문이다.
3. `deleted_at`이 8일 지났으면 `clear_deleted`(= `session.prune {filters: {source: "hejo-none", older_than_days: 36500}}`)를 한 번 부르고 줄을 지운다. 맞는 세션은 없고 7일 지난 삭제 자취(턴별 마지막 답)만 정리된다(`persistence/sqlite/housekeeping/maintenance.py:421`, `_retirement.py:16`).
4. `list_profiles()`에 없는 직원의 줄은 버리지 않고 두었다가 다시 보이면 지운다. 직원이 지워진 것인지, 이름이 바뀐 것인지, 목록이 잠깐 덜 온 것인지 가릴 수 없다.

주인이 없어진 사실만 보므로 주제·일괄·프로젝트 삭제에 똑같이 적용된다. 실패는 종류만 로그에 남긴다.

**고정 약속(갈래가 함께 쓴다. 바꿔야 하면 멈추고 통합 담당에게 알린다)**
```python
# --- 기반 커밋이 만든다 ---
# store.py
topics.secret INTEGER NOT NULL DEFAULT 0
secret_sessions(profile TEXT NOT NULL, hermes_session_id TEXT NOT NULL, deleted_at TEXT, PRIMARY KEY(profile, hermes_session_id))
# secret.py (순수 규칙)
TITLE = "시크릿 대화"; TOOLSETS = {"web": "search", "x_search": "x_search", "clarify": "clarify", "hejo_head": "hejo_head"}
def is_secret(store, topic_id) -> bool
def refusal(config, providers=None, given=()) -> str | None  # 사용자에게 보일 한 문장. providers = 모델 목록의 제공자 이름 → 외부 실행기인지, given = 넘길 도구 묶음
def toolsets(enabled: Iterable[Toolset]) -> list[str]
def guide(*, head: bool) -> str
def remember(store, profile, hermes_session_id)   # 장부에 한 줄. 부르는 쪽 트랜잭션 안
# runner.py
HermesRunner.open_session(..., toolsets: Sequence[str] | None = None)  # None이 아니면 시크릿 세션. 못 지키면 HermesUnsupported
HermesRunner.delete_sessions(profile, session_ids) -> list[str]        # 아직 지우지 못한 id
HermesRunner.clear_deleted(profile) -> None
ModelOption.external: bool = False
HermesAdmin.secret_toolsets(profile) -> list[str]                      # Protocol 선언만. 거절이면 HermesError(이유)
# tests/fake_hermes.py: 위 다섯의 대역과 부른 기록
# --- 갈래가 만든다 ---
HermesAdmin.secret_toolsets의 구현                                     # HERMES. secret.toolsets(list_toolsets(profile)) → secret.refusal(load_config(), 모델 목록의 제공자, 넘길 도구 묶음)
Engine.secret_toolsets: Callable[[str], list[str]] | None = None       # ENGINE. None이면 시크릿 글을 거절. Engine._call로 부른다
runtime: engine.secret_toolsets = admin.secret_toolsets, 60초 작업 추가 # ERASE
SecretSessions(store, runner).tick()  (async)                          # ERASE, 새 파일 secret_sessions.py
Head.delivery_block(..., secret: bool = False)                         # ENGINE
```
```text
POST /projects/{id}/topics/start {…, secret?: bool}   Topic.secret?: true(거짓이면 키 없음)
HejoCore: Topic.secret: Bool, startTopic(…, secret: Bool = false)는 참일 때만 키를 싣는다
HejoApp:  TopicDeletionTarget.secret = false(기본값)
```

**(6) 화면.** 토글 이름 "시크릿 모드". 켰을 때 설명: "이미 아는 기억은 쓰지만 이 대화는 새로 기억하지 않아요. 대화와 웹 검색만 되고, 파일과 사진은 붙일 수 없어요."
- 맥 앱: 카드 아래 줄 왼쪽 빈자리. 값은 `TopicStartCard`와 `Request`에 넣는다. 금융 공간의 카드에는 토글이 없다. 켜면 첨부 단추를 막는다. 이미 붙인 것은 버리지 않되 뺄 때까지 보내기를 막고 이유(AC-7.5)를 보인다. 카드에서 켰을 때와 시크릿 주제 안에서는 외부 대화 가져오기 안내(`holdRecall`)보다 이 확인을 먼저 한다.
- 맥 앱 표시: `CustomerOriginText.badge` 한곳에서 "시크릿". 배지 자리가 없는 관제실 작은 창은 대화 머리의 편명 줄과 목록의 `편명 · 상태` 줄에 " · 시크릿"을 덧붙인다. 예약 결과를 받을 대화 목록(`ScheduleDesk`)에서는 뺀다.
- 웹앱: 버튼 줄 위. 값은 새 주제 초안과 같은 칸(`drafts['new:…']`)에 두되 글을 고치거나 모두 지워도 바뀌지 않는다. 취소하거나 보내기에 성공하면 함께 지우고, 글·첨부가 없는 카드를 새로 열면 꺼진다. `takeTopics`는 `new:` 초안을 주제 id로 조회하지 않는다(지금은 404를 받아 초안을 지운다). 첨부는 맥과 같다: 새 주제 카드는 `views/newtopic.js`가, 이미 있는 시크릿 주제는 `attach.js`가 막는다. "시크릿"은 대화 머리(`views/header.js`의 상태 글), 주제 목록(`drawer.js`), 확인 필요 목록(`topics.js`)에 붙인다.
- 삭제 확인: "Hermes·Paseo 원본은 남습니다" 대신 "Hermes에 있는 대화 기록까지 지웁니다. Hermes가 꺼져 있으면 다시 연결될 때 지웁니다. AI 모델 회사에 남는 기록은 지울 수 없습니다." 맥의 여러 주제 삭제와 프로젝트 삭제 글에는 "시크릿 대화는 Hermes 기록까지 지워요." 한 문장을 덧붙인다.
- 답 평가 버튼은 숨긴다. 웹은 `chat.js`가 지금의 `isInstagram`처럼 시크릿 여부를 줄에 넘긴다. 토글이 꺼져 있으면 `secret` 키를 보내지 않는다. 옛 서버가 `secret`을 모르면 `400`(`details.field: "secret"`)이다. 두 앱 모두 "서버의 HEJO를 업데이트하면 쓸 수 있어요. 글은 보내지 않았어요."로 보여 준다.

## 5. 기존 경로 판정
- 유지: 일반 세션 열기, 주제 하나를 지우는 경로, 헤드 기억 정리. 고침: 프로젝트 삭제에 이벤트 기록 지우기 한 줄.
- 헤드의 시크릿 판정은 `MemoryStore`와 `HeadOps.handle` 두 곳뿐이다. 교체·제거·이중 경로 없음.

## 6. 위험도
**고위험**(개인정보, 되돌릴 수 없는 삭제). 구현하지 않은 다른 모델의 검토가 있어야 완료다.
- 삭제 안전: 지우는 id는 장부에 있고 주인 주제가 없는 것뿐이다. 자취 정리는 존재하지 않는 출처 이름과 100년을 함께 건다.
- 되돌리기: 옛 플러그인은 `secret` 열을 몰라 시크릿 대화를 일반 대화로 다룬다. 되돌리기 전에 시크릿 주제를 지우라고 `scripts/hermes/README.md`의 "이전 판으로 되돌리는 순서"에서 DB 사본 만들기보다 앞에 적는다.
- 되살리기: 같은 README의 되살리기 절에 "시크릿 대화는 HEJO 백업에 없고, 되살리면 Hermes에 남은 사본도 지워진다. 백업 뒤에 시작한 것은 Hermes에 남는다"를 적는다.

## 7. 변경 성격
의미 추가. 일반 주제는 그대로이며 기존 시험으로 비교한다.

## 8. 수락 시험
**T-0(갈래 PROBE).** `check-compat.sh --secret-rpc-only`가 임시 환경의 실제 Hermes 게이트웨이에 직접 물어 확인한다. 하나라도 다르면 구현을 멈추고 계획을 고친다.

| 확인 | 통과 기준 |
| --- | --- |
| 기억과 도구(AC-2.1, 3.1, 3.2) | 가짜 모델이 받은 입력에 기억·성격 표식이 있다. 도구는 4(2) 표의 것뿐이고(`web_extract`가 없다), 더 있을 수 있는 것은 `tool_search`·`tool_describe`·`tool_call` 셋이며 그 안내에 나오는 이름도 표 안이다. 도구를 많이 부른 턴 뒤에도 기억·스킬 파일이 그대로이고 검토 호출이 없다. 게이트웨이를 다시 시작해도 같다 |
| 목록의 모양 | `["clarify"]`로 열면 `clarify` 하나, `["search", "clarify"]`로 열면 `clarify`와 `web_search` 둘뿐이다. xAI 열쇠가 있는 직원과 없는 직원 모두 같다 |
| 검색(AC-4.1) | 일반 세션의 표식은 찾아지고 시크릿 세션의 표식은 찾아지지 않는다(같은 직원, 다른 직원) |
| 삭제(AC-5.1, 5.3, 5.4) | 지운 뒤 저장소에 남는 것은 삭제 자취뿐이고, 자취의 시각을 8일 전으로 바꾼 뒤 정리하면 표식(글)이 사라진다. 글이 없는 번호 표시(`state_meta`의 `gateway.retired_session.v1.*`, `gateway.retired_route.v1.*`, `gateway.mutation.v1.*`, 표 `sessions_change_journal`과 `message_rare_rows`)는 남아도 된다. 두 표는 칸이 정확히 (`revision`, `session_id`)와 (`session_id`, `kind`, `id`)이고 `kind`가 Hermes가 정한 세 낱말뿐일 때만 허용한다. 옆 세션은 그대로다 |
| 압축 뒤 삭제(AC-5.6) | 대화를 압축시킨 뒤(압축이 실제로 일어났는지도 확인) 그 세션을 지우면 표식이 일반 표(SQL 조회)와 검색(MATCH) 어디에도 나오지 않는다. **세션 번호가 아니라 표식으로 찾는다.** 검색 색인의 속표(`messages_fts*`의 `_data`·`_idx`·`_docsize`·`_config`)는 지운 조각이 한동안 남는 곳이라 뺀다. 남아도 되는 것은 삭제 자취뿐이다. `compression.in_place: false`에서 어떻게 되는지도 적어 둔다(통과 조건은 아니다. HEJO가 거절한다) |
| 남는 파일 | 지운 뒤 임시 `HERMES_HOME` 전체에서 표식을 찾아 남은 파일을 모두 적는다. DB는 위에서 SQL로 보므로 직원 폴더의 `state.db`·`state.db-wal`·`state.db-shm` 세 이름만 정확히 뺀다. 모델 호출을 한 번 실패시켜 `sessions/request_dump_*`가 남는지도 본다. 10절에 없는 것이 나오면 멈추고, 있는 것이면 10절의 문구를 사실에 맞춘다 |
| 죽은 접수(AC-5.2) | 답 도중 게이트웨이를 끝내고 다시 켠 뒤, 접수를 거두고 정리하면 그 세션이 지워진다 |
| 로그 | 게이트웨이 로그에 사용자 글의 표식이 없다. 검색어는 10절의 한계이므로 가짜 모델의 검색어에는 표식을 넣지 않는다 |

**T-1(통합 뒤).** `check-compat.sh --secret`이 같은 것을 HEJO의 경로로 확인한다: 시크릿 주제 시작 → 답 → 직원이 되묻고 사용자가 고른 답을 받아 이어짐 → 주제 삭제 → 2분 안에 사라짐. HEJO는 지금까지 `gui` 표지로만 세션을 열었으므로 되묻기는 `tool` 표지에서 처음 확인하는 것이다. 게이트웨이를 띄운 직원이 아닌 직원으로도 한 번 한다.

자동 시험: 4(4) 표 한 줄마다 하나, REQ-1·5·6, 끼워 넣기가 `runner.steer`를 부르지 않음, 음성 글 거절, 거절 조건 한 줄마다 하나(`in_place`는 없음·참·거짓·글자 값), 프로젝트 삭제 뒤 이벤트 기록, 백업(AC-8.1), HejoCore 읽기·쓰기, 첨부 거절(시작·대화 중), 맥 카드(켜기·되돌림·다시 보내기·거절·먼저 붙인 파일), 맥 두 창의 머리·목록 표시와 삭제 글 셋(하나·여러 개·프로젝트), 웹 카드(켜기 → 입력 → 지우기 → 다시 입력 → 목록 다시 읽기 → 본문에 `secret: true`, 먼저 붙인 파일), 웹 머리·목록 표시와 삭제 글.
실제 창 확인: 맥 앱과 아이폰 폭의 토글 자리, 긴 이름, 어두운 배경.

병합 전 점검(AGENTS.md 시험 순서): 바뀐 부분의 HejoApp 시험, 플러그인 전체, HejoCore 전체, T-0·T-1, `check-private.sh`(커밋 전과 `--history`), `check-examples.py`. HejoApp 전체 시험은 릴리스 뒤 몫이므로 돌리지 않았다고 보고에 적는다.

## 9. 작업 범위

**통합 담당(이 대화)만 고치는 파일**
- 계약 커밋: `docs/api-contract.md`, `docs/api-examples`
- 기반 커밋: `plugin/hejo_app/store.py`, `secret.py`, `runner.py`, `plugin/tests/fake_hermes.py`, `test_secret_rules.py`(새. 거절 조건 한 줄마다 하나와 이행), `test_contract_examples.py`, `apps/macos/HejoCore`, `TopicWorkspaceContracts.swift`
- 통합: `docs/ARCHITECTURE.md`, `CHANGELOG.md`, `docs/changes/secret-topic`

**갈래** (`P` = `plugin/hejo_app/`, `T` = `plugin/tests/`, `S` = `scripts/hermes/`, `A` = `apps/macos/HejoApp/Sources/HejoApp/Terminal/`, `W` = `plugin/dashboard/webapp/`)

| 갈래 | 하는 일 | 담당 파일 | 선행 |
| --- | --- | --- | --- |
| PROBE | T-0, T-1 검사 도구 | `S`의 `compat_secret.py`(새), `test_secret_compat.py`(새), `check-compat.sh`, `test-check-compat.sh`, `fake_model_server.py` | 없음 |
| HERMES | 세션 열기·지우기·설정 읽기 | `P`의 `hermes_gateway.py`, `adapter.py`, `hermes_admin.py`, `hermes_surface.json`, `T`의 `fake_gateway.py`, `test_hermes_gateway.py`, `test_hermes_boundary.py`, `test_hermes_admin.py`, `S`의 `README.md` | PROBE |
| ENGINE | 시크릿 전달 | `P`의 `engine.py`, `head/__init__.py`, `head/recall.py`, `T`의 `test_secret_delivery.py`(새) | PROBE |
| ERASE | 장부 정리, 연결, 백업 | `P`의 `secret_sessions.py`(새), `runtime.py`, `data_backup.py`, `T`의 `test_secret_sessions.py`(새), `test_data_backup.py` | PROBE |
| SERVICE | 받기·거절·삭제·누르는 압축의 확인 | `P`의 `service.py`, `views.py`, `ratings.py`, `schedules/api.py`, `T`의 `test_secret_topic.py`(새) | 없음 |
| HEAD | 헤드가 못 보고 못 쓰게 | `P`의 `head/memory_store.py`, `head/tool.py`, `T`의 `head/test_secret_topic.py`(새) | 없음 |
| CARD | 맥 새 주제 카드와 첨부 안내 | `A`의 `Logic/TopicStartCard.swift`, `Logic/TerminalErrorText.swift`, `Views/TopicStartCardView.swift`, `Model/TerminalModel.swift`(삭제 대상에 시크릿 여부 채우기 포함), 시험 `TopicStartTests.swift` | 없음 |
| MARK | 맥 표시·삭제 글·평가 숨김 | `A`의 `Logic/CustomerChannelRules.swift`, `Views/TopicDeleteConfirmation.swift`, `Views/ChatView.swift`, `Views/LightHeader/LightTopicList.swift`, `Header/BoardingPassHeader.swift`, `Views/CenterView.swift`, `Logic/TopicBulkText.swift`, `Views/OverlayHost.swift`(프로젝트 삭제 글), `Model/ScheduleDesk.swift`, 시험 `SecretTopicMarkTests.swift`(새), `TopicDeleteMenuTests.swift` | 없음 |
| WEBCARD | 웹 새 주제 카드 | `W`의 `js/newtopic.js`, `js/views/newtopic.js`, `js/session.js`, `js/contract.js`, `css/newtopic.css`, `T`의 `webapp/newtopic.test.mjs`, `webapp/session.test.mjs`, `webapp/testids.json`, `test_webapp_light.py` | 없음 |
| WEBMARK | 웹 표시·삭제 글·평가 숨김·첨부 안내 | `W`의 `js/views/header.js`, `js/views/chathead.js`(삭제 글), `js/views/drawer.js`, `js/views/topics.js`, `js/views/chat.js`, `js/views/chatrow.js`, `js/attach.js`, `css/header.css`, `css/drawer.css`, `T`의 `webapp/chat.test.mjs`, `webapp/chatrow.test.mjs`, `webapp/drawer.test.mjs`, `webapp/attach.test.mjs`. 새 `data-testid`를 만들지 않는다 | 없음 |

- 병렬 갈래: 있음. 난이도는 PROBE·HERMES·ENGINE·ERASE가 어려움, 나머지는 보통이다. 갈래의 완료 조건은 담당한 AC와 4(4) 표의 시험이 통과하고 고정 약속을 지키는 것이다.
- HERMES·ENGINE·ERASE가 PROBE를 기다리는 까닭: Hermes가 소스에서 읽은 대로 움직이지 않으면 이 셋을 다시 만들어야 한다.
- 시작 순서: 계약 커밋 → 기반 커밋(그동안 PROBE도 함께) → SERVICE·HEAD·CARD·MARK·WEBCARD·WEBMARK를 동시에 → T-0이 통과하면 HERMES·ENGINE·ERASE를 동시에 → 통합.
- 가장 긴 사슬: PROBE → ENGINE → 통합과 T-1.
- 갈래마다 따로 worktree를 쓴다. 갈래는 자기 시험만 돌리고, 갈래 사이를 잇는 시험과 전체 시험은 통합 담당이 돌린다. 갈래의 커밋은 통합 담당이 `hejo/secret-topic`에 합친다.
- 나눈 까닭: 화면은 카드와 표시가 다른 파일이고, 서버는 받기·보내기·지우기·헤드가 고정 약속으로만 만난다. 웹의 `testids.json`은 시험이 화면과 정확히 맞아야 해서 카드 갈래만 고친다.
- 하지 않는 것: 자동 삭제, 시크릿 주제끼리의 기억, 이미 만든 주제를 시크릿으로 바꾸기, 음성대화(늘 따로 여는 일반 주제다), 펫 말풍선의 글 가리기, Hermes 본체 수정, `rollback.sh`, `VERSION`, 릴리스.

## 10. 가정과 알려진 한계
사용자에게 그대로 알릴 것
- AI 모델 회사와 검색 서비스에는 그쪽 규칙대로 기록이 남는다.
- 검색어와, AI가 답을 거절했을 때의 그 글 앞부분은 이 컴퓨터의 Hermes 로그에 얼마간 남고 HEJO가 지울 수 없다.
- 지운 뒤에도 턴별 마지막 답은 약 8일, 글 조각은 새 기록이 덮어쓸 때까지 Hermes와 HEJO의 DB 파일 안에 남을 수 있다. 조각은 화면과 검색에 나오지 않는다.
- 지운 대화의 Hermes 번호는 기한 없이 남는다. v1.1.0부터는 사용자 글이 있던 줄의 번호도 함께 남아 글이 몇 개였는지 셀 수 있다. 글과 제목은 없다.
- Hermes가 자기 목록에 쓸 제목을 지으려고 첫 글을 같은 직원의 모델(또는 그 직원에게 정해 둔 보조 모델)에 한 번 더 보낸다. 그 제목은 대화를 지울 때 함께 지워진다.
- 시크릿 대화를 한 직원의 이름을 Hermes에서 바꾸면 그 기록은 새 이름 아래로 옮겨져 HEJO가 찾지 못한다. 이름을 되돌리면 지운다. 이름을 바꾸기 전에 시크릿 대화를 지우면 이런 일이 없다.
- 글을 접수하는 순간 Hermes가 꺼지면 다시 켜졌을 때 같은 글을 다시 보낸다. 그 사이에 직원의 설정을 바꿨어도 그 글 하나는 새 설정을 확인하지 않고 나간다.
- 모델 호출이 실패하거나 Hermes 저장소에 문제가 생기면, 그때까지의 대화가 담긴 파일(`sessions/request_dump_*`, 드물게 `sessions/<번호>.jsonl`과 `pending_messages/`)이 기한 없이 남을 수 있다. 번호로 지우는 공개된 방법은 이 파일을 치우지 않고(`gateway/session_prune.py:93-99`), 그 폴더는 Hermes 소유라 HEJO가 직접 지우지 않는다.
- 시크릿 대화를 지우기 전에 뜬 Hermes 백업, 맥 전체 백업, 운영자가 손으로 만든 `hejo.db` 사본에는 남는다. HEJO 백업에는 없으므로 HEJO를 백업으로 되살리면 시크릿 대화는 돌아오지 않는다.
- 다른 Hermes 플러그인이나 직접 켠 기록·전송 설정이 대화를 따로 기록하면 막을 수 없다.
- 다른 기기의 화면에는 목록을 다시 읽을 때까지 지운 주제가 보일 수 있다(지금의 삭제와 같다).

가정: Hermes 동작은 소스를 읽고 정한 뒤 T-0으로 실제 게이트웨이에서 확인했다. 확인한 판과 결과는 [plan-review.md](plan-review.md)에 적었다.

## 11. 사용자 확인
- 질문 도구로 셋을 받았고(2절), 구현 중에 되묻기를 늘 켜기로 정했다. 검토에서 고친 것에 맞춰 계약에 세 줄(거절 까닭, 이름을 바꾼 직원의 한계, 모델 목록의 `aliases`)을 보태는 것도 승인받았다. 끝나면 main에 병합하라는 지시를 받았다(0절).
- 계획 담당의 판단이라 보고에서 알리는 것
  - 웹은 검색 결과까지만 보고 페이지는 열지 않는다. 파일과 사진은 붙일 수 없다. 둘 다 사본이 Hermes 폴더에 기한 없이 남고 지울 공개된 방법이 없어서다. 나중에 넓히려면 `secret.py`의 표와 첨부 확인만 고치면 된다.
  - 함께 넣은 도구: X 검색, 되묻기, 헤드의 기억 읽기(목차·찾기·읽기·보관 파일 목록). 모두 읽기이고 새로 적지 않는다.
  - 제목은 고정하고, 음성 글은 받지 않는다.
  - 외부 기억·외부 실행기를 쓰거나 압축 때 세션 번호를 바꾸도록 설정한 직원은 거절한다.
  - 답하는 도중에 보낸 글은 끼워 넣지 않고 다음 차례로 보낸다.
  - `fix/tool-failures`가 main에 없으면 기다리지 않고 그 위에서 시작한다. main 병합은 그 브랜치가 합쳐진 뒤에 하고 점검을 다시 돌린다(0절).
