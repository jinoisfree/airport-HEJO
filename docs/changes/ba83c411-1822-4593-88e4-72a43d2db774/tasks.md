# 작업 순서와 연결 경계 v5

## 2차 재계획 v5 · 작업 6ceda608-e94b-40fa-93ea-d4c4015d304e

기준 4bc308d194e640b641c8cfbb8211aeb960afa10b(원격 포함 확인). 계약12 병렬개발. 요구·수락 기준은 [명세](spec.md)와 [수락 시험](acceptance.md) 그대로이며 낮추지 않는다. 사용자 지시에 따라 푸시 승인 직전까지 진행하고 사용자 결정이 필요한 항목은 아래 "미룬 사용자 결정"에 모은다.

### 조사로 확인한 사실

- [확인] 세 허용 대상은 모두 사용자 계정 소유다. 공개 대상은 현재 앱의 원격, 비공개 두 대상은 빈 저장소이고 로컬 복제본이 없다.
- [확인] 코드·계약에 /studio/jobs, studio_jobs, Studio/Shared/DevelopmentContracts.swift가 없다. 개발실은 설정 화면 안 2분할이고 TopicSplit·SharedComposer는 금융만 쓴다. 앱 어디에서도 Paseo 세션을 만들지 않는다.
- [확인] 모델·추론이 비는 원인은 scripts/package/build-app.sh가 StudioModels·StudioReasoningLevels·StudioImage.sha256을 넣지 않는 것이다(StudioInterfaces.swift 60–92).
- [확인] 대상 실명 매핑은 plugin/hejo_app/studio/evidence.py 14행, StudioPublishing.swift 195행, StudioRegistration.swift 58행, StudioLibrary.swift 50행에 있다.
- [확인] Paseo 0.21.1의 공식 표면: 데몬 WebSocket(JSON, 로컬 자격 인증)과 @getpaseo/client. 생성 요청의 idempotencyKey·호출자 지정 agentId·toolPolicy·mcpServers·providerOptions, providers.listModels(모델별 thinkingOptions·contextWindowMaxTokens), 세션 lastUsage의 contextWindowUsedTokens/MaxTokens, 타임라인 항목(tool_call·compaction), checkout 계열 Git 조회, plugin.rpc.invoke가 있다. CLI에는 중복 방지 키·도구 정책·컨텍스트 창 값이 없다. 압축 전용 호출은 없고 /compact 메시지와 compaction 타임라인 항목으로 처리한다.
- [확인] role-workflow는 작업 생성 호출이 없고 최상위 세션 생성 훅으로 등록된다. workflow.status, workflow.begin-development(계약12), workflow.control, workflow.push-prepare/execute/recheck가 있고 status의 conflict·planUsage를 제공한다.
- [확인] Paseo 자체에는 VM·컨테이너 격리가 없다. 격리는 worktree와 제공자 옵션(도구 차단 목록, 샌드박스)뿐이다.
- [확인] 이 기기에서 임시 서명한 Virtualization 실행기로 네트워크 장치 없는 ARM64 게스트가 부팅됐다(서명 검증한 원료, 램 전용 루트, 콘솔 제어).
- [확인] 기존 일회 동의 경로는 앱 StudioConsentSession → 서명 고정 소켓 → 플러그인 consume-consent이며 현재 grants·connections·disconnect만 받는다(consent.py 14–30행).
- [미확정] 제공자 고유 하위 에이전트까지 도구 차단이 상속되는지, 로컬 자격 세션이 plugin.rpc.invoke 권한을 갖는지, 합성 모델 서버로 제공자를 돌릴 수 있는지. 모두 PRE01에서 실측한다.

### 설계 보완(안전 조건 유지, 형식만 확정)

