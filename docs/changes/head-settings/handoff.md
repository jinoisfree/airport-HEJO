# [설계 인계: head-settings / 헤드가 말로 HEJO 설정을 바꾸기]

## 0. 기준
- base_commit: 원격 main `26534001ff634692f5d76245286af2d8bd2d99e3`(v0.8.15). 작성일 2026-12-25.
- 작업 폴더의 현재 브랜치 `hejo/chat-declutter-motion`은 0.8.12 계열이라 쓰지 않는다. 원격 main에서 새 worktree와 `hejo/head-settings` 브랜치를 만든다.
- 승인 상태: 방향과 확인 방식은 사용자 결정(2026-12-25). 이 계획과 계약 변경은 시작 화면 승인 대기. 3판은 계획 검증 1차(BLOCKED)의 지적을 반영했다(`plan-review.md`).

## 1. 공식 문서
- 계약 `docs/api-contract.md` 1.9.1(hejo_head), 5(Message·Topic), 6, 8, 10, 11, 14절. 구조 `docs/ARCHITECTURE.md` 7절.

## 2. 요구와 수락 기준
문제: 헤드는 개발팀장 지정 같은 설정을 할 도구가 없어 사용자를 설정 화면으로 보낸다. 웹앱에는 그 메뉴도 없다.

사용자 결정
- 헤드가 HEJO의 모든 설정을 다룬다.
- 2판(2026-12-25): 권한을 더 넓힌다. 카드는 꼭 필요한 것만 남기고, 범위 밖으로 뒀던 것도 넣거나 화면을 열어 준다.
- 위험이 커지는 설정은 대화에 확인 카드를 띄우고 사용자가 '바꾸기'를 한 번 눌러야 적용한다. 나머지는 말하면 바로 적용한다.

| ID | 요구 | 수락 기준 |
| --- | --- | --- |
| REQ-1 | 설정을 보고 바꾼다 | AC-1 `settings_list`가 아래 표의 모든 항목을 이름·지금 값·고를 수 있는 값·카드 필요 여부로 돌려준다. AC-2 서버에 있는 바로 적용 항목은 `settings_set` 뒤 다시 읽은 값이 바뀌어 있을 때만 `applied`다(맥 앱 항목은 AC-7) |
| REQ-2 | 위험한 설정은 카드 | AC-3 카드 항목은 `settings_set`만으로 값이 바뀌지 않고 `waiting`을 돌려준다. 로그인한 앱·웹앱의 '바꾸기'로만 적용된다. AC-4 '취소', 24시간 경과, 그 사이 값이 달라진 줄은 적용되지 않는다. AC-5 같은 카드를 두 번 눌러도 한 번만 적용된다 |
| REQ-3 | 사용자 글에 답할 때만 | AC-6 깨우기·직원 보고·개인 대화 참고·후속 답 턴과 헤드가 아닌 직원은 `settings_set`과 `settings_open`이 모두 거절되고 변경 기록과 화면 열기 요청이 생기지 않는다 |
| REQ-4 | 맥 앱 설정 | AC-7 맥 앱 항목의 `settings_set`은 `sent`를 돌려주고 헤드는 바꿨다고 말하지 않는다. 켜져 있는 맥은 헤드의 답이 끝나면 적용하고, 다시 읽은 값을 보고해야 `applied`가 된다. 실패를 보고하면 `failed`다. 꺼진 맥은 다음 연결 때 적용한다. 그 뒤 사용자가 앱에서 직접 바꾼 값은 옛 요청이 덮지 않는다 |
| REQ-5 | 기록과 되돌리기 | AC-8 바꾼 줄이 답 아래에 이전 값과 새 값으로 남고 '되돌리기'가 이전 값을 복원한다. 고용, 삭제, 로그아웃, 업데이트 설치에는 되돌리기가 없다고 카드에 적는다 |
| REQ-6 | 개발팀장 거절 사유 구분 | AC-9 `dev_start`가 팀장 없음, 개발 저장소 없음, 팀장 대화 열기 실패를 서로 다른 문장으로 알린다. 팀장이 없으면 `settings_set studio.lead`를 쓰라고 안내한다 |
| REQ-8 | 카드를 한 번에 | AC-11 한 답의 카드 항목이 여러 개여도 카드는 하나고 '모두 바꾸기' 한 번으로 적용된다. 줄을 뺄 수 있고 결과가 줄마다 남는다 |
| REQ-9 | 화면 열어 주기 | AC-12 `settings_open`이 맥 앱 하나에서만 해당 화면을 열고, 60초가 지난 요청은 열지 않는다 |
| REQ-10 | 헤드 대화에서는 옛 확인 방식이 끼어들지 않는다 | AC-13 헤드에게 보낸 "테마 다크로 바꿔줘", "지금 테마 알려줘", "web 도구 켜줘", "승인 꺼줘"에 옛 확인창·확인번호·고정 답이 나오지 않고 헤드에게 전달된다. 헤드에게 붙는 도구 안내문도 옛 문장 대신 `settings_set`을 가리킨다. 다른 직원 대화의 동작은 그대로다 |
| REQ-11 | 수명 | AC-14 헤드 교체, 주제·프로젝트 삭제, 보관, 24시간 경과, 재시작 뒤의 상태가 4절 수명 표와 같다. 화면을 누르지 않아도 만료가 처리되고 '내 답 필요'에서 빠진다 |
| REQ-7 | 앱·웹앱 표시 | AC-10 카드와 줄이 맥 앱과 아이폰 웹앱에 모두 보이고 기다리는 카드가 '내 답 필요'에 센다 |

