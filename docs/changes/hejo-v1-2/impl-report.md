# hejo-v1-2 구현 인계 보고

- 기준: [handoff.md](handoff.md) 보완 3. 시작 커밋 `a941e0d`(작업 폴더에는 작업 문서만 있었다). 작성일 2026-12-12.
- 판단 상태: **구현 완료**(자동 시험 기준). 도달한 증거 수준: **2**(가짜 Hermes를 쓴 플러그인 시험, 앱 단위·실제 창 시험). 필요한 실환경 증거(4)는 미실행이다.
- 진행 방식의 변경: 계획 검증이 3회차 판정(BLOCKED, R12·R13)을 낸 뒤 호스트 흐름이 멈췄고, 사용자가 2026-12-12에 "계획 담당이 직접 하위 에이전트(Opus 5.5 미디움)를 열어 병렬개발로 구현"하도록 지시했다. 그래서 **계획 담당 대화가 구현을 지휘했다.** R12·R13은 보완 3에 반영했으나 계획 검증의 통과 판정은 받지 않았다. 설계자가 구현까지 맡았으므로 이 대화의 확인은 독립 검증이 아니다(handoff 8절의 ②·③이 남는다).

## 갈래와 하위 에이전트

| 갈래 | 담당 파일 | 하위 에이전트 | 결과 |
| --- | --- | --- | --- |
| 계약(공유 파일 선행) | `docs/api-contract.md`, `docs/api-examples/plugin/topics-start-*.json` 4개 | Opus 5.5 · 미디움 | 커밋 `571e8b2` |
| P 플러그인 | `plugin/` | Opus 5.5 · 미디움 | 커밋 `d4803d8` |
| A 앱 | `apps/macos/` | Opus 5.5 · 미디움 | 커밋 `fbc6d50` |
| 통합(지휘 대화) | `docs/changes/hejo-v1/controls.md`, `scripts/ui-smoke/`, 이 보고서 | — | 이 보고서와 같은 커밋 |

P와 A는 계약 커밋 뒤 동시에 실행했고 서로의 폴더를 고치지 않았다. 중간에 되돌린 파일은 없다.

## 바뀐 것

- **계약**: 경로 `POST /projects/{project_id}/topics/start`, 임시 제목 규칙, 9.5절(첫 전달 제목 안내), 10절의 `meta` 키 두 종류, 11.4절 11항, 예시 4개. 표·열·이벤트 종류·오류 코드는 더하지 않았다.
- **플러그인**: `service.start_topic`(검사 → 파일 쓰기 → 한 트랜잭션 → 커밋 → 이벤트·전달 예약), 새 모듈 `topic_title.py`(표시 관리, 안내 문구, 표식 판정 순수 함수, 조각 보류, 제목 적용), `engine.py`(안내 붙이기·보류·적용), `attachments.py`(`write_file`/`insert_row` 분리), `store.py`(커밋 실패 시 ROLLBACK), `rename_topic`·`delete_project`의 표시·멱등 기록 정리. `create_topic`·`send_message`와 내부 함수를 함께 쓴다.
- **앱**: HejoCore `PluginClient.startTopic`(결과 분류: 성공 / 4xx + 계약 오류 본문 = 거절 / 그 밖 = 결과 모름), `PageLoader.insertAtStartIfAbsent`. HejoApp `TopicStartCard`(카드 상태)·`TopicStartCardView`, `ComposerTextView` 재사용. 옛 새 주제 제목 카드 경로(`createTopic(title:)` 동작과 `.newTopic` → `NameCard`)는 지웠다.
- **조작 목록·점검**: `controls.md` C4 행, `scripts/ui-smoke`의 C4 단계·설명.

## 수락 시험 대응 (handoff 7절)

- T-01-01~09: `plugin/tests/test_hv12_topic_start.py`. T-02-01~06: `plugin/tests/test_hv12_topic_title.py`. 시험 이름이 `test_t01_05_…`처럼 T 번호로 시작한다.
- T-03-01: `HejoCoreTests/TopicStartTests.swift`와 `ContractExampleTests`. T-03-02~10, 05b, 05c: `HejoAppTests/Terminal/TopicStartTests.swift`와 `ControlInventoryTests`의 `c4_…`·`c7_…`.
- T-03-11(수동 확인)은 **미실행**이다(아래 미검증 범위).

## 실행한 검증 (지휘 대화가 통합 뒤 직접 실행)

