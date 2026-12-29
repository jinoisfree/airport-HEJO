# HEJO에서 Paseo 웹 화면 열기

묶음 개발실의 목록과 지시는 지금도 HEJO 서버가 로컬 데몬에 직접 연결해서 처리할 수 있다. 웹 화면을 켜지 않아도 된다. 이 조사에서는 설정 변경, 데몬 재시작, 브라우저 연결, 실제 지시 전송을 하지 않았다.

## 화면을 켜려면

Paseo Desktop 0.22.3 배포본의 `app.asar` 안 `@getpaseo/server/dist/server/server/`와 `app-dist`를 읽었다. 아래 파일 이름은 이 배포본 기준이다.

- `config.js`의 `resolveWebUiConfig`는 시작 옵션, `PASEO_WEB_UI_ENABLED`, `features.webUi.enabled`, 기본값 false 순서로 결정한다. `daemon-worker.js`의 `--no-web-ui`가 우선할 수 있다. 배포본의 화면 파일 위치는 기본적으로 `app-dist`다. 파일이 없거나 꺼져 있으면 화면 요청은 404다.
- **데몬을 다시 시작해야 한다.** `bootstrap.js`의 `mountWebUi`가 시작할 때 한 번 미들웨어를 만들고 `web-ui.js`가 그때의 enabled와 distDir을 보관한다. `daemon-config-store.js`의 즉시 적용 목록인 `RELOADABLE_PATHS`에 webUi는 없다. 운용 중인 작업을 확인하고 별도 승인을 받은 뒤에 변경과 재시작을 계획한다.
- `web-ui.js`가 일반 화면 경로에 index.html을 돌려준다. 웹 번들 `_expo/static/js/web/`의 내부 링크 생성기와 라우트는 `/h/<serverId>/agent/<agentId>`를 쓴다. HEJO가 정한 Paseo 전용 출처에 이 상대 경로를 붙인다. 주소에 인증 값, 세션 쿠키, 지시문을 넣지 않는다.

## 로그인과 저장

