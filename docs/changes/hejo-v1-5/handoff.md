# hejo-v1-5 인계서: Hermes 업데이트에 깨지지 않는 연결부와 업데이트 전 검사

- 작업 ID: hejo-v1-5. 작성일 2026-12-12. 상태: 적용. [독립 검증 완료](verdict-independent.md#2회차-독립-재검증--hejo-v1-5-수정분).
- 진행 방식: 현재 계획 대화의 단일 위임 개발(호스트 작업 ID `70ff95e3-afb0-4de9-b601-715e22a5e33a`). 자식 하나(갈래 `HV15`)가 모든 제품 파일을 고친다. 계획 검증은 다른 모델이 맡는다. 호스트 승인 범위 칸에는 첫 요청(Conduit 받은편지함 조사) 문장만 있다. 그 요청의 산출물은 계획 담당이 쓴 [conduit-inbox.md](conduit-inbox.md)(REQ-HV15-08)이고 구현할 것이 없다. 구현 범위는 같은 대화의 최신 사용자 지시다. 근거는 [spec.md](spec.md) 0절, 처분은 [plan-review.md](plan-review.md) R1.
- base_commit: 이 인계서를 담은 `docs:` 커밋(브랜치 `hejo/v1`, 부모 `c6225724be26508a039145e2f9c7a7401b86ffde`). 착수 때 `git rev-parse HEAD`와 `git status --short`를 기록한다.
- 기준 Hermes: 공식 `v1.0.2`(커밋 `750c82d8c6ea29fe0d431cd71d4baef86692eb64`).
- 위험도: **고위험**. 근거는 [design.md](design.md) 8절: 인증·권한, 동시성, 데이터 무결성, 공개 계약 변경.
- 필요한 증거 수준: **3**. 실제 Hermes `v1.0.2`를 임시 `HERMES_HOME`과 가짜 모델 서버로 띄워 HEJO 시나리오를 돌린다. 호스트 실물(4)은 호스트 업데이트 작업의 몫이며 이번 완료 조건이 아니다.
- 변경 성격: 의미 변경. 앱이 보는 채팅 계약은 유지하고(동작 보존), 계약에서는 `/health`의 `hermes` 필드 추가와 루프백 접속 제거만 바뀐다. 비교 방법은 8절 시험이다.

## 1. 공식 문서

- 요구·AC: [spec.md](spec.md). 구조·표면 대응·대안·판정: [design.md](design.md).
- 계약 [docs/api-contract.md](../../api-contract.md): 고칠 곳은 1절(기준 버전, 1.1 표, 1.2 인증, 1.5 세션 프레임, 1.7 수정본 전용), 2절(어댑터가 하는 일), 5·6절 `GET /health`, 13·16절. 예시는 `docs/api-examples/`.
- 구조 [docs/ARCHITECTURE.md](../../ARCHITECTURE.md) 3절(경계 원칙 한 줄), 5절(갱신 때 보존·삭제 주체에 호환 검사 단계).
- Hermes 근거(읽기): 후보 복제본의 다음 문서와 파일.
  - `apps/docs/content/en/developer-guide/plugins/index.md`(호환 계약·`hermes_state` 대체 표)
  - `plugins/public-api.md`
  - `developer-guide/programmatic-integration.md`
  - `apps/shared/src/gateway-contract.openrpc.json`
  - `tests/hermes_cli/serve_handler_ledger.json`
  - design.md 2절 표의 소스 위치

## 2. 요구와 수락 기준

REQ-HV15-01~07, NFR-HV15-01. 원문은 [spec.md](spec.md) 5절. 핵심 실패 동작은 셋이다.

- 맞지 않는 Hermes에서는 세션 경로가 `hermes_incompatible`로 즉시 실패하고, `/health`와 설정 창에 빠진 항목이 보인다.
- 끊긴 연결은 다시 붙어 같은 턴을 끝내거나 실패로 남긴다(중복 전달 없음).
- 고객 채널 읽기 실패는 주기를 건너뛰되 사유가 보인다.

## 3. 반드시 유지할 것

- 앱이 보는 `hejo_app` 경로·응답·이벤트·오류 코드. 바뀌는 것은 `/health`의 `hermes` 추가뿐이다. `contract_version`을 올릴지는 계약 커밋에서 정한다(추가 필드라 `"1"` 유지가 기본).
- 플러그인 DB 스키마와 데이터. 스키마 번호는 바꾸지 않는다.
- `runner.py`의 세 인터페이스와 엔진·서비스의 동작: 주제 시작, 전달, 허락·질문 대기, 끼워 넣기, 압축, 작업 폴더, 고객 채널 가져오기, 상태 단어.
- AGENTS.md의 개인정보 규칙, `~/.hermes` 금지(예외는 NFR-HV15-01 범위만), 확정 시안 불변, Hermes 본체 비수정.
- `(주제, 직원)` 세션 고정 원칙: 저장한 `hermes_session_id`와 `session.resume`. 생성 중복 방지는 이제 `request_id`로 한다.

## 4. 변경 뒤 책임과 흐름

엔진·서비스는 그대로 `HermesRunner`·`HermesAdmin`·`CustomerSessionReader`만 부른다. 그 뒤의 구현은 다음과 같이 나뉜다.

- 세션·턴: 프로필별 공유 게이트웨이 연결(`hermes_gateway.py`, attach·재연결·describe)과 그 위의 runner(`adapter.py`)가 맡는다.
- 관리 기능: 공개 모듈과 승인된 RPC(`hermes_admin.py`)가 맡는다.
- 고객 세션 읽기: 공개 저장 인터페이스(`customer_reader.py`)가 맡는다.
- 표면 원본과 확인: `hermes_surface.json`이 기대는 표면의 원본이다. 호환 확인 결과는 `/health`로 나가고 앱이 표시한다.
- 업데이트 전 검사: `scripts/hermes/check-compat.sh`가 같은 선언 파일로 후보 Hermes를 검사한다.

## 5. 기존 경로 판정

[design.md](design.md) 7절. 공존 없음(교체). 옛 경로 코드·시험·스크립트는 같은 변경에서 지운다.

## 6. 위험·롤백

- 고위험 근거·되돌리기·실패 조건: [design.md](design.md) 8절.
- 이번 작업은 호스트에 배포하지 않는다(설치·재시작 금지). 이 변경 뒤 HEJO는 Hermes `v1.0.2` 이상에서만 동작한다는 사실을 계약 1절과 README에 적는다.
- 멈춤 조건(구현이 추측으로 채우지 않는다):
  - 옛 세션 이어 쓰기 실패(REQ-HV15-02 AC-05)
  - 비싼 모델 확인을 공개 경로로 낼 수 없음
  - 툴셋·스킬을 공개 모듈로 낼 수 없어 `undecided` RPC만 남는데 그것도 `-32601`
  - 검사기가 외부 호출을 막을 수 없음

## 7. 변경 성격

동작 보존 부분(채팅 계약)은 기존 플러그인 시험 전체와 실제 시험 시나리오로 비교한다. 의미 변경 부분(`/health`, 루프백 제거)은 계약 예시와 새 시험으로 확인한다.

## 8. 수락 시험

상태: 명세 확정, 코드 미작성, 실행 전, 독립 검토 전. 기대값은 계약(`docs/api-contract.md`)과 Hermes 공식 문서·OpenRPC에서 정한다. 구현 결과에서 가져오지 않는다.

| 시험 ID | AC | 종류 | 내용과 기대값 |
| --- | --- | --- | --- |
| HV15-01.T1 | 01.AC-01 | 자동(플러그인 시험) | AST로 플러그인의 모든 import를 모아 Hermes 루트 모듈 import가 `hermes_surface.json` `imports` 안에만 있는지, 밑줄 이름 접근·Hermes 모듈 속성 대입이 0건인지 본다 |
| HV15-01.T2 | 01.AC-01·02 | 실제(검사기 정적·실행) | 후보 `v1.0.2`에 대해 `imports` ⊂ `plugin_api.json`. `hermes plugins validate` 종료 0, 비공개 import 경고 0, core override 0 |
| HV15-02.T1 | 02.AC-02 | 자동(가짜 게이트웨이) | `hermes-gateway-v1` 프레임을 OpenRPC 스키마대로 흉내 내는 가짜 게이트웨이로 runner 메서드 전부(생성·이어 쓰기·턴·허락·질문 단일/다중·설정·중단·끼워 넣기·폴더 이동·압축·첨부·토큰)를 시험한다. 보낸 요청이 OpenRPC 파라미터 스키마를 통과해야 한다(가짜가 `additionalProperties`를 검사) |
| HV15-02.T2 | 02.AC-03·04 | 자동(가짜 게이트웨이) | attach 실패 → `HermesUnavailable`, DB 무손상. 턴 중 끊김 → 재연결·`session.events.since`로 같은 턴 완료, `message` 행 중복 없음. 재연결 상한 초과 → 턴 실패 1건 |
| HV15-02.T3 | 02.AC-01·02·05 | 실제(검사기 시나리오) | 후보 `v1.0.2` + 가짜 모델로 design 5절 시나리오 전부 통과. 같은 임시 홈에서 옛 경로(기준 커밋의 어댑터를 `dashboard.sessions: legacy`로)로 만든 세션을 새 경로가 이어 쓴다 |
| HV15-03.T1 | 03.AC-01 | 자동 + 실제 | 공개 저장 API로 만든 가짜 고객 세션(압축 계보 2구간, 요약 행, 같은 `message_uid` 중복, 카드 행)에서 기존 `test_stage10_*`과 같은 결과 |
| HV15-03.T2 | 03.AC-02 | 자동 | 열기 실패 시 주기 건너뜀과 `/health` `hermes.missing`에 사유 |
| HV15-04.T1 | 04.AC-01 | 자동 + 실제 | 직원 목록·고용·모델 목록·설정 읽기/쓰기·툴셋·스킬 켜기/끄기가 기존 계약 예시(`plugin/agent-*`, `plugin/workspace-settings-*` 등)와 같은 응답 |
| HV15-04.T2 | 04.AC-02 | 자동 | 선택 RPC가 `-32601`이면 해당 기능만 "지원 안 함" 오류, 다른 기능 정상 |
| HV15-05.T1 | 05.AC-01~03 | 자동 + 계약 예시 | `/health`에 `hermes{status, version, missing}`. 필수 기능을 뺀 describe → `incompatible`과 `missing`. 버전 모름 → `version: null` |
| HV15-05.T2 | 05.AC-02 | 자동(앱) | 설정 창 연결 상태가 `incompatible`과 빠진 항목을 보인다 |
| HV15-06.T1 | 06.AC-01·04 | 실제 | `check-compat.sh --hermes-ref v1.0.2` 종료 0과 보고서. `--static-only`는 Hermes 프로세스를 띄우지 않는다(프로세스 목록 대조) |
| HV15-06.T2 | 06.AC-02 | 자동(검사기 자체 시험) | 선언 파일에 없는 메서드·비공개 import를 넣은 사본으로 실행하면 종료 1과 실패 항목 |
| HV15-06.T3 | 06.AC-03 | 자동(검사기 자체 시험) | 실행 전후 실제 `~/.hermes`·키체인 접근 0(기존 `home_guard` 방식), 임시 폴더 잔여 0, 포트 9119 미사용 |
| HV15-07.T1 | 07.AC-01·02 | 자동(앱·계약) | HejoCore에 루프백 토큰 경로 없음. `auth_required: false`이면 안내 오류. `check-examples.py` 종료 0 |
| NFR.T1 | NFR-HV15-01 | 자동 | `check-private.sh` 종료 0, `--self-test` 종료 0, `check-examples.py` 종료 0 |

독립 검토: 고위험이라 G3에 수락 시험 독립 검토가 필요하다. 호스트의 계획 검증으로 받거나, 받지 않으면 최종 검증을 구현에 참여하지 않은 다른 모델이 할 때까지 판정 상한은 "부분 완료"다.

## 9. 작업 범위와 갈래

진행 방식이 단일 위임이라 갈래는 **하나(`HV15`)**이고 공유 파일은 없다. 자식 하나가 아래 순서로 한 작업 폴더에서 구현·시험·커밋한다.

병렬 갈래: **없음(단일 위임 선택, 그리고 따로 시험 불가)**. 연결 계층(GW)이 세션 runner·관리 기능·검사기의 공통 기반이다. 계약 커밋과 `hermes_surface.json`·`runtime.py`·`service.py`(`/health`)를 모든 부분이 함께 바꾼다. 실제 시험(HV15-02.T3·06.T1)은 전부 합친 뒤에만 돈다.

| 순서 | 내용 | 주요 파일 | 완료 조건 |
| --- | --- | --- | --- |
| T0a | 기준 기록(`git rev-parse HEAD`, `git status --short`). 계약 변경만 담은 **`contract:` 커밋**. 고치는 것은 `/health` `hermes` 필드, 루프백 제거, 기준 버전 `v1.0.2`, 1.5절 프레임, 1.7절 정리, 2·13·16절. 이 커밋에는 `docs/api-contract.md`와 `docs/api-examples/`만 들어간다(AGENTS.md 계약 변경 절차 3단계). 기존 `check-examples.py`로 검사한다 | `docs/api-contract.md`, `docs/api-examples/` | 이 커밋에서 `check-private.sh`·`--self-test`·`check-examples.py`(기존 검사기) 종료 0 |
| T0b | 계약 밖 기반을 **별도 커밋**(`docs:` 또는 `chore:`)으로 둔다. AGENTS.md 실행 예외(임시 `HERMES_HOME`·내려받은 Hermes 복제본·가짜 모델 서버), ARCHITECTURE 경계 원칙, `hermes_surface.json` 초안 | `AGENTS.md`, `docs/ARCHITECTURE.md`, `plugin/hejo_app/hermes_surface.json` | `check-private.sh` 종료 0 |
| T0c | 검사기 보강을 **별도 커밋**(`chore(checks):`)으로 둔다. `/health` 성공 예시의 `hermes{status, version, missing}` 모양 검사를 더하고, 없어진 루프백 예시에 대한 전제를 지운다 | `scripts/check-examples.py` | `check-examples.py` 종료 0 |
| T1 | 공유 게이트웨이 연결 계층과 가짜 게이트웨이 | `plugin/hejo_app/hermes_gateway.py`, `plugin/tests/fake_gateway.py`, `plugin/tests/test_hermes_gateway.py` | 연결·재연결·describe 대조 시험 통과 |
| T2 | `HermesRunner`를 새 프로토콜로 구현, 프레임 번역 재작성, 옛 어댑터 코드 삭제 | `plugin/hejo_app/adapter.py`, `plugin/hejo_app/gateway_frames.py`, design 2절 표의 세션 관련 시험들 | HV15-02.T1·T2 |
| T3 | `HermesAdmin`을 공개 모듈·승인 RPC로 구현 | `plugin/hejo_app/hermes_admin.py`, `plugin/tests/test_hermes_admin.py`, 옛 ASGI 시험 정리 | HV15-04.T1(자동)·T2 |
| T4 | `CustomerSessionReader`를 공개 저장 인터페이스로 구현 | `plugin/hejo_app/customer_reader.py`, `test_stage10_*` | HV15-03.T1(자동)·T2 |
| T5 | 통합: `runtime.py` 연결, `/health` `hermes`, 경계 시험(HV15-01.T1), 플러그인 시험 전체 | `plugin/hejo_app/runtime.py`, `service.py`, `api.py`, `runner.py`, `plugin/tests/` | 플러그인 시험 전체 통과 |
| T6 | 앱: 루프백 제거, 비게이트 안내, `/health` `hermes` 해석·설정 창 표시 | `apps/macos/` | HV15-05.T2, HV15-07.T1, 앱 시험 전체 |
| T7 | 업데이트 전 검사기·가짜 모델 서버·자체 시험·업데이트 절차 문서, 옛 경로 전제 스크립트 정리. `check-compat.sh --hermes-ref v1.0.2` 실제 실행 | `scripts/hermes/` | HV15-06.T1~T3, HV15-01.T2, HV15-02.T3, HV15-03·04 실제 항목 |
| T7b | 지원 버전 문서: 루트 `README.md`에 짧은 '요구 사항' 절(Hermes 공식 `v1.0.2` 이상, 업데이트 전 `scripts/hermes/check-compat.sh`). `plugin/README.md`의 옛 기준(Hermes v0.21.5 핀·3단계 실측 절)을 새 기준으로 고친다 | `README.md`, `plugin/README.md` | `check-private.sh` 종료 0 |
| T8 | 구현 보고 | `docs/changes/hejo-v1-5/impl-report.md` | 20-implementation 8절 형식, 시험 명령·종료 코드·로그 경로, 커밋 목록(계약 커밋이 계약·예시만 담았음을 `git show --stat`으로 적는다) |

갈래 `HV15`의 소유 파일(이 밖은 고치지 않는다): `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `docs/api-examples/`, `docs/changes/hejo-v1-5/impl-report.md`, `scripts/check-examples.py`, `scripts/hermes/`, `plugin/`, `apps/macos/`. `spec.md`·`design.md`·`handoff.md`·`conduit-inbox.md`·`plan-review.md`는 계획 담당 소유라 고치지 않는다.

금지: 호스트 설치·재시작·`~/.hermes` 접근(검사기 예외 범위 밖), Hermes 본체 수정, 확정 시안 수정, jino·team-kit 변경, git push.

## 10. 가정·미확정

- [가정] attach 티켓 주체가 세션 소유자이며, 옛 경로로 만든 세션을 이어 쓸 수 있다. HV15-02.T3에서 확인하고, 실패하면 멈춘다(착수 차단 아님, 해당 AC만 보류).
- [가정] 툴셋·스킬·비싼 모델 확인을 공개 모듈로 같은 계약대로 낼 수 있다. 못 내면 6절 멈춤 조건이다.
- [가정] 후보 Hermes의 외부 호출을 임시 실행에서 끌 수 있다.
- [미확정] 호스트 Hermes 업데이트·jino 정리·team-kit 호환은 별도 작업이다. 이번 결과를 호스트에 배포하는 시점은 그 작업이 정한다.

## 11. 사용자 확인

2026-12-12 질문 도구로 4건 결정(spec.md 4절). 그 가운데 루프백 제거는 계약 변경이며 사용자가 직접 골랐다. `/health` `hermes` 필드는 '안 맞으면 알리기' 해법으로 설명한 계획에 담겨 있었고, 사용자가 "구현시작하자"로 승인한 뒤 호스트 시작 화면에서 단일 위임으로 시작했다. 이것이 AGENTS.md 계약 변경 절차 2단계(사용자 승인)의 근거다.

## 인계 전 점검

- base_commit 호환: 계획 작성 시점 HEAD `c622572`와 작업 트리가 깨끗함을 확인했다. 착수 때 다시 확인한다.
- G1: 요구·범위·결정을 기록했다. G2: Hermes 근거 경로와 기존 경로 판정이 있다. G3: 시험 명세가 있고 독립 검토는 대기 중이다. G4: 위험·롤백·멈춤 조건이 있다.
