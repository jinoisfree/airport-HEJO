# 헤드 기억 활용과 학습 연결, 답 평가 · 명세 및 설계 2

2026-12-21 사용자 지시로 확정. [선행안](../e273d3b9-9ae1-4572-a66e-5a793e2abfcd/next-plan.md)의 3.1, 4.1, 5.1, 5A 요구와 3.4, 4.4, 5.3 시험을 아래 결정으로 구체화한다. 충돌 시 이 문서가 우선한다. 실행 계약은 [API 계약](../../api-contract.md)과 그 예시가 원본이다.

## 수락 시험과 담당

각 행이 같은 번호 요구의 수락 기준이다. 실행 결과는 [구현 보고서](impl-report.md)에 적었다. 플러그인 시험 경로는 plugin/tests 기준이다.

| 요구 | 갈래와 시험 | 관찰할 결과 |
|---|---|---|
| C-1 | BENCH head/test_recall_benchmark.py | 실제 선택 경로에 합성 주제, 프로젝트, 방해 항목 5개 이상, 보관 항목, 범위 밖 항목을 넣는다. 일반·짧은 후속·다른 표현별 질문과 정답 ID를 변경 전 고정한다. 질문별 최초 5건에 정답이 하나라도 있으면 성공이다. 성공 수 / 질문 수 × 100을 개발 보고서에만 적는다. 모델 호출은 0이다. |
| C-3, C-2, C-4, C-5 | SEARCH head/test_search.py, GUIDE head/test_recall.py, SUMMARY head/test_summarizer.py | 이 순서로 하나씩 더해 같은 자료로 재측정한다. 직전 채택본보다 한 묶음 이상 상승하고 다른 묶음은 하락하지 않아야 채택한다. 기준본과도 비교한다. BM25는 키워드 > 한 줄 > 본문, 현재 주제와 프로젝트 우선이며 trigram 미지원 시 기존 순위다. 짧은 질의에 같은 주제 요약 키워드만 더하고 유효한 현재 결과가 없을 때만 보관을 찾는다. 유의어는 대역 요약의 고정 출력으로 효과를 구분하고 실제 모델 품질로 해석하지 않는다. 채택 시 세대를 올리되 전체 재생성 없이 사용자 수정 본문·키워드를 보존한다. |
| C-6, C-8, A-1 | GUIDE head/test_recall.py, head/test_tool.py | 날짜와 대화 출처, 무결과 시 표현을 바꾼 재검색, 사실·결정·기록은 note, 반복 요령은 스킬, 비밀 기록 금지, 스킬은 허가가 아님을 확인한다. 기존 세션도 판 변경 후 새 안내를 받는다. 날짜 포함 최대 5건·2000자, 반복 제한과 클로드 블록 순서를 지킨다. |
| C-7 | SEARCH, API, PANEL head/test_memory_store.py | 기존 last_used_at 최근 30일, use_count 0, 보관 상태를 독립 집계한다. 검색·집계·별로다 목록 모두 현재 범위와 삭제를 다시 검사한다. |
| B-1~5 | HIRE, MAINT, SERVICE test_hire_template.py, head/test_scope.py, head/test_worker.py, test_internal_profiles.py | 명시값 보존과 소실 시 기존 거절·정지를 확인한다. 미지정 설치는 hejo-hire와 hejo-memory를 필요할 때 원본 없이 생성·재생성한다. 정리 세션은 소유자가 바뀌면 분리한다. 생성 실패 시 기본 복제·헤드 정리와 사유를 확인한다. 두 내부 역할의 직원·구성원·수신·관리·헤드·금융 총괄·개발팀장 배제를 시험한다. 기존 사용자 역할과 이름 충돌 시 탈취하지 않는다. |
| A-2~5 | LEARN head/test_learning.py | post_compaction의 현재 또는 이전 ID가 헤드 세션에 맞을 때만 다음 전달에서 안내와 전체 목차를 복구한다. on_skill_lifecycle 생성·변경은 헤드 출처 확인 시에만 프로세스 메모리에 표시한다. 다른 직원, 식별 불가, 재시작, 훅 단독·동시 미지원과 등록 예외를 시험한다. 공개 목록의 이름·설명만 허용하며 본문·경로 표식을 응답·이벤트·로그·전달에서 검사한다. 기본 스킬 구분 불가 시 전체 목록임을 밝힌다. |
| D-1~2 | RATE, TURN, API, CORE, CHAT test_ratings.py, test_feedback_turn.py | 전 직원 답에 선택·변경·동일 버튼 취소·재조회, 사용자 글 거절을 확인한다. 두 턴 뒤 첫 답을 평가해도 그 전달의 HEJO 기억 ID만 남고 일반 답은 빈 배열이다. 글·주제 삭제 시 행은 사라진다. v3 자료를 v4로 두 번 열어 기존 자료와 구조 보존, 새 표 하나를 확인한다. |
| D-3~5 | RATE, PANEL test_ratings.py | 최종 평가 시각 기준 최근 90일, 좋았다 100·보통이다 50·별로다 0의 산술 평균이다. 전체·직원별·헤드 기억 유무별 각각 9건까지 건수만, 10건부터 점수도 보인다. 양 끝값, 혼합, 기간 경계, 변경·취소, 중복 기억, 범위 변경·삭제를 시험한다. 평가로 기억과 순위를 바꾸지 않는다. |
| D-6 | TURN, PREF test_feedback_turn.py | 같은 주제·작성 직원의 다음 전달에만 참고이며 지시가 아님을 한 번 알린다. 변경 후 재통지, 취소, 다른 직원·주제, 시작 전 실패·재시도, 동시 변경, 기본 켬·끄기를 시험한다. 기존 맥락 순서와 충돌하면 이 항목만 제외한다. |
| A, B 실측 | PROBE scripts/hermes | 기존 M1·M3·M4와 턴 중 자동 압축의 발생 여부 및 훅 수신을 분리 기록한다. 원본 없는 생성과 기본 복제 도구 목록 및 연결 필요 차이를 기록한다. 미발생은 미관측으로 보고하고 수신된 압축만 보장한다. |

