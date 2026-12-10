# HEJO. v1 구현 지시문 — 단일 개발 / 병렬 개발

계획 원본은 [handoff.md](handoff.md)다. 이 문서는 그 계획을 **한 세션으로 순서대로** 하거나 **여러 세션으로 나눠** 할 때 각 세션에 붙여 넣을 지시문만 담는다. 두 방식의 요구·파일 범위·검사는 같다.

- 저장소: 이 저장소 최상위 (`main`, 기준 커밋 `09e071c0be872cb904116ec1ca8726a0bab14e89`)
- 단계: A 기본 문서·API 계약·개인정보 검사 → B 플러그인 → C HejoCore → D HejoApp 임시 UI

| 단계 | 소유 파일 (handoff.md 9절) | 통과할 검사 | 먼저 끝나야 하는 단계 |
| --- | --- | --- | --- |
| A | `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt` | C5 | 없음 |
| B | `plugin/` 아래 9절 목록 | C4, C5 | A |
| C | `apps/macos/HejoCore/` 아래 9절 목록 | C1, C2, C5 | A |
| D | `apps/macos/HejoApp/` 아래 9절 목록 | C1, C3, C5 | C |

검사 명령(저장소 최상위에서 실행):

```text
C1 swift build --package-path apps/macos/HejoCore
C2 swift test --package-path apps/macos/HejoCore
C3 swift build --package-path apps/macos/HejoApp
C4 uv run --directory plugin --with pytest python -m pytest -q tests
C5 bash scripts/check-private.sh --self-test && bash scripts/check-private.sh
```

---

## 공통 규칙 (두 방식 모두, 모든 세션 지시문 맨 앞에 붙인다)

```text
[공통 규칙]
- 먼저 읽을 것: docs/changes/hejo-v1/handoff.md(계획 원본), docs/changes/hejo-v1/brainstorm.md(결정 요약), 그리고 내 단계의 handoff.md 9절.
- 내 단계의 소유 파일만 만든다. 목록 밖의 파일이 필요하거나, docs/api-contract.md 계약을 바꿔야 하거나, 실제 ~/.hermes나 실제 키체인에 접근해야 하면 멈추고 보고한다.
- design-drafts/와 brainstorm.md는 수정하지 않는다. LICENSE 파일은 만들지 않는다(라이선스 미정).
- 저장소에 개인정보(실제 홈 경로, 사설 IP, 토큰, 개인 이메일, 실제 이름·프로필명)를 쓰지 않는다. 예시 데이터는 가상.
- 테스트는 Swift Testing(XCTest 불가)과 uv + pytest. 임시 HERMES_HOME만 쓰고 실행 뒤 임시 폴더를 지운다.
- 증거 수준: 빌드·시험 통과(1), 통신 동작은 가짜 Hermes·모의 URLProtocol 대역 통합(2)까지. 실제 Hermes 실행(3)은 범위 밖이며 3으로 보고하지 않는다.
- 내 단계의 검사를 통과시킨 뒤 커밋한다. 커밋 메시지 끝에 Co-Authored-By 줄을 붙인다. git push는 하지 않는다.
- 끝나면 실행한 검사 명령·종료 코드·로그 위치, 커밋 전체 해시, [미확인]으로 남긴 계약 항목, 검증하지 못한 범위를 보고한다.
```

---

## 방식 1. 단일 개발 (한 세션이 A → B → C → D)

이럴 때: 세션을 하나만 쓰거나, 단계 사이 계약 해석을 한 사람이 일관되게 이어 가고 싶을 때. 충돌·합치기 작업이 없다.

### 세션 지시문

```text
[공통 규칙] (위 블록 붙여 넣기)

[단일 개발]
- 작업 폴더: 저장소 최상위, 브랜치 main에서 그대로 작업한다.
- handoff.md 9절의 단계 A → B → C → D를 이 순서로 모두 수행한다. 순서를 바꾸지 않는다(A의 docs/api-contract.md가 B·C의 기준, C가 D의 기준).
- 단계마다 그 단계 검사를 통과시킨 뒤 커밋을 하나 이상 남기고 다음 단계로 넘어간다.
  A: C5 / B: C4, C5 / C: C1, C2, C5 / D: C1, C3, C5
- 마지막 커밋에서 C1–C5를 모두 다시 실행한다.
- docs/changes/hejo-v1/impl-report.md를 작성한다: 단계별 변경 파일과 커밋, 검사 결과(명령·종료 코드·로그 위치), 도달 증거 수준, [미확인] 계약 항목, 미검증 범위.
```

---

## 방식 2. 병렬 개발 (세션 4개, 브랜치·작업 폴더 분리)

이럴 때: 시간을 줄이고 싶을 때. A가 끝난 뒤 B와 C를 동시에 진행한다. 순서는 **A → (B ∥ C) → D → 합치기**다. 단계마다 소유 파일이 겹치지 않아 합칠 때 충돌이 없어야 한다. 충돌이 나면 누군가 소유 파일 밖을 건드린 것이므로 합치지 말고 보고한다.

### 진행 순서 (사용자가 하는 일)

1. **세션 A**를 연다(저장소 최상위, 아래 준비 명령으로 브랜치 `hejo/a`).
2. A가 끝나 커밋 해시(`<A커밋>`)를 보고하면 작업 폴더 두 개를 만든다.
3. **세션 B**와 **세션 C**를 각각 그 폴더에서 동시에 연다.
4. C가 끝나 커밋 해시(`<C커밋>`)를 보고하면 D 폴더를 만들고 **세션 D**를 연다.
5. B와 D가 모두 끝나면 **합치기 세션**(또는 이 계획 대화)에서 합치고 전체 검사를 돌린다.

