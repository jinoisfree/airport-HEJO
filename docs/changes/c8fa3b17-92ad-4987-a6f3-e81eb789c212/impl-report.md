# 주제 우클릭 영구 삭제 구현 및 자체 점검

## 작업 기준

1. [승인 설계와 수락 기준](handoff.md) REQ-C8FA-01, [계획 검증 3회차](plan-review.md) APPROVED. 기준 커밋은 `d5dbd0b1e5260f7afbca7d47b33e2277feacb2b1`이다. 병렬개발이며 영구 삭제와 동시성 때문에 고위험이다. 필요한 증거는 빌드 1, 대역 통합 2, 격리 실행 3이다.
2. 승인 범위를 구현했다. 현 단계는 병렬개발 자체 점검이며 구현 후 독립 검증이 없다. 고위험 변경의 최종 판정 상한은 부분 완료다. 푸시는 별도 사용자 승인을 거친다.
3. 앱은 우클릭 시 주제·작업과 연결을 고정하고 명시적 확인 뒤 HejoCore를 호출한다. 서버의 `topic_delete.py`가 두 삭제 입구를 한 트랜잭션으로 모으며, 개발실은 `JobService`가 생성 요청과 작업을 잠그고 `policy.authorize`에서 권한과 실제 상태를 확인한다. 대기 중인 작업 스레드는 DB 연결을 닫은 채 이벤트 루프의 커밋과 첨부 정리가 끝날 때까지 잠금을 유지한다.
4. `PluginClient`에 두 삭제 메서드와 결과 검사를 추가했다. `TopicDeleteConfirmation`과 `TopicDeletionNotice`가 일반 목록·머리글과 금융·개발실 공통 목록을 연결한다. `TerminalModel`과 `StudioWorkspaceModel`이 삭제된 ID의 늦은 응답을 걸러낸다. 서버는 시작 요청·고객 메시지·개발실 생성에 대한 재전송 방지 기록과 수명을 [구조 문서](../../ARCHITECTURE.md)에 명시했다. 보관과 프로젝트 삭제 경로는 그대로 유지했다.
5. 사용자 승인 범위와 계약은 유지했다. 통합 중 최초 파일 배정 밖에서 기존 소유자 여섯 곳을 수정했다. `natural_control.py`에서 대기 중인 설정 변경을 정리하고 `studio/paseo/connector.py`에서 보관된 탭까지 모두 확인한다. `StudioPhotos.swift`는 늦은 사진 응답을 버린다. `InstagramActivity.swift`, `ReplyReadTracker.swift`, `TakeoffTracker.swift`는 해당 주제의 상태만 제거한다. 실서비스에 의존하는 화면 검사 스크립트는 쓰지 않고 격리한 AppKit 창에서 검사했다.
6. 두 서버 입구는 동일한 쓰기 함수를 사용한다. 앱의 창 사이에는 같은 연결 ID를 가진 약한 참조 관찰자만 알림을 받는다. 호환용 기본 메서드는 삭제를 지원하지 않는 클라이언트에서 요청을 거절한다. 임시 구현과 중복 실행 경로는 없다.
7. 기존에는 프로젝트 전체 삭제와 주제 보관이 가능했다. 이제 한 주제를 복구 불가능하게 지울 수 있다. 미해결 고객 카드는 보관할 수 있으나 삭제는 거절하며, 개발실 보관 작업도 안전 확인 후 개별 삭제가 가능하다.

## 8. 시험과 보호 조건

