# 수락 시험 및 분담 v2

[요구](spec.md)의 같은 번호를 시험한다. 경로는 apps/macos/HejoApp 기준이다. 모두 명세 단계이며 미실행이다.

- T1 AC1 NAV. Tests/HejoAppTests/Terminal에서 최소·기준·넓은 창의 폭 합, 손잡이 조정과 아이콘 영역 비중첩, 키보드와 접근성 선택 표시 확인.
- T2 AC2 NAV 및 통합. 가짜 연결로 초안·주제·스크롤을 둔 채 설정 왕복, 숨은 입력 차단, 미연결 가계부 차단, 기존 시트 취소와 전환 시 닫힘, 초안 전달 1회 확인.
- T3 AC3 통합. 숨긴 창에 메뉴·펫·직원 및 기존 안전 경로 호출, 재진입과 연결 실패, 로그인·업데이트·모달 상태를 대역 및 macOS 호스팅 뷰로 확인. 독립 설정 창 생성 0개.
- T4 AC4 SEARCH 및 AX. Tests/HejoAppTests/Settings에서 8항목 순서, 승인·글자·단축키 검색과 대상 강조, 무결과·초기화 확인. scripts/ui-smoke의 이전 별도 창·탭 선택자와 닫기 흐름 이관, 누락을 성공으로 간주하지 않는다.
- T5 AC5 PREF, STAFF, SERVER. 기존 설정 시험과 격리한 저장소·가짜 API로 4종 미리보기, 알림·펫·프로젝트·연결·업데이트 기능 목록 대조, 직원 전환·취소·오류에서 잘못된 쓰기 0회 확인. 실제 승인·인증·업데이트를 실행하지 않는다.

## 추가 수락 기준

T1 NAV는 세 아이콘 각각의 도움말과 접근성 이름이 채팅·가계부·설정과 일치하는지 확인한다. 선택한 항목만 강조색과 선택 배경 및 선택 특성을 갖는지 양쪽 테마의 호스팅 화면에서 대조한다.

T3 통합 담당은 좌측 설정 아이콘과 상태 메뉴 설정…이 같은 일반 설정 진입 함수를 호출하는지 두 호출부를 대조한다. 표시·숨김 창에서 다음 목적지와 단일 창 활성화를 확인한다.

| 호출 | 기대 화면 |
| --- | --- |
| 좌측 설정, 상태 메뉴 설정… | 최초 채팅, 이후 마지막 설정 항목 |
| 펫 우클릭 펫 설정…, 상태 메뉴 펫 설정… 및 해당 단축키 | 데스크톱 펫 |
| 직원 관리 링크 agents | 직원 및 승인 |
| 이전 safety 링크 | 직원 및 승인 안의 작업 승인 영역 |
| 명시적 general 링크 | 실행 및 화면 |

바로가기 후 일반 재진입은 방금 본 항목을 복원한다. 설정 선택 여부와 터미널 표시 여부의 네 조합에서 settingsVisible은 표시 중인 설정에서만 참이다. 채팅 표시 중과 미전송 작업이 있는 경우에도 자동 설치가 차단되는 기존 시험을 유지한다.

T4 통합 담당은 SettingsNavigationTests 및 TerminalSettingsIntegrationTests에서 가짜 데이터로 각 검색 대상을 선택하고 호스팅 화면의 실제 행에서 관측한 앵커·가시 영역·강조를 대조한다. 색인 자체를 관측값으로 쓰지 않는다. 앵커 누락·중복·잘못된 화면·화면 밖 대상은 실패다. 로딩 완료 후 이동과 비활성 사유도 확인한다. SEARCH와 AX는 하단 닫기와 종료가 별도 버튼인지 확인한다. 대역에서 닫기는 창만 숨기고 종료는 종료 요청만 한 번 발생시키며 실제 앱 종료는 실행하지 않는다.

T5 통합 담당은 격리 설정으로 다크·라이트 각각의 글자와 선택 표시, 동작 줄이기 적용 시 활주로와 펫의 모션 정책, 원복을 확인한다. SettingsEffectTests의 S1–S27과 controls.md 대응 집합, AgentFormatGuideSettingsTests의 서식 토글 순서와 접근성, PetActionTests의 pet 전달, UpdateLogicTests의 조용한 시점 판정을 보존한다. 소스 위치 검사 이관 시 동일 동작 증거를 유지하고 삭제·완화·건너뛰지 않는다. 통합 담당이 docs/changes/hejo-v1/controls.md의 현행 조작 경로를 갱신한다.

통합 담당은 임시 HOME·HERMES_HOME과 대역, 종료 시 trap 정리를 사용한다. swift test --package-path apps/macos/HejoApp, bash -n scripts/ui-smoke/run.sh, git diff --check, bash scripts/check-private.sh 및 --self-test, python3 -I scripts/check-examples.py, 커밋 후 공개 푸시 전 bash scripts/check-private.sh --history. 실제 키체인·Hermes를 쓰는 전체 AX 스모크는 실행하지 않는다. macOS 호스팅 렌더링과 대역 검증을 구별한다.
