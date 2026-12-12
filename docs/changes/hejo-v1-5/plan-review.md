# hejo-v1-5 계획 검증 기록

## 1회차 (2026-12-12)

- 검토 대상 계획 지문: `124879a2be1b4cc5122e473e2f525f47d9ce014f0c1ec0e3498a4fc521789181`(계획 문서 커밋 `b28fb24c079b229f8eb936653003ac67f0df17a0`).
- 판정: **BLOCKED**, 차단 3건.

| ID | 지적 요지 | 처분 | 이유와 반영 |
| --- | --- | --- | --- |
| R1 | 승인 범위는 Conduit 받은편지함 조사인데 계획은 HEJO 연결부 교체를 위임한다. 받은편지함 코드 경로·용도·HEJO 적용 가능성의 산출물과 수락 기준이 없다 | **일부 수용, 일부 반박** | **수용(산출물·AC):** 첫 요청의 조사 결과를 저장소 문서 [conduit-inbox.md](conduit-inbox.md)로 남겼다. 출처 저장소·커밋, 코드 경로, 용도, jino와 `v1.0.2` 기준 적용 가능성을 담았고 `v1.0.2`의 `inbox.list`·`inbox.read`가 `authority`임을 새로 확인했다. 수락 기준은 [spec.md](spec.md) REQ-HV15-08이다. 계획 담당 산출물이라 구현 위임은 없다. **반박(범위):** 같은 대화에서 사용자가 범위를 두 번 넓혔고(Hermes 최신 업데이트 영향 확인 → "근본적인 해결방법을 찾아서 구현"), 질문 도구로 4건을 결정한 뒤 "구현시작하자"로 승인했다. 호스트 지시도 "충돌하면 최신 사용자 지시를 우선"하라고 한다. 승인 범위 칸이 첫 요청만 담는 것은 호스트 기록의 한계다. 근거를 [spec.md](spec.md) 0절과 [handoff.md](handoff.md) 머리에 적었다 |
| R2 | T0의 `contract:` 커밋에 계약·예시만 들어가도록 검사기·지침·아키텍처·선언 파일 변경과 커밋 경계를 명시해야 한다 | **수용** | handoff.md 9절 T0을 셋으로 나눴다. T0a는 `docs/api-contract.md`·`docs/api-examples/`만 담은 `contract:` 커밋이다. 기존 `check-examples.py`로 통과하며, 그 검사기는 `/health` 예시에서 `schema_version == 3`만 보므로(`scripts/check-examples.py:684-689`) 추가 필드로 실패하지 않는다. T0b는 AGENTS.md·ARCHITECTURE·`hermes_surface.json`의 별도 커밋, T0c는 `check-examples.py` 보강의 별도 `chore(checks):` 커밋이다. T8 보고에 계약 커밋의 `git show --stat`을 적게 했다. 계약 변경 절차 2단계(사용자 승인)의 근거는 handoff.md 11절 |
| R3 | 지원 버전을 기록할 README가 HV15 소유 파일에 없다 | **수용** | 소유 파일에 루트 `README.md`를 더했다(`plugin/README.md`는 이미 `plugin/` 안에 있다). T7b(루트 README '요구 사항' 절, `plugin/README.md`의 옛 v0.21.5 기준 정리)를 handoff.md 9절에, 같은 요구를 spec.md NFR-HV15-01에 넣었다 |
