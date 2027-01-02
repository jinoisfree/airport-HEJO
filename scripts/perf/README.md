# N19 오프라인 검증

기준은 `4673eb09d930e6f2424122b00e779f6b01d4c33f`다. HJ108의 `hj108-astra-19/scripts/perf`에서 Python 검사와 시험을 가져왔다. `fixture.json`은 HJ108 `perf-lab/fixture.json`과 바이트가 같다. 고정 입력은 글 400개, 주제 120개, 스트림 조각 300개, 개발 모니터 4개를 사용한다.

`python3 -IB scripts/perf/perfkit.py convert`는 고정 입력을 가짜 API 응답으로 변환한다. `perfkit.py check`는 표준 입력의 JSON을 받아 오프라인 산식과 추적 구조를 검사한다. `python3 -IB scripts/perf/capture_inputs.py`는 합성 캡처 선언, 시간 범위, 대상 일치까지 확인한다. 시험 입력 형식은 `test_trace_coverage.vector`와 `test_capture_inputs.observed_packet`에 있다. 두 검사에서 `hold`는 종료 1이고, `offline_only`는 주어진 자료가 오프라인 검사를 통과했다는 뜻이다. 7구간의 예정 자극과 관측을 대조하려면 `plan.scenario`를 넣는다. 기존 산술 전용 입력은 `coverage: arithmetic_only`로 표시된다.

- D225의 로컬 맥 캡처는 고정 계획과 모든 원시 행에 `place: local`을 기록한다. 행의 캡처 선언에는 `hardware: mac`과 `prepare: local`, `execution: local`을 기록하고 구조화된 스택과 격리 자료를 제출한다. 기준과 후보는 동일한 기기 지문·환경·릴리스 빌드 조건을 사용한다. 다른 실행 위치의 행을 섞으면 비교를 보류한다.
- 스크롤 페이지와 같은 주제의 제목은 입력 순서대로 보여야 한다. 시나리오의 각 표시에는 자극 이후 시작해 관측 시각까지 끝난 paint가 필요하다. 각 자극의 관측이 있으면 같은 paint를 공유할 수 있다. 대기·배경의 프레임 시각은 공통 제목 표식이 바뀌는 구간 안에 있어야 한다. 이 시간 대조만으로 실제로 표시된 프레임의 내용이나 수집기 진위를 증명할 수는 없다.
- 경계 요청의 이력은 빌드별로 유지한다. 로컬 캡처의 추가 조회는 `request_ids`로 구별하고, 각 `requests` 항목 끝에 실제 쿼리와 종료 결과를 기록한다. 경로·주제·작업·쿼리가 같은 요청끼리만 대조한다. `cancelled` 요청은 취소 시각까지 겹침을 세고, 취소가 끝난 뒤 재시작할 때는 그 취소 건의 시작 시각을 중복 판정에서 뺀다. 커서가 있는 요청과 취소 건수는 별도 지표로 남긴다. 이벤트 재조회는 사전 등록한 대상과 시간 범위 안에서 커서 없이 끝난 조회로 센다.
- 수집기 끔·켬 값은 같은 시험 쌍의 순서로 제출한다. JSON의 십진수 표기로 계산한 절대 차이가 끔 상태의 반복 산포와 같으면 허용하고, 한 쌍이라도 이를 넘으면 비교를 보류한다.
- 예정된 timer가 0회일 때는 빈 예정표와 빈 관측, 일치하는 건수, 완전한 추적이 있어야 한다. 표시를 보고한 행에 paint가 0회면 보류한다.
- `step_ms.<구간>/<단계>`의 기준 분포는 해당 구간의 모든 회차에서 지표가 확인될 때 계산한다.

저장소 루트에서 `python3 -IB -m unittest discover -s scripts/perf`로 합성 회귀를 실행할 수 있다. Python 표준 라이브러리와 이 폴더의 고정 입력을 쓰며 화면이나 서버가 필요하지 않다.

같은 합성 입력으로 기준과 후보의 Swift 제품 함수를 실행하고 호출 기록을 검산할 수 있다. 시험 대상과 실행 절차는 [호출 계수와 비교](call-counts.md)에 있다.

로컬 캡처의 추가 조회 한 건은 아래 형식을 사용한다. 시각은 원시 추적에 기록된 단조 시계의 밀리초이며 취소된 경우 끝 시각은 취소가 관측된 시각이다. 커서 없이 조회한 경우에도 `query` 객체를 포함한다. 쿼리 값은 실제 요청에 사용된 문자열을 보존한다.

```json
["topics", "T000", "", 15081, 15082, "", {"query": {"after": "A"}, "outcome": "completed"}]
```

## 앱 코드에서 확인할 병목 후보

| 구간과 코드 | 소스에서 확인한 작업과 검증 경로 |
| --- | --- |
| 대기·배경의 [SceneCanvas.Surface](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SceneCanvas.swift#L62) | 가려진 창에서는 `updateLayer`가 그리기를 건너뛰지만 tick을 만드는 시계에는 같은 조건이 없다. 가림 중 불필요한 갱신 요청이 남는지 가림과 비활성을 나눠 tick 횟수와 paint 호출·시간을 대조한다. [기존 장면 시험과 과거 결과](../../docs/changes/mac-light/results.md#L103)를 재현 경로로 삼아 효과와 주사율도 비교한다. |
| 스트리밍의 [TerminalModel 이벤트 처리](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift#L4414)와 [AnswerRevealText](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/AnswerRevealText.swift#L147) | 조각마다 답 레이어와 메시지 로더에 접근하고 애니메이션 타임라인에서 보이는 부분을 계산한다. 300개 조각의 수신부터 로더 반영, 화면 표시까지 따로 본다. [PageLoaderTests](../../apps/macos/HejoCore/Tests/HejoCoreTests/PageLoaderTests.swift)와 [AnswerRevealPartsTests](../../apps/macos/HejoApp/Tests/HejoAppTests/Terminal/AnswerRevealPartsTests.swift)를 회귀 확인에 사용한다. |
| 한글 입력의 [TerminalModel.setDraftText](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift#L3051) | 편집마다 `sentHistory`를 계산하지만 [TopicDraft.edit](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerDraft.swift#L60)는 지난 글을 탐색 중일 때만 이력을 읽는다. 이력 계산을 실제로 필요한 편집까지 늦출 후보가 있다. 긴 대화에서 일반 편집과 지난 글 탐색의 호출 횟수·키→필드 지연을 대조하고 [한글 조합 회귀](../../apps/macos/HejoApp/Tests/HejoAppTests/Terminal/InstantSendWindowTests.swift#L544)로 조합 중 복원과 주제 전환을 확인한다. |
| 주제 전환·검색의 [TerminalModel.boardTopics](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift#L798)와 [CenterView.list](../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/CenterView.swift#L467) | 목록 합치기·필터·정렬 뒤 화면에서 순위별로 다시 나눈다. HJ108의 19C는 한 정렬 호출에서 주제당 읽음 여부 평가가 한 번임을 확인했다. 실제 갱신에서 같은 입력에 대한 재호출 횟수를 먼저 확인하고 [TopicOrderTests](../../apps/macos/HejoApp/Tests/HejoAppTests/Terminal/TopicOrderTests.swift)로 고정·미확인·상태 변경 후 순서를 확인한다. |

위 경로의 실제 앱 비용과 개선 폭은 미측정이다. 실측에는 별도 승인된 격리 실행 환경, 원시 추적의 진위·완전성 확인, 기준 반복과 수집기 부하 확인이 필요하다. 기준 분포와 허용폭을 고정한 뒤 동일 조건으로 전후를 비교한다.
