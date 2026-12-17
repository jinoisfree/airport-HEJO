[설계 인계: release-v0.4.1 / 펫·창 개선 작은 릴리스]

0. 기준
- 작성일 2026-12-17. 진행 방식: 병렬개발(이 대화가 계획·통합·점검·커밋·빌드·릴리스·서버 반영).
- 사용자 요청: "이제 릴리즈하자 작은버전으로". 사용자 결정(질문 창): 서버 반영까지 진행.
- 마지막 릴리스: `v0.4.0` = `713fc63`(GitHub Latest, 자산 2개). `origin/main` = `601fa5a`(v0.4.0 실행 기록).
- 현재 `hejo/v1` = `origin/hejo/v1` = `b23bd3c`. 추가 반영분 `713fc63..b23bd3c`: 43b7b2d(관제실 칸 펫 시선 범위), b23bd3c(터미널이 열리면 바깥 펫 숨김, 창 최대화·이전 크기 버튼 T6·T7), 601fa5a(문서).
- 버전: 0.4.1(작은 버전, 기능 소폭 추가·개선). 계약·플러그인 코드 변경 없음(`git diff 713fc63..b23bd3c -- plugin docs/api-contract.md docs/api-examples`가 비어야 함).

1. 수락 기준
- AC1 릴리스 노트 `docs/changes/release-v0.4.1/release-notes.md`: 0.4.0 형식(새 기능·개선·요구 사항·검증·설치)으로 세 가지 사용자 변경을 쉬운 한국어로 적는다. 검증 수치는 실제 값, 빌드 번호는 `{{BUILD}}` 자리표시(릴리스 본문을 만들 때 실제 값).
- AC2 시험(코드 변경 없음, 로그는 저장소 밖 임시 폴더): T1 `check-private.sh` 0·`--self-test` 0, T2 `check-examples.py` 통과, T3 플러그인 pytest(임시 HOME·HERMES_HOME) 실패 0, T4 HejoCore `swift test` 0, T5 HejoApp `swift test` 0(알려진 시간 민감 시험은 단독 재실행으로 판정·기록). 세 묶음은 차례로 돌린다.
- AC3 릴리스 커밋 M(노트·기록)을 `hejo/v1`과 `main`(빨리 감기, `601fa5a`가 M의 조상)에 푸시. 푸시는 사용자 승인 화면으로만. 승인 뒤 `ls-remote`로 둘 다 M 확인. `--history` 검사는 M 뒤 푸시 전에 0.
- AC4 `dist/HEJO.app`을 지운 뒤 `HEJO_VERSION=0.4.1 HEJO_SIGNING_IDENTITY="HEJO Local Signing" bash scripts/package/make-zip.sh`: `서명: 고정 인증서`, `codesign --verify --strict` 0, `HejoBuildCommit` = M 짧은 해시, `shasum -a 256 -c` 0.
- AC5 실행 직전 질문 창 확인 뒤 `gh release create v0.4.1 --target M`(노트 + zip + sha256). `gh release view v0.4.1` 자산 2개, Latest.
- AC6 서버 반영(사용자 승인됨): `bash scripts/hermes/install.sh M` → `bash scripts/hermes/service.sh restart` → `bash scripts/package/publish-app.sh --zip <zip>` 종료 0("같은 커밋" 한 줄). 실패하면 README 2절 사유표의 조치만 하고 `--force`·`--allow-adhoc`은 쓰지 않는다.

2. 갈래
- NOTES: `docs/changes/release-v0.4.1/release-notes.md`(새 파일)만 쓴다. 0.4.0 노트(`docs/changes/release-v0.4.0/release-notes.md`) 형식, 설치 절은 0.4.0과 같은 방식으로 파일 이름만 0.4.1로.
- 이 대화: 시험, 기록, 커밋, 빌드, 릴리스, 서버 반영.

3. 위험·롤백
- 위험: 낮음(앱 화면 동작만 바뀜, 서버 코드 변화 없음). 다만 공개 릴리스·서버 게시는 되돌리기 어렵다. 서비스 재시작 동안 HEJO 연결이 잠깐 끊긴다(사용자 승인 범위).
- 롤백: 게시 전 실패면 아무것도 바꾸지 않는다. 설치 뒤 문제면 `install.sh 713fc63` → 재시작. 릴리스 삭제는 사용자 결정.

## 실행 기록(2026-12-17, 이 대화)
- NOTES 갈래: 노트 작성. 시험 수는 이 대화가 실제 값으로 채웠고, `{{BUILD}}`는 GitHub 릴리스 본문을 만들 때 바꾼다.
- `git diff 713fc63..b23bd3c -- plugin docs/api-contract.md docs/api-examples` 비어 있음(서버·계약 변경 없음).
- 시험(기준 b23bd3c + 노트·기록, 코드 변경 없음, 로그는 저장소 밖 임시 폴더, 차례로 실행): T1 `check-private.sh` 0, `--self-test` 0. T2 `check-examples.py` 329개. T3 플러그인 2625 passed·2 skipped. T4 HejoCore 263 통과. T5 HejoApp 1483개 통과(알려진 이슈 표시 2건, 실패 0).
- `--history`, 빌드·서명(AC4), 릴리스(AC5), 서버 반영(AC6)은 릴리스 커밋 M 뒤에 한다.
- 푸시: 사용자 승인 뒤 `ls-remote`로 `hejo/v1`·`main` 모두 `76ea35e` 확인(AC3). `--history` 0.
- 빌드: `dist/HEJO.app`을 지운 뒤 빌드. `서명: 고정 인증서`, 빌드 `202612170011`, `HejoBuildCommit` `76ea35e`, `codesign --verify --strict` 0(압축을 푼 앱도 0), `shasum -a 256 -c` OK(AC4).
- 릴리스: 질문 창 확인 뒤 `gh release create v0.4.1 --target 76ea35e`(본문은 노트, `{{BUILD}}` → `202612170011`). 자산 2개, Latest, 태그 `v0.4.1` = `76ea35e`(AC5).
- 서버 반영: `install.sh 76ea35e` 0(의존성 변화 없음) → `service.sh restart` 0(running). 재시작 직후 첫 게시는 `running-mismatch`(종료 6, 플러그인이 아직 새 코드를 올리기 전)로 거부됐고, 10초 뒤 다시 게시해 0. "설치 기록과 지금 도는 플러그인이 모두 이 앱과 같은 커밋" 확인, 이전 압축 파일 1개 정리(AC6). 우회 옵션은 쓰지 않았다.
- 남는 확인: 펫 숨김·창 버튼·시선 범위는 실제 앱에서 사용자가 눈으로 확인한다(자동 업데이트로 0.4.1을 받은 뒤).
