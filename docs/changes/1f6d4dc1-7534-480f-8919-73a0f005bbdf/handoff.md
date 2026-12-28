# 시험 브라우저 잔존 수정: 설계와 작업 지시

- 기준 커밋 `97b0c4f8`, 작성 2026-12-28, 병렬개발. 작업 브랜치 `fix/test-browser-orphans`.
- 범위는 사용자가 승인했다. 시험 코드만 고치고 제품 동작은 바꾸지 않는다.

## 1. 원인

[확인] pytest가 SIGTERM이나 SIGKILL로 끝나면 `finally`가 실행되지 않는다. 브라우저는 `start_new_session=True`로 띄운 별도 세션이라 함께 죽지 않고 PPID 1로 남는다. 실행 지점 네 곳 모두 Chrome for Testing 156과 headless shell 1208에서 재현했다. `scripts/plugin-tests/run_shards.py`가 시험 그룹에 보내는 SIGKILL도 다른 세션의 브라우저에는 닿지 않는다(코드 확인).

## 2. 위험도, 증거 수준, 롤백

- 위험도: **일반**. 시험 코드의 버그 수정이다. 제품 코드, 계약, 저장 형식, 권한이 바뀌지 않는다. 다른 프로세스를 잘못 끝낼 위험은 자기가 띄운 그룹만 다루는 것과 시험 4(5절)로 막는다.
- 필요한 증거 수준(00-common 5절): 가짜 브라우저 시험은 2, 실제 브라우저 시험은 3. 완료에는 두 브라우저 모두에서 수준 3이 필요하다.
- 롤백: 이 작업의 커밋을 되돌린다. 옮기거나 지운 자료가 없어 다른 복구 절차는 없다.

## 3. 기존 경로 판정

| 경로 | 판정 | 내용 |
| --- | --- | --- |
| `plugin/tests/webapp_cdp.py`의 `launch` | 교체 | 공용 도우미로 띄운다. 옛 `Popen`·종료 코드와 안 쓰게 된 import를 같은 변경에서 지운다 |
| `plugin/tests/test_secure_input_browser.py`의 `_browser` | 교체 | 위와 같다 |
| `plugin/tests/test_auth_watch_browser.py`의 `_browser` | 교체 | 위와 같다 |
| `tests/acceptance/browser_stream.py`의 `_browser` | 교체 | 위와 같다 |
| 네 곳을 가져다 쓰는 다른 시험 | 유지 | `proc.pid`와 `proc.poll()`만 쓴다 |
| 제품 `plugin/hejo_app/head/secure_browser_runtime.py` | 유지 | 이미 파이프를 써서 같은 문제가 없다(부모 SIGTERM·SIGKILL에서 브라우저 잔존 0) |

저장소 전체에서 시험 코드가 Chromium을 직접 띄우는 곳은 이 네 곳뿐이다.

## 4. 공용 도우미 `plugin/tests/chromium_process.py`

`running(args: list[str], env: dict[str, str]) -> Iterator[subprocess.Popen]` 컨텍스트 관리자 하나만 둔다.

- 실행: `/bin/sh -c 'exec 3<&0 4>/dev/null </dev/null; exec "$@"' chromium args[0] --remote-debugging-pipe args[1:]…`. `stdin=PIPE`, 출력은 버림, `start_new_session=True`. `exec`이므로 `proc.pid`는 브라우저 본체다.
- 동작: 파이프의 쓰기 끝은 시험 프로세스만 갖는다. 시험이 어떻게 끝나든 운영체제가 파이프를 닫고, 브라우저는 fd 3이 닫힌 것을 보고 스스로 끝난다.
- 정상 정리도 같은 길을 쓴다. `stdin`을 닫고 5초 기다린다. 넘으면 `killpg(proc.pid, SIGKILL)` 뒤 다시 최대 5초 기다린다. 이때 본체는 아직 회수되지 않아 그룹 번호가 재사용될 수 없다.
- `ProcessLookupError`는 무시한다. `PermissionError`는 `proc.poll()`이 `None`이면 다시 올린다(제품 `close()`와 같은 기준). 두 번째 기다림도 제한이 있어 끝없이 멈추지 않는다.
- 네 곳은 실행 인자, 환경, `--remote-debugging-port=0`, 내주는 값을 그대로 둔다.

## 5. 바라는 결과와 시험의 대응