| 수락 시험 | 실제 관측과 시험 위치 |
| --- | --- |
| T1·T2 | HejoApp의 `TopicDeleteMenuTests`에서 일반·고객·관제실·금융과 720포인트 개발실 일반·보관 목록에 우클릭 이벤트를 보냈다. 초안 제외, 동명 행의 ID 고정, 취소 기본값과 두 버튼의 실제 요청 수를 확인했다. |
| T2·T3 | HejoApp `TopicDeletionTests`, `ControlInventoryTests`, `FinanceLeadChatTests`, `StudioWorkspaceDeletionTests`에서 서버·담당 교체, 양쪽 창의 중복 실행, 현재·다른·마지막 주제, 검색·필터, 초안과 늦은 목록·메시지·이벤트를 확인했다. 삭제 후 갱신 중 새로 만든 작업도 유지한다. |
| T4 | `test_topic_delete.py`, `test_customer_topic_delete.py`와 HejoCore·HejoApp `TopicDeletionTests`에서 전달·승인·질문·위임·고객 카드 대기, 잘못된 응답, 미지원 서버와 응답 유실을 확인했다. 실패 후 삭제 재전송 없이 동일 ID의 존재를 확인한다. |
| T5 | `test_topic_delete.py`에서 주제와 첨부, 기억·커서, 출발·예약과 별도 보관한 헤드 파일·금융 장부·다른 주제를 DB 및 파일로 대조했다. 트랜잭션 실패 시 모두 남고, 커밋 후 파일 삭제 실패는 다음 고아 파일 정리에서 처리된다. Hermes 원본 삭제 호출은 없었다. |
| T5 고객 | `test_customer_topic_delete.py`에서 삭제 직후·재시작·재연결과 읽기 중 삭제를 재현했다. 가져온 UID와 행 ID 대체값만 제외하고, 같은 시각 미수집 행과 새 문의는 다음 편명에 한 번씩 반영했다. |
| T6 | `test_topic_delete_integration.py`와 `studio/test_development_archive_tabs.py`에서 대화·팀장·개발 작업, 보관 탭, 허락·푸시·실행·압축 상태, 권한·리비전 오류, 생성과의 경합, 양쪽 입구의 동시 삭제 및 중간 오류를 확인했다. DB 쓰기 후 실패를 주입하면 두 자료와 첨부가 모두 남았다. |
| T7 | 삭제 재전송은 404, 주제 시작은 남은 24시간에 409 topic_deleted, 개발 작업 생성은 409 conflict였다. 새 키는 성공했다. 비슷한 ID 및 본문에만 ID가 있는 이벤트는 유지되고 재생 순번을 재사용하지 않았다. 양쪽 계약 예시 시험을 동기화했다. |
| T8 | `test_topic_delete_integration.py`에서 Recall 보호 유지, 커밋 후 금고 대기열 제거, 이전 승인 거절, 다른 요청 유지와 롤백을 검증했다. |

시험을 삭제하거나 합치지 않았다. 별도 시험 프로세스에서 진행 상태 검사, 이벤트 정리, 고객 UID 표시, 개발실 실제 상태 검사와 금고 요청 제거를 무효화했다. 처음에 조회 시 재검사 덕에 금고 대기열 잔존을 놓쳐 조회 전 관측을 추가했다. 다시 실행했을 때 지정한 19건 모두 실패했다(의도한 종료 1, `mutation-protection-2.log`). 변형은 저장소에 쓰지 않았다.

## 9. 자체 점검 결과

API·DEV·CORE·STATE·UI·APPDEV를 각각 하위 에이전트 한 개에 배정했다. 여섯 갈래 모두 사용자 지정 gpt-6.3-astra, 추론 medium으로 실행했다. 동시 실행 한도에 맞춰 세 갈래가 먼저 시작하고 자리가 비는 대로 나머지 세 갈래가 시작했다. 계약과 공유 경계, 통합 수정, 전체 변경 검토와 실행 확인은 통합 담당이 직접 수행했다.

모든 실행 시험은 임시 HOME·HERMES_HOME을 쓰고 종료 시 정리했다. 로그는 작업 저장소의 `.git/hejo-topic-delete-logs/`에만 둔다. 빌드와 계약 비교는 수준 1, 대역 서버와 모의 세션 연동은 수준 2, SQLite·파일과 macOS의 실제 SwiftUI·AppKit 창 동작은 수준 3이다.

