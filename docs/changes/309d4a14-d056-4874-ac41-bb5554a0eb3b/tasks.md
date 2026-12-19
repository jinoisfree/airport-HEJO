# 작업과 수락 시험 v2 · 재검토안

[요구 번호](spec.md)와 같은 번호의 AC를 검증한다. 전부 명세 단계이며 새 시험 코드, 실행, 독립 검토는 미완료다. 갈래 파일 목록은 호스트 계획이 원본이다.

| 담당 | 시험 | 입력과 기대 결과 | 증거 수준 |
|---|---|---|---|
| 통합 | T01 | 작업 중단 및 필요한 운영 예외 승인 뒤 공유 게이트웨이 상태, 헤드 도구 목록과 켜짐, 값 없는 카드 요청과 취소를 확인한다. UI 재시작만으로 통과 처리하지 않는다. | 4 |
| HEAD | T02 | 새 세션과 안내 발송을 마친 세션에 답변 전달을 만들고 AC02와 기존 금고 안내를 확인한다. 직원과 자동 보고에는 추가하지 않는다. | 2 |
| HEAD | T03 | 임시 프로필에서 시작, 교체, 해제, 동일 지정, 충돌, 등록 누락, 관리자 실패와 시작 경합을 재현한다. 실제 전환 횟수와 최종 권한, 비헤드 failed, 기존 지정 복구를 확인한다. | 2 |
| 통합 | T04 | 시험 상품·수량·총액 한도·취소 가능성 확정 및 운영 경로 확인 후 전용 창에서 AC04를 순서대로 관측한다. 기존 로그인으로 생략된 인증은 별도 표시한다. 비밀이 노출될 수 있는 화면 수집과 모델 재조회는 금지한다. 단계별 결과와 취소 확인만 기존 observations.md에 남긴다. | 4 |
| FRAME | T05a | 가짜 CDP에서 형제·중첩·같은 프로세스·별도 프로세스, 재연결로 세션 ID 변경, 출처·문서·노드 교체, 분리, 초점 가로채기를 재현한다. 수신 출처와 정확한 입력 1회 또는 거절 시 0회, 기존 최상위와 keypad 회귀를 확인한다. | 2 |
| LIVE | T05b | 임시 브라우저 프로필과 서로 다른 루프백 출처의 합성 페이지로 실제 입력 대상과 횟수를 검사한다. 별도 프로세스 세션 관측 없이 해당 사례를 통과시키지 않는다. 브라우저와 임시 서버는 종료하고 임시 폴더를 지운다. | 3 |
| 통합 | T06 | 확장 사용, 평소 Ego CDP 재실행, 전용 Chrome 교체를 비교하고 선택을 받는다. 전용 창 교체만으로 평소 Ego의 연동을 입증하지 않는다. | 사용자 결정 |
| 통합 | T07 | 합성 표식으로 성공, 취소, 만료, 실패 시 API·도구 결과, DB, SSE, 로그, 첨부와 모델 전달물을 확인한다. 전송 대상 외 표식 부재 및 설정한 CDP 주소 사용을 확인한다. | 2·3 |

## 시험 소유와 판정