### 설정 표 (한 항목 = 표 한 줄, 2판: 사용자 "좀더 권한 넓혀봐" 반영)
| 묶음 | 바로 적용 | 확인 카드 |
| --- | --- | --- |
| 개발실 | 개발팀장 지정 | |
| 직원 | 모델, 추론, 승인·질문 대기 시간, 답 서식, 도구 끄기, 스킬 켜기·끄기, 기억해 둔 허락 철회, 관제탑 관리 켜기·끄기 | 승인 방식, 도구 켜기, 고용. Hermes가 확인을 요구한 모델 변경 |
| 관제실 | 먼저 말 걸기, 음성대화 켜기·끄기·모델·목소리·말투, 답 평가 전달, 고용 템플릿, 기억 정리 담당, 클로드 기억 폴더 켜기·끄기 | 헤드 교체 |
| 프로젝트 | 만들기, 이름, 설명, 구성원 추가·빼기, 담당, 작업 폴더, 새 프로젝트 기본 폴더, 서식 안내 | 프로젝트 삭제 |
| 주제 | 이름, 보관·보관 해제, 주제별 모델·추론 | 주제 영구 삭제 |
| 맥 앱 | 글자 크기, 보내기 키, 보내기 방식, 도구 표시, 메시지 버튼, 알림 종류·방식·소리, 펫 이름·크기·위치 초기화·말풍선·바로 답하기·세 손가락 탭, 관제실 칸, 테마, 동작 줄이기, 메뉴 막대, 단축키, 로그인할 때 열기, 자동 업데이트 | 서버 추가·전환·목록에서 빼기, 로그아웃, 업데이트 설치 |

- 카드로 남긴 기준: 사용자가 고른 다섯 가지, 되돌릴 수 없는 삭제, 앱 연결이 끊기는 일.
- **한 카드로 묶기.** 한 답에서 부탁한 카드 항목은 카드 하나에 모으고 '모두 바꾸기' 한 번으로 적용한다. 줄마다 빼고 적용할 수 있다. 일부가 실패하면 줄마다 결과를 남긴다.
- 서버 전환·로그아웃·업데이트 설치는 카드를 누른 그 맥에만 적용한다. 웹앱에서는 "맥 앱에서 눌러 주세요"로 보인다. 서버 카드는 주소 전체를 보여 주고 기존 https 규칙을 지킨다.
- 예약은 기존 `schedule_*`을 그대로 쓴다.
- 지금 헤드의 `hejo_head` 도구 끄기는 새 경로에서도 `409 head_tool_required`로 거절한다(`HeadDesk.put_tool`을 그대로 부른다).

`SettingsAnchor` 가운데 이름만으로 갈래가 불분명한 것(나머지는 표의 같은 이름 줄이며 T-5가 빠짐없이 대조한다)

| 앵커 | 분류 |
| --- | --- |
| resetPet | 바로 적용. 이전 위치로 되돌릴 수 있다 |
| preview, permission, headMemory | 화면 열어 주기 |
| archive | 주제 보관·보관 해제 줄 |
| headScope | agentHeadManaged와 같은 줄(관제탑 관리) |
| status, version, logs, diagnostics | 정보 전용 |

