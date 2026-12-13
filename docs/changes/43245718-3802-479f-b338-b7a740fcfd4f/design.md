# 구조 v2 및 후속 메뉴 간격 조정

진입점별 목적지는 [T3](tasks.md)에 고정한다. 일반 설정 진입은 명시적인 general 탭 지정과 구분한다. 전자는 마지막 선택을 복원하고 후자는 실행 및 화면을 지정한다. 명시적 이동은 검색과 이전 강조를 해제한다.

AppDelegate의 updater.attach에 전달하는 settingsVisible은 terminal.isVisible과 내부 설정 선택이 모두 참인 경우에만 참이다. AppUpdaterWiring의 판정식과 미전송 작업 보호는 유지한다.

통합 담당이 SettingsAnchor마다 소속 화면과 행 식별자를 고정한다. SEARCH는 해당 식별자로 화면 전환·스크롤·강조를 요청한다. PREF(채팅·알림·실행 및 화면), STAFF(직원 및 승인·펫·프로젝트), SERVER(서버 및 계정·업데이트 및 진단)는 실제 표시 행에 공통 앵커 수정자를 적용한다. 비동기 로딩 후에도 해당 행이 나타나면 이동한다. 사용할 수 없는 항목은 사유를 표시하고 다른 항목을 대신 실행하지 않는다.

기준은 [구조](../../ARCHITECTURE.md), [계약](../../api-contract.md), [요구](spec.md)와 기존 macOS SwiftUI 구현이다. 내부 화면 재배치이므로 외부 기술 조사를 생략한다.

- TerminalRootView의 왼쪽 64pt에 버튼과 여백을 배치한다. 36×36pt 버튼 좌우에 10pt씩 두고 오른쪽 경계에 한 물리 픽셀의 세로선을 겹쳐 그린다. 선부터 GATES까지는 8pt를 둔다. 기존 가운데·채팅 최소 폭을 유지해 창 최소 너비는 1252pt다.
- 상단과 탐색은 공통이다. 채팅 뷰의 정체성을 유지하며 비활성 상태에서 포커스·이벤트·접근성을 차단한다. 연결 차단 화면은 채팅에 한정하고 인증·확인 모달은 가리지 않는다. CenterView의 가계부 버튼과 시트 소유를 상위로 이관해 FinancePanel과 기존 client, profiles, 초안 콜백을 그대로 사용한다. 패널을 복제하지 않는다.
- AppDelegate에서 이미 구성한 SettingsContext 하나를 터미널에 연결한다. 전용 NSWindow와 9탭 TabView를 제거한다. 기존 설정 호출을 한 경로로 모아 숨김 해제와 포커스, 새로고침, updater 가시성, 서버 전환·로그인, 펫 위치를 보존한다. 별도 창을 병행하는 대안은 두 위치의 선택·입력 상태 불일치 때문에 제외했다.
- SettingsNavigation.selected와 기존 SettingsTab 원시값을 호환 경로로 유지한다. 표시 순서는 chat, notifications, pet, agents, projects, general, connection, about. safety는 agents의 승인 영역으로 이동한다. 서버 및 계정은 연결, 업데이트 및 진단은 기존 정보와 업데이트를 담당한다. 검색 색인은 고정 표시 문자열만 사용한다. 검색어·마지막 메뉴는 메모리만 쓴다.
- 공통 SettingsRootView(context:)와 기존 탭 뷰 초기화 이름을 보존한다. AgentsTabView 안에서 기존 AgentSettingsModel 한 개와 선택기를 공유한다. 검색 대상은 SettingsAnchor의 고정 식별자와 SwiftUI 행 id로 연결한다. 앱 통합 담당이 공통 스타일·앵커 목록을 먼저 확정한다. 접근성 ID는 nav.chat, nav.finance, nav.settings, settings.search, settings.section.<기존 rawValue>를 사용한다.
- 기존 SettingsStore·서비스·확인 대화·오류 처리가 유일한 쓰기 경로다. 즉시 반영 항목은 그대로 적용하고 명시 저장·위험 동작의 확인을 유지한다. 서버 응답과 사용자 데이터를 검색 기록이나 파일로 남기지 않는다.