### 준비 명령 (저장소 최상위에서)

```bash
# 1. A 시작 전
git switch -c hejo/a 09e071c0be872cb904116ec1ca8726a0bab14e89

# 2. A가 끝난 뒤: B·C 작업 폴더 (<A커밋>은 A가 보고한 전체 해시)
git worktree add ../hejo-wt-b -b hejo/b <A커밋>
git worktree add ../hejo-wt-c -b hejo/c <A커밋>

# 4. C가 끝난 뒤: D 작업 폴더 (<C커밋>은 C가 보고한 전체 해시)
git worktree add ../hejo-wt-d -b hejo/d <C커밋>
```

### 세션 A 지시문

```text
[공통 규칙] (붙여 넣기)

[병렬 개발 — 세션 A]
- 작업 폴더: 저장소 최상위, 브랜치 hejo/a(기준 09e071c0be872cb904116ec1ca8726a0bab14e89).
- handoff.md 9절의 "A — 기본 문서·API 계약·개인정보 검사"만 구현한다.
- docs/api-contract.md는 B(플러그인)와 C(Swift 코어)가 서로 보지 않고 각자 구현할 유일한 기준이다. 요청·응답 JSON 예시, 오류 코드, 이벤트 형식을 빠짐없이 확정하고, 확인하지 못한 Hermes 쪽 항목은 [미확인]으로 표시한다.
- 검사: C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 세션 B 지시문

```text
[공통 규칙] (붙여 넣기)

[병렬 개발 — 세션 B]
- 작업 폴더: ../hejo-wt-b, 브랜치 hejo/b(기준 <A커밋>).
- handoff.md 9절의 "B — HEJO. Hermes 플러그인"만 구현한다. docs/api-contract.md를 그대로 구현한다.
- 세션 C가 같은 시간에 Swift 쪽을 만든다. 계약 문서를 고치지 않는다. 계약이 모호하거나 틀렸으면 멈추고 보고한다(한쪽만 다르게 해석하면 합친 뒤 깨진다).
- 검사: C4, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 세션 C 지시문

```text
[공통 규칙] (붙여 넣기)

[병렬 개발 — 세션 C]
- 작업 폴더: ../hejo-wt-c, 브랜치 hejo/c(기준 <A커밋>).
- handoff.md 9절의 "C — HejoCore Swift 패키지"만 구현한다. 모델과 클라이언트는 docs/api-contract.md의 JSON과 정확히 일치시킨다.
- 세션 B가 같은 시간에 플러그인을 만든다. 계약 문서를 고치지 않는다. 계약이 모호하거나 틀렸으면 멈추고 보고한다.
- UI 코드(SwiftUI)는 넣지 않는다. D가 이 패키지의 공개 API만 써서 화면을 만들 수 있게 한다.
- 검사: C1, C2, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 세션 D 지시문

```text
[공통 규칙] (붙여 넣기)

[병렬 개발 — 세션 D]
- 작업 폴더: ../hejo-wt-d, 브랜치 hejo/d(기준 <C커밋>).
- handoff.md 9절의 "D — HejoApp 임시 UI"만 구현한다. HejoCore의 공개 API만 쓴다. HejoCore를 고쳐야 하면 멈추고 보고한다.
- 화면 배치는 design-drafts/hejo-mockup-v3.html을 느슨히 따르되 최종 UI가 아님을 파일 머리에 한 줄로 적는다.
- 검사: C1, C3, C5. 통과하면 커밋하고 커밋 전체 해시를 보고한다.
```

### 합치기 지시문 (B·D가 모두 끝난 뒤)

```text
[공통 규칙] (붙여 넣기)

[병렬 개발 — 합치기]
- 작업 폴더: 저장소 최상위.
- 새 브랜치에서 합친다: git switch -c hejo/integrate 09e071c0be872cb904116ec1ca8726a0bab14e89
- 순서대로 하나씩 합친다: git merge --no-ff hejo/a → git merge --no-ff hejo/b → git merge --no-ff hejo/c → git merge --no-ff hejo/d (hejo/d는 hejo/c를 포함하므로 c 다음에 합친다).
- 충돌이 나면 해결하지 말고 git merge --abort 후 어느 단계가 어느 파일을 건드렸는지 보고한다.
- 합친 커밋에서 C1–C5를 모두 실행한다.
- docs/changes/hejo-v1/impl-report.md를 작성한다: 단계별 브랜치·커밋, 합친 커밋, 검사 결과(명령·종료 코드·로그 위치), 도달 증거 수준, [미확인] 계약 항목, 미검증 범위.
- 다 끝나면 작업 폴더 정리 명령을 보고만 한다(실행은 사용자 확인 뒤): git worktree remove ../hejo-wt-b ; git worktree remove ../hejo-wt-c ; git worktree remove ../hejo-wt-d
```

---

## 끝난 뒤

어느 방식이든 `impl-report.md`가 생기면 계획 대화가 실제 커밋과 검사 로그를 읽고 AC1–AC9를 대조해 `verdict.md`를 쓴다. 푸시는 그 뒤 사용자가 화면에서 승인하면 진행한다.