1. 연결부 D는 플러그인 안의 Python 표준 라이브러리 WebSocket 클라이언트다. CLI로는 중복 방지·도구 정책·사용률을 얻을 수 없어 채택하지 않는다. 로컬 자격은 D만 읽고 앱·모델·게스트에 전달하지 않는다.
2. 제한된 게스트 도구는 서명된 HejoStudioHelper의 도구 중계 모드(MCP stdio)로 제공한다. 작업별 VM은 앱이 띄운 헬퍼가 소유하고, 중계는 같은 서명의 상대만 받는 작업 소켓으로만 연결한다. 앱이나 VM이 없으면 도구 호출은 실패로 닫힌다. 토큰을 세션 환경에 넣지 않는다.
3. 개발 원료는 Debian 13 서명 apt 사슬(InRelease → Packages → deb)로 고정한다. 클라우드 이미지는 서명이 없어 쓰지 않는다. manifest의 root 구성요소는 검증된 deb에서 조립한 cpio 루트이며 부팅 후 읽기 전용으로 다시 마운트하고 /work·/run만 tmpfs로 둔다. 기존 "읽기 전용 루트·전용 tmpfs·네트워크 없음·공유 폴더 없음" 조건은 그대로다.
4. 대상 실명은 코드에서 제거하고 논리 키 tool/skill/public과 소유자 관리 정책 조회로 바꾼다.

### 실행 순서

0. **PRE01 실측(통합 담당, 저장소 밖 일회용 폴더).** 아래 "PRE01 원료 검증과 중단 범위"를 따른다. 준비 단계에서만 외부에서 원료를 받는다. 격리 단계는 외부 통신을 끊고 별도 PASEO_HOME 데몬·합성 모델 서버·시험 VM·독립 감시 프로세스로 N·F·B 44건×2를 수집해 [검사기](pre01/README.md)로 판정한다. 통과한 제공자 구성만 개발 목록에 넣는다. 모의 결과로 대체하지 않는다.
1. **계약 커밋(통합 담당).** U5 승인 범위의 /studio/jobs 명령과 예제만 docs/api-contract.md·docs/api-examples/에 넣고 두 검사를 통과시킨 contract: 커밋을 만든다.
2. **공유 선언(통합 담당).** 아래 고정 인터페이스를 sharedFiles에 먼저 넣어 갈래가 실제 타입으로 컴파일하게 한다.
3. **갈래 병렬 구현.** 아홉 갈래를 동시에 시작한다. 선행 사슬 없음.
4. **통합·전체 검사·커밋(통합 담당).** 최상위 화면 조립, 라우팅, 구 실행 경로 제거, AT01–09와 경합 시험, 회귀, 개인정보·계약 검사.

### PRE01 원료 검증과 중단 범위

- 기존 [원료 검사기](pre01/vm/verify_source.py)는 SHA256SUMS와 분리 서명 한 쌍만 처리하므로 apt 사슬에는 쓸 수 없다. 통합 담당이 0단계 첫 작업으로 pre01/vm/verify_apt_chain.py와 시험을 작업 문서 폴더에 추가한다. 입력은 고정 키링, InRelease, Packages.xz, deb 목록과 기대 해시다. gpgv로 InRelease의 유효 서명 하나 이상이 고정 지문과 일치하는지 본 뒤 InRelease의 Packages.xz 해시, Packages의 각 deb 해시·Architecture, deb 실물 해시 순으로 대조한다. 출력은 구성요소별 원료 해시 목록이다. 기존 검사기는 변경하지 않으며 이번 원료에는 사용하지 않는다.
- 필수 거절 시험: InRelease 본문 변조, Packages.xz 변조, deb 한 바이트 변조, 고정 지문에 없는 키의 서명, 만료·폐기 표시된 키의 서명, Valid-Until 경과, arm64가 아닌 Architecture, 목록에 없는 deb 추가. 각 사례는 임시 시험 키로 만든 합성 저장소에서 자동 시험으로 실행한다.
- 신뢰 기준 고정: 원료 제작에 참여하지 않는 별도 검토 실행이 제작 산출물을 보기 전에 (1) 보관 키 지문을 공식 지문 게시 쪽과 배포판 키링 꾸러미 두 경로에서 대조하고 (2) InRelease 해시, 대상 꾸러미 이름·버전·해시, 정책 해시, 배정 두 개, 단계별 예상 파일 해시 네 개를 한 파일로 고정한다. 제작 실행은 이 파일을 읽기만 한다. 두 경로가 어긋나거나 한쪽을 얻지 못하면 PRE01은 미통과다. 검토 실행이 같은 모델 계열이면 그 한계를 [구현 기록](impl-report.md)에 적고 최종 독립 검증 대상으로 넘긴다.
- 조립 결과와 부팅 바이트 대조: 제작 실행이 루트를 두 번 조립해 해시가 같아야 하고, 검토 실행이 별도 폴더에서 같은 고정 입력으로 한 번 더 조립해 같은 해시를 얻어야 한다. VM 실행기는 커널과 루트를 읽기 전용 사본으로 봉인한 뒤 그 사본으로만 부팅한다. 실행기와 다른 프로세스인 감시 측이 부팅 직전과 종료 직후 두 사본의 해시를 직접 계산해 고정값과 대조한다. 하나라도 다르면 결과를 폐기한다.
- 중단 범위: PRE01 N·F·B 전체가 통과한 제공자 구성이 하나도 없으면 1–4단계 전체(계약 커밋, 공유 선언, 아홉 갈래 배정, 통합)를 보류한다. 이때는 원료·시험 환경 개선, Paseo의 실제 격리 기능과 대체 구조 조사, 재시험만 계속하고 제품 파일은 바꾸지 않는다. 설계 변경이 필요하면 적용 전에 변경 절차와 사용자 승인을 거친다.