HEJO 목록과 지시는 [계약 6절](../../api-contract.md)의 관리자 로그인만 받는다. 운영자가 로그인 후 `GET /api/auth/me`에서 확인한 제공자와 사용자 ID를 HEJO 서버 환경에 지정한다. [Hermes 로그인 미들웨어](https://github.com/NousResearch/hermes-agent/blob/main/hermes_cli/dashboard_auth/middleware.py)가 요청에 붙인 세션의 [provider와 user_id](https://github.com/NousResearch/hermes-agent/blob/main/hermes_cli/dashboard_auth/base.py)를 대조한다. 해당 설치에서 이 값이 확인되지 않으면 접근을 허용하지 않는다. 이 작업에서는 운영 설정을 바꾸지 않았다.

`bootstrap.js`에서 정적 화면은 Host와 CORS 검사 뒤, 데몬 인증 앞에 있다. **HTML을 읽을 수 있어도 개발에 연결됐다는 뜻은 아니다.** `auth.js`는 비밀번호가 설정되면 보호된 HTTP 요청에서 Bearer 값을 검사한다. `websocket-server.js`는 브라우저 연결 시 /ws의 Host와 Origin을 확인하고 hello에서 비밀번호를 요구할 수 있다. HEJO의 Hermes 로그인은 이 인증을 대신하지 않는다. 데몬에 비밀번호가 없으면 이 보호를 기대할 수 없다. 서버의 전용 소켓이나 로컬 자격을 웹에 전달하지 않는다.

브라우저 번들의 `submitHostPassword` → `setHostPassword`가 호스트에 비밀번호를 넣고 `persistHosts` → `writeHostRegistry`가 호스트를 `@paseo:daemon-registry`에 저장한다. 목록과 기록을 복원하는 저장소도 있다. HEJO의 메모리 전용 원칙을 적용하려면 저장을 허용할 범위와 로그아웃 때의 폐기를 먼저 확인한다. 특히 일반 브라우저의 iframe만으로는 메모리 전용을 보장할 수 없다.

## 맥과 폰에서 들어오는 길

1. `config.js`와 `daemon-config-layout.js`의 기본 수신 주소는 `127.0.0.1:6767`이다. 같은 맥에서는 이 주소가 그 맥을 가리킨다. 다른 맥이나 폰에서는 그 기기 자신을 가리킨다. 웹 화면을 켜도 폰에서 서버로 가는 경로는 생기지 않는다.
2. 원격에서는 인증된 사설 연결에서 접근 가능한 전용 HTTPS 출처를 마련하는 방안을 권한다. 리버스 프록시는 화면, 정적 파일, 보호된 API와 `/ws`의 WebSocket 업그레이드를 같은 출처에서 전달해야 한다. HEJO 쿠키는 전달하지 않는다. 화면 번들은 `/_expo/` 등 루트 기준 주소를 쓴다. HEJO의 하위 경로에 HTML만 옮기면 깨진다.
3. `web-ui.js`의 `injectConnectionHint`는 Host와 요청 프로토콜에서 주소, 포트와 TLS 여부를 계산해 `__PASEO_INITIAL_DAEMON_CONNECTION__`에 넣는다. 프록시는 외부 Host와 HTTPS 정보를 보존하고, 신뢰하는 프록시와 허용 호스트를 좁게 정한다. `websocket-server.js`의 `isDaemonOriginAllowed`는 같은 출처 또는 허용된 Origin을 검사한다. 폰에서 내부 루프백 주소 대신 외부 주소와 WSS로 연결되는지 확인한다.

## 끼워 넣기와 실기 확인

- **맥 앱**은 전용 WKWebView를 쓴다면 별도의 비영속 데이터 저장소로 열고, 이동 가능한 출처와 새 창을 제한하고, HEJO의 네이티브 메시지 통로나 로그인 정보를 연결하지 않는다. 앱에서 화면을 닫고 다시 열어 비밀번호와 기록이 남는지 확인한다.
- **웹앱**의 `plugin/dashboard/webapp/index.html`은 현재 CSP가 `default-src 'none'`이고 `frame-src`가 없다. 이 상태에서는 iframe이 차단된다. 향후 허용한다면 Paseo 전용 출처만 지정한다. Paseo의 `web-ui.js`, `bootstrap.js`와 웹 번들에서 화면을 막는 X-Frame-Options나 CSP frame-ancestors 지정은 발견하지 못했다. 실제 프록시와 서버 응답 헤더도 확인해야 한다. 허용하는 부모 출처를 HEJO로 좁히고, 저장소가 차단된 폰에서도 로그인과 깊은 링크를 시험한다. 출처가 다르면 부모가 페이지 내부를 직접 읽거나 제어할 수 없다.
- **제한**을 먼저 검토한다. 전체 Paseo 화면에는 다른 작업으로 이동하는 기능과 허락 조작도 있다. 특정 경로로 열어도 권한이 그 작업에 한정되지 않는다. 끼워 넣기나 저장 격리가 불가능하면 HEJO 안의 목록과 지시는 그대로 두고 관리자만 별도 창에서 직접 로그인하도록 한다. 헤드에게 화면이나 허락 처리를 위임하지 않는다.

## 이번에 확인한 범위

실제 CLI의 `ls --json`은 목록 필드만 확인했고 `permit ls --json`은 빈 배열이었다. 허락과 질문은 배포본의 `@getpaseo/protocol/dist/messages.js`에 있는 `pendingPermissions`와 `kind`를 기준으로 나눴다. Paseo의 판 번호는 보지 않는다. 인사, 세션 조회, 접수 응답의 모양이 맞는지만 확인하므로 판이 올라도 모양이 같으면 그대로 쓴다. 모양을 대조한 판은 0.22.3이고, 그보다 앞이나 뒤의 판은 대조하지 않았다.

전송이 거절됐는지는 접수 응답의 `accepted: false`나 요청 오류로 안다. 0.22.3의 `session.js`에서 대기열 전송은 대기열에 넣기 전에만 이 답을 준다. `agent_request_outcome_unknown`은 결과를 모르는 답이라 거절로 보지 않는다.

연결부의 강화된 접수 검사를 처음에 기존 작업의 전송에도 걸어 기존 시험 `test_development_images.py` 하나가 실패했다. 이 검사를 묶음 개발실 전송에만 남긴 뒤 그 시험과 가짜 데몬 시험을 통과했다. 플러그인 전체 시험은 돌리지 않았다. 0.8.19에서 만든 임시 DB를 변경본과 이전 버전에서 차례로 열어 기존 작업 행과 스키마 번호가 유지됨을 확인했다. 전송 기록 표는 처음 전송할 때 생긴다. 실제 관리자 로그인, 전송과 웹 화면은 미확인이다. 문제가 생기면 관리자 지정을 해제하고 이전 코드로 돌아갈 수 있다. 다시 적용할 때 전송이 되풀이되지 않도록 전송 기록 표를 보존한다.