### 헤드가 화면을 열어 주는 것 (값은 사용자가 넣거나 누른다)
- 로그인, 금고, macOS 시스템 권한, 공유 라이브러리 부여와 계정 연결(기존 일회 동의), 직원 사진.
- 펫 미리보기, 헤드 기억 화면도 여기에 든다.
- `settings_open`이 가장 최근에 쓴 맥 앱에서 그 화면을 연다. 60초가 지나면 열지 않는다. 연결된 맥 앱이 없으면 위치만 말한다.

### 끝까지 헤드가 하지 않는 것
- 비밀번호·카드번호 같은 비밀 값 다루기, 금고·결제·허락 요청의 대리 승인, 푸시 승인, 카드 대신 누르기.

## 3. 유지할 계약
- 화면이 쓰는 기존 설정 경로의 모양·검증·오류, 이벤트 10종, 스키마 번호 3, 기존 `hejo_head` action.
- 대신 쓴 글(`authored: "head"`)은 설정 명령으로 해석하지 않는다. 직원은 이 도구를 쓸 수 없다.
- Hermes 설정은 기존 `service.admin`의 공개 표면으로만 바꾼다.

## 4. 책임과 흐름
- 새 꾸러미 `plugin/hejo_app/head_settings/`가 설정 표, 카드 판정, 변경 기록을 소유한다. 표의 읽기·쓰기는 화면이 쓰는 기존 서비스 함수(`put_agent_config`, `lead_set` 등)를 부르고 검증을 복사하지 않는다.
- 흐름: 헤드 도구 → 턴·신원 확인(`head/tool.py`) → `SettingsP.set` → 표가 카드 여부 판정 → 적용 또는 카드 → 헤드 답에 줄 표시 → 앱의 '바꾸기' → 서버가 이전 값을 다시 대조하고 적용 → 다시 읽어 확인.
- 카드 여부는 서버의 표만 정한다. 도구 인자로 바꾸거나 건너뛸 수 없다.

고정 약속(갈래가 함께 쓴다)
```text
도구: settings_list {area?, profile?, project_id?}
      settings_set  {key, value, profile?, project_id?, topic_id?}
      settings_open {screen}
  행: {change_id, key, label, target, before, after, state}

class SettingsP(Protocol):                                  # head/types.py
    def list(self, area, profile, project_id) -> list[dict]
    def set(self, *, head_profile, topic_id, delivery_id, origin_key, key, value,
            profile, project_id, target_topic_id) -> dict   # 거절은 Refused

    def open(self, *, screen, topic_id, origin_key) -> dict

SettingChange = {id, card_id|null, key, label, target_label, before_label, after_label, area "server"|"app",
                 state "waiting"|"sent"|"applied"|"denied"|"expired"|"stale"|"failed"|"unconfirmed"|"undone",
                 can_undo bool, created_at, resolved_at|null}
Message.setting_changes?   헤드 답에만, 없으면 키 생략
Topic.setting_waiting?     기다리는 카드가 있을 때만 true, 없으면 키 생략. /pending의 card_topics에도 센다
POST /head/setting-changes/{id}        {action: "undo"} → {changes, topic}
POST /head/setting-cards/{card_id}     {action: "apply"|"deny", only?: [change id], device_id?} → {changes, topic}
GET  /app-settings               → {revision, values: {key: {value, revision}}, open?: {id, screen, device_id, expires_at}}
PUT  /app-settings  {device_id, name, active_at, seen_revision, values, results: [{key, revision, ok, reason?}]} → 같은 모양
```
```python
# head_settings/row.py (공유 파일, 먼저 확정)
@dataclass(frozen=True)
class Row:
    key: str; label: str
    area: Literal["studio", "agent", "head", "project", "topic", "app"]
    target: Literal["none", "agent", "project", "topic"]
    read: Callable[[Ctx, str | None], Awaitable[Any]]
    write: Callable[[Ctx, str | None, Any, bool], Awaitable[None]]   # 마지막 값은 카드 확인 여부
    show: Callable[[Any], str]
    choices: Callable[[Ctx, str | None], Awaitable[list | str]]
    card: Callable[[Any, Any], bool] = lambda before, after: False
    undo: bool = True
# rows_*.py는 ROWS: tuple[Row, ...] 하나만 내보내고 desk.py가 합친다. key가 겹치면 시작할 때 오류다.
# jobs.py의 거절 표시(details["head"]): "no_lead" | "no_target" | "lead_chat"
```
- 도구는 별도 스레드에서 불리므로 서버 이벤트 루프에 맡기고 최대 60초 기다린다(도구 통로 기한 90초보다 짧게). 적용은 한 번에 하나씩 한다.
- DB 표 두 개(개인 칸, 번호 유지). 쓰기 주체는 표마다 하나다.

