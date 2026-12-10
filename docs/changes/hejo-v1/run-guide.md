# HEJO. v1 실행 지시문 — 단일 개발 / 병렬 개발

계획 원본은 [handoff.md](handoff.md)다. 이 문서는 그 계획을 **한 세션으로** 하거나 **여러 세션으로 나눠** 할 때 각 세션에 붙여 넣을 지시문과 사용자가 할 일만 담는다. 요구(AC1–AC9), 단계별 파일 범위, 검사, 계약 변경 절차의 원본은 handoff.md이고, 두 방식 모두 같다.

| 단계 | 소유 파일 (handoff.md 9절) | 통과할 검사 | 선행 |
| --- | --- | --- | --- |
| A | `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `docs/api-examples/`, `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt` | C5 | 없음 |
| B | `plugin/` 아래 9절 목록 | C4, C5 | A + 규약 검토 통과 |
| C | `apps/macos/HejoCore/` 아래 9절 목록 | C1, C2, C5 | A + 규약 검토 통과 |
| D | `apps/macos/HejoApp/` 아래 9절 목록 | C1, C3, C5 | C |
| 마무리 | `docs/changes/hejo-v1/impl-report.md` | C1–C5 | B, D |
| 최종 검토 | `docs/changes/hejo-v1/verdict.md` | 증거 확인 | 마무리 |

검사 명령(작업 폴더 최상위에서 실행):

```text
C1 swift build --package-path apps/macos/HejoCore
C2 swift test --package-path apps/macos/HejoCore
C3 swift build --package-path apps/macos/HejoApp
C4 uv run --directory plugin --with pytest python -m pytest -q tests
C5 bash scripts/check-private.sh --self-test && bash scripts/check-private.sh
```

---

## 0. 시작 전 준비 (사용자, 두 방식 공통, 한 번만)

저장소 최상위에서 실행한다.

```bash
# 1) 작업 폴더가 깨끗하고 main인지 확인. 이 문서를 포함한 main 최신 커밋이 기준(BASE)이다.
git status --short          # 출력이 없어야 한다
git switch main
git rev-parse main          # 이 전체 해시를 BASE로 적어 둔다

# 2) 개인 단어 목록(선택이지만 권장). A의 .gitignore가 생기기 전에도 커밋되지 않게
#    git 로컬 제외 목록에 먼저 넣는다(모든 작업 폴더에 공통 적용).
echo ".private-patterns" >> .git/info/exclude
#    그다음 저장소 최상위에 .private-patterns 파일을 만들고, 저장소에 나오면 안 되는
#    본인 이름·계정명·프로필명·호스트명 등을 한 줄에 하나씩 정규식으로 적는다.