시험 파일은 `plugin/tests/test_chromium_process.py`다. 가짜는 항상, 실제는 `HEJO_TEST_BROWSER`를 지정했을 때 돈다.

| 바라는 결과 | 시험과 합격 기준 | 수준 |
| --- | --- | --- |
| 1. 어떤 종료에도 남지 않음 | 시험 1(가짜): 정상·실패·SIGINT·SIGTERM·SIGKILL을 동시에 돌려 본체와 자식이 모두 사라진다 | 2 |
| | 시험 2(가짜): fd 3을 무시하고 자식을 둔 멈춘 브라우저도 5초 뒤 `killpg`로 본체(`returncode == -SIGKILL`)와 자식이 끝난다 | 2 |
| | 시험 3(실제): 실행 지점 네 곳 × 다섯 종료 방식 | 3 |
| 2. 띄우는 코드 전부에 적용 | 시험 3의 네 곳과 시험 5(직접 실행 금지 검사) | 1, 3 |
| 3. 애초에 남지 않음 | 시험 1·3의 SIGKILL. 시험 쪽 정리 코드 없이 사라진다. 청소 작업은 만들지 않는다 | 2, 3 |
| 4. 다른 브라우저를 끝내지 않음 | 시험 4: 시험 1과 3을 도는 동안 옆에 띄운 다른 브라우저가 끝까지 같은 PID와 시작 시각으로 살아 있다. 그 뒤 스스로 띄운 것이므로 정리한다 | 2, 3 |
| 5. 종료 방식별 회귀 시험 | 시험 1·3이 저장소에 남는다 | 2, 3 |

거짓 통과를 막는 단언(시험 1·3 공통):

- 자식 pytest의 종료 코드가 정상 0, 실패 1, SIGINT 2, SIGTERM -15, SIGKILL -9다.
- 끝내기 전에 자식 pytest가 살아 있고, `DevToolsActivePort`가 두 줄이고, `--user-data-dir=<프로필>`을 가진 그룹 대표 프로세스가 있다.
- 가짜 브라우저는 `--remote-debugging-pipe`가 있을 때만 fd 3을 읽는다. 없으면 60초 잔 뒤 끝나므로 인자가 빠진 회귀가 실패로 드러난다.

시험 5의 규칙: `plugin/tests`, `tests`, `scripts`의 파이썬 파일 하나에 (가) `--user-data-dir`, `--remote-debugging-`, `--headless`로 시작하는 문자열 상수와 (나) `subprocess`·`asyncio.create_subprocess_*`·`os.system`·`os.popen` 실행(호출하거나 인자로 넘김, 별칭과 from import 포함)이 함께 있으면 실패한다. 예외는 도우미와 이 시험 파일의 정확한 경로뿐이다. 나쁜 예를 실제로 잡는지도 단언한다.

## 6. 회귀 시험을 만드는 방법

- 자식 실행: `[sys.executable, "-m", "pytest", "-s", "-q", "-p", "no:cacheprovider", "-c", os.devnull, "--rootdir", 폴더, 폴더/child.py]`. 새 세션, `stdin=PIPE`, 출력은 파일. 자식은 표준 입력이 닫히면 진행하므로 바깥 시험이 죽어도 끝난다.
- 자식 환경: `PYTEST_*`와 `HEJO_*`를 뺀 환경에 `PYTHONPATH=plugin/tests:tests/acceptance:plugin`, `PYTHONDONTWRITEBYTECODE=1`. `child.py`는 먼저 SIGINT를 `signal.default_int_handler`로 되돌리고 `home_guard.install()`을 부른다. 프로필 경로는 바깥이 정한다.
- 찾기: `/bin/ps -xwwE -o pid=,ppid=,pgid=,stat=,lstart=,command=`에서 고유 폴더 이름, 자손, 그룹의 합집합을 쓴다. crashpad 프로세스는 명령줄에 프로필이 없어 환경 변수로만 찾는다.
- 환경 변수 보호: `ps` 원문은 찾는 함수 안에서만 쓰고 버린다. 밖으로는 PID, 시작 시각, 실행 파일 이름만 넘긴다. 단언도 이 값으로만 해서 pytest의 값 출력, 자식 출력 파일, 묶음 로그에 환경 변수가 들어가지 않게 한다. `ps` 실패 때도 출력 원문을 예외에 싣지 않는다.
- 제한 시간: 준비 60초, 신호 뒤 자식 종료 30초, 잔존 확인 30초. 0.05초마다 다시 본다.
- 정리: PID와 시작 시각이 모두 같은 것만 `os.kill`한다. 저장해 둔 그룹 번호로 `killpg`하지 않는다.
- 가짜 브라우저는 `#!/bin/sh` 실행기에서 `exec <python> -I -S <스크립트> "$@"`로 띄운다(경로의 공백 대비).

