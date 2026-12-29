# HEJO 맥북 설치 안내

서버 Mac에서 돌아가는 Hermes에, 다른 Mac(맥북)의 HEJO 앱으로 Tailscale을 통해 연결하는 방법이다. 요구: macOS 14 이상.

## 1. Tailscale 로그인

맥북에서 Tailscale 앱에 로그인한다. 서버 Mac과 **같은 tailnet**이어야 한다. 서버 Mac의 tailnet 주소(Tailscale 앱의 기기 목록에서 확인)를 적어 둔다.

## 2. 앱 받기

방법 A. 만들어 둔 zip을 받는다: `HEJO-<버전>-<빌드>.zip`을 풀면 `HEJO.app`이 나온다. 같이 있는 `HEJO-<버전>-<빌드>.zip.sha256`으로 확인할 수 있다(`shasum -a 256 -c HEJO-<버전>-<빌드>.zip.sha256`). `HEJO.app`은 응용 프로그램 폴더 등 원하는 곳에 둔다.

방법 B. 저장소를 받아 직접 빌드한다(Xcode 또는 Command Line Tools 필요).

```bash
bash scripts/package/make-zip.sh        # 결과: dist/HEJO.app, dist/HEJO-<버전>-<빌드>.zip(+ .sha256)
```

앱만 필요하면 `bash scripts/package/build-app.sh`. 출력 폴더는 `--out <폴더>`로 바꾼다(기본 `dist/`, git 무시 폴더).

`CFBundleShortVersionString`은 소스 사본의 [VERSION](../../VERSION)을 따른다. `HEJO_VERSION`을 지정하면 그 값이 일치해야 한다. `CFBundleVersion`은 소스 HEAD의 커밋 시각(UTC)을 적은 12자리 `YYYYMMDDHHMM`이다. 같은 분에 만든 커밋은 번호가 같을 수 있다. Git 저장소가 아니면 개발용 `0`을 사용하며 `HEJO_BUILD`로 지정할 수 있다. `0`이 아닌 값은 연도 2024~2099의 실제 UTC 날짜·시각이어야 한다. `HejoBuildCommit`은 짧은 Git 해시다.

### 자동 준비와 게시

Paseo와 [Duet](../../docs/duet-mcp.md)은 같은 [릴리스 지침](../../AGENTS.md)을 따른다. GitHub CLI가 인증되어 있고 전체 이력과 최신 원격 main이 포함된 작업 사본을 사용한다. 담당자 한 명이 같은 작업 폴더에서 진행한다.

|단계|실행 방법과 확인할 결과|
|---|---|
|조회|`bash scripts/release.sh auto`로 다음 후보를 확인한다. 버전을 지정하려면 `--version X.Y.Z`, 서버의 AppRelease 응답 본문 파일이 있으면 `--server "$SERVER_JSON"`을 붙인다. 후보는 소스와 변경 이력, 커밋 제목, 태그, 제공된 서버 버전 중 가장 높은 번호의 마지막 숫자를 1 올린 값이다. 서버를 생략하면 그곳에서만 사용한 번호는 알 수 없다.|
|로컬 준비|아래 고정 인증서 설정과 [시험 순서](../../AGENTS.md)의 릴리스 직전 확인을 마친 뒤 `bash scripts/release.sh auto --prepare`를 실행한다. 조회에 쓴 선택 인자도 함께 준다. 커밋한 미출시 항목을 새 버전으로 옮긴다. 비어 있으면 이전 릴리스 이후의 기능 추가와 오류 수정 커밋을 종류별로 집계한다. 공개할 변경이 없으면 중단한다.|
|원격 반영|검사 결과와 릴리스 커밋을 확인한다. Paseo에서 해당 커밋의 푸시 승인을 받고, 별도 승인 절차에 따라 원격 main에 같은 커밋이 포함되도록 한다. 커밋 해시를 바꾸는 스쿼시 병합은 이 확인을 통과할 수 없다. 푸시 승인과 릴리스 승인은 따로이고 서로 대신하지 않는다. 헤드 대화에서 확인한 푸시는 보여 준 커밋 하나의 푸시 승인일 뿐이다.|
|재개|`bash scripts/release.sh auto --resume`으로 현재 단계를 다시 확인한다. ZIP과 로컬 진행 기록을 유지한다. 실패 시 같은 버전을 새로 만들거나 공개한 ZIP을 다시 압축하지 않는다.|
|GitHub 공개|태그 생성과 정식 공개를 승인받은 운영자가 `bash scripts/release.sh publish github --zip "$ZIP"`을 터미널에서 실행한다. 대상과 서명을 확인하고 화면에 표시된 승인 문구를 입력한다. 공개 후 자산 대조 실패 시 기존 자산을 덮어쓰지 말고 GitHub의 태그·초안·자산 상태부터 확인한다.|
|서버 게시|서버 Mac에서 같은 릴리스 커밋을 체크아웃하고 해당 플러그인의 설치·실행 기록을 확인한다. 서버 게시를 승인받은 운영자가 `bash scripts/release.sh publish server --zip "$ZIP"`을 실행해 별도로 확인한다. 기존 게시 스크립트가 동일 ZIP만 게시한다. 두 publish 명령에도 현재 서버 응답을 `--server "$SERVER_JSON"`으로 전달할 수 있다.|
|최종 확인|게시 후 새 응답을 받아 원래 작업 폴더에서 `bash scripts/release.sh auto --resume --server "$SERVER_JSON"`을 실행한다. `verified`는 해당 응답과 공개 자산이 일치함을 뜻한다. 설치 완료는 각 기기의 앱 정보에서 따로 확인한다.|

