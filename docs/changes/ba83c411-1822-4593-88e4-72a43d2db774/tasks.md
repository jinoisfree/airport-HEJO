# 작업 순서와 연결 경계 v10

## 7차 계획 v10 · U13 HEJO와 Paseo 앱을 오가는 개발의 유기적 연결

기준 bd5d8fa(원격 포함 확인). 사용자 지시 U13.

### 확인한 사실(코드)

- [확인] HEJO status의 Paseo 항목은 그 세션의 데몬 기록을 읽으므로 Paseo 앱에서 친 메시지·도구 실행·카드도 이미 HEJO 타임라인에 나온다. 흐름 카드(시작 선택·질문·검토)는 플러그인 상태를 읽으므로 Paseo 앱에서 누른 결과도 반영된다.
- [확인] 빠진 것: (1) 메시지 출처 구분이 없다(HEJO가 보낸 것은 메시지 id가 hejo- 로 시작, 플러그인 자동 지시와 Paseo 앱 사용자 입력은 구분 안 됨). (2) 팀장 relay에 Paseo 앱 쪽 행동이 없다. (3) Paseo 앱에서 플러그인 푸시를 하면 HEJO 작업은 HEJO 승인 기록이 없어 완료·푸시됨으로 바뀌지 않는다.

### 실측(2026-12-15, 격리 Paseo 0.21.1 데몬·role-workflow 사본·합성 모델)

- [실측] user_message 기록 항목은 type, text, clientMessageId, messageId만 가진다. 보낸 곳 정보는 없다. HEJO가 보낸 것은 id가 `hejo-`, Paseo 앱처럼 직접 보낸 것과 플러그인 단독개발 시작 지시는 둘 다 임의 uuid였다. workflow.status에도 전달 id는 나오지 않는다.
- [확인] role-workflow 소스는 "Messages this plugin delivers start with the flow id"(`작업 ID:`)로 사람 글과 자기 지시를 가르고, 시작 지시(단독·병렬·교차 머리말)와 `role-workflow-…` 메시지 id가 예외다. 그래서 판별은 id 접두와 정해진 머리말로 한다(계약에 추정 규칙임을 적음).

### 설계

1. 출처: Paseo 항목 중 user_message에 origin(hejo, paseo, workflow) 추가. hejo = HEJO가 보낸 메시지 id, workflow = role-workflow 자동 지시(실측으로 판별 규칙 확정: 플러그인 메시지의 표식·형식), paseo = 그 밖(Paseo 앱 등 사용자 직접 입력). 다른 항목은 null.
2. 팀장 relay 추가 사건: Paseo 앱에서 직접 보낸 지시(앞부분 요약), Paseo 앱에서 시작 선택·질문 답·검토 선택(HEJO 명령 기록에 없는 상태 변화), Paseo 앱에서 푸시됨. 팀장은 사용자에게 "Paseo에서 ○○하셨네요"처럼 이어서 설명한다.
3. 바깥 푸시 맞추기: flow의 플러그인 푸시 기록이 pushed이고 HEJO가 실행하지 않은 경우 작업을 완료·push_state pushed로 바꾸고(실행하지 않음, 읽기만) attention을 비운다. 사건 키로 한 번만.
4. 앱: origin paseo 메시지에 "Paseo 앱에서" 표시, lead 작업에서는 Paseo 앱 사용자 지시를 접지 않고 보인다. workflow 자동 지시는 접힌 줄.
5. 하지 않는 것: HEJO 밖에서 새로 만든 Paseo 세션을 자동으로 HEJO 작업으로 들이기(사용자 요청 범위 밖, 필요하면 다음 단계), Paseo 앱 쪽 수정.

### 갈래

- S 서버: plugin/hejo_app/studio/development, plugin/hejo_app/studio/paseo, 관련 시험(test_development*.py, tests/studio/paseo). 출처 판별(격리 데몬 실측 포함), relay 사건, 바깥 푸시 맞추기.
- A 앱: Studio/Workspace(+ 시험). 출처 표시와 lead 작업의 Paseo 앱 지시 표시.
- 통합 담당: 계약(origin, relay 사건 문구, 바깥 푸시 규칙)·예시, HejoCore origin 필드, 실측(Paseo 클라이언트로 직접 메시지·카드·푸시를 보낸 뒤 HEJO status·relay 확인), 커밋.

### v10 후속 · 알려진 문제와 독립 검증 반영(7cb091d 푸시 뒤)

