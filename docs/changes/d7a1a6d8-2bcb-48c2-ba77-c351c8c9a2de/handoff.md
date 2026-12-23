# [설계 인계: d7a1a6d8 / 승인 반복 줄이기와 헤드 전달]

0. 기준: base_commit `162eb7858957f62ade003aa921195a0ebeb81680` / spec·design 판 2 / 2026-12-24 / 사용자 결정 완료, 계획 검증 1회차 BLOCKED 보완 / 진행 방식 병렬개발
1. 공식 문서: [명세](spec.md), [설계](design.md), [계획 검증 기록](plan-review.md), `docs/api-contract.md`, `docs/ARCHITECTURE.md`
2. 요구와 수락 기준: spec 4절 REQ-01~06
3. 유지할 계약: 기존 `choices`·`choice` 값과 이벤트 모양, '이 주제에서 항상', 결제 차단, 한 번만 허락 규칙, 옛 앱·웹앱의 동작, 스키마 번호 4, 승인은 사용자만
4. 책임 소유: 직원 허용은 `agent_grants.py`, 문구 판정은 `approval_text.py`, 답할 주제는 HejoCore `Pending`, 헤드의 대기 읽기는 `head/memory_store.py`. 허락 요청 → 결제 판정 → 주제·직원 허용 확인 → 자동 `once` 또는 카드
5. 기존 경로 판정: design 3절
6. 위험도: 고위험(권한, 저장 구조). 롤백은 design 4절. 필요한 증거 수준: 커밋 전 1·2, 완료 판정 전 4(design 7절). 커밋 시점 판정은 부분 완료 · 자체 점검이며, 다른 모델의 최종 검증과 실물 확인이 남는다
7. 변경 성격: 의미 변경. 유지할 동작은 기존 시험으로 견준다
8. 수락 시험: design 6절. 명세만 있고 작성·실행 전
9. 작업 범위·갈래: design 5절. 작업 폴더는 기존 worktree 모음 아래 `approval-delivery`, 브랜치 `hejo/approval-delivery`(origin/main에서). 금지: 웹앱 파일, VERSION, `docs/changes/hejo-v1/`, 확정 시안, Hermes 본체, 직접 푸시
10. 미확정: 없음. `hejo/webapp-light`가 `docs/api-contract.md`를 함께 고치고 있어 나중에 합치는 쪽이 충돌을 풀어야 한다
11. 사용자 확인: 2026-12-24 질문 도구로 네 가지 결정(spec 2절)