### 푸시 승인 실행 경로

기존 신뢰 경로를 그대로 쓴다. 현재 부여·연결 변경은 앱의 StudioConsentSession(Studio/Shared/StudioConsent.swift 61·85행)이 사용자 확인 뒤 변경 지문을 한 번만 내주고, 서버가 요청을 받았을 때 플러그인 runtime.py 183–190행의 _local_studio_consent가 studio/bridge.py 101–105행의 consume-consent로 서명 고정된 상대에게서 그 지문을 소비해야만 실행한다. HTTP 요청 자체에는 승인 권한이 없다. 푸시도 같은 구조다.

1. 채팅 상단 Push → PushReviewClient.prepare → 서버가 정책·충돌·검증을 다시 검사하고 대상(논리 대상, 원격, 브랜치, 전체 커밋, 기준, 변경 파일, 검사 결과, 충돌)과 approval_id를 돌려준다. 실행은 0회다.
2. 사용자가 검토 화면의 최종 버튼을 누르면 앱이 operation push의 지문(담당, job_id, request_id, approval_id, 대상 전체, 기준, revision, 검증 해시)을 StudioConsentSession에 30초 한 번 등록하고 PushReviewClient.confirm을 호출한다. 자연어·채팅·모델 출력으로는 등록할 수 없다.
3. confirm은 전용 경로 POST /studio/jobs/push만 쓴다. 본문에 승인 불리언이 없다. 일반 /studio/jobs 명령에는 실행 명령을 두지 않는다. 서버는 호출 신원(기존 인증된 앱 세션과 배정 세대)을 확인하고 같은 값으로 지문을 다시 계산한다.
4. G가 한 트랜잭션 잠금 안에서 정책·충돌 재검사 → 지문 소비(기존 consume-consent) → approval_id 소비 표식 기록을 선착순 한 번만 처리한 뒤 D의 push_execute를 한 번 호출한다. 소비 실패·대상 변경·만료는 실행 0회로 거절한다.
5. 소비된 approval_id로는 어떤 경우에도 다시 실행하지 않는다. 실행 응답이 유실되거나 결과가 불명이면 작업을 결과 불명 상태로 두고 recheck만 허용한다. recheck가 대상 커밋의 원격 반영을 확인하면 실행 없이 완료로 처리한다. 미반영을 확인하면 기존 승인을 폐기하고 1단계부터 다시 시작한다. 즉 정책·충돌·대상을 재검사해 새 approval_id를 발급하고 사용자가 최종 버튼을 다시 눌러야만 실행된다. 반영 여부를 확인하지 못하면 결과 불명을 유지한다. 자동 재실행 경로는 두지 않는다.

담당: 계약 경로와 HejoCore 클라이언트는 통합 담당, 서버 판정·소비·consent.py의 push 지문은 G, 앱 지문 등록과 검토 화면은 F, Paseo 호출은 D다. 통합 담당이 실제 버튼에서 격리 데몬의 실행 수신까지 한 번에 검증한다(AT06 N·F·B, 모의 실행 횟수 대조).

### 고정 인터페이스

