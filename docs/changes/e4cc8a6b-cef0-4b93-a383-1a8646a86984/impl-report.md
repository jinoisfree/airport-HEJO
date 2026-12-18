# 관제실 위임과 부분 수정 자체 점검

[인계](handoff.md)의 기준에서 계약과 예시를 먼저 01e5c131582b90fc61d8e004cc35a840d0fba59c로 분리했다. 병렬개발에서 LINK·EDIT·FLOW·CHAT을 각각 하위 에이전트(gpt-6.3-astra, medium)가 작업하고 상위 대화가 통합했다. 동시 실행 한도로 FLOW는 EDIT 종료 직후 시작했다.

## 변경과 한계

- LINK는 등록된 헤드 도구 설명에 모든 위임의 정식 연결, 실패 종류별 대응, 승인과 보고 복구를 명시했다. T1은 등록 도구를 별도 스레드에서 호출해 기존·신규 주제의 중복 방지, 잘못된 대상과 개인 세션 차단을 검사한다. 주기 작업을 끈 시험 환경에서만 루프 미설정 오류가 발생했다. 실제 시작 경로와 같은 루프 연결 후 통과해 연결 판정은 유지했다. 당시 장애 원인은 미확정이다.
- EDIT는 고객 판정을 재사용하고 공통 안내를 비고객 전달마다 넣는다. T4는 원문·첨부·순서·한도와 고객 제외를 검증한다. T5는 지침 전달까지 확인한다. 외부 도구의 동작 자체를 강제하거나 승인을 대신하지 않는다.
- FLOW는 게이트웨이 대역으로 T2·T3 질문, 승인·거절, 중복 응답, 재연결과 보고 재시도를 검사한다. CHAT은 원래 주제 카드에서 현재 창 응답 방법과 지속 허락의 실제 적용 주제를 표시하고 미해결 요청과 보고만 재시도하는지 확인한다. 기존 대기·전송·보고 경로와 저장 구조를 유지했다.
- 담당별 변이 검사에서 고객 제외 무효화, 거절을 승인으로 변환, 원래 주제 판정 완화가 각각 시험 실패로 이어졌다. LINK는 기존 거절·중복 판정을 변경하지 않아 등록 경로의 정상·거절 비교로 확인했다.
- 고위험 자체 점검이다. 승인된 격리 외부 문서 환경이 없어 T5의 실제 편집 관찰은 미실행이다. [설계](design.md)의 복구 기준을 유지한다. 실제 노션과 운영 서비스는 변경하지 않았다. 독립 구현 검증 전이며 최종 판정은 부분 완료다.

## 기존 시험 조정

비고객 전달에 추가된 공통 안내와 빈 줄을 정확 비교에 반영했다. 9.3절 본문 검사에서는 안내를 분리하고 기존 길이와 순서를 검사한다. 첨부는 새 턴에서만 문구가 추가되고 진행 중 끼워 넣기 기대는 유지했다. 고객 버튼·원문 시험은 변경하지 않았다.

- `plugin/tests/head/test_acceptance_head.py`
  - `test_t06_3_non_head_deliveries_get_the_same_context_block`
- `plugin/tests/test_ac5_delivery.py`
  - `test_other_agents_utterances_are_attached_as_context_for_the_next_delivery`
  - `test_context_attach_limit_drops_oldest_whole_utterances_and_cuts_a_single_oversized_one`
  - `test_last_seen_seq_follows_the_reply_and_never_skips_an_unseen_concurrent_reply`
- `plugin/tests/test_agent_format_guide.py`
  - `test_employee_off_with_app_wide_on_gets_no_guide_and_no_mark`
  - `test_employee_on_with_app_wide_off_gets_the_guide_once`
- `plugin/tests/test_attachment_delivery.py`
  - `test_uploads_before_delivery_to_same_session`
  - `test_two_images_submit_together_or_not_at_all`
- `plugin/tests/test_customer_topic_guide.py`
  - `test_ordinary_topic_with_the_setting_on_still_gets_the_guide_once`
- `plugin/tests/test_finance_talk.py`
  - `test_finance_topic_runs_a_normal_delivery_with_the_role_guide_on_the_first_turn_only`
  - `test_role_guide_sits_between_the_title_guide_and_the_context_block`
  - `test_role_guide_does_not_depend_on_the_format_guide_setting_and_never_reaches_general_topics`
  - `test_role_guide_returns_after_compression_and_is_not_marked_when_the_turn_never_started`
  - `test_finance_context_reaches_the_agent_as_one_line_and_never_shows_in_the_message`
  - `test_retried_delivery_carries_the_same_finance_context`
- `plugin/tests/test_hv12_topic_title.py`
  - `test_t02_01_guide_on_first_message_of_a_started_topic_and_after_format_guide`
  - `test_t02_01_guide_attached_even_when_format_guide_is_off`
  - `test_t02_01_guide_with_context_block_goes_between`
- `plugin/tests/test_stage10_format.py`
  - `test_guide_is_attached_to_the_first_delivery_only_and_marked`
  - `test_guide_goes_before_the_attached_context_block`
  - `test_guide_is_attached_again_after_compression_but_not_when_nothing_was_compressed`
  - `test_guide_is_attached_again_when_the_agent_gets_a_new_hermes_session`
  - `test_guide_off_attaches_nothing_and_turning_it_on_applies_from_the_next_first_delivery`
  - `test_guide_is_marked_once_hermes_took_the_turn_even_if_the_turn_then_fails`
  - `test_migrated_session_gets_the_guide_once_on_its_next_delivery`

## 통합 검사 결과

hejo/v1에서 임시 HERMES_HOME을 사용했다. 자동 검사는 빌드와 대역 통합 수준이며 외부 노션 변경 결과는 포함하지 않는다.

- plugin에서 `.venv/bin/python -m pytest -q -rs --tb=short` 종료 0. 3,117건 통과, 별도 Mac 실행 환경과 실제 Hermes 소스가 필요한 7건 건너뜀, Starlette 경고 1건. 초기 전체 시험의 맥락 비교 실패 24건은 위 목록의 조정으로 해결했다. 중간에 잘못 바꾼 고객 시험 한 곳은 기존 기대값으로 복구했다. 최종 문서·메일 위임 회귀 11건도 별도로 통과했다.
- HejoCore의 `swift test` 종료 0, 298건 통과. HejoApp의 `swift test` 병렬 실행에서 통신·스크롤·알림 시험이 실패했다. 통신 시험을 단독 실행해 통과했고 `swift test --no-parallel` 종료 0, 1,677건 통과. 기존 StudioNavigationTests의 알려진 문제 2건을 포함한다. 테스트 시간이나 판정 기준은 완화하지 않았다.
- 계약 예시 354개, 개인정보 검사와 자체 시험, Git 공백 검사를 통과했다. 실행 로그는 로컬 Git 관리 영역의 hed-check에 보관하며 검토 종료 후 폐기한다.