- [실측] HejoApp 전체 시험 실패 원인: 이전 통과 실행은 순차(묶음 시간 합 = 전체 227초), 지금은 병렬(합 2454초, 전체 38초). 병렬일 때 펫 시트 디코딩(SpriteAtlas, 칸마다 시트 전체를 다시 풂 약 2초)과 동기 렌더 시험이 메인 스레드를 이어서 잡아 약 11초 막혔고, 메인 액터·실제 시각에 기대던 시간 민감 시험이 실패했다. 수정: 시트를 한 번만 풂(펫 생성 2초 → 약 0.03초), 소켓 입출력은 먼저 시도하고 기다릴 때만 시한 확인(StudioToolRelay·StudioJobGuest·StudioConsentEndpoint), 시험은 주입 시계·통로 비우기 스레드·SIGPIPE 방지·직렬 묶음·키 창 대기. 전체 swift test 2회 연속 통과(1348, 알려진 이슈 2).
- [독립 검증] 구현에 참여하지 않은 모델(Fable)이 7cb091d를 읽기 전용으로 검증. 푸시 승인 경계·인증정보 비노출 통과, 보통 6·낮음 7 지적. 반영: timeline seq·사건 키 안정화(작업별 순번표), 경로 가림을 글 안 모든 절대 경로로(팀장 도구), 발주 실패 뒤 재발주 허용, 완료·실패 알림 키에서 revision 제거, 외부 호출을 쓰기 트랜잭션 밖으로(동의 소비는 원자성 때문에 안에 유지), 결정 기록 실패 시 되돌림, job_id 형식 422·잠금 누수, 바깥 푸시 대상 일치 확인, paused면 Paseo 전송 409, 질문 짝짓기를 tool_use_id로 정확히, 팀장 메시지 origin lead(`hejo-lead-`)와 앱 "팀장 → Paseo" 말풍선, relays 상한 재알림 방지, 재시작 직후에도 relay 주기 동작, 팀장 read에 origin 유지. 질문·검토가 HEJO 밖에서 끝났을 때 사용자 선택이 확인될 때만 "Paseo 앱에서 …", 아니면 중립 문구.
- [사용자 결정 U14] 팀장 tell 간접 대행: "결정 대기 중 차단". attention(start·question·review·push)·paused·읽기 실패면 tell 거절(팀장에게 사유 안내), 사용자 HEJO 직접 지시는 허용. 격리 데몬 실측에서 시작 카드 대기 중 tell 거절 확인.
- [독립 재검증 @6f8e111] 13건 중 9 해결·3 부분 해결·1(지적 6) 사용자 결정. 새 문제 A(응답 유실 뒤 재발주 시 작업·세션 어긋남, 보통)·B(팀장 도구 경로 가림 누락 형태, 낮음)와 부분 해결 2·4 반영: 발주 되돌림은 확정 실패(연결 전·거절)만, 불명은 같은 본문 재시도만·기존 세션이면 already_ordered; 실패 알림 키는 실패 진입 횟수; 대상 정책이 없어도 status 경로 가림; 팀장 도구 경로 가림(한글·콜론 인접, 공백 든 홈 경로, 스킴 없는 저장소 주소, URL 인코딩). (해소, a55ffea 푸시 뒤) 연결부가 연결·인사 단계 실패에 phase connect 표지를 달아(요청을 하나도 보내지 않음) 코드가 timeout·unavailable이어도 확정 실패로 보고 고친 요청서 재발주를 받는다. 격리 데몬 실측: 닿지 않는 데몬으로 발주 실패 → 고친 요청서·제목으로 재발주 → 세션 첫 메시지가 고친 요청서(origin lead).
- [실측 2026-12-15, 격리 Paseo 0.21.1] 질문(AskUserQuestion) 기록 모양: 대기 중 pendingPermissions의 metadata.toolUseId가 기록 tool_call의 callId와 같고 상태는 running, 답하면 completed, 닫으면(deny) failed다. 그래서 "Paseo 앱에서 질문에 답했어요"(completed)와 "질문이 닫혔어요"(그 밖) 판별은 실제 기록과 맞는다. 검토 판별은 플러그인의 사유 문장에 기대므로 문구가 바뀌면 중립 문구("검토 단계가 넘어갔어요")로 떨어진다(틀린 주장은 하지 않는다).

### 0.3.0 운영 뒤 후속(2026-12-15, 사용자 "작동한다" 확인 뒤)

- [운영 원인] 서버에서 게이트웨이를 다시 켠 뒤 웹 서비스 안 플러그인이 옛 연결을 붙잡아 /studio/jobs가 503(hermes_unavailable). 웹 서비스 재시작으로만 풀렸다. 수정(hermes_gateway.py): 보내기 실패·응답 시간 초과·소켓 닫힘·Hermes 재시작 거절(runtime_draining·runtime_retired)이면 연결을 버리고 다음 호출이 새 티켓으로 다시 연다. 세션에 묶이지 않은 요청은 접수 안 된 경우만 새 연결로 한 번 재전송. 열기 실패는 상태로 남기지 않고 다시 시도하되 동시에 기다리던 호출은 같은 실패를 받는다. 열기 확인 요청 대기 120초 → 15초. 가짜 게이트웨이 시험 6장면(test_gateway_reconnect.py). 실제 Hermes 재시작 실측은 안 함(check-compat.sh는 게이트웨이 안에서 플러그인이 돌아 운영 구성을 재현 못 함, 검사기 확장은 사용자 승인 필요).
- 남은 위험: 턴 도중 요청 없이 이벤트만 기다릴 때 옛 연결이 핑에는 답하고 이벤트를 주지 않으면 이번 수정으로 잡히지 않는다.
- [화면] 주제·초안을 고르지 않았을 때 모델 칩 "주제 먼저 선택", 추론 칩 "—", 입력창 안내 "왼쪽에서 주제를 고르거나 + New Project로 시작하세요." 주제를 골랐는데 모델 목록이 없을 때만 "모델 없음".
- [시험 찌꺼기] 시험 UserDefaults 묶음이 removePersistentDomain 뒤에도 cfprefsd가 빈 plist를 ~/Library/Preferences에 다시 써서 5만 개 넘게 쌓였다. 시험 묶음 이름을 임시 폴더 안 절대 경로로 바꾸고(TestDefaults.swift) 정리 때 폴더째 지운다. HejoApp 전체 시험 뒤 hejo.test plist 0개.

### 그다음(최종 완료 조건 중 남은 것)

구현에 참여하지 않은 다른 모델의 독립 검증, 사용자의 실제 앱 조작 확인, 릴리스 서명(사용자 권한).

# 작업 순서와 연결 경계 v9

## 6차 계획 v9 · U11·U12 개발팀장(개발 담당 에이전트)이 개발실 채팅에서 Paseo에 외주

기준 b198c02(원격 포함 확인). 사용자 결정: U11(개발 담당 에이전트가 Paseo 세션에 외주), U12(역할 11가지 전부, 모든 진행을 개발실 채팅 안에서), 팀장 생성은 "둘 다 가능"(HEJO가 새로 고용 권장, 기존 직원 지정도 가능), 화면은 "한 채팅에 섞어 보기".

### 확인한 사실

- [확인] 플러그인은 공개 PluginContext.register_tool로 Hermes 도구를 이미 등록한다(plugin/__init__.py, hejo_studio; 핸들러가 session_id·profile_name으로 신원 대조). 같은 방식으로 새 툴셋 hejo_devroom을 등록할 수 있다.
- [확인] Hermes 프로필 생성 profiles.create는 이미 승인된 게이트웨이 표면이고 HEJO에는 고용(GET /hire/templates, POST /hire, 템플릿 5개)과 툴셋 켜기(PUT /agents/{profile}/toolsets/{name})가 있다. 새 Hermes 경계는 필요 없다.
- [확인] 일반 대화 경로(ServiceChat: 서버 관리 프로젝트 "AI 개발실 대화"의 주제 열기·전송·중단·메시지 읽기)가 v8의 chat 모드에 있다. 팀장 대화는 이 경로를 그대로 쓴다.
- [확인] v8 /studio/jobs의 paseo 작업(흐름 카드·질문·푸시)은 그대로 팀장 작업의 Paseo 쪽이 된다.

