## 검증 판정: hejo-v1-5 / Hermes 공개 표면 호환

### 1. 판정

**부분 완료.** 같은 프로필에서 재연결이 겹치면 스트림 일부가 빠진다. 호환 검사기는 정적 검사 자체가 중단돼도 통과로 보고할 수 있다. 압축 뒤 호출하는 RPC도 선언에서 빠졌다.

### 2. 검증 조건

교차 모델. 설계·구현에 참여하지 않은 별도 대화에서 검토했다. hejo/hermes-compat의 d404f04..49ed636f09d05d21eae19149b10659fe43c75107을 임시 detached worktree에서 확인했다. 제품·시험·수락 기준은 변경하지 않았다. 계획 사전 검토 3회차와 기존 자체 점검은 참고 자료로 구분했다.

### 3. 설계 적합성

공개 API와 프로필별 연결, 읽기 전용 고객 기록, 비밀번호 로그인으로 책임을 분리한 설계는 요구에 맞는다. 설계 3절의 세션별 재생에는 연결 교체 뒤에도 각 턴의 마지막 수신 위치가 필요하다. 현재 구현은 교체되는 연결에만 그 값을 둔다. 설계 5절의 실패 보고도 하위 검사 중단까지 보장하지 못한다. 실제 시험은 인계서 8절의 일부 입력과 다르다.

### 4. 직접 확인한 것

공통 5절의 수준 1은 소스·빌드, 2는 대역 통합, 3은 실제 Hermes와 가짜 모델 실행이다. 인계서 6절의 목표는 3이다.

| REQ-HV15 | 인계서 8절 | 근거 및 판단 |
| --- | --- | --- |
| 01 | T1·T2 | 경계 AST 시험과 공개 import 20개를 후보 plugin_api.json과 대조했다. attach_with_cli는 hermes_command의 argv를 쓴다. 선언 누락은 I-3 참조. |
| 02 | T1~T3 | 가짜 WebSocket에서 턴·첨부·설정·질문·허락·중단·조향·압축·토큰과 attach 실패·3회 재시도 상한을 시험했다(2). 단일 복구는 submit 1회, 완료 1회다. 다른 세션이 먼저 연결하면 I-1이 발생한다. 실물 연속성의 한계는 7절 참조. |
| 03 | T1·T2 | customer_reader와 test_customer_reader에서 뿌리·계보·요약 제외·uid 중복 제거·메타데이터 보존과 읽기 실패 사유를 확인했다(2). |
| 04 | T1·T2 | hermes_admin과 대역 시험에서 프로필·모델·설정·툴셋·스킬과 선택 RPC 미지원 처리를 확인했다(2). D2에 따라 profiles.configure 의존을 유지한다. |
| 05 | T1·T2 | HermesCompat의 import·capability·gui 출처 누락, 버전 미상, 서비스 응답과 앱 설정의 누락 목록 표시를 코드·예시·시험으로 확인했다(1·2). |
| 06 | T1~T3 | 검사기 자체 시험은 통과했다. 후보 파일 누락 시 I-2가 발생한다. 운영 절차는 scripts/hermes/README.md에 있다. |
| 07 | T1 | auth_required가 거짓일 때 passwordLoginRequired를 반환한다. 앱 소스와 운영 경로에서 HTML 토큰 인증을 제거했다. 예시 검사 통과(1·2). |
| 08 | 문서 대조 | conduit-inbox.md 1~4절에 출처·커밋, Hermes 두 파일과 데스크톱 세 파일, 용도·적용 조건·별도 작업 경계가 있다(1). |
| 09 | G3 이후 D1 추가 | test_hv15_one_shot_approval과 test_ac6_pending에서 once·deny의 두 버튼, 주제 허용 400과 choice 필드, 무전송·무기록, 기존 허용 재사용 금지를 확인했다. ChatView와 PetBubbleNotice는 choices를 소비한다(2). 계약 밖 입력은 I-4 참조. |