| 표 | 원본인 것 | 쓰기 주체 |
| --- | --- | --- |
| `head_setting_changes` | 변경 기록과 카드 상태. 설정 값의 원본은 아니다(원본은 기존 저장소) | `changes.py`만 |
| `app_settings` | 맥 앱에 바라는 값과 맥별 마지막 보고. 실제 값의 원본은 각 맥의 UserDefaults 등 기존 자리다 | `app_sync.py`만 |

맥 앱 항목의 상태
- `settings_set` 또는 카드의 '바꾸기' → `sent`(맥에 보냄, 적용 확인 전). '내 답 필요'에 세지 않는다. 결과를 모르는 실패인 `unconfirmed`와 다르다.
- 화면 문구: `sent`는 "맥 앱에 보냈어요", 연결된 맥이 없으면 "맥 앱이 연결되면 바꿔요". 헤드 도구 설명에도 `sent`는 완료가 아니라고 적는다.
- `PUT /app-settings`의 `results`에 첫 성공이 오면 `applied`, 알려진 맥이 모두 실패하면 `failed`다. 남은 맥은 다음 연결 때 적용한다. 결과로 줄이 바뀌면 `topic.updated`를 낸다.
- 이전 값은 가장 최근에 쓴 맥이 보고한 값이다. 보고가 없으면 "알 수 없음"으로 적고 되돌리기를 주지 않는다.
- 같은 항목의 새 요청이 오면 아직 `sent`인 옛 줄은 `stale`이다.
- 되돌리기는 이전 값을 새로 바라는 값으로 보내고, 성공 보고가 와야 `undone`이 된다. 그 전에는 `applied`로 두고 되돌리기를 숨긴다.
- 서버 전환·로그아웃·업데이트 설치는 실행 직전 `sent`이고, 그 맥이 다시 연결해 결과를 보고하면 `applied`, 24시간 안에 보고가 없으면 `unconfirmed`다. 연결이 끊기는 동작이라 실행 전에 성공으로 적지 않는다.

수명

| 일 | 처리 |
| --- | --- |
| 헤드가 바뀌거나 지정 해제 | 이전 헤드가 만든 `waiting`은 `expired`, 남은 줄의 되돌리기는 없앤다. 새 헤드는 이어받지 않는다. 카드로 헤드를 바꾼 바로 그 줄은 `applied`로 남는다 |
| 주제·프로젝트 삭제 | 그 주제의 변경 기록은 외래 키 CASCADE로 함께 지운다. 이미 바뀐 설정과 맥에 바라는 값은 남는다 |
| 주제 보관 | `waiting`을 `expired`로 닫는다. 보관을 풀어도 되살리지 않는다. 카드만 기다리는 주제는 보관할 수 있다 |
| 24시간 경과 | `runtime`의 60초 주기 작업이 `expired`로 바꾸고, `dev_announce.emit_dev`처럼 지금 주제를 실은 `topic.updated`(reason `status`)를 낸다. 카드를 누를 때도 만료를 다시 본다 |
| 서버 재시작 | `waiting`과 `sent`는 이어진다. 적용 도중이던 줄은 `unconfirmed`로 바꾸고 다시 쓰지 않는다 |
| 맥별 보고 | 마지막 연결 뒤 30일이 지나면 같은 주기 작업이 지운다. 그 맥이 돌아오면 새 맥처럼 지금 값을 먼저 보고한다 |
| 화면 열기 요청 | 메모리에만 60초 둔다. 재시작하면 사라진다 |
- 같은 글·항목·대상·값의 재시도는 같은 행을 돌려준다. 결과를 확인하지 못하면 `unconfirmed`로 두고 자동으로 다시 쓰지 않는다.
- 새 이벤트 종류는 없다. 앱은 `message.completed`와 `topic.updated`로 갱신하고, 연결할 때와 `area: "app"` 줄을 받았을 때 `GET /app-settings`를 읽는다.
- 기록과 로그에 비밀·경로를 넣지 않는다. 작업 폴더 값은 화면 응답에만 싣는다.