### 설계

1. 팀장 지정: 고용 템플릿 dev_lead("개발팀장", 툴셋 hejo_devroom) 추가 → 기존 POST /hire로 새로 만든다. 기존 직원 지정은 /studio/jobs 명령 lead_set {request_id, profile}(그 프로필에 hejo_devroom 켜기, 서버당 한 명). lead 명령은 {lead: {profile, display_name} | null}. list 응답에 lead를 더한다. 팀장이 없으면 개발실은 v8 그대로(Paseo 직접)다.
2. 팀장 작업(job.mode lead): 팀장이 있을 때 create는 팀장과의 대화 주제를 만들고 prompt를 팀장에게 보낸다(Paseo 세션은 아직 없음). message의 선택 필드 to(lead 기본, paseo는 세션이 있을 때 Paseo에 직접). 첫 전달에는 팀장 역할 안내(규칙: 승인·진행 방식 선택·질문 답·푸시는 사용자가 카드로, 도구로 대행 금지, 쉬운 한국어, 원문 대신 요약)를 붙인다.
3. 팀장 도구 hejo_devroom(하나의 도구, op로 구분). 신원: 호출 프로필 = 지정 팀장이고 Hermes 세션 = 살아 있는 lead 작업의 팀장 대화 세션일 때만(그 작업에만 작용). op: order(제목·대상 tool/skill/public·수혜 직원·요청서·선택 모델/추론 → 그 작업의 Paseo 세션을 한 번 만든다), status(상태·흐름·대기 질문·최근 보고·변경 파일·푸시 준비 여부 요약), read(최근 Paseo 기록 요약), tell(Paseo 세션에 메시지; 질문 카드·시작 선택·푸시는 못 함), recommend(진행 방식·모델 추천과 이유 → 시작 카드에 표시·미리 선택, 누르는 것은 사용자), library(라이브러리·부여 현황과 진행 중 작업 → 중복 확인), history(지난 작업 이력), propose(grant: 등록·부여 제안 카드, trial: 수혜 직원에게 시험 과제 제안 카드). 실행·승인·푸시 op는 없다.
4. 팀장 알림(relay): 서버 감시(런타임 5초 주기)가 lead 작업의 사건을 팀장 대화에 한 번씩 보낸다: 시작 카드 도착, 새 질문, 새 보고, 계획 검토 대기, 푸시 준비됨, 실패·완료·푸시됨, 시험 과제 답. 같은 사건은 한 번(사건 키). 팀장이 그것을 사용자에게 쉬운 말로 설명·추천한다.
5. 타임라인 합치기: 항목에 at(시각)을 더하고 팀장 대화 메시지(kind lead_message, actor user·lead)·relay(kind relay, 작은 줄)·Paseo 항목(v8 그대로, 앱은 Paseo 메시지를 접어서 보이고 펼치면 원문)·제안 카드(card.kind proposal)를 시각순으로 합친다.
6. 제안 처리: proposal 명령 {request_id, job_id, revision, proposal_id, action accept|dismiss}. trial accept는 서버가 수혜 직원과의 대화로 과제를 보내고 답을 relay로 팀장에게 넘긴다. grant accept는 앱이 기존 라이브러리 등록·부여 확인 화면(일회 동의)을 개발실 채팅 안 시트로 연다(서버 명령으로 부여하지 않는다).
7. 주의 필요(attention): job.attention = start, question, review, push 중 하나 또는 null. 앱은 바뀔 때 macOS 알림과 펫 표시를 낸다(개발실 해당 주제를 보고 있으면 생략).
8. 일반 채팅에서 발주(아이디어 10): 일반 채팅 직원 메시지의 "개발실에 맡기기" 동작이 그 글을 인용해 팀장 작업을 만든다(다른 직원에게 도구를 주지 않는다).
9. 하지 않는 것: 팀장이 시작 선택·질문 답·검토 선택·푸시·부여를 대행하는 경로, Hermes 본체 수정, 실제 ~/.hermes·운영 Paseo 데몬 사용.

### 갈래(동시 시작, 공유 경계는 통합 담당이 먼저 고정)

- L 서버 팀장 흐름: plugin/hejo_app/studio/development, plugin/hejo_app/studio/paseo(타임라인 at), 해당 시험. lead·lead_set·proposal 명령, lead 작업 생성·전송(to), 타임라인 합치기, relay 감시 tick, attention, JobService 팀장 경계 함수(아래).
- T 팀장 도구: plugin/hejo_app/studio/devroom(새 패키지: TOOL_SCHEMA, make_handler, op 검증·신원 대조), plugin/hejo_app/templates.json·hire.py(dev_lead 템플릿), 첫 전달 팀장 안내 문구, plugin/tests/studio/test_devroom*.py.
- V 앱 개발실: Studio/Workspace — 팀장 대화 합친 타임라인, 입력 대상(팀장/Paseo) 칩, 팀장 없을 때 만들기·지정 화면, attention 알림, 일반 채팅의 "개발실에 맡기기" 진입(일반 채팅 쪽 파일은 통합 담당이 연결).
- K 앱 카드: Studio/Workflow — 추천 표시(시작 카드 미리 선택), 제안 카드(grant 시트 열기·trial 수락), relay 줄.
- 통합 담당(공유): 계약·예시, HejoCore, Shared 경계, plugin/__init__.py 도구 등록·plugin.yaml, service.py·runtime.py(tick 연결), api.py, 일반 채팅 진입 연결, 문서.
- L→T 고정 경계(JobService): lead_job_for(server_id, profile, hermes_session) → job_id|None, lead_order(job_id, title, target, beneficiary, brief, model, reasoning), lead_status(job_id), lead_read(job_id, limit), lead_tell(job_id, text, key), lead_recommend(job_id, method, build, model, reason), lead_library(server_id), lead_history(server_id, query), lead_propose(job_id, kind, data).

### 검증