## 통합 약속

- 계약 1.7·3·5·6·9·10절과 관련 예시만 먼저 변경한다. 6절에 GET /head/usage, GET /head/skills, PUT /messages/{id}/rating, GET /ratings/summary, GET·PUT /ratings/feedback을 정의한다. 기존 인증·응답 봉투·오류 처리에 맞춘다. rating은 good, neutral, bad 또는 취소 null이다. 요약은 overall, employees, head_with_memory, head_without_memory, bad_memories로 나누고 집계는 count와 nullable score다. feedback은 enabled, usage는 recent·unused·archived, skills는 items의 name·description·is_new다. 앱은 기존 통신 계층으로만 접근한다. 평가를 이벤트나 브리핑에 싣지 않는다.
- v4의 answer_ratings는 message_id 기본키와 글 삭제 연쇄, 답 당시 헤드 여부, memory_ids, nullable rating, 평가 시각, 변경 순번과 통지 완료 순번을 둔다. 답 본문은 없다. engine이 러너 시작 확인 시 답 ID와 Head 공개 함수가 내준 해당 RecallPlan.memory_ids만 기록한다. 과거 답의 근거를 세션 누계에서 추측하지 않는다. 취소는 연결을 보존하고 집계와 통지에서 뺀다. 전역 설정은 기존 meta 키로 보관한다.
- ratings.py가 저장·점수·통지 대기 조회와 소비를 맡는다. 전달 직전 주제와 프로필로 선별해 기존 안내 뒤 9.3 맥락 바로 앞에 붙인다. 같은 세션의 직렬 처리와 시작 확인을 사용해 읽었던 순번만 소비한다. 꺼지면 밀린 평가를 재전송하지 않는다. 헤드 경계 밖에서는 Head 공개 함수로만 기억을 조회한다. head/memory_store.py만 기억 SQL, head/scope.py만 범위 판정을 소유한다.
- 관제 기록부는 기존 패널에 활용 수치, 읽기 전용 요령, 평가와 검토할 기억을 보인다. 응답 없음·빈 목록·최소 건수 미달을 구분한다. 채팅 기존 틀 안의 작은 버튼은 선택 상태와 접근성 이름을 제공한다. 재촉 알림은 없다. 설정은 관제실 탭을 쓴다.
- 제외 범위는 날짜 없는 챙김, 임베딩, 기억 제공자, 직원 학습 안내·표시, 연결 실수 학습, 평가 기반 순위·정리 우선순위·자동 수정, 비용 표시, DB 백업이다. Hermes 본체·소유 파일 직접 쓰기, 실제 개인 환경 사용, 확정 시안 변경을 금한다.

## 병렬 구현 접점

공유 준비 때 통합 담당이 아래 서명과 오류 매핑을 확정하고 모든 호출자와 제공자에게 함께 전달한다. Python 함수는 동기이며 Hermes 호출은 기존 비동기 호출자의 작업 스레드에서 수행한다. DB 트랜잭션 안에서 Hermes를 호출하지 않는다.