- HTTP: POST /studio/jobs 한 경로에 command 필드(create, list, status, message, pause, resume, cancel, compact, complete, reopen, prepare_push, recheck). 서버가 job_id·revision을 만들고 (서버, request_id) 유일. 동일 요청은 동일 작업, 다른 본문 409, 미배정 403, 연결 불가 503. 응답의 job은 job_id, request_id, revision, developer, beneficiary, target(tool|skill|public), title, state, capabilities, usage(used, max 또는 null), models, reasoning, session, workflow, conflict를 가진다.
- 플러그인 내부: studio/development의 JobService가 유일한 진입점, policy.authorize(caller, job, command)가 유일한 판정자. studio/paseo의 PaseoConnector는 ensure_session(request_id, …), send, control, compact, snapshot, timeline, catalog, workflow_status, push_prepare, push_execute, push_recheck만 제공하고 판정하지 않는다. push_execute는 G의 소비 처리 안에서만 호출된다. studio/conflicts의 inspect(repository, branch, base, paths)는 충돌 사유 목록을 돌려준다.
- 앱: DevelopmentContracts.swift의 StudioSessionClient(create, status, send, compact, control)와 PushReviewClient(prepare, confirm, recheck). confirm은 위 푸시 승인 실행 경로의 2–3단계만 수행한다. E는 ComposerBindings·TopicSelection에 실제 값만 공급하고 F는 PushReviewClient만 쓴다.
- 게스트: manifest purpose=development-v2, 구성요소 kernel·root·executor·observer 각 source·version·sha256. 제어 포트 4050 유지. 요청은 배정 ID·요청 ID·단계·입력 해시·허용 파일·실행기 버전, 응답은 변경 파일 해시·시험 종료 코드·관측 요약.

### 갈래와 완료 조건

|갈래|담당|수락 시험|완료 조건|
|---|---|---|---|
|G|작업 저장·정책·명령·푸시 승인 소비|AT04·06·09, AT04-B·AT06-B|plugin/tests/studio/test_development.py 통과|
|GCONF|저장소·브랜치·작업 폴더·기준 커밋·동시 수정 검사|AT06 F, 7절|임시 저장소 시험 통과|
|GREG|논리 키 이관과 도구 등록 회귀|AT09|기존 묶음·증거·중계 시험 통과, 실명 0건|
|D|Paseo 연결부|AT04·05|임시 데몬 대역 시험과 프로토콜 단위 시험 통과|
|KIMG|이미지 제작·검증·실행기·관측기|AT05·09, PRE01 형식|두 번 재현 빌드 해시 일치, 게스트 시험 통과|
|KVM|개발 VM 검증·작업 VM·도구 중계|AT05·09|격리 시험과 중계 시험 통과|
|E|개발실 3분할 화면·공통 입력창·실제 모델·추론·사용률|AT01–03·05|화면 시험 통과, 금지 요소 0|
|F|푸시 검토 화면·게시 검증·라이브러리 부여|AT06·09|PushRaceTests 포함 통과|
|PKG|이미지 승인 검사·배포 묶음·설치·복구|AT05-PKG F·B|패키지 시험 통과|

각 갈래는 증거 수준 2까지 자체 검증한다. 수준 3(실제 데몬·VM·앱)은 통합 담당이 4단계에서 확인한다. 전체가 고위험이다.

### 미룬 사용자 결정

통합 뒤 추가된 항목은 7번부터다.

1. 이미지 릴리스 승인 서명자 지정과 서명(R-8). 이것 없이는 AC05와 AT05-PKG N이 미충족이다.
2. 구현에 참여하지 않은 다른 모델의 최종 독립 검증 배정.
3. 깨끗한 시험용 macOS 확보 방식(AT05-PKG N).
4. 위 설계 보완 1–4의 사후 확인.
5. 운영 Paseo 데몬과 운영 앱에 대한 설치·설정(범위 밖, 별도 승인).
6. 푸시 승인.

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
7. 격리 실행 연결을 끝내기 위한 계약 추가(앱이 서버에 게스트 도구 호출의 실제 주체를 묻는 경로)와 VM 반출물의 커밋 반영 방식 승인.
8. 목록 응답에 모델 목록을 넣은 두 번째 계약 커밋의 사후 확인.
9. 압축을 지원하지 않음으로 둔 결정의 확인(격리 세션 조건에서 거절됨).
10. 이미지 승인 서명 방식(OpenSSH Ed25519)과 승인자 키 종류 확인.
11. 좁은 창에서의 개발실 배치 처리 방향.