전체 시험(plugin pytest, HejoCore, HejoApp --no-parallel), check-examples, check-private(작업 사본·--history). 실측: 격리 Paseo 데몬 + role-workflow 사본 + 합성 모델에서 팀장 도구 핸들러를 가짜 Hermes 세션 문맥으로 호출해 order → 시작 카드 relay → 사용자 begin_development → 커밋 보고 relay → 푸시 준비 relay → 동의 소비 푸시 → propose grant까지. 실제 Hermes 실행은 금지라 팀장 모델 응답은 가짜 Hermes로 대신한다(실측 범위에 명시).

### v9 통합과 실측 결과

- 갈래 L(lead·lead_set·proposal, lead 작업, 합친 타임라인 at·seq 표, relay 감시 tick, attention), T(hejo_devroom 도구·신원 대조·op 검증, dev_lead 템플릿, 플러그인 툴셋 고용 처리), V(팀장 대화 타임라인·팀장/Paseo 입력 칩·팀장 고용·지정 안내·제안 시트·attention 알림·개발실에 맡기기 초안), K(시작 카드 추천 미리 선택, 제안 카드, relay 줄, attention 배지) 완료.
- 통합: 계약 c6f53e2·4444b41, HejoCore 자료형, Shared 경계·StudioDevRoomInbox, 일반 채팅 "개발실에 맡기기", plugin/__init__.py 도구 등록·plugin.yaml, runtime.dispatch_devroom·5초 tick·hire 훅(on_hired → adopt_hired_lead), StudioAdmin·studio_library, 고용의 plan_toolsets, attention 알림을 기존 NotificationDispatcher(사용자 알림 설정·펫 말풍선 경로)로 보냄, AgentTabViews에서 고용 모델 전달.
- [확인] Hermes 소스(읽기): profiles.describe의 툴셋 목록은 _get_effective_configurable_toolsets로 플러그인 툴셋을 포함한다. 그래서 dev_lead 고용 때 hejo_devroom을 켤 수 있다.
- [실행] 격리 데몬(0.21.1 + role-workflow 사본 + 합성 모델) + 실제 JobService·PaseoConnector·hejo_devroom 처리기, 팀장 Hermes는 가짜 채팅(실제 Hermes 실행 금지): lead_set(툴셋 켬) → lead 작업 생성(안내 붙음, 세션 없음) → 금지 op·다른 직원 거절 → order(두 번째 409) → recommend → tick으로 시작 카드 relay, attention start → 사용자 begin_development → attention push, relay(푸시 준비·새 보고·푸시 끝) → 동의 소비 푸시 pushed, 임시 원격 반영 → 완료 뒤 grant 제안·수락 → history·library → 응답에 경로 없음.
- 실측에서 고친 것: 완료된 lead 작업에서 팀장 도구가 거절돼 등록·부여 제안을 못 하던 문제(취소만 거절, 발주·전달은 진행 중만), 시험 추가.
- 미실행: 실제 Hermes 팀장 모델의 도구 사용(가짜 Hermes로만), 서명 앱 화면 실조작, 병렬·교차개발 하위 에이전트 실측, 셸 git push 차단 재실측.

# 작업 순서와 연결 경계 v8

## 5차 계획 v8 · U10 Paseo 개발 흐름(role-workflow) 그대로 쓰기

기준 33c62fe7b447f45e2434b968e95a8ede896db3fc(원격 포함 확인). 계약12 병렬개발, 같은 작업 6ceda608. 대상은 U10: HEJO 개발실 채팅이 Paseo 채팅·role-workflow 흐름(브레인스토밍·단독/병렬/교차개발 선택 → 계획 → 계획 검토 → 구현 → 검증 → 푸시 카드)을 그대로 보이고 조작한다. 사용자 보충: "어차피 paseo도 서버에설치되어서 HEJO를 paseo로 만들고있다" — Paseo 직접 사용과 같은 신뢰 수준이다.

### 확인한 사실(플러그인 소스 읽기)

- [확인] role-workflow는 데몬의 agent.create.before 훅으로 claude·codex 최상위 세션에 붙는다. 호출 클라이언트를 가리지 않는다. 등록(enroll)은 세션에 workspaceId가 있고 부모가 없을 때만이다. 시스템 프롬프트·시작 모드를 플러그인이 정하므로 HEJO가 덮어쓰면 안 된다.
- [확인] 시작 화면은 계획 대화 타임라인의 플러그인 항목(type plugin, kind mode-picker, data workflowId)이고, 화면 자체는 앱이 workflow.status·workflow.models·workflow.review-options로 그린다. 계약 12의 선택은 브레인스토밍(workflow.select-mode) 또는 개발 시작(workflow.begin-development, choice {version 12, method solo·parallel·cross, build, model, review, placement, scope, requestId}).
- [확인] 그 밖의 카드: executor-picker(workflow.select-executor), 계획 검토·후속(workflow.select-plan-review, workflow.follow-up-action), push-approval(workflow.push-prepare → 승인 화면 → workflow.push-execute {id, requestId, approved:true}), 진행 제어(workflow.control). 보고 카드는 앱이 <paseo-workflow> 블록을 읽어 만든다. workflow.answer-coordination은 앱에서도 항상 거절된다.
- [확인] 플러그인 RPC 처리기는 호출자 신원을 보지 않는다. 에이전트의 셸 git push는 플러그인 푸시 가드가 막는다.

### 실측(2026-12-15, 격리 데몬 0.21.1 + role-workflow 사본 + 합성 모델, 외부 네트워크 차단)

- [실행] 외부 클라이언트의 open_project_request(cwd) → 작업 공간 id, agent.create.request(workspaceId, config provider·cwd·title, initialPrompt, clientMessageId)로 만든 세션이 흐름에 등록됐다(workflow.status의 planAgentId = 세션 id, contract 12, mode undecided). 첫 응답 턴 뒤 mode-picker 플러그인 항목이 타임라인에 붙었다.
- [실행] 플러그인 타임라인 항목은 hello capabilities에 plugin_timeline_items가 있을 때만 fetch_agent_timeline_request로 내려온다(없으면 조용히 빠짐).
- [실행] 외부 plugin.rpc.invoke로 workflow.status·workflow.models·workflow.begin-development가 동작했다. 단독개발 시작은 "현재 대화에서 단독개발을 시작했습니다", 같은 requestId 재호출은 "같은 시작 요청을 이미 접수했습니다"(중복 없음). 플러그인이 같은 대화에 단독개발 시작 지시 메시지를 넣고 세션이 이어서 응답했다. 세션 도구는 Paseo 앱 세션과 같은 전체 목록이었다.
- 계약 커밋 78d4ca2(runtime, flow, flow_note, questions, 타임라인 text·card, flow·flow_options·question 명령, paseo 푸시 경로). HejoCore 자료형·앱 공유 경계(StudioFlowActions)와 갈래 K 화면 이름 고정 뒤 갈래 N·W·V·K 동시 시작.

