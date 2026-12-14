# HEJO. 구조 (ARCHITECTURE)

이 문서는 전역 구조와 **공용/개인 칸 경계**의 원본이다. 통신 계약(HTTP·이벤트·페이지)은 [api-contract.md](api-contract.md)가 원본이다.

## 1. 완성 상태

사용자가 자기 컴퓨터의 Hermes에 연결된 메뉴 막대 상주 앱을 열면, 프로젝트(직원 1~다수) → 주제 → 채팅이 터미널 화면 하나에 보이고, 직원에게 지시한 일의 진행·허락 대기·질문·완료를 화면과 펫이 알려 주며, 그 모든 개인 데이터(인증 정보·대화·세션·설정)가 공개 저장소에는 한 줄도 들어가지 않은 상태다.

## 2. 공항 비유 ↔ 실제 위치

| 비유 | 실제 | 데이터가 사는 곳 / 화면 위치 |
| --- | --- | --- |
| 공항 | 사용자 컴퓨터에서 도는 Hermes 호스트(웹앱, 기본 `127.0.0.1:9119`) | Hermes 프로세스와 `$HERMES_HOME` |
| 게이트 | 프로젝트(직원 1~다수, 담당 0~1) | 플러그인 DB `projects`·`project_members` / 화면 왼쪽 GATES |
| 출발편 | 주제(프로젝트 안의 대화 하나, 편명 `HJ108`) | 플러그인 DB `topics` / 가운데 출발 안내판 |
| 탑승권 | 주제 채팅의 머리(전체 편명 `flight_code`, 제목) | 화면 오른쪽 채팅 위 |
| 이륙 | 주제의 일이 끝나 DEPARTED로 바뀜 | 이벤트 `topic.updated`(`takeoff: true`) / 화면 아래 활주로 |
| 입국 도장(CLEARED) | 사용자가 허락한 일(`allow_once`·`allow_always_topic`) | 메시지의 `cleared` / 말풍선 위 원형 도장 |
| 직원 | Hermes 프로필 | `$HERMES_HOME/profiles/<name>/`(Hermes 소유) |
| 직원 고용 | Hermes 프로필 생성 + 기본 도구·스킬 지급 + 프로젝트 배치 | 플러그인 `hire` → Hermes 표준 API |
| 관제 방송 | 허락 요청·직원 질문·고객 카드 승인 대기(내 답 필요) | 플러그인 DB `pending`(허락·질문), 고객 카드 대기는 마지막 메시지에서 판정(계약 8절) / 위쪽 막대 '내 답 필요 N', 펫 말풍선(허락·질문)과 숫자 배지 |

## 3. 책임 흐름

```
펫(HejoApp/Pet) ──클릭·세 손가락 탭──▶ 터미널 창(HejoApp/Terminal, NSPanel)
        └──────── 상태·말풍선 ◀──────┐
HejoApp(SwiftUI·AppKit, 화면 로직) ─▶ HejoCore(모델·감지·인증·HTTP·SSE·페이지 로더)
        │  Hermes 웹앱 인증 공유
        ▼
Hermes 웹앱 ─ 표준 API(/api/status, /api/profiles …)
        └─ /api/plugins/hejo_app/… ─▶ hejo_app(Python)
              store: $HERMES_HOME/hejo_app/hejo.db (SQLite, 스키마 버전 테이블)
              routing · sessions((주제,직원)당 1) · approvals/questions · settings(모델·추론·허용)
              pages(커서) · events(SSE since 커서) · hire(역할 템플릿)
```

