# 작업

| ID | 하는 일 | 선행 | 수락 시험 |
| --- | --- | --- | --- |
| T0 | (이 대화) 아래 순서 | 승인 확인 | T-6.0 |
| CONN | 연결부와 `Discovery`의 `shared()`, 전체 탭의 `archived` | T0 | T-6.1~6.4와 T-2.3e 가운데 CONN |
| JOB | 판정, 저장, 안전 확인, 알림 기록, 짝 교체, `shared()` 호출 | T0 | T-2.*, T-3.1·3.2d~f·3.2h·3.4, T-5.*, T-R.2·2b 가운데 JOB |
| REPORT | `send_ended`, `delivery_open`, `HeadDesk.follow`, `_Lazy.shared` | T0 | T-3.1c, T-3.3, T-R.3, 실제 전달로 보는 `delivery_open`(대기·실행·성공·실패·없음) |
| HEADTOOL | 안내문, `connect` 거절, `ended` | T0 | T-4.1a·4.2·4.3, T-5.4 |
| CORE | 앱 자료형 | T0 | T-2.1c, T-C.1 |
| ROOM | 시작 카드, 목록 완료 표시 | CORE | T-1.*, T-2.1b |
| PASS | 머리 카드 `done` 표시 | CORE | T-2.1c |
| T1 | (이 대화) 통합, `E2E` 시험, 전체 점검, E1, 커밋 | 모두 | T-3.2, T-6.1·6.2, T-R.1, T-E.1, T-C.1 |

**T0의 순서와 조건**
1. 착수 조건: 호스트의 시작 지시를 받았고, handoff 11항의 사용자 승인 기록이 design 9절의 계약 변경 범위를 모두 덮는다. 하나라도 빠졌으면 계약 커밋을 만들지 않고 사용자에게 묻는다.
2. 원격 main이 기준 커밋 그대로인지 본다. 다르면 겹치는 파일을 확인하고 기준을 새로 정한 뒤 시작한다.
3. worktree와 브랜치 `hejo/devroom-finish`를 만들고 작업 문서를 옮긴다.
4. 기준 커밋에서 T-6.0을 재고 `evidence.md`에 적는다.
5. 커밋: 검사 도구 → `contract:`(계약과 예시만) → 상수.

동시 시작: CONN, JOB, REPORT, HEADTOOL, CORE. CORE가 끝나면 ROOM, PASS. 가장 긴 사슬: T0 → CORE → ROOM → T1, T0 → JOB → T1.

## 시험 실행

- 갈래는 자기 시험 파일만 이 컴퓨터에서 돌린다. 임시 `HERMES_HOME`과 가짜 연결부·가짜 데몬만 쓴다. 갈래는 자기 수락 시험의 ID를 시험 이름이나 설명에 적는다.
- 갈래 사이에 끼워 넣는 시험(동시성)은 잠자기로 맞추지 않고 가짜 연결부나 사본 맞추기 함수의 멈춤 지점으로 순서를 정한다.
- T1의 전체 점검은 한 번씩이다. `$TH`는 시험용 컴퓨터 도구(test-host)의 경로다. `test-plugin.sh`는 스스로 그 도구를 거친다.

```sh
bash scripts/test-plugin.sh
python3 "$TH" run -- swift test --disable-sandbox --package-path apps/macos/HejoCore
python3 "$TH" run -- bash scripts/test-app.sh --disable-sandbox --filter 'Studio|DevPass|DevFlip|DevRoomWindow|HeadDev|TopicWaiting|WaitingRow'
python3 -I scripts/check-examples.py
bash scripts/check-private.sh --self-test
bash scripts/check-private.sh
bash scripts/check-private.sh --history
```

- 앱 시험은 출력에서 실제로 돈 시험 수와 이름을 확인한다. T-1.*, T-2.1b, T-2.1c의 시험 이름이 들어 있고 0개가 아니어야 통과로 본다.
- 앱 전체 시험은 사용자의 기존 결정에 따라 릴리스 뒤 따로 돌리고, 이 작업에서는 미실행으로 보고한다.
- 시험용 컴퓨터에서만 나는 실패로 보이면 같은 명령에 `--local`을 붙여 다시 돌리고 두 결과를 함께 적는다.
