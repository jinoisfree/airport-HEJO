# L1 소유 자원 회수 근거

[확인] [인계 9절 L1](handoff.md)의 구현 전 대역 시험에서 7건이 통과했다. 요구·도달 증거는 모두 수준 2다. [검토 W2](plan-review.md)에 따라 실제 수명 관리자를 직접 호출하는 시험이 같은 사례를 다루면 [대역 전용 시험 파일](../../../plugin/tests/device_lifecycle/test_ownership_model.py)을 삭제한다.

[가정] 기반이 전달별 소유 표식을 자원 표식과 독립적으로 제공한다. 재시작은 같은 기반 대역에 메모리 핸들이 없는 새 관리자를 연결해 모사했다. 모든 자원은 메모리의 합성 자료다.

| 사례 | 관측 결과 |
|---|---|
| 정상·실패·취소 후 각각 중복 정리 | 대상 핸들이 사라지고 프로세스와 복제본이 각각 한 번 회수됐다. 다른 전달의 핸들은 유지됐다. |
| 프로세스만 회수한 뒤 재시작 | 남은 복제본만 한 번 회수됐다. |
| 재시작 후 표식 없음·불일치 | 두 자원을 모두 격리 대상으로 기록했다. 회수는 0건이었다. |
| 재시작 후 복제본만 표식 불일치 | 프로세스만 회수하고 복제본은 격리 대상으로 기록했다. |

모든 사례에서 원본·최종 결과·다른 전달의 자원 키, 소유 표식, 합성 내용의 SHA-256이 유지됐다. 표식 일치 검사를 빼자 불일치 두 사례가 실패했다(종료 1). 검사를 복구한 뒤 7건이 통과했다(종료 0).

## 재현

저장소 루트에서 실행한다. 임시 홈과 pytest 작업 폴더는 TemporaryDirectory가 종료 시 정리한다.

```sh
cd plugin && .venv/bin/python -IB -c '
import os, subprocess, sys, tempfile
from pathlib import Path
with tempfile.TemporaryDirectory() as tmp:
    for name in ("HOME", "HERMES_HOME"):
        path = Path(tmp) / name
        path.mkdir()
        os.environ[name] = str(path)
    sys.exit(subprocess.call([sys.executable, "-B", "-m", "pytest", "-q",
        "--basetemp", tmp + "/tests", "tests/device_lifecycle/test_ownership_model.py"]))
'
```

[미실행] 실제 기반의 표식 신뢰성, 서버 강제 종료와 복구, 실물 자원 회수, 입력 차단·구독 폐기·재실행 방지 등 목표 05의 수준 3·4는 검증하지 않았다.
