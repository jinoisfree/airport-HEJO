[설계 인계: release-v0.4.0 / 미반영 푸시 작업 통합과 v0.4.0 릴리스]

0. 기준
- base_commit: `fad47e1d03b580cd69cb3d6a08d5a447c77fd7f2`(브랜치 `hejo/v1`, 원격과 같음). 합칠 대상 `origin/finance-agent-turn` = `6754e1b5e9b6ab6008aaa36256d35c3c38374dec`. 공통 조상 `e637af6`.
- 마지막 릴리스: `v0.3.0` = `origin/main` = `59afde4`(가벼운 태그, GitHub 릴리스에 zip·sha256 두 자산).
- 작성일 2026-12-15. 진행 방식: 병렬개발(이 대화가 계획·통합·점검·커밋). 승인: 사용자 요청 "지금까지 커밋푸시한거 미반영된거 모두 최신본에 반영해서 릴리즈 진행하자".

1. 공식 문서
- 릴리스·서명·게시 절차: `scripts/package/README.md` 2절(빌드 번호, 서명, 서버 게시).
- 계약: `docs/api-contract.md`, `docs/api-examples/`. 합칠 작업 기록: `docs/changes/devroom-lead-pin-archive/`(hejo/v1 쪽), 브랜치의 `docs/changes/finance-agent-turn/`(handoff·impl-report·plan-review).
- 0.3.0 릴리스 노트 형식: `gh release view v0.3.0`의 본문.

2. 요구와 수락 기준
- REQ-R1 통합: 원격에 있으나 릴리스에 없는 작업을 모두 `hejo/v1`에 넣는다.
  - AC-R1.1: 통합 커밋 M에 대해 `git merge-base --is-ancestor fad47e1 M`와 `git merge-base --is-ancestor 6754e1b M`가 모두 종료 0.
  - AC-R1.2: `hejo/finance-accounts`(6c80bdd)·`hejo/natural-control-b8cd99c3`(9276cda)은 이미 `hejo/v1`에 포함됨을 다시 확인(`--is-ancestor` 종료 0). 할 일 없음.
- REQ-R2 무결: 합친 뒤 모든 검사가 통과한다(검사 목록은 8번).
- REQ-R3 릴리스: 버전 0.4.0.
  - AC-R3.1: `main`이 M으로 빨리 감기되어 원격 `main`·`hejo/v1`이 M을 가리킨다(사용자 푸시 승인 뒤 `ls-remote`로 확인).
  - AC-R3.2: `HEJO_VERSION=0.4.0 HEJO_SIGNING_IDENTITY="HEJO Local Signing"`로 만든 `dist/HEJO-0.4.0-<12자리>.zip`의 앱이 고정 인증서 서명(`서명: 고정 인증서` 출력, `codesign --verify --strict` 종료 0)이고 `HejoBuildCommit`이 M의 짧은 해시, 빌드 번호가 M의 커밋 UTC 시각, `shasum -a 256 -c` 통과.
  - AC-R3.3: 사용자 확인 뒤 `gh release create v0.4.0 --target M`(노트 + zip + sha256). `gh release view v0.4.0`에 자산 2개.
  - AC-R3.4: 서버 게시는 하지 않고 사용자에게 순서를 안내한다(`bash scripts/hermes/install.sh M` → `bash scripts/hermes/service.sh restart` → `bash scripts/package/publish-app.sh --zip <zip>`).

3. 유지할 계약: 계약 본문은 두 줄기가 각각 승인받아 바꾼 그대로 둔다. 이번 작업은 새 계약 변경을 만들지 않는다. 충돌은 두 쪽 내용을 모두 살리는 것만 한다.

4. 책임과 흐름: 이 대화가 병합·충돌 해소·검사·커밋·빌드·릴리스를 한다. 하위 에이전트 한 갈래(NOTES)가 릴리스 노트 문서만 쓴다.

5. 기존 경로 판정
- 충돌 해소 고정값(공식 원본):
  - `docs/api-contract.md` 15절 변경 이력 끝: hejo/v1의 `devroom-lead-pin-archive` 항목 다음에 finance의 `V7.4` 항목을 둔다(둘 다 유지, 시간 순).
  - `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`: HTTP 예시 수 223, 폴더 전체 236(합친 트리 `docs/api-examples/plugin/` 실측: 공통 조상 214, hejo/v1 +7, finance +2 = 223, 이벤트 12·events.sse 1 포함 236). 주석·@Test 이름·`#expect` 네 곳 모두.
  - `plugin/tests/test_contract_examples.py`: `EXPECTED_HTTP_EXAMPLES = 223`, 주석에 개발실 보관·탭 7개와 금융 V7.4(+2) 출처를 함께 적는다.
