# 고치는 방법 (구현 원본)

`handoff.md`는 무엇을 왜 고치는지, 이 문서는 어떻게 고치는지를 적는다. 둘이 다르면 이 문서가 맞다. 줄 번호는 `97b0c4f8` 기준이다.

## 0. 원칙 (사용자 결정, 2026-12-27)
복잡할수록 오류가 심하다. 새 상태·예외를 더하지 말고 이미 있는 길 하나로 모은다. 고치다가 새 열, 새 응답 필드, 새 상수, 예외 규칙이 필요해지면 먼저 구조를 줄여 피할 수 있는지 본다. 그래도 필요하면 갈래 담당이 정하지 말고 통합 담당에게 돌린다. 고치기로 한 문제를 빼려면 사용자에게 묻는다.

근거의 정도: 글 전달의 재시작·끊김은 임시 사본에 시제품을 만들어 상황 11가지를 확인했다(같은 글의 실행 횟수는 늘 1). 스크롤도 시제품으로 확인했다. R2(켜질 때 본체를 켬)와 R3(가계부 수신기)은 저장소 사본에서 고쳐 돌려 봤다. 나머지는 코드를 읽고 정했다. 실제 Hermes로는 아직 돌리지 않았다(3절).

## 1. 항목별

### 공용 커밋 (통합 담당이 갈래보다 먼저)
1. `contract:` 커밋: 2절의 문구와 예시만.
2. 바로 다음 커밋:
   - `runner.py`: `TurnRequest.resumed: bool = False`, 예외 `NotSubmitted(HermesError)`, `create_profile(..., soul: str | None = None)`, `blank_profile(name)`, 비운 이름의 집합 `blanked`(H3). `ids.py`에 접두 `note_`.
   - `engine.py`의 `say(delivery_id, text)`: 전달 행을 읽어 `_open_reply` 뒤 바로 `_finish(completed, done)`를 부르는 동기 함수. Hermes와 세션 잠금을 쓰지 않는다. `_worth_filling`과 `_open_follow_up`의 조회에서 `head_wake`가 `note_`로 시작하는 전달을 뺀다(Hermes 차례가 아니다).
   - F의 서버 부분(아래 G 절).
   - `head/test_worker.py` 449줄은 만든 프로필의 이름만 보게 푼다. `clone_from`은 HIRE의 시험이 본다.
   - `fake_gateway.py`: `prompt.submit`은 대본을 꺼내기 전에 같은 `submission_id`가 있는지 먼저 본다. 내용이 같으면 새로 실행하지 않고 그 행의 지금 상태를 담은 영수증(끝났으면 `terminal`)을, 다르면 `admission_conflict`(`field: request_id`)를 준다. `attach_fail`은 이름 집합도 받아 그 프로필만 붙기에 실패하게 한다(지워진 직원. 모르는 이름을 모두 막으면 기존 시험 `test_head_document_approval.py`가 깨지는 것을 확인했다). `prompt.resolve_unknown`을 더하고 `profiles.create`가 원본의 도구 켬·끔을 함께 복사한다.
   - `fake_hermes.py`: `run_turn`이 전달 번호마다 접수를 기억한다. 엔진이 꺼져도 남은 차례는 이어 간다. `resumed=True`이고 모르는 번호면 `NotSubmitted`, 아는 번호면 `resumed`나 내용과 상관없이 새로 실행하지 않고 도는 차례를 이어 듣거나 끝난 답을 준다(번호 충돌은 실제 어댑터가 안에서 풀므로 이 대역은 거절하지 않는다). 새 실행만 `calls_of("run_turn")`에, 이어 듣기는 `resume_turn`에 적는다. `create_profile`은 `soul`을 준 때만 기록한다(기존 시험이 기록 전체를 견준다). `blank_profile`을 더한다.
   - **실행 횟수를 세는 법.** 번호마다만 세면 새 번호로 두 번 실행된 것을 놓친다. 엔진 시험은 `calls_of("run_turn")`의 `delivery_id`를 `deliveries`의 (`message_id`, `recipient_profile`)에 이어 같은 글·같은 직원의 새 실행이 1인지 본다(후속·보고·깨우기는 빼고, 사용자가 누른 다시 시도는 2다). 연결 시험은 `fake_gateway`의 `session.messages`에서 그 글의 사용자 행이 1개인지 본다. 같은 번호의 `prompt.submit`은 여러 번이어도 된다. `TurnRequest`에 필드를 더하지 않는다.
3. 갈래를 모두 합친 뒤 통합 담당이 넣는 것:
   - `DataBackup.tell = HeadDesk.leave_note` 한 줄(BSRV와 H).
   - `TerminalModel.dropWork()`에서 개발실 목록의 `dropWork()`를 부르는 한 줄(CTERM, OMAC, UPD)과 '로그아웃한 뒤 같은 서버에 다시 로그인하면 개발실 글이 비어 있다'는 시험.
   - `AutoTurn.resumed` 삭제: `runner.py`의 필드와 `fake_hermes.py`의 `auto_turn(resumed=)`를 함께 지운다. DLINK와 DENG의 시험은 이 값을 쓰지 않은 상태로 끝나 있어야 한다.
   - `head/test_acceptance_proactive.py` 312줄(깨우는 차례 도중 재시작)을 새 동작으로: 재시작 직후는 시도 0에 전달 1건, 이어 들은 답이 끝나면 `sent`. 파일은 H의 것이지만 바뀌는 원인이 DENG에 있다.
   - 고용의 대체 사유 삭제(H3): `service.py`의 고용 응답 `fallback_reason`과 `resolve_source`가 돌려주던 튜플, Core `AgentModels.swift`의 `HireResult.fallbackReason`, `SettingsServerAPI.swift`·`SettingsAdapters.swift`의 같은 값, `ModelAndReducerTests.swift`에서 고용만 보는 두 줄(`let hire = …`, `try check(hire)`. `check` 함수와 `memory` 검사는 남긴다), `test_hire_template.py`에서 `resolve_source`의 결과를 튜플로 견주던 값. 헤드 기억의 같은 이름(`Head.memory`)은 H1이 쓰므로 남긴다.
   - R2의 호환 확인: `check-compat.sh`의 `start_web`이 `이름=값` 인자를 받아(`"$@"`) 넘기고, 첫 플러그인 요청 앞에서 이름 없이 켠 웹 앱에는 `running.json`이 없고 `XPC_SERVICE_NAME=app.hejo.hermes-web`으로 켜면 요청 없이 생기는지 본다. `/api/status`만 부르고 본다.
   - `scripts/hermes/README.md`의 F9 설명과 R2 확인 한 줄, `plugin/README.md` 142줄(웹 서비스는 켜질 때, 그 밖의 프로세스는 첫 요청 때 시작)과 206줄(지정하지 않으면 기억·성격을 비운 전용 프로필을 복제하고, 준비하지 못하면 고용이 실패), `CHANGELOG.md`.
4. 갈래를 가로지르는 시험. 한 갈래만으로는 볼 수 없으므로 통합 담당이 아래 때에 넣고 돌린다. 갈래의 시험 파일이라도 합친 뒤에는 통합 담당이 고친다.

| 합친 뒤 | 볼 것 | 자리 |
|---|---|---|
| DLINK, DENG | 실제 `GatewayRunner`와 가짜 게이트웨이로: 도는 중 재시작, 꺼진 사이 끝남, 접수 응답만 잃음, 닿지 않는 동안 중단. 글마다 실행 1, 끝나면 running·queued 0(D-01~D-03). 이어서 `test_search_attachments`·`test_attachment_delivery`·`test_follow_up_artifacts`·`test_voice_turn`과 호환 검사의 F9 | 새 `test_delivery_restart.py`(본보기 `test_follow_up_artifacts.py` 265~291줄) |
| DLINK, CNET, W | 압축을 기다리는 시간이 서버 705초 < 맥·웹 720초 | 세 갈래의 시험 값을 견줌 |
| BSRV, BMAC | 앱이 예시 암호 파일 `hejo-data-sample.hejo`를 연다(B-04) | `RecallCloudTests.swift` |
| BSRV, DLINK, DENG, H | 답하는 도중에 뜬 사본을 되살려 켠다. Hermes가 아는 running 글은 새 실행 0번에 답이 이어지고, 대화가 없는 글은 실패로 닫히고, queued 글은 한 번만 실행된다. 끝나면 running·queued가 0이고 이미 만든 그날의 정리 작업이 새로 생기지 않는다(B-03) | 새 `test_data_restore_integration.py` |
| 위와 `tell` 한 줄 | 볼륨이 이틀째 없으면 관제실에 글이 한 번 남고, 다시 켜거나 하루 더 지나도 늘지 않는다(B-01·B-02. 헤드를 지정하고 조용한 시간이 아니게 둔다) | 같은 파일 |
| H, HCON | 실제 `Consolidator`와 `Worker`로: 모델 단계가 실패하면 작업이 실패로 남고 `last_consolidated_at`은 그대로이며 24시간 안에 새 정리 작업이 없다. 재요약만 실패하면 성공이다(H8) | `head/test_worker.py` |
| H, HMAC | 서버가 주는 사유 값마다 맥에 글자가 있다(H-01) | `ControlRoomSettingsTests.swift`, `HeadMemoryModelTests.swift` |
| DENG, H | 정해진 글 한 번, 알림 한 번(H-04) | `head/test_acceptance_proactive.py`, `head/test_remind.py` |
| HIRE | H-03 | 호환 검사 `compat_devroom.py` |
| R, DENG, H | 직원 목록이 늦게 읽혀도 밀린 보고가 한 번 간다(R-01) | `test_plugin_layout.py`, `test_stage9_register_backfill.py`, `head/test_acceptance_delegation.py` |
| I, R | 설치하고 다시 켠 본체가 쓴 `running.json`으로 게시 검사가 통과한다(I-01) | `test_publish_script.py`, `test_running_record.py` |
| CNET, CTERM | 새 쿠키를 받은 뒤 끊겼다 붙어도 다음 요청이 새 쿠키를 싣고 쓰던 글이 남는다(C-02·C-03) | `TerminalModeIntegrationTests.swift` |
| CTERM, OMAC, UPD와 `dropWork()` 한 줄 | 다시 연결하면 개발실 글이 남고 로그아웃하면 비며, 개발실에 쓰던 글이 있으면 조용한 업데이트를 미룬다(C-03·U-01) | `HeadDevRoomsTests.swift`, `AppUpdaterTests.swift` |
| H, G | 안내에 적힌 예시 줄을 그대로 답에 넣으면 PDF가 붙는다(F-01) | `test_artifact_integration.py` |
| H, T | 문자 도우미가 10분 넘게 끊기면 관제실에 글이 한 번 남는다 | `sms/test_integration.py` |

### B. HEJO 자료 백업
핵심: 외부 대화 백업이 쓰는 폴더(`recall/backups`), 쓰기 코드(`RecallBackup`), 올리기 코드(`RecallCloudCycle`)를 그대로 쓰고 이름만 다른 파일을 넣는다.

