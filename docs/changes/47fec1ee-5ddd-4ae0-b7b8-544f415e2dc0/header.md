# 미니 관제실 상단과 업무 현황

## 배치 제안

창 조작부 아래 136pt를 고정한다. 왼쪽에 관제실 정지 그림을 비율 유지해 넣고 [그림 조작](standby.md) 04를 연결한다. 오른쪽은 위에서부터 05, 나란히 놓은 06·07, [주제 영역](topics.md) 08·09다. 스크롤과 입력창 확장 중에도 그림을 유지한다. 폭이 부족하면 이름을 한 줄로 줄여도 전체 이름은 05에서 읽을 수 있다.

향후 세 조작의 뷰는 `Terminal/Views/MiniHeader.swift`(신규 제안)에 둔다. `Terminal/Model/TerminalModel.swift`가 기존 연결·헤드·주제·대기·읽음 상태를 공유한다. 목록을 열기만 하면 활성 주제와 초안은 그대로이고 Esc로 닫으면 누른 버튼에 초점이 돌아온다.

## 05 헤드 정보와 연결 상태

- 미니가 열리면 헤드 이름(이름이 없으면 프로필)과 연결 문구를 표시한다. 누르면 전체 이름, 앱 연결 단계와 실시간 갱신 상태를 구분한 정보창이 열린다. 연결 중·로그인 필요·연결 실패를 글로 구별한다.
- 헤드 미지정과 조회 실패를 구별한다. 미지정이면 전체 터미널의 헤드 설정으로 안내한다. 연결이나 조회 실패 시 기존 로그인·재연결 경로로 안내하고 복구 후 헤드와 관제실을 다시 읽는다. 이전 지정 정보로 집계하지 않는다.
- 기존 근거는 `Terminal/Logic/ConnectionStatusText.swift:7`, `Terminal/Logic/ConnectionStatusText.swift:38`, `Terminal/Model/TerminalModel.swift:709`와 `docs/api-contract.md:585`의 `GET /head` 응답 필드다.
- **AC-05 ↔ T-05** 그림이 고정되고, 앱 연결 후 스트림만 끊겨도 재연결 상태가 보이며 복구 후 현재 헤드를 표시한다.

## 06 진행 중

- 헤드가 지정되고 관제실 목록이 완전하면 진행 중인 주제 수를 표시한다. 누르면 주제 제목과 편명 목록이 열린다. 행을 고르면 08을 통해 해당 주제로 이동한다. 실행 대기 중인 전달도 포함하며 도구 실행 횟수는 세지 않는다.
- 0이면 빈 목록을 안내한다. 이동 직전 종료·보관·삭제된 행은 제거하고 현재 대화를 유지한다. 조회 실패 시 미확인과 다시 읽기를 제공한다.
- 기존 앱의 주제 표시 근거는 `Terminal/Views/CenterView.swift:190`이다. 향후 공유 모델에서 아래 표의 범위로 목록을 좁힌다.
- **AC-06 ↔ T-06** 같은 주제에 여러 전달이 있어도 한 번만 보이고, 부분 페이지를 전체 건수로 표시하지 않는다.

## 07 확인 필요

- 관제실에서 직접 답을 기다리는 주제 수를 표시한다. 누르면 허락·질문 대기 순서에 이어 카드 대기 순서로 주제를 나열한다. 행 선택은 08로 이동한 뒤 해당 대기 위치를 보여 준다. 허락·질문 응답은 [12](chat.md)에서만 실행한다.
- 0이면 대기가 없다고 안내한다. 이미 해결된 행은 다시 조회해 제거한다. 목록이 잘리면 미확인으로 표시하고 전체 터미널에서 확인하도록 안내한다. 다른 프로젝트의 요청은 `origin`이 관제실이어도 본문에서만 연결해 보여 준다.
- 기존 `Terminal/Model/TerminalModel.swift:389`는 공통 대기 수를 쓴다. 향후 미니에서는 관제실 범위로 제한하되 전체 터미널의 집계는 유지한다.
- **AC-07 ↔ T-07** 허락과 질문이 겹친 한 주제는 한 행이며 행 선택만으로 응답하지 않는다. 마지막 대기가 해소되면 목록에서 빠진다.

## 집계 근거와 갱신 제안

경로는 `/api/plugins/hejo_app` 기준이다. `GET /head`의 `project_id`와 조회된 관제실이 일치해야 한다(`docs/api-contract.md:789`, `Terminal/Model/TerminalModel.swift:716`). 아래 두 숫자는 보관되지 않은 관제실 주제에 한정한다.

| 표시 | 기존 API와 근거 | 범위와 중복 제거 | 갱신·누락 | 계약 변경 |
|---|---|---|---|---|
| 진행 중 | `GET /projects/{project_id}/topics?filter=active`의 `id, archived, status` · `docs/api-contract.md:689`, `docs/api-contract.md:913` | `BOARDING`인 주제 ID만 한 번씩 센다. `counts.active`에는 다른 상태도 섞인다. | `topic.updated`로 교체한다. 마지막 커서까지 읽지 못하면 미확인이다(`docs/api-contract.md:885`). | 불필요 |
| 확인 필요 | `GET /pending?project_id=…`의 `items[].topic_id, card_topics[].topic_id, truncated` · `docs/api-contract.md:736`, `docs/api-contract.md:739`, `docs/api-contract.md:575` | 두 목록을 순서대로 합쳐 주제 ID의 첫 등장만 남긴다. 요청 수나 원래 주제를 더하지 않는다. | 요청·해결 및 주제 변경 때 갱신한다. 잘림·조회 실패 시 미확인이다. 구버전의 카드 키 생략은 계약대로 빈 배열이다. | 불필요 |
| 미읽음 | `GET /events`의 `message.completed`와 `message.topic_id, seq, author_kind, state, delivery_id, text` · `docs/api-contract.md:512`, `docs/api-contract.md:1117`, `docs/api-contract.md:534` | 08에서 세션 중 관찰한 완료 직원 답 중 전달 ID가 있고 조용한 답이 아닌 경우만 대상이다. 주제별 최대 순번이 표시한 순번보다 크면 점 하나를 붙인다. | 답 표시 시 읽은 순번을 전진시킨다. 세션 초기화·관측 누락 시 점을 숨기고 전체 미읽음 수는 생략한다. | 세션 표시에 불필요. 기기 간 읽음 동기화는 별도 계약 필요 |

미읽음은 `Terminal/Logic/ReplyReadTracker.swift:8`과 `Terminal/Model/TerminalModel.swift:365`를 공유한다. 실시간 갱신이 끊기면 두 숫자를 미확인으로 바꾸고 재연결 후 목록을 다시 읽는다. 이전 연결이나 다른 관제실에서 늦게 도착한 응답은 버린다. 완전한 조회 결과가 비었을 때만 0으로 표시한다.