`ZIP`은 준비한 압축 파일의 경로, `SERVER_JSON`은 저장소 밖에서 받은 응답 본문 경로다. 인증 정보나 응답 파일을 커밋하지 않는다. 승인 입력은 운영자 터미널에서만 받는다. 자동 준비와 재개는 원격 게시를 실행하지 않는다.

재개에 필요한 로컬 기록은 `git rev-parse --git-path hejo-release-auto.json`으로 찾는다. GitHub와 공유되지 않으므로 다른 기기에서는 같은 소스 커밋과 원본 ZIP을 사용해 아래 개별 검증 명령을 실행한다. 서버 게시 후에는 원래 준비한 작업 폴더에서 최신 응답을 대조한다.

|출력|다음 단계|
|---|---|
|`await_push`|푸시 승인과 main 반영 여부를 확인한다.|
|`await_release`|태그 대상과 GitHub 정식 릴리스 공개를 확인한다.|
|`await_server`|공개 ZIP은 확인됐다. 서버가 이미 갱신됐을 수 있으므로 최신 응답을 먼저 대조한다.|
|`verified`|제공된 응답 시점의 버전·빌드·커밋·크기·SHA256이 모두 일치한다.|

원격 main 커밋을 로컬에서 찾을 수 없으면 최신 이력을 가져와 릴리스 커밋을 유지한 채 재개한다. 자동 준비가 실행하는 개인정보·계약 검사는 앱의 기능 시험과 별도다. 커밋이나 ZIP 생성 직후 진행 기록을 저장하기 전에 강제 종료됐다면 재시도 전에 HEAD와 출력 폴더를 점검한다.

### 릴리스 준비와 확인

저장소 루트에서 실행한다. [공통 개발 규칙](../../AGENTS.md)에 따라 담당자 한 명이 준비한다. GitHub 조회에는 `origin`에 해당하는 저장소를 읽을 수 있도록 인증된 GitHub CLI(`gh`)가 필요하다.

