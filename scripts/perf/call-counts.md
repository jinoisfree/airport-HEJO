# N19 오프라인 호출 계수 검산

`call_counts.py`는 `fixture.json`과 `scenario_inputs.build`를 사용해 일반 입력, 이력 탐색, 여러 행 갱신의 구간별 기록을 검산한다. 이전 합성 기록의 기준 소스는 `132a5984606fa071e9a82a4a32b23acff8b0e823`이고, D225의 실제 함수 비교 기준은 `4673eb09d930e6f2424122b00e779f6b01d4c33f`다. 두 기준의 앱 소스는 같다.

## 재현

저장소 루트에서 Python 표준 라이브러리로 실행한다.

```sh
python3 -B -m unittest discover -s scripts/perf -p test_call_counts.py -v
python3 -B scripts/perf/call_counts.py plan row-updates
python3 -B scripts/perf/call_counts.py count row-updates < synthetic-counts.json
```

마지막 명령은 아래 형식의 합성 JSON이 있을 때 사용한다. 독립 시험의 기대값은 일반 입력 4회, 이력 탐색 및 편집 4회, 행 키의 게이트 표시 호출은 평가 2개에서 각 31회다. 동일 평가·프로젝트에서 최초 호출을 뺀 반복은 총 60회다. 완전한 일반 입력 기록에서 호출이 없으면 0회이고, 증거가 부족하면 `unverified`, `counts: null`, 종료 코드 1이다. 이 0회도 합성 검산 결과다.

## 입력 형식

- 최상위 객체는 `case`, `emitted`, `dropped`, `events`를 갖는다. `case`는 명령에 지정한 `plain-typing`, `history-browsing`, `row-updates`와 일치한다. `emitted`는 생산자가 기록한 전체 레코드 수이고 `dropped`는 별도로 확인한 드롭 수다.
- 배열 순서를 보존한다. 모든 레코드에 1부터 연속인 정수 `seq`, 구간 ID인 `window`, 종류인 `kind`가 있다. 시작 레코드 `begin`에는 `plan`이 보여 주는 `action`, `source`, `topic`, `project`, `rows`도 들어간다.
- 호출마다 `history_recalc` 또는 `gate_label` 레코드를 넣는다. 이력 호출의 `row`는 `null`이다. 게이트 조회를 각 행에서 실행한 경우 `row`는 해당 행 ID다. 행을 만들기 전에 전체 목록을 대상으로 한 번 조회한 경우는 `null`로 기록한다. 한 평가의 두 형식이 섞이면 보류한다. 동일 프로젝트 조회라도 서로 다른 행이나 평가의 기록은 각각 센다.
- `end`의 `calls`는 해당 구간에서 생산자가 별도로 센 호출 수다. 입력 파일을 읽고 `emitted`나 `calls`를 역산하면 삭제된 호출을 검출할 근거가 사라진다. `plan`은 대조표다. 실제 입력을 만들 때 대조표의 시작·종료·행 정보를 관측값으로 복사하면 완전성을 입증할 수 없다.

## 기준 코드와 합성 입력

| 구간 | 기준 코드의 계수 지점 | 합성 입력의 범위 |
| --- | --- | --- |
| 일반 한글 입력 | `ComposerTextView.reportText`에서 현재 창의 텍스트 바인딩을 거쳐 `TerminalModel.setDraftText`에 도달한다. 선택 주제와 표시 모드 검사를 통과할 때 `sentHistory`가 `chatRows`를 읽어 `TopicDraft.history(from:)`를 호출한다. | 고정 입력의 ㅎ·하·한 조합과 확정에 콜백 1개씩을 부여했다. AppKit의 실제 콜백 수, 조합·확정·선택 변경 순서는 미확인이다. |
| 이력 탐색과 편집 | `TerminalModel.historyOlder`·`historyNewer`도 각각 `sentHistory`를 읽는다. `TopicDraft.edit`는 불러온 내용과 달라지면 탐색을 끝낸다. | 최신 페이지를 출발점으로 ↑↑↓, 이어 불러온 글에 한글을 붙이는 편집 1회를 추가했다. 초안 복원, 첨부, 로컬 전송 대기 글 및 실제 키 동작은 합성 계수 시험의 범위 밖이다. |
| 여러 행 갱신 | `MessageList.body`가 조용한 답을 제외한 행의 키를 만들 때 `gateCode`를 읽고 `TerminalModel.gateLabel(of:)`을 호출한다. 일반 프로젝트는 `gatePosition(of:)`에서 목록을 검색하고 관제실은 `TWR` 분기로 끝난다. | 최신 페이지 행 30개와 생성된 스트리밍 답변 행 1개를 사용한다. 첫 두 조각 각각에 동일 프로젝트의 목록 평가 1회를 부여했다. 실제 조각 합침, 행 별칭·누락, 평가·렌더 횟수, 관제실 분기와 목록 검색 횟수는 미확인이다. |

## 격리 Swift 제품 함수 비교

