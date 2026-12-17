# CLAUDE-MEM-1 구현 계획

## 0. 기준
2026-12-17 · hejo/v1 · aecc7442528bcde3a59c5b1f6a6e3b684a859aea · 설계 v2 (1차 검토 보완) · 병렬개발. 호스트 작업 9ee6e3ab-a759-4296-a949-4717b3e3f152의 승인 범위 1~11절을 적용한다. 3절 계약 변경 승인됨. 시작 지시 전에는 계획만 작성한다.

## 1. 원본
[프로젝트 지침](../../../AGENTS.md), [공항 구조 3~7절](../../ARCHITECTURE.md), [계약 1.9.1·5·6·9.7·10절](../../api-contract.md), [예시](../../api-examples/plugin/). 이번 명세와 시험 계획은 이 문서에 합친다. 별도 ADR 없음.

## 2. 요구
일반 질문에서 헤드가 연결한 Claude Code 장기 기억을 자동 참고하고 직접 더 찾아 읽는다. 직원은 헤드가 선택한 항목만 받는다. 앱에서 연결과 읽기 전용 조회를 제공한다. 수락 기준은 8절의 AC 번호로 추적한다. 과거 대화 전문, Claude 웹 기억, MCP, Hermes 공급자와 본체 수정은 제외한다.

## 3. 계약
T1에서 docs/api-contract.md의 1.9.1·5·6·9.7·10절 및 공통 커서 규칙의 적용 범위와 승인된 예시 9개만 변경한다. 폴더와 기억 ID는 경로 및 파일 전체 경로 SHA-256 앞 12자에 각각 cf_, cm_를 붙인다. /head/claude-memory GET·PUT, POST discover, GET items·items/{id}를 추가한다. 설정은 헤드 미지정도 허용한다. revision 불일치는 기존 PUT /head와 같은 409 revision_conflict와 현재 revision을 돌려준다. 유효성 오류와 미발견은 승인 명세의 invalid, not_found를 따른다. 폴더 선택과 활성화는 사용자만 한다. 본문 없는 목록은 modified_at 내림차순, id 오름차순이다. 기존 API는 그대로 둔다.
T1의 6절과 공통 커서 설명에 이 목록만의 예외를 적는다. cursor 생략 시 위치 0, 명시 시 ASCII 숫자 한 자리 이상으로 표현한 0 이상의 십진 위치 문자열이다. 빈 값·부호·공백·비숫자는 400 invalid_cursor다. 필터와 정렬 후 위치가 끝 이상이면 빈 목록, 다음 위치가 없으면 next_cursor는 null이다. TTL·DB epoch 만료 및 410은 없다. 앱은 응답 값을 그대로 쓰고 필터 변경·새로고침 때 처음부터 조회한다. 파일 변경에 따라 페이지 사이에 중복·누락이 가능하다.

T1 계약 1.9.1절에 다음 검색 결합 규칙도 명시한다. hejo_head의 action은 유지한다. 연결 활성 시 search에 source를 붙이고 kind 필터와 전체 limit을 지킨다. 양쪽 결과가 있으면 각 출처 순위를 유지하며 HEJO부터 교대로 채운다. read는 가린 본문 6000자 이내, forget과 note.replaces는 지정 문구로 거절한다. 한쪽이 소진되면 나머지로 채운다. T1 계약 9.7절에 명시할 꺼짐은 AC-05 우선으로 기존 안내와 검색 출력 그대로다. 안내 세대 3, 활성 폴더 수가 0과 양수 사이에서 바뀌면 양방향 모두 안내 표시를 지우고 다음 턴에 해당 상태의 안내 재발송, 저장마다 모든 세션 목차를 초기화한다. HEJO 금융·범위·정리·재구축·도구 신원 확인은 유지한다.