**만들기.**
- `RecallBackup.__init__`에 `kinds=("auto","manual")`, `manifest="current.json"` 인자를 더한다. HEJO 자료는 `kinds=("data",)`, `manifest="data.json"`이고 파일은 `data-날짜.bin`이다. 7일 보관, 쓴 뒤 다시 읽어 확인, 새것을 확인한 뒤 옛것 지우기는 지금 코드가 한다. `recall` 폴더가 없으면 볼륨 확인을 통과한 뒤 0700으로 만든다.
- 새 `data_backup.py`의 `DataBackup`이 `root`, `snapshot`, `verify_snapshot`, `tick`을 갖는다. 오늘 파일이 없을 때만 만든다. 볼륨 환경 값 둘(`HEJO_RECALL_VOLUME_UUID`, `HEJO_RECALL_MOUNT`)이 모두 있을 때만 켠다. 외부 대화의 `enabled`는 고치지 않는다.
- `recall_sync.py`는 `_run(work, seconds)` 하나로 `DataBackup.tick`을 1시간마다, 외부 대화의 `tick`을 지금처럼 1분마다 돌린다. 오류는 종류만 기록하고 서로 번지지 않는다. HEJO 백업은 `service.lock`을 잡지 않는다. 외부 대화가 꺼져 있어도 돈다. `RecallService`는 `sync`와 `data`를 늘 만든다. `DataBackup.tick`은 async이고 파일 만들기만 작업 스레드로 보내며 `tell`은 이벤트 루프에서 부른다. `runtime.py`의 시작·종료 구조는 그대로다.
- 볼륨 확인이 고정해 두는 값에서 `st_dev`를 뺀다(UUID를 매번 보므로 필요 없고, 다시 꽂으면 달라질 수 있다).

**꺼내기.** 읽기 전용으로 열어 메모리로 `backup()` → `push_subscriptions` 전부와 `meta`의 `push_gate`·`finance:devices` 삭제 → `events` 전부 삭제 → `head_memory_fts` rebuild → `VACUUM` → `integrity_check` → `serialize()`. 이 순서는 줄이지 않는다(rebuild 없이 VACUUM하면 지운 기억의 조각이 남는 것을 실험으로 확인했다). 가계부 원장도 같은 길로 꺼낸다. 헤드 파일은 이 사본의 `head_files` 행만 `O_NOFOLLOW`로 열고 없거나 크기가 다르면 건너뛴다. 새것부터 담다가 512 MiB를 넘으면 그만 담는다. 묶음은 SHA-256 32바이트와 tar.gz다. 따로 적는 목록은 없다. 첨부 폴더는 담지 않는다(7일 뒤 지운다는 약속).

**까닭.** `DataBackup.trouble`은 메모리의 한 문장이다(예: '전용 SSD를 쓸 수 없어요. 연결과 준비 상태를 확인해 주세요', 'SSD에 남은 공간이 없어요', '백업을 만들지 못했어요'). `tick`이 실패하면 적고 성공하면 비운다. DB에는 적지 않는다. 다시 켜면 첫 `tick`이 곧 다시 적는다.

**알림.** `meta.data_backup`은 날짜 글자 하나이고 '이날까지는 괜찮았다(없으면 처음 시도한 날)'는 뜻이다. `tick`이 끝에서 `tell(글)`을 부른다.
- 오늘과 이틀 이상 벌어지면 'HEJO 자료 백업이 <날짜> 뒤로 되지 않았어요…'. 볼륨 값이 사라진 때도 같은 길이다.
- SSD는 괜찮은데 빈 파일 `icloud`의 고친 날이 이틀 넘게 지났으면 'iCloud 백업이 <날짜> 뒤로 멈췄어요…'.
- 헤드 파일이 한도를 넘으면 '헤드가 보관한 파일이 512MB를 넘어 오래된 것은 백업에 담기지 않아요…'. 날짜를 넣지 않는다(넣으면 매일 간다).
앞의 둘은 '마지막으로 괜찮았던 날짜'라 같은 고장이면 글이 같다. 그래서 같은 글이 이미 있으면 남기지 않는 규칙 하나로 한 번만 간다.

**화면(모든 맥의 설정).** 기억 상태 응답에 선택 키 `data_backup: {day, cloud, trouble}` 하나를 더한다. `day`는 폴더의 가장 새 사본 날짜, `cloud`는 빈 파일 `icloud`를 고친 날, `trouble`은 위의 한 문장이고 모두 없으면 `null`이다. 백업을 설정한 적이 없으면 키를 생략한다. 앱은 'HEJO 자료 · 마지막 SSD 백업 <날짜> · iCloud <날짜>'와 `trouble`이 있으면 그 문장을 그대로 보인다. 앱이 까닭을 판단하거나 번역하지 않는다.

**되살리기.** 새 `scripts/hermes/hejo-data.py restore <파일> <새 폴더>` 하나다. 혼자 도는 파일이고 서버 코드를 부르지 않는다. (1) 이미 있는 폴더면 멈춘다. (2) 암호 파일(`HEJO-RECALL-1`)이면 `cryptography`가 있는지 먼저 보고 암호를 화면에 보이지 않게 받는다. (3) SHA-256이 다르면 멈춘다. (4) `umask 077`, `tarfile`의 `filter="data"`로 푼다. (5) 두 DB의 `integrity_check`. (6) 한 트랜잭션으로 셋만 바꾼다: `db_epoch` 새 값, 기한이 지난 매일 작업은 같은 시각의 다음 날로, 파일이 없는 `head_files` 행 삭제와 이름 표시. (7) 옛 폴더에서 옮길 것을 보인다. 실패하면 새 폴더를 지운다.
끝나지 않은 글은 스크립트가 건드리지 않는다. 서버가 켜질 때 D의 이어 듣기가 Hermes 기록에서 답을 찾고, Hermes에 그 대화가 없으면 실패로 닫고 '이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요.'를 보인다(같은 주제에서는 다시 시도해도 같은 이유로 실패한다). 안내에는 '새 맥에서는 HEJO와 Hermes를 같은 시점으로 되살린다. Hermes가 더 옛 시점이면 줄 서 있던 글이 다시 실행될 수 있다'를 적는다.

**맥 앱.** 폴더 고정 방식은 그대로 둔다.
- `RecallCloudJob`에 선택 값 `data: RecallCloudCycle?`를 더하고 `tick()`이 HEJO 자료, 외부 대화 차례로 같은 함수를 돌린다. 오류는 자료마다 한 줄씩이다. 외부 대화는 목록 파일이 없을 때만 조용히 넘어가고, 해시가 다르면 `.invalid`로 보인다.
- HEJO 자료의 확인이 끝나면 SSD의 빈 파일 `icloud`의 시각만 바꾸고, 끄면 지운다.
- iCloud 파일은 `hejo-data-<번호>.hejo`. 기다림은 60초에서 600초로. 올리기 오류는 '기다리는 중'과 다른 글로 보인다.
- `enabledAt`과 '켠 뒤의 예약까지 기다리기'를 지운다. 켜자마자 주간본과 월간본을 올려 대조한다. '검증을 마쳤습니다' 확인란도 지운다.
- `open()`의 JSON 검사는 `stage()`로 옮겨 외부 대화를 되살릴 때만 본다. HEJO 자료 파일을 고르면 거절한다.
- 옛 설정(`data`가 없음)은 외부 대화를 계속 올리고 'HEJO 자료도 올리려면 자동 백업을 껐다 다시 켜세요'를 보인다.

서버와 맥 앱의 약속(두 갈래가 이것만 보고 따로 만든다): `data.json`의 `name`·`sha256`, 파일 이름 `data-날짜.bin`, 빈 파일 `icloud`, 내용은 SHA-256 32바이트 뒤 tar.gz, 응답의 `data_backup {day, cloud, trouble}`. 암호 형식은 지금의 `RecallArchive.seal` 그대로다. 예시 암호 파일은 그 함수로 한 번 만들어 BSRV에 둔다.

시험: 폴더가 없는 첫 실행, 백업 파일을 만드는 동안 헤드에게 보낸 글이 기다리지 않고 시작됨, 외부 대화 저장소가 깨진 때, 8일째 쓰기 실패 때 옛 사본 유지, 지운 글과 인증값을 바이트와 세 글자 조각으로 찾아 0곳, 알림 글의 중복, 앱이 만든 예시 암호 파일을 스크립트가 풀기, 틀린 암호·잘린 파일·외부 대화 파일 거절, 옛 앱 설정 읽기, 한쪽 자료의 오류가 다른 쪽을 막지 않음.

### S. 채팅 스크롤 (맥)
1. 목록의 실제 `NSScrollView`에서 `boundsDidChangeNotification`을 듣는다. 앱이 움직인 것이 아닌데 위로 벗어나면 그 자리에서 '떠남'을 켜고 맨 아래로 돌아오면 끈다.
2. '떠남'이면 예약된 것까지 모든 내리기가 실행 직전에 그만둔다.
3. 정착 뒤의 내리기는 실제 스크롤 뷰에서 바로 한다. 처음 여는 정착은 지금 방식이다.
4. '떠남'을 푸는 것은 맨 아래로 돌아옴, '맨 아래' 버튼, 내 글 전송, 새 대기 카드 넷뿐이다.
5. 지우는 코드: `userScrolledUp`, `followStep`의 중단 판정, 예약 전 위치 비교.
떠날 때 `rememberIfSettled`를 부른다. 알림 안에서 SwiftUI 상태를 바꾸지 않는다. 지우는 두 함수를 직접 부르는 시험 하나(`followStepResumesOnLateLayoutAndStopsWhenUserScrollsUp`)는 새 `ListFollowTests`로 옮긴다. 재현 코드는 `/tmp/hejo-scroll-probe-0818`.

### D. 글 전달
핵심: **재시작도 끊김의 하나다.** Hermes의 접수 장부는 같은 전달 번호를 한 번만 실행하고 재시작 뒤에도 기억한다. 그래서 끝을 모르는 답은 닫지 않고 `running`으로 둔 채 같은 번호로 찾아 이어 듣고, 접수된 적이 없을 때만 같은 번호로 보낸다. '확인 중' 상태, 새 열, 두 앱의 새 표시가 필요 없다.

**D4·D9 재시작 (plugin-4, db-7, engine.py).**
- `_closing`의 `CancelledError`에서는 아무것도 적지 않는다.
- `recover()`: 대기 항목 닫기는 지금처럼. 돌던 후속 전달도 지금처럼 닫는다. 앞 답이 이미 닫힌 끼워 넣기 행은 `_close_steered`로 함께 닫는다. 아직 보내지 않은 끼워 넣기(`started_at`이 비어 있음)는 일반 queued로 바꾼다. 남은 queued·running의 번호를 메모리 목록 `_unfinished`에 담는다(running 먼저, 그다음 seq 순).
- `bind_loop()`가 그 순서대로 `_run_delivery(id, resumed=True)`를 띄운다. 이미 있는 답 말풍선을 다시 쓴다.
- `_execute`: resumed이고 Hermes 세션이 있으면 `_listen`부터 부른다. `NotSubmitted`가 오면 아직 열려 있는지 확인하고 평소 길로 보낸다. `_listen`은 `_turn`의 뒤쪽을 떼어 낸 함수이고 `_turn`도 쓴다. 이어 듣기에는 빈 `ContextPlan`을 넘긴다(다시 계산하면 이 직원이 받지 않은 글이 '봄'으로 적힌다).
- 이어 듣는 답은 글 조각을 내지 않고 끝난 글로 한 번에 바꾼다(`_ReplyStream.whole`). 도구 활동과 허락 카드는 계속 나온다. 제목 표식을 떼는 `MarkStream`은 늘 켠다(제목 안내를 붙였는지 메모리에 없어, 켜지 않으면 표식 줄이 그대로 보인다).
- 줄 선 글에 시간 제한을 두지 않는다. 같은 번호라 두 번 실행되지 않고, Hermes도 자기 줄에 선 글을 시간 제한 없이 실행한다.
- 헤드 보고(`relay.py`), 깨우기, 위임의 대기 표시는 고칠 코드가 없다. 전달이 running이면 지금 규칙대로 기다리고 끝나면 한 번 보고한다.

