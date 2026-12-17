# 관제실 배경 v3 계획 검토 1회차

판정은 APPROVED다. 기준 커밋은 `eb9320674f7882bb6414e82c136fde47d1cc3096`, 계획 해시는 `12a095860632fa3442713281026cdff006bde70c3cb70f2f5f5379b0c020f030`이다. 기존 범위와 갈래, 담당 파일, 수락 기준을 유지한다. 아래는 구현 시 확인할 사항이며 시험은 아직 실행하지 않았다.

## 권고별 처리

- R1 수용. 호스트가 정한 이 작업 ID 폴더에 plan.md, plan-review.md, handoff.md를 모은다. 작업 기록이 두 곳으로 갈리는 것을 방지한다.
- R2 수용. B는 PluginClient.health에서 기존 GET /health 한 번을 core.execute로 받고 core.decode 성공 뒤 response.header("Date")를 읽는다. getJSON은 헤더를 반환하지 않는다. HTTPTransport의 기존 header 접근자를 사용하고 오류 전파와 반환형을 보존한다.
- R3 수용. 번들과 같이 HejoCore의 ServerDisplayClock이 동기화된 메모리에 시차만 보유한다. A의 OfficeScenery가 ControlRoomBox에서 받은 tick.date에 adjusted(_:)를 적용한다. 초기값과 Date 누락·파싱 실패 시 보정은 0이다. 별도 전달 파일이나 저장소가 필요 없다.
- R4 수용. 아래 표에 기존 완료 기준의 관측 방법을 명시한다. 무작위 표본 비율로 성공 여부를 정하지 않는다.
- R5 재질문 보류. 첨부본 OfficeDaylight의 UTC+9와 승인된 계획의 한국 시간을 유지한다. 해외에서도 한국 시각의 풍경이 표시된다. 사용자가 해외 현지화 선호를 별도로 밝힌 적은 없으며 이번 범위에 시간대 설정을 추가하지 않는다.
- R6 수용. C는 고정된 인터페이스로 시험을 병렬 작성하고 A·B와 PNG 통합 직후 처음 실행한다. 기존 Pet/LICENSE는 저장소의 그림과 애니메이션 전반을 포괄하므로 현재 표기 변경 근거가 없다. 통합 시 원본 출처와 별도 고지 유무를 확인하고 추가 표기가 필요하면 배포 전 범위를 재검토한다.

## 완료 기준별 확인 방법

임시 HERMES_HOME에서 실행한다. 시각 시험은 서버 보정 0과 고정 날짜를 사용한다.

| 항목 | 방법과 기대 결과 |
| --- | --- |
| 1 풍경 | 통합 직후 `swift test --package-path apps/macos/HejoApp --filter OfficeDaylightTests`로 한국 시간 02·06·12·18·21시 캡처를 비교한다. 심야·일출·낮·노을·야간이 구분되고 216×138pt의 2배 출력은 432×276px이다. |
| 2 비행 | 같은 시험에서 추첨값 0…99를 고정 입력해 0…3 UFO, 4…7 우주선, 나머지 일반기인지 본다. 75초 구간 안에서 같은 기체가 12초간 표시되고 동작 줄이기에서는 사라져야 한다. 시작·중간·끝 캡처에서 창밖으로만 보이는지 확인한다. |
| 3 합성 | 업무·안경·대기·전화·수면 포즈를 실제 GATES 폭에서 렌더링해 펫과 창틀을 침범하지 않는지 본다. 리소스 누락 시 기본 그림이 남아야 한다. |
| 4 소품 | 컵라면은 19:59 꺼짐, 20:00 켜짐, 02:59 켜짐, 03:00 꺼짐이다. 커피는 05:00에 0, 이후 67분 30초마다 1단계씩 올라 23:00에 16이다. 자정부터 04:59까지 16을 유지한다. 각 전환 직전과 정각을 비교한다. |
| 5 상호작용 | 기존 OfficeMotionTests와 ControlRoomLayoutTests를 실행하고 모의 모델에서 시선 추적 간격 0.025초, 높이 138pt, 클릭 시 기존 열기 동작 1회, 상태 표시를 확인한다. |
| 6 성능 | 같은 기기·빌드 설정·크기로 기준과 변경본을 각각 예열 후 200프레임씩 렌더링해 중앙값과 95백분위 시간을 비교 기록한다. 기존 20fps의 프레임 예산 50ms 이내에 변경본 95백분위가 들어오는지 확인한다. 추가 타이머나 요청이 없어야 한다. |
| 7 앱과 코어 | apps/macos/HejoCore와 apps/macos/HejoApp에서 각각 swift build 및 swift test가 종료 0이어야 한다. 정상·누락·오류 Date 및 health 실패 경로를 포함한다. |
| 8 저장소 | `bash scripts/check-private.sh --self-test`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`와 공개 푸시 전 `bash scripts/check-private.sh --history`가 모두 종료 0이어야 한다. |