- 작업 폴더의 추적되지 않은 `docs/changes/finance-agent-turn/handoff.md`(브랜치 판보다 예전 설계 사본, 내용 다름 확인)는 병합 전에 저장소 밖 임시 폴더로 옮겨 백업한다(지우지 않음). 병합 뒤 그 경로에는 브랜치 판이 들어온다.
- 자동 병합된 `TopicWorkspace.swift`·`TopicWorkspaceContracts.swift`·`ARCHITECTURE.md`는 의미 충돌 여부를 시험과 눈으로 확인한다(개발실 보관·탭과 금융 공간 진입이 같은 화면 선택을 다룸).

6. 위험도: 일반. 근거: 이미 각각 검증·푸시된 두 줄기의 통합과 패키징이며 새 기능 코드는 쓰지 않는다. 다만 금융 쪽은 고위험 작업(개인정보·장부 변경)이었고 계약이 바뀌므로 전체 시험을 다시 돈다. 공개 릴리스는 되돌리기 어려우므로 `gh release create` 직전 사용자 확인을 받는다. 필요한 증거 수준: 1(빌드)·2(대역 통합 시험). 실제 Hermes·실제 앱 조작(3·4)은 서버 게시 뒤 사용자 확인.
- 롤백: 푸시 전이면 `git reset`으로 병합 취소. 릴리스 뒤 문제면 `gh release delete`·태그 삭제는 사용자 결정, 서버 게시를 하지 않았으므로 설치된 앱에는 영향 없음.

7. 변경 성격: 통합(동작은 두 줄기의 합). 비교: 각 줄기의 기존 시험이 합친 뒤에도 통과.

8. 수락 시험(모두 M의 작업 폴더에서, 로그는 `docs/changes/release-v0.4.0/logs/` 아래가 아니라 저장소 밖 임시 폴더에 두고 결과만 기록)
- T1 `bash scripts/check-private.sh` 종료 0, `--self-test` 종료 0, `--history` 종료 0.
- T2 `python3 -I scripts/check-examples.py` 통과.
- T3 플러그인 `cd plugin && HOME=$(mktemp -d) HERMES_HOME=$(mktemp -d) .venv/bin/python -m pytest -q -p no:cacheprovider` 실패 0.
- T4 `apps/macos/HejoCore`에서 `swift build`·`swift test` 실패 0.
- T5 `apps/macos/HejoApp`에서 `swift build`·`swift test` 실패 0(알려진 이슈 표시는 기록).
- T6 finance handoff 8.1절의 T11 명령 네 개가 모두 종료 1.
- T7 AC-R1.1·R1.2의 `--is-ancestor` 확인.
- T8 AC-R3.2의 빌드·서명·해시 확인.

9. 작업 범위와 병렬 갈래
- 범위 안: 병합, 충돌 해소, 릴리스 노트, 검사, 커밋, 푸시 승인 요청, 빌드, (확인 뒤) GitHub 릴리스.
- 범위 밖·금지: 새 기능·버그 수정, 계약 본문 새 변경, 실제 `~/.hermes` 접근·`install.sh`·서비스 재시작·`publish-app.sh`, 직접 `git push`, `finance-agent-turn` 원격 브랜치 삭제.
- 병렬 갈래: 1갈래. NOTES(`docs/changes/release-v0.4.0/release-notes.md` 새 파일, 난이도 단순): 0.3.0 노트 형식(새 기능·개선·요구 사항·검증·알려진 사항·설치)으로 `59afde4..fad47e1`과 `e637af6..6754e1b`의 사용자 관점 변경을 쉬운 한국어로 쓴다. 검증 수치·빌드 번호·파일 이름은 자리표시로 두고 통합 때 이 대화가 실제 값으로 채운다. 병합·충돌 해소는 세 파일 몇 줄이라 나누면 통합만 늘어 이 대화(sharedFiles)가 맡는다. 동시에 시작: NOTES와 이 대화의 병합. 가장 긴 선행 사슬: 없음.

10. 가정·미확정
- [확인] 서명 인증서 `HEJO Local Signing`이 로그인 키체인에 있음(`security find-identity -p codesigning`에서 1건). 첫 사용 때 키체인 확인창이 뜨면 사용자 허용이 필요할 수 있다.
- [확인] `plugin/.venv`가 이 작업 폴더에 있어 HejoApp 개발실 시험 4개를 그대로 돌릴 수 있다.
- [가정] 자동 병합된 화면 파일에 의미 충돌이 없다. 시험 실패 시 이 대화가 원인을 보고 두 줄기의 의도를 모두 살리는 최소 수정만 하고, 계약·범위가 바뀌면 멈춘다.

