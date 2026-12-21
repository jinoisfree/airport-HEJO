# 버전 관리 설계 v2

공용 칸의 VERSION은 릴리스 담당자가 갱신하는 소스 기준으로 다음 준비까지 유지한다. 도입 시 원격 태그 v0.8.0(d6e97b7c)의 0.8.0을 기점으로 둔다. 현재 HEAD가 해당 배포본이라는 뜻은 아니다. CHANGELOG.md의 ## [Unreleased]와 ## [X.Y.Z]에 변경 내역을 둔다. 41a730d의 0.8.3 표기는 커밋 기록이다. 서버의 개인 칸은 기존 게시 스크립트가 소유하며 외부 기록을 저장소에 복제하지 않는다.

build-app.sh:22의 0.1.0 기본값을 소스 VERSION 한 줄로 교체한다. HEJO_VERSION은 일치 확인에만 쓴다. make-zip.sh:29의 재사용 시 Info.plist와 소스 버전·커밋을 확인한다. scripts/package/와 같은 위치의 release_rules.py 빌드 규칙과 기존 서명·승인·플러그인 일치·잠금·원자 게시 절차를 유지한다. docs/api-contract.md 6절의 AppRelease, latest.json, 버전 허용 패턴은 변경하지 않는다. 숫자 세 부분 규칙은 저장소 릴리스 정책에만 적용한다.

공통 검사기는 python3 -I scripts/package/release_check.py 명령으로 호출한다. check --source DIR [--app APP | --zip ZIP]는 성공 시 버전 한 줄을 반환한다. github --source DIR --zip ZIP은 로컬 검사 후 origin에 대응하는 공개 태그·정식 릴리스와 자산을 읽기 전용 대조한다. verify --source DIR --zip ZIP --server JSON은 github 검사와 AppRelease 대조를 수행한다. status --source DIR [--server JSON]은 출처별 관측만 출력한다. 불충분한 검증은 비영 종료한다. 짧은 커밋은 해당 저장소에서 유일하게 해석한다.

bash scripts/release.sh는 저장소 루트 기준 status, prepare X.Y.Z, check, package, verify --zip ZIP --server JSON을 제공한다. 준비는 로컬 문서 갱신까지만 하며 실패 시 원복한다. 패키지는 깨끗한 릴리스 커밋에서 새로 만든다. 승인된 원격 반영과 태그·Release 게시 후 기존 publish-app.sh가 직접 ZIP 포함 실제 게시 대상 바이트를 쓰기 전 github 검사한다. 자체 시험은 격리된 대역을 쓰고 운영 검사 생략 스위치를 만들지 않는다. 사후 불일치는 실패로 보고하며 재게시·삭제하지 않는다. 외부 게시 권한을 자동화하지 않는다.

## 구현 전 고정하는 인터페이스

통합 담당이 VERSION, CHANGELOG.md, release_check.py와 시험 전용 scripts/package/fake_github.py를 먼저 작성한다. 검사기는 check를 release_local, status·github·verify·floor를 release_remote의 main(argv)에 하위 명령 포함 전달한다. 모듈 미완성 시 비영 종료하며 성공 대역을 넣지 않는다. 공통 파일 준비 뒤 여섯 갈래는 상호 선행 없이 구현하고 전체 연결 시험은 통합 시 수행한다.

LOCAL의 check --source DIR --zip ZIP --json은 성공 시 stdout에 JSON 객체 한 줄만 낸다. version과 build는 ZIP 내부 HEJO.app/Contents/Info.plist의 CFBundleShortVersionString과 CFBundleVersion 문자열, commit은 HejoBuildCommit을 소스 Git에서 유일하게 해석한 HEAD 전체 해시, size는 ZIP 바이트 수 정수, sha256은 ZIP 전체의 소문자 64자리 해시다. 중복 plist·모호한 커밋은 거부한다. REMOTE는 이 명령을 호출하며 github 성공 시 같은 JSON을 반환한다. 서버의 짧은 commit도 같은 방법으로 비교한다. 오류는 stderr에 민감값 없이 출력한다.

