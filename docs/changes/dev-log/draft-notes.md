# DEV PASS 대화 창

**가안을 추천한다.** 헤드와만 이야기해도 맨 위에서 내 차례인지, 누가 무엇을 하는지 알 수 있다. 바로 아래에서 팀장이 실제로 한 말도 확인할 수 있다. 나는 순서를 되짚기 좋지만 기록이 길어지면 최근 글을 찾기 어렵다. 다는 단계별로 보기 좋지만 폭 419에서는 본문이 좁고 단계별 기록이 필요하다.

[시안](mockup.html)의 알림 사례, 시각, 파일, 결과는 모두 예시다. 상단 설정에서 안·폭·테마·상태를 바꾼다. ‘네 답 필요’에서는 질문·시작·허락을 고른다. 탑승권과 입력창은 화면 모양만 재현했다. 전송이나 승인은 일어나지 않는다.

## 자료 위치

기준은 90250248이다. 아래 Core는 `apps/macos/HejoCore/Sources/HejoCore`, App은 `apps/macos/HejoApp/Sources/HejoApp`이다. Studio.swift는 Core/Network/Studio.swift, Workspace는 App/Studio/Workspace다.

| 칸 | 읽을 곳과 한계 |
| --- | --- |
| 내 할 일 | Core/Models/DevLink.swift:13–18, Studio.swift:159–170,412,451–456,642–644. attention과 실제 질문·권한 요청, 시작 대기, 다른 탭의 pending을 확인한다. 헤드와 상의해도 권한 승인을 대신할 수는 없다. |
| 지금과 담당 | Studio.swift:118–124,133–139,395–410. 흐름 설명과 탭 상태, 팀장 글을 쓴다. 역할이 명시된 경우에만 구현·검증으로 구분한다. |
| 단계 | App/Terminal/Header/DevPassHeader.swift:55–80, Core/Models/DevLink.swift:96–101. 여섯 칸은 현재 위치 기준이다. 푸시 없이 끝난 done은 별도다. 끝남 예시는 pushed가 확인된 반영이다. |
| 일지와 움직임 | Studio.swift:596–608, Workspace/StudioPaseoTimeline.swift:126–136. 시각이 있으면 표시하고 같은 도구 호출은 상태만 바꾼다. Workspace/StudioWorkspaceModel.swift:1433–1451에서 갱신한다. 점의 밝기 변화는 진행 표시다. |
| 대화와 결론 | Workspace/StudioPaseoTimeline.swift:90–125,398–419. lead_message와 relay를 읽고 팀장·자동 지시는 접는다. 결론은 실제 팀장 글에 명시된 경우에만 인용한다. |
| 변경과 검증 | Studio.swift:635–641의 파일·커밋과 검증 담당이 남긴 결과 글을 사용한다. Studio.swift:364–368의 계획 검토 판정은 제품 시험 결과와 구분한다. |
| 읽지 못함 | Workspace/StudioWorkspaceModel.swift:1433–1444. 조회 오류가 나면 마지막 탑승권만 구분해 보여 준다. 할 일과 진행 여부는 미확인으로 둔다. |
| 기존 디자인 | App/Terminal/Views/TerminalPalette.swift:64–93, App/Terminal/Header/BoardingPassHeader.swift:9–21, DevPassHeader.swift:90–97,157–199, Workspace/StudioWorkspace.swift:144,291–314,445, StudioPaseoTimeline.swift:324–348 및 current-screen.png. |

현재 응답에는 모든 글의 소속 단계와 단계별 통과 시각, 쉬운 요약과 의견 결론, 시험별 합격 여부가 일괄 제공되지 않는다. 단계에 연결할 근거가 없는 글은 일지에만 둔다. 진행률과 예상 시각은 표시하지 않는다.

## 자체 확인

ego에서 3안 × 2폭 × 2테마 × 9상태(기본 7개 중 답 대기를 3개로 구분)를 전환했다. 본문 가로 넘침과 입력창 겹침이 없었다. 지시문 펼치기와 다안의 지난 단계·남은 단계 선택을 확인했다. 안마다 두 화면을 shots에 남겼다. 실제 앱과 운영 자료는 연결하지 않았다.