**D3·D5 끊김 (adapter.py, hermes_gateway.py).**
- `_submit`을 `_prompt_params`(첨부를 올려 내용을 만듦)와 보내기로 나누고, 만든 내용을 들고 있는다.
- 보내는 중에 연결이 끊기거나 저장소 바쁨·내부 오류가 오면 실패로 닫지 않고 `_rejoin`으로 보낸다. 끊김 이벤트, 이어 듣기의 시작, 내 행이 결과 모름(`unknown`)이거나, 줄 서 있는데 줄이 멈췄거나(`queue_held`) 자동 접수가 아닌 다른 접수의 결과 모름이 막고 있는 `session.info`도 같은 함수를 부른다.
- `_rejoin`이 대기 목록에서 내 행을 찾으면 그 행의 `admission_id`를 `own.admission`과 `run_turn`이 이벤트를 거르는 번호로 함께 쓴다. 영수증 없이 이어 들을 때 이것이 없으면 앞서 도는 다른 차례의 완료를 내 답으로 받고, 줄 선 동안 중단해도 Hermes의 접수가 취소되지 않는다.
- `_rejoin`의 순서: 대기 목록의 내 행 → 끝난 기록이면 그 답으로 완료 → 중단한 글이면 중단으로 끝냄(다시 접수하지 않는다) → 번호도 모르고 내용을 들고 있으면 같은 내용으로 다시 접수 → 내용이 없으면 `NotSubmitted`. 대화 기록까지 든 `session.resume`을 받는다(없으면 허락 카드가 다시 뜨지 않는다).
- **이미 접수된 번호.** 접수(처음이든 다시든)의 결과가 이미 접수됐다는 뜻이면, 곧 영수증이 `terminal`이거나 `admission_conflict`이고 `data.field`가 `request_id`면, 다시 접수하지 않고 `_rejoin`을 한 번 더 부른다. 대기 목록에 있으면 이어 듣고, 기록에 답이 있으면 완료하고, 둘 다 없으면 실패로 닫는다. 이때는 `NotSubmitted`를 내지 않는다(끝없이 되풀이된다). 내용이 달라지는 때는 앞서 보낸 접수가 새 프로세스가 붙은 뒤에야 도착했고 그 사이 맥락이나 첨부 이름이 달라진 경우다.
- **한도 없이 되풀이하는 것**(`WATCH_BACKOFF_SECONDS` 간격)은 다시 붙기와, 접수됐는지 알 수 없는 오류뿐이다: 연결 끊김, `storage_unavailable`, 내부 오류, `runtime_draining`·`runtime_retired`, 새 연결이 아직 이 대화를 듣지 않는다는 `permission_denied`(`data.field`가 `subscription`). 한도를 두고 닫으면 다시 시도가 새 번호로 가서 두 번 실행된다. 그 밖의 접수 거절(`queue_full`, `invalid_params` 등)은 첫 접수와 같은 길로 실패시킨다. 멈춘 줄에서 내 접수의 취소를 확인하지 못한 때(D1)도 되풀이한다.
- **끝내는 경우 둘.** `not_found`면 '이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요.'로 실패한다. 다시 붙기가 `HermesUnavailable`로 실패하면 이미 있는 `list_profiles()`(작업 스레드)를 읽어, 그 직원이 목록에 없으면 '직원이 Hermes에서 지워져 답을 받을 수 없습니다.'로 실패한다. 목록을 읽지 못했거나 직원이 있으면 계속 기다린다. 이 규칙은 보고·깨우기처럼 사용자가 보지 않는 전달에도 같다. 새 한도나 상수는 없다.
- **헤드 기억 정리는 뺀다.** 한도 없는 다시 붙기는 번호가 `hejo_delivery`로 인정되는 전달에만 쓴다. 정리의 차례(`head-maint-`)는 중단 단추가 없고, 끊기면 `HermesUnavailable`로 바로 끝나야 H1의 대체, H6의 5분 쉬기, H8의 503이 동작한다.
- **화면에서만 멈춘 차례.** Hermes에서 계속 돌다가 허락을 기다리면 다음 글이 그 뒤에서 막힌다. 새 글을 접수하기 직전에 대기 목록에 남은 다른 HEJO 전달을 `prompt.cancel`로 취소한다. HEJO는 세션마다 하나씩만 내므로 남은 것은 버린 차례뿐이다. 이를 위해 끝난 접수의 행은 완료 이벤트에서 바로 목록에서 뺀다.
- **끊긴 순간의 자동 허락(engine.py).** 이미 허용한 요청에 자동으로 답하다 끊기면 전달을 닫지 않고 카드를 되돌려 사용자가 답하게 한다. 깨우기의 거절도 전하지 못하면 기록만 남기고 이어 듣는다.
- 대신 사용자가 멈출 수 있어야 한다. 다시 붙는 중이거나 살아 있는 연결에서 놓친 이벤트를 잇는 중이면(후속 답도 같다) `runner.interrupt`는 Hermes를 부르거나 잠금(`state.gate`)을 기다리지 않고 바로 `HermesUnavailable`을 낸다(기다리면 붙기 30초와 요청 120초에 걸려 앱의 15초를 넘는다). 엔진은 중단에서 난 `HermesUnavailable`이면 전달을 중단으로 닫고 그 전달의 작업도 취소한다(그대로 두면 세션 잠금을 계속 잡는다). 이때는 중단이 이루어진 것이므로 보고 전달의 사용자 중단 표시(`head.stopping`)를 되돌리지 않는다(되돌리면 다음 시작 때 그 보고를 새 번호로 다시 보낸다). 되돌리는 것은 전달을 닫지 않는 다른 오류뿐이다. 문구는 'Hermes에 연결되지 않아 화면에서만 멈췄습니다.'
- 중단은 듣고 있는 전달 가운데 줄에 보이는 것을 모두 취소한다. 영수증을 잃었어도 대기 목록에 보이면 그 번호를 쓴다. 취소가 거절되면 중단이 실패하고 전달은 계속된다(중단했다고 하면 나중에 실행된다). 모두 성공하면 `own.stopped`를 남긴다. 그 뒤 `_rejoin`이 기록을 읽지 못하면 되풀이하지 않고 끝내 세션 잠금을 놓는다. 중단한 글이 뒤늦게 줄에 보이면 영수증을 받았든 잃었든 취소를 확인한 뒤에만 끝낸다. 중단의 응답을 기다리는 동안(`own.stop`만 참)에는 끝내지도 다시 접수하지도 않는다. 되풀이 사이 쉬는 시간(최대 30초)은 기다린다.
- 지우는 코드: `GATEWAY_RECONNECT_ATTEMPTS`, `RECONNECT_BACKOFF_SECONDS`, 횟수 검사.
- 예외: 금고 도구를 쓴 답은 끊기면 지금처럼 '업무 결과를 확인할 수 없습니다'로 닫힌다.

**D1 결과 모름 (adapter.py).** `_clear_unknown(profile, stored, state, rows)` 하나를 둔다. 결과 모름인 행이 HEJO 번호면 `prompt.resolve_unknown`으로 푼다(다시 실행되지 않는다). 자동 접수는 Hermes가 정리하므로 세지 않는다. 다른 화면의 것이 남으면 거짓을 돌려준다. 부르는 곳은 보내기 직전(거짓이면 '다른 화면의 멈춘 작업 때문에 보내지 못했습니다')과 `_rejoin`이다. 내 행이면 푼 뒤 기록을 한 번 더 보고, 답이 없으면 'Hermes가 갑자기 꺼져 작업을 끝내지 못했습니다'로 실패한다. `_rejoin`에서 내 행이 아직 줄에 있는데 거짓이거나 줄이 멈춰 있으면(`queue_held`), 지금처럼 `_withdraw`로 내 접수를 취소하고 취소된 것을 확인한 때만 '다른 화면의 멈춘 작업 때문에 보내지 못했습니다'로 실패한다. 확인하지 못하면 닫지 않고 같은 간격으로 `_rejoin`을 다시 부른다(닫으면 나중에 실행되고 다시 시도와 겹친다).

**D2 끼워 넣기 (engine.py, service.py).** 지금 있는 '일반 전달로 바꾸기'를 `_detach_steer`로 뗀다. 거절되면(`HermesError` 전부) 바꿔서 앞 답 뒤에 보낸다. 연결이 끊겨 모르면 바꾼 뒤 자기 답 말풍선을 열고 실패로 닫아 지금 있는 다시 시도를 보인다('연결이 끊겨 전해졌는지 확인하지 못했어요. 다시 시도해 주세요.'). 끼워 넣기 행의 `started_at`은 비워 두었다가, 첨부를 모두 올리고 보내기 직전에 어댑터가 부르는 `sending`에서 적는다.

**받아들인 틈.** 새 주제의 첫 글이 Hermes 세션을 여는 몇 초 사이에 서버가 꺼지고, 다시 켜졌을 때 게이트웨이가 아직 준비되지 않았으면 실패로 닫힌다. Hermes가 받은 적이 없어 다시 시도해도 한 번만 실행된다.

**D6 다시 시도 (service.py).** 새 행을 넣는 트랜잭션 안에서, 같은 글·같은 직원의 더 나중 전달(후속·보고·깨우기 제외)이 queued·running·done이면 그것을 201로 돌려주고 새로 만들지 않는다.

**D7 중단 (engine.py).** HEJO가 중단을 보낸 번호(`_interrupting`)가 아니면 failed, `hermes_error`, 'Hermes가 작업을 멈췄습니다'로 닫는다.

**D8 압축.** `COMPRESS_TIMEOUT_SECONDS` = 660 하나를 요청(`rpc`)에 주고 바깥 실행(`pool.run`)은 거기에 연결·붙기 시간을 더한 705초로 부른다(바깥을 그대로 두면 165초에 끊긴다). 앱은 720초를 기다린다(맥은 CNET, 웹은 W). 11분을 넘으면 지금처럼 실패로 보인다. 다시 눌러도 이미 압축된 대화라 해가 없다.

**주제의 지연 표시 (status.py).** 같은 글·같은 직원에게 더 나중의 일반 전달(D6과 같은 조건: 후속·보고·깨우기 제외)이 있으면 옛 실패를 세지 않는다. 조건 하나다. 후속 전달은 원래 전달과 같은 글 번호를 쓰므로 빼지 않으면 `test_follow_up_consumers.py` 277~295줄이 깨진다.