REMOTE는 소스 origin의 github.com HTTPS 또는 SSH 주소에서 소유자와 저장소를 얻는다. 잘못된 호스트·자격 정보 포함 URL은 거부한다. 원격은 gh api --hostname github.com --method GET repos/OWNER/REPO/경로 명령만 쓴다. 운영은 기존 gh 인증을 사용하고 로그인이나 자격 정보 출력·저장을 하지 않는다. 시간 초과·인증 오류·잘못된 JSON은 실패다. status만 항목별 미확인 표시를 허용한다.

|경로|사용하는 응답 필드|
|---|---|
|commits/main|sha|
|git/matching-refs/tags/v|배열의 ref와 object.type, object.sha. 정확한 refs/tags/vX.Y.Z 선택|
|git/tags/SHA|object.type, object.sha를 commit까지 추적한다. 순환·비커밋 거부|
|releases/latest, releases/tags/vX.Y.Z|status는 latest, 게시는 정확한 태그 조회. tag_name, draft=false, prerelease=false, assets 배열 사용|

assets 중 HEJO-버전-빌드.zip 이름이 유일하고 state=uploaded, size와 digest(sha256: 뒤 64자리)가 로컬과 일치해야 한다. digest 누락도 거부한다. 입력 파일의 로컬 이름은 달라도 된다. publish-app.sh:1055의 자동 생성과 --out을 제거하고 package에서 한 번 만든 ZIP을 공개와 서버 게시에 함께 쓴다. 기존 서명과 설치·실행 커밋 검사 후 게시 폴더 생성·잠금 전에 github 검사를 수행한다. 검사한 사본만 게시하도록 권한 제한 임시 폴더에 먼저 복사해 서명부터 동일 사본을 사용하고 종료 시 정리한다. 기존 --force와 --allow-adhoc도 대조를 건너뛰지 않는다.

FLOW는 prepare 전에 두 파일이 추적되고 인덱스·작업 트리 모두 HEAD와 같은지 검사한다. REMOTE의 floor --source DIR은 원격 태그 목록과 main SHA를 위 GET으로 확인한다. main이 로컬 HEAD에 포함되고 이력이 완전해야 한다. 얕은 사본·조회 실패는 중단한다. VERSION, CHANGELOG의 숫자 제목, 로컬 및 원격 vX.Y.Z 태그, git log --all HEAD --format=%s의 release: HEJO X.Y.Z 제목에서 숫자 튜플 최댓값을 stdout 한 줄로 반환한다. FLOW는 이를 초과하는 번호만 준비한다. 제목을 배포 증거로 쓰지 않는다.

## 시험 대역

통합 담당의 fake_github.py는 시험에서만 임시 bin/gh로 복사해 실행 권한을 준다. 시험 프로세스 PATH 맨 앞에 이 폴더를 두고 HOME·HERMES_HOME·GH_CONFIG_DIR을 임시로 설정하며 GH_TOKEN·GITHUB_TOKEN을 제거한다. 임시 저장소 origin은 github.com의 시험용 소유자 example과 저장소 fixture를 조합한 HTTPS 주소로 구성하되 실제 외부 호출을 하지 않는다. gh 대역은 위 인자만 허용하고 GH_FIXTURE_DIR 아래 responses.json의 전체 API 경로 키에 해당하는 JSON 값을 반환한다. 미등록 요청은 실패한다. 이 환경 변수는 대역만 읽는다. 시험 준비 명령 python3 -I scripts/package/fake_github.py seed DIR REPO ZIP은 임시 저장소 HEAD와 시험 ZIP으로 정상 응답을 생성한다. 오류 시험은 해당 필드를 독립적으로 변조한다. 기존 자체 시험과 플러그인 시험은 임시 저장소에 일치하는 VERSION·CHANGELOG와 HEAD를 준비하고 호출별로 대역을 갱신한다. 실서비스로 넘어가는 대체 경로나 운영 생략 옵션은 없다.

대안인 태그 단독 기준은 오프라인 사본에서 동작하지 않고 미출시 작업을 구별하기 어려워 제외했다. 기존 도구 연결만 다뤄 외부 제품 탐색은 생략했다. 복구 시 신규 게시를 멈추고 변경 커밋의 코드만 검토 후 되돌린다. 원격 태그나 서버 파일을 자동 수정하지 않는다.