1. `bash scripts/release.sh status`로 소스 기준, HEAD, 원격 main, 태그와 공개 릴리스를 비교한다. 서버 응답이 없으면 게시 버전은 미확인이다. 태그 이후 커밋이나 설치본만으로 서버 버전을 정하지 않는다.
2. [CHANGELOG.md](../../CHANGELOG.md)의 `## [Unreleased]`에 변경 내역을 적고 먼저 커밋한다. 전체 이력과 최신 main을 포함한 작업 사본에서 `bash scripts/release.sh prepare X.Y.Z`를 실행한다. 실제 번호는 소스와 기록, 로컬·원격 태그와 `release: HEJO X.Y.Z` 커밋 제목에 등장한 번호보다 커야 한다. 별도로 알려진 설치본과 서버 버전도 확인해 이미 쓴 번호를 피한다.
3. `bash scripts/release.sh check`로 두 파일을 검사하고 결과를 검토한다. 웹앱이 바뀌었으면 [웹앱 브라우저 시험](../webapp/README.md#브라우저-시험)도 돌린다. 기본 플러그인 시험은 이 시험을 건너뛴다. 프로젝트 검사 후 `release: HEJO X.Y.Z` 제목으로 커밋한다. 깨끗한 작업 사본에서 아래 서명 설정을 갖추고 `bash scripts/release.sh package`로 새 ZIP을 만든다.
4. 승인된 절차로 해당 커밋을 원격에 반영하고 같은 커밋에 `vX.Y.Z` 태그와 정식 GitHub Release를 게시한다. 자산 이름은 `HEJO-<버전>-<빌드>.zip`으로 유지한다. 위의 운영자용 게시 명령을 사용할 수 있다.
5. 서버에 아래 절차로 동일 파일을 게시한다. 권한이 있는 운영자가 받은 `GET /api/plugins/hejo_app/app/release`의 응답 본문만 저장소 밖 JSON 파일로 준비한다. 인증 헤더는 넣지 않는다. `bash scripts/release.sh verify --zip "$ZIP" --server "$SERVER_JSON"`으로 버전·빌드·커밋·크기·SHA256을 대조한다. 입력 파일은 그 응답 시점만 증명하므로 최신 상태를 확인할 때 다시 받는다.

개별 검사 명령 `python3 -I scripts/package/release_check.py check --source .`은 버전 한 줄을 출력한다. `--zip "$ZIP" --json`을 더하면 검사한 다섯 필드를 JSON 한 줄로 출력한다. `ZIP`과 `SERVER_JSON`은 각각 원본 압축 파일과 서버 응답 파일 경로를 담은 셸 변수다.

### 서명(고정 인증서)

빌드 Mac의 키체인에 있는 **자체 서명 코드 서명 인증서 하나**로 모든 빌드에 서명한다. 그러면 빌드가 바뀌어도 앱의 코드 신원이 같아 업데이트 뒤 키체인 접근 확인창이 다시 뜨지 않고, 설치된 앱은 **자기와 같은 인증서로 서명된 업데이트만** 설치한다(서버의 릴리스 폴더에 쓸 수 있는 누군가가 다른 앱을 퍼뜨릴 수 없다). 인증서와 키는 빌드 Mac의 키체인에만 있고 저장소에는 들어가지 않는다.

1. 한 번만: `bash scripts/package/make-signing-identity.sh`(기본 이름 `HEJO Local Signing`, `--name`·`--keychain`·`--days`로 바꿈). 로그인 키체인에 RSA 2048 인증서와 개인 키를 넣는다. 신뢰 설정·검색 목록은 바꾸지 않고 로그인 암호도 묻지 않는다. 같은 이름이 이미 있으면 만들지 않는다.
2. 빌드할 때: `export HEJO_SIGNING_IDENTITY="HEJO Local Signing"`(로그인 키체인이 아닌 곳에 넣었으면 `HEJO_SIGNING_KEYCHAIN=<키체인 파일>`도). `build-app.sh`가 그 인증서로 서명하고 지정 요구 사항을 `identifier "app.hejo.HEJO" and certificate leaf = H"<인증서 SHA-1>"`로 정한 뒤 `서명: 고정 인증서`라고 알린다. 변수가 없으면 지금처럼 ad-hoc으로 서명하고 `서명: ad-hoc(개발용)`이라고 알린다. 출력에는 인증서 이름·해시를 쓰지 않는다(`--show-signer`를 주면 SHA-1을 쓴다).
3. `codesign`이 이 키를 처음 쓸 때 키체인 접근 확인창이 뜰 수 있다. **항상 허용**을 누르면 다음부터 묻지 않아 빌드가 사람 없이 돈다. **허용**은 그때 한 번만이라 빌드할 때마다 묻는다.
4. **백업**: 키체인 접근 앱의 '내 인증서'에서 이 인증서(개인 키 포함)를 `.p12`로 내보내 안전한 곳에 둔다. 인증서를 잃으면 이미 설치된 앱은 새 인증서로 서명된 업데이트를 받지 않으므로, 각 Mac에서 새 앱을 **한 번 손으로 다시 설치**해야 한다.

`publish-app.sh`는 고정 인증서로 서명되지 않은 압축 파일(ad-hoc·서명 없음)을 거부한다. 개발·시험용으로 일부러 게시할 때만 `--allow-adhoc`을 준다(고정 서명으로 설치된 앱은 그 빌드를 받지 않는다). ad-hoc으로 설치된 앱은 서명한 곳을 확인하지 않고 업데이트를 받으며 정보 탭에 그 사실이 보인다. 고정 인증서로 서명된 빌드를 한 번 설치하면 그 뒤로는 같은 인증서의 업데이트만 받는다. 자체 시험: `bash scripts/package/make-signing-identity.sh --self-test`(임시 키체인만 쓰고 지운다).

### 서버에 게시(앱 자체 갱신)

서버 Mac에도 인증된 `gh`와 릴리스 커밋을 체크아웃한 저장소가 필요하다. GitHub 정식 릴리스가 먼저 공개된 뒤 서버에서 설치(`bash scripts/hermes/install.sh <앱 커밋>`, 게이트웨이도 다시 켠다) → 서비스 재시작(`bash scripts/hermes/service.sh restart`) → 게시 차례로 한다. 설치와 재시작은 [서버 안내](../hermes/README.md#hermes-업데이트-절차운영자)를 따른다. `bash scripts/package/publish-app.sh --zip "$ZIP"`으로 GitHub에 공개한 **원본 ZIP**을 게시한다. 게시 단계의 자동 압축과 `--out`은 폐지했다. 다시 압축하면 바이트가 달라질 수 있다. 태그·커밋·자산 이름·크기·SHA256이 다르거나 GitHub가 digest를 제공하지 않으면 중단한다. 이때 원본과 공개 자산을 다시 확인한다. `--force`와 `--allow-adhoc`으로 이 검사를 생략할 수 없다.

게시 위치는 `$HERMES_HOME/hejo_app/app-releases/`이다. `--home`으로 홈을, `--source`로 소스 사본을 지정할 수 있다. 앱은 같은 로그인으로 `/api/plugins/hejo_app/app/release`를 조회해 더 큰 빌드가 있으면 받아 갱신한다. 자체 시험은 `bash scripts/package/publish-app.sh --self-test`로 실행한다.

**게시 전 같은 커밋 확인.** 게시는 릴리스 폴더에 잠금을 걸거나 무엇이든 쓰기 전에 앱과 서버 플러그인이 **같은 커밋**인지 확인한다. 앱 쪽은 압축 파일의 `HejoBuildCommit`(짧은 해시)을 저장소(`--source`가 있으면 그 사본, 없으면 스크립트의 저장소)에서 `git rev-parse`로 푼 전체 해시 하나, 서버 쪽은 두 기록이다. (1) 설치 기록: `install.sh`가 남기는 `$HERMES_HOME/plugins/hejo_app/.installed-commit`의 첫 줄(40자리 16진수, 일반 파일). (2) 실행 기록: HEJO 본체(웹 서비스)가 켜질 때 적는 `$HERMES_HOME/hejo_app/running.json`, 정확히 `{"commit": 40자리 소문자 16진수 | null, "pid": 정수, "started_at": 문자열}`. 둘 다 읽기만 하고 링크를 따라가지 않으며, 확인 단계에서는 `hejo_app` 폴더를 만들지 않는다. 앱의 전체 해시가 설치 기록과, 이어서 실행 기록의 `commit`과 글자 그대로 같을 때만 게시하고 "설치 기록과 지금 도는 플러그인이 모두 이 앱과 같은 커밋"이라고 한 줄 알린다(`pid`가 살아 있는지는 보지 않는다). 그 밖에는 모두 거부한다(종료 6). 출력에는 앱의 짧은 해시와 사유 종류만 쓰고 기록의 값·경로·pid·시각은 쓰지 않는다. 거부는 쓰기 전이라 이미 게시된 `latest.json`과 zip은 그대로 남는다. 확인을 건너뛰는 옵션·환경 변수는 없다.

| 사유 종류 | 경우 | 조치 |
| --- | --- | --- |
| `commit-mismatch` | 설치 기록이 다른 커밋(`plugin/` 내용이 같아도) | `bash scripts/hermes/install.sh <앱 커밋>` → Hermes 웹 서비스 다시 시작 → 다시 게시 |
| `app-commit-empty` | 앱의 `HejoBuildCommit`이 빈 값 | git 저장소에서 다시 빌드 → 같은 커밋 설치 → 다시 게시 |
| `app-commit-unknown` | 짧은 해시가 저장소에 없거나 여러 커밋에 걸려 모호함 | `--source`(없으면 스크립트의 저장소)가 앱을 빌드한 저장소인지 확인 |
| `repo-unreadable` | `--source`가 git 저장소가 아님 | 올바른 저장소 사본을 준다 |
| `record-missing`·`record-link`·`record-invalid` | 설치 기록 없음(게이트웨이를 다시 켜지 못해 설치가 끝나지 않은 때 포함)·심볼릭 링크·40자리 16진수 아님 | `install.sh <앱 커밋>` → 서비스 다시 시작 → 다시 게시 |
| `running-missing` | 실행 기록(또는 `hejo_app` 폴더) 없음: 서비스가 새 플러그인을 아직 올리지 않음 | `bash scripts/hermes/service.sh restart` → 다시 게시 |
| `running-mismatch` | 실행 기록의 `commit`이 다른 커밋 또는 `null`: 설치는 맞지만 도는 코드가 옛 판 | `bash scripts/hermes/service.sh restart` → 다시 게시 |
| `running-invalid` | 실행 기록이 심볼릭 링크(또는 `hejo_app`이 링크)·일반 파일 아님·JSON 아님·키 모양 오류·지나치게 큼 | `bash scripts/hermes/service.sh restart` → 다시 게시(그래도 같으면 `hejo_app` 폴더와 기록이 링크가 아닌 실제 폴더·파일인지 확인) |

남는 한계: 게시를 거치지 않고 직접 빌드한 앱은 이 확인을 지나지 않는다(앱의 "서버가 이 기능을 아직 지원하지 않아요" 안내가 마지막 안전망이다).

**릴리스는 하나만 남는다.** 새 zip을 지금 기록과 다른 이름으로 둔 뒤 `latest.json`을 원자적으로 바꾸고, 폴더 바로 안의 일반 파일 중 `HEJO-<버전>-<빌드 12자리>[-<sha256 앞 8자>].zip` 이름인 이전 zip만 지운다. 그 밖의 항목은 건드리지 않고 개수만 알린다.

거부하는 경우(앱은 자기보다 작은 빌드를 받지 않으므로, 잘못된 빌드가 한 번 게시되면 그 뒤 갱신이 영영 막힌다):

| 거부 | 이유 | 넘기기 |
| --- | --- | --- |
| 빌드가 12자리 실제 UTC 날짜·시각이 아님, 또는 개발용 `0` (종료 1) | 비교할 수 없는 번호·개발 빌드가 퍼지지 않게 | 없음 |
| 빌드가 지금 UTC 시각 + 10분보다 큼 (종료 1) | 시계 어긋남·오타로 미래 빌드가 게시되면 다시는 갱신되지 않는다 | 없음 |
| 이미 더 큰 빌드가 게시됨 (종료 3) | 되돌리기는 의도할 때만 | `--force` |
| 같은 빌드가 다른 바이트로 이미 게시됨 (종료 4. 같은 바이트면 바꾸지 않고 0, 서버에 둔 파일이 깨졌으면 새로 올리고 0) | 그 빌드를 받는 앱이 해시 불일치를 겪는다. 새 커밋으로 빌드한다 | `--force`(새 zip은 `-<sha8>`를 붙인 다른 이름) |
| 고정 인증서 서명이 없음(ad-hoc·서명 없음·깨짐) (종료 1) | 고정 서명으로 설치된 앱은 그 빌드를 받지 않는다 | `--allow-adhoc` |
| 서버 플러그인이 이 앱과 같은 커밋이 아님: 설치 기록이 다름 (종료 6) | 앱과 맞지 않는 서버 코드로 새 앱이 퍼지면 새 기능이 서버에서 404·405가 된다. 위 '게시 전 같은 커밋 확인' | 없음(`install.sh <앱 커밋>` → 서비스 재시작 → 다시 게시) |
| 설치는 같은 커밋이지만 지금 도는 플러그인이 그 커밋이 아님·확인 불가: 실행 기록 `running-*` (종료 6) | 설치만 하고 서비스를 다시 시작하지 않으면 서버는 옛 코드로 돈다. 위 '게시 전 같은 커밋 확인' | 없음(`bash scripts/hermes/service.sh restart` → 다시 게시) |
| 다른 게시가 진행 중 (종료 5) | 게시는 폴더의 `.publish.lock`을 잠그고 한 번에 하나만 돈다(기본 60초, `HEJO_PUBLISH_LOCK_WAIT`초까지 기다림) | 끝난 뒤 다시 |
| 홈·`hejo_app`·`app-releases`가 심볼릭 링크이거나 내 소유 폴더가 아님 (종료 1. `hejo_app`이 링크면 실행 기록 확인에서 먼저 종료 6 `running-invalid`) | 링크 너머의 다른 폴더를 바꾸거나 지우지 않게 | 없음 |

## 3. 첫 실행: 우클릭 → 열기

앱은 ad-hoc 서명이거나 자체 서명 인증서로 서명되어(위 서명 절) Apple의 공증을 받지 않았다. 그래서 더블클릭하면 Gatekeeper 경고가 뜰 수 있다. **첫 한 번만** `HEJO.app`을 우클릭 → **열기** → 경고창에서 **열기**를 누른다. 막히면 시스템 설정 → 개인정보 보호 및 보안에서 "그래도 열기"를 누른다. 이후에는 그냥 열린다.

(선택) Apple 개발자 계정이 있으면 공증을 받아 경고를 없앨 수 있다. 이 저장소는 공증을 하지 않는다.

## 4. 연결

앱을 열면 Dock 아이콘 없이 메뉴 막대에 비행기 아이콘이 생기고 펫이 나타난다. 메뉴 막대 아이콘으로 터미널 창을 연다. 창의 연결 화면에서:

1. **서버 주소**에 `https://<서버 Mac의 tailnet 주소>:9119` 형식으로 입력하고 **연결**을 누른다. 루프백(`127.0.0.1`, `localhost`) 외 주소는 **https만** 받는다.
2. 로그인 화면이 나오면 **Hermes 아이디·비밀번호**를 입력한다.

서버 주소는 앱 설정에 저장되고, 아이디·비밀번호 같은 인증 정보는 macOS 키체인에만 저장된다.

## 5. 키체인 접근 허용

로그인 뒤 키체인 접근 확인창이 뜨면 허용한다(항상 허용을 고르면 다시 묻지 않는다). 거부하면 다음 실행에서 다시 로그인해야 한다.

## 6. 문제 해결

| 증상 | 확인 |
| --- | --- |
| "연결 안 됨" 카드가 뜬다 | 맥북의 Tailscale이 켜져 있고 서버 Mac과 같은 tailnet인지, 주소의 호스트·포트(`9119`)가 맞는지 확인. 서버 Mac이 잠자기 중이면 깨운다. 고친 뒤 **다시 연결**. |
| "저장된 인증 정보를 Hermes가 거부했어요" | 아이디·비밀번호를 다시 입력한다. 서버 쪽 비밀번호를 바꿨다면 새 값으로 로그인한다. |
| "주소를 바꾸지 못했어요" 등 주소 오류 | `https://` 로 시작하는지, `<서버 이름>` 같은 자리표시를 그대로 두지 않았는지 확인. 루프백 외 주소에 `http://`는 받지 않는다. |
| 앱이 열리지 않는다 | 3절의 우클릭 → 열기를 다시 시도한다. |

서버 쪽 상태는 서버 Mac에서 `bash scripts/hermes/gate.sh probe`로 확인한다.

## 7. 개발실 배포 묶음(이미지 승인·설치·갱신·되돌리기·제거)

개발실(Studio)은 앱 안의 `Contents/Resources/StudioImage.sha256`(승인된 이미지 manifest의 sha256)과 설치된 이미지 캐시
`~/Library/Application Support/Studio/Images`(`Image`, `root.img`, `manifest.json`)가 맞을 때만 동작한다. 이 값은 **릴리스 승인
주체의 외부 서명**을 통과한 경우에만 앱에 들어가고, 빌드가 스스로 계산한 해시로는 절대 들어가지 않는다. 아래 1~6을 생략하면
일반 앱(개발실 차단 표시)이다. 일반 앱의 차단 표시는 개발실 정상 동작으로 치지 않는다.

### 7.1 형식과 신뢰 기준

- 이미지 세트 폴더: 정확히 `Image`·`root.img`·`manifest.json` 세 일반 파일. manifest는 `purpose: "development-v2"`와
  `kernel`·`root`·`executor`·`observer` 네 구성요소(각 `source`·`version`·`sha256`)만 받는다. 구형(`paseo`·`provider`)·혼합·추가 키·
  `tool-v1`은 거절한다. `kernel`·`root`는 파일 해시를, `executor`·`observer`(루트 안에 있음)는 승인 진술의 해시와 대조한다.
- 서명 방식: OpenSSH 서명(SSHSIG, Ed25519, `ssh-keygen -Y`). macOS 기본 `/usr/bin/ssh-keygen`으로 오프라인 검사되고, 이름공간
  `hejo-studio-image`(승인)·`hejo-studio-revocation`(철회 목록)이 서명에 묶인다. 하드웨어 보안 키(`sk-ssh-ed25519`)도 받는다.
- 신뢰 파일(`image-trust.example.json` 형식): 승인 주체의 `key_id`, 공개 키 한 줄, 그 지문(`ssh-keygen -lf <공개 키>`의
  `SHA256:…`). 검사기는 지문을 공개 키에서 다시 계산해 대조하고, 그 키 하나로 만든 allowed_signers로만 서명을 검사한다. 신뢰 파일은
  **이미지 세트·승인 파일과 따로** 릴리스 담당이 보관한다(이미지 세트 안에 있으면 `trust-inside-image-set`). 저장소의 예시에는 실제
  키가 없어 그대로 쓰면 `trust-invalid`다. 실제 신뢰 파일·키는 저장소에 넣지 않는다.
- 승인 파일: `{"format": "hejo-image-approval-v1", "statement": "<진술 JSON 문자열>", "signature": "<SSH SIGNATURE>"}`. 진술은 앱
  버전·빌드(12자리), manifest sha256, `purpose`, 네 구성요소 해시, 승인 키 id, 승인 id, 발급 시각, 필요한 최소 철회 목록 serial을 묶는다.
- 철회 목록: 같은 신뢰 키로 서명한 누적 목록(serial이 클수록 최신, 이전 항목 모두 포함). 승인 id나 manifest sha256 단위로 철회한다.

사유 코드(값·경로는 출력하지 않는다): `approval-missing`, `signature-missing`, `signature-invalid`, `signer-unpinned`,
`trust-missing`, `trust-invalid`, `trust-inside-image-set`, `approval-format`, `purpose-mismatch`, `version-mismatch`,
`build-mismatch`, `build-not-release`, `manifest-format`, `manifest-hash-mismatch`, `component-mismatch`, `image-set-invalid`,
`revoked`, `revocations-stale`, `revocations-invalid`.

### 7.2 릴리스 승인 주체가 하는 일(사람만, 에이전트는 키를 받거나 승인을 대행하지 않는다)

1. 이미지 제작 기록과 독립 검토 증거를 보고, 검토된 manifest 원본과 이번 앱 버전·빌드 번호를 확인한다.
2. 진술을 만든다(서명 아님): `python3 -I scripts/package/image_approval.py statement --manifest <manifest.json> --version <버전> --build <빌드> --key-id <신뢰 파일의 key_id> > statement.json`
3. 자기 키로 서명한다: `ssh-keygen -Y sign -f <자기 개인 키> -n hejo-studio-image statement.json` → `statement.json.sig`
4. 묶는다: `python3 -I scripts/package/image_approval.py assemble --statement statement.json --signature statement.json.sig > approval.json`
5. 철회가 필요하면 `revocation-statement --serial <N> --approval-id <id>…`로 진술을 만들고 `-n hejo-studio-revocation`으로 서명한 뒤
   `assemble-revocations`로 묶는다. serial은 계속 늘린다.

승인 키(개인 키)는 승인 주체만 보관한다. 배포 코드·빌드 Mac의 저장소·에이전트에 주지 않는다.

### 7.3 빌드(승인 검사 → 앱 서명)

```bash
bash scripts/package/build-app.sh --studio-images <이미지 세트> --studio-approval approval.json --studio-trust <신뢰 파일> [--studio-revocations <철회 목록>]
# 또는 STUDIO_IMAGE_DIR / STUDIO_IMAGE_APPROVAL / STUDIO_IMAGE_TRUST / STUDIO_IMAGE_REVOCATIONS 환경 변수 + make-zip.sh
```

- 셋 중 하나라도 주면 개발실 릴리스다. 승인이 없거나 틀리면 빌드는 **실패**한다(종료 1, 일반 앱으로 대체하지 않음). 빌드 번호는
  실제 릴리스 번호(12자리)여야 한다(개발용 0은 `build-not-release`). 검사는 swift 빌드 전과 서명 직전에 두 번 하고 두 값이 같을 때만
  `StudioImage.sha256`을 넣은 뒤 서명한다. 이 파일을 쓰는 곳은 build-app.sh의 그 한 줄뿐이다.
- 아무것도 주지 않으면 지금과 같은 일반 앱이다(`StudioImage.sha256` 없음). `make-zip.sh`는 개발실 릴리스 요청 시 기존 HEJO.app을
  재사용하지 않고 항상 새로 빌드한다.
- 확인만: `python3 -I scripts/package/image_approval.py verify --images … --approval … --trust … --version … --build …`
  (성공 시 승인된 manifest sha256 한 줄, 실패 시 `rejected: <코드>`).

### 7.4 배포 묶음

```bash
bash scripts/package/make-bundle.sh --app-zip dist/HEJO-<버전>-<빌드>.zip --images <이미지 세트> --approval approval.json --trust <신뢰 파일> --out <출력>
```

결과는 `<출력>/HEJO-Studio-<버전>-<빌드>/`(앱 zip, `images/`, `approval.json`, `bundle-manifest.json`)와 그 옆의
`.bundle-manifest.sha256`. 승인·앱 안의 `StudioImage.sha256`·앱 서명(고정 인증서, 시험용만 `--allow-adhoc`)을 모두 대조한 뒤에만
만든다. bundle-manifest에는 시각이 없어 같은 입력이면 같은 해시다(재현 빌드 두 번의 해시를 기록에 남긴다).

### 7.5 설치·갱신·검사·되돌리기·복구·제거

모든 명령은 명시한 대상에만 동작하고 기본 대상이 없다. 실제 Mac에서 P는 `~/Library/Application Support`, A는 앱을 둘 폴더다.
작업 중 표식(`--job-marker`)은 개발실 작업이 도는 동안 있는 파일 경로다.

```bash
bash scripts/package/install-bundle.sh install  --bundle <묶음> --prefix <P> --app-dir <A> --trust <신뢰 파일> --job-marker <표식> [--revocations <목록>]
bash scripts/package/install-bundle.sh verify   --prefix <P> --app-dir <A> --trust <신뢰 파일>      # ok: <sha> 또는 blocked: <코드>
bash scripts/package/install-bundle.sh rollback --prefix <P> --app-dir <A> --trust <신뢰 파일> --job-marker <표식>
bash scripts/package/install-bundle.sh recover  --prefix <P>                                         # 중단된 설치 마무리
bash scripts/package/install-bundle.sh uninstall --prefix <P> --job-marker <표식>
```

- 설치·갱신: 작업 중이면 거절(종료 3). 묶음의 모든 해시, 승인, 앱 서명(codesign 엄격 검사, 고정 인증서, 이미 설치된 앱이 고정
  인증서면 같은 인증서)을 검사한 뒤 같은 볼륨의 임시 칸에 펼쳐 읽기 전용(0444)으로 만들고 다시 해시를 본다. 이미지와 앱을 각각
  원자 교체(macOS `renamex_np` 맞바꾸기)하고 교체 뒤 전체 해시·읽기 전용·링크를 다시 검사한다. 링크·이 설치기가 만들지 않은
  `Studio/Images`는 덮지 않는다(`path-symlink`, `unmanaged-images`).
- 중단·실패: 커밋 전이면 직전 승인 쌍(앱+이미지)을 바이트 그대로 되돌린다. 프로세스가 죽었으면 다음 명령(또는 `recover`)이 기록과
  실제 내용(digest)을 대조해 되돌린다. 커밋 뒤면 새 쌍이 활성이고 직전 쌍은 이전 칸(`.hejo-install/previous-Images`,
  `A/.hejo-previous-HEJO.app`)에 남는다.
- 되돌리기: 이전 칸의 쌍을 다시 검사(승인·철회·해시·서명)해 맞바꾼다. 철회된 승인은 설치와 되돌리기 모두 거절한다(`revoked`).
  받은 철회 목록 중 serial이 가장 큰 것을 설치 기록에 남겨, 다음에 목록 없이 실행해도 철회가 유지된다.
- 제거: 이 설치기가 넣은 이미지 캐시(`Studio/Images`, 이전·임시 칸, 승인 사본, 상태)만 지운다. 앱과 철회 기록은 남긴다(앱은
  사용자가 직접 지운다).

### 7.6 시험과 남은 일

자동 시험(합성 소형 이미지, 임시 폴더의 일회용 키, ad-hoc 서명, 임시 대상만 씀):

```bash
cd plugin && HOME=$(mktemp -d) HERMES_HOME=$(mktemp -d) .venv/bin/python -m pytest -q -p no:cacheprovider ../scripts/package
```

AT05-PKG의 F(승인 누락·다른 버전·변조·구형/혼합 manifest·고정되지 않은 키·자체 해시 거절, 설치 후 훼손 차단)와 B(작업 중 교체 거절,
모든 단계의 중단에서 이전 쌍 보존, 철회 재사용 거절, 재현 묶음 해시)를 덮는다. **AT05-PKG N은 자동화하지 않는다**: 릴리스 승인
주체의 실제 승인 서명과 고정 인증서로 서명한 실물 묶음을 깨끗한 시험용 Mac에 표준 설치해야 하며, 그 결과가 없으면 AC05는 미충족이다.