**함께.** 제목 안내는 대기 표시가 남아 있으면 주제의 둘째 사용자 글까지 붙이고 '첫 답에만'을 '이번 답에만'으로 바꾼다(db-8). 서식 안내의 스킬 줄을 `GUIDE_TEXT`에서 떼어 `SKILL_LINE`으로 두고, 플러그인 전체 사본(`.installed-commit`이 있는 것)이 있는 직원에게만 덧붙인다(staff-9). `harness.py`의 `attached()`는 줄이 있는 안내와 없는 안내를 모두 뗀다.

지우는 코드: `CLOSED_AT_EXIT`, `_CLOSED_BY_RESTART`, `_open_follow_up`의 resumed 갈래, `_interrupt_session` 끝의 재시작 문구 UPDATE, `auto_turns.py`의 resumed 처리. `auto_turns.py`는 번호가 `hejo_delivery`로 인정되는 차례를 `issued`에 없어도 자동 차례로 넘기지 않는다(`_decide`와 `_fill` 둘 다. 앞 전달을 가리키는 `s.last`는 지금처럼 고친다). 그 답은 `run_turn(resumed=True)`만 듣는다. 값만 빼고 계속 넘기면 같은 답이 후속 말풍선에 한 번 더 나온다.

시험(실행 횟수를 세는 법은 공용 커밋 절): 도는 중 재시작, 꺼진 사이 끝남, 줄 선 글, 세 번 재시작, 접수 전에 꺼짐, 게이트웨이가 늦게 켜짐, 허락 대기 중 재시작, 재시작 뒤 중단, 보내지 않은 끼워 넣기, 앞 답이 닫힌 끼워 넣기, 다시 붙는 중에 중단한 보고(다음 시작 때 다시 보내지 않음), 영수증만 잃음(첨부 포함), 열 번 끊김, 저장소 바쁨, 닿지 않는 동안 중단, 직원 둘 가운데 하나가 먼저 끝난 뒤 재시작(본 글 표시), 결과 모름 네 경우, 끼워 넣기 거절·끊김, 같은 다시 시도 두 번, 맡긴 일이 도는 중 재시작(보고 한 번), 첫 답 도중 재시작(제목 표식이 보이지 않음).
연결 쪽(DLINK, `fake_gateway`)에 더한다: 접수를 보낸 직후 꺼지고 새 프로세스가 붙은 뒤에야 그 접수가 도착함(파일 첨부와 그새 늘어난 맥락 포함, 실행 1), 시작 전에 취소돼 기록에 없는 번호(실패로 한 번 닫힘), 다시 붙는 중 직원이 지워짐(실패로 닫히고 다음 글이 풀림), 붙기 응답이 오래 걸리는 동안 중단, 영수증 없이 다시 붙었는데 내 글이 자동 차례 뒤에 줄 서 있음(앞 차례의 완료를 내 답으로 받지 않음)과 그때의 중단(Hermes 접수도 취소됨), 다른 화면의 결과 모름이 줄을 막은 채 취소가 되는 때와 안 되는 때, HEJO 번호의 차례가 후속으로 넘어가지 않음, 정리의 차례는 끊기면 바로 `HermesUnavailable`.

옛 동작을 기대하던 시험은 새 동작으로 고친다. 재시작은 '이어 듣고 끝나면 한 번 보고'이고, 아래는 바뀌는 값이다.
- `test_follow_up_artifacts.py`: 정상 종료 뒤 남는 후속 답 행은 1이다(다음 시작 때 닫힌다).
- `test_attachment_delivery.py`: 거절된 끼워 넣기는 첫 답 뒤에 보낸다. 첨부 올리기는 2번이다.
- `test_head_dev_integration.py`: 재시작 뒤 막아 둔 문을 열어 이어진 답을 끝낸 다음 알림 하나와 보고 하나를 본다.
- `head/test_acceptance_delegation.py` 1222줄: 바로 보지 않고 `wait_for(... == "reported")`로 기다린다(R1과 어느 쪽이 먼저 들어가도 통과한다).
- `scripts/hermes/compat_follow_up.py`의 F9와 그 자체 시험: '원래 전달이 done, 답 하나, 후속 답 없음'.

연결 쪽(DLINK)과 엔진 쪽(DENG)은 `resumed`, `NotSubmitted`, 다시 붙는 중의 중단이 내는 `HermesUnavailable`로만 만난다. 둘은 연달아 합치고, 합친 뒤 공용 커밋 4의 첫 줄을 돌린다.

### H. 헤드 기억과 부탁한 알림
**H1 정리 실패 (worker.py).** 지금 `call_model`을 `_call_once`로 바꾸고 새 `call_model`이 감싼다. 자동으로 고른 전용 프로필에서 `hermes_error`가 나거나, 직원 목록은 읽혔는데 전용 프로필에만 연결되지 않으면 같은 물음을 헤드 프로필로 한 번 더 한다. `_skip_dedicated`(메모리의 참·거짓)를 켜 두고 하루 정리 때 꺼서 전용을 다시 시험한다. `epoch`는 바깥에서 한 번만 잡는다(그 사이 헤드 관리를 끈 직원의 글이 저장되지 않게). 사용자가 직접 고른 담당, 요율 제한은 대체하지 않는다. 헤드 프로필로 대체한 동안 기억 상태의 `fallback_reason`은 이미 있는 값 `internal_profile_unavailable`을 그대로 쓴다. 확인: 실패한 정리 288건의 오류 코드가 모두 `hermes_error`다(2026-12-27 DB에서 셈).

**H2 밀린 주제 (memory_store.py).** `requeue_failed()`가 한 트랜잭션에서 실패한 `summarize`의 대상을 모으고, `summarize`·`consolidate`의 실패 행을 지운 뒤 대상마다 다시 넣는다. 다시 넣는 대상은 실패로 남은 `summarize` 작업의 주제뿐이다. 정리 위치가 뒤처졌다는 이유로 다른 주제를 넣지 않는다. 부르는 곳은 `Worker.start()`와 하루 정리가 성공한 직후다. 속도는 이미 있는 시간당 60회 상한이 막는다.

**H3 고용 (사용자 결정 2026-12-27: 전용 프로필을 지켜 기본 직원의 기억과 성격이 섞이지 않게 한다).**
원인: 이 서버의 모델 연결은 Hermes에 따로 설치한 플러그인이다. 원본 없이 만든 프로필에는 플러그인이 복사되지 않아(Hermes `_bootstrap_profile_dir`) 그 모델을 찾지 못한다. `hejo-memory`의 `Unknown provider`(H1)도, 새 팀장에게 `hejo_devroom`이 없던 것도 같은 원인이다.
고침: 두 전용 프로필을 만드는 곳 하나(`hire_template.ensure_internal`)를 고친다. `clone_from="default"`와 짧은 중립 성격 글(`soul`)로 만든 뒤 `HermesAdmin.blank_profile(name)`로 비운다. `blank_profile`은 공식 명령 `hermes -p <이름> memory reset --yes`와 `memory off`를 부르고 담당 전용 도구 넷(`hejo_head`, `hejo_finance`, `hejo_devroom`, `hejo_secure_input`)을 끈다. 도구 목록을 한 번 읽어 목록에 있고 켜진 것만 끈다. 여러 번 불러도 결과가 같다.
- 두 명령은 `hermes_admin.py`가 직접 띄운다. 셸을 거치지 않고, 입력은 닫고, `HERMES_HOME`은 그 프로필이고, 시간 제한이 있다. **종료 코드가 0이 아니면 비우기 실패다**(본보기인 `machines.py`의 `_run_cli`는 종료 코드를 버리므로 그대로 쓰지 않는다).
- 두 전용 이름이 아니면 거절한다. 다른 직원의 기억을 지우는 길을 만들지 않는다.
- 고용은 전용 프로필이 이미 있어도 복제하기 직전에 매번 비운다. 전에 비우다 실패했어도 섞이지 않고, '비웠는지'를 기억할 값이 필요 없다. 정리 프로필은 이 서버에서 아직 비우지 못했을 때만 비운다(비우기에 성공한 이름을 `HermesAdmin.blanked` 집합에 메모리로만 둔다). 새로 만들 때만 비우면, 비우다 실패한 것이 다음부터 '이미 있는 이름'으로 통과해 기본 직원의 기억을 가진 채 쓰인다. 비우지 못한 물음은 헤드로 대체된다(H1).
- **전용 원본을 만들거나 비우지 못하면 고용을 실패로 끝낸다.** 기본 직원을 대신 복제하지 않는다(사용자 결정과 어긋난다). 새 직원은 만들지 않고, 이미 있는 `hermes_error`(502)로 '새 직원의 원본을 준비하지 못해 고용하지 않았어요. 잠시 뒤 다시 하거나 설정에서 고용 템플릿을 고르세요.'를 답한다. 이 오류는 `hire_template.resolve_source`가 `errors.hermes_error(…)`(ApiError)로 직접 낸다. `service.py`가 이 함수를 오류 변환 밖에서 부르므로 `HermesError`를 그대로 올리면 502가 되지 않는다. HIRE는 `service.py`(DENG)를 고치지 않고, 성공하면 지금처럼 `(이름, None)`을 돌려준다. `resolve_source`의 대체 갈래와 맥의 대체 안내(HMAC, `AgentTabViews.swift` 87줄)를 지운다. 응답에 남는 `fallback_reason`은 마무리에서 지운다. 정리 담당의 대체(H1)는 그대로다.
- 기본 직원의 스킬과 도구 연결은 함께 복사된다. 직접 고른 고용 템플릿은 지금처럼 그대로 복제한다.
- 예전 방식으로 이미 만든 `hejo-memory`와 `hejo-hire`는 코드가 지우지 않는다. 서버에 반영할 때 승인을 받아 한 번 지우면 새 방식으로 다시 만들어진다. 그때까지 정리는 H1의 대체로 된다.
- 맥 앱의 고용 요청은 60초를 기다린다(예약 명령과 같은 값, CNET). 지금은 15초다.
- 새 호환 확인은 `compat_devroom.py`에만 넣는다. `compat_devroom.py`의 '고용 원본을 기본 직원으로 지정'하던 우회를 지운다.
- 확인: 호환 검사에서 기본 직원에 기억·성격·헤드 도구를 넣어 두고 고용한다. 새 직원에는 셋 다 없고 플러그인은 있으며, 답하고, '직원 기본 모델' 저장이 통과한다. 비운 뒤에도 기본 직원의 `MEMORY.md`·`USER.md`·`SOUL.md`가 글자까지 그대로다(엉뚱한 프로필을 지우는 구현을 잡는다). 비우기 명령이 0이 아닌 값으로 끝나면 고용이 502이고 새 프로필이 없다(`test_hire_template.py` 66줄, `test_internal_profiles.py` 42줄과 95~97줄의 기대값이 바뀐다). 95~97줄처럼 전용 이름을 이미 다른 직원이 쓰는 설치에서도 비우거나 복제하지 않고 502로 끝낸다. 그때는 설정에서 고용 템플릿을 고르면 된다. `test_agent_grants.py`의 `test_hire_that_fails_halfway_still_drops_the_old_grant`는 새 직원을 만드는 단계의 실패를 보는 시험이므로 `hejo-hire`를 미리 두고 기대값은 그대로 둔다.