- HEAD는 plugin/tests/head/test_secure_input_guidance.py에 T02·T03을 추가한다. 실제 답변 안내와 도구 설명 양쪽에서 세 종료 상태의 중지와 재요청 금지를 확인한다. 기존 test_secure_input.py의 test_follow_head_turns_toolset_on_for_head_and_off_for_previous와 test_head_assignment_moves_secure_input_toolset은 수정 없이 회귀 실행한다.
- FRAME은 plugin/tests/test_secure_input.py의 FakePage와 CDP 시험만 수정한다. T05a의 최상위 회귀는 test_focus_snapshot_remembers_target_origin_and_focused_node, test_focus_snapshot_without_text_focus_or_http_origin_is_none, test_insert_text_focuses_same_element_then_inserts, test_insert_text_refuses_when_page_changed_and_inserts_nothing, test_insert_text_without_remembered_element_or_value_is_refused다. 숫자판은 test_press_keypad_checks_target_and_origin_then_reuses_keypad와 plugin/tests/test_browser_cdp.py의 test_keypad_* 전체로 확인한다. 특히 test_keypad_finds_digits_across_frames_and_presses_in_order로 세션 탐색 공유를 확인한다. 대역의 미지 명령 거부와 기존 기대 동작을 유지한다.
- FRAME은 plugin/tests/test_secure_input_frames.py에서 T05a를 추가한다. 상위와 하위의 출처가 다른 표본으로 Focus.origin, Focus.top_origin과 GET items[].origin을 검증한다. 전송 전 불일치는 입력 0회, 전송 후 응답 유실은 재전송 0회로 나눠 센다. 통합 담당은 앱의 기존 출처 표시 경로를 대조하고 합성 카드에서 실제 수신 출처가 표시되는지 확인한다. 확인하지 못하면 카드 표시 증거는 미확보다.
- LIVE는 plugin/tests/test_secure_input_browser.py에서 T05b를 작성한다. 시험 전용 실행 파일을 지정할 수 있게 하고 기본 후보는 macOS의 Google Chrome.app/Contents/MacOS/Google Chrome, Chromium.app/Contents/MacOS/Chromium, ego lite.app/Contents/MacOS/ego lite 순이다. 새 임시 user-data-dir, 임시 HOME·HERMES_HOME, 루프백 전용 임의 포트로 별도 프로세스를 실행한다. 기존 인스턴스나 프로필에 연결하지 않는다. CDP와 합성 서버 모두 9333·9119를 제외한다. 임시 프로필의 새 인스턴스임을 확인하지 못하면 중지한다. 종료 시 이 시험이 만든 프로세스와 폴더만 정리한다.
- T05b의 상위 호스트는 127.0.0.1, 하위는 localhost로 두고 사이트 격리를 사용한다. 실제 iframe 세션을 관측하고 값 자체를 출력하지 않는 합성 페이지 카운터로 대상 1회·다른 요소 0회를 확인한다. 브라우저가 없으면 사유와 함께 건너뛰고 수준 3 미도달로 기록한다. 세션 미관측, 실행 실패, 대상 불일치는 통과가 아니다. FRAME과 LIVE는 [설계](design.md)의 인터페이스에 맞춰 나란히 작성하고 통합 뒤 최종 재실행한다.
- T07은 HEJO가 통제하는 경로와 실제 브라우저 도구의 후속 관측을 따로 기록한다. T04 전 합성 비밀을 사용해 다음 동작에서 화면·DOM·자동 보고를 통한 모델 노출 가능성을 점검한다. 노출을 배제하지 못하면 [AC07 한계](spec.md)에 따라 중지한다.

## 순서와 검토

실행 시작 후 T01 승인을 먼저 요청한다. 운영 승인 대기와 개발은 분리한다. 계약 6절의 수신 출처와 9.7절 5번의 안내 위치를 각각 승인받는다. 통합 담당이 승인된 항목만 계약·예시 전용 contract: 커밋으로 반영하고 개인정보·계약 검사를 통과시킨 뒤 영향 작업에 착수한다. 보류된 항목과 무관한 T03은 진행할 수 있다. T04는 실제 사용 설치본과 격리 결과를 구분하고 필요한 수정 반영 전에는 새 버전의 증거로 쓰지 않는다. T06은 설치 없이 결정만 받는다.

통합 담당은 구현 커밋 전체 해시, 기준 대비 차이, AC별 결과와 제외 사유, 비식별 로그 위치를 impl-report.md에 연결한다. 계약12 병렬개발에는 자동 독립 최종 검증이 없다. 동일 변경본과 문서를 대상으로 구현에 참여하지 않은 다른 모델의 별도 읽기 전용 최종 검토를 호스트의 별도 검토 경로로 요청할 수 있도록 인계한다. 최종 검토자는 코드·실행 근거·남은 한계를 대조한다. 독립 판정 증거가 없거나 검토 후 대상이 바뀌면 최대 부분 완료다. 계획 검증과 하위 에이전트의 시험은 이를 대신하지 않는다.

시험은 임시 HOME·HERMES_HOME에서 종료 시 trap으로 정리한다. plugin/README.md의 전체 pytest와 계약 예시 검사, 개인정보 자체 시험·현재 변경 검사, 공개 푸시 전 이력 검사를 실행한다. 변경본과 종료 코드, 제외 시험, 비식별 증거 위치를 기록한다.
