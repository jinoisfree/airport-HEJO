[설계 인계: TASK-E273-01 / 학습 실측 옵션]

0. 기준: base_commit fb7bd4d3d98743336d3e2deae40a90e5b1f2b103(1회 구현과 실측 보고가 들어 있고, 명세 2판과 판정 2회차를 더한 문서 커밋이 그 위에 있다) / spec 버전 2 / 2026-12-21 / 승인 / 교차개발 · 병렬모델구현

1. 공식 문서: [spec.md](spec.md)(명세와 설계), [brainstorm.md](brainstorm.md)(결정 요약), 저장소 `AGENTS.md`(Hermes 실행 예외), `scripts/hermes/README.md`.

2. 요구와 수락 기준: spec 3절의 REQ-E273-01~06과 AC. 정상은 `--learning` 실행이 다섯 탐침의 관측 키를 모두 한 번씩 내고 `RESULT PASS`로 끝나는 것, 핵심 실패는 값을 정하지 못한 탐침이 `FAIL learning M<n>`을 내는 것이다.

3. 반드시 유지할 기존 계약: `check-compat.sh`의 기존 옵션·단계·보고서 모양, `--learning` 없는 가짜 모델 서버의 응답, `test-check-compat.sh`의 기존 검사. `plugin/`·`apps/`·계약 문서·`hermes_surface.json`은 건드리지 않는다.

4. 책임과 흐름: 실행 순서와 안전 조건은 `check-compat.sh`, 모델 응답 각본은 `fake_model_server.py`, Hermes 안의 관측은 `probe_plugins/`, 시나리오 진행과 판정 줄은 `compat_learning.py`가 맡는다(spec 4절).

5. 기존 경로 판정: 모두 유지. 교체·제거 없음.

6. 위험도: 일반(검사 도구만 변경, 실제 Hermes 실행). 증거 수준: 실제 실행 항목은 3(모델만 대역), 나머지는 2.

7. 변경 성격: 검사 도구에 기능 추가. 제품 동작은 바뀌지 않는다. 비교 방법은 기존 자체 시험의 통과다.

8. 수락 시험: spec 8절. 모두 명세만 있고 코드는 구현 담당이 쓴다. 기대값과 합격 기준은 바꾸지 않는다.

9. 작업 범위·금지·갈래
   - 병렬 갈래: 있음. 네 갈래는 서로의 결과물을 쓰지 않는다(선행 사슬 없음). 갈래 사이의 약속은 spec 5절에 고정했다.
   - 동시 시작은 필수가 아니다. 환경의 동시 실행 한도 안에서 가능한 만큼 함께 돌리고, 남은 갈래는 자리가 나는 대로 시작한다. 한도가 셋이면 DRIVER·FAKE·PROBE를 먼저, SHELL을 그다음에 돌린다(DRIVER가 가장 오래 걸린다). 갈래마다 하위 에이전트 하나를 쓰는 것은 그대로다.

   | 갈래 | 담당 파일 | 난이도 | 완료 조건 |
   | --- | --- | --- | --- |
   | SHELL | `scripts/hermes/check-compat.sh`, `scripts/hermes/test-check-compat.sh`, `scripts/hermes/README.md` | 보통 | spec 5.1절대로 옵션·설정·호출을 잇고 AC-01·AC-02의 자체 시험이 통과 |
   | FAKE | `scripts/hermes/fake_model_server.py`, `scripts/hermes/test_fake_model_learning.py` | 보통 | spec 5.3절의 각본과 기록 필드, `--learning` 없을 때 기존 응답 유지 |
   | PROBE | `scripts/hermes/probe_plugins/` | 보통 | spec 5.2절의 기록 모양으로 세 훅과 기억 제공자를 관측 |
   | DRIVER | `scripts/hermes/compat_learning.py`, `scripts/hermes/test_learning_compat.py` | 어려움 | spec 6절의 다섯 탐침과 5.4절의 판정 줄, 판정 규칙 시험 통과 |

   - 통합(갈래가 끝난 뒤 구현 담당이 직접): 실제 실행, 어긋난 약속의 수정, `impl-report.md`와 `measure-report-v1.0.6.txt` 작성, 커밋.
   - 금지: 제품 코드·계약 문서 변경, 복제한 Hermes 소스 수정, 호스트의 `hermes` 명령과 실제 Hermes 홈·키체인·호스트 서비스 접근, 포트 9119 사용, 관측값을 가정에 맞추는 수정, `git push`.
   - Hermes 소스 읽기는 호스트에 설치된 소스의 읽기만 허용한다(AGENTS.md).

10. 가정·미확정: 후보 Hermes가 자동 복습·압축·스킬 생성을 가짜 모델 각본으로 일으킬 수 있다는 것은 가정이다. 일으키지 못하면 그 탐침을 FAIL로 두고 사유를 보고한다(다른 탐침은 계속한다). 복제본을 고쳐서 일으키지 않는다.

11. 사용자 확인: 실측 방법(스크립트에 옵션 추가)과 범위(실측과 계획 구체화)를 사용자가 정했다.

[인계 전 점검]
- 현재 코드가 base_commit과 호환되는가: 예. 작업 폴더가 깨끗하고 `scripts/hermes/`에 진행 중 변경이 없다.
- G1–G4: 요구·범위·AC 확정(spec 3절), 현황 근거(`check-compat.sh`의 단계와 `--agent-tools` 선례), AC와 시험 연결(spec 8절), 위험 통제와 갈래·기준 커밋 기록(이 문서).

[2회차 보완 인계]

- 바뀐 것은 spec 5.2절(관측 훅 하나 추가), 5.3절(도구 결과 기록), 6절(M2~M5의 절차와 키), 9절(변경 기록)이다. 판정 근거는 verdict.md 2회차다.
- 갈래(서로의 결과물을 쓰지 않는다. 한도 안에서 가능한 만큼 함께 돌린다)

  | 갈래 | 담당 파일 | 할 일 |
  | --- | --- | --- |
  | FAKE | `scripts/hermes/fake_model_server.py`, `scripts/hermes/test_fake_model_learning.py` | `results=` 기록, 후보가 받아들이는 스킬 생성 호출 |
  | PROBE | `scripts/hermes/probe_plugins/` | `post_llm_call` 관측 추가 |
  | DRIVER | `scripts/hermes/compat_learning.py`, `scripts/hermes/test_learning_compat.py` | M2~M5를 spec 6절 2판대로, 새 키와 허용 값의 판정 시험 |
  | SHELL | `scripts/hermes/check-compat.sh`, `scripts/hermes/test-check-compat.sh`, `scripts/hermes/README.md` | 위 변경으로 필요해질 때만 |

- 통합: 재실측 뒤 `measure-report-v1.0.6.txt`를 새 원문으로 바꾸고 `impl-report.md`에 2회차를 더한다.
- 스킬 생성 호출이 거절되는 까닭을 찾을 때 임시 홈의 기록을 읽어도 된다. 그 내용을 보고서나 저장소에 옮기지 않는다. 후보가 복습 중 스킬 생성을 원래 막는 것으로 드러나면 `skill_tool_result=error`로 관측값을 내고 까닭을 `impl-report.md`에 말로 적는다(복제본을 고쳐 통과시키지 않는다).