- 대화 원본: 주제의 메시지 목록은 플러그인 DB, 직원의 추론 맥락은 그 직원의 Hermes 세션이다. 저장 관계(`topic_sessions`·`messages`·`deliveries`)는 계약 10절.
- 화면 캐시: HejoCore 페이지 로더가 메모리에만 들고 디스크에 쓰지 않는다.
- 인증 정보: 키체인에만 저장한다. UserDefaults·파일·로그에 쓰지 않는다. 펫 설정은 UserDefaults에 둘 수 있지만 인증 정보는 금지다.
- 펫과 터미널 연결: 앱 진입점(공유 파일)이 펫 컨트롤러와 터미널 창 컨트롤러를 만들어 서로 연결한다. 펫은 터미널 창의 공개 메서드(보이기·숨기기·화면 캡처·프레임)만 쓴다.
- 플러그인은 Hermes 모듈을 얇은 어댑터에서만 지연 import하고, 나머지는 `HermesRunner` 인터페이스 뒤에서 가짜 Hermes로 시험한다(계약 2절).
- **Hermes 경계 원칙:** 플러그인은 Hermes를 문서화된 공개 표면 두 종류로만 만난다. (1) 공개 플러그인 API(`hermes_cli/data/plugin_api.json`의 import 이름), (2) 문서화된 CLI·프로토콜(`hermes gateway attach --json`, `/api/ws`의 `hermes-gateway-v1`). 기대는 표면 목록의 원본은 `plugin/hejo_app/hermes_surface.json` 하나이고 경계 시험·실행 중 호환 확인(`/health`의 `hermes`)·업데이트 전 검사기(`scripts/hermes/check-compat.sh`)가 그 파일을 읽는다(계약 1.7절).

## 4. 칸 표

공용 칸은 저장소에 들어가고, 개인 칸은 저장소에 들어가지 않는다.

