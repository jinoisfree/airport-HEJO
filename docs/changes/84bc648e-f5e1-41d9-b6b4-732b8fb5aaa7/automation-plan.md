# Claude 내보내기 예약 확인

사용자가 추가로 승인한 Hermes Cron과 기존 Mail 연결의 재사용 범위를 정리한다. 기준 커밋은 `ef9b03069dcfaef4a47f89d56d809d75cfc28068`이다. 1차 [제품 계획](implementation-plan.md)의 P8을 확장한다. 기존 Recall v1과 기존 사용자 참여 판정은 유지한다.

## 동작과 권한

- 서버 Mac의 관리자가 HEJO 플러그인과 같은 프로필·절대 경로의 `HERMES_HOME`으로 배포 도구 `python3 -I scripts/hermes/recall-cron/manage.py install`을 실행하면 [Hermes 예약 기능](https://hermes-agent.nousresearch.com/docs/user-guide/features/cron/)에 10분 간격 스크립트를 등록한다. 해제 명령은 `python3 -I scripts/hermes/recall-cron/manage.py uninstall`이다. 설치와 제거는 별도 운영 작업이다. 앱이나 플러그인이 Hermes 내부 모듈을 불러오거나 예약 DB를 수정하지 않는다.
- Hermes 예약 실행기가 실행 중이어야 한다. 스크립트는 매번 승인된 시간 안에서 한 번의 확인 신호만 쓴다. 모델·메일·브라우저를 호출하지 않고 표준 출력에 자료를 싣지 않는다. CLI 목록 형식, 동명 작업, 기존 파일이 예상과 다르면 작업을 중단한다.
- HEJO 관제실의 승인한 대화 기억에서 직접 확인 또는 서버 Mac의 Hermes Cron 중 하나를 선택한다. 직접 확인은 기존처럼 이 Mac에서 1분 간격으로 사용한다. 예약은 헤드 모델 사용을 승인한 Claude 앱 출처를 선택하고 외장 SSD의 `$HERMES_HOME/hejo_app/recall` 폴더를 확인한 뒤 Mail 계정과 메일함을 지정한다. 내보내기를 요청하기 전에 감지를 시작한다. 최대 24시간이며 화면을 닫고 계속하려면 해당 옵션을 켜고 앱을 실행해 둔다.
- 앱은 예약 신호가 왔을 때만 서버 권한을 확인하고 Mail에서 제목·발신 도메인 등 메타데이터를 확인한다. 시작·준비 후보는 Mac 알림으로 전달한다. 헤드는 관련 상태를 묻는 다음 대화에서만 현재 권한에 따라 안내한다. 별도 직원 대화나 자동 모델 메시지를 생성하지 않는다. 새 신호가 없으면 메일함을 읽지 않는다.
- 앱이 남기는 파일은 예약 식별자와 만료 시각을 담은 `cron-request.json`, 마지막 신호의 식별자와 시각을 담은 `cron-tick.json`, 출처·기기 별칭, 승인 판, 후보 종류, 발송 시각, 메시지 ID 해시 및 예약 식별자만 담은 `mail-event.json`이다. 디렉터리는 0700, 파일은 0600이다. 정상 중지 시 해당 예약의 신호를 정리한다. 비정상 종료나 디스크 분리 시 남은 신호는 만료·예약 교체 후 재사용할 수 없다. 백업 대상에서 제외한다.
- Mail 후보에는 신뢰할 수 있는 요청 연결과 발신 인증이 없다. 메일에서 링크나 코드를 추출하지 않는다. [Anthropic 개인 약관](https://www.anthropic.com/legal/consumer-terms)의 자동 접근 명시 허용, Ego Lite 임시 파일의 SSD 배치, 리디렉션 차단과 사용자 참여 자료 확인을 모두 입증하기 전까지 운영 다운로드를 끈다. 앱의 검증된 다운로드 수신 코드는 합성 시험에만 연결한다. 현재는 사용자가 내려받은 자료를 ‘새 내보내기 선택’으로 승인한다.

## 요구와 시험

| 갈래 | 수락 기준 | 시험 |
|---|---|---|
| R1 CRON | 모델 없는 단일 예약, 비활성·만료 시 신호 없음, 동명 충돌 보존 | test_recall_cron.py |
| R2 MAIL | 중복과 지연 도착 처리, 확인 신호 전 메일 조회 없음, 철회 즉시 중지 | RecallMailTests |
| R3 EGO | 승인·발신 검증·임시 SSD·로그인 검사와 중복 방지, 수신 후 승인 재검사 | RecallEgoDownloadTests, RecallBridgeTests |
| R4 FLOW | 메일 자체로 반영 성공 불가, 다른 기기·판·만료·위조 차단 | test_recall_export_flow.py |
| R5 NOTICE | 헤드의 관련 질문에만 고정 문구 제공, 원문 전달 없음 | test_recall_notice.py, test_recall_automation_integration.py |
| R6 UI | 방식 하나만 선택, 기기와 권한 확인, 세션 교체와 취소 시 정리 | RecallScheduleTests, RecallBridgeTests |

개인자료 및 예약 권한을 다루는 고위험 변경이다. 임시 환경의 단위·통합 시험으로 판정한다. 실제 계정과 기기의 검증은 수행하지 않는다. 장애 시 앱에서 예약을 해제하고 전용 작업만 제거한 뒤 수동 가져오기를 사용한다. 실제 운영 전에는 컴퓨터 재시작, 권한 재확인, 메일함 분류 및 실물 SSD 분리 상황을 별도 동의하에 점검한다.