# 3) 검사 로그 폴더(저장소 밖, 저장소와 같은 부모 폴더)
mkdir -p ../hejo-logs
```

- 구현과 검토가 끝날 때까지 `main`에 다른 커밋을 넣지 않는다(마지막에 fast-forward로 반영하기 위해).
- `.private-patterns` 내용은 어떤 세션에도 붙여 넣지 않는다. 검사 스크립트가 직접 읽는다.

---

## 1. 공통 규칙 (모든 세션 지시문 맨 앞에 붙인다)

```text
[공통 규칙]
- 먼저 읽을 것: docs/changes/hejo-v1/handoff.md(계획 원본, 특히 2절 AC, 6절 증거 수준, 8절 검사·로그, 9절 내 단계, 10절 계약 변경 절차), docs/changes/hejo-v1/brainstorm.md(결정 요약), docs/changes/hejo-v1/run-guide.md(이 지시문의 원본).
- 시작할 때 git rev-parse HEAD와 git branch --show-current를 기록해 보고에 넣는다.
- 내 단계의 소유 파일만 만들고 고친다. 목록 밖 파일이 필요하면 만들지 말고 멈추고 보고한다.
- docs/api-contract.md와 docs/api-examples/는 단계 A(또는 handoff.md 10절의 계약 변경 절차)만 고친다. 계약이 모호하거나 틀렸으면 그 절차대로 멈추고 보고한다.
- ~/.hermes: 단계 A만 Hermes 소스 폴더 ~/.hermes/hermes-agent/를 읽을 수 있다(읽기만). 그 밖의 ~/.hermes 아래와 실제 키체인은 어느 단계도 읽거나 쓰지 않는다. hermes 명령·웹앱을 실행하거나 설치하지 않는다.
- design-drafts/와 brainstorm.md는 수정하지 않는다. LICENSE 파일은 만들지 않는다(라이선스 미정).
- 저장소에 개인정보(실제 홈 경로, 사설 IP, 토큰, 개인 이메일, 실제 이름·계정명·프로필명·호스트명)를 쓰지 않는다. 예시 데이터는 가상. .private-patterns 파일은 열어 보거나 내용을 출력하지 않는다.
- 테스트는 Swift Testing(XCTest 불가)과 uv + pytest. 임시 HERMES_HOME만 쓰고 실행 뒤 임시 폴더를 지운다.
- 증거 수준: 빌드·시험 통과(1), 통신 동작은 가짜 Hermes·모의 URLProtocol·공용 예시 JSON 대역(2)까지. 실제 Hermes 실행(3)과 앱 화면 실제 조작은 범위 밖이며 [미검증]으로 보고한다. 2를 3으로 보고하지 않는다.
- 검사 실행: 작업 폴더 최상위에서 아래처럼 로그를 남긴다. <세션>은 이 지시문에 적힌 세션 이름.
    mkdir -p ../hejo-logs/<세션>
    ( <검사 명령> ) > ../hejo-logs/<세션>/<C번호>.log 2>&1; echo "<C번호> exit=$?"
  로그는 저장소에 넣지 않는다. 보고에는 로그 경로와 종료 코드만 쓰고 로그 내용을 옮기지 않는다.
- 커밋: 내 단계의 검사를 모두 종료 코드 0으로 통과시킨 뒤 커밋한다. git add는 내 소유 파일만 경로로 지정한다(git add -A, git add . 금지). git 사용자 설정을 바꾸지 않는다. 커밋 메시지 끝에 내 모델의 Co-Authored-By 줄을 붙인다. git push, 강제 푸시, rebase, 다른 브랜치 수정은 하지 않는다.
- 끝나면 보고: 시작 커밋·브랜치, 만든 커밋 전체 해시, 변경 파일 목록, 실행한 검사(명령·종료 코드·로그 경로), [미확인]으로 남긴 계약 항목, 검증하지 못한 범위([미검증]), 멈춘 이유(있으면).
```

---

## 2. 방식 1. 단일 개발 (한 세션)

이럴 때: 세션을 하나만 쓰거나, 계약 해석을 한 세션이 일관되게 이어 가고 싶을 때. 합치기가 없다.

### 진행 순서 (사용자가 하는 일)

1. 0절 준비를 마친 뒤, 저장소 최상위에서 `git switch -c hejo/v1 main`을 실행한다.
2. **단일 세션**을 연다. A가 끝나면 세션이 멈추고 보고한다.
3. **규약 검토 세션**(5절)을 열어 검토받는다. 통과하면 단일 세션에 "계속"이라고 보낸다. 수정 필요이면 검토 결과를 단일 세션에 그대로 전달해 A를 고치게 하고 다시 검토받는다.
4. 단일 세션이 끝나면 **최종 검토 세션**(5절)을 연다.
5. 판정이 완료이면 6절대로 `main`에 반영하고 푸시를 승인한다.

### 단일 세션 지시문

```text
[공통 규칙] (1절 블록 붙여 넣기)