1. D225 후보와 `4673eb09d930e6f2424122b00e779f6b01d4c33f` 기준을 별도 작업트리에 둔다. 기준에는 후보의 [Swift 시험](../../apps/macos/HejoApp/Tests/HejoAppTests/Terminal/N19IsolatedWindowTests.swift)과 `fixture.json`만 같은 상대 경로에 둔다. 두 작업트리에서 시험 파일과 고정 입력의 지문을 맞춘다.
2. 임시 출력 폴더에 빌드 경로와 로그를 각각 둔다. 두 작업트리의 루트에서 아래 명령 중 해당하는 것을 실행한다. 같은 Swift 도구로 실행한 명령, 각 Git 커밋, 시험 파일 지문과 종료 코드 0을 남긴다.

   ```sh
   HERMES_HOME="$N19_TEMP/base-home" swift test --disable-sandbox --jobs 2 --package-path apps/macos/HejoApp --scratch-path "$N19_TEMP/base-build" --filter N19IsolatedWindowTests -Xswiftc -DN19_BASELINE
   HERMES_HOME="$N19_TEMP/candidate-home" swift test --disable-sandbox --jobs 2 --package-path apps/macos/HejoApp --scratch-path "$N19_TEMP/candidate-build" --filter N19IsolatedWindowTests
   ```

3. 각 명령의 표준 출력과 표준 오류를 서로 다른 로그로 저장하고 시험이 통과한 로그를 비교한다. 검산 뒤 임시 작업트리와 출력 폴더를 정리한다. 남길 증거는 비식별 로그·지문·실행 정보만 복사한다.

   ```sh
   python3 -B scripts/perf/call_counts.py compare-isolated "$N19_TEMP/base.log" "$N19_TEMP/candidate.log"
   ```

| 관측 지점 | 기준 기대 | 후보 기대 |
| --- | --- | --- |
| 글 400개를 읽은 `TopicDraft`에 ㅎ·하·한 조합 결과와 확정 결과를 차례로 입력 | 이력 조립 4회, 각 입력 결과와 탐색 상태 일치 | 이력 조립 0회, 각 입력 결과와 탐색 상태 일치 |
| 최신 30개에서 ↑↑↓, 편집 및 탐색 종료 | 이력 조립 4회, 탐색 전 초안 복원 및 편집 내용 유지 | 같은 횟수, 같은 결과 |
| `MessageList.appeared`의 첫 행과 마지막 행이 같은 콜백, 두 행이 다른 콜백, 화면이 같은 콜백 | 각각 2·2·0개 | 각각 1·2·0개 |

Swift 시험은 창·키체인·Hermes 연결을 생성하지 않는다. 입력 함수에 합성 문자열을 직접 넘기므로 실제 조합 콜백 수, 요청 횟수, 게이트 조회 및 표시 시각은 제품 창에서 따로 측정한다. `compare-isolated`는 구간 누락·중복, 발급 순번과 호출 수 불일치, 기준·후보의 호출 차이를 검사한다.

## 실측 착수에 필요한 최소 증거

1. 이번 작업과 별도로 허용된 격리 실행 경로가 필요하다. 기준 커밋·빌드·고정 입력·수집기 판본과 함께 임시 저장소, 가짜 자격과 응답, 실서비스·외부 통신 차단을 입증한다.
2. 원시 기록에 회차·프로세스·구간, 선택 주제·프로젝트, 단조 시각과 발급 순번을 남긴다. 일반 입력과 탐색은 텍스트 변경 콜백의 조합·확정, ↑↓, 편집 직전 탐색 상태 및 `sentHistory` 진입을 기록한다. 행 갱신은 조각 수신, `MessageList.body` 평가 시작·끝, 키 생성 대상 행의 순서와 같은 평가에 속한 `gateLabel` 진입을 연결한다. 후보의 첫 조회는 행 생성 전에 일어나므로 평가 ID에 귀속한다. 탑승권과 다른 화면에서 발생한 조회는 목록 평가와 섞지 않는다. 실제 본문이나 사용자 식별자는 계수에 필요 없다.
3. 원본의 시작·끝 및 생산자 발급 수와 드롭 수를 수신 기록에 대조하고, 수집기 켬·끔의 수집 부하를 확인한다. 맥락이 빠지거나 구간에 귀속할 수 없는 호출은 미확인으로 남긴다. 실제 평가·콜백은 합성 일정과 다를 수 있으므로 원시 증거와 대조한 실측 구간 정의가 정해진 뒤에 집계한다.
4. 고정 입력의 첫 두 조각이 각각 한 번의 목록 평가를 일으킨 회차는 `count row-updates`로 검산할 수 있다. 조각이 합쳐지거나 추가 재평가가 있으면 실제 평가 경계를 유지해 보고한다. 동일 평가의 게이트 조회와 첫·마지막 행의 결과를 비교하고, CPU·지연·표시 차이는 [수락 기준](../../docs/changes/d225088c-cc3d-4b16-adfa-b6d1b83b1dcc/acceptance.md)에 따라 따로 판정한다.
