# hejo-v1-1 남은 구현 묶음: 무빙워크·토큰 집계·활주로를 한 번에

- 사용자 결정(2026-12-12): 남은 것을 모두 진행한다. 병렬개발을 최대한 써서 빨리 끝낸다. 펫 성능 기준(REQ-15 AC-06)은 그대로 두고 사용자가 직접 써 보고 판단한다(구현 작업 없음).
- 이 문서는 **묶는 방법만** 정한다. 무엇을 만드는지는 두 인계서가 원본이다. 내용은 바꾸지 않았다.
  - 2차: [handoff-2.md](handoff-2.md) 보완 5(REQ-HV11-18 무빙워크 사람들, 19 오늘 토큰 집계, 20 벨트 확대). 계획 검증 통과본. 시안 [people-mock.html](people-mock.html).
  - 3차: [handoff-3.md](handoff-3.md) 보완 2(REQ-HV11-21–24 활주로). 시안 [runway-mock.html](runway-mock.html).
  - 처분 기록 [plan-review.md](plan-review.md)의 2차 5회차 표(권고 2건의 적용 방법)와 3차 표도 함께 따른다.
- 두 인계서의 갈래 표(2차 6절, 3차 5절)와 "2차 뒤에 3차" 순서는 이 문서의 갈래와 순서로 **대체**한다. 수락 기준과 수락 시험(2차 5절, 3차 4절)은 그대로다.

## 0. 시작 기준

- 기준 커밋 `83292e64c79d24b5dced5be8064a6422a601dda4`. 시작할 때 `git rev-parse HEAD`가 이 값인지, `git status --short`에 계획 문서 말고 다른 미커밋 변경이 없는지 확인하고 다르면 시작하지 않고 보고한다.
- 시안 지문을 대조한다: `people-mock.html` sha256 `b54ca8bdb79db10ffb686eef41f468bfea7e9aaa0537440a9a7a95a5fe2607d2`, `runway-mock.html` sha256 `cc77c437e808ebbe4d2e4f7c35c991ec53fad2e358198fb0b07bef5c12d5096e`.

## 1. 구현 담당이 먼저 직접 하는 일 (갈래 시작 전, 차례대로)

1. **계약 커밋**: handoff-2.md 4절대로 `docs/api-contract.md`와 `docs/api-examples/`만 고친 `contract:` 커밋, C5·C7 통과(plan-review.md 2차 5회차 표의 G2-R5-01 적용).
2. **공유 타입 둘**: `App:Terminal/Belt/BeltTypes.swift`(handoff-2.md 3절)와 `App:Terminal/Runway/RunwayTypes.swift`(handoff-3.md 3절). 갈래끼리 만나는 약속을 여기에 모두 적는다:
   - 사람 한 명을 주어진 자리·크기·자세로 그리는 진입점(PEOPLE이 구현, BELT와 RUNDRAW가 부름).
   - 오늘 토큰 값을 읽어 주는 것의 모양(USAGE가 구현, RUNAPP이 모델에 잇고 BELT가 읽음).
   - 활주로 장면 값과 명령, "소동이 뽑혔고 강도들이 아직 다 내리지 않았다"는 값(RUNLOGIC이 구현, RUNDRAW와 RUNAPP이 씀).
3. **판 이력 주석 정리(V-5)**: 아래 12개 파일에서 `hejo-v1-1`·`REQ-HV11`이 들어간 판 이력 주석만 지운다(동작을 설명하는 주석은 남긴다). 코드 변경 없음. C3 통과를 확인하고 따로 커밋한다.
   `Settings/Logic/BodyTextSize.swift`, `Settings/Model/SettingsStore.swift`, `Terminal/Markdown/BodyTextSizeSource.swift`, `Terminal/Logic/ProjectPins.swift`, `Terminal/Logic/ActivityText.swift`, `Terminal/Logic/BubbleMetrics.swift`, `Terminal/Logic/CenterMetrics.swift`, `Terminal/Views/GatesView.swift`, `Terminal/Views/CenterView.swift`, `Terminal/Views/ActivityViews.swift`, `Terminal/Views/ChatView.swift`, `Terminal/Views/Components.swift`(모두 `App:` 아래). 나머지 두 파일 `Terminal/Model/TerminalAction.swift`와 `Terminal/Model/TerminalModel.swift`는 RUNAPP 갈래의 담당 폴더(`App:Terminal/Model/`) 안이라 RUNAPP이 자기 작업 때 지운다.

## 2. 갈래 (여섯 개, 모두 동시에 시작. 선행 없음)

