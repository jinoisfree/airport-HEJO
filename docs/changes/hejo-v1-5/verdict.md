## 검증 판정: hejo-v1-5 / Hermes 업데이트에 깨지지 않는 연결부와 업데이트 전 검사

1. **판정: 독립 검증 완료 · 적용**
   - [2회차 독립 판정](verdict-independent.md#2회차-독립-재검증--hejo-v1-5-수정분)에서 수정본 `eaad57b`의 I-1~I-5를 모두 수락했다. REQ-HV15-02 AC-04의 재생 순서, 06 AC-02의 실패 보고, 09 AC-01~03의 승인 제한과 계약 1.7절의 RPC 선언 일치를 확인했다. 호스트 배포와 운영 확인은 별도로 진행한다.
   - 아래 2~8절은 최초 자체 점검 당시의 기록이다.
   - 사용자 결정 D1~D5는 2026-12-13에 받았다(6절). D1은 이번 변경으로 반영했다.
2. **검증 조건: 자체 점검**
   - 이 판정을 쓴 계획 대화가 구현 하위 에이전트를 지휘했으므로 구현 참여자다. 같은 대화 검토다.
   - 검토한 코드: worktree `hejo-worktrees/hermes-compat`, 브랜치 `hejo/hermes-compat`, HEAD `87369ac2ceb8ef3f6d5dd6aa9a28c60c9ab54bc7`(D1 반영), 기준 `d404f04`.
   - 진행 경위: 호스트가 배치 충돌로 실행 단계를 막아(`needs_input`), 사용자가 질문 도구로 '별도 worktree에서 직접 진행'을 골랐다. 그래서 호스트 위임 기록(배정 식별 줄·`subagentRuns`) 밖에서 실행됐다. 구현 하위 에이전트는 시작 화면에서 고른 설정(Claude Opus 5.5, 추론 medium)이다.
3. **설계 적합성: 적합**
   - 설계 2절의 표면 대응대로 Hermes를 공개 표면으로만 만난다.
     - 공유 게이트웨이 `hermes-gateway-v1`: attach는 공개 `hermes_command`.
     - 공개 모듈: `hermes_cli.config`, `hermes_constants`, `tools.registry`, `tools.skills_tool`.
     - 공개 저장 인터페이스: `persistence_assembly`, `persistence.*`.
   - 옛 비공개 경로는 삭제했다(`tui_gateway` 직접 호출, `_sessions` 수정, `hermes_state`, `hermes_cli.web_server` ASGI 호출, 앱 루프백 토큰).
   - 실행 중 확인 결과는 `/health`의 `hermes`, 업데이트 전 확인은 `scripts/hermes/check-compat.sh`가 맡는다.
   - 구현 중 계약 정정 커밋 `34a015b`은 1·2·13·16절의 Hermes 쪽 서술만 바꿨고 앱이 보는 경로·응답·이벤트·오류는 그대로다. 승인된 계약 변경 범위 안으로 판단한다.
4. **직접 확인한 것**
   - 변경 범위:
     - `git diff --name-only d404f04..3626bea`: 소유 파일 밖 0건.
     - `contract:` 커밋 `24d1e7a`·`34a015b`: `docs/api-contract.md`·`docs/api-examples/` 밖 0건.
   - 실제 실행(증거 수준 **3**), `check-compat.sh --hermes-ref v1.0.2`:
     - 종료 0, PASS 113줄, 실패 0.
     - 옛 경로 세션을 `session.resume`으로 이어 씀. 게이트웨이의 루프백 밖 연결 0건.
     - `plugins validate`: 종료 0, 비공개 import 경고 0, core override 0.
     - 로그는 `hejo-logs/hejo-v1-5/check-compat-v1.0.2.*`. 최종 실행 시점 `011bc4d` 이후의 변경은 계약 서술·보고서·운영 스크립트·앱 시험뿐이라 플러그인 실행 코드는 같다.
   - 대역·단위 시험(증거 수준 2), 로그로 확인:
     - 플러그인 726 통과·2 건너뜀(환경 변수 조건, 기존과 같음).
     - 후속 수정 뒤 HejoCore 205·HejoApp 945 통과.
     - `health.sh`·`gate-read.sh`·`test-service-race.sh`·`test-check-compat.sh` 자체 시험 종료 0(`hejo-logs/hejo-v1-5/followup/`).
   - 직접 다시 실행(`2b77977` 시점): `check-private.sh` 종료 0, `check-examples.py` 종료 0(214 examples).
   - D1(`36429d7`~`87369ac`):
     - 변경 범위: 계약 커밋 `36429d7`은 계약·예시만 담았고, 소유 파일 밖 변경은 0건이다.
     - 로그(`hejo-logs/hejo-v1-5/d1/`): 플러그인 728 통과·2 건너뜀, HejoCore 205, `check-examples.py`·`check-private.sh`·`--self-test` 종료 0.
     - 직접 실행(`87369ac`): HejoApp `swift test`(병렬 기본)를 두 번 돌려 둘 다 종료 0(946개, `hejo-logs/hejo-v1-5/verify/head-hejoapp-{1,2}.log`).
   - 잔여: `/tmp/hcc.*` 0개, 검사기 관련 프로세스 0개.
   - 코드 확인:
     - `hermes_gateway.py`는 attach 출력(티켓)을 기록하지 않고 오류에 유한한 판정 코드만 담는다.
     - 재연결은 3회 상한이다(`GATEWAY_RECONNECT_ATTEMPTS`).
     - `rollback.sh`는 루프백 서비스로 되돌리지 않는다.
5. **지적 목록과 처분**
   - V-1 (기존 계약의 보안 틈) → 사용자 결정 D1 '고쳐'(2026-12-13)로 REQ-HV15-09가 되었고 **수정됨**(`36429d7` 계약, `ed46f8e` 플러그인, `64a8af4` 앱 시험). Hermes가 `session`을 주지 않는 허락은 선택지가 `allow_once`·`deny`뿐이다. `allow_always_topic`이 오면 400이고 아무것도 기록하지 않는다. 기존 주제 허용으로 자동 응답하지 않는다. 엔진·서비스 가드를 끄면 실패하는 시험이 있다. 수락.
   - V-1 원래 기록:
     - 위치: 계약 6절 `POST /pending/{id}/respond`(524행), `plugin/hejo_app/service.py:1003-1008`, `engine.py:446-451`.
     - 근거: Hermes는 검사 미완료·스마트 거부·수동 전용 명령을 '한 번만' 승인하게 하고, 그때 선택지에서 `session`·`always`를 뺀다(Hermes `approval/gate.py:458-466, 1102-1106, 733-736`). HEJO의 `allow_always_topic`은 이때 Hermes에 `once`를 보내면서도 `topic_grants`를 기록한다. 이후 같은 키의 요청에 사람 없이 자동 `once`를 보낸다.
     - 기준 커밋에도 있던 동작이고 계약이 그렇게 정의한다. 이번 변경으로 생긴 것이 아니다.
     - 처분: 계약 변경이 필요해 보류(6절 D1).
   - V-2 (비차단, 구현): `lib.sh`·`health.sh`의 HTML 토큰 사용, `gate.sh disable`의 루프백 재등록이 설계 7절·REQ-HV15-07과 어긋났다. **수정됨**(`fab66af`), 자체 시험 종료 0. 수락.
   - V-3 (비차단, 구현): `ConnectionTests.swift`의 미사용 루프백 고정값. **수정됨**(`a484582`), HejoCore·HejoApp 시험 종료 0. 수락.
   - V-4 (기술 부채, 시험 격리): HejoApp `TopicStartTests.t03_09`(전송 중 임시 폴더에 파일이 생기지 않음)가 병렬 실행·높은 부하에서 가끔 실패한다.
     - 실패한 실행: D1 이전 개발 실행 `swift-hejoapp-dev.log`, D1 실행 `d1/swift-hejoapp.log`.
     - 통과한 실행: `--no-parallel`, 단독 실행, 직접 실행 두 번(`verify/head-hejoapp-{1,2}.log`). 기준(`hejo/v1`)에서 한 번 돌린 실행도 통과(`verify/base-hejoapp.log`).
     - 판단: 다른 시험의 임시 파일이 섞여 드는 시험 격리 문제로 보이며, 이번 변경과 인과는 확인되지 않았다. 별도 작업으로 시험을 격리한다.
6. **사용자 결정(2026-12-13 받음)**
   - D1 주제 허용의 한 번만 규칙 우회: 고친다 → 반영 완료(V-1).
   - D2 직원 기본 모델 변경의 `undecided` 경로 의존: 유지. `check-compat.sh`가 업데이트마다 확인한다.
   - D3 툴셋 '연결됨' 근사: 사용자가 써 보며 판단한다.
   - D4 호스트 jino 대화 데이터 이어 쓰기: 호스트 Hermes 업데이트 작업에서 복사본으로 먼저 확인한다(진행 중, 비공개 작업).
   - D5 푸시: 사용자가 써 본 뒤 푸시한다.
7. **미검증 범위와 남은 위험**
   - 실제 게이트웨이에서 시험하지 못한 것(가짜 게이트웨이로만 확인): 연결 끊김 뒤 턴 복구, 비싼 모델 409 왕복, 다중 선택 질문, 턴 토큰 값.
   - Hermes 프로세스가 실제 `~/.hermes`를 건드리지 않는다는 점은 구성(`env -i`, 임시 `HOME`·`HERMES_HOME`)으로 보장했고, 관측으로 확인하지는 않았다.
   - 호스트 배포 없음(증거 수준 4 없음): `install.sh`·`e2e-gate.sh`는 옛 단독 대시보드 전제가 남아 호스트 업데이트 작업으로 넘겼다.
   - 업그레이드 뒤 기존 '주제 허용' 기록이 한 번 다시 물을 수 있다(키가 Hermes `description`으로 바뀜).
8. **부분 완료 원인과 남은 조건**
   - 원인 분류: 환경·외부 요인(독립 검증 주체와 호스트 Hermes 업데이트가 아직 없다). 요구·구현 결함은 남지 않았다.
   - 완료까지 남은 조건:
     - (a) 구현에 참여하지 않은 다른 모델의 최종 검증.
     - (b) 호스트 Hermes 업데이트 뒤 사용자가 써 보기(D3·D4).
     - (c) 푸시 승인.