## 5. 기존 경로 판정
- 유지: 설정 화면과 기존 서비스 함수, `schedule_*`. 통합: 카드 대기는 기존 `card_topics` 계산에 더한다.
- **교체(헤드 대화만): 옛 채팅 관리.** 받는 직원이 헤드이면 옛 방식이 문장을 먼저 가져가지 않는다. 권위 경로는 헤드 대화에서 새 설정 표 하나다. 계약 1.12절을 함께 고친다.
  - 맥 앱: `TerminalModel`의 호출부에서 받는 직원이 헤드이면 `NaturalControl.handle`을 부르지 않는다. 조회와 변경이 한 함수라 조회 문장도 헤드에게 가고 헤드가 `settings_list`로 답한다. `NaturalControl.swift`는 고치지 않는다.
  - 서버 `natural_control.py`: 헤드 대화에 남기는 것은 헤드 상태 조회와 기억 다시 만들기(그 확인번호와 취소)뿐이다. 헤드 지정·해제, 관리 켬/끔, 설정·도구·고용·이름·담당, 승인 해제 고정 답, 일반 조회는 헤드에게 넘긴다. "설정 취소"는 기다리는 확인번호가 있을 때만 받는다. 번호를 받은 뒤 그 직원이 헤드가 되면 기억 다시 만들기가 아닌 번호는 버리고 기존 만료 문장으로 답한다.
  - 서버 `hire.py`의 `capability_guide`: "꺼진 도구는 '도구 이름 켜줘'로 요청하도록"이라는 안내를 헤드에게는 `settings_set` 안내로 바꾼다.
  - 유지: 매일 예약과 다른 직원 대화 전체.
- 교체: `head/tool.py`의 `DEV_NO_LEAD` 한 문장을 원인별 문장으로 바꾸고 옛 문장은 지운다. 개발 저장소가 없을 때는 서버 관리자가 서버에서 등록하는 값이라 헤드와 앱 설정에서 바꿀 수 없다고 안내한다.

대안: (가) 항목마다 도구 action을 만든다 → 설명문이 커지고 확장이 여러 곳에 흩어져 기각. (나) 카드를 Hermes 허락 요청으로 띄운다 → 턴이 끝나면 사라지고 승인 모드가 '묻지 않기'이면 건너뛰어 기각.

## 6. 위험도
- **고위험**(권한·승인 방식을 바꾼다). 필요한 증거: 서버 3(임시 `HERMES_HOME`의 실제 조립 경로), 맥 앱·웹앱 2와 화면 확인.
- 되돌리기: 새 표 두 개는 옛 버전이 무시한다. 도구 세 action과 경로를 빼면 기능이 꺼지고 이미 바뀐 설정은 남는다.
- 구현에 참여하지 않은 다른 모델의 검토 전에는 최대 '부분 완료'다.

## 7. 변경 성격
- 의미 변경(기능 추가). 기존 설정 화면의 동작은 그대로이며 기존 시험으로 비교한다.

## 8. 수락 시험
| 시험 | 대상 | 위치 |
| --- | --- | --- |
| T-1a 표 전체 읽기·쓰기·되돌리기, 카드 판정, 만료·값 바뀜·중복 누르기, 헤드 자신의 `hejo_head` 끄기 거절 | AC-1~5, 8, 11 | `plugin/tests/head_settings/` |
| T-1b 맥 앱 항목: `sent` → 성공 보고 `applied`, 실패 보고 `failed`, 보고 없으면 `sent` 유지, 두 대 중 한 대 실패, 새 요청 뒤 옛 줄 `stale`, 이전 값을 모를 때 되돌리기 없음, 서버 전환·로그아웃·업데이트의 24시간 뒤 `unconfirmed` | AC-7 서버 쪽 | `head_settings/test_app_sync.py`, `test_integration.py` |
| T-1c 수명 표의 줄마다 하나씩. 만료는 시계를 넘기고 주기 작업만 돌려 `topic.updated`와 `/pending`을 본다 | AC-14 | `head_settings/test_changes.py`, `test_integration.py` |
| T-2 턴·신원 거절(`settings_set`·`settings_open` 각각), 개발팀장 사유 | AC-6, 9 | `plugin/tests/head/` |
| T-3 맥 앱 적용·늦은 연결·옛 요청 무시 | AC-7, 12 | `HejoAppTests/Settings/Remote/` |
| T-4 카드와 '내 답 필요' | AC-10 | `HejoAppTests/Terminal/`, `plugin/tests/webapp/` |
| T-5 설정 화면의 모든 `SettingsAnchor`가 설정 표 또는 '화면 열어 주기' 목록에 있다(정보만 보여 주는 줄은 따로 적는다) | 빠진 설정 방지 | T-3과 같은 곳 |
| T-6 헤드 말 → 개발팀장 지정 → `dev_start` 성공 | 처음 문제 | `plugin/tests/head_settings/` |
| T-7 헤드 대화는 통과, 다른 직원 대화는 그대로. 맥 앱의 기존 `NaturalControlTests.swift`는 고치지 않고 회귀로 돌린다 | AC-13 | `plugin/tests/test_natural_control.py`, `HejoAppTests/Terminal/HeadNaturalControlTests.swift` |