- RATE가 ratings.py에서 record_delivery(store, message_id, is_head, memory_ids) → None, set_rating(store, message_id, rating) → {rating}, summary(store, head) → 5절 응답, feedback(store) → bool, set_feedback(store, enabled) → None을 제공한다. 대상 없음은 기존 글 없음 오류, 직원 답 이외와 잘못된 입력은 기존 invalid_value다. TURN은 Head.recall_ids(plan) → tuple[str, ...]로 얻은 HEJO ID만 넘긴다. summary는 Head.visible_memories(ids)를 통해 현재 보이는 항목만 받는다.
- RATE의 pending(store, topic_id, profile) → tuple[(message_id, revision, rating), ...]은 비활성·대기 없음이면 빈 튜플이다. TURN은 동일 주제·직원의 일반·보고·깨우기 전달 모두에 적용한다. 9.3 블록이 비어도 다른 안내 뒤 참고 줄만 붙인다. 한 건은 평가 단어, 여러 건은 좋았다·보통이다·별로다별 건수를 한 줄 120자 이내에 표시한다. 지시가 아님을 명시하고 본문·ID를 넣지 않는다. 시작 확인 시 consume(store, pending_rows) → None이 해당 순번만 처리한다. 새 변경은 다음 전달에 남긴다. 시작 전 실패는 소비하지 않는다. test_feedback_turn.py에 각 유형, 빈 블록, 동시 대기와 120자 상한을 추가한다.
- HIRE의 hire_template.ensure_internal(admin, name, known, conflicts) → (사용 가능 여부, 사유 코드 또는 None)는 두 전용 이름에만 쓰며 충돌을 먼저 검사한다. 미존재 시 create_profile(name, description=None, clone_from=None)을 사용한다. SERVICE는 hire_template.resolve_source(store, admin, known, conflicts) → (원본 이름, 사유 코드 또는 None)를 부른다. 명시값은 기존 clone_source의 누락 오류를 보존한다. MAINT의 Scope.resolve_maintenance(admin, known, conflicts) → (정리 프로필, 사유 코드 또는 None)도 같은 확보 함수를 쓴다. 명시값 소실은 기존 정지, 자동 생성 실패는 각각 default와 헤드로 복귀한다. SERVICE의 내부 목록은 지정 내부 역할과 충돌 없는 전용 이름의 합집합이다. conflicts는 그 역할 외 기존 배정 이름 집합이다. 원본 예외 문구를 노출하지 않는다.
- SEARCH의 Search.usage() → {recent: int, unused: int, archived: int}는 기존 범위와 삭제 필터 적용 후 집계하며 빈 경우 모두 0이다. API는 기존 헤드 미지정 처리를 유지한다.
- 통합 담당이 runner.Skill 끝에 description: str = ""를 추가한다. HIRE의 hermes_admin.list_skills만 공개 목록을 읽는다. 원본 사전에서 문자열 name과 description만 뽑고 설명 누락은 빈 문자열로 둔다. enabled는 기존 방식대로 계산한다. 원본 사전·경로·본문을 보관하거나 전달하지 않는다. LEARN의 Learning.skills(admin, profile) → {items: [{name, description, is_new}]}는 이 목록에만 의존한다. Learning.on_skill과 Learning.on_compaction은 헤드 출처 확인 실패 시 무시한다. 목록 실패는 기존 Hermes 오류로 전달하고 선택 훅 등록 실패와 구분한다. HIRE와 LEARN 시험에서 설명 유무, 추가 키 유출, 다른 프로필의 표시를 검사한다.

## 검색 비교 절차

BENCH가 기준 질문·정답·대역 입력과 코드 기준점을 고정한다. SEARCH는 C-3과 C-4를 독립 변경으로 구분하고 GUIDE는 C-2를 날짜·안내 변경과 분리한다. SUMMARY는 C-5의 지시와 세대 변경을 묶는다. 각 담당은 분리 가능한 변경 구간을 인계한다. 통합 담당이 저장소 밖 임시 소스 사본에 채택본과 후보 하나만 적용해 C-3 → C-2 → C-4 → C-5 순으로 같은 시험을 실행한다. 산출물에는 질문별 성공 여부와 묶음별 분자·분모를 남긴다. 탈락 후보는 제품·상수·전용 시험과 계약의 해당 약속에서 제거하고 다음 후보를 재측정한다. 계약 정정도 승인 절 안에서 계약 전용 커밋으로 분리한다. 최종 통합본을 다시 측정한다. 고정 유의어는 합성 자료에서의 검색 효과만 보여 주며 실제 요약 품질은 미확인으로 보고한다.