## 4. 소유와 흐름
공용 칸은 코드·가상 예시·시험·문서다. 개인 칸의 파일은 Claude 단독 소유·쓰기이며 수명도 Claude가 정한다. head/claude_memory.py만 디스크를 읽는다. head/memory_store.py만 meta.head_claude_memory의 revision과 폴더 경로·활성값을 트랜잭션으로 저장하고 세션 표시를 관리한다. 설정은 변경·제거까지 유지한다. 새 표 없음. 앱은 HejoCore PluginClient로만 호출하고 응답을 메모리에만 둔다. 설정 변경·연결 해제 시 이전 조회 결과를 버린다. T7의 ARCHITECTURE 5절 표에 설치 시 기본 미연결, 갱신 시 설정 보존, 앱·플러그인 제거 후에도 DB가 남는 동안 meta.head_claude_memory 보존을 적는다. DB 삭제는 사용자만 하고 HEJO는 설치·갱신·제거 또는 연결 해제 때 Claude 폴더를 삭제하지 않는다.

Head가 공유하는 읽기 서비스는 types.ClaudeMemoryP의 folders, items, get, search, changed_after, discover를 제공한다. 자료형 ClaudeMemory와 서비스 ClaudeMemoryReader를 분리한다. is_claude_id 한 곳에서 식별한다. 표준 라이브러리로 승인 4.2절의 머리말과 대체값을 읽고 screen.mask 후 잘라 쓴다. tokenize 일치 수, 수정 최신순, id 순으로 검색한다. 기본 두 뿌리와 사용자 지정 뿌리를 지원한다. 후보 탐색은 연결을 만들지 않는다. 폴더 최대 8개, 절대 경로 1024자 이내, 정규화한 중복·비디렉터리·Hermes 홈 내부를 거부한다. 읽을 때도 경계를 재검사하고 디렉터리 기준으로 링크를 따라가지 않고 열어 일반 파일인지 확인한다. 직속 UTF-8 .md 중 MEMORY.md 제외, 64 KiB 이하, 최신 300개. 실패는 상태나 건너뜀으로 격리하고 개인 경로·내용을 로그에 쓰지 않는다. 파일 키는 경로·mtime_ns·크기, 목록은 주입 시계 30초, 설정 변경과 프로세스 종료 때 폐기한다.

## 5. 기존 경로 판정
Recall.plan에서 안내 → HEJO 목차 → 클로드 목차 → HEJO 관련 → 클로드 관련 순으로 조립한다. 승인 문구와 유형명, 참고 표시, 목차 2000자와 초과 안내, 관련 3건·합계 1200자·건당 본문 400자, 6턴 중복 제한을 지킨다. engine의 started 이후에만 commit한다. RecallPlan.claude_ids는 반복 방지에만 합치고 touch는 기존 ID에만 적용한다. 현재 commit은 목차가 없어도 이전 시각을 전진시킨다. 캐시 재사용 중 파일 수정 누락을 막기 위해 클로드 쪽 마지막 성공 스캔 기준을 세션별로 구분한다. 기존 HEJO 시각은 유지하고 별도 기준은 메모리에만 두며 유실되면 전체 재확인한다. 실패나 설정 변경 전 계획으로 새 기준을 덮지 않는다.