### v8 통합과 실측 결과

- 갈래 N(연결부: ensure_native_session, flow_state, flow_invoke 허용 목록, timeline text·플러그인 항목, pending_questions·answer_question, readiness에서 isolation_unavailable 제거), W(runtime 열·이전 행 isolated, flow 보기·카드·report 변환, flow·flow_options·question, 플러그인 푸시 경로), V(Paseo식 타임라인·질문 카드·흐름 줄, paseo 작업의 범위·권한 칩 숨김), K(계약 12 시작 화면과 카드들) 완료.
- [실행] N 실측: create 설정의 model·thinkingOptionId가 반영됨. AskUserQuestion은 bypassPermissions에서도 kind question 대기 요청으로 남고, Paseo 앱과 같은 응답(behavior allow, updatedInput에 answers)이 모델에 도구 결과로 전달됨.
- 통합 수정: flow_state가 최상위 federation을 싣는다. 예시 capabilities를 상태표에 맞춤(계약 fc43098). 실측에서 플러그인 push-execute·push-recheck의 requestId는 현재 푸시 기록 id여야 함을 확인해 W 경로를 고치고 계약 문구를 고침(f4ab061). 세션 메시지에 적힌 작업 사본 경로(푸시대상 줄)가 응답에 나오는 것을 실측에서 발견해 논리 대상([tool])으로 바꾸는 처리와 시험 추가.
- [실행] 격리 데몬 0.21.1 + role-workflow 사본 + 합성 모델, 외부 네트워크 차단, JobService와 실제 PaseoConnector: create(runtime paseo, 같은 request_id 재전송은 같은 작업) → mode-picker 카드 → flow begin_development solo(ok) → 세션이 Bash로 커밋·푸시대상과 상태 블록 보고(report 카드) → prepare_push(대상 tool·origin·main, 커밋 = 작업 사본 HEAD, 변경 파일 1, 충돌 없음) → 일회 동의 소비 1회 → workflow.push-execute → push.state pushed, 임시 bare 원격 main = 승인 커밋 → 같은 승인 재사용 409. status 응답에 경로 문자열 없음.
- 미실행: 에이전트 셸 git push 차단(플러그인 푸시 가드)의 이번 실측, 병렬·교차개발의 하위 에이전트 실측, 서명 앱 화면 실조작.
- [미확정] 0.21.1이 외부 클라이언트의 plugin.rpc.invoke와 외부 생성 세션의 훅 실행을 그대로 허용하는지, 작업 공간 생성 요청 형식. 통합 담당이 격리 데몬에 플러그인 사본을 올려 먼저 실측한다.

### 설계

1. **세션 생성(Paseo 그대로).** 개발 작업 생성은 허용 대상의 작업 사본 폴더로 Paseo 작업 공간을 만들고(또는 같은 폴더의 기존 작업 공간 재사용) 그 안에 claude 세션을 만든다. HEJO의 도구 차단·MCP·시스템 프롬프트 정책은 넣지 않고 첫 요청은 initialPrompt로 보내 플러그인의 goal이 되게 한다. 중복 방지 키·같은 요청 재전송 규칙은 유지한다. 대상 밖 폴더에는 만들지 않는다. 기존 격리 VM 경로(scope·seed·caller·apply)는 새 작업에 쓰지 않고 코드에 남긴다.
2. **흐름 상태.** 서버가 workflow.status에서 이 작업 세션이 planAgentId·executeAgentId인 흐름을 찾아 job.flow(id, mode, phase, status, contract, 구성원, pushTargets, managedPush 요약)로 싣는다.
3. **카드.** 세션 타임라인의 플러그인 항목과 <paseo-workflow> 블록을 서버가 카드로 바꿔 status timeline에 싣는다(kind mode_picker, executor_picker, plan_review, follow_up, push_approval, report). 앱이 Paseo 앱과 같은 선택지를 그린다: 개발 시작 카드(브레인스토밍 / 단독·병렬·교차, 교차의 구현 방식, 모델·추론은 workflow.models 실제 목록, 계획 검토와 검토 모델, 배치, 범위), 실행 담당 선택, 계획 검토·후속 승인, 보고.
4. **동작.** 새 명령 flow(job_id, request_id, action, input)가 허용 목록(select_mode, begin_development, select_executor, select_plan_review, follow_up, control, push_prepare, push_recheck)만 해당 플러그인 RPC로 넘긴다. 흐름 id는 서버가 작업에서 찾는다. 읽기 명령 flow_options(models, review_options)는 목록만 돌려준다.
5. **푸시.** 푸시 카드는 기존 HEJO 검토 화면을 쓴다. 최종 버튼은 기존 일회 동의를 소비한 경우에만 서버가 workflow.push-execute를 한 번 부른다(/studio/jobs/push 경로 재사용, 승인 불리언은 HTTP에 없음). 결과 불명은 push-recheck만.
6. **질문 도구.** 에이전트가 사용자에게 묻는 질문(권한 요청)을 채팅에 질문 카드로 보이고 답을 세션에 돌려준다(question 명령).
7. **채팅 표시.** develop 작업의 채팅은 Paseo 채팅처럼 사용자·에이전트 메시지 전문, 도구 실행 요약, 카드를 시간 순서로 보인다. 구현·검토 대화의 보고는 흐름 카드로 같은 주제 안에 보인다.
8. **준비 판정과 다른 사용자.** 사용자 보충: "다른 누군가도 HEJO를 쓴다면 자기 서버컴에 paseo를 연결해서 사용하겠지". 그래서 이 기기의 경로·설정·플러그인 위치를 가정하지 않고, 각 사용자 서버의 Paseo를 기존 자동 탐색으로 찾는다. 개발 준비에서 격리 헬퍼 조건을 뺀다. role-workflow 플러그인이 없거나 꺼져 있으면 개발을 막지 않고 Paseo 일반 채팅으로 개발 세션을 진행하며, 흐름 카드 대신 "이 서버의 Paseo에는 개발 흐름 플러그인이 없어 일반 채팅으로 진행해요" 한 줄을 보인다(readiness는 ready, job.flow는 null). 플러그인 계약 버전이 12가 아니면 그 버전이 주는 카드만 보이고 모르는 카드는 원문 보고로 둔다. Paseo 자체가 없으면 기존 대화 모드 안내.
9. **안 하는 것.** 플러그인 수정, Paseo 설정 변경, 운영 데몬에서의 시험 세션 생성, 에이전트의 직접 푸시.

