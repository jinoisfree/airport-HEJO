# 작업 분할 v2

[시험 연결표](acceptance.md)의 담당을 따른다. 갈래 간 공개 API는 현행 계약을 유지한다. 새 공통 안내는 승인된 계약에만 의존한다.

- LINK는 head/tool.py, head/connect.py와 tests/head/test_connect.py와 tests/head/test_tool.py에서 T1을 맡는다.
- EDIT는 engine.py, document_guide.py, tests/test_document_guide.py에서 T4와 T5의 지침 전달을 맡는다.
- FLOW는 tests/test_head_document_approval.py에서 기존 게이트웨이 대역으로 T2와 T3의 서버 측 회귀만 검사한다. LINK·EDIT의 변경이나 안내 문구를 전제하지 않는다. 제품 코드와 외부 연결은 건드리지 않는다.
- CHAT은 ChatView.swift의 원래 헤드 주제 PendingCard에서 요청 직원·작업과 이 자리에서 응답 가능함을 안내한다. 승인·질문 응답 실패 후 같은 카드에서 재선택과 기존 보고 재시도를 HeadDelegationChatTests.swift에서 검증한다. 직원 주제 이동은 선택 사항으로 유지한다. 새 API, 승인 선택지, 자동 재실행이나 모델 변경은 없다.

네 갈래는 계약 선행 커밋 후 서로 독립적으로 시작한다. 통합 담당은 test_customer_topic_guide.py의 일반 주제 대조군 test_ordinary_topic_with_the_setting_on_still_gets_the_guide_once만 새 계약에 맞춘다. 고객 주제 시험은 코드와 기대값 모두 변경하지 않고 실행한다.

통합 담당이 구현 시작 지시 후 계약·예시만 별도 contract: 커밋으로 먼저 반영하고 갈래를 시작한다. 기존 맥락 순서 시험은 변경된 부분만 통합 담당이 조정한다. 격리된 임시 HERMES_HOME에서 plugin의 .venv/bin/python -m pytest와 HejoCore·HejoApp 각각 swift test를 수행한다. 임시 공간은 종료 시 trap으로 삭제한다. python3 -I scripts/check-examples.py, bash scripts/check-private.sh 및 --self-test, 공개 푸시 전 --history와 git diff --check를 확인한다.
