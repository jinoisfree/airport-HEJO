## 검증 판정: hejo-v1-5 / Hermes 업데이트에 깨지지 않는 연결부와 업데이트 전 검사

1. **판정: 부분 완료**
   - 요구·수락 기준은 모두 시험으로 충족했다. 고위험 작업에 필요한 독립 최종 검증(30-verification 2절)이 아직 없다.
   - 사용자 결정 대기 항목이 6절에 있다.
2. **검증 조건: 자체 점검**
   - 이 판정을 쓴 계획 대화가 구현 하위 에이전트를 지휘했으므로 구현 참여자다. 같은 대화 검토다.
   - 검토한 코드: worktree `hejo-worktrees/hermes-compat`, 브랜치 `hejo/hermes-compat`, HEAD `3626bea5adb28e49ea7ec2b85c3c52f106771697`, 기준 `d404f04`.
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
   - 잔여: `/tmp/hcc.*` 0개, 검사기 관련 프로세스 0개.
   - 코드 확인:
     - `hermes_gateway.py`는 attach 출력(티켓)을 기록하지 않고 오류에 유한한 판정 코드만 담는다.
     - 재연결은 3회 상한이다(`GATEWAY_RECONNECT_ATTEMPTS`).
     - `rollback.sh`는 루프백 서비스로 되돌리지 않는다.
5. **지적 목록과 처분**
   - V-1 (기술 부채, 기존 계약의 보안 틈, 보낼 곳: 기획설계 → 사용자 결정)
     - 위치: 계약 6절 `POST /pending/{id}/respond`(524행), `plugin/hejo_app/service.py:1003-1008`, `engine.py:446-451`.
     - 근거: Hermes는 검사 미완료·스마트 거부·수동 전용 명령을 '한 번만' 승인하게 하고, 그때 선택지에서 `session`·`always`를 뺀다(Hermes `approval/gate.py:458-466, 1102-1106, 733-736`). HEJO의 `allow_always_topic`은 이때 Hermes에 `once`를 보내면서도 `topic_grants`를 기록한다. 이후 같은 키의 요청에 사람 없이 자동 `once`를 보낸다.
     - 기준 커밋에도 있던 동작이고 계약이 그렇게 정의한다. 이번 변경으로 생긴 것이 아니다.
     - 처분: 계약 변경이 필요해 보류(6절 D1).
   - V-2 (비차단, 구현): `lib.sh`·`health.sh`의 HTML 토큰 사용, `gate.sh disable`의 루프백 재등록이 설계 7절·REQ-HV15-07과 어긋났다. **수정됨**(`fab66af`), 자체 시험 종료 0. 수락.
   - V-3 (비차단, 구현): `ConnectionTests.swift`의 미사용 루프백 고정값. **수정됨**(`a484582`), HejoCore·HejoApp 시험 종료 0. 수락.
6. **기획설계로 넘긴 것(사용자 결정 대기)**
   - D1 (V-1): "주제에서 항상 허용"을 Hermes가 `session`을 주지 않는 요청에는 기록·자동 응답하지 않도록 계약 6절을 바꿀지. 권고는 바꾸는 것이다.
     - 바꾸는 방법: 그 요청에서는 `choices`에서 `allow_always_topic`을 빼고, 들어오면 이번 한 번만 허용으로 처리한다.
     - 대안: 현행 유지(위험을 문서화).
   - D2: 직원 기본 모델 변경·비싼 모델 확인이 장부 `undecided`인 `profiles.configure`에 기대는 것을 유지할지.
     - 권고: 유지하고 `check-compat.sh`가 매 업데이트 전에 감시하게 둔다. Hermes 쪽에 공개 표면 요청도 고려한다.
   - D3: 툴셋 `configured`가 `tools.registry`로 근사된다. 실제 표시 차이를 사용자가 쓰면서 볼지.
   - D4: 호스트 jino(v0.21.5) `state.db`의 기존 세션을 v1.0.2 위에서 이어 쓰는지는 아직 시험하지 않았다. 호스트 업데이트 작업에서 가장 먼저 확인할 것을 권고한다.
   - D5: 브랜치를 어디로 푸시할지. 이 결과는 Hermes `v1.0.2` 이상에서만 동작한다.
     - 권고: 원격에 별도 브랜치 `hejo/hermes-compat`로 올리고, 호스트 Hermes 업데이트 때 `main`에 합친다.
7. **미검증 범위와 남은 위험**
   - 실제 게이트웨이에서 시험하지 못한 것(가짜 게이트웨이로만 확인): 연결 끊김 뒤 턴 복구, 비싼 모델 409 왕복, 다중 선택 질문, 턴 토큰 값.
   - Hermes 프로세스가 실제 `~/.hermes`를 건드리지 않는다는 점은 구성(`env -i`, 임시 `HOME`·`HERMES_HOME`)으로 보장했고, 관측으로 확인하지는 않았다.
   - 호스트 배포 없음(증거 수준 4 없음): `install.sh`·`e2e-gate.sh`는 옛 단독 대시보드 전제가 남아 호스트 업데이트 작업으로 넘겼다.
   - 업그레이드 뒤 기존 '주제 허용' 기록이 한 번 다시 물을 수 있다(키가 Hermes `description`으로 바뀜).
8. **부분 완료 원인과 남은 조건**
   - 원인 분류: 요구·범위 변경 대기(D1은 계약 변경이라 사용자 승인이 필요하다). 독립성 조건은 아직 충족하지 못했다.
   - 완료까지 남은 조건:
     - (a) 구현에 참여하지 않은 다른 모델의 최종 검증.
     - (b) D1 결정과, 바꾸기로 하면 그 계약·코드 수정.
     - (c) 푸시 승인.