11. 사용자 확인: 요청 자체가 통합·릴리스 승인. 버전 0.4.0은 기능 추가 관례로 정함. `gh release create`는 실행 직전 질문 창으로 확인.

## 실행 기록(2026-12-15, 이 대화)

- 추적 안 된 옛 `docs/changes/finance-agent-turn/handoff.md`는 저장소 밖 임시 폴더로 옮겨 백업했다(지우지 않음).
- 병합 커밋 `d364618`: 충돌 3파일을 5번 고정값대로 해소. 자동 병합 화면 파일은 금융 쪽이 `TopicSelection.createTitle` 기본값 필드만 더하고 개발실 쪽이 보관 탭 필드를 더해 의미 충돌 없음(빌드·시험 통과).
- T1 `check-private.sh` 0, `--self-test` 0 (`--history`는 릴리스 문서 커밋 뒤 실행). T2 `check-examples.py` 통과(284개). T3 플러그인 2158 passed·2 skipped. T4 HejoCore 263 통과. T5 HejoApp 1402개: 첫 전체 실행에서 `PetTakeoffNoticeTests.backToBackTakeoffsEachGetTheirTurn`·`StudioConsentWireTests.pythonPeer(.none)` 실패(플러그인 시험과 동시 실행), 두 번째 전체 실행에서 `pythonPeer(.none)` 1건만 실패(자식 프로세스 `.child`, 3초 소켓 시간 제한), 두 묶음을 단독으로 돌리면 통과(PetTakeoff 1회, ConsentWire 3회 연속). 두 시험 파일은 이번 두 줄기 어느 쪽도 고치지 않았다. 판단: 전체 실행 부하에서의 시간 민감 시험 간헐 실패, 병합 회귀 아님. T6 T11 네 명령 모두 종료 1. T7 `fad47e1`·`6754e1b` 모두 `d364618`의 조상.
- 릴리스 노트 `release-notes.md`(NOTES 갈래): 시험 수는 실제 값으로 채움. 빌드 번호 `{{BUILD}}`는 마지막 커밋 시각으로 정해지므로 파일에는 자리표시로 두고, GitHub 릴리스 본문을 만들 때 실제 값으로 바꾼다.

## 2차 계획(2026-12-16): 최신 커밋으로 0.4.0 다시 빌드·공개 릴리스·서버 반영

사용자 요청: "미커밋푸시 포함하여 모두 최신버전으로 맞춰서 릴리즈 진행하자". 사용자 결정(질문 창): 버전 0.4.0 유지, 서버 반영까지 진행.

### 0. 기준
- [확인] 작업 폴더·다른 worktree에 미커밋 변경 없음. `origin/hejo/v1` = 로컬 `hejo/v1` = `ad6e2f3`(미푸시 0). `origin/finance-agent-turn`·`hejo/finance-accounts`·`hejo/natural-control-b8cd99c3` 모두 `hejo/v1`의 조상.
- [확인] `origin/main` = `b55da22`(1차 릴리스 문서)이고 `hejo/v1`의 조상. GitHub 릴리스는 0.3.0이 마지막이며 `v0.4.0` 태그·릴리스 없음. 1차 빌드 `dist/HEJO-0.4.0-202612151242.zip`은 공개되지 않았다.
- 추가 반영분: `b55da22..ad6e2f3` 15커밋(헤드 에이전트·헤드 기억·고용 템플릿 V7.5, 관제실 V7.6, 관련 수정, 작업 기록 문서).

### 1. 수락 기준
- AC2.1 릴리스 노트에 V7.5·V7.6 사용자 변경이 들어가고, 검증 수치·빌드 번호가 실제 값이다.
- AC2.2 T1~T5(1차 8절과 같은 명령) 통과. HejoApp의 알려진 시간 민감 시험은 1차처럼 단독 재실행으로 판정하고 기록한다.
- AC2.3 릴리스 커밋 M(노트·기록 커밋)을 `hejo/v1`과 `main`(빨리 감기)에 푸시. 푸시는 사용자 승인 화면으로만 한다. 승인 뒤 `ls-remote`로 둘 다 M 확인.
- AC2.4 `HEJO_VERSION=0.4.0 HEJO_SIGNING_IDENTITY="HEJO Local Signing" bash scripts/package/make-zip.sh`: `서명: 고정 인증서`, `codesign --verify --strict` 0, `HejoBuildCommit` = M 짧은 해시, `shasum -a 256 -c` 0.
- AC2.5 실행 직전 질문 창 확인 뒤 `gh release create v0.4.0 --target M` (노트 + zip + sha256). `gh release view v0.4.0` 자산 2개.
- AC2.6 서버 반영(사용자 승인): `bash scripts/hermes/install.sh M` → `bash scripts/hermes/service.sh restart` → `bash scripts/package/publish-app.sh --zip <zip>` 종료 0("같은 커밋" 한 줄). 실패하면 README 2절 사유표의 조치만 하고, 우회 옵션(`--force`·`--allow-adhoc`)은 쓰지 않는다.

