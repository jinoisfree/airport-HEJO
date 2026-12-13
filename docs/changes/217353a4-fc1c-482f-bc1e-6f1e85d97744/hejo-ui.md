# HEJO Terminal에서 카드 거래와 보고서 확인하기

## [확인] 현재 화면과 조회 경로

- Terminal의 `Views/CenterView.swift`에서 `header(_:)`는 선택한 프로젝트에 고객 채널 버튼을 표시한다.
- `Views/CustomerChannelCard.swift`의 버튼은 `model.submit(.showOverlay(.customerChannel(project.id)))`를 호출한다. `Views/OverlayHost.swift`의 `body`가 연결 중인 프로젝트의 카드를 띄운다.
- HejoCore의 `Paging/PageLoaderFactories.swift`에는 `projects`, `topics`, `messages`가 있다. Terminal의 `Model/ListState.swift`는 로더에서 목록과 로딩 단계, 오류를 받는다.
- `Network/PluginClient.swift`의 `projectUsage(projectID:since:timeZone:)`로 가져와 Terminal의 `Model/TerminalModel.swift`에서 표시용으로 읽는 값은 토큰 수다.

## [제안] 가계부에서 보고서로 이동하기

- 권한을 확인한 개인 프로젝트의 헤더에서 ‘가계부’를 열면 ‘거래’와 ‘보고서’ 탭을 보여 준다. [계약 승인](hejo-api.md) 후 HejoCore에 전용 조회 함수를 추가한다.
- ‘거래’에는 기간별 순지출과 검토 대기 건수를 구분한다. 가상 거래인 구름별문구 8,400원 승인을 누르면 부분 취소 2,000원과 순지출 6,400원을 함께 보여 준다.
- ‘보고서’에서 일일 결산을 열면 집계 기간과 기준 시각을 표시한다. 항목을 누르면 같은 기준의 거래로 이동한다. 보고서를 읽어도 거래가 확정되지는 않는다.
- 조회 실패 시 재시도 버튼을 표시하고 합계를 0원으로 채우지 않는다. 화면 데이터는 메모리에만 두고 프로젝트 전환 시 비우며 이전 요청의 응답은 버린다.