[단일 개발]
- 세션 이름: single. 작업 폴더: 저장소 최상위, 브랜치 hejo/v1(기준 main). main에는 커밋하지 않는다.
- handoff.md 9절의 단계 A → B → C → D를 이 순서로 수행한다.
- 단계 A를 마치고 C5를 통과해 커밋하면 멈추고 보고한다. docs/api-contract.md의 [미확인] 항목과 예시 파일 목록을 보고에 포함한다. 사용자가 "계속"이라고 하기 전에는 B를 시작하지 않는다. 규약 검토에서 수정 요청이 오면 A 소유 파일만 고쳐 새 커밋을 만들고 C5를 다시 통과시킨 뒤 다시 멈추고 보고한다.
- 이후 단계마다 그 단계 검사를 통과시킨 뒤 커밋을 하나 이상 남기고 다음 단계로 넘어간다. B: C4, C5 / C: C1, C2, C5 / D: C1, C3, C5
- B·C·D 중 계약 문제를 찾으면 handoff.md 10절 1–3을 따른다(멈추고 보고, 사용자 승인 뒤 contract: 커밋).
- D까지 끝나면 마지막 커밋에서 C1–C5를 모두 다시 실행한다.
- docs/changes/hejo-v1/impl-report.md를 작성해 커밋한다: 기준(BASE)과 브랜치, 단계별 변경 파일과 커밋, 계약 변경 커밋(있으면), 마지막 커밋에서의 C1–C5 결과(명령·종료 코드·로그 경로), AC1–AC9별로 어느 시험·파일이 근거인지, 도달 증거 수준, [미확인] 계약 항목, [미검증] 범위. 커밋 뒤 C5를 한 번 더 통과시킨다.
```

---

## 3. 방식 2. 병렬 개발 (세션 4개 + 합치기)

이럴 때: 시간을 줄이고 싶을 때. 순서는 **A → 규약 검토 → (B ∥ C) → D → 합치기 → 최종 검토**다. B와 C는 서로를 보지 않고 A의 계약 문서와 공용 예시 JSON만 기준으로 삼는다. 예시 시험(handoff.md 9절 B·C) 덕분에 두 쪽 해석이 다르면 각자의 시험에서 드러난다. 단계마다 소유 파일이 겹치지 않으므로 합칠 때 충돌이 없어야 한다.

### 진행 순서 (사용자가 하는 일)

1. 0절 준비를 마친다.
2. 저장소 최상위에서 `git switch -c hejo/a main`을 실행하고 **세션 A**를 연다.
3. A가 커밋 해시를 보고하면 **규약 검토 세션**(5절)을 연다. 수정 필요이면 결과를 세션 A에 전달해 고치게 하고 다시 검토받는다.
4. 통과하면 A의 마지막 커밋(`<A커밋>`)으로 B·C 작업 폴더를 만들고 **세션 B**와 **세션 C**를 각각 그 폴더에서 동시에 연다. 세션 A는 닫지 않고 둔다(계약 변경 때 다시 씀).
5. C가 커밋 해시(`<C커밋>`)를 보고하면 D 작업 폴더를 만들고 **세션 D**를 연다.
6. B와 D가 모두 끝나면 **합치기 세션**을 연다.
7. 합치기 세션이 끝나면 **최종 검토 세션**(5절)을 연다. 판정이 완료이면 6절대로 반영한다.

도중에 어느 세션이 계약 문제를 보고하면 handoff.md 10절을 따른다. 다른 진행 세션에도 멈추라고 알리고, 수정은 세션 A(저장소 최상위, `hejo/a`)가 `contract:` 커밋으로 하며, 각 세션이 `git merge --no-ff hejo/a`로 받는다.

### 준비 명령 (저장소 최상위에서)

```bash
# 2. A 시작 전
git switch -c hejo/a main

# 4. 규약 검토 통과 뒤: B·C 작업 폴더 (<A커밋>은 검토를 통과한 A 마지막 커밋의 전체 해시)
git worktree add ../hejo-wt-b -b hejo/b <A커밋>
git worktree add ../hejo-wt-c -b hejo/c <A커밋>

# 5. C가 끝난 뒤: D 작업 폴더 (<C커밋>은 C가 보고한 마지막 커밋의 전체 해시)
git worktree add ../hejo-wt-d -b hejo/d <C커밋>
```

### 세션 A 지시문

```text
[공통 규칙] (1절 블록 붙여 넣기)

