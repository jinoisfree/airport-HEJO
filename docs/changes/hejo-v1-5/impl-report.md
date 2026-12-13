## 구현 인계: hejo-v1-5 / Hermes 업데이트에 깨지지 않는 연결부와 업데이트 전 검사

**상태: 독립 검증 완료 · 적용.** [2회차 독립 판정](verdict-independent.md#2회차-독립-재검증--hejo-v1-5-수정분)에서 `eaad57b` 수정분과 직접 영향 경로를 수락했다. 아래의 초기 판단은 구현 당시 기록이다.

1. **받은 설계:** [handoff.md](handoff.md)(9절 T0a~T8), [spec.md](spec.md), [design.md](design.md). base_commit `d404f04cc9c6cd5a1c936647248d861e4eafba53`(착수 때 `git rev-parse HEAD` 같음, `git status --short` 비어 있음). 위험도 **고위험**, 필요한 증거 수준 **3**. 운영 모드: 단일 위임(갈래 `HV15` 하나), 작업 폴더 `hejo/hermes-compat` worktree.

2. **구현자 판단 상태:** 구현 완료. 다만 사용자가 정할 일 3건을 "사용자 결정 대기"(아래 14항)에 올렸다. 멈춤 조건(handoff 6절) 셋은 걸리지 않았다.
   - 옛 세션 이어 쓰기: 실제 실행에서 통과했다.
   - 외부 호출: 실제 실행에서 0건이었다.
   - 비싼 모델 확인: 문서화된 게이트웨이 메서드로 냈다. 그 메서드의 장부 결정이 `undecided`라 그 판단을 결정 대기 1번에 올렸다.

3. **변경 후 구조:**
   - 엔진·서비스는 그대로 `HermesRunner`·`HermesAdmin`·`CustomerSessionReader`만 부른다.
   - 그 뒤의 구현은 셋으로 나뉜다.
     - 프로필별 공유 게이트웨이 연결: `hermes_gateway.py`. 흐름은 attach 티켓 → `/api/ws` `hermes-gateway-v1` → describe 확인 → 재연결이다.
     - 공개 모듈과 RPC: `adapter.py`·`hermes_admin.py`.
     - 공개 저장 인터페이스: `customer_reader.py`.
   - 기대는 표면의 원본은 `hermes_surface.json`이다. 이 파일을 경계 시험·실행 중 호환 확인(`/health`의 `hermes`)·업데이트 전 검사기(`scripts/hermes/check-compat.sh`)가 함께 읽는다.

4. **더한 것 / 뺀 것:**
   - **계약(T0a `24d1e7a`, 정정 `34a015b`):** 1·2·6·13·14·15·16절.
     - `hermes/` 예시: 17개를 지우고 `ws-*` 23개를 더했다.
     - `plugin/` 예시: `health-hermes-incompatible.json`을 더했다.
     - 모든 예시의 인증 헤더를 세션 쿠키로 바꿨다.
   - **기반(T0b `c7c646f`):** AGENTS.md 실행 예외와 공개 표면 규칙, ARCHITECTURE 3절 경계 원칙·5절 업데이트 단계, `plugin/hejo_app/hermes_surface.json`.
   - **검사기(T0c `4a86a50`):** `scripts/check-examples.py`. `/health`의 `hermes` 모양을 검사하고, 루프백 토큰 헤더를 막는다.
   - **플러그인(T1~T5 `230b348`, 실제 실행 결함 수정 `fbd23f8`):**
     - 새 파일: `hermes_gateway.py`·`hermes_admin.py`·`customer_reader.py`.
     - 다시 쓴 파일: `adapter.py`(`GatewayRunner`)·`gateway_frames.py`.
     - 고친 파일: `runtime.py`(조립·호환 확인)·`service.py`(`/health`의 `hermes`, 툴셋 선택 표면)·`runner.py`(`HermesUnsupported`)·`api.py`(경로 변수 `agent_profile`)·`pyproject.toml`/`uv.lock`(starlette 1.9.0, websockets 15.0.1).
     - 시험: `fake_gateway.py`·`test_hermes_gateway.py`·`test_hermes_admin.py`·`test_customer_reader.py`·`test_hermes_boundary.py`를 새로 만들었다. 기존 시험은 새 프레임·예시에 맞췄다.
   - **앱(T6 `b3df3b8`):**
     - HejoCore: 루프백 경로를 지웠다. `passwordLoginRequired`를 더했다. `PluginHealth.hermes`를 더했다. 키체인에 남은 옛 토큰 항목은 무시한다.
     - HejoApp: 위쪽 막대 문구와 설정 연결 탭의 'Hermes 호환' 줄.
     - 시험 대역을 게이트 모드로 바꿨다.
   - **검사기·스크립트(T7 `d1cee68`):** `check-compat.sh`·`check_compat.py`·`fake_model_server.py`·`compat_seed.py`·`compat_continuity.py`·`test-check-compat.sh`, `scripts/hermes/README.md`(검사·업데이트 절차).
   - **문서(T7b `011bc4d`):** 루트 README에 요구 사항 절을 더했다. `plugin/README.md`의 옛 v0.21.5 기준을 새 기준으로 바꿨다.
   - **지운 옛 경로:**
     - `adapter.py` 안: `tui_gateway.server.dispatch`·`_Sink`·`_ensure_tool_progress`·`asgi_call`·`_rest`·`HermesCustomerSessions`(`hermes_state`).
     - `gateway_frames.config_set_calls`.
     - 앱: `HermesClient.fetchSessionToken`·`AuthMode.loopbackToken`·`HermesCredential.sessionToken`·`HejoError.frontendNotBuilt`/`sessionTokenNotFound`.
     - 시험: `test_adapter_boundary`·`test_adapter_inprocess_rest`·`test_tool_progress_mode`·`test_stage10_reader_adapter`·`test_stage10_real_library`·`usage_gateway`. 옛 어댑터 시험 함수는 새 시험으로 옮겼다.
     - 스크립트: `measure.py`·`measure-steer.sh`·`measure_steer.py`·`e2e-settings.sh`·`e2e_settings.py`·`e2e-customer.sh`·`e2e_customer.py`·`hejo_rest.py`·`test-real-mode-guards.sh`, 그리고 `fake_hermes_server.py`의 루프백 시나리오.

5. **설계와 달라진 점(모두 같은 승인 범위 안의 판단이다. 계약 서술은 정정 커밋 `34a015b`로 맞췄다):**
   1. **경로 변수 이름(실제 실행으로 발견).** Hermes 플러그인 라우트의 범위 의존성(`hermes_cli/web_server_dashboard.py` `_plugin_route_secret_scope(profile=…)`)은 `profile`이라는 이름의 경로 변수도 읽는다.
      - 증상: 직원 이름이 프로필 범위가 되어 404가 났다(우리 쪽에서는 500).
      - 처리: 구현의 경로 변수를 `{agent_profile}`로 바꿨다. URL 모양과 계약 경로 표는 그대로다.
      - 증거: `dev6/errors.log`의 `Plugin not found` 추적.
   2. **허락의 `tool_name`·`pattern_key`.**
      - 공유 게이트웨이 `approval.request`에는 두 값이 없다(실행 확인).
      - `tool_name`은 바로 앞 `tool.start` 이름으로 채운다. 실행에서 순서를 확인했다.
      - `pattern_key`는 `description`으로 채운다. 옛 Hermes와 같은 값이고, 주제 허용(`topic_grants`) 동작을 보존한다.
   3. **질문 문항 id는 `q1`이다.** 한 `clarify.request`는 한 문항이다. 앱이 보는 `qid`를 예시와 같게 두었다.
   4. **`client.capabilities`는 선택 표면이다.** 장부 결정이 `undecided`(`tests/hermes_cli/serve_handler_ledger.json:431`)이고, 공유 게이트웨이의 질문·허락은 이벤트로 온다.
   5. **직원 역할(`role`)은 Hermes 프로필 설명(`description`)이다.** v1.0.2의 `profiles.list` 행에는 `role`이 없다. 고용한 직원은 플러그인 DB 역할이 앞선다.
   6. **툴셋·직원 기본 모델·프로젝트 등록은 선택 표면이다.** 수단은 `profiles.describe`·`profiles.configure`·`projects.for_cwd`·`projects.create`(장부 `undecided`, REQ-HV15-04 AC-02)다.
      - 툴셋 '연결 여부'(`configured`)는 공개 `tools.registry`의 `available`로 근사한다.
      - 이것에 대한 결정은 14항 1·2번에 올렸다.
   7. **AC-05의 옛 세션은 이렇게 만들었다.** 기준 커밋의 어댑터를 `dashboard.sessions: legacy`로 돌리는 대신, 옛 HEJO가 쓰던 같은 처리기(`tui_gateway.server.dispatch`)의 단독 stdio 게이트웨이(`python -m tui_gateway.entry`)를 썼다. 공유 게이트웨이가 뜨기 전에 만들었다. 차이와 남은 위험은 14항 3번에 적었다.
   8. **검사기의 설치 방법.** 후보는 문서화된 소스 설치(`source ./activate`)로 준비한다. `pm.build_env`만으로는 공개 `hermes_command`가 돌려주는 설치본 실행 파일이 없어 attach가 실패했다(`dev5/attach.err`의 "no dependency environment is committed").

6. **6절 형태를 쓴 곳 / 남긴 임시 코드:**
   - `hermes_gateway.py`는 다른 프로토콜(WebSocket JSON-RPC)과의 실제 경계를 맡는 연결 계층이다. 옛 경로는 같은 변경에서 지웠고, 공존 경로는 없다.
   - `hermes_admin._in_profile_home`은 공개 모듈을 프로필 범위로 부르기 위한 별도 스레드다(요청 스레드의 범위를 건드리지 않는다).
   - 재연결의 재시도 상한·대기는 `GATEWAY_RECONNECT_ATTEMPTS=3`·`RECONNECT_BACKOFF_SECONDS=(0.5,1,2)`다. 대상은 실제 외부 고장(소켓 끊김)뿐이고, 중복 전달은 `seq` 중복 제거와 `submission_id`로 막는다.
   - `check-compat.sh`는 설치본 실행 파일을 만드는 시험 환경 준비 단계에서만 Hermes를 실행한다(`activate`). 플러그인 코드는 비공개 이름을 쓰지 않는다(경계 시험, `plugins validate` 경고 0).
   - 임시 코드는 없다.

7. **변경 성격:** 의미 변경.
   - 채팅 계약(경로·응답·이벤트·오류 코드)은 보존했다. 증거는 플러그인 시험 726개 통과, 계약 예시 재생, 실제 시나리오 통과다.
   - 의미가 바뀐 것은 셋이다: `/health`에 `hermes` 추가, 루프백 접속 제거, Hermes 기준 버전.

8. **시험(구현자가 더한 것과 보호 계약):**
   - `test_hermes_gateway.py`(25개): 연결·describe 대조, 필수 기능·출처 누락 시 `hermes_incompatible`, 필수·선택 메서드 `-32601`, 생성·턴·허락·질문(단일·다중)·설정·중단·끼워 넣기(첨부 포함)·폴더·압축·첨부·모델 목록·토큰 규칙 1~5, 고객 뿌리 id 이어 쓰기, 재연결(같은 턴 완료·중복 없음), 재연결 상한(실패 1건). 가짜 게이트웨이가 OpenRPC 닫힌 키로 보낸 요청을 검사한다(`violations == []`).
   - `test_hermes_admin.py`(10개): 공개 모듈 대역으로 직원 설정 읽기·정규화, `model` 키 거절, 스킬 `skills.disabled`, RPC 고용·이미 있음, 툴셋, 비싼 모델 확인, 프로젝트 1회 등록, 선택 표면 `-32601`이면 그 기능만 실패, 서비스 화면에서 툴셋 `[]`·PUT 502.
   - `test_customer_reader.py`(9개): 뿌리만, 압축 계보 전체, 요약 행 제외, uid 중복 제거, 카드 보존, 저장소 없음은 빈 결과, 실패 사유가 `/health` `missing`에 보이고 성공하면 빠짐.
   - `test_hermes_boundary.py`(4개): 모든 Hermes import ⊂ 선언 파일, 밑줄 이름·속성 대입 0, 함수 안 지연 import, 선언 파일 모양.
   - `test_contract_examples.py`: 경로 변수 이름 `profile` 금지(재발 방지).
   - 앱: 게이트 꺼짐 안내, 옛 토큰 항목 무시, health 호환 해석(ok·incompatible), 연결 탭 글(HV15-05.T2).
   - `test-check-compat.sh`: 검사기 자체 시험(HV15-06.T2·T3·T4).
   - **mutation check:**
     - 재연결 `seq` 중복 제거를 끄면 재연결 시험이 실패한다(`['하나 ', '둘 ', '둘 ', '셋']`). 원복했다.
     - 비공개 import를 넣으면 경계 시험이 실패한다. 원복했다.
     - `/health` `hermes.status`를 잘못된 값으로 바꾸면 `check-examples.py`가 종료 1이다. 원복했다.
   - **지운 시험과 이유:**
     - 옛 어댑터를 가짜 `tui_gateway`로 시험하던 함수들: 같은 계약을 새 가짜 게이트웨이 시험으로 옮겼다.
     - 기준 커밋 어댑터와의 호출 순서 비교·3단계 되돌리기 시험: 새 프로토콜에서는 같은 순서가 계약이 아니다. 되돌리기는 이 작업 커밋을 되돌리는 것이다(design 8절).
     - `test_stage10_real_library`: `hermes_state`와 team-kit 전제다. 실제 저장소 읽기는 검사기 시나리오가 맡는다.

9. **실행한 검증(로그는 저장소 밖 `hejo-logs/hejo-v1-5/`):**

   | 명령 | 종료 코드 | 로그 |
   | --- | --- | --- |
   | `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2 --report … --log-dir …` (공식 v1.0.2 새 복제, 코드 HEAD `011bc4d`) | 0 (PASS 112, FAIL 0) | `check-compat-v1.0.2.txt`, `check-compat-v1.0.2-logs/`, `check-compat-v1.0.2.rc` |
   | `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 0 (726 passed, 2 skipped: 기존 `HEJO_HERMES_AGENT_DIR` 조건 시험) | `plugin-pytest.log` |
   | `swift test` (apps/macos/HejoCore) | 0 (205 tests) | `swift-hejocore.log` |
   | `swift test` (apps/macos/HejoApp) | 0 (945 tests) | `swift-hejoapp.log` |
   | `python3 -I scripts/check-examples.py` | 0 (214 examples) | `check-examples.log` |
   | `bash scripts/check-private.sh` | 0 | `check-private.log` |
   | `bash scripts/check-private.sh --self-test` | 0 | `check-private-selftest.log` |
   | `bash scripts/hermes/test-check-compat.sh` | 0 | `test-check-compat.log` |
   | `bash scripts/hermes/gate-read.sh --self-test` | 0 | `gate-read-selftest.log` |

   - **도달한 증거 수준: 3.** 근거는 공식 v1.0.2(커밋 `750c82d8c6ea`)를 임시 `HOME`·`HERMES_HOME`, 가짜 모델 서버, 비밀번호 로그인 게이트웨이(`gateway run --listen 127.0.0.1:<임의 포트>`)로 띄운 실제 실행이다.
   - 검사기 실행 직후 그 실행의 프로세스 잔여는 0이다(`check-compat-v1.0.2.leftover-procs`).
   - `leftover-dirs`의 8은 그 전 개발 실행(00:56~01:38, 정리 결함 수정 전)이 남긴 폴더다. 확인 뒤 지웠고, 최종 실행의 임시 폴더는 남지 않았다(아래 10항 정리 결함).
   - 정적 분석: 프로젝트에 지정된 정적 분석 도구 설정이 없다. 대신 `plugins validate`(비공개 import 경고 0, core override 0)와 경계 시험을 돌렸다.
   - 하위 에이전트: 구현은 모두 직접 했다. 읽기 전용 조사(Explore 하위 에이전트 3개: 게이트웨이 와이어, 관리·저장 표면, 임시 실행 방법)만 나눴고, 결론은 실제 실행·소스로 다시 확인했다.

   **AC별 판정과 도달 수준(구현자 판단. 최종 판정은 검증 역할):**

   | AC | 판정 | 수준 | 근거 |
   | --- | --- | --- | --- |
   | 01.AC-01 | 통과 | 3 | 정적 검사(후보 `plugin_api.json` 대조) PASS, `plugins validate` 비공개 import 경고 0, 경계 시험 |
   | 01.AC-02 | 통과 | 3 | `plugins validate` 종료 0, 경고 0, core override 0 |
   | 01.AC-03 | 통과 | 3 | 공개 `hermes_command` argv의 attach PASS |
   | 02.AC-01 | 통과 | 3 | attach → describe 확인 뒤 생성, 고용한 직원 프로필의 자기 attach로 세션·턴 |
   | 02.AC-02 | 통과(일부 2) | 3/2 | 실제: 시작·스트리밍·도구 활동·허락·질문(단일)·설정(모델·추론·허용)·중단·끼워 넣기·폴더 이동·압축·첨부. 다중 선택 질문과 턴 토큰 값은 수준 2(가짜 게이트웨이) |
   | 02.AC-03 | 통과 | 2 | attach 실패 → `HermesUnavailable`(가짜). 엔진의 실패 경로·DB 무손상은 기존 시험 |
   | 02.AC-04 | 통과 | 2 | 실제 WebSocket 가짜 게이트웨이에서 끊김 → 재연결·`session.events.since`·같은 턴 완료·중복 없음, 상한 초과 실패 1건. 실제 Hermes에서 연결을 끊는 실행은 안 함 |
   | 02.AC-05 | 통과(조건 있음) | 3 | 옛 처리기로 만든 세션을 새 경로가 이어 씀(두 턴이 같은 세션). 조건은 5항 7번과 14항 3번 |
   | 03.AC-01 | 통과 | 3 | 공개 저장 API로 만든 씨앗(압축 계보 2구간·요약 행·중복 uid·카드)에서 발견·카드 1·글 1·이어 쓰기 |
   | 03.AC-02 | 통과 | 2 | 사유 코드가 `/health` `missing`에 보이고 성공하면 빠짐 |
   | 04.AC-01 | 통과(일부 2) | 3/2 | 실제: 고용·목록·모델 목록·설정 읽기/쓰기·툴셋·스킬·기본 모델 변경. 비싼 모델 확인의 409 왕복은 수준 2(가짜 모델은 비싸지 않음) |
   | 04.AC-02 | 통과 | 2 | 선택 메서드 `-32601` → 그 기능만 502, 다른 기능 정상 |
   | 05.AC-01 | 통과 | 3 | 실제 `/health` `hermes.status == ok`, `version` 문자열. 계약 예시 |
   | 05.AC-02 | 통과 | 2 | 필수 기능 누락 → `incompatible`과 `missing`(가짜). 앱 연결 탭이 빠진 항목을 보임(앱 시험) |
   | 05.AC-03 | 통과 | 2 | 버전 모름 → `null`, 상태는 표면 결과로만 |
   | 06.AC-01 | 통과 | 3 | `check-compat.sh --hermes-ref v1.0.2` 종료 0과 항목별 보고서 |
   | 06.AC-02 | 통과 | 2 | 자체 시험: 어긋난 사본 → 종료 1과 실패 항목, 경로 없음 |
   | 06.AC-03 | 통과(일부 설계 보장) | 2/3 | 정적 검사기 감사 훅으로 `~/.hermes` 접근 0, 임시 폴더 잔여 0, 9119 불변, 실행 뒤 프로세스 잔여 0. Hermes 프로세스의 `~/.hermes` 미접근은 `env -i`·임시 `HOME`·`HERMES_HOME`이라는 구성에 의한 보장이다(감사 훅으로 관측하지는 못함). 키체인은 `auth.adopt_external_logins: false`로 막는다 |
   | 06.AC-04 | 통과 | 2 | `--static-only`가 Hermes 프로세스를 띄우지 않음(프로세스 목록 대조) |
   | 06.AC-05 | 통과 | 1 | `scripts/hermes/README.md` 업데이트 절차 |
   | 07.AC-01 | 통과 | 2 | HejoCore에 루프백 경로 없음, `auth_required: false` → `passwordLoginRequired`(앱·코어 시험) |
   | 07.AC-02 | 통과 | 1 | 계약 1.1·1.2절과 예시 정리, `check-examples.py` 종료 0 |
   | NFR-HV15-01 | 통과 | 1 | AGENTS.md 예외, 계약 1절, README·plugin/README, 두 검사기 종료 0 |
   | REQ-HV15-08 | 해당 없음 | | 계획 담당 산출물 |

10. **미검증 범위와 남은 위험:**
    - **실제 호스트 미검증.** 실제 호스트(jino 수정본 v0.21.5 → v1.0.2)에는 배포하지 않았다(수준 4 아님). 옛 v0.21.5 `state.db`에 쌓인 세션을 v1.0.2가 이어 쓰는지는 호스트 업데이트 작업이 확인해야 한다.
    - **옛 허용 기록이 안 맞을 수 있다.** 업데이트 뒤 주제 허용(`topic_grants`)의 옛 패턴 키(옛 Hermes가 보낸 값)와 새 키(`description`)가 다르면, 같은 명령을 한 번 더 물을 수 있다. 데이터 손상은 아니다.
    - **직원 프로필 세션의 전제.** 그 프로필을 서비스하는 게이트웨이(기본 멀티플렉서)가 있어야 한다. 플러그인은 게이트웨이를 시작하지 않는다(`--start` 안 씀). 게이트웨이가 없으면 전달은 `hermes_unavailable`이다.
    - **연결 비용.** 프로필별 첫 연결은 attach 하위 프로세스(실측 약 3~4초)를 거친다. 그 뒤에는 연결을 다시 쓴다.
    - **수준 2에 머문 항목.** 실제 Hermes 연결 끊김 중 턴 회복, 비싼 모델 409 왕복, 다중 선택 질문.
    - **정리 결함(고쳤다, `check-compat.sh`).** 개발 실행 중 게이트웨이를 띄우던 서브셸의 PID만 기록해 `trap`이 게이트웨이를 끝내지 못했다. 임시 폴더가 지워진 뒤에도 게이트웨이 프로세스가 남았다(이 실행들이 만든 프로세스뿐이다). `env`·`nohup`으로 PID를 직접 잡고, 그 실행의 임시 경로를 가진 프로세스만 끝내는 안전망을 더했다. 남은 프로세스는 손으로 끝냈다. 최종 실행 뒤 잔여는 0이다.
    - **설치 단계의 네트워크.** 검사기 설치 단계(의존성·`cua-driver` 등 도구 내려받기)는 네트워크를 쓴다. Hermes 실행 중 외부 연결은 0건이다(lsof 2초 간격 표본이라 그 사이의 짧은 연결은 놓칠 수 있다. 프록시는 닫힌 포트로 막았다).

11. **범위 밖에서 발견한 기술 부채:**
    - (검증 후속 15항에서 해소) `health.sh`·`lib.sh`·`service.sh`·`gate.sh`의 루프백 전제는 게이트 전용으로 고쳤다. 남은 것은 `install.sh`·`e2e-gate.sh`가 단독 대시보드(`hermes dashboard`)를 전제한다는 점이고, 호스트 업데이트 작업이 정리한다.
    - `customer-channel.sh status`는 Hermes `state.db`를 SQLite로 직접 읽는다. 공개 저장 인터페이스로 옮길 후보다.
    - HejoCore의 `HermesClient.profiles()`(`GET /api/profiles`)는 이제 앱이 부르지 않는다. 계약 1.1절 표에는 남겼다.

12. **검증 역할이 특히 봐 줬으면 하는 곳:**
    - `hermes_gateway.py`의 재연결·`seq` 중복 제거, `recover`의 구독 순서(따라잡기 프레임과 놓친 이벤트의 순서).
    - 서버 요청 거절(`-32601`).
    - `adapter.py`의 허락·질문 실행 세대 조회(`_prompt`, 재시작 뒤 스냅숏 `prompts`).
    - `hermes_admin.py`의 프로필 범위 스레드(`set_hermes_home_override`).
    - 경로 변수 이름 변경(`api.py`)과 계약 1.3절의 서술.
    - 14항의 판단 3건.

13. **검토 대상 코드 상태:** 브랜치 `hejo/hermes-compat`, worktree `hejo-worktrees/hermes-compat`(이 저장소의 형제 폴더). 커밋 목록은 아래 표다. 이 보고서 커밋은 그 뒤에 이어진다.

    | 커밋 | 내용 |
    | --- | --- |
    | `24d1e7a` | contract: Hermes v1.0.2 공개 표면, `/health` `hermes` 필드, 루프백 접속 제거 |
    | `c7c646f` | docs: Hermes 실행 예외, 경계 원칙, 공개 표면 선언 파일 초안 |
    | `4a86a50` | chore(checks): `/health` `hermes` 모양 검사, 루프백 토큰 헤더 금지 |
    | `230b348` | feat(plugin): 공유 게이트웨이·공개 모듈·공개 저장 인터페이스로 연결부 교체 |
    | `fbd23f8` | fix(plugin): 실제 v1.0.2 실행에서 드러난 결함(경로 변수 이름, `client.capabilities` 선택) |
    | `b3df3b8` | feat(app): 루프백 접속 제거, 비밀번호 로그인만, 연결 탭에 Hermes 호환 표시 |
    | `d1cee68` | feat(scripts): 업데이트 전 호환 검사기와 옛 경로 도구 정리 |
    | `011bc4d` | docs: 지원 Hermes 버전과 업데이트 전 검사 안내 |
    | `34a015b` | contract: 실제 v1.0.2 실행으로 확인한 어댑터 대응 정정 |

    계약 커밋이 계약과 예시만 담았다는 증거는 `git show --stat 24d1e7a`의 마지막 줄 `211 files changed, 1323 insertions(+), 788 deletions(-)`이다.
    - 변경 파일은 `docs/api-contract.md` 1개와 `docs/api-examples/hermes/`·`docs/api-examples/plugin/` 아래 210개뿐이다.
    - `git show --name-only --format= 24d1e7a`는 211줄이다. 그중 `docs/api-contract.md`·`docs/api-examples/` 밖의 경로는 0줄이다(`grep -v '^docs/api-contract.md$\|^docs/api-examples/' | wc -l` = 0).
    - 정정 커밋 `34a015b`는 `docs/api-contract.md` 1개만 바꿨다(`1 file changed, 7 insertions(+), 6 deletions(-)`).
    - 두 커밋 모두 커밋 전에 `check-examples.py`·`check-private.sh`·`--self-test`가 종료 0이었다.

14. **사용자 결정 대기:**

    1. **직원 기본 모델 변경(비싼 모델 확인)을 장부 `undecided` 경로로 내도 되는가.**
       - 사실: 프로필 범위 모델 변경과 비싼 모델 확인을 함께 내는 공개 경로는 `profiles.configure {name, model, provider, confirm_expensive_model}`뿐이다(`tui_gateway/methods_profiles.py` `_configure_model`, 장부 `undecided` `tests/hermes_cli/serve_handler_ledger.json:569`).
       - 확인 함수(`hermes_cli.model_selection_guards.combined_selection_warning`)는 공개 목록에 없다.
       - 공유 게이트웨이의 `config.set model`은 `use_session_mutation_model`로 거절된다(`gateway/session_busy_controls.py:31-35`).
       - `session.mutate model`은 세션 범위다.
       - v1.0.2 실행에서 이 경로가 동작했다: `관리: 직원 기본 모델` PASS.
       - 선택지:
         - (A) 지금처럼 선택 표면으로 둔다. Hermes가 그 메서드를 없애면 "지원 안 함"(502)이고, 업데이트 전 검사기가 정적 단계에서 경고로 알린다.
         - (B) 공개 `hermes_cli.config`로 `model` 섹션을 직접 쓴다. 장부 의존은 없어지지만 비싼 모델 확인(409)이 사라진다(계약 6절 변경 필요).
         - (C) Hermes에 공개 표면(예: 공개 선택 가드 또는 장부 `authority` 결정)을 요청하고, 그때까지 (A)를 쓴다.
       - 권고: (C), 그동안 (A).
    2. **툴셋 켬 상태·켜기를 장부 `undecided` 경로(`profiles.describe`·`profiles.configure`)로, '연결 여부'를 `tools.registry` 근사로 두는 것.**
       - 사실: 프로필의 실효 툴셋 켬 상태를 계산하는 함수는 공개 목록에 없다(`hermes_cli.tools_config._get_effective_configurable_toolsets`).
       - `toolsets.list` RPC는 세션 없이 모두 `enabled: true`를 준다(`tui_gateway/methods_tools.py:234-247`).
       - 선택지:
         - (A) 지금처럼 둔다. 없어지면 화면은 `toolsets: []`, 켜기·끄기는 502.
         - (B) 공개 `hermes_cli.config`의 `platform_toolsets.cli`를 직접 읽고 쓴다. 고정값이 없을 때 실효 값을 알 수 없어 화면이 틀릴 수 있다.
         - (C) Hermes에 공개 표면을 요청한다.
       - 권고: (A).
    3. **세션 연속성(AC-05) 증거의 범위.**
       - 사실: 실행 증거는 v1.0.2 안에서 옛 HEJO가 쓰던 처리기(`tui_gateway.server.dispatch`)로 만든 세션을 새 경로가 이어 쓴 것이다(`check-compat-v1.0.2.txt` "세션 연속성" PASS, 두 턴이 같은 세션).
       - 이 호스트의 실제 데이터(v0.21.5 jino가 쓴 `state.db`)로 확인한 것은 아니다.
       - 선택지:
         - (A) 이 증거로 AC-05를 통과로 보고, 실제 데이터 확인은 호스트 업데이트 작업의 첫 단계(백업 사본에서 검사기 연속성 단계를 다시 돌리기)로 둔다.
         - (B) 호스트 업데이트 전에 v0.21.5로 만든 `state.db` 사본으로 연속성을 따로 확인하는 작업을 더한다.
       - 권고: (A).

15. **검증 후속 수정(2026-12-13, 검증 지적 V-2·V-3).** 허용 범위(`allow_always_topic`) 동작과 계약은 바꾸지 않았다(사용자 결정 대기).
    - **V-2 `fab66af` fix(scripts):** 호스트 운영 도구를 비밀번호 로그인 전용으로 바꿨다.
      - `lib.sh`: HTML 토큰 도우미 `hejo_token`을 지웠다.
      - `health.sh`: 게이트가 꺼져 있으면 종료 3이다. 켜져 있으면 `gate-read.sh`로 로그인해 `/health`를 읽고 `hermes.status`·`version`·`missing`을 출력한다. `incompatible`이면 종료 9다. `--self-test`를 더했다.
      - `gate.sh disable`: **거부**(종료 2, 아무것도 바꾸지 않음)로 바꿨다.
        - 이유: 게이트만 끄면 앱이 접속하지 않는 인증 없는 웹앱만 남는다.
        - 지우지 않고 거부로 둔 이유: 익숙한 명령이 조용히 사라지는 대신, 대신 쓸 `service.sh uninstall`·`rollback.sh --yes`를 안내하기 위해서다.
        - `enable` 실패 때의 자동 되돌림은 이전 `gate.env`가 있으면 그것으로 복원해 다시 등록하고, 없었으면 서비스를 내린다.
      - `service.sh`: `gate.env`가 없으면 `install`을 거부하고, plist는 게이트 모드만 만든다.
      - `rollback.sh`: `gate.sh disable` 대신 `gate.env`를 직접 지운다(서비스도 내린다).
      - `fake_hermes_server.py`: `/health`에 `hermes`를 더하고 `gatemode-incompatible` 시나리오를 더했다.
      - `test-service-race.sh`: `gate.env` 없음 거부, 게이트 plist, `disable` 거부, 루프백 경로 없음을 시험한다.
      - README를 고쳤다.
      - 안전장치는 그대로다: 실제 호스트 서비스·실제 `~/.hermes`를 쓰지 않는다. 모든 시험은 가짜 서버·가짜 `launchctl`·임시 홈에서 돈다.
    - **V-3 `a484582` test(app):** `ConnectionTests.swift`에서 쓰지 않는 `indexHTML`(옛 토큰 부트스트랩)과 `profilesJSON`을 지웠다. 머리 주석·`GateE2ETests` 문구와 설정 시험의 `loginMode` 값(`loopback` → `gate`)도 맞췄다. 주소의 루프백 판정(`ConnectionTarget.isLoopback`) 시험은 접속 방식과 무관해 그대로 둔다.
    - **실행한 검증(로그 `hejo-logs/hejo-v1-5/followup/`):**

      | 명령 | 종료 코드 | 로그 |
      | --- | --- | --- |
      | `bash scripts/check-private.sh` | 0 | `check-private.log` |
      | `bash scripts/check-private.sh --self-test` | 0 | `check-private-selftest.log` |
      | `python3 -I scripts/check-examples.py` | 0 | `check-examples.log` |
      | `bash scripts/hermes/health.sh --self-test` | 0 | `health-selftest.log` |
      | `bash scripts/hermes/gate-read.sh --self-test` | 0 | `gate-read-selftest.log` |
      | `bash scripts/hermes/test-service-race.sh` | 0 | `service-race.log` |
      | `bash scripts/hermes/test-check-compat.sh` | 0 | `test-check-compat.log` |
      | `swift test` (HejoCore) | 0 (205 tests) | `swift-hejocore.log` |
      | `swift test` (HejoApp) | 0 (945 tests) | `swift-hejoapp.log` |

16. **D1 수정(2026-12-13, REQ-HV15-09, 사용자 결정 D1 "고쳐").** Hermes가 한 번만 허락하게 한 요청(선택지에 `session` 없음)은 주제 허용으로 넘기지 않는다.
    - **커밋:**

      | 커밋 | 내용 |
      | --- | --- |
      | `36429d7` contract | 5절 `Pending.choices`(세 개 또는 `allow_once`·`deny` 두 개), 6절 응답 규칙(`choices` 밖 `allow_always_topic`은 `400 invalid_request`·`details.field: choice`·아무것도 기록하지 않음, `session` 없는 요청은 기록된 허용이 있어도 묻는다), 예시 2개, 14·15절. `docs/api-contract.md`와 `docs/api-examples/`만 담았다(`git show --name-only` 3개 파일) |
      | `ed46f8e` fix(plugin) | `views.approval_choices`·`topic_grant_offered`, 서비스 거절, 엔진 자동 응답 조건. 옛 'session 없으면 once' 분기를 지웠다 |
      | `64a8af4` test(app) | 코드 변경 없음(앱 `ChatView`와 펫 `PetBubbleNotice`가 이미 `choices`만 버튼으로 보인다). 계약 예시 재생과 펫 말풍선 시험을 더했다 |

    - `check-examples.py`는 선택지 세 개를 고정하지 않아 `chore(checks):` 커밋은 없다.
    - 어댑터·게이트웨이 코드는 바꾸지 않아 `check-compat.sh`는 다시 돌리지 않았다.
    - 바뀐 옛 시험: `test_ac6_pending.test_allow_always_topic_falls_back_to_once_when_session_is_not_offered`는 승인된 새 계약과 반대 동작이라 `..._is_refused_when_session_is_not_offered`로 바꿨다.
    - mutation check: 엔진 조건과 서비스 거절을 각각 끄면 `test_hv15_one_shot_approval`이 실패한다. 둘 다 원복했다.
    - **실행한 검증(로그 `hejo-logs/hejo-v1-5/d1/`):**

      | 명령 | 종료 코드 | 로그 |
      | --- | --- | --- |
      | `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 0 (728 passed, 2 skipped) | `plugin-pytest.log` |
      | `swift test` (HejoCore) | 0 (205 tests) | `swift-hejocore.log` |
      | `swift test` (HejoApp, 병렬 기본) | 1, 1, 1 (946 tests 중 실패 1~3, 아래) | `swift-hejoapp.log`, `swift-hejoapp-rerun.log`, `swift-hejoapp-rerun2.log` |
      | `TMPDIR=<빈 폴더> swift test` (HejoApp) | 1 (같은 시험 1개) | `swift-hejoapp-private-tmpdir.log` |
      | `swift test --filter "TopicStartTests\|MessageListScrollTests\|PetBubbleNoticeTests"` (HejoApp) | 0 (38 tests) | `swift-hejoapp-isolated.log` |
      | `swift test --no-parallel` (HejoApp) | 0 (946 tests) | `swift-hejoapp-no-parallel.log` |
      | `bash scripts/check-private.sh` | 0 | `check-private.log` |
      | `bash scripts/check-private.sh --self-test` | 0 | `check-private-selftest.log` |
      | `python3 -I scripts/check-examples.py` | 0 (216 examples) | `check-examples.log` |

    - **HejoApp 병렬 실행의 실패는 이번 변경과 무관하다.**
      - 실패한 시험은 `TopicStartTests.t03_09`(보내는 동안 임시 폴더에 새 파일이 생기지 않아야 함)이고, 한 번은 `MessageListScrollTests.s16`(접근성 대기 3초)도 실패했다.
      - 둘 다 이번에 건드리지 않은 시험이다.
      - 같은 프로세스에서 병렬로 도는 다른 시험이 임시 폴더에 파일을 만들거나 CPU 부하(load 10~12)가 원인이다. `t03_09`는 D1 전 실행(`hejo-v1-5/swift-hejoapp-dev.log`)에서도 한 번 실패했다.
      - 단독 실행과 `--no-parallel` 전체 실행은 통과했다.
      - 시험 자체를 고치는 일(임시 폴더 대신 시험 전용 폴더를 보게 하기)은 이번 범위 밖의 기술 부채로 남긴다.

## 독립 검증 지적 처분

기준은 `49ed636`, 수정 브랜치는 `hejo/hermes-compat-fix`다. `abdc98c`에 독립 판정 원문을 보존했다. A~G는 병렬개발 하위 에이전트가 구현하고 통합 담당이 자체 점검했다. 동시성과 승인 권한이 걸린 고위험 변경으로 2회차 독립 재검증을 통과했다. 로그는 저장소 밖에 보관한다.

| 지적 | 수정 위치와 동작 | 재현 및 회귀 시험 |
| --- | --- | --- |
| I-1 | adapter.py와 hermes_gateway.py에서 진행 중인 턴의 구독 상태를 교체된 연결에 넘긴다. 실시간과 재생 이벤트에 같은 중복 제거 규칙을 적용한다. | test_hermes_gateway.py에서 다른 세션이 먼저 연결을 바꾸면 A·C만 수신했다. 수정 후 A·B·C 순서 및 제출·재생·완료 각 1회 확인. 26건 통과(I1-red.log, I1-green.log). |
| I-2 | check-compat.sh와 check_compat.py에서 하위 검사 종료와 실패 항목을 함께 확인한다. attach 원문을 폐기하고 진단에는 요약만 남긴다. | test-check-compat.sh에서 빈 후보의 잘못된 종료 0을 재현했다. 수정 후 종료 1, 안전한 실패 사유, 중간 중단과 가짜 자격 증명 비노출 확인(I2-red.log, I2-green.log). |
| I-3 | hermes_surface.json에 기존 압축 후 조회 RPC session.info를 선언했다. | test_hermes_boundary.py가 rpc·call·request의 문자열을 선언과 대조한다. 수정 전 adapter.py 누락 검출, 수정 후 경계 시험 5건 통과(i3-missing.log, i3-green.log). |
| I-4 | gateway_frames.py, engine.py, views.py에서 빈 선택지와 null을 한 번 허용과 거절로 제한한다. offers 키가 없는 옛 저장 행만 기존 동작을 유지한다. | test_hv15_one_shot_approval.py 등 수정 전 5건 실패, 수정 후 28건 통과. 주제 허용 400 및 기존 허용 자동 사용 금지 확인(I4-red.log, I4-green.log). |
| I-5 | MessageListScrollTests.swift에서 대상 창의 A 화면 전환을 확인한 뒤 B의 마지막 행과 재시도 버튼 한 개를 함께 확인한다. | 원래 간헐 실패의 단일 원인은 미확정이다. 기존 체류 150ms를 제거한 실험에서 8회 중 6회 실패했다(E-focused.log). 체류를 유지한 최종 스크롤 시험 7건 통과(E-suite.log). 빠른 전환의 앱 동작은 추가 검토가 필요하다. |
| V-4 | TopicStartTests.swift에서 UUID별 첨부 폴더의 하위 목록과 원본 내용을 비교한다. 전송 본문과 소스 검사도 유지했다. | 외부 파일 추가 시 수정 전 실패, 수정 후 통과. 전용 폴더 쓰기 주입 시 실패, 주입 제거 후 통과(F-red.log, F-unrelated.log, F-mutation.log, F-green.log). |

### 설치와 기동

install.sh는 기본 및 설정이 있는 각 프로필에서 활성화된 옛 hejo만 끈다. service.sh는 기존 서비스를 내리기 전에 UI 번들을 확인한다. e2e-gate.sh는 임시 홈에서 가짜 모델과 공유 게이트웨이 API를 쓴다. test-install.sh와 test-service-race.sh는 수정 전 실패하고 수정 후 통과했다(install.log, service.log). 실제 호스트 배포는 수행하지 않았다.

### 통합 점검

- 플러그인 전체 pytest는 736건 통과, 실제 Hermes 스킬 조회 2건은 환경 미설정으로 건너뛰었다(pytest.log). HejoCore는 205건 통과(core.log). 예시 216건과 개인정보 검사기 자체 시험이 통과했다(examples.log, private-self.log).
- 기본 호환 검사 첫 시도에서는 압축 요청이 HTTP 409로 실패했고 해당 항목이 기본 출력에 나타났다(default.log). 이전 턴의 완료 응답을 새 전달의 응답으로 인정하던 검사기 문제를 발견했다. check_compat.py는 이제 전송 결과의 delivery_id와 일치하는 완료 답변을 기다린다. 이전 응답·진행 중·실패 응답을 구분하는 시험을 추가했다(delivery-red.log, delivery-green.log). 과거 독립 검증 첫 실패의 원인이 같았는지는 확인되지 않았다.
- 공식 v1.0.2 후보 `750c82d8c6ea`를 임시 홈, 임의 포트, 가짜 모델로 실행했다(증거 수준 3). 기본 명령과 --report 명령 모두 종료 0이다(default-final.log, report-run.log). report.txt는 115개 항목을 통과했다. session.info의 표본과 장부, 새 전달 완료, 압축, 세션 연속성을 포함한다. 게이트웨이 외부 연결은 2초 간격 표본에서 0건이다.
- 연속성 시험은 옛 stdio 처리기로 만든 세션의 두 턴을 확인한다. 기준 어댑터와 legacy 설정을 직접 실행한 동등성 증거는 없다. 전 프로세스의 키체인·홈 접근을 시스템 수준에서 관측하지 않았다. 회선 단절은 가짜 게이트웨이로 검증했다(수준 2).
- ARCHITECTURE 3절의 공개 표면 원칙을 유지한다. 압축 뒤 session.info 조회와 사용량 미상 처리에 대한 계약 설명 정정은 승인된 별도 계약 커밋에서 다룬다.
- HejoApp은 변이 시험 빌드가 섞인 첫 실행에서 주입 파일을 검출했다(app-mutation-build.log). 변이 코드 제거를 확인하고 별도 빈 빌드 폴더에서 최종 소스로 `swift test --parallel`을 3회 연속 실행해 매회 946건 통과, 종료 0을 확인했다(app-1.log, app-2.log, app-3.log).
