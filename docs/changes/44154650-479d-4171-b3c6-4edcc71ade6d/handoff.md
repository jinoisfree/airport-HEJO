# 관제실 풍경 구현 인계

기준은 hejo/v1의 eb9320674f7882bb6414e82c136fde47d1cc3096이다. [계획](plan.md)과 [사전 검토](plan-review.md)가 확정됐다. 일반 위험도 UI 기능으로 서버 응답은 대역 시험(수준 2), 풍경은 macOS SwiftUI 렌더링(수준 3)으로 검증한다.

세 갈래를 동시에 시작한다. A는 OfficeDaylight.swift에서 기준 1~4의 합성 및 시간 계산을, B는 PluginClient와 ServerDisplayClock 및 해당 시험에서 기준 7의 시각 보정을, C는 OfficeDaylightTests에서 기준 1~4와 6의 시험을 맡는다. 선행 갈래는 없다.

통합 담당은 제공된 PNG 31개를 Pet/Daylight에 두고 ControlRoomBox를 연결한다. 통합 직후 C 시험을 실행한 뒤 기준 5의 기존 배치·상호작용과 기준 7~8의 전체 검사를 확인한다. 문제가 생기면 이 변경만 되돌리면 된다. 저장 자료 이관은 없다.