[병렬 개발 — 세션 A]
- 세션 이름: a. 작업 폴더: 저장소 최상위, 브랜치 hejo/a(기준 main).
- handoff.md 9절의 "A — 기본 문서·API 계약·개인정보 검사"만 구현한다.
- docs/api-contract.md와 docs/api-examples/는 B(플러그인)와 C(Swift 코어)가 서로 보지 않고 각자 구현할 유일한 기준이다. 모든 경로의 요청·응답·오류 예시와 이벤트 7종, events.sse를 빠짐없이 만든다. 확인하지 못한 Hermes 쪽 항목은 [미확인]과 "unverified": true로 표시한다.
- 검사: C5. 통과하면 커밋하고 멈춘다. 커밋 전체 해시, [미확인] 항목, 예시 파일 목록을 보고한다.
- 이 세션은 닫지 않는다. 이후 사용자가 규약 검토의 수정 요청이나 계약 변경(handoff.md 10절)을 보내면 A 소유 파일만 고쳐 커밋하고(계약 변경은 메시지를 contract:로 시작), C5를 통과시킨 뒤 새 커밋 해시를 보고한다.
```

### 세션 B 지시문

```text
[공통 규칙] (1절 블록 붙여 넣기)

[병렬 개발 — 세션 B]
- 세션 이름: b. 작업 폴더: ../hejo-wt-b, 브랜치 hejo/b(기준 <A커밋>).
- handoff.md 9절의 "B — HEJO. Hermes 플러그인"만 구현한다. docs/api-contract.md와 docs/api-examples/를 그대로 구현하고, test_contract_examples.py로 예시와 일치함을 확인한다.
- 세션 C가 같은 시간에 Swift 쪽을 같은 예시 기준으로 만든다. 계약 문서·예시를 고치지 않는다. 계약이 모호하거나 틀렸으면 handoff.md 10절대로 멈추고 보고한다(예시와 다르게 구현해 시험을 통과시키지 않는다).
- 사용자가 계약 변경 완료를 알리면 진행 중 변경을 커밋한 뒤 git merge --no-ff hejo/a로 받고, 충돌이 나면 git merge --abort 후 보고한다.
- 검사: C4, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 세션 C 지시문

```text
[공통 규칙] (1절 블록 붙여 넣기)

[병렬 개발 — 세션 C]
- 세션 이름: c. 작업 폴더: ../hejo-wt-c, 브랜치 hejo/c(기준 <A커밋>).
- handoff.md 9절의 "C — HejoCore Swift 패키지"만 구현한다. 모델과 클라이언트는 docs/api-contract.md와 docs/api-examples/에 정확히 일치시키고, ContractExampleTests.swift로 확인한다.
- 세션 B가 같은 시간에 플러그인을 같은 예시 기준으로 만든다. 계약 문서·예시를 고치지 않는다. 계약이 모호하거나 틀렸으면 handoff.md 10절대로 멈추고 보고한다.
- 사용자가 계약 변경 완료를 알리면 진행 중 변경을 커밋한 뒤 git merge --no-ff hejo/a로 받고, 충돌이 나면 git merge --abort 후 보고한다.
- UI 코드(SwiftUI)는 넣지 않는다. D가 이 패키지의 공개 API만 써서 화면을 만들 수 있게 한다.
- 검사: C1, C2, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 세션 D 지시문

```text
[공통 규칙] (1절 블록 붙여 넣기)

[병렬 개발 — 세션 D]
- 세션 이름: d. 작업 폴더: ../hejo-wt-d, 브랜치 hejo/d(기준 <C커밋>).
- handoff.md 9절의 "D — HejoApp 임시 UI"만 구현한다. HejoCore의 공개 API만 쓴다. HejoCore나 계약을 고쳐야 하면 멈추고 보고한다.
- 화면 배치는 design-drafts/hejo-mockup-v3.html을 느슨히 따르되 최종 UI가 아님을 각 파일 머리에 한 줄로 적는다.
- 사용자가 계약 변경 완료를 알리면 진행 중 변경을 커밋한 뒤 git merge --no-ff hejo/a로 받고, 충돌이 나면 git merge --abort 후 보고한다. 그 변경이 HejoCore 수정을 요구하면 멈추고 보고한다(C의 일).
- 검사: C1, C3, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 합치기 지시문 (B·D가 모두 끝난 뒤)