### 갈래

|갈래|담당|완료 조건|
|---|---|---|
|N|`plugin/hejo_app/studio/paseo/`, `plugin/tests/studio/paseo/`|작업 공간 생성·재사용, 정책 없는 세션 생성(initialPrompt), 일반 plugin RPC 호출, 플러그인 항목 포함 타임라인 원본, 권한 요청 목록·응답, 준비 판정 workflow_missing, 가짜 데몬 시험|
|W|`plugin/hejo_app/studio/development/`, `plugin/tests/studio/test_development*.py`|native 생성, job.flow, 카드 변환(<paseo-workflow> 파싱 포함), flow·flow_options·question 명령 허용 목록, 푸시 동의 소비 후 push-execute 1회, 기존 시험 통과|
|V|`apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace/`|Paseo 채팅 같은 타임라인(전문·도구 요약·카드 자리), 흐름 상태 표시, 카드 배치, 승인 시안·금지 요소 유지|
|K|`apps/macos/HejoApp/Sources/HejoApp/Studio/Workflow/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workflow/`|개발 시작 카드(계약 12 선택지·검증 규칙), 실행 담당·계획 검토·후속·질문·보고 카드, 동작 클로저 경계|

통합 담당(sharedFiles): 계약·예제, HejoCore 자료형·클라이언트·재생 시험, DevelopmentContracts.swift(카드 자료형·동작 경계), 푸시 검토 연결(Studio/Publishing), api·service 연결, 문서. 네 갈래는 선행 없이 동시에 시작한다.

### 검증

전체 시험·계약·개인정보 검사. 실측: 격리 Paseo 0.21.1 데몬(네트워크 차단 샌드박스)에 role-workflow 플러그인 사본을 디렉터리 플러그인으로 올리고 합성 모델로 HEJO 서버 경로를 돌린다. 생성 → 시작 카드 표시 → 단독개발 시작 → 계획·구현 보고 카드 → 푸시 카드 → 승인 동의 소비 → 임시 로컬 원격에만 push-execute, 브레인스토밍 선택과 질문 카드 응답도 확인한다. 운영 데몬에는 읽기 전용 상태 조회만 한다.

### 미룬 사용자 결정(이번 계획)

- 기존 격리 VM 경로 코드를 지우지 않고 남긴 결정(정리는 후속).
- 구현·검토 대화의 전체 대화는 HEJO에서 카드·보고로만 보이고 전문은 Paseo 앱에서 보는 결정.

## 4차 계획 v7 · U9 격리 개발 실행 경로 완성

기준 4f2e5034d7f4f93f791b9a257e46fb78cca21e47(원격 포함 확인). 계약12 병렬개발, 같은 작업 6ceda608. 대상은 [REQ11·AC11](spec.md)과 v5 미완료 "격리 실행 연결"이다.

### 확인한 사실

- [확인] 부품은 있다: 앱 StudioJobRegistry.start(작업·세대·배정, 호출자 판별기, 사건 수신), 헬퍼 job 모드(VM 부팅·configure·관측·작업 소켓), 도구 중계(MCP, `claudecode/toolUseId`로 호출 ID 전달), 연결부 caller_of(세션의 상위·하위 기록에서 호출 ID 찾기), 게스트 실행기(write·read·list·run·export, 배정당 파일 64·전체 128·파일 512KB·반출 1.5MB).
- [확인] 빠진 것: 아무도 registry.start를 부르지 않는다. 배정 파일 목록을 정하는 곳이 없다. 게스트는 configure 때 받은 파일만 다루고 현재 내용을 받지 않는다. 앱 판별기가 서버에 물을 경로가 없다. 반출물이 커밋으로 이어지지 않는다.
- [확인] ComposerBindings에 권한 옵션·선택 칸이 이미 있다.

### 설계