**H4 부탁한 알림.**
- `HeadDesk.leave_note(text)`: 헤드가 없거나, 조용한 시간이거나, '챙길 일'에 똑같은 글이 이미 있으면 아무것도 하지 않는다. 아니면 `_wake_delivery(note_ 번호, 글)`가 전달을 만들고 `Engine.say`로 바로 닫는다. `_wake_delivery` 끝의 `schedule_retry`는 지금 부르는 두 곳(부탁한 알림과 문자 깨우기)으로 옮겨, 정해진 글은 헤드 차례를 예약하지 않는다. 돌려주는 값과 key는 없다. 부르는 쪽은 조건이 참인 동안 매 주기 불러도 된다. 이벤트 루프 안에서만 부른다. 이미 있는 완료 알림으로 맥과 아이폰이 울린다.
- `Reminders.tick`: 세 번 실패한 부탁한 알림은 다음 확인 때 AI 없이 적어 둔 내용을 정해진 글로 보낸다. 도구 관문과 30분 간격은 보지 않고 조용한 시간만 지킨다. `wake_settle`은 부탁한 알림을 `failed`로 닫지 않고 `pending`으로 되돌린다.
- `context_attach.py`: 자기 글은 지금처럼 빼고, 그 글의 전달 `head_wake`가 `note_`로 시작할 때만 넣는다. `plan_context`와 `next_last_seen_seq`가 같은 조건을 쓴다. 사용자가 정해진 글에 답하면 헤드가 그 글을 본다.

**H5 (worker.py).** `_tick_loop`를 별도 작업으로 뗀다. `maybe_tick`, `_last_tick`을 지운다.

**H6 (worker.py).** 연결 불가면 5분 쉰다(`pause_reason: hermes_unavailable`). 이미 있는 요율 제한의 쉬기와 같은 길이고 `paused_until`과 `pause_reason`을 늘 함께 적는다(까닭만 남으면 스스로 풀리지 않는다). Hermes 쪽에서 끊긴 정리도 연결 불가로 본다. 범위 변경과 시간당 상한으로 멈춘 것은 쉬지 않는다. 늘어나는 간격은 두지 않는다.

**H7 재요약 (consolidate.py, summarizer.py).** 조각마다 저장하지 않고 요약 글만 들고 있다가 끝에서 한 번 저장한다. 재요약에서는 요약 글만 쓰고 결정·남은 일은 버린다(평소 정리가 이미 적었다). 도중에 실패하면 옛 요약이 그대로다. 지우는 코드: 조각마다 `full=first`로 덮던 호출.

**H8 하루 정리.** 모델 단계를 재요약보다 먼저 돌린다. 작업의 실패는 모델 단계의 실패뿐이고, 재요약은 실패한 주제만 건너뛴다(다음 날 다시 한다). 모델 단계가 성공했을 때만 `last_consolidated_at`을 적는다. 실패는 이미 있는 재시도·실패 수로 보인다. 실패한 지 24시간 안에는 새 작업을 만들지 않는다(`worker.py`). 지우는 코드: 오류를 삼키던 줄 둘(`consolidate.py` 297줄 모델 단계, 485줄 확인). 263줄은 그 주제만 건너뛰는 줄이라 남긴다. 사용자가 부른 정리(`HeadApi.consolidate`)에서 난 오류는 이미 있는 `hermes_unavailable`(503)과 `hermes_error`(502)로 답한다.

**함께.** 담당을 바꿀 때 이전 담당의 도구 목록을 먼저 읽는다(head-11). 헤드 안내에 '몇 분 넘게 걸릴 명령은 뒤에서 돌리고 시작했다고 먼저 알린다' 한 줄(server-6)과 파일을 대화에 붙이는 방법(F, G 절)을 넣고 같은 커밋에서 `HEAD_GUIDE_GEN`을 11로 올린다.

시험: 전용 실패 때 한 번 더와 완료, 대체하지 않는 경우들, 시작 때 다시 넣기와 합치기, 실패한 작업이 없는 옛 대화는 다시 넣지 않고 헤드 관리를 끈 직원의 글은 모델에 들어가지 않음, 세 번 실패한 부탁이 한 번만 남고 `sent`, 조용한 시간 뒤 남김, 같은 글 여러 번 불러도 하나, 알림 하나, 정해진 글을 남긴 뒤 `run_turn` 0번에 전달은 done, 정리 30건 중에도 확인이 제때, 둘째 조각 실패 때 요약 그대로, 재요약이 늘 실패하는 주제가 있어도 하루 정리 성공.

갈래 셋의 약속: H는 `worker.py`·`memory_store.py`·알림, HCON은 `consolidate.py`·`summarizer.py`·`api_ops.py`, HMAC은 맥 화면이다. `Consolidator.run`은 모델 단계가 실패하면 `ModelError`나 `FormatError`를 그대로 올리고 `Worker`가 그 작업의 실패로 센다. `due()`의 뜻은 그대로다. 맥이 새로 아는 값은 `pause_reason`의 `hermes_unavailable` 하나다.

### R. 서버 시작
**R1.** `Runtime`의 작업 필드 여섯을 `tasks` 목록 하나로 합친다. `_after_gateway()`가 `service._profiles()`가 될 때까지 30초마다 보고, 되면 툴셋 되살리기 → `Runtime.head_catch_up()` → 프로젝트 등록 보충(작업 스레드)을 한 번씩 한다. 한 단계가 실패해도 다음으로 간다. `head_catch_up()`은 이름, 동기 호출, 한 번만 도는 `head_caught_up`, 돌려주는 수를 그대로 둔다(부르는 시험이 많고 원래 주제에 알리는 일도 그 안에 있다). 밖으로 빼는 것은 `head_sms.recover()` 한 줄이고 지금처럼 시작할 때 바로 부른다. 지우는 코드: `build_runtime`의 동기 등록, 되풀이되는 `is None` 갈래와 취소 블록 여섯.

**R2.** (R1을 먼저 넣는다. 그러지 않으면 서버가 켜지는 동안 5~10초 멈춘다.) 플러그인 router에 lifespan을 단다(`api.py` 81줄 `APIRouter(lifespan=…)`). Hermes는 웹 앱을 만들 때 이 router를 `include_router`로 붙이고 FastAPI가 두 lifespan을 합치므로 요청이 없어도 서버가 켜질 때 불린다(Hermes와 같은 FastAPI 0.133.1로 확인. 기본값인 `plugins.isolation: in_process`일 때이고, `host`면 지금처럼 첫 요청이 켠다).
- `yield` 앞에서 환경의 `XPC_SERVICE_NAME`이 웹 서비스 이름(`app.hejo.hermes-web`)과 정확히 같을 때만 `runtime.get_runtime()`을 부른다. 게이트웨이에서는 이 값이 없거나 0이거나 다른 이름이다. 웹 서비스가 띄운 명령은 같은 값을 물려받을 수 있으므로 파일을 읽을 때가 아니라 lifespan에서만 본다. 서비스 설정은 바꾸지 않는다.
- 켜다 난 예외는 종류만 경고로 적고 삼킨다(삼키지 않으면 웹 서비스 전체가 뜨지 못한다). 그때는 지금처럼 첫 요청이 다시 켠다. `yield` 뒤에는 아무것도 하지 않는다.
- `running.json`은 도구 통로를 연 본체만 쓴다(`runtime.py`의 `_attach_tools`에서 통로를 연 바로 다음). 지우는 코드: `plugin_api.py` 21~28줄(읽히기만 해도 기록을 쓰던 블록).

**R3.** `open_receiver()` 하나를 둔다. 이미 열려 있으면 아무것도 하지 않는다. `ensure_background`가 가계부 작업을 만들기 바로 전에 한 번 부르고, 5분마다 도는 가계부 작업이 다시 부른다(작업 안으로만 옮기면 첫 요청 때 닫혀 있어 기존 시험 21개가 깨진다. 이 방식은 가계부 시험 545개가 통과했다). `Runtime.shutdown`은 작업을 모두 멈춘 뒤 수신기를 닫는다.

**함께.** `plugin.yaml`에 등록하는 훅 여덟을 적고, 적은 것과 등록한 것이 같은지 시험한다(records-16).

시험:
- R1: 등록 대역을 막아 둔 채 `/health`가 바로 200이고, 놓으면 등록이 한 번씩 된다. 직원 목록이 두 번 실패하면 뒤 작업이 미뤄졌다가 한 번만 돌고, 앞 단계가 실패해도 `head_catch_up()`이 돈다. `test_stage9_register_backfill.py` 55~116줄은 뒤 작업이 끝나기를 기다린 뒤 같은 결과를 본다.
- R2: `XPC_SERVICE_NAME` 네 값(웹 서비스 이름, `ai.hermes.gateway`, `0`, 없음)에서 요청 없이 앱만 켜면 첫 경우만 본체와 `running.json`이 생긴다. 별도 프로세스에서 돌린다(`test_plugin_layout.py` 84~135줄이 본보기. 시험용 연결은 lifespan을 저절로 열지 않는다). 켜기가 한 번 실패해도 앱은 뜨고 다음 요청이 다시 켠다. `test_running_record.py` 195~218줄은 '읽기만 하면 기록이 없다'로 바뀐다.
- R3(`test_finance_integration.py`): 포트를 잡아 둔 채 켜면 수신기가 없고, 포트를 놓은 뒤 다음 주기에 열려 받기가 200이다. 열려 있으면 다시 불러도 같은 수신기다. 끌 때는 가계부 작업이 멈춘 뒤 닫힌다. 고치지 않고 다시 돌릴 것: `test_finance_cashflow.py`, `test_finance_tool.py`, `test_finance_open_banking.py`, `test_finance_workspace.py`.

### C. 맥 앱 연결
**C1.** `TerminalModel`의 `retry` 작업 하나. 처음 연결에 실패하면 이미 있는 `EventResubscribePolicy`가 정하는 간격(1~30초)으로 다시 연결한다. 다시 시도할지도 그 판단을 그대로 쓴다. 새 결과를 반영할 때, 직접 연결할 때, 끌 때 취소한다. 재시도 동안 화면 상태는 바꾸지 않는다.

**C2.** HejoCore의 `SessionTransport` 하나가 모든 요청에 지금 쿠키를 싣고, 응답의 새 쿠키를 받아 저장한다. 이미 가진 이름이고 비지 않았고 만료되지 않은 것만, 보낸 쿠키가 지금 쿠키와 저장된 쿠키와 같을 때만 바꾼다. 만드는 곳은 `HejoConnector` 한 곳이다. 연결할 때 401을 받으면 확인한 값이 아직 저장돼 있을 때만 지운다. **받아들인 틈**: 저장된 값을 확인하고 쓰는 두 줄 사이에 로그아웃이나 새 로그인이 끼면 앞의 로그인이 되살아날 수 있다. 키체인에 조건부 저장이 없어 막으려면 잠금 하나를 로그인 경로 전체에 둘러야 한다. `sendVault`를 `HTTPTransport`의 요구 사항으로 올리고 확장에 `send`를 부르는 기본 구현을 둔다(시험용 전송은 고치지 않는다). `SessionTransport`는 감싼 전송의 `sendVault`로 직접 넘긴다. 전송 종류를 가르던 갈래 셋을 지운다. 같은 커밋에서 기기 열쇠의 쿠키 부분을 지워 주소만 남기고, `DeviceCoordinator`는 연결 번호가 바뀔 때만 채널을 새로 만든다. 옛 기기 허용은 옮기지 않는다(업데이트 뒤 한 번 다시 켠다. `CHANGELOG`에 적는다).