```text
[공통 규칙] (1절 블록 붙여 넣기)

[병렬 개발 — 합치기]
- 세션 이름: integrate. 작업 폴더: 저장소 최상위. git status --short가 비어 있는지 먼저 확인한다(비어 있지 않으면 멈추고 보고).
- 새 브랜치에서 합친다: git switch -c hejo/integrate main
- 순서대로 하나씩 합친다: git merge --no-ff hejo/a → git merge --no-ff hejo/b → git merge --no-ff hejo/c → git merge --no-ff hejo/d (hejo/d는 hejo/c를 포함하므로 c 다음에 합친다). 각 브랜치의 마지막 커밋 해시를 기록한다.
- 충돌이 나면 해결하지 말고 git merge --abort 후, 어느 브랜치가 어느 파일을 건드렸는지(git diff --name-only main...<브랜치>) 보고한다. 단계별 소유 파일 밖을 건드린 커밋이 있으면 그것도 보고한다.
- 합친 커밋에서 C1–C5를 모두 실행한다.
- docs/changes/hejo-v1/impl-report.md를 작성해 커밋한다: 기준(BASE), 단계별 브랜치·마지막 커밋, 계약 변경 커밋(있으면), 합친 커밋, 합친 커밋에서의 C1–C5 결과(명령·종료 코드·로그 경로), AC1–AC9별로 어느 시험·파일이 근거인지, 도달 증거 수준, [미확인] 계약 항목, [미검증] 범위. 커밋 뒤 C5를 한 번 더 통과시킨다.
- 작업 폴더 정리 명령은 실행하지 않고 6절 명령을 그대로 보고에 적는다.
```

---

## 4. 브랜치·작업 폴더 한눈에 보기

| 방식 | 세션 | 작업 폴더 | 브랜치 | 기준 | 로그 |
| --- | --- | --- | --- | --- | --- |
| 단일 | single | 저장소 최상위 | `hejo/v1` | `main` | `../hejo-logs/single/` |
| 병렬 | a | 저장소 최상위 | `hejo/a` | `main` | `../hejo-logs/a/` |
| 병렬 | b | `../hejo-wt-b` | `hejo/b` | `<A커밋>` | `../hejo-logs/b/` |
| 병렬 | c | `../hejo-wt-c` | `hejo/c` | `<A커밋>` | `../hejo-logs/c/` |
| 병렬 | d | `../hejo-wt-d` | `hejo/d` | `<C커밋>` | `../hejo-logs/d/` |
| 병렬 | integrate | 저장소 최상위 | `hejo/integrate` | `main` | `../hejo-logs/integrate/` |
| 공통 | review | 검토 대상 브랜치의 작업 폴더 | 검토 대상 | — | `../hejo-logs/review/` |

`../hejo-wt-*`와 `../hejo-logs`는 저장소와 같은 부모 폴더에 생기므로, 어느 작업 폴더에서든 `../hejo-logs`는 같은 곳을 가리킨다.

---

## 5. 검토 지시문

검토 세션은 코드·계약을 고치지 않는다. 계획 대화가 검토를 맡으면 이 지시문을 그 대화에 보낸다.

### 규약 검토 (A가 끝난 뒤, B·C 시작 전)

```text
[규약 검토]
- 세션 이름: review. 작업 폴더: 저장소 최상위. 대상 브랜치: hejo/v1(단일) 또는 hejo/a(병렬), 대상 커밋: <A가 보고한 커밋>. 읽기만 한다. 파일을 고치거나 커밋하지 않는다.
- 읽을 것: handoff.md 2절·9절 A·10절, 대상 커밋의 docs/api-contract.md, docs/api-examples/, docs/ARCHITECTURE.md, AGENTS.md, scripts/check-private.sh.
- 확인할 것:
  1. handoff.md 9절 A-3의 항목(인증, 상태, 프로필, 세션·메시지·스트림, 허락, 툴셋·스킬 출처, 플러그인 경로·인증 공유, 턴 실행 방법, 플러그인 API 전 경로, 이벤트 7종)이 계약에 모두 있다.
  2. 계약의 모든 경로·오류·이벤트에 예시 파일이 있고, 예시 파일 목록 표와 실제 파일이 일치하며, 모든 .json이 파싱되고 events.sse에 이벤트 7종이 있다.
  3. 같은 개념의 필드 이름·종류가 계약 본문과 예시에서 같다(B와 C가 다르게 읽을 여지가 없는지).
  4. [미확인] 항목이 표시돼 있고, B·C가 그 항목을 어떤 대역 뒤에 둘지 계약에 적혀 있다.
  5. 실패 동작(handoff.md 2절: 401/403 구별, 연결 실패 구별, 받는 직원 없음 오류, 허락 중복 응답 충돌)이 오류 코드와 예시로 정해져 있다.
  6. C5를 직접 실행해 통과한다. 결과는 ../hejo-logs/review/C5.log.
- 보고: 판정(통과 / 수정 필요), 수정 필요이면 항목별로 위치(파일·절)와 고칠 내용. 이 보고를 사용자가 A 세션에 그대로 전달한다.
```