1. **권한 모드(access).** 작업마다 `approve`(사용자 승인, 기본) 또는 `auto`(자동 허용). 공통 입력창 권한 칩에서 고르고 create·message와 새 명령 access로 바꾼다. 바꾸면 revision+1, 이미 열린 범위는 그대로다.
2. **범위 제안.** 도구 중계에 VM 없이 답하는 `propose_scope(files, reason)` 도구를 더한다. 중계는 "사용자 승인 뒤 개발 도구가 열린다"는 결과만 돌려주고 아무것도 실행하지 않는다. 서버는 status 때 세션 기록(연결부 timeline 원본)에서 상위 세션의 마지막 propose_scope 호출 인자를 읽어 job.scope.proposed로 둔다. 하위 에이전트의 제안은 무시한다.
3. **범위 확정.** 서버가 제안을 대상 정책의 허용 경로·정규화·상한(64파일, 깊이 8, 숨김·링크·`..` 거절)으로 검사한다. auto면 통과한 제안을 바로 확정하고, approve면 사용자가 채팅의 승인 카드(파일 목록·이유·"이 파일들로 개발 시작")를 눌러 approve_scope(제안 해시 포함)를 보낼 때만 확정한다. 확정 때 새 세대(generation)를 만들고 이전 세대는 회수한다. 범위 밖 파일이 하나라도 있으면 확정하지 않고 이유를 보인다.
4. **VM 시작과 내용 넣기.** 앱의 새 실행 조정자(StudioDevelopmentRunner)가 develop 작업의 범위가 확정되고 일시정지·완료·취소가 아닐 때 seed 명령으로 범위 파일의 현재 내용(없으면 빈 새 파일)을 받아 registry.start에 넘긴다. 헬퍼는 configure 직후 제어 채널 write로 내용을 넣고 해시를 대조한 뒤에만 작업 소켓을 연다. 일시정지·취소·완료·세대 변경·앱 종료에서 VM을 끝낸다. 같은 작업·세대는 한 번만 시작한다.
5. **호출자 확인.** 앱 판별기는 caller 명령(job_id, generation, session, tool_use_id)을 서버에 묻는다. 서버는 세대가 현재이고 session이 작업 세션이며 연결부 caller_of가 상위 또는 그 하위 에이전트로 찾을 때만 배정 ID `work`를 돌려준다. 그 밖은 null(실행 0회).
6. **반출과 커밋.** 반출 사건을 받으면 앱이 apply 명령(job_id, generation, files{path: sha256, content})을 보낸다. 서버는 세대·범위·해시를 다시 확인하고, 작업 사본의 그 파일들에 다른 미커밋 변경이 없을 때만 써서 그 파일만 add 후 커밋한다(메시지는 작업 제목, 강제·훅 우회 없음). 같은 apply 재전송은 같은 커밋을 돌려준다. 충돌이면 409와 사유를 보이고 아무것도 쓰지 않는다. 이후 기존 prepare_push → 버튼 승인 → 전용 푸시 경로를 그대로 쓴다.
7. **계약**(계약 전용 커밋): job에 access, scope{state none·proposed·approved, files, reason, generation, proposal_sha256}. 명령 access, approve_scope, seed, caller, apply. 대화 모드에서는 모두 409. caller·seed·apply는 앱만 보낸다(모델은 HTTP에 접근하지 못한다).
8. **안 하는 것.** 게스트 이미지·실행기 변경(기존 write로 내용 넣기), 실행 중 범위 확장, 자동 푸시, 운영 데몬 설정 변경.

### 갈래

|갈래|담당|완료 조건|
|---|---|---|
|P|`plugin/hejo_app/studio/development/`, `plugin/tests/studio/test_development.py`, `plugin/tests/studio/test_development_scope.py`|제안 읽기·검사·auto/approve 확정·세대, seed(범위 안만, 경로 탈출 거절), caller(세대·세션·상위/하위 판별), apply(해시·범위·미커밋 보호·재전송 같은 커밋·커밋 1개), 대화 모드 409, 기존 시험 통과|
|X|`plugin/hejo_app/studio/paseo/`, `plugin/tests/studio/paseo/`|timeline 원본에서 상위 세션의 propose_scope 호출 인자 추출 함수, 하위 에이전트 구분, 가짜 데몬 시험|
|B|`apps/macos/HejoApp/Sources/HejoApp/Studio/Shared/IPC/`, `apps/macos/HejoApp/Sources/HejoApp/Studio/Isolation/`, `apps/macos/HejoApp/Sources/HejoApp/Studio/Shared/StudioJobRegistry.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Isolation/`|도구 중계 propose_scope(실행 0회), start 메시지의 seed 내용과 헬퍼의 configure 뒤 write·해시 대조, 실패 시 소켓 미개방, 기존 격리 시험 통과|
|A|`apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/`, `apps/macos/HejoApp/Sources/HejoApp/Studio/Development/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Development/`|권한 칩(사용자 승인·자동 허용), 범위 승인 카드, StudioDevelopmentRunner(시작 조건·seed·판별기→caller·반출→apply·정지 조건·세대당 1회), 금지 요소 0|

통합 담당(sharedFiles): 계약·예제, HejoCore 자료형·클라이언트·계약 재생 시험, DevelopmentContracts.swift, api.py·studio/service.py 연결, 앱 조립(AppDelegate 등), 문서. 네 갈래는 선행 없이 동시에 시작한다. 계약과 공유 선언을 먼저 넣는다.

### 검증

플러그인·HejoCore·HejoApp 전체 시험, 계약 예제·개인정보 검사. 실측(저장소 밖 일회용 폴더): 임시 서명 앱과 헬퍼, PASEO_LISTEN 격리 데몬, 합성 모델 서버가 propose_scope → (approve 버튼 대역·auto 각각) → write·run·export를 순서대로 호출하게 하고, 임시 대상 저장소에 커밋 1개가 생기는지, 범위 밖 쓰기·다른 세션 호출·이전 세대 호출이 거절되는지, prepare_push가 그 커밋을 보이는지 확인한다. 실제 원격 푸시는 임시 로컬 원격에만 한다.

### 미룬 사용자 결정(이번 계획)

- 권한 모드 기본값을 사용자 승인으로 둔 결정.
- 범위 승인에 푸시처럼 일회 동의 소켓을 쓰지 않은 결정(HTTP는 앱만 보내고 모델은 접근하지 못한다).
- 하위 에이전트도 같은 배정 `work`를 공유하게 한 결정(배정 분리는 후속).

## 3차 계획 v6 · U8 Paseo 없는 사용자: 안내·일반 대화·자동 연결

기준 7e78546a61736a4ab467f4832c09f8dcff77b89e. 계약12 병렬개발, 같은 작업 6ceda608에 이어서 한다. 대상은 [REQ10·AC10](spec.md)뿐이다. v5의 미완 항목(격리 실행 연결 등)은 이번 범위가 아니다.

### 확인한 사실

- [확인] 지금은 개발 세션 위치를 환경 값 HEJO_PASEO_HOME·HEJO_PASEO_ENDPOINT로 지정해야 하고, 없으면 목록은 빈 결과, 생성은 503이다(plugin/hejo_app/studio/service.py build_jobs). 원인 구분이 없다.
- [확인] Paseo 데몬은 `<홈>/paseo.pid`에 pid·uid·listen·heartbeat를 JSON으로 둔다. 로컬 자격은 `<홈>/local-credential`(소유자 전용 0600)이다. 기본 홈은 `~/.paseo`이고 PASEO_HOME으로 바뀐다.
- [확인] 일반 채팅은 플러그인의 프로젝트·주제·메시지 경로(plugin/hejo_app/api.py 122–234행과 service.py의 해당 메서드)가 Hermes 세션으로 처리한다. 금융 채팅은 규칙 기반이라 이 용도에 맞지 않는다.