Connector._brief → Head → service의 messages.head_brief 저장 경로를 유지한다. 클로드 선택이 있을 때만 기존 브리핑과 검증한 cm_ ID 배열을 내부 버전 형식으로 저장한다. 일반 텍스트와 명확히 구분하고 사용자 본문을 참조로 해석하지 않는다. Head.delivery_block에서 대상 전달 직전 활성 상태·파일 존재를 다시 확인하고 가린 참고 내용을 합친다. 삭제·해제·읽기 실패 시 해당 항목만 제외한다. 대신 전달 머리와 인용을 보존하고 전체 2000자 제한을 적용한다. 원문 복제 방식은 재구축과 저장 금지에 충돌해 제외했다.
T1 계약 9.7절 4번의 재시도 의미를 변경한다. 기존 HEJO 브리핑은 그대로 재사용하고 클로드 부분만 최초 전달과 재시도마다 같은 ID로 현재 파일을 확인한다. 변경 시 새 내용을 가려 쓰고 원본이 없거나 연결이 꺼졌으면 제외한다. 동일한 최종 본문은 보장하지 않는다. 10절 messages.head_brief TEXT는 기존 NULL·평문을 유지하며 클로드 참조가 있는 경우에만 버전 표시가 있는 내부 JSON으로 기존 브리핑과 ID 배열을 담는다. 클로드 설명·본문·경로는 넣지 않는다. 잘못된 내부 형식은 그대로 노출하지 않는다. 열 추가나 이관은 없다.

## 6. 위험과 복구
개인정보, 경로 접근, 설정 경쟁으로 고위험이다. T1·T2·T5의 파일·DB·계약 검사는 수준 3, T3·T4·T6·T7의 격리된 가짜 러너·앱 서비스 통합은 수준 2와 실제 모듈 시험 수준 3을 구분한다. 유출·오전달·원본 변형·기존 동작 회귀 시 배포를 중단한다. 연결을 끄고 미전달 참조가 이전 코드에서 그대로 표시되지 않도록 호환 처리를 확인한 뒤 구현과 계약을 역순 복구한다. 원본 파일은 건드리지 않는다. 자체 점검과 구현 미참여 다른 모델의 최종 검증을 구분한다.

## 7. 변경 성격
기능 추가다. 비활성 상태의 블록·도구 직렬화 결과를 기존 경로와 직접 비교한다. 기존 시험을 완화하지 않는다. 안내 문구만 바뀌어 수정이 필요하면 따로 보고한다.

## 8. 시험
기대값은 승인 범위 3~5절이다. 아래 Python 시험은 plugin/tests/head 기준이다.

| AC | 시험 | 관찰할 결과 |
|---|---|---|
| 01·02·12 | test_claude_memory.py | 머리말·대체값, 잘못된 인코딩·용량·링크·경계·301번째 제외, 전후 파일 목록·바이트·mtime 동일, 정리·재구축 뒤 복제 없음 |
| 03 | 위 시험 및 test_recall.py, test_tool.py, test_claude_api.py | 가상 비밀값이 출력마다 [가림] 처리됨 |
| 04·14 | test_claude_api.py, ../test_contract_examples.py | 경로 거부 조건별 오류, 동시 revision 충돌, 전 세션 초기화, 다섯 경로·9개 예시·페이지 경계·잘못된 cursor·만료 없음 일치 |
| 05~09 | test_recall.py, test_acceptance_head.py | 꺼짐 동일, 첫 목차와 변경 한 번, 캐시 사이 수정, 수락 전 재시도, 반복 제한, 직원·미지정 제외, 권한 오류 격리 |
| 10·11 | test_tool.py, test_connect.py, test_acceptance_head.py | 교대 순서·전체 limit·한쪽 소진·검색·읽기·변경 거부, 질문부터 선택 위임까지, 저장 행에 원문 없음, 재시도 전 파일 수정 및 기존 평문 호환·재시작·해제·삭제·혼합 전달과 길이 확인 |
| 13 | HejoCoreTests 및 HejoAppTests | 기존 가짜 구현 빌드와 새 대역 호출 확인, 설정 후보·상태·PUT·충돌, 목록·상세 읽기만 가능, 폴더 해제 뒤 잔상 없음 |

명세 작성, 신규 시험 작성·실행·독립 검토 전이다. 임시 HOME·HERMES_HOME·CLAUDE_CONFIG_DIR과 가상 자료만 쓰고 종료 시 임시 공간을 정리한다. 실제 Claude·Hermes·키체인·호스트 웹앱·hermes 명령 금지. 커밋마다 bash scripts/check-private.sh, 계약과 최종에 python3 -I scripts/check-examples.py, 최종에 uv run --directory plugin --with pytest python -m pytest -q -rs tests 및 두 Swift 패키지에서 swift test를 실행한다. 검사별 종료 코드와 변경본·가린 로그를 남긴다. 공개 푸시 전 개인정보 이력 검사도 수행한다.