### 최종 검토 (impl-report.md가 생긴 뒤)

```text
[최종 검토]
- 세션 이름: review. 작업 폴더: 저장소 최상위. 대상 브랜치: hejo/v1(단일) 또는 hejo/integrate(병렬). 코드·계약·impl-report.md를 고치지 않는다. verdict.md만 만든다.
- 읽을 것: handoff.md 전체, run-guide.md, impl-report.md, git log --oneline main..HEAD, git diff --stat main...HEAD, 그리고 AC 근거로 적힌 파일과 시험.
- 확인할 것:
  1. 보고서의 커밋·로그 경로가 실제와 맞는지. 로그가 없거나 보고 이후 커밋이 더 있으면 C1–C5를 직접 다시 실행한다(로그 ../hejo-logs/review/).
  2. AC1–AC9를 하나씩 코드·시험과 대조한다. 시험 이름만 보지 말고 시험이 실제로 그 동작을 확인하는지 읽는다.
  3. 각 단계가 소유 파일 밖을 건드리지 않았는지(git diff --name-only main...HEAD와 handoff.md 9절 대조).
  4. 고위험 요소: 인증 정보가 키체인 외(UserDefaults·파일·로그)에 저장되지 않는지, 시험이 실제 ~/.hermes와 실제 키체인을 건드리지 않는지, 저장소에 개인정보가 없는지(C5).
  5. 증거 수준이 과장되지 않았는지(2를 3으로, 빌드를 화면 동작 확인으로 보고하지 않았는지).
- docs/changes/hejo-v1/verdict.md를 작성한다: 대상 브랜치·커밋, AC별 판정(충족/부분/미충족)과 근거(파일:줄, 시험 이름), 직접 실행한 검사(명령·종료 코드·로그 경로), [미확인]·[미검증] 목록, 종합 판정(완료 / 부분 완료 / 미완료), 검토 조건(교차 모델 / 단일 모델 / 자체 점검 — 구현 세션과 같은 모델이면 단일 모델).
- verdict.md만 git add 해 커밋하고 C5를 통과시킨다. 미완료·부분 완료이면 고칠 항목과 담당 단계를 보고한다. 완료이면 6절의 main 반영 명령을 보고에 적는다(실행하지 않는다).
```

---

## 6. 끝난 뒤 (사용자)

최종 검토 판정이 **완료**일 때만 진행한다. 부분 완료·미완료이면 검토가 적은 담당 단계의 세션(병렬이면 해당 작업 폴더)에서 고친 뒤 마무리와 최종 검토를 다시 한다.

```bash
# main 반영 (저장소 최상위). main이 BASE에서 바뀌지 않았으면 fast-forward로 들어간다.
git switch main
git merge --ff-only hejo/v1          # 단일
git merge --ff-only hejo/integrate   # 병렬
```

- 반영 뒤 푸시는 `/push` 또는 개발 작업 화면의 '푸시 대상 확인'에서 승인한다. 세션이 직접 `git push`하지 않는다.
- 병렬 작업 폴더·브랜치 정리(푸시 확인 뒤):

```bash
git worktree remove ../hejo-wt-b
git worktree remove ../hejo-wt-c
git worktree remove ../hejo-wt-d
git branch -d hejo/a hejo/b hejo/c hejo/d hejo/integrate   # 단일이면 git branch -d hejo/v1
```

- `../hejo-logs`는 저장소 밖에 남는다. 필요 없으면 직접 지운다(홈 경로가 찍힌 로그이므로 공유하지 않는다).