| 갈래 | 맡는 일(원본 인계서의 갈래) | 담당 파일 | 난이도 |
| --- | --- | --- | --- |
| BELT | 2차 SIM + VIEW: 벨트 계산, 새 벨트 화면, 2배 확대, 옛 벨트 승객 코드 삭제 | `App:Terminal/Belt/Logic/`, `App:Terminal/Belt/Views/`, `App:Terminal/Views/TerminalRootView.swift`, `AppT:Belt/Logic/`, `AppT:Belt/Views/` | 어려움 |
| PEOPLE | 2차 DRAW: 승객·직원·특공대·재미있는 캐릭터·말풍선·빛 그림 | `App:Terminal/Belt/Draw/`, `AppT:Belt/Draw/` | 어려움 |
| USAGE | 2차 USAGE + DATA의 읽기 쪽: 플러그인 토큰 기록과 합계 경로, HejoCore 읽기, 오늘 토큰 값을 읽어 주는 것(읽는 시점·10초 모으기·늦은 응답 버리기 포함) | `plugin/hejo_app/`, `plugin/tests/`, `apps/macos/HejoCore/`, `App:Terminal/Logic/BeltUsageStore.swift`, `AppT:Terminal/BeltUsageTests.swift` | 어려움 |
| RUNLOGIC | 3차 FLOW + INCIDENT: 활주로 단계 흐름, 기체·버스·승객·정비 계산, 경찰과 강도 소동, 대사 시점 | `App:Terminal/Runway/Logic/`, `AppT:Runway/Flow/`, `AppT:Runway/Incident/` | 어려움 |
| RUNDRAW | 3차 CRAFT + GROUND: 기체 다섯·깃발·불꽃·빛기둥·화성, 바닥·등·버스·발사탑·경찰차·스쿨버스·외계인·강도 덧그림·말풍선 | `App:Terminal/Runway/Draw/`, `AppT:Runway/Craft/`, `AppT:Runway/Ground/` | 어려움 |
| RUNAPP | 3차 BIND + VIEW와 2차 DATA의 모델 쪽: 주제 상태를 장면 명령으로(놓는 경로 AC-08의 단건 조회 포함. HejoCore의 기존 `topic(id:)`를 그대로 부르며 HejoCore는 고치지 않는다), 이륙 대기열 삭제와 펫 알림 유지, 새 활주로 화면과 옛 코드 삭제, 오늘 토큰 값을 모델에 잇기, `TerminalModel.swift`·`TerminalAction.swift`의 판 이력 주석 삭제 | `App:Terminal/Model/`, `App:Terminal/Logic/RunwayDirector.swift`, `App:Terminal/Logic/TakeoffTracker.swift`, `App:Terminal/Logic/RunwayLayout.swift`, `App:Terminal/Logic/TakeoffMotion.swift`, `App:Pet/Logic/PetStateSource.swift`, `App:Terminal/Runway/Views/`, `App:Terminal/Views/RunwayView.swift`, `AppT:Terminal/RunwayDirectorTests.swift`, `AppT:Terminal/TakeoffTrackerTests.swift`, `AppT:Terminal/RunwayLayoutTests.swift`, `AppT:Terminal/TakeoffMotionTests.swift`, `AppT:Pet/PetTakeoffNoticeTests.swift`, `AppT:Runway/Views/` | 어려움 |

- `App:` = `apps/macos/HejoApp/Sources/HejoApp/`, `AppT:` = `apps/macos/HejoApp/Tests/HejoAppTests/`.
- 공유 파일(구현 담당만): `docs/`, `App:Terminal/Belt/BeltTypes.swift`, `App:Terminal/Runway/RunwayTypes.swift`, 1절 3의 12개 파일, `scripts/ui-smoke/`.
- 여섯 갈래를 동시에 돌릴 수 있는 까닭: 갈래끼리 파일이 겹치지 않고, 서로 쓰는 것은 1절 2의 공유 타입으로만 만난다. 원래 선행이던 것(벨트 화면은 벨트 계산 뒤, 활주로 화면은 활주로 계산 뒤)은 한 갈래 안에 묶었거나(BELT) 공유 타입에 맞춰 따로 만들게 했다(RUNAPP의 화면은 `RunwayTypes.swift`의 장면 값과 명령만 쓴다).
- 다른 갈래의 구현이 아직 없으면 공유 타입의 빈 구현으로 진행하고 통합 때 잇는다. 공유 타입을 바꿔야 하면 멈추고 구현 담당에게 알린다. 구현 담당이 바꾸면 영향 받는 갈래에 알린다.
- 같은 폴더에서 동시에 빌드하므로 갈래는 자기 시험만 돌린다(`swift test --filter`, `pytest <파일>`).

## 3. 통합과 마무리 (구현 담당)

1. 잇기: 사람 그림 → 벨트 화면과 활주로 그림, 오늘 토큰 값 → 모델 → 벨트의 사람 수, 활주로 계산·그림·상태 → 활주로 화면. FLOW와 INCIDENT가 만나는 '빠른 끝'을 시험으로 확인한다(handoff-3.md 4절).
2. 수락 시험 전부(2차 5절, 3차 4절)와 C1–C7.
3. `impl-report.md`에 2차 절과 3차 절(각 인계서의 마무리 항목대로) → 계획 문서 포함 커밋 직전 C5 → 커밋 → 마지막 커밋에서 깨끗한 작업 트리로 C1–C8.
4. 계약 변경이 handoff-2.md 4절의 것뿐임을 두 가지로 확인해 적는다: ① `git diff 83292e6..<contract: 커밋> -- docs/api-contract.md docs/api-examples`의 **내용**을 handoff-2.md 4절과 한 항목씩 대조한다(기존 경로·예시가 바뀌지 않았는지 포함). ② `git diff --stat <contract: 커밋>..HEAD -- docs/api-contract.md docs/api-examples`가 빈 출력이다. 맡은 주제 확인에 쓰는 `GET /topics/{topic_id}`는 기존 계약이라 계약 변경이 아니다. 해시·종료 코드·로그 경로와 `subagentRuns`를 `result`에 적는다.

## 4. 지킬 것과 금지

두 인계서의 것(2차 7절, 3차 6절)을 모두 따른다. 요약: 그림·움직임·대사는 시안과 같게, 그림 파일 금지, 옛 방식과 새 방식 공존 금지, 스키마 번호 유지, 토큰 집계 때문에 전송을 늦추거나 호출을 늘리지 않음, 확률은 정한 폭 안이면 통과이고 더 맞추려고 되풀이하지 않음. 금지: 실제 `~/.hermes`(소스 읽기 제외)·실제 프로필·실제 서버·`/Applications` 앱 접근과 변경, `hermes` 명령과 Hermes 대시보드 실행(`e2e-*.sh`·`ui-smoke/run.sh` 포함), `git push`, 범위 밖 변경, `.private-patterns` 열람, 수락 기준 완화.