### 2. 갈래
- NOTES: `docs/changes/release-v0.4.0/release-notes.md`만 고친다. `b55da22..ad6e2f3`의 사용자 관점 변경(헤드 에이전트·헤드 기억·고용 템플릿, 관제실 칸·관제 기록부·관제실 설정, 헤드 해제 뒤 읽기 전용, 수정 사항)을 기존 형식에 맞춰 쉬운 한국어로 더한다. 수치·빌드는 자리표시.
- 이 대화: 시험, 기록, 커밋, 빌드, 릴리스, 서버 반영.

### 3. 위험·롤백
- 공개 릴리스·서버 게시는 되돌리기 어렵다. 릴리스는 질문 창 확인 뒤, 게시는 같은 커밋 확인을 통과할 때만 한다.
- 서비스 재시작 동안 HEJO 연결이 잠깐 끊긴다(사용자 승인 범위).
- 롤백: 게시 전 실패면 아무것도 바꾸지 않는다. 설치 뒤 문제면 `install.sh <이전 커밋>` → 재시작. 릴리스 삭제는 사용자 결정.

### 2차 실행 기록(2026-12-16)
- NOTES 갈래: `b55da22..ad6e2f3`의 사용자 변경(헤드 에이전트·헤드 기억·직원별 관리·고용 템플릿·관제실·관제 기록부·관제실 설정, 헤드 해제 뒤 읽기 전용 등)을 노트에 더함. 빌드 번호 `{{BUILD}}`는 1차처럼 GitHub 릴리스 본문을 만들 때 실제 값으로 바꾼다.
- 시험(기준 `ad6e2f3` + 이 문서·노트 변경, 코드 변경 없음, 로그는 저장소 밖 임시 폴더): T1 `check-private.sh` 0, `--self-test` 0. T2 `check-examples.py` 329개 통과. T3 플러그인 2625 passed·2 skipped. T4 HejoCore 263 통과. T5 HejoApp 1467개 통과(알려진 이슈 표시 2건, 실패 0). 세 묶음은 차례로 돌려 1차의 동시 실행 부하 간헐 실패를 피했다.
- `--history`와 빌드·서명(AC2.4)은 릴리스 커밋 M 뒤에 실행한다.
- 푸시: 사용자 승인 뒤 `ls-remote`로 `hejo/v1`·`main` 모두 `713fc63` 확인(AC2.3).
- 빌드: 처음 실행은 `make-zip.sh`가 1차 때의 `dist/HEJO.app`을 다시 묶어 옛 빌드 번호가 나왔다(스크립트는 앱이 없을 때만 빌드). `dist/HEJO.app`을 지우고 다시 빌드: `서명: 고정 인증서`, 빌드 `202612160506`, `HejoBuildCommit` `713fc63`, `codesign --verify --strict` 0(압축을 푼 앱도 0), `shasum -a 256 -c` OK(AC2.4).
- 릴리스: 질문 창 확인 뒤 `gh release create v0.4.0 --target 713fc63`(본문은 노트, `{{BUILD}}` → `202612160506`). 자산 2개, Latest, 태그 `v0.4.0` = `713fc63`(AC2.5).
- 서버 반영: `install.sh 713fc63` 0(의존성 변화 없음) → `service.sh restart` 0(running) → 실행 기록 커밋 `713fc63` 확인 → `publish-app.sh --zip dist/HEJO-0.4.0-202612160506.zip` 0, "설치 기록과 지금 도는 플러그인이 모두 이 앱과 같은 커밋" 확인, 이전 압축 파일 1개 정리(AC2.6). 우회 옵션은 쓰지 않았다.
- 남는 확인: 헤드·관제실은 실제 Hermes에서 사용자가 앱으로 확인해야 한다(증거 수준 3·4, 노트 '알려진 사항').
