# HEJO 외부 대화 기억 설계 기준 v2

기준은 hejo/v1의 f90a7bc1eb695ccc77b0063357bd5d4bddb95948이다. 목표는 헤드가 질문에 필요한 과거 발언과 최신 결정을 근거와 함께 찾아 주는 것이다. 현재 산출물은 이 폴더의 조사·설계와 향후 구현 계획뿐이다.

## 범위와 조사 경계

각 배정에 아래 제한을 그대로 포함한다.

- 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 제품, 설정, 계약, 예제, 다른 갈래 파일을 수정하지 않는다.
- 공개 공식 문서, 저장소의 제품 소스·계약·형식 설명, 합성 사례 및 이미 비식별 처리된 조사 결론만 사용한다. 실제 Claude 대화·기억, Paseo 기록, 메일, 브라우저 자료, 인증 정보, 키체인과 개인 저장소에는 접근하지 않는다. 파일명·메타데이터 열거도 금지한다.
- Ego Lite 실행, 브라우저 자동화, 메일 조회, MacBook·SSD·iCloud 실측, Hermes 실행과 개인 홈 조회를 금지한다. 인증 우회와 쿠키 추출을 설계하지 않는다. 개인 경로·계정·주소·대화·링크 토큰을 문서와 로그에 남기지 않는다.
- 현재 기본 정책은 Paseo·자동화·출처 불명·혼합 기억을 본문 열기 전 제외한다. 사용자 참여 Paseo 대화를 포함하자는 후속 결정은 보존하되 실제 허용 범위는 미확정이다. 포함안은 별도 승인 후에만 적용하고 내부 에이전트 기록까지 확대하지 않는다. 기존 해제 폴더를 다시 연결하지 않는다.

## 공통 규칙

계획 담당이 이 명세와 acceptance.md를 소유한다. 모든 갈래가 같은 기준에서 독립적으로 작성하며 충돌은 통합 담당에게 보고한다. CORE의 산출물은 선행 입력이 아니다.

- 출처는 HEJO, Claude 앱 계정 내보내기, Claude Code 직접 세션, 기존 연결 기억, 제외 대상으로 분류한다. 기기는 출처의 속성이다. 원문·선호·결정·작업 근거는 자료 종류로 구분한다. 외부 원본은 읽기 전용이다.
- 논리 키는 출처 영역과 원본 대화 ID, 분기 ID, 메시지 ID의 조합이다. 원본 영역은 계정 또는 독립 저장소 단위로 구분한다. 기기 이동 시 같은 원본임이 입증될 때만 연결한다. 발화 시각·수정 시각·수집 시각을 구분한다. 신원이나 판본을 판별할 수 없으면 자동 병합과 덮어쓰기를 보류한다.
- 읽기 전 출처 확인 → 자료 검증 → 변경분 준비 → 일괄 반영 → 검색 공개 순서다. 동일 판본은 무시하고 부분 수신이나 실패로 삭제를 추론하지 않는다. 확인된 삭제·철회는 검색과 파생 자료에서 즉시 차단한다. 접근 권한이 불명확하면 기존 자료도 노출하지 않는다. 복원 후에도 제외 상태를 먼저 적용한다.
- 서버에 설치된 HEJO가 관리한다. 서버 연결 SSD 영구 저장, 일요일 03시 갱신과 채팅 즉시 갱신, 최신 기록 확인, 재연결 처리, SSD 7일·암호화 iCloud 주간 2개와 월간 12개월 보존은 설계 요구다. 무결성과 업로드를 확인한 뒤에만 보존 기간이 지난 자동 백업을 정리한다.
- 실제 형식·반복 다운로드 허용·기기별 환경·SSD 배치·복원은 미확인이다. 저장·색인·임베딩·모델 전송은 위치, 삭제, 전송량과 한계를 설명한 뒤 승인받는다. 계약 변경은 별도 승인과 계약 전용 커밋이 선행한다.

## 조사 대응표

각 행은 해당 갈래 문서에 공식 문서 직접 URL 또는 기준 커밋의 저장소 상대 경로와 줄 번호, 확인한 사실, 남은 한계, 사용자 영향을 함께 적는다. 공식 명시나 직접 확인한 동작까지만 ‘확인’, 추론·환경 의존·근거 부재는 ‘미확인’, 신규 동작은 ‘제안’으로 표시한다. 기존 비공개 관찰은 재검증하지 않고 근거의 한계를 명시한다.

| 조사 | 책임 | 출발 근거 |
|---|---|---|
| Q1 앱 과거 대화 접근 | APP | [공식 내보내기](https://support.claude.com/en/articles/9450526-export-your-claude-data) |
| Q2 API·내보내기·연결 권한 | APP | [계정 연결](https://support.claude.com/en/articles/19079089-use-your-claude-account-to-sign-in-to-other-apps), [조직 API](https://platform.claude.com/docs/en/manage-claude/compliance-api) |
| Q3 자체 기억·검색의 외부 활용 | APP | [기억과 검색](https://support.claude.com/en/articles/11817273-use-claude-s-chat-search-and-memory-to-build-on-previous-context) |
| Q4 Code 저장 구조 | CODE | [세션](https://code.claude.com/docs/en/sessions), plugin/hejo_app/head/claude_memory.py:279 |
| Q5 직접·Paseo 구분 | CODE | [세션 저장 위치](https://code.claude.com/docs/en/sessions), 공유 경로만으로 입증 불가 |
| Q6 원문 열기 전 판정 | CODE·APP | plugin/hejo_app/head/claude_memory.py:189, [공식 내보내기](https://support.claude.com/en/articles/9450526-export-your-claude-data) |
| Q7 신규 자동 반영 | SYNC·APP | [이용 조건](https://www.anthropic.com/legal/consumer-terms), [세션](https://code.claude.com/docs/en/sessions) |
| Q8 수정·삭제 반영 | CORE·SYNC | [세션 수명](https://code.claude.com/docs/en/sessions), [내보내기](https://support.claude.com/en/articles/9450526-export-your-claude-data) |

## 보고 대응표

| 사용자 보고 | 갈래 및 문서 |
|---|---|
| ① 가능·불가·미확인 | APP claude-app.md, CODE claude-code.md |
| ② 앱·Code 연결 | APP claude-app.md, CODE claude-code.md, SYNC synchronization.md |
| ③ Paseo 사전 제외 | CODE claude-code.md, PRIV privacy-contract.md |
| ④ 추천 구조와 대안 비교 | CORE source-model.md, 통합 design.md |
| ⑤ 사용 과정과 수동 단계 | UI interface.md, SYNC synchronization.md |
| ⑥ 개인 자료 저장·삭제·전송 | STORE storage-recovery.md, PRIV privacy-contract.md |
| ⑦ 기존 경로 유지·통합·교체·제거 판정 | HEAD head-recall.md, UI interface.md, 통합 design.md |
| ⑧ 구현 순서·수락 기준 | 계획 담당 acceptance.md, handoff.md |
| ⑨ 계약 변경 항목 | PRIV privacy-contract.md |

통합 후 응답에 ①~⑨를 쉬운 한국어로 직접 보고한다. 현재 문서 변경은 경미하며 각 갈래의 요구 증거는 수준 1의 소스·문서 대조다. 문서 커밋만 되돌려 복구한다. 향후 제품 단계는 개인정보·저장 구조·권한·삭제를 다루는 고위험이다. 별도 승인, 계약 검토, 합성 시험 2, 실제 실행 3, 장치 복원 관측 4의 필요 범위와 중단·복구 조건을 handoff.md에 구분한다.