## 7. 갈래

두 갈래를 동시에 시작한다. 선행 관계는 없다. 도우미는 시작 전에 이 대화가 만든다.

| 갈래 | 담당 파일 | 완료 조건 |
| --- | --- | --- |
| A | 3절에서 교체로 정한 네 파일 | 인자·환경·내주는 값 유지, 옛 종료 코드와 안 쓰는 import 제거, 대표 브라우저 시험 통과 |
| T | `plugin/tests/test_chromium_process.py` | 시험 1·2·4·5 통과, 망가뜨린 도우미에서 실패 확인 |

이 대화만 고치는 파일: `plugin/tests/chromium_process.py`, `plugin/README.md`, `CHANGELOG.md`, 이 폴더. 네 곳의 수정은 각각 열 줄 안팎이라 더 나누면 통합과 검토만 는다.

하위 에이전트 지시에 넣을 것:

- 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 담당 밖 파일은 고치지 않는다.
- 도우미를 망가뜨리는 확인(파이프 인자 누락, `killpg`를 `proc.kill()`로 교체, 옛 종료 방식)은 저장소 밖 임시 사본에서만 한다. 같은 작업 폴더에서 다른 갈래가 도우미를 쓰고 있다.
- 종료해도 되는 프로세스는 자기가 띄운 것으로 PID, 시작 시각, 고유 폴더를 확인한 것뿐이다. `pkill`, `killall`, 이름으로 종료하기는 금지다.
- 임시 폴더와 프로세스를 남기지 않는다. 커밋하지 않는다.

## 8. 통합과 최종 점검

1. 시험 3을 두 브라우저로 돌린다. 같은 시험을 옛 네 파일로 만든 저장소 밖 사본에서 돌려 SIGTERM·SIGKILL로 실패하는지 확인한다.
2. 기존 브라우저 시험을 수정 전후로 비교한다. 원본에서도 실패하거나 흔들린 시험은 다음과 같다.
   - Chrome 156: `test_search_screen_browser`, `webapp_cdp` 자체 시험, `test_webapp_browser`의 `test_input_stays_visible_with_keyboard_notch_and_home_bar`, `test_webapp_smooth`의 scroll·topics, `browser_stream`의 `test_scroll_safety`·`test_other_tab_and_device`, `browser_pointer`의 `test_pointer_hidden_under_user_control`
   - headless shell 1208: `secure_input_79`
3. `bash scripts/test-plugin.sh`, `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`, `python3 -I scripts/check-examples.py`를 통과시킨다.
4. 시작 전후로 이 작업이 띄운 브라우저가 남지 않았는지 확인한다.
5. 결과는 이 폴더의 `results.md`에 적는다. 검사마다 명령, 종료 코드, 대상 커밋, 로그 경로를 적고, 가짜(수준 2)와 실제(수준 3)의 통과 수와 건너뛴 수를 나눈다.

## 9. 범위 밖과 한계

고치지 않고 최종 보고에 따로 적는다.

- [확인] `scripts/webapp/check-webkit.sh`가 SIGKILL로 죽으면 브라우저가 아닌 대역 서버가 남는다.
- [가정] `scripts/ui-smoke/run.sh`가 SIGKILL로 죽으면 앱과 대시보드가 남을 수 있다. 코드로만 봤고 실행하지 않았다.
- [확인] 강제 종료 뒤 임시 프로필 폴더는 남는다. 제품 런타임도 같다. 이 변경은 프로세스만 다룬다.
- [확인] 브라우저 본체를 SIGSTOP으로 얼린 채 시험이 강제 종료되면 남는다.
- [확인] `exec` 없는 `os.fork`나 `multiprocessing`의 fork 방식 자식이 살아 있으면, 그 자식이 끝날 때까지 브라우저가 남는다. 현재 시험 중 이 조건에 걸리는 것은 없다.