## 9. 분할
병렬 갈래 있음. T1은 통합 담당이 검사 두 개 통과 후 contract: 커밋한다. T2~T5는 SERVER 한 갈래에서 읽기 → 주입 → 도구·전달 → API 순으로 진행한다. types.py와 Head 조립 변경을 한 곳에서 검증한다. T5 뒤 통합 담당이 HejoCore의 ClaudeMemoryModels.swift와 ClaudeMemoryClient.swift에 다섯 호출을 고정한다. T6 SETTINGS와 VIEW는 이를 병행 소비한다. SETTINGS는 SettingsAdapters와 SettingsServerAPI를 거쳐 관제실 폴더 관리를, VIEW는 HeadMemoryService를 거쳐 헤드 기억 패널 안의 읽기 전용 목록·상세를 맡는다. 통합 담당은 T7에서 전체 흐름 시험과 구조 문서, 통합 검증, 구현 커밋을 맡는다. 세부 파일은 같은 계획의 branches와 sharedFiles에 고정한다. 기존 Vault 작업, Hermes 표면, 확정 시안, hejo-v1 인계·브레인스토밍 문서는 제외한다.
B2 호환 방식은 기본 구현 확장으로 고정한다. SETTINGS는 SettingsServerAPI.swift에 조회·저장·탐색 요구와 기존 headUnavailable을 던지는 기본 구현을 함께 두고 SettingsAdapters.swift에서 실제 클라이언트에 위임한다. VIEW는 HeadMemoryModel.swift의 HeadMemoryService에 설정 조회·목록·상세 요구와 미지원 오류를 던지는 기본 구현을 두고 PluginClient의 실제 구현을 연결한다. 공통 설정 조회는 동일 서명으로 구현하고 실제 클라이언트 호출이 기본 구현에 빠지지 않는지 확인한다. 기존 SettingsTestSupport.swift와 HeadMemoryModelTests.swift는 수정하지 않는다. 두 신규 시험 파일에 각각 전용 대역을 두고 기존 시험 전체도 빌드·실행한다.

## 10. 가정과 게이트
G1 앱 위치와 G2 브리핑은 코드 확인. 인계 G3에서 기존 api_ops.py는 offset을 사용한다. 새 목록만 승인된 cursor와 next_cursor를 쓰고 limit은 공통 1~100, 기본 30이다. 새 위치는 0부터의 십진 문자열, 끝은 null로 계약에 명시하는 설계안이다. 기존 cursor 규칙이 있다고 가정하지 않는다. 기준 커밋 일치. 현재 다른 작업이 scripts/hermes/check-compat.sh를 수정 중이고 Vault 미추적 파일이 있다. 구현은 기준 커밋에서 분리한 전용 Git worktree에서만 진행한다. 계획 문서 두 개만 명시적으로 옮기고 원 작업 폴더의 인덱스·변경은 건드리지 않는다. 계약과 구현 커밋 각각에서 파일을 명시해 스테이징하고 git diff --cached --name-only와 커밋 후 git show --name-only로 허용 목록과 대조한다. 타 작업 파일이 섞이면 진행을 중단하고 분리한다. hejo/v1에 통합하기 전 동시 작업 종료와 기준 변경을 다시 확인한다. 1차 사전 검토 BLOCKED의 보완본으로 재검토 대기 중이다.

## 11. 승인
호스트의 최신 승인에 따라 읽기 전용 보기를 포함한다. 계약과 구현 커밋을 나눈다. 푸시는 직접 실행하지 않으며 화면 승인을 기다린다.