| 칸 | 원본 위치 | 둘 것 | 두지 않을 것 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- | --- |
| 앱 코드 (공용) | `apps/macos/HejoCore/`, `apps/macos/HejoApp/Sources/HejoApp/{Terminal,App,Pet,Settings,Studio}/` | Swift 소스, 패키지 정의, 시험, 가짜 값 픽스처 | 실제 주소·계정·토큰, 개인 경로, 실제 키체인 항목 이름(개인 식별자 포함) | 개발자(커밋) | 저장소와 같음 |
| 플러그인 코드 (공용) | `plugin/` | Python 소스, `plugin.yaml`·`dashboard/manifest.json`, 역할 템플릿(`templates.yaml`), 시험, `uv.lock` | `$HERMES_HOME` 실제 값, 사용자 프로필 이름·세션 내용, 실제 DB | 개발자(커밋) | 저장소와 같음 |
| 문서·시안 (공용) | `docs/`, `design-drafts/`, `README.md`, `AGENTS.md` | 구조·계약 문서, 가상 값 예시(`docs/api-examples/`), 확정 시안 | 실제 홈 경로·계정·이메일, 사설/CGNAT IP, 토큰 형태 문자열 | 개발자(커밋) | 저장소와 같음 |
| 펫 그림 (공용, 기존 LICENSE 동봉) | `apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/` | spritesheet·approval-phone·doze·wave 그림과 그 `LICENSE`(내용 변경 없음) | 그림 밖의 개인 자료 | 개발자(커밋, E 갈래가 1회 복사) | 저장소와 같음. 라이선스는 이 폴더의 `LICENSE`를 따름 |
| 도구와 픽스처 (공용) | `scripts/` (`check-private.sh`, `check-examples.py`, `private-allow.txt`, `fixtures/private-samples.txt`) | 검사 스크립트, 검사기 시험용 가짜 개인정보 줄 | 실제 개인정보, 허용 목록의 펫 `LICENSE` 외 경로 | 개발자(커밋) | 저장소와 같음 |
| 개발실 카탈로그·부여 (개인) | 플러그인 DB의 studio_packages·studio_history | 불변 버전과 해시, 프로필별 리비전·허용 범위 | 키·쿠키·입력 원문 | 플러그인 | 해제·철회 시 권한 종료, 이전 버전은 복구 참고용 |
| 개발실 게시 검증 기록 (서버 개인) | 사용자별 관리 경로의 Packages | 비공개 원본 저장소 이름·승인된 버전·커밋·콘텐츠 해시·검사 결과 | 소스·계정명·비밀 | 독립 게시 검증 담당만 공급, 플러그인은 읽기 전용 | 제거·변조 시 신규 부여와 호출 차단 |
| 개발실 설치 사본 (서버 개인) | 같은 관리 경로의 session/Artifacts | 콘텐츠 해시별 검증 파일 묶음 | 사용자의 실제 데이터·인증 정보 | 게시 검증 담당이 원자적으로 제공, 플러그인은 읽기 전용 | 복구용 버전을 포함해 참조 중 보존, 참조 해제 후 명시적 정리 |
| 개발실 계정 (개인) | macOS 키체인 | 서버·프로필·서비스별 로컬 키 | 채팅, 서비스 응답 | 앱 보안 입력창 | 사용자가 삭제할 때까지. 저장과 권한 부여는 별개 |
| 직원 사진 (서버 개인) | 플러그인 DB의 agent_photos | 프로필과 기기별 접근값 해시로 구분한 암호문 | 원본, 경로, 열쇠, 접근값 원문 | 플러그인 | 같은 기기에서 교체·삭제할 때까지. 열쇠를 잃으면 예전 암호문은 남고 재등록한다. |
| 직원 사진 열쇠 (기기 개인) | 동기화하지 않는 이 기기의 macOS 키체인 | 서버·프로필별 임의 열쇠 | 사진, 원본 경로 | 사진 편집기 | 기기 키체인에서 제거할 때까지. 앱은 사진을 메모리에서만 처리하고 다른 기기로 보내지 않는다. |
| 개발실 프로세스 신뢰 기준 (서버 개인) | 시스템 관리 영역의 사용자별 trust.v1 | 서버 식별 해시, 앱·플러그인의 감사 토큰과 실행 코드 해시, 서명 인증서 지문, 만료 시각 | 인증 비밀, 동의 원문, 프로필 설정 | 외부 실행 관리자만 발급·교체·삭제, 앱과 플러그인은 읽기 전용 | 만료까지 최대 300초만 허용, 재시작 시 새 기준 필요 |
| 개발실 동의 (서버 개인) | 앱 메모리와 사용자 전용 session/IPC/consent.sock | 변경 지문, 요청별 일회성 소비 결과 | 키, 쿠키, 채팅, 권한 발급 API | 사용자 확인 창에서 생성, 고정된 플러그인 프로세스에서만 소비 | 최대 30초 이내 한 번, 요청 종료 시 소켓과 대기 상태 정리 |
| 개발실 실행 (개인) | 서버 Application Support 아래 Studio/Images와 일회용 VM | 검증된 읽기 전용 이미지, 실행 중에만 게스트 작업 파일 | 실제 홈·운영 DB·제공자 자격 | 서명 헬퍼와 게스트 제어 서비스 | 이미지 교체 전까지, 게스트 작업은 종료·취소 시 폐기 |
| 도구 실행 (개인) | 서버 관리 영역의 ToolImages와 도구 전용 일회용 VM | 서명 번들에 고정한 도구 이미지 목록과 검증된 설치 사본 | 개발 데몬·모델 중계·계정 자격·호스트 공유 폴더 | 관리자가 이미지 공급, 헬퍼가 읽고 게스트 관측기가 종료 확인 | 이미지 교체 전까지, 요청·결과는 작업 중 메모리에서만 처리 |
| 개발실 게시 후보 (개인) | 서버 Application Support 아래 HEJO/Studio/Repositories | 도구와 스킬별 검증 대상 복제본 | 개발 채팅·고객 정보·인증 정보 | 저장소 관리 담당, 앱은 읽기 전용 | 연결 해제 때 제거 |
| 앱 인증 정보 (개인, 키체인) | macOS 키체인(서비스 이름은 개인 식별자 없는 상수) | Hermes 로그인 세션·토큰 | UserDefaults·파일·로그·크래시 리포트·환경 변수 | 앱(HejoCore `CredentialStore`) | 사용자가 연결을 끊거나 키체인에서 지울 때까지 |
| 앱 화면 페이지 캐시 (개인, 메모리만) | 앱 프로세스 메모리(HejoCore `PageLoader`) | 프로젝트·주제·메시지 페이지, 커서 | 디스크(파일·UserDefaults·SQLite), 로그의 본문 | 앱(HejoCore) | 앱 실행 동안. 보관 상한을 넘으면 화면에서 먼 페이지부터 버림 |
| 펫 설정 (개인, UserDefaults) | 앱 UserDefaults 도메인 | 세 손가락 탭 켬/끔, 펫 위치·크기, 말풍선 표시 같은 화면 설정 | 인증 정보, Hermes 주소 속 계정, 메시지 본문 | 앱(HejoApp/Pet) | 사용자가 앱 설정을 지울 때까지 |
| 플러그인 DB (개인, 플러그인 소유) | `$HERMES_HOME/hejo_app/hejo.db` (SQLite, 시작 프로필 기준 고정) | 프로젝트·멤버·담당·주제·편명·메시지·전달·대기·허용 기록·직원별 설정·이벤트 로그·스키마 버전 | Hermes 세션 본문의 사본(대화 원본이 아님), 인증 정보, 저장소로의 복사 | 플러그인 `hejo_app`만 | 사용자가 지울 때까지. 플러그인 갱신·제거로 지워지지 않음 |
| Hermes 세션·프로필 (개인, Hermes 소유) | `$HERMES_HOME/profiles/<name>/`, `$HERMES_HOME`의 `state.db` 등 | 직원의 추론 맥락(세션), 프로필 설정·SOUL·기술 | HEJO가 직접 쓰는 파일(표준 API·`HermesRunner`로만 접근) | Hermes | 사용자가 Hermes에서 지울 때까지 |
| 앱 릴리스 폴더 (개인, 서버, 게시 스크립트 소유) | `$HERMES_HOME/hejo_app/app-releases/` (폴더 700, 파일 600) | 게시된 앱 압축 파일 하나와 `latest.json`(버전·빌드·커밋·크기·sha256·파일 이름) | 인증 정보, 이전 릴리스(게시할 때마다 지움), 저장소로의 복사 | `scripts/package/publish-app.sh`만(플러그인은 읽기만, 계약 6절·10절) | 다음 게시까지. 사용자가 지울 때까지 |
| 앱 갱신 내려받기 (개인, 앱, 임시) | 시스템 임시 폴더 아래 갱신마다 새로 만드는 전용 폴더 | 내려받은 압축 파일과 설치 준비 중의 파일(크기·sha256 확인 전후) | 페이지 캐시, 인증 정보, 로그의 경로 | 앱(갱신 기능) | 한 번의 갱신 동안. 설치가 끝나거나 실패하면 지움 |
| 앱 서명 인증서 (개인, 빌드 Mac 키체인) | 빌드 Mac의 키체인(`make-signing-identity.sh`가 만든 자체 서명 코드 서명 인증서와 개인 키) | 모든 빌드에 쓰는 인증서 하나. 백업은 키체인 접근에서 내보낸 `.p12` | 저장소(인증서·키·그 해시·키체인 경로), `latest.json`, 로그 | 소유자(한 번 만듦), `codesign`(서명할 때 읽기만) | 소유자가 지울 때까지. 잃으면 설치된 앱은 자동 업데이트를 받지 못해 한 번 손으로 다시 설치 |
| 로컬 개인 패턴 (개인, git 무시) | 작업 폴더 최상위 또는 주 저장소 최상위의 `.private-patterns` | 이 컴퓨터에서만 의미 있는 추가 검사 패턴 | 저장소로의 커밋(`.gitignore`에 있음) | 개발자(로컬) | 로컬 파일 |