**C3.** 쓰던 것을 비우는 줄들을 `dropWork()`로 옮긴다. 부르는 곳은 연결한 서버의 `health.dbEpoch`가 전과 다를 때와 연결 해제·종료(`stopSession()` 다음)뿐이다.
- 옮기는 것: `presentation.resetSession()`, `drafts`, `draftHeads`, `dropSends()`, `overlay = nil`, `readingPositions`, `devRooms.reset()`, 아티팩트 만들기 창의 글, `generalReturn` 비우기. `stopSession()`에는 `presentation.invalidateLoad()`만 남기고 연결마다의 상태(`browserNoteTracker`, `readReporter` 등)는 그대로 둔다. `TerminalModel.swift` 1356줄의 `lastHeadTopic = nil`을 지운다.
- 새 주제 카드(`TopicStartCard`)는 연 프로젝트와 그때의 헤드를 갖는다. 다시 이어진 뒤 다른 프로젝트가 골라져 있으면(가계부에서 쓰던 글, 사라진 프로젝트) 보내기를 막고 카드에 까닭을 보인다. 이미 보낸 요청은 프로젝트가 정해져 있어 그대로 다시 보낼 수 있다. 헤드가 바뀌었다는 안내도 같은 자리(`topicStartWarning`)에 보인다.
- 끊길 때 보던 자리를 이미 있는 `generalReturn`에 적는다. 고른 프로젝트가 있고 가계부가 아닐 때만 적는다. 다시 이어지면 `selectProject(id, topic:)`로 그것을 연다. 관제실은 목록에 없어도 이 길로 열린다. 서버가 없다고 하면 첫 프로젝트로 간다.
- 보내기와 첨부에서 연결 번호를 견주던 곳을 지운다. `post`도 서버가 받았다고 답했으면 연결 번호와 상관없이 보낸 것으로 본다.
- Hermes는 로그인한 사람을 모두 한 소유자로 다루므로 계정은 견주지 않는다.
- 값이 바뀌는 시험: `TerminalModeIntegrationTests` 159~216줄의 둘(다시 연결하면 쓰던 글을 버린다던 시험), `CardHoldingFlowTests`(다시 연결한 뒤 topic_b, 이어서 topic_z → topic_b → topic_z), `RunwayDirectorTests`(proj_b 사용량 2회, 1,200,000), `HeadDevRoomsTests`(같은 `dbEpoch`면 남는다).

**C4.** 처음 연결과 다시 연결 모두에서 헤드 읽기를 이벤트 읽기와 별도 작업으로 한다. 실패하면 C1과 같은 `EventResubscribePolicy`의 판단과 간격(1~30초)으로 다시 읽는다. 이 작업만의 규칙은 두지 않는다. 요청 번호가 바뀌면 저절로 멈춘다.

**C5.** 가벼운 창에만 있던 '설정을 못 읽음'과 [다시 읽기]를 전체 창도 쓴다. 모르면 '미확인'이고 그때 Shift-Tab은 아무것도 보내지 않는다. [다시 읽기]가 전체 창에서도 되게 `retryLightComposerSettings`의 `lightReady` 조건을 푼다. 지우는 코드: `isLight` 갈래와 기본값 `.ask`.

**U3.** 보관 목록과 프로젝트 목록을 `after`로 끝까지 읽는다(지금은 둘 다 `before`를 쓴다). 관제실도 읽는다. 가계부는 앱이 그 공간의 id를 이미 알 때만 읽는다(물어보기만 해도 공간이 생긴다). `PluginSettingsAPI`에 기본값이 `nil`인 `financeProjectID` 인자를 두고 `AppDelegate.swift` 64줄이 `model.financeProject?.id`를 넘긴다.

**D8의 맥 쪽.** `sendJSON`에 제한 시간 인자를 더해 압축은 720초, 고용은 60초.

**함께.** 못 읽는 이벤트는 `PluginClient.events` 안에서 `.unknown`으로 넘겨 번호를 나아가게 한다(mac-11). `openTopic`이 읽은 주제를 그대로 넘기고 단건 조회는 두 번까지, 실패하면 알린다(mac-12). 되돌리기 요청의 번호는 `"undo-" + 메시지 번호`(mac-13, `ControlInventoryMessageTests`의 기대값은 `"undo-msg_c"`). 서버를 지울 때 전환이 되면 바로 `reload()`(mac-14).

시험: 두 번 실패한 뒤 연결, 새 쿠키가 다음 요청 넷(보통·금고·이벤트·내려받기)에 실림, 로그아웃 뒤 늦은 응답, 다시 로그인해도 기기 허용이 남음, DB 번호가 같을 때와 다를 때의 초안, 두 번째 프로젝트와 관제실에서 쓰던 새 주제가 그곳으로 감, 보내는 중 다시 연결해도 한 번만 남음.
- C4(`PendingDeliveryTests.swift`): 첫 연결과 다시 연결에서 `/head`가 한 번 시간 초과하고 다음에 성공하면 요청이 2건이고, 금고 요청 읽기가 돌고 통화를 시작할 수 있다. 401·403이면 되풀이하지 않는다. 연결이 바뀌면 옛 되풀이가 멈춘다. 기다림은 이미 있는 `waitBeforePendingRetry` 대역으로 넘긴다. 기본 시험 서버에 `/head`가 없어 되풀이가 돌면 `Terminal/Support/TerminalHarness.swift`의 기본 장면에 '지정 없음' 답을 둔다(앱에 404 예외를 넣지 않는다).
- C5(`LightComposerTests.swift`, 140~171줄을 전체 창 720pt로): 직원 설정을 못 읽으면 '미확인'과 [다시 읽기]가 보이고 Shift-Tab 뒤 PUT이 0건이다. 다시 읽히면 실제 값이 보이고 Shift-Tab이 PUT을 한 번 보낸다.

갈래 둘: CNET(C2, U3, D8의 맥 쪽, 고용 60초, mac-11, mac-14)과 CTERM(C1, C3, C4, C5, mac-12, mac-13). 서로 부르는 이름은 모두 이미 있는 것이다. 합친 뒤 C-02와 C-03을 함께 시험한다(공용 커밋 4).

### O. 개발실·승인·업데이트
**O1.** 입력칸마다 '결과를 아직 모르는 요청' 하나만 둔다. 요청 번호와 보내는 동작을 함께 들고 있다가 같은 칸에서 다시 보내면 그대로 다시 부른다. 그 칸의 글·사진·받는 쪽이 바뀌면 버린다. 503이면 남기고, 확실한 거절이면 버린다. 메시지·탭·새 탭 보내기 셋을 `perform` 하나로 모은다. `perform`에서 상태 읽기를 빼고 셋 모두 '성공 → 글 비움 → 상태 읽기' 순서로 한다. 새 프로젝트 만들기는 503 뒤에도 `pendingCreates`를 남긴다. 돌아온 작업 번호가 보낸 것과 다르면 '모름'으로 다룬다(records-17의 3).

**C3의 개발실.** 연결 번호가 바뀌면 `health()`의 `dbEpoch`를 읽어 같으면 연결 번호만 바꾸고 목록을 다시 읽는다. 다르면 지금처럼 비운다. 읽지 못하면 비우지도 보내지도 않는다. 설정의 서버 값이나 담당이 바뀌면 비우는 지금 동작은 그대로다(그래서 같은 서버의 다른 주소로 바꾸면 채팅 글은 남고 개발실 글은 비워진다). [연결 해제]를 위해 OMAC이 `StudioWorkspaceModel.dropWork()`(지금의 비우기를 부른다)를 만들고, UPD가 `TopicDeletionNotice`에 개발실 모델만 돌려주는 읽기 전용 목록을 만든다. 잇는 한 줄은 통합 담당이 넣는다.

**O2.** `jobs.py`의 `tick()` 첫 조회에 `AND archived=0`. `studio/test_head_link.py` 481줄의 기대값은 취소된 작업과 보관된 작업을 함께 뺀 수다.

**U1.** `VaultConsentCard`에서 `operation`과 사라질 때의 취소를 지운다. 두 번 누름은 이미 있는 검사가 막는다.

**U2.** `hasUnsentWork` 하나에 통화 중, 새 주제 카드의 글, 고치던 아티팩트, 아티팩트 만들기 창의 글, 개발실의 글과 카드에 고르거나 적던 답을 더한다. 개발실은 `TopicDeletionNotice`의 약한 참조 목록에서 `hasUnsentWork`를 본다(이름과 뜻은 OMAC이 바꾸지 않는다). 묻는 글은 하나다.

**plugin-11.** `basesync.pushed(checkout, branch, commit)`이 원격을 새로 읽어 그 커밋이 들어 있는지만 본다. 읽지 못하면 '모름'이다. 지문은 남기지 않는다.

시험: 응답을 잃은 뒤 모델을 바꿔도 같은 번호, 글을 고치면 새 번호, 화면에서 시작된 것을 보고 칸을 비운 뒤 같은 짧은 글을 보내면 새 번호, 두 번 눌러도 한 번, 연결 번호만 바뀌면 글이 남고 DB 번호가 다르면 비움, 실제 뷰에서 [허용] 한 번, 통화·새 주제·개발실·아티팩트 각각 업데이트 보류(조용한 설치는 하지 않고, 직접 누르면 한 번 묻는다. 대역으로 끼운 `canInstallQuietly` 말고 `attach(terminal:…)`로 실제 창을 이어 본다. 본보기는 `WindowSeenConsumersTests`).

### V. 맥 설정·아티팩트
- mac-15: 보이는 목록이 비면 이어서 읽는 조건 하나.
- mac-16: 화면에서 `perform` 뒤에 부르는 `endSelection` 다섯(`ArtifactPick.swift` 35·40·42·159줄, `ArtifactDialogs.swift` 26줄)을 지운다. 내보내기(`ArtifactPick.swift` 84줄)는 `perform`을 거치지 않으므로 남긴다. 일부만 됐으면 된 것만 뺀다.
- records-7: 범위를 `ContractConstants`에서 읽는다(1~3600초).
- records-4: 가벼운 창의 목록도 `TopicWaiting.status`를 쓴다.
- records-17의 1: 스킬 설명을 저장하기 전에 화면이 그대로인지 본다(시험은 `SkillMarketButtonTests.swift`).

