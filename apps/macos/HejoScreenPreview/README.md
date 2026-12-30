# HejoScreenPreview

서버 맥에서 로그인한 사용자의 주 화면 한 장 또는 보호 상태만 반환하는 macOS 14 이상용 도우미다. 별도 서버를 열거나 화면을 조작하지 않는다. 브라우저 미리보기와 헤드가 도구로 받는 그림은 이 도우미를 거치지 않는다.

## 운영자가 나중에 준비할 일

1. 저장소 루트에서 `lockf -k /tmp/hejo-swift.lock swift build --disable-sandbox -c release --package-path apps/macos/HejoScreenPreview`로 빌드한다. 맥 앱과 별도로 배포한다.
2. 새 `HejoScreenPreview.app` 번들의 `Contents/Info.plist`에 이 폴더의 `Info.plist`를, `Contents/MacOS/HejoScreenPreview`에 빌드된 실행 파일을 넣는다. 운영용 고정 서명으로 번들을 서명하고 검증한다. 번들은 관리자가 `/Applications/HejoScreenPreview.app`에 설치하며 서비스 계정이나 다른 사용자가 바꿀 수 없게 한다.
3. 서버와 같은 본인 GUI 세션에서 macOS의 화면 기록과 손쉬운 사용 권한을 확인한다. 서비스가 하위 프로세스를 부르면 권한이 귀속되는 앱이 달라질 수 있다. 권한이 없거나 세션 소유자를 확인할 수 없으면 그림이 나오지 않는다. 도우미는 권한 요청이나 우회를 하지 않는다.
4. 운영을 시작하기 전 본인 세션, 잠금과 사용자 전환, OS가 차단한 화면, 암호 관리자, 웹 암호 입력, 여러 화면 배치, 끄기, 두 기기의 동시 조회를 실제 기기에서 별도로 점검한다. 사용자 전환 중 다른 계정의 화면이 나오거나 보호 판정에 문제가 있으면 설정에서 끄고 도우미 사용을 중단한다.

## 한 번의 요청

플러그인은 표준 입력과 출력을 파이프로 연결하고 오류 출력은 폐기한다. 도우미는 요청 한 건을 처리하고 종료한다. 본인 로그인 여부와 호출 수명은 플러그인이 확인한다. 파이프는 터미널 출력과 파일 저장을 막기 위한 장치다. 같은 운영체제 계정에서 임의의 프로그램을 실행할 수 있는 주체를 구분하는 인증 경계는 아니므로 서비스 실행 환경과 다른 프로그램의 권한은 별도로 격리해야 한다.

- `{"probe":true}`에는 촬영 없이 `{"sensitive":true}`(비밀 입력), `{"sensitive":false}`(아님), `{"sensitive":null}`(확인하지 못함) 중 하나만 반환한다.
- `{}` 또는 창 그림 기준 좌표가 확인된 요청에는 `frame`, `pointer`, `sensitive`, `blocked`만 반환한다. 좌표 요청에는 `pid`, `window_id`, `width`, `height`, `x`, `y`가 필요하다. 끌 때는 `from_x`, `from_y`도 함께 보낸다. 위치나 창의 노출 여부가 불확실하면 `pointer`는 null이다.
- [화면 기록 권한 사전 확인](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess())과 [GUI 세션 확인](https://developer.apple.com/documentation/coregraphics/cgsessioncopycurrentdictionary())을 거쳐 [ScreenCaptureKit의 단일 그림 읽기](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager/captureimage%28contentfilter%3Aconfiguration%3Acompletionhandler%3A%29)를 쓴다. 시스템이 차단했거나 전체가 검게 보이면 `blocked`가 참이고 그림과 위치가 없다. 검은 배경과 OS 차단을 확실히 구분할 수는 없다.
- 보호 입력, 잠금, 시스템 인증 창, 식별한 암호 관리 앱, 암호 필드이면 `sensitive`가 참이다. 권한이 없거나 응답이 늦거나 한도를 넘거나 웹 영역·서명을 읽지 못한 때처럼 확인하지 못했으면 null이고, 둘이 겹치면 참이 우선한다. 맨 앞 앱에 포커스된 창이나 요소가 없다는 것만으로는 참이나 null이 아니다. 어느 쪽이든 본인이 보는 그림은 그대로 두되 모델과 공유하지 않는다. 촬영 전후로 세션을 확인한다. 창이 이동하면 포인터를 생략한다. 식별자가 확인된 새 앱과 보통 입력칸·검색창은 그대로 허용한다.
- 손쉬운 사용에서 포커스와 웹 요소의 종류만 조회한다. 입력값·제목·주소는 요청하지 않는다. 한 번의 AX 응답은 40ms, 브라우저 검사는 총 120ms와 앱별 1,024개 요소로 제한한다. 브라우저 창은 16개까지 본다. 응답이 없거나 한도를 넘기면 null이며, 플러그인은 AI의 화면 도구만 막고 본인이 풀 수 있게 한다. 목록에 없는 암호 관리자, 순간 노출, 화면에 직접 그린 입력칸, 일부 비표준 웹 구성 요소나 결제 화면은 감지하지 못할 수 있다.