경계 규칙: 개인 칸에 있는 값은 어떤 경로로도 공용 칸에 복사되지 않는다. 문서·예시·시험 픽스처는 가상 값(`$HERMES_HOME`, `127.0.0.1`, `example.com`, `user@example.com`, `tok_example_1`)만 쓴다.

## 5. 설치·갱신·제거 때 보존·삭제 주체

v1 범위에서는 실제 Hermes에 설치하지 않는다(설치 스크립트 없음). 아래 표는 나중에 설치할 때 누가 무엇을 보존·삭제하는지의 책임만 정한다.

| 대상 | 설치 | 갱신 | 제거 |
| --- | --- | --- | --- |
| 앱 | 사용자가 앱을 둔다. 첫 실행에서 Hermes 주소를 감지하고 로그인하면 앱이 키체인에 저장한다 | 앱 교체. 키체인·UserDefaults는 **보존**(앱이 건드리지 않음) | 앱 삭제는 키체인·UserDefaults를 지우지 않는다. 앱의 '연결 해제'가 키체인 항목을 지우고(앱), 남은 설정은 사용자가 삭제(사용자) |
| 플러그인 코드 | 사용자가 `$HERMES_HOME/plugins/hejo_app/`에 두고 `config.yaml`의 `plugins.enabled`에 `hejo_app`을 추가한다(사용자 플러그인은 활성화 없이는 마운트되지 않음) | 코드 폴더 교체(사용자). `$HERMES_HOME/hejo_app/`는 **보존**. 스키마 버전 테이블로 DB 이행(플러그인). **Hermes를 올릴 때**는 먼저 후보 Hermes로 `scripts/hermes/check-compat.sh --hermes-ref <태그>`를 통과시킨 뒤 백업 → 업데이트 → 설치 → 상태 확인(`/health`의 `hermes.status`) 순서로 한다(운영자, 절차 `scripts/hermes/README.md`) | `plugins.enabled`에서 제거하고 코드 폴더를 삭제(사용자). DB `$HERMES_HOME/hejo_app/`는 **남는다**(삭제는 사용자 결정, 플러그인은 지우지 않음) |
| 플러그인 DB | 첫 마운트 때 플러그인이 만든다 | **보존**. 이행 실패 시 원본 보존 후 오류(조용한 초기화 금지) | 사용자만 삭제 |
| 직원(Hermes 프로필) | '고용'이 만든다(플러그인→Hermes 표준 API) | Hermes 소유 | 플러그인·앱을 지워도 **남는다**. 삭제는 Hermes에서 사용자가 한다 |
| 펫 그림 | 저장소 파일(앱 번들에 포함) | 앱과 함께 교체 | 앱과 함께 삭제 |

