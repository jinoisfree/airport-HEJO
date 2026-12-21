# 수락 시험과 작업 v2

[요구](spec.md)와 [설계](design.md)를 따른다. 시험 위치는 apps/macos/HejoApp/Tests/HejoAppTests/Pet이다.

|요구와 기준|시험과 기대값|담당|
|---|---|---|
|REQ1 AC1|AT1 PetBubbleNoticeTests에서 기존 직원 답변 12초 기대만 교체한다. 7.99초 표시, 8초 종료, 긴 글도 동일하다.|TIME|
|REQ1 AC1|AT1a PetReplyIntegrationTests에서 이전 답변을 아래로 스크롤한 뒤 정지 사유를 해제하고 포인터를 밖에 둔다. 새 ID의 6줄 이상 답변을 실제 FoldedBubbleView → PetView → PetController → 엔진으로 연결한다. 초기 배치, 맨 위 이동과 반복 재배치 동안 정지 신호가 한 번도 켜지지 않고 7.99초에는 보이며 8초에 사라져야 한다. reading을 직접 대입하지 않는다.|BODY, 통합|
|REQ2 AC2|AT2 PetReplyIntegrationTests에서 3초 뒤 호버, 스크롤과 입력 중첩, 12초 이상 대기, 마지막 해제 후 5초만 유지한다. 반복 갱신과 입력 내용도 확인한다.|TIME, INPUT, 통합|
|REQ2 AC2|AT2a PetReplyBodyTests와 PetReplyIntegrationTests에서 단계 없는 일반 휠과 관성 이동을 각각 합성한다. 3초에 시작하고 0.1초 간격으로 연속 전달한다. 호버·입력을 해제한 채 마지막 이동 후 0.199초까지 정지, 0.2초에 해제, 해제 후 4.99초 표시와 5초 종료를 검증한다. 종료 단계 유무 양쪽과 ID 교체 후 이전 예약 무효를 포함한다. 근거는 설계의 휠 종료 기준이다.|BODY, 통합|
|REQ3 AC3|AT3 PetReplyBodyTests에서 한글 1·5·6줄, 긴 단어, 여러 문단, 마지막 줄 도달, 반복 갱신과 새 답변 위치를 검사한다. 통합 시험은 화면 네 모서리와 버튼 겹침을 검사한다.|BODY, 통합|
|REQ3 AC3|AT3a 폭 400pt와 가용 폭 300pt에서 같은 긴 한글을 재측정하고 최대 5줄, 본문·버튼·입력줄 비중첩, 입력줄 높이 중복 합산 없음과 마지막 줄 도달을 확인한다.|BODY, 통합|
|REQ4 AC4|AT4 BubbleReplyHoverTests 및 기존 펫 시험과 통합 시험에서 바로 답하기, 링크, 닫기, 허락 우선, 일반 안내 12초, 연결 해제 및 재접속, 터미널 억제를 확인한다.|INPUT, 통합|
|REQ1·4 AC1·4|AT4a PetBubbleNoticeTests에서 최초 선택 전 허락이 있으면 해제 후 8초를 준다. 표시 3초 뒤 허락·질문·오류·작성 중으로 각각 가리면 2초 후 복귀 시 3초만 남고 5초 이상 가린 뒤에는 재표시하지 않는다.|TIME|
|REQ4 AC4|AT4b PetBubbleNoticeTests에서 completed:m1 안내 후 m1 전문은 전문으로 교체해 8초를 준다. 전문 표시 3초 후 같은 안내는 거부하고 남은 5초를 유지한다. completed:m10은 m1과 일치하지 않는다.|TIME|
|REQ4 AC4|AT4c git grep -n replyBody 및 새 파일 포함 변경 diff에서 본문 전달 경로를 따라 로그, UserDefaults, 파일 쓰기로 유출되는 호출이 없음을 확인한다.|통합|

각 갈래는 상태 블록의 전용 파일만 수정한다. 이 대화가 통합 후 임시 HERMES_HOME과 임시 빌드 경로에서 swift test --package-path apps/macos/HejoApp 전체를 실행한다. TemporaryDirectory 종료 시 정리한다. git diff --check, python3 -I scripts/check-examples.py, bash scripts/check-private.sh 및 --self-test를 확인하고 공개 푸시 전 --history도 확인한다. 실제 키체인과 트랙패드, 호스트 Hermes는 사용하지 않는다.