계약 커밋 24d1e7a·34a015b·36429d7 각각의 변경 경로는 docs/api-contract.md와 docs/api-examples/ 안에만 있다. 설계 7절의 직접 dispatch·_Sink·_ensure_tool_progress·asgi_call·내부 REST·hermes_state·loopbackToken 경로는 제품에서 사라졌다. 옛 세션 생성용 tui_gateway 호출은 검사 전용이다. 옛 steer 실측 도구도 삭제됐다.

#### 실행 기록

- `uv run --directory plugin --with pytest python -m pytest -q -rs tests` 종료 0. 728 통과, test_stage10_format.py:430의 실제 스킬 조회 2건은 HEJO_HERMES_AGENT_DIR 미설정으로 건너뛰었다.
- HejoCore에서 `swift test` 종료 0, 205건 통과.
- HejoApp에서 `swift test` 종료 1, 946건 중 s16 한 시험에서 두 지적. `swift test --no-parallel` 종료 0, 124개 묶음 946건 통과. V-4의 TopicStartTests.t03_09는 양쪽 모두 통과했다.
- `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2` 종료 1, 실패 1건. 옛 세션 이어 쓰기 성공, 가짜 모델 요청 51건. 기본 출력에 실패 항목이 없고 내부 보고서는 종료 시 삭제돼 첫 실패 원인은 미확정이다. 같은 명령에 임시 경로의 --report와 --log-dir를 추가한 재실행은 종료 0, PASS 112개, 가짜 모델 요청 54건이었다.
- 두 실행의 후보는 750c82d8c6ea다. 재실행에서 plugins validate 종료 0, 비공개 import 경고·core override 각 0건. 주제·도구·허락·질문·조향·중단·모델·설정·폴더·압축·첨부, 고객 계보·중복·카드·이어 쓰기, 고용·툴셋·스킬, health의 ok와 버전까지 확인했다(3). 기본 명령의 실패 이력은 남긴다.
- `python3 -I scripts/check-examples.py` 종료 0, 예시 216개. `bash scripts/check-private.sh`와 `bash scripts/check-private.sh --self-test` 각각 종료 0. `bash scripts/hermes/test-check-compat.sh` 종료 0.

### 5. 지적 목록과 처분 상태

**I-1 차단 · 구현 · 미해결 · REQ-HV15-02 AC-04, 계약 1.5절.** plugin/hejo_app/hermes_gateway.py:436~445, 555~584와 adapter.py:205~215. connection이 프로필 연결을 바꾼 뒤 recover가 새 연결에서 옛 세션을 찾는다. epoch가 없어 events.since를 생략한다.

재현은 test_hermes_gateway.py:288의 FakeGateway와 _collect를 사용한다. mira에 Delta("A"), Drop(), Delta("B"), Sleep(1.5), Delta("C"), Complete(text="ABC")를 예약한다. A 수신 콜백에서 0.1초 기다린 뒤 `await asyncio.to_thread(_open, runner, "mira", "tsess_2")`를 호출한다. 첫 턴은 A·C만 받고 최종 ABC로 완료했다. submit은 한 번이었지만 재생 요청이 없었다. 대조군은 A·B·C를 한 번씩 받았다. 최종 문자열만 비교하면 이 누락을 놓친다.

**I-2 차단 · 구현 · 미해결 · REQ-HV15-06 AC-02.** scripts/hermes/check-compat.sh:72~74, 197~198 및 finish. 파이프라인 종료 상태를 버리고 보고서의 FAIL 행만 센다. 빈 임시 디렉터리를 candidate로 두고 다음과 같이 실행한 뒤 디렉터리를 지웠다.

```bash
candidate=$(mktemp -d)
trap 'rmdir "$candidate"' EXIT
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2 --hermes-src "$candidate" --static-only
```

check_compat.py:49에서 plugin_api.json 누락으로 FileNotFoundError와 경로가 표준 오류에 출력됐지만 RESULT PASS(실패 0개), 종료 0이었다. 실제 시나리오 파이프라인에도 같은 종료 상태 누락이 있다. 정적 단계에서만 예외를 직접 재현했다.