| 위치와 명령 | 결과 | 로그 |
| --- | --- | --- |
| plugin에서 `.venv/bin/python -m pytest -q --tb=short -rs` | 종료 0, 3,257개 통과, 실제 Hermes 조회 2개 생략, Starlette 경고 1건 | plugin-suite-2.log |
| plugin에서 삭제·고객·통합·개발실 보관·계약 예시 다섯 시험 파일을 pytest로 실행 | 종료 0, 88개 통과 | plugin-final-focus.log |
| plugin에서 pytest `--keep-duplicates`로 양쪽 입구 동시 삭제, 생성 재전송 경합, 고객 기록 읽기와 삭제가 겹치는 두 경우를 각각 20회 반복 | 종료 0, 80개 통과 | concurrency-repeat.log |
| HejoCore에서 `swift test -j 4` | 종료 0, 47묶음 300개 통과 | core-suite.log |
| HejoApp에서 `swift test -j 4 --no-parallel` | 종료 0, 최종 263묶음 1,740개 통과, 알려진 문제 2건 포함 | app-all-serial.log |
| HejoApp에서 `swift test -j 4 --filter`로 관련 화면과 모델 시험 | 종료 0, 12묶음 98개 통과 | menu-host-focus-2.log |
| 저장소에서 `python3 -I scripts/check-examples.py` | 종료 0, 계약 예시 365개 | final-examples.log |
| 저장소에서 `bash scripts/check-private.sh --self-test` | 종료 0, 검사기 자체 시험 통과 | final-selftest.log |
| 저장소에서 `bash scripts/check-private.sh` | 종료 0, 문서 결과 정리 전 1,744개 파일 검사 | privacy-preflight.log |

전체 병렬 시험은 변경 전후에 같은 실패가 있었다. 기준 커밋을 임시 폴더에 풀고 같은 Python 가상환경을 연결해 `swift test -j 4`를 실행했다. 기준 1,713개와 최종 빌드 1,740개(`swift test -j 4 --skip-build`) 모두 `ControlInventoryMessageTests.swift` 189·191행에서 활동 51개를 보낸 뒤 20초 안에 오래된 항목이 빠진 것을 확인하지 못해 종료 1이었다. 두 로그의 시험 이름·위치·실패 조건을 대조했다(`baseline-with-runtime.log`, `app-isolated-all.log`). 이 시험은 집중 실행과 최종 순차 실행에서 통과했다. 제한 시간과 판정 조건을 유지했다.

서로 다른 전체 시험을 동시에 실행한 중간 시도는 화면 초기화가 지연돼 기존 활동 목록 시험이 빈 배열을 참조하면서 중단됐다(`app-suite-final.log`, 종료 1). 첫 기준 사본은 가상환경 누락으로 개발실 연동 시험도 실패했다(`baseline-app.log`, 종료 1). 비교에는 가상환경을 연결한 별도 실행을 썼다.

## 남은 경계와 검토 대상

10. 운영 Hermes·Paseo, 실제 키체인·트랙패드와 실사용자 데이터는 시험에 사용하지 않았다. 타 기기의 화면은 다음 목록 조회나 재연결 때 반영된다. 외부 상태를 완전히 확인하지 못하면 삭제를 거절한다. 회수 시 새 삭제를 차단하고 삭제 표시를 유지해야 하며, 코드 복귀로 이미 지운 자료를 복구할 수 없다.
11. 기존 `StudioNavigationTests`가 좁은 창의 전체 너비 초과 두 사례를 알려진 문제로 선언한다. 주제 메뉴는 그 너비에서 별도로 검사했다. Swift 소스 파일명과 경고 본문으로 비교한 컴파일 경고 5종은 기준과 같았다. 기존 링커 검색 경로 경고도 남아 있다.
12. 독립 검토 시 일반·개발실 양방향 삭제의 잠금 수명과 롤백, 이전 연결의 응답 처리, 고객 재수집 방지 표의 수명, 금고 승인 무효화 순서를 중점적으로 확인한다.
13. 대상은 현재 저장소 `hejo/v1`의 계약·예시 전용 커밋 `332627ee6255d697b17bb14f47681de7aba76aab`과 이 문서를 포함하는 후속 구현 커밋이다. 전체 해시와 승인 대상은 작업 흐름의 푸시 대상 기록을 기준으로 한다.