상태: 명세만 있음, 전부 [미실행]. 전체 시험은 test-host로 돌리고 맥 앱은 `scripts/test-app.sh`를 쓴다. 커밋 전 `check-private.sh`와 `check-examples.py`를 통과시킨다.

## 9. 작업 범위와 갈래
먼저 이 대화가 공유 파일에 계약, 예시, 표, 경로, 공용 모델을 확정한다(`contract:` 커밋). 공유 파일에는 `row.py`와 실행 연결부도 들어간다. 그 뒤 열두 갈래를 동시에 시작한다.

| 갈래 | 담당 | 난이도 |
| --- | --- | --- |
| SV | 카드 판정과 묶기, 변경 기록, 적용·되돌리기(`desk.py`, `changes.py`) | 어려움 |
| R1 | 설정 줄: 개발실·직원·고용 | 보통 |
| R2 | 설정 줄: 관제실 | 보통 |
| R3 | 설정 줄: 프로젝트·주제와 맥 앱 항목 이름 | 보통 |
| AS | 맥 앱에 바라는 값, 기기별 보고, 화면 열기 요청(`app_sync.py`) | 보통 |
| TL | 헤드 도구 세 action, 안내문, 개발팀장 거절 문장 | 보통 |
| DL | 개발 작업 서비스의 거절 표시 | 단순 |
| NC | 헤드 대화에서 옛 확인번호 끄기 | 단순 |
| MA | 맥 앱: 값 받기·적용·보고 | 보통 |
| MO | 맥 앱: 화면 열기, 서버 전환·로그아웃·업데이트 실행 | 보통 |
| MC | 맥 앱: 묶음 카드와 바뀐 줄, 헤드 대화에서 옛 확인창 끄기 | 보통 |
| WB | 웹앱: 묶음 카드와 바뀐 줄 | 보통 |

병렬 갈래: 있음. 열두 갈래 모두 동시에 시작한다. 가장 긴 선행은 공유 파일 → 갈래 한 단계다. 웹앱은 저장·전송·화면이 한 흐름이라 한 갈래로 묶었다.
통합 점검은 서버 시험, 맥 앱 시험, 웹앱 시험, 계약·개인정보 검사를 서로 독립된 묶음으로 나눠 동시에 돌린다. 맥 앱 전체 시험은 메인 스레드가 밀리지 않게 `scripts/test-app.sh` 하나로 돌린다.
금지: Hermes 본체, 확정 시안, `VERSION`, 실제 `~/.hermes`, 직접 푸시.

## 10. 가정·미확정
- [가정] 맥이 여러 대면 모두에 적용한다. 한 대만 바꾸는 것은 앱 설정 화면에서 한다.
- [가정] 바로 적용으로 옮긴 관제탑 관리·클로드 기억 켜기는 헤드와 모델 제공자가 볼 자료를 넓힌다. 카드 대신 답 아래 줄과 되돌리기로 알린다.
- [가정] 개발팀장 지정은 그 직원의 `hejo_devroom` 도구를 켜고 이전 팀장 것을 끈다(`lead_set`의 기존 동작). '도구 켜기'는 카드 항목이지만, 이 켜기는 지정에 딸린 것이고 도구가 개발실 작업에만 쓰이므로 바로 적용으로 둔다. 답 아래 줄에 함께 적고 되돌릴 수 있다.
- [가정] 음성 통화 중 부탁한 위험한 설정도 카드를 눌러야 한다. 말로 한 '응'은 받지 않는다.
- [가정] 기다리는 설정 카드는 '내 답 필요'에만 세고 아이폰 알림은 보내지 않는다. 방금 말한 대화 안에 카드가 있기 때문이다.
- 이 작업에 넣지 않은 것: 헤드가 말한 웹 검색 고장(날씨), 1.2 라이브 연결. 따로 요청받으면 조사한다.
- [미확정] 없음(착수를 막는 항목).