### W. 아이폰 웹앱
- **W1.** 보안 화면의 입력칸을 `textarea`로 바꾸고 `maxlength`를 뺀다. 1~2000자와 줄바꿈·탭을 받는다. 검사를 통과한 뒤에만 칸을 비운다. 보안 입력 카드의 64자는 그대로다.
- web-3: 다른 기기에서 지워진 주제에 쓰던 글이 있으면 이미 있는 확인 창에 보이고 '쓰던 글 복사'를 준다. 열려 있지 않은 주제는 목록에서 빠졌을 때 지워졌는지 읽어 본다. 창이 떠 있는 동안 다른 주제도 지워졌으면 글을 이어 붙이고, 새 판 안내는 다음에 이어질 때로 미룬다.
- web-5: 처음 읽은 `main.js`의 `etag`를 기억하고, 다시 이어질 때 다르면 이미 있는 확인 창으로 '새 판이 있어요 · 다시 열기'를 한 번 묻는다. 서버 응답은 바꾸지 않는다.
- plugin-10: 애플 서버가 두 번 이어서 거절하면 등록을 지운다. 그러면 이미 있는 '알림이 꺼졌어요 · 다시 켜 주세요' 배너가 뜬다. 닿지 못한 것은 세지 않는다.
- D8: `compressMs` 720000.

### I. 설치·게시
- **I1.** 준비 폴더 `.install-hejo_app` 하나에 다 만든 뒤 바꿔 끼운다. 직원 사본은 `.installed-commit`이 있거나, `dashboard/`가 있거나, 준비 폴더가 남아 있으면 다시 설치한다. 끊긴 사본이 스스로 고쳐진다. 작은 설치는 건드리지 않는다.
- **I2.** 설치가 게이트웨이까지 다시 켜고(`gateway restart --detach`), 그것이 된 뒤에만 기본 사본의 표식을 적는다. 실패하거나 거절하면 표식 없이 실패로 끝나고 게시도 이미 있는 규칙으로 거절된다. 진행 중인 답이 있으면 Hermes가 묻는다. 그 답이 끝나면 새 플러그인으로 바뀐다. 순서는 설치 → `service.sh restart` → 게시다. 옛 커밋을 주어도 같은 길로 되돌아간다(본체와 직원 사본이 모두 그 커밋). 본체의 표식이 없는 동안 금고 직원 확인(`vault_staff_install.py`)은 표식 비교만 건너뛰고 파일을 본체와 대조한다. 그래야 재시작을 기다리는 동안 금고 요청이 막히지 않는다.
- `gate.sh`: 자기가 맡은 네 값 말고는 옛 `gate.env`의 줄을 그대로 옮긴다. 비밀번호를 바꿔도 백업 볼륨과 가계부 포트가 남는다.
- web-4: `serves()`가 크기 대신 SHA-256을 본다.
- records-18: `rollback.sh`에서 옛 `hejo`를 켜는 단계를 지운다.
- records-6: 릴리스 안내에 웹앱 브라우저 시험 한 줄.
- `publish-app.sh`와 패키징 안내에서 실행 기록이 '플러그인이 마운트될 때' 생긴다는 말을 '본체가 켜질 때'로 바꾸고, 다른 프로세스가 기록을 덮어쓸 수 있다는 설명을 지운다(R2). 판정은 그대로다.
- 안내: 되살리는 순서, 되돌리는 순서(`handoff.md` 6절), 담는 것과 담지 않는 것(B), 호환 검사의 고용 설명(H3).

### E. 예약
- plugin-8: `Results._unread`에 처음 못 읽은 시각을 함께 두고, 30분이 넘으면 그 대화에 '<시각>부터 이 예약의 결과를 대화로 가져오지 못하고 있어요.'를 한 번 남긴다(같은 글이 있으면 남기지 않는다). 이미 있는 쓰기 함수를 쓴다. 30분을 넘겼는지는 `Results.unread_since(profile, job_id)` 하나가 정하고(넘겼으면 처음 못 읽은 시각을 API 시각 글자로, 아니면 `None`), `GET·PUT /schedules`가 같은 값을 ScheduleLink의 선택 키 `unread_since`로 준다(아니면 키 생략). 맥 예약 화면은 대화로 받는 예약에 이 값이 있으면 '<시각>부터 결과를 대화로 가져오지 못하고 있어요'를 확인할 일로 보인다(`ScheduleStatus.of`의 조건 하나). DB에는 적지 않는다. 예시 `schedules-list-ok.json`은 연결 `a1b2c3d4e5f6` 하나에만 이 키를 넣고, E를 합칠 때 통합 담당이 예시만 담은 `contract:` 커밋을 만들고 바로 다음 커밋에 E의 코드와 시험을 넣는다(공용 커밋에 먼저 넣으면 E를 합칠 때까지 다른 갈래의 시험이 실패한다).
- records-13: `_has_result`의 `>`를 `>=`로.
- db-4: 헤드가 만드는 예약의 글 끝에 '이 예약에서는 hejo_head 도구를 쓸 수 없으니 쓰지 말고 하세요.'를 붙인다. 만들 때와 고칠 때 같은 함수로 붙이고, 이미 있으면 다시 붙이지 않는다. 중복 막기는 붙이기 전의 글로 한다.

### T. 문자 (head-3, H를 합친 뒤)
주기의 `_read`가 실패하면 메모리 값 `trouble`에 까닭과 처음 시각을 적고 성공하면 비운다. 이번 주기에 실패했고 10분이 넘었으면 `leave_note('<시각>부터 새 문자를 확인하지 못하고 있어요…')`. 뒤에 까닭과 할 일(이미 있는 `HELP` 문구)을 붙인다. DB에는 적지 않는다. 헤드의 설정 목록에는 까닭을 따로 넣지 않는다. 그 자리는 켬·끔만 다루고 다른 글을 넣으면 확인 카드 판정에 예외가 생긴다. 끊긴 것은 위의 안내로 바로 알게 된다.

### G. 가계부·파일 안내
- **F** (server-2): 기록된 실패 시각 16개 가운데 12개가 관제실에서만 났다(2개는 관제실과 일반 프로젝트가 겹치고 2개는 짝을 찾지 못함). 관제실에는 작업 폴더가 없어서 헤드가 가리킨 파일을 받을 자리가 없다. 이미 있는 헤드 저장소를 그 자리로 쓴다.
  - 규칙 하나: 헤드의 답에서 `file` 펜스의 `path`가 `hfile_`로 시작하면 헤드 저장소의 그 파일이고, 나머지는 지금처럼 작업 폴더의 파일이다. 어느 프로젝트에서나 같다.
  - 서버(공용 커밋): `HeadFiles.read(file_id) -> (이름, 내용)`을 더한다(`O_NOFOLLOW`, `ARTIFACT_FILE_MAX_BYTES`까지). `artifacts/files.py`의 `collect`에 `saved=None` 인자를 더해 그런 `path`는 이 함수로 읽고, 확장자와 앞머리 검사는 같은 코드를 쓴다. 수정 시각은 보지 않는다(번호로 가리키고 저장소의 파일은 고쳐지지 않는다). 작업 폴더는 나머지 펜스가 있을 때만 연다. `engine.py`의 `_artifact_files`는 받는 직원이 헤드일 때 `self.head.files.read`를 넘긴다. 디스크는 지금처럼 `head/files.py`만 닿는다.
  - 헤드 안내(H): 'file_save로 넣은 파일을 이 대화에 붙이려면 여는 줄을 ````hejo-artifact id="report" type="file" title="보고서" path="받은 file_id"로 쓰고 안을 비운 채 닫는다. hwp는 PDF로 바꿔 넣는다.' 헤드 안내에 두면 이미 있는 대화에도 새로 간다.
  - 일반 프로젝트의 파일 안내(G): '작업 폴더 밖에 만든 파일은 `cp`로 복사한 뒤 낸다(`mv`·`cp -p` 금지). hwp는 PDF로 낸다'를 같은 줄에 넣는다. 줄 수는 늘리지 않는다.
  - 시험: 관제실에서 저장소에 넣은 PDF가 답에 붙음, 없는 번호·받지 않는 형식·한도 초과는 붙지 않고 답은 완료, 다른 직원의 답에서 같은 `path`는 붙지 않음, 작업 폴더의 파일은 지금과 같음.
- head-10: 재처리와 처음 처리가 조건 함수 하나를 함께 쓴다.
- head-11: 총괄을 바꿀 때 이전 담당의 도구 목록을 먼저 읽는다.
- head-9: 이미 저장된 경로와 글자가 같으면 다시 검사하지 않는다.

### Q. 시험만
- records-19: 뒤 시험은 `/Users` 밖의 파이썬으로 돌리거나 이유를 적고 건너뛴다. 앞 시험은 상대가 다 보낼 때까지 읽은 뒤 답한다.
- staff-13: 엔진이 없으면 그 시험만 실패한다(`Issue.record`로 적고 빈 엔진을 준다. `try? #require`는 실패를 적지 않아 쓰지 않는다. 부르는 쪽은 바꾸지 않는다).

### 항목별로 더할 시험
위 절에 시험이 적혀 있지 않은 것이다. '바뀜'은 옛 동작을 기대하던 시험의 값이 바뀐다는 뜻이다.