| 명령 | 대상 | 종료 코드 | 결과 |
| --- | --- | --- | --- |
| `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 커밋 `d4803d8`의 `plugin/` | 0 | 711 통과, 3 건너뜀(실제 Hermes 소스 위치가 없을 때 건너뛰는 기존 시험) |
| `swift test` (`apps/macos/HejoCore`) | 커밋 `fbc6d50` | 0 | 203 통과 |
| `swift test` (`apps/macos/HejoApp`) | 커밋 `fbc6d50` | 0 | 930 통과 |
| `swift test --filter "ControlInventory|CrewManagerTests|SettingsEffectTests"` (`apps/macos/HejoApp`) | 조작 목록·점검 스크립트 수정 뒤 | 0 | 127 통과 |
| `python3 -I scripts/check-examples.py` | 통합 뒤 | 0 | 예시 207개 |
| `bash scripts/check-private.sh` | 통합 뒤 | 0 | 통과 |
| `bash scripts/check-private.sh --self-test` | 통합 뒤 | 0 | 통과 |
| `bash -n scripts/ui-smoke/run.sh` | 수정 뒤 | 0 | 문법만 확인 |

로그 파일은 저장소에 남기지 않았다(실행 경로가 섞인다). 저장소 밖 임시 폴더는 시험 도구가 만드는 기본 폴더 말고 만들지 않았다.

## handoff와 다르게 했거나 해석으로 정한 점

1. **표식 줄 뒤 같은 줄의 글**: `[[주제: X]] 바로 답`처럼 `]]` 뒤에 공백이 아닌 글이 있으면 그 글은 남긴다(공백과 이어지는 줄바꿈만 뗀다).
2. **120자를 넘는 제목**: 앞 120자를 자른 뒤 끝 공백을 뗀다.
3. **`422 no_recipient`의 문구**: 기존 받는 직원 결정의 문구를 그대로 쓴다. 예시 파일의 문구와 다르다(예시 재생은 코드만 비교한다).
4. **받는 직원이 없을 때의 질문창**: 담당도 멘션도 없으면 `보내기`를 끄고 안내를 보인다(채팅 입력창과 같은 규칙. handoff AC-10에는 없던 조건).
5. **보내는 글**: 앞뒤 공백을 뗀 글을 보낸다(채팅 입력창 전송과 같다).
6. **보내는 중 취소**: 늦게 온 결과는 버린다. 만들어진 주제는 이벤트·목록 갱신으로 나타난다.
7. **질문창의 파일 선택 단추**는 넣지 않았다(붙여넣기·끌어다 놓기만).
8. 시험 T-02-05(e)와 T-02-01의 '보관된 주제'는 진행 중 주제를 API로 보관할 수 없어 DB 상태를 직접 만들거나 판정 함수를 직접 확인했다.

## 계약 문서에 남긴 가벼운 불일치 (기존 문장은 고치지 않았다)

- 상수 이름: 계약 표는 `CLIENT_MESSAGE_RETENTION_HOURS`, 코드는 `CLIENT_MESSAGE_TTL_SECONDS`.
- 9.4절 2번의 `context_block` 문장은 제목 안내가 붙는 전달을 말하지 않는다(9.5절에서 범위를 나눠 적었다).
- 11.3절의 `topic.updated` 발생 조건 목록에 제목 변경이 없다(기존 제목 바꾸기 때부터).

## 미검증 범위와 남은 위험

- **실환경(handoff 8절 ③) 미실행**: 실제 Hermes에서 직원이 제목 표식을 쓰는지, 실제 서버에서 첨부가 전달되는지. 저장소 규칙상 구현 쪽에서 실행할 수 없다.
- **추가 코드 검토(8절 ②) 미실행**(이 보고서 작성 시점).
- **플러그인과 앱의 실제 연동 미실행**: 앱은 가짜 전송으로, 플러그인은 가짜 Hermes로만 시험했다. 둘은 계약 예시 4개로만 맞물려 있다.
- **UI 스모크 미실행**: `scripts/ui-smoke/run.sh`의 C4는 글자만 고쳤고 실행하지 않았다(Hermes 대시보드 실행이 필요하다).
- **T-03-11 수동 확인 미실행**: 실제 한글 입력기 조합 중 Enter, 카드에서의 ⌘C·⌘X·⌘V·⌘A·⌘Z, 실제 ⌘V 이미지 붙여넣기, 잠긴 글 복사, 실제 트랙패드 끌기.
- 완료 본문이 조각과 다르게 오면 조각에서 내린 표식 판정을 따른다.
- 커밋 뒤 `announcer.topic`이 예외를 내면 전달 실행 예약 전에 500이 나간다(주제와 첫 글은 남고 같은 키 재전송은 처음 응답을 받지만, 그 전달은 다음 복구 때까지 대기 상태로 남을 수 있다).
- 질문창 너비는 460pt라 좁은 창에서 채팅 칸과 일부 겹친다. 겹친 자리에 놓은 파일은 받지 않을 수 있다.
- [창] 시험은 손쉬운 사용 권한이 있는 실행 환경을 전제한다.
