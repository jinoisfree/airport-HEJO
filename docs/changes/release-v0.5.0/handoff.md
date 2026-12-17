[설계 인계: release-v0.5.0 / 헤드 위임 보고와 관제실 칸 펫 릴리스]

0. 기준
- 작성일 2026-12-17. 진행 방식: 병렬개발 대화(head-delegation)가 이어서 맡는다. 이 대화가 기록·시험·커밋·빌드·릴리스·서버 반영을 한다(갈래 없음).
- 사용자 요청: "미커밋된거 모두 적용하여 릴리즈하자". 사용자 결정(질문 창, 2026-12-17): 버전 0.5.0, 서버 반영까지 진행.
- 미커밋 변경: 없음(시작 때 `git status` 비어 있음). 릴리스 대상은 커밋된 `hejo/v1` = `origin/hejo/v1` = `b1ae343`.
- 마지막 릴리스: `v0.4.1` = `76ea35e`(GitHub Latest). `origin/main` = `2ecd698`(v0.4.1 실행 기록).
- 반영분 `2ecd698..b1ae343`:
  - head-delegation(계약 V7.7, 플러그인, 앱, 문서): `ad0c2a7`, `e5878db`, `ab5a746`, `986c750`, `6765fd4`, `d881886`, `5640329`, `331883b`, `ea32f31`, `dc64fa5`, `035590e`, `6ddc7c8`, `0bff193`, `9e1bc71`. 독립 검증 2회차 판정 '완료(조건부)'(`docs/changes/head-delegation/verdict.md`).
  - 관제실 칸 펫(앱만): `7609ac5`, `b94f1e7`, `24b90cd`, `4e4648a`, `d68db2c`, `4ee0a73`, `b1ae343`. 기록은 `docs/changes/16a6d465-229c-47a0-af4f-fe80bc98e370/result.md`.
- 버전: 0.5.0(새 기능, 계약·서버 플러그인 변경 있음).

1. 수락 기준
- AC1 릴리스 노트 `release-notes.md`: 0.4.1 형식(새 기능·개선·알아 둘 것·요구 사항·검증·설치)을 쉬운 한국어로. 시험 수는 실제 값, 빌드 번호는 `{{BUILD}}` 자리표시(릴리스 본문을 만들 때 실제 값).
- AC2 시험(로그는 저장소 밖 임시 폴더, 차례로): T1 `check-private.sh` 0·`--self-test` 0, T2 `check-examples.py` 통과, T3 플러그인 pytest 실패 0, T4 HejoCore `swift test` 0, T5 HejoApp `swift test` 0(알려진 시간 민감 시험은 단독 재실행으로 판정·기록).
- AC3 릴리스 커밋 M(노트·기록)을 `hejo/v1`과 `main`(빨리 감기, `2ecd698`이 M의 조상)에 푸시. 푸시는 사용자 승인 화면으로만. 승인 뒤 `ls-remote`로 둘 다 M 확인. `--history` 검사는 M 뒤 푸시 전에 0.
- AC4 `dist/HEJO.app`을 지운 뒤 `HEJO_VERSION=0.5.0 HEJO_SIGNING_IDENTITY="HEJO Local Signing" bash scripts/package/make-zip.sh`: `서명: 고정 인증서`, `codesign --verify --strict` 0, `HejoBuildCommit` = M 짧은 해시, `shasum -a 256 -c` 0.
- AC5 `gh release create v0.5.0 --target M`(노트 + zip + sha256). `gh release view v0.5.0` 자산 2개, Latest.
- AC6 서버 반영(사용자 승인됨): `bash scripts/hermes/install.sh M` → `bash scripts/hermes/service.sh restart` → `bash scripts/package/publish-app.sh --zip <zip>` 종료 0("같은 커밋"). 실패하면 `scripts/hermes/README.md`의 사유표 조치만 하고 `--force`·`--allow-adhoc`은 쓰지 않는다.

2. 위험·롤백
- 위험: 일반 이상. 서버 플러그인과 DB에 표 2개·열 1개가 더해진다(스키마 번호 3 그대로, 옛 코드도 연다). 서비스 재시작 동안 HEJO 연결이 끊기고 진행 중인 직원 답은 `interrupted`로 닫힌다(사용자 승인 범위). 공개 릴리스·서버 게시는 되돌리기 어렵다.
- 롤백: 게시 전 실패면 아무것도 바꾸지 않는다. 설치 뒤 문제면 `docs/changes/head-delegation/handoff.md` 6절의 롤백 절차(서비스 중지 → DB 복사 → `rollback.sql` → `install.sh 76ea35e` → 재시작)를 따른다. `rollback.sql`을 건너뛰면 옛 코드가 보고 전달을 원래 사용자 글로 다시 실행할 수 있다. 릴리스 삭제는 사용자 결정.

3. 설치 뒤 사용자 확인
- head-delegation handoff 10절 M-01: 관제실에 파일을 올리고 헤드에게 다른 직원으로 메일 발송을 넘기게 한다. 관제실에 허락 카드가 뜨는지, 보고와 '자세히 보기' 줄이 오는지, 메일에 첨부가 붙는지 본다.
- 관제실 칸 펫의 새 그림과 쉬기 동작.

## 실행 기록(2026-12-17, 이 대화)
- 시험(기준 `b1ae343` + 노트·기록, 코드 변경 없음, 로그는 저장소 밖 임시 폴더, 차례로 실행): T1 `check-private.sh` 0, `--self-test` 0. T2 `check-examples.py` 332개. T3 플러그인 2769 passed·2 skipped. T4 HejoCore 272 통과. T5 HejoApp 1507개 통과(알려진 이슈 표시 2건, 실패 0).
- `--history`, 푸시(AC3), 빌드·서명(AC4), 릴리스(AC5), 서버 반영(AC6)은 릴리스 커밋 M 뒤에 한다.
- 릴리스 커밋 M = `8c31b59`. `--history` 0(푸시 전).
- 푸시: 사용자 승인 뒤 `ls-remote`로 `hejo/v1`·`main` 모두 `8c31b59` 확인(AC3).
- 빌드: `dist/HEJO.app`을 지운 뒤 빌드. `서명: 고정 인증서`, 빌드 `202612170534`, `HejoBuildCommit` `8c31b59`, `codesign --verify --strict` 0(압축을 푼 앱도 0), `shasum -a 256 -c` OK(AC4). sha256 `718b1832ba8469886d33219a58072caf8340fcf94c4c750e9c6f5f6dded0d9a7`.
- 릴리스: `gh release create v0.5.0 --target 8c31b59`(본문은 노트, `{{BUILD}}` → `202612170534`). 자산 2개, Latest, 태그 `v0.5.0` = `8c31b59`(AC5).
- 서버 반영: `install.sh 8c31b59` 0(의존성 변화 없음, `hejo_app` 이미 켜짐) → `service.sh restart` 0 → `publish-app.sh --zip dist/HEJO-0.5.0-202612170534.zip` 첫 시도 0. "설치 기록과 지금 도는 플러그인이 모두 이 앱과 같은 커밋(8c31b59)" 확인, 이전 압축 파일 1개 정리(AC6). 우회 옵션은 쓰지 않았다.
- 남는 확인: 앱 업데이트로 0.5.0을 받은 뒤 3절의 사용자 확인(M-01, 관제실 칸 펫).