| 갈래 | 항목 | 볼 것 (자리) |
|---|---|---|
| DLINK | D8 | 압축은 `rpc` 660초와 `pool.run` 705초, 다른 변경은 120초와 165초 그대로 (`test_hermes_gateway.py`) |
| DENG | D7 | 대본 `Complete(status="interrupted")`면 전달 failed·`hermes_error`, 주제 DELAYED, 다시 시도 201. 바뀜: `test_ac5_delivery.py`의 `test_interrupted_turn_is_cancelled_not_delayed`, `test_stage6_activities.py`의 cancelled 경우, `test_search_attachments.py` 136줄. 사용자가 누른 중단(`test_stage6_send.py` 640~665줄)은 그대로 통과한다 |
| DENG | 지연 표시 | 같은 직원의 전달이 failed → done이면 DEPARTED, failed → failed면 DELAYED, failed → running이면 BOARDING, 다시 시도를 사용자가 중단하면 DEPARTED. 두 직원 가운데 하나만 성공하면 DELAYED (`test_status.py`). `test_follow_up_consumers.py`는 고치지 않고 통과한다 |
| DENG | db-8, staff-9 | 첫 답에 제목이 없으면 둘째 사용자 글까지 안내가 붙고 셋째에는 없다(바뀜: `test_hv12_topic_title.py` 87~103줄). 전체 사본이 있는 직원에게만 스킬 줄이 붙는다 (`test_stage10_format.py`) |
| H | H6 | 연결 불가와 Hermes가 끊은 정리는 `paused_until`이 5분 뒤, 시도 수 그대로, 5분 뒤 다시 돈다. 범위 변경과 시간당 상한은 쉬지 않는다. 바뀜: `test_hermes_down_releases_job_without_using_attempt`, `test_interrupted_turn_releases_job` (`head/test_worker.py`) |
| H | server-6 | 안내에 새 줄이 있고 이미 있는 대화에 한 번 다시 붙는다 (`head/test_acceptance_head.py`). 모델이 실제로 먼저 알리는지는 시험할 수 없다 |
| HCON | H8 | 모델 단계가 실패하면 `last_consolidated_at`이 그대로이고 `ModelError`가 올라온다 (`head/test_consolidate.py`). 직접 부른 정리의 502와 503 (`head/test_api_ops.py`) |
| H, G | head-11 | 이전 담당의 `list_toolsets`만 실패하면 요청이 실패하고 `set_toolset`이 0건이며 담당과 번호가 그대로다 (`head/test_acceptance_head.py`, `test_finance_lead.py`) |
| CNET | D8, 고용 | 요청에 실린 제한 시간이 압축 720초, 고용 60초, 나머지는 그대로 (`ActivityAndAttachmentTests.swift`, 요청을 그대로 적는 `ScheduleClientTests.swift` 11~35줄이 본보기) |
| CNET | U3 | 둘째 쪽의 보관 주제(51번째)와 둘째 쪽 프로젝트의 보관 주제가 나온다. `after`가 없으면 더 읽지 않는다. 가계부 공간을 모르면 그 요청은 0건이다 (`AppAdaptersTests.swift`) |
| CNET | mac-11, mac-14 | 모양이 틀린 이벤트 뒤의 정상 이벤트까지 받고 번호가 나아간다 (`SSEParserTests.swift`). 로그인 정보 삭제가 실패해도 '이 Mac'이 사용 중으로 보인다 (`ConnectionSettingsViewTests.swift`, 이미 있는 `failDelete`) |
| CTERM | mac-12 | 단건 조회가 한 번 실패하면 열리고, 두 번 실패하면 알리고 보던 주제에 머문다 (`PendingDeliveryTests.swift`) |
| ODEV | O2, plugin-11 | 보관된 작업만 있으면 접속 0번, 하나라도 살아 있으면 그 작업만 (`test_development_archive_tabs.py`. 바뀜: `test_head_link.py` 481줄). 원격에 커밋이 있으면 참, 없으면 거짓, 못 읽으면 모름 (`test_basesync.py`), 작업의 사본을 본다 (`test_development.py`) |
| V | mac-15, mac-16 | 첫 40개가 모두 가려지면 이어 읽고 다음 쪽이 없으면 멈춘다. 105개 중 둘째 묶음만 실패하면 100개가 빠지고 5개가 고른 채 남는다. 내보내면 고르기가 끝난다 |
| V | records-4, records-7 | 가벼운 목록의 상태가 `TopicWaiting.status`와 같다. 1과 3600은 저장되고 0과 3601은 보내지 않는다(바뀜: `SettingsEffectTests.swift` 769·781줄) |
| W | web-3, web-5 | 쓰던 글이 있는 주제가 없어지면 그 글을 담아 한 번 묻고, 없으면 묻지 않는다. `etag`가 다르면 한 번 묻고, 같거나 못 읽으면 묻지 않는다 (`session.test.mjs`) |
| W | plugin-10, D8 | 거절이 두 번 이어지면 등록이 없어지고, 사이에 성공이나 503이 끼면 남는다 (`test_push.py`). 압축은 720000 (`api.test.mjs`) |
| I | I1, I2 | 표식 없이 `dashboard/`가 남은 사본과 준비 폴더만 남은 사본은 다시 설치되고 `plugin.yaml`만 있는 작은 설치는 그대로다. 게이트웨이 재시작이 실패하면 종료 코드가 0이 아니고 표식이 없다. 옛 커밋을 주면 본체와 직원 사본이 모두 그 커밋이다 (`test-install.sh`, 가짜 hermes에 재시작 명령을 더함). 표식이 없으면 게시가 거절된다 (`test_publish_script.py`) |
| I | web-4, records-18, `gate.sh` | 크기가 같고 내용이 다르면 새로 올린다 (`test_publish_script.py`). `rollback.sh`가 옛 `hejo`를 켜지 않는다. 비밀번호를 바꿔도 다른 줄이 남는다 (`test-service-race.sh`, 가짜 tailscale·launchctl·상태 응답) |
| E | records-13, db-4 | 시작 시각이 같으면 남고 더 이르면 지워진다 (`schedules/test_maker.py`). 헤드가 만든 예약의 끝에 안내가 한 번 있고 고쳐도 한 번이며 중복 막기는 그대로다 (`head/test_tool_schedule.py`) |
| T | head-3 | 끊긴 지 10분 전에는 안내가 없고 뒤에는 같은 글로 부른다. 한 번 성공하면 새로 센다. DB에 까닭이 없다 (`sms/test_watch.py`) |
| G | head-9, head-10 | 저장된 폴더가 없어져도 다른 폴더를 끄는 저장이 되고, 새로 넣는 없는 폴더는 400이다 (`head/test_claude_api.py`). 다시 처리한 결과가 처음과 같고 두 번 적히지 않는다 (`test_finance_inbox.py`) |

## 2. 계약에서 바뀌는 곳
시작 승인이 이 문구 변경의 승인이다. 응답에 새로 생기는 키는 `data_backup`과 `unread_since` 둘이고 없는 서버도 읽는다. 없어지는 키는 고용 응답의 `fallback_reason` 하나이고 옛 앱은 없는 값으로 읽는다. 이벤트, 경로, 오류 코드, DB 열은 더하지 않는다.

| 자리 (`docs/api-contract.md`) | 바꾸는 것 |
|---|---|
| 1절 표, 1.5절, `hermes_surface.json`, 새 예시 `hermes/ws-prompt-resolve-unknown.json` | `prompt.resolve_unknown`, `hermes memory reset`·`memory off` 추가(모두 1.0.2부터 있음) |
| 2절 378·405·406·428줄 | `TurnRequest.resumed`, `AutoTurn.resumed` 삭제, 응답을 잃으면 같은 번호로 다시 찾음, 이미 접수된 번호의 거절은 이어 듣기, 재접속 한도 없음(지워진 직원과 없어진 대화는 실패), `create_profile`의 `soul`, `blank_profile` |
| 3절 상수 | `COMPRESS_TIMEOUT_SECONDS` 660, 정리의 연결 불가 쉬기 5분, `HEAD_GUIDE_GEN` 11 |
| 5절 901·917줄 | `pause_reason`에 `hermes_unavailable`, `last_consolidated_at`은 모델 단계까지 성공한 때 |
| 6절 1191~1197·1212·1270·1277·1281·1282줄, 10절 1989줄 | 거절된 끼워 넣기, 사용자가 하지 않은 중단, 다시 시도의 중복, 재시작 뒤 같은 답을 이어 들음 |
| 6절 1241줄 | 압축은 660초까지 기다림 |
| 1.4절 120줄, 6절 1289~1303줄, 694행 | 두 전용 프로필은 기본 직원에서 복제한 뒤 기억·성격·담당 전용 도구를 비움(지금은 '원본 없이 생성'). 고용은 전용을 준비하지 못하면 502이고 아무것도 만들지 않음(지금은 기본 직원 복제와 `fallback_reason`). 정리는 전용이 실패해도 헤드 |
| 5절 810줄(ScheduleLink), 6절 1591줄, 예시 `plugin/schedules-list-ok.json` | 선택 키 `unread_since` |
| 6절 1379~1382줄 | 세 번 실패한 부탁한 알림은 정해진 글로 남기고 `sent`, 알림 확인은 정리와 별도 주기, 정해진 글의 규칙 |
| 6절 1316줄, 10절 1831·1874·1201줄 | HEJO 자료 백업(담는 것, 보관 기간, `data_backup`), 지운 대화는 백업이 만료될 때까지 남을 수 있음 |
| 6절 1343·1358·1398·1444·1085·1112줄 | 저장된 기억 폴더, 직접 부른 정리의 오류, 문자 끊김 안내, 두 번 거절된 알림 등록, 푸시 재확인, 보관된 작업 |
| 6절 1457줄(헤드 저장소)·1543줄(파일 사본) | 헤드의 답에서 `path`가 `hfile_`로 시작하면 헤드 저장소의 파일 |
| 8절 1691줄 | 지연은 직원마다 마지막 일반 전달로 봄 |
| 9.4·9.5·9.7·9.8절, 1.10절, 1.12절 | 서식·제목·헤드·파일 안내, 예약의 못 읽음 안내 |
| 1.8절, 6절 953줄 | 새 쿠키를 저장함, 기기 열쇠는 서버 주소 |
| 11.1절 | 읽지 못한 이벤트는 건너뜀 |
| 14절 표, `ContractExampleTests.swift`의 이름 목록 | 새 예시 하나 |
| `docs/ARCHITECTURE.md` 55·97·150~160·168·176·196·316줄, `AGENTS.md`의 Hermes 표면 줄과 헤드 줄(36) | 웹 서비스는 시작할 때 본체를 켜고 그 밖의 프로세스는 첫 플러그인 요청 때 켬, `running.json`, 고용 원본, 백업(`data_backup.py`는 헤드 파일을 읽기만 하고, 알림 등록과 가계부 기기 값은 메모리 사본에서만 지운다) |

## 3. 먼저 확인할 것
**0단계. 계약을 고정하기 전에 통합 담당이 한다.** `scripts/hermes/check_compat.py`에 셋을 넣고 `check-compat.sh`로 돌린다(실패한 항목의 이름을 찍는 records-16도 함께).
- 같은 번호와 같은 내용으로 다시 접수하면 새로 실행하지 않는가. 게이트웨이를 다시 켠 뒤에도 그런가.
- 끝난 번호를 같은 내용으로 다시 접수하면 `terminal` 영수증이 오는가. 다른 내용이면 실행 없이 `admission_conflict`와 `data.field: request_id`가 오는가.
- 연결을 끊고 새 연결로 붙으면 돌던 차례를 이어 듣고, 끝난 답을 기록에서 찾는가.
하나라도 아니면 D를 멈추고 계획을 다시 낸다. 나머지 갈래는 그대로 간다.

H3의 새 직원 확인(위)은 HIRE를, R2의 '요청 없이 본체가 켜진다'는 R을 합친 뒤에 같은 검사로 한다. 켜지지 않으면 R2만 멈추고 까닭을 찾아 그 부분의 계획을 다시 낸다. 첫 요청이 켜는 지금 방식은 그대로 동작하므로 나머지는 계속 가고, 그때까지 R-01의 '요청 없이' 조건은 미충족으로 보고한다. 첫 요청 방식으로 두고 끝내려면 사용자에게 묻는다. 설치형 모델 연결까지는 임시 Hermes로 흉내 내지 못하므로, 서버에 반영한 뒤 새 직원 하나로 직접 확인한다.

만들면서 볼 것: 휠과 스크롤 막대가 같은 알림을 내는지(S). 다시 이어 듣는 답은 기기 연결 정보가 없어 맥 기기 작업을 못 할 수 있다. 직원이 이유를 답하는지(D). 실제 웹 서비스에서 launchd의 `XPC_SERVICE_NAME`이 본체까지 이어지는지(R2. 반영한 뒤 맥 앱과 아이폰 웹앱을 닫고 `service.sh restart`를 한 다음, 요청을 보내기 전에 `running.json`의 pid가 9119를 듣는 pid와 같은지 본다. 다르면 지금처럼 첫 요청에서 켜진다).

사용자만 확인할 수 있는 것: 아이폰에서 여러 줄 입력칸으로 바꾼 뒤 문자 인증번호 자동 채우기와 글 복사, 실제 트랙패드 스크롤, 실제 iCloud 올리기와 다시 받기.
