# 작업 순서와 연결 경계 v4

## 2차 선행 시험 준비

1차 기준 b1017f39e1bace2e0f8e76a9f49cd16440d1f377에서 [PRE01 준비](pre01/README.md)를 별도 배정했다. V는 원료 검증, O는 독립 관측 대조, P는 실제 세션에서 수집할 권한·복원 기록 대조를 맡는다. 세 갈래는 병렬이며 제품과 분리한다. 통합 담당이 공통 형식과 교차 시험, 저장소 밖 임시 실측을 맡는다. 준비 검사 성공만으로 아래 4항의 배정 조건이 충족되지 않는다.

## U7 사용자 결정에 따른 1차 실행 범위

PRE01 환경 미충족 후 사용자가 “사진·공통 입력창·주제 UI·금융을 먼저 구현하고, 개발실 실행 연동은 격리 시험 후 진행”을 선택했다. 아래 v3 원안의 전체 배정 중단 조건은 개발실 실행 범위에 유지한다. 이번 재검토와 시작 지시 후에는 다음 순서로만 진행한다.

1. 기준 변경과 중첩을 다시 확인한다. 통합 담당이 U5 금융 부분과 U6에 한정해 계약·예제만 수정하고 개인정보 및 예제 검사를 통과한 별도 contract: 커밋을 만든다. 기존 타 작업 문서의 개인정보 검출은 수정하거나 검사 예외를 추가하지 않는다. 필요하면 동일 기준의 독립 작업 트리에서 이번 범위만 검사·커밋한다. 개발실 API·저장·실행·권한·패키징 변경은 제외한다.
2. 통합 담당은 아래 v3의 TopicRowData·TopicSelection·TopicSplit과 ComposerBindings, 금융 요청·응답 예제 및 H/I 공통 트랜잭션 경계를 먼저 고정한다. A/B/C/H/I는 독립 병렬 작업, J는 B 직후 시작한다. C는 공통 선언을 구현하고 J는 공통 선언만 소비한다. 통합 담당은 C와 J 모두 완료 후 금융 최상위 화면에서 조립하고 사진 표시·호출자·금융 라우팅을 통합한다. 실행 연동이 없는 개발실 모의 기능을 제품에 추가하지 않는다.
3. 아래 공통 검사와 [1차 수락 범위](acceptance.md)를 적용한다. 개인정보·계약 예제·기존 시험과 이관 복구 및 동시성 시험을 생략하지 않는다. 이 단계의 결과와 전체 미완료 항목을 구분해 기록한다. 커밋 이후 실제 사용자 승인 전 푸시 금지.
4. 2차 D/E/F/G/K 및 관련 공유 파일은 이번 배정에서 제외한다. 독립 관측 가능한 일회용 VM을 마련해 PRE01 전체를 통과하고 별도 배정 계획 검토와 시작 지시를 거친 뒤 개발실 연결 계약과 제품 변경을 진행한다. 기존 이미지 승인과 AT05-PKG 및 독립 검증 요건을 유지한다.

## 공통 인터페이스와 단계별 검증

[AC별 담당·시험](acceptance.md) 및 [권위와 수명](design.md)을 적용한다. 모두 동일한 고위험 변경으로 관리한다. 시안 및 AT 명세는 구현자가 고치지 않는다.

통합 담당이 공유 파일에 다음 자료형과 인터페이스를 먼저 고정한다. 갈래 조합 전까지도 소비자가 실제 타입으로 컴파일하도록 공통 선언과 어댑터 주입점을 제공한다.
   - Terminal/Views/TopicWorkspaceContracts.swift의 TopicRowData는 id, title, preview, completed, busy를 담고 TopicSelection은 목록·선택 ID·검색·필터와 선택/생성/완료 콜백을 가진다. TopicSplit은 좌측·목록·채팅 뷰와 경계 너비 바인딩 두 개를 받는다. C가 실제 구현하며 E/J는 선언된 입력만 공급한다. C의 분할 구현은 통합 담당이 양쪽 최상위 화면에 조립한다.
   - Terminal/Views/ComposerContracts.swift의 ComposerBindings는 초안, 모델·추론·권한별 허용 옵션과 선택, 첨부·전송·중단·압축 콜백, nullable 사용률 및 비활성 이유를 제공한다. B가 SharedComposer를 구현하며 E/J는 B 선행 후 각 환경의 바인딩만 연결한다.
   - Studio/Shared/DevelopmentContracts.swift에 StudioSessionClient의 create/status/send/compact/control과 PushReviewClient의 prepare/recheck, 사용자 확인 전용 경계를 정의한다. HejoCore가 job_id, request_id, revision, 담당·수혜자·상태·허용 능력 DTO 및 HTTP를 소유한다. D의 호스트 어댑터는 G가 판정한 명령만 처리한다. K는 허용된 일회 실행 요청과 검증된 결과만 주고받는다. 불명·실패 시 자동 재전송하지 않는다.
   - H가 금융 주제·revision과 거래 잠금의 소유자다. I는 전달받은 동일 트랜잭션 state에 대해서만 제안/확인/취소를 처리하며 별도 DB 잠금을 만들지 않는다. 통합 담당이 finance.py에서 분기하고 H의 승인된 계약 검증기를 거친다. J는 계약 예제에 맞춘 HejoCore 자료형만 사용한다.
통합 담당이 임시 환경에서 HejoCore와 HejoApp의 swift test, 플러그인 pytest 및 해당 단계 수락 시험과 자동 경합 시험을 수행한다. 2차 통합 시 격리 헬퍼 시험 및 AT05-PKG를 포함해 전체 AT01–09를 검증한다. 기존 선행 시험은 신규 결과로 계상하지 않는다. bash scripts/check-private.sh --self-test, bash scripts/check-private.sh, python3 -I scripts/check-examples.py 및 공개 푸시 전 bash scripts/check-private.sh --history를 수행한다. 각 결과에 커밋·명령·종료 코드·관측·비식별 근거·미실행을 남긴다. 커밋 범위 대조 후 호스트 승인 절차만 사용한다.

## 2차 시험과 배포 책임

G는 plugin/tests/studio/의 test_tool_relay.py, test_bundle.py, test_development.py와 기존 등록 회귀를 맡는다. 통합 담당은 apps/macos/HejoCore/Tests/HejoCoreTests/StudioDevelopmentClientTests.swift에서 요청 직렬화, 응답 복원, 권한 거절 및 중복 재시도 방지를 검증한다. 경합 시험의 소유자는 [시험 대응표](acceptance.md)를 따른다.

K는 scripts/studio/isolation의 준비 문서·제작기·실행기·관측기·시험과 앱의 개발 VM 검증을 함께 변경한다. 통합 담당은 scripts/package의 서명 전 승인 검사, 배포 묶음 생성·설치·복구와 시험을 맡는다. [이미지 공급 절차](design.md) 순서대로 독립 승인 후 AT05-PKG를 수행한다. 승인 누락이나 실패를 환경 예외로 통과시키지 않는다.