## 11. 사용자 확인
- 확인 방식: 질문 도구 답 "확인 카드 한 번"(2026-12-25), 이어서 "좀더 권한 넓혀봐"로 2판 확장. 계획과 계약 변경은 시작 화면에서 승인받는다.

## 12. 구현 때 정한 것 (갈래 공통 안내)
기준: 계약 1.9.1절 **설정 다루기**, 1.12절 **헤드에게 보낸 글**, 5절 `SettingChange`·`AppSettings`, 6절 **헤드가 바꾸는 설정**·**맥 앱 설정**, 10절 두 표, 11.4절 15번. 4절의 고정 약속과 다르면 계약과 뼈대 코드가 우선한다.

계획의 약속에서 달라진 것
- `Row`는 대상을 `At(profile, project_id, topic_id, item)`으로 받고 `parse`(값 정규화·거절), `items`(항목이 딸린 줄), `note`, `mac_only`, `last`(카드에서 맨 뒤)를 갖는다. `undo`는 (이전, 새) 값으로 판정한다.
- 선택 필드 `SettingChange.mac_only`·`note`, `Topic.app_request`를 더했다. 맥은 `app_request`가 있을 때만 `GET /app-settings`를 읽는다.
- 맥 보고에서 기기 이름을 뺐다. 쓰는 곳이 없고 개인 이름이 들어가기 쉽다. `opened`를 더해 화면이 실제로 열렸는지 안다.
- 서버 추가·목록에서 빼기도 카드를 누른 그 맥에서만 실행한다. 맥은 서버 주소 목록을 보고하지 않으므로 되돌리기가 없다.

줄(`rows_*.py`)을 쓰는 규칙
- 화면이 쓰는 서비스 함수를 부르고 검증을 복사하지 않는다. 서비스의 `ApiError`는 그대로 올린다(`desk`가 문장만 쓴다). 스스로 거절할 때는 `head.types.Refused`.
- 모든 함수는 서버의 이벤트 루프에서 불린다. 막히는 호출은 `asyncio.to_thread`.
- `write`는 `confirmed`가 참일 때만 위험한 확인 표시(예: `confirm: true`)를 서비스에 넘긴다. 줄은 카드를 만들지 않는다. 카드 판정은 `card(이전, 새)`이고, 형식이 글인 `choices`를 가진 줄의 `card(값, None)`은 "이 줄이 카드를 받을 수 있는가"의 답이다.
- 서비스가 확인을 요구하면(`409 confirmation_required`) 그대로 올린다. `desk`가 그 줄을 카드로 바꾸고 문장을 `note`로 싣는다.
- `read`는 쓴 뒤 다시 읽어 비교할 수 있게 `parse`가 돌려준 값과 같은 모양을 돌려준다. 고용·삭제처럼 다시 읽을 값이 없는 줄은 끝난 상태를 읽는다(예: 삭제 뒤 `None`, 새 값도 `None`이 되게 `parse`가 맞춘다).
- `show`는 사용자가 읽을 짧은 한국어다. 내부 id, 경로 이외의 비밀, 토큰을 넣지 않는다.

`desk`의 쓰임 순서: `parse` → `read`(이전) → 같으면 `same` → `card` 판정 → 기록 → `write` → `read`(새 값 확인).

시험
- 플러그인: `cd plugin && .venv/bin/python -m pytest -q tests/<파일>`. 자기 시험과 관련 기존 시험만 돌린다. 전체는 통합 때 돌린다. 공용 도우미는 `tests/head_settings/conftest.py`의 `settings_env`.
- 맥 앱: `bash scripts/test-app.sh --filter <시험 이름>`. 같은 `.build`를 세 갈래가 함께 쓰므로 앞 빌드가 끝나기를 기다린다(저절로 기다린다). 코드를 다 쓴 뒤에 빌드하고 횟수를 줄인다. 다른 갈래 파일에서 난 빌드 오류는 고치지 말고 1~2분 뒤 다시 한다.
- 시험 기대값은 계약에서 정한다. 안전 조건(카드 없이 적용 금지, 헤드만, 한 번만 적용, 옛 요청 무시)의 시험은 코드의 그 조건을 잠시 깨서 실패하는지 보고 되돌린다.