## 6. 공용·개인 경계와 기계 검사

사람의 주의에만 맡기지 않고 `scripts/check-private.sh`가 검사한다. 걸린 곳은 `파일:줄: 종류`만 출력하고 걸린 값은 출력하지 않는다.

- **일반 검사** (`bash scripts/check-private.sh`): 추적 파일과 추적 전 파일(git 무시 파일 제외) 전체를 홈 경로, 사설·CGNAT IP, 토큰 형태, 실제 이메일 패턴으로 검사한다. 종료 0이어야 한다. 검사기 시험용 픽스처 `scripts/fixtures/private-samples.txt` 한 경로는 스크립트 안 상수로 제외한다(허용 목록과 무관).
- **`--self-test`**: 위 픽스처만 읽는다. 빈 줄과 `#` 줄을 뺀 모든 줄이 줄마다 적힌 기대 종류로 잡혀야 하고, 픽스처 안 `# clean` 구역의 정상 줄(`127.0.0.1`, `localhost`, `user@example.com`, 허용 noreply 주소)은 하나도 잡히면 안 된다. 임시 git 저장소에서 네 시나리오(픽스처를 지운 사본의 일반 검사 0, 픽스처 줄을 정상 파일에 복사하면 1, 허용 목록에 다른 경로를 넣으면 1, 지난 커밋에만 개인 줄이 있으면 `--history` 1)를 확인한다.
- **`--history`** (공개 푸시 전 필수): `git log --all -p`의 추가된 줄 전체를 같은 패턴(`.private-patterns` 포함, 픽스처 경로·허용 경로 제외 규칙 동일)으로 검사하고 `커밋 앞 12자리:파일: 종류`만 출력한다. 패턴 설명 문구(사설 대역을 말로 설명하는 글)는 주소로 보지 않는다.
- **무시 파일 `.private-patterns`**: 이 컴퓨터의 개인 이름·경로 같은 로컬 패턴을 한 줄에 하나씩 적는다. `.gitignore`에 들어 있어 저장소에 올라가지 않는다. 작업 폴더 최상위 → 주 저장소 최상위 순으로 찾고 없으면 경고 한 줄만 낸다. 이 파일의 내용은 어떤 출력·문서에도 옮기지 않는다.
- **허용 목록 `scripts/private-allow.txt`**: 파일 **경로 단위** 예외이고, 허용 대상은 펫 그림의 `apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/LICENSE` 한 경로뿐이다(기존 LICENSE를 그대로 옮기기 때문). 다른 경로가 적혀 있거나 와일드카드가 있으면 일반 검사가 실패한다.
- 계약 예시 정합은 `python3 -I scripts/check-examples.py`가 검사한다(형식은 [api-contract.md](api-contract.md) 머리).