**I-3 차단 · 구현 · 미해결 · 계약 1.7절, ARCHITECTURE 3절.** adapter.py:385의 compress는 session.info RPC를 호출한다. plugin/hejo_app 아래 Python AST에서 rpc·call·request의 문자열 메서드 집합과 hermes_surface.json의 gateway.methods 차집합을 구하면 session.info 하나가 남는다. v1.0.2 OpenRPC의 x-canonical-methods와 장부 authority에는 있다. 공개 호출이지만 후보 정적 대조에서 빠지며 hermes_gateway.py:507~511은 미선언 호출을 필수로 간주한다.

**I-4 비차단 · 구현 · 미해결 · REQ-HV15-09 경계.** gateway_frames.py:131, engine.py:449~452, views.py:17~25. FrameTranslator.translate에 approval.request의 choices로 빈 배열 또는 null을 주면 offers가 빈 배열이고 approval_choices가 주제 허용까지 돌려준다. 엔진도 빈 배열을 전체 권한으로 바꾼다. 계약 1.5절은 once·deny를 전제하므로 정상 한 번만 요청과 구분한다. 잘못된 입력에서 권한을 넓히지 않는 방어가 필요하다.

**I-5 비차단 · 구현 · 원인 미확정.** HejoApp의 MessageListScrollTests.swift:182~183, s16_reopeningTopicRepeatedlyAlwaysShowsLastRowsAndRetry. 기본 실행에서 접근성 트리의 재시도 버튼 수와 마지막 메시지 확인이 실패했다. 직렬 실행은 통과했다. 시험 파일은 기준 대비 변경이 없으며 이번 변경과의 인과를 확인하지 못했다.

기존 V-1~3은 계약에 맞는 입력과 제거 경로를 확인해 수정 처분을 수락한다. V-4는 기존 기술 부채로 유지한다.

### 6. 기획설계로 넘긴 것

HV15-02.T3의 증거 차이를 검토해야 한다. 기준 어댑터와 legacy 설정을 명시한 수락 시험에 대해 compat_continuity.py는 tui_gateway.entry로 직접 세션을 만들었다. 두 턴이 같은 계보에 남은 사실은 확인했지만 기준 어댑터를 통한 실행과의 동등성은 미확정이다. 수락 기준은 변경하지 않았다.

### 7. 미검증 범위와 남은 위험

- 격리한 HOME·HERMES_HOME, env -i, 임의 루프백 포트, 종료 trap을 확인했다. 재실행 보고서와 진단 로그에서 티켓·WebSocket URL·Bearer·비밀번호 할당 패턴 일치가 없었다. 진단 로그에는 임시 경로가 있어 보관하지 않는다. 성공 attach 출력은 캡처한 뒤 버리지만 check-compat.sh:179는 실패 시 표준 출력 일부와 표준 오류를 진단 파일에 복사한다. 실패 출력 전체의 비밀 배제는 입증하지 못했다.
- 두 실행의 게이트웨이 외부 연결 표본은 0건이다. 2초 간격 관측이며 전 프로세스 감사는 아니다. HV15-06.T3 자체 시험의 감사 훅은 정적 검사에만 적용된다. 실제 실행의 키체인·개인 홈 접근 0건을 시스템 수준에서 관측하지 못했다. 검사기 임시 디렉터리 두 곳은 종료 후 사라졌다.
- 실제 Hermes에서 회선 단절, 다중 선택 질문, 고가 모델 409, 턴별 토큰 정확도는 미확인이다. D3의 연결 표시 체감과 D4의 호스트 데이터 검증은 후속 운영 범위다. 실물 배포와 푸시는 이번 판정 조건에서 제외했다.

### 8. 미완료 원인과 남은 조건

주원인은 구현 오류(I-1~3)다. 같은 프로필의 다른 세션이 선행해도 재생이 누락·중복 없이 끝나고, 하위 검사 예외가 경로를 숨긴 실패 보고와 비정상 종료로 이어지며, 선언과 실제 호출이 일치해야 한다. 수정 뒤 해당 회귀 시험과 실제 호환 검사를 항목별 보고서와 함께 다시 확인한다. T3의 실행 차이와 안전 관측의 공백도 해소해야 한다. 첫 호환 실패와 I-5의 원인은 미확정이다.

### 9. 현재 명세 반영 요청

부분 완료로 보류한다.