### 설계

1. **준비 상태 판정**은 플러그인의 새 `studio/paseo/discovery.py` 한 곳이 맡고 첫 실패만 돌려준다. `paseo_missing`(홈·앱·CLI 모두 없음), `daemon_stopped`(pid 파일 없음·프로세스 없음·listen이 루프백 아님), `paseo_denied`(자격 없음·권한 불일치·인증 거절), `paseo_unsupported`(필요한 기능 표시·프로토콜 불일치), `provider_missing`(모델 목록 빔), `isolation_unavailable`(서명 헬퍼 없음), `targets_missing`(대상 정책 없음), 모두 통과하면 `ready`. 자격은 연결에만 쓰고 결과·로그에 넣지 않는다. 결과는 메모리에 10초만 둔다.
2. **자동 연결**: 환경 값이 있으면 그대로 쓰고, 없으면 PASEO_HOME 또는 서버 계정 홈의 `.paseo`, listen은 pid 파일에서 읽는다. 헬퍼는 HEJO_STUDIO_HELPER, 없으면 `/Applications/HEJO.app/Contents/Helpers/HejoStudioHelper`의 정규 파일. 비루프백 주소에는 붙지 않는다. 설정 파일은 고치지 않는다.
3. **일반 대화 모드**: 준비 상태가 `ready`가 아닐 때 만든 작업은 `mode: "chat"`이다. 서버가 개발 담당 직원과의 일반 주제를 하나 만들어 작업에 연결하고, 메시지는 기존 일반 채팅 경로(같은 서비스 메서드)로 그 직원에게 보낸다. 주제는 서버가 관리하는 프로젝트 "AI 개발실 대화"에 두므로 일반 채팅에서도 이어 볼 수 있다. 첫 메시지 앞에는 사용자에게도 보이는 한 줄 안내를 붙인다: 현재 개발 준비 상태의 이유와 Paseo 공식 안내 주소. 이 모드는 Paseo·VM·게시·푸시를 부르지 않고 capabilities는 status, message, cancel(진행 중 응답 중단), complete, reopen뿐이다. 모델·추론은 그 직원의 기존 일반 채팅 설정을 그대로 쓰고 개발실에서 바꾸지 않는다. 준비가 된 뒤 새로 만든 주제는 `mode: "develop"`이고, 이미 있는 대화 주제는 대화 모드로 남는다.
4. **계약**(계약 전용 커밋): `/studio/jobs` list 응답에 `readiness`(`state`는 위 코드 중 하나, `message`는 한국어 안내 한 문장, `guide_url`은 공식 안내 주소 또는 null)를 더한다. job에 `mode`(develop, chat)와 `topic_id`(대화 모드의 일반 주제, 아니면 null)를 더한다. 대화 모드의 status timeline은 그 주제의 메시지로 채운다. develop 전용 명령(prepare_push, compact 등)은 대화 모드에서 409, 준비 미충족으로 develop 명령이 실패하면 503 studio_unavailable의 `details.reason`에 같은 코드를 싣는다.
5. **앱**: 개발실 채팅 영역 위쪽에 준비 상태 안내 한 줄을 보인다. 미설치는 "Paseo가 설치되어 있지 않아 일반 대화로 도와드려요"와 공식 사이트 열기 버튼, 그 밖은 코드별 이유와 "다시 확인" 버튼. 입력창은 대화 모드에서도 공통 입력창 그대로 쓰며 모델·추론 칩은 직원 기본 설정을 읽기 전용으로 보이고 이유를 표시한다. 대화 모드 주제에는 Push 버튼을 비활성으로 두고 이유를 보인다. 승인 시안의 배치와 금지 요소 목록을 지킨다. 공식 주소는 서버가 준 `guide_url`만 쓴다.
6. **안 하는 것**: Paseo 자동 설치·데몬 자동 시작, Paseo 설정 수정, 임의 모델 목록, 대화 모드에서의 개발·파일 실행·푸시.

### 갈래

|갈래|담당|완료 조건|
|---|---|---|
|R|`plugin/hejo_app/studio/paseo/discovery.py`, `plugin/tests/studio/paseo/test_discovery.py`, `plugin/hejo_app/studio/development/`, `plugin/tests/studio/test_development.py`|가짜 홈 폴더로 일곱 상태와 ready 재현, 자격이 응답·예외 문구에 없음, 대화 모드 생성·메시지·중단·완료가 일반 채팅 서비스 대역으로 동작하고 Paseo·푸시 호출 0회, 같은 request_id 재전송 시 주제 1개·메시지 1회, 기존 시험 통과|
|U|`apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace/`|코드별 안내 문구·버튼, 다시 확인, 대화 모드의 입력·칩·Push 상태와 이유, 금지 요소 0 시험|

통합 담당(sharedFiles): 계약과 예제, HejoCore 자료형과 계약 재생 시험, `studio/service.py`의 build_jobs 자동 연결과 일반 채팅 서비스 연결, `api.py` 필요 시, 문서. 두 갈래는 선행 없이 동시에 시작한다. 계약 형식은 위 4에 고정한다.

### 검증

플러그인·HejoCore·앱 전체 시험, 계약 예제·개인정보 검사. 실제 확인: (1) 빈 임시 홈(미설치), 홈만 있고 데몬 없음(꺼짐), 격리 데몬 실행 상태에서 판정이 각각 맞는지. (2) 미설치 상태에서 대화 모드 주제를 만들고 메시지를 보내 일반 채팅 대역이 한 번 받는지, Paseo 연결 시도가 없는지. (3) 이 기기의 운영 Paseo에는 판정만 읽기 전용으로 확인하고 세션을 만들지 않는다.

### 미룬 사용자 결정(이번 계획)

- 대화 모드 주제를 일반 채팅의 "AI 개발실 대화" 프로젝트에도 보이게 한 결정.
- Paseo가 설치돼 있지만 꺼짐·권한·제공자 문제인 경우에도 대화 모드로 동작하게 한 결정(지시는 "없으면"이었으나 같은 안내 흐름으로 묶었다).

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
