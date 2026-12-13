# hejo-v1-5 기획 명세: Hermes를 꾸준히 업데이트해도 HEJO가 깨지지 않게 하기

- 작업 ID: hejo-v1-5. 작성일 2026-12-12. 상태: 적용. [독립 검증 완료](verdict-independent.md#2회차-독립-재검증--hejo-v1-5-수정분).
- 기준 Hermes: 공식 정식 릴리스 `v1.0.2`(커밋 `750c82d8c6ea29fe0d431cd71d4baef86692eb64`, 2026-12-11).
- 구조·대안: [design.md](design.md). 인계·작업 분할·수락 시험: [handoff.md](handoff.md).

## 0. 범위의 출처

이 대화에서 사용자 요청은 세 번 이어졌고, 모두 같은 날(2026-12-12)이다.
1. Conduit 받은편지함 코드·용도 확인과 HEJO 적용 가능성 점검. 산출물은 [conduit-inbox.md](conduit-inbox.md)(REQ-HV15-08).
2. "헤르메스를 최신버전으로 업데이트해도 HEJO앱에 영향이 없을지 확인해보자". 대화로 보고했다(호환·비호환 표면 목록).
3. "앞으로도 헤르메스를 꾸준히 업데이트할거라서, 근본적인 해결방법을 찾아서 구현해야할거야". 이어서 질문 도구로 4건을 결정했고(4절), "구현시작하자"로 승인했다.

사용자 기록: 이 대화의 Claude 세션 기록 `776347e9-ab7f-45c6-9f73-7ce7c06f99fb.jsonl`의 사용자 줄이다. 파일은 Paseo 홈의 `claude-home/projects/` 아래에 있고, 개인 경로라 저장소에 적지 않는다.

| 줄 | 시각(UTC) | 내용 |
| --- | --- | --- |
| 3 | 13:35:39 | 첫 요청 |
| 246 | 13:45:38 | "일단 헤르메스를 최신버전으로 업데이트해도 HEJO앱에 영향이 없을지 확인해보자" |
| 629 | 13:54:32 | "앞으로도 헤르메스를 꾸준히 업데이트할거라서, 근본적인 해결방법을 찾아서 구현해야할거야" |
| 818 | 14:08:32 | 질문 도구 4건 답(4절 표) |
| 922 | 14:16:24 | "좋아 구현시작하자". 직전 응답이 hejo-v1-5 계획을 `plan`으로 제출했다 |
| 933 | 14:17:55 | 호스트 시작 지시. 사용자가 91초 뒤 시작 화면에서 단일 위임 개발을 골랐다 |

호스트 작업 기록의 승인 범위 칸에는 첫 요청 문장만 있다. 이 칸은 작업의 최초 목표(인계 JSON `goal`)를 그대로 옮긴 값이며, 사용자가 범위를 좁힌 선택이 아니다. 호스트 지시 자체가 "충돌하면 최신 사용자 지시를 우선"하라고 하므로, 3번이 이 작업의 구현 범위다. 1번은 조사 산출물로 끝났고 구현할 것이 없다.

## 1. 문제

사용자는 Hermes를 꾸준히 업데이트한다. HEJO 플러그인은 Hermes가 호환을 약속하지 않는 내부에 직접 기대고 있어서, 업데이트마다 깨질 수 있다. [확인] 공식 최신판(`main` `0f229601e3`)과 비교한 결과:

- 고객 채널 읽기(`hermes_state.SessionDB`의 `get_compression_lineage`·`get_compression_chain`)가 없어져 **아무 표시 없이 멈춘다**. `hermes_state`는 v0.27.0에서 삭제 예정이다.
- 앱의 루프백 접속(`GET /` HTML의 세션 토큰 읽기)은 단독 대시보드가 토큰을 HTML에 넣지 않아 깨진다(`hermes_cli/web_server_surface.py` `dashboard.html_token=False`).
- 세션·턴은 `tui_gateway.server.dispatch` 직접 호출과 `_sessions` 전역 표 직접 수정으로 돌고, 관리 기능은 `hermes_cli.web_server.app`을 import해 인증을 건너뛰고 REST를 부른다. 셋 다 Hermes의 공개 플러그인 API 밖이다.
- Hermes의 공식 방침([확인] `apps/docs/content/en/developer-guide/plugins/index.md` "Native plugin compatibility contract"): 문서화된 표면만 업데이트 뒤에도 보장하고 폐기에는 두 마이너 릴리스 유예를 둔다. 내부 import 경로·모듈 속성·전역 표 수정은 보장하지 않는다.

## 2. 목표

HEJO는 Hermes의 **문서화된 공개 표면**에만 기대고, 맞지 않는 Hermes를 만나면 **조용히 멈추지 않고 알리며**, Hermes를 올리기 전에 **새 버전으로 실제 시험을 돌려 깨질지 미리 알 수 있다**.

## 3. 범위

- 안: 플러그인의 Hermes 연결부 교체(세션·턴, 관리 기능, 고객 채널 읽기), 호환 확인과 표시, 업데이트 전 호환 검사기, 앱의 루프백 접속 제거, 관련 계약·문서·AGENTS.md 규칙.
- 밖: 호스트 Hermes 업데이트와 jino 수정본 정리(사용자 결정, 별도 작업), team-kit 호환, 확정 시안 변경, 새 기능.

## 4. 사용자 결정 (2026-12-12, 질문 도구 답)

| 결정 | 답 |
| --- | --- |
| jino 처리 | 이번 작업은 HEJO만. jino 정리·호스트 업데이트는 별도 작업 |
| 전환 방식 | 교체. 옛 연결부를 같은 변경에서 삭제하고, 호스트 배포는 Hermes 업데이트 때 함께 |
| 루프백 모드 | 없앤다. 비밀번호 로그인(게이트 모드)만 지원 |
| 실제 시험 | 허용. 임시 `HERMES_HOME`과 내려받은 Hermes 복제본에서만, 가짜 모델 서버로 실행 |

## 5. 요구와 수락 기준

### REQ-HV15-01 공개 표면만 쓴다

- AC-01 (정상): 플러그인의 모든 Hermes import는 선언 파일 `plugin/hejo_app/hermes_surface.json`의 `imports`에 있고, 그 목록의 모든 항목은 기준 Hermes의 `hermes_cli/data/plugin_api.json`이 허용하는 이름이다. Hermes 모듈 속성 쓰기·밑줄 이름 접근이 없다.
- AC-02 (정상): 기준 Hermes의 `hermes plugins validate <플러그인 사본>`이 종료 0이고 비공개 import 경고와 core override 지적이 0건이다.
- AC-03 (정상): Hermes 명령 실행은 `hermes_cli.chat_launch.hermes_command`가 준 argv로만 한다.

### REQ-HV15-02 세션·턴은 공유 게이트웨이의 공식 프로토콜로 돈다

- AC-01 (정상): 플러그인은 `hermes gateway attach --json`으로 받은 주소·티켓으로 `/api/ws`(`hermes-gateway-v1`)에 붙고, `runtime.describe`를 받은 뒤에만 세션을 만든다. 프로필마다 그 프로필의 attach를 쓴다.
- AC-02 (정상, 기존 계약 유지): 지금 계약의 모든 채팅 동작이 그대로 된다. 대상은 주제 시작·글 전달·스트리밍 글·도구 활동·허락·질문(단일·다중 선택)·설정(모델·추론·허용)·중단·끼워 넣기·작업 폴더 이동·대화 압축·첨부(이미지·파일)·턴 토큰 측정이다. 앱이 보는 이벤트·응답 모양은 바뀌지 않는다.
- AC-03 (실패): 게이트웨이가 없거나 attach가 실패하면 그 전달은 기존 실패 경로(`HermesUnavailable`)로 끝나고, 대화 원본(플러그인 DB)은 손상되지 않는다.
- AC-04 (경계): 턴 도중 연결이 끊기면 새 티켓으로 다시 붙어 놓친 프레임을 받아 같은 턴을 끝까지 전달한다. 다시 붙지 못하면 그 턴을 실패로 남긴다(중복 전달 없음).
- AC-05 (경계, 세션 연속성): 같은 Hermes에서 옛 경로로 만든 (주제, 직원) 세션을 새 경로가 `session.resume`으로 이어 쓴다. 이어 쓸 수 없으면 구현을 멈추고 보고한다. 새 세션으로 대체하는 방식은 사용자 결정 사항이다.

### REQ-HV15-03 고객 채널 읽기는 공개 저장 인터페이스로 한다

- AC-01 (정상): 고객 세션 발견·기록 읽기가 `persistence_assembly.open_persistence_reader`(읽기 전용)로 지금과 같은 결과를 낸다. 같은 결과란 뿌리 세션만, 압축 계보 전체, 요약 행 제외, `message_uid` 중복 제거, `display_metadata`·`tool_calls` 보존이다.
- AC-02 (실패): 읽기가 실패하면 그 주기를 건너뛰고(기존 동작), 사유 코드가 `GET /health`의 `hermes`에 보인다(REQ-HV15-05).

### REQ-HV15-04 관리 기능은 공개 표면으로 한다

- AC-01 (정상): 직원 목록·고용(프로필 생성)·모델 목록·직원 설정 읽기·쓰기·툴셋·스킬 켜기·끄기가 지금 계약대로 동작한다. 수단은 Hermes 공개 모듈(`plugin_api.json`)이나 공유 게이트웨이 RPC 중 장부 결정이 `authority`·`keep-host-wide`인 것이다.
- AC-02 (경계): 장부에서 `undecided`인 경로(`toolsets.list`·`tools.configure`·`skills.manage`·`projects.create` 등)만 남는 기능은 `hermes_surface.json`에 선택 항목으로 표시한다. 그 경로가 `-32601`이면 기능이 "이 Hermes에서 지원 안 함" 오류로 끝나고 다른 기능은 영향이 없다.

### REQ-HV15-05 맞지 않는 Hermes를 알린다

- AC-01 (정상): `GET /health`에 `hermes: {status, version, missing}`이 생긴다. `status`는 `ok`·`incompatible`·`unknown`, `missing`은 빠진 필수 표면 이름 목록이다. 계약 변경 절차를 따른다.
- AC-02 (실패): 필수 기능이 `runtime.describe`에 없거나 공개 이름을 import할 수 없으면 `status: incompatible`과 `missing`이 채워지고, 앱 설정 창의 연결 상태에 그 사실과 빠진 항목이 보인다.
- AC-03 (경계): Hermes 버전을 읽지 못하면 `version: null`이고 `status`는 표면 검사 결과로만 정한다.

### REQ-HV15-06 업데이트 전 호환 검사기

- AC-01 (정상): `bash scripts/hermes/check-compat.sh --hermes-ref <정식 태그>`가 후보 Hermes를 임시 폴더에 받아 정적 검사와 실제 시험을 하고, 모두 통과하면 종료 0과 항목별 결과 보고서를 낸다.
  - 정적 검사: 선언 파일 대 후보의 공개 API·OpenRPC 명세·메서드 장부.
  - 실제 시험: 임시 `HERMES_HOME`, 가짜 모델 서버, 후보 게이트웨이·대시보드, HEJO 시나리오, `plugins validate`.
- AC-02 (실패): 하나라도 실패하면 종료 0이 아니고 실패 항목과 이유를 보고서에 적는다. 값(비밀·경로)은 출력하지 않는다.
- AC-03 (안전): 검사기는 실제 `~/.hermes`·실제 키체인·실제 게이트웨이·실제 포트 9119를 건드리지 않는다. 임시 폴더는 끝나면 지운다(`trap`).
- AC-04 (정상): `--static-only`는 Hermes를 실행하지 않고 정적 검사만 한다.
- AC-05 (문서): Hermes 업데이트 절차(검사 → 백업 → 업데이트 → 설치 → 상태 확인 → 되돌리기)가 `scripts/hermes/README.md`에 있다.

### REQ-HV15-07 앱은 비밀번호 로그인(게이트 모드)만 지원한다

- AC-01: 앱과 HejoCore에서 루프백 토큰 경로(HTML 토큰 읽기·`loopbackToken` 판정)가 없어지고, `auth_required: false`인 Hermes에 접속하면 "비밀번호 로그인을 켜야 한다"는 안내 오류가 난다.
- AC-02: 계약 1.1·1.2절과 해당 예시(`hermes/index-token-bootstrap.json`·`hermes/index-frontend-missing-404.json`·`hermes/auth-me-loopback-401.json`)를 계약 변경 절차로 정리한다. `check-examples.py`가 통과한다.

### REQ-HV15-08 Conduit 받은편지함 조사 산출물 (계획 담당, 구현 없음)

- AC-01: [conduit-inbox.md](conduit-inbox.md)에 받은편지함의 출처 저장소·커밋, 코드 경로(Hermes 본체 2개, Conduit 데스크톱 3개), 용도, 이 호스트(jino)와 Hermes `v1.0.2` 기준 HEJO 적용 가능성·전제 조건이 근거와 함께 있다.
- AC-02: 받은편지함 기능 자체는 이번 구현 범위가 아님을 적는다. 필요한 계약·화면·읽음 상태 결정은 별도 작업으로 남긴다.

### REQ-HV15-09 Hermes가 '한 번만'으로 정한 허락은 주제 허용으로 넘기지 않는다 (2026-12-13 사용자 결정 D1)

배경: [verdict.md](verdict.md) V-1. Hermes는 검사 미완료·스마트 거부·수동 전용 명령을 한 번만 승인하게 하고 선택지에서 `session`·`always`를 뺀다. 기존 계약은 이때도 '주제에서 항상 허용'을 기록하고 다음 요청에 사람 없이 자동 응답해 이 규칙을 우회했다.

- AC-01 (정상): Hermes 허락 요청의 선택지에 `session`이 없으면 그 대기 항목의 `choices`는 `["allow_once","deny"]`다. 있으면 지금처럼 세 개다.
- AC-02 (실패): 그런 항목에 `allow_always_topic`이 오면 `400 invalid_request`(`details.field: choice`)이고, 아무것도 기록하지 않는다(Hermes에 보내지 않고 `topic_grants`도 쓰지 않는다).
- AC-03 (경계): 같은 주제에 이미 주제 허용이 기록된 키라도, 새 요청의 선택지에 `session`이 없으면 자동 응답하지 않고 사용자에게 묻는다.
- AC-04 (앱): 앱·펫의 허락 카드는 대기 항목의 `choices`에 있는 버튼만 보인다.
- 계약 변경: 6절 `POST /pending/{id}/respond`·5절 `Pending.choices`. 사용자가 2026-12-13 "고쳐"로 승인했다(D1).

### 사용자 결정 기록 (2026-12-13)

| 결정 | 답 | 처리 |
| --- | --- | --- |
| D1 주제 허용의 한 번만 규칙 우회 | 고친다 | REQ-HV15-09 |
| D2 직원 기본 모델 변경의 `undecided` 경로 의존 | 유지 | `check-compat.sh`가 업데이트마다 확인 |
| D3 툴셋 '연결됨' 근사 | 사용자가 써 보고 판단 | 없음 |
| D4 호스트 jino 대화 데이터 이어 쓰기 | 사용자가 확인 | 호스트 업데이트 작업 |
| D5 푸시 | 써 본 뒤 푸시 | 푸시 대기 |

### NFR-HV15-01 저장소 규칙

- AGENTS.md에 실행 예외를 적는다: Hermes 실행은 임시 `HERMES_HOME`과 내려받은 Hermes 복제본에서, 가짜 모델 서버로만 한다. 실제 `~/.hermes`는 여전히 금지다.
- 계약 1절 기준 버전을 "공식 정식 릴리스 `v1.0.2` 이상, 수정본 의존 없음"으로 바꾸고 1.7절(수정본 전용)을 정리한다.
- 지원 Hermes 버전(`v1.0.2` 이상)과 업데이트 전 검사 명령을 루트 `README.md`(설치 요구 사항)와 `plugin/README.md`에 적는다. `plugin/README.md`의 옛 기준(Hermes v0.21.5 핀·3단계 실측 절)은 새 기준으로 고친다.
- `check-private.sh`·`check-examples.py`가 통과한다.
