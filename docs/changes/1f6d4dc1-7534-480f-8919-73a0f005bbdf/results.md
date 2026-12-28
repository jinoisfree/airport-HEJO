# 시험 브라우저 잔존 수정: 결과

- 대상 커밋: `60ca7045b615b2d6c1280d58f577eb1ea3118156` (기준 `97b0c4f8`). 아래 검사는 이 커밋과 같은 코드로 돌렸다. 이 문서만 뒤에 더했다.
- 구현한 대화의 자체 점검이다. 독립 검토가 아니다.
- 로그: `/tmp/hejo-orphans.rzpOQ6/logs`(1.1MB)와 `cmp`(0.8MB). 푸시가 끝나면 지워도 된다.

## 원인

[확인] 가설이 맞았다. pytest가 SIGTERM이나 SIGKILL로 끝나면 `finally`가 실행되지 않고, `start_new_session=True`로 띄운 브라우저는 함께 죽지 않아 PPID 1로 남는다. `run_shards.py`가 시험 그룹에 보내는 SIGKILL도 다른 세션의 브라우저에는 닿지 않는다(코드 확인).

## 고친 곳

- 새 도우미 `plugin/tests/chromium_process.py`: 브라우저가 시험 프로세스의 파이프를 읽게 한다. 시험이 끝나면 운영체제가 파이프를 닫고 브라우저가 스스로 끝난다.
- 실행 지점 네 곳을 도우미로 옮기고 옛 종료 코드를 지웠다: `webapp_cdp.launch`, `test_secure_input_browser._browser`, `test_auth_watch_browser._browser`, `browser_stream._browser`.
- 추가로 찾은 직접 실행 지점은 없다. 다른 브라우저 시험은 이 네 곳이나 제품 런타임을 거친다.

## 종료 방식별 결과

`plugin/tests/test_chromium_process.py`. 네 실행 지점, Chrome for Testing 156과 headless shell 1208. "남음"은 30초를 기다린 뒤에도 남은 것이다.

| 종료 방식 | 옛 코드 | 새 코드 |
| --- | --- | --- |
| 정상 | 없음 | 없음 |
| 실패 | 없음 | 없음 |
| SIGINT | 없음 | 없음 |
| SIGTERM | 네 곳 모두 남음 | 없음 |
| SIGKILL | 네 곳 모두 남음 | 없음 |

시험하는 동안 옆에 띄운 다른 브라우저는 같은 PID와 시작 시각으로 끝까지 살아 있었다.

## 검사

| 검사 | 종료 코드 | 결과 | 로그 |
| --- | --- | --- | --- |
| 새 회귀 시험, 실제 브라우저 포함(수준 3) | 0, 0 | Chrome 7 통과, headless shell 7 통과, 건너뜀 0 | `logs/new-CH.log`, `logs/new-SH.log` |
| 같은 시험을 옛 네 파일 위에서 | 1, 1 | 두 브라우저 각각 5 실패(네 지점, 직접 실행 검사), 2 통과 | `logs/old-CH.log`, `logs/old-SH.log` |
| 새 회귀 시험, 가짜만(수준 2) | 0 | 3 통과, 실제 브라우저 4 건너뜀 | `logs/t-final-fake.log` |
| `bash scripts/test-plugin.sh` | 0 | 통과 9481, 실패 0, 건너뜀 552. 시험용 컴퓨터에서 돌림 | `logs/plugin-full.log` |
| `swift test --disable-sandbox --package-path apps/macos/HejoCore` | 0 | 593 통과. 시험용 컴퓨터에서 돌림 | `logs/hejocore.log` |
| `bash scripts/check-private.sh`, `--self-test` | 0, 0 | 통과 | `logs/private.log`, `logs/selftest.log` |
| `python3 -I scripts/check-examples.py` | 0 | 예시 563개 | `logs/examples.log` |

도우미를 일부러 망가뜨리면 회귀 시험이 실패한다(저장소 밖 사본, 갈래 T): 파이프 인자를 빼면 시험 1, `killpg`를 `proc.kill()`로 바꾸면 시험 2, 옛 방식으로 되돌리면 시험 1과 2.

## 기존 브라우저 시험의 수정 전후

두 브라우저로 원본과 수정본을 각각 돌렸다. **수정본에서 새로 생긴 실패는 없다.** 이 컴퓨터에서 원본도 실패하는 시험은 다음과 같고, 이번에 고치지 않았다.

- Chrome 156: `test_picture_origin_rules_in_browser`, `test_only_visible_results_are_captured`, `test_input_stays_visible_with_keyboard_notch_and_home_bar`, 서랍 `ac2_2`·`ac5_3`, 웹앱 알림 4개(`test_delegated_approval_opens…[notification]`, `test_ac16_…[notify-sheet]`, `[artifact]`, `test_ac16_notify_test_arrives…`), `browser_stream` 3개, `browser_pointer` 2개, `webapp_smooth` 7개, `webapp_cdp` 자체 시험.
- headless shell 1208: `test_input_stays_visible_with_keyboard_notch_and_home_bar`, `browser_help_control` 2개, `webapp_smooth` 7개.
- 두 브라우저 모두: 스크립트로 돌리는 `secure_input_79`, `84`, `85`, `86`. 원본과 수정본의 오류가 같다.

한 번씩만 다르게 나온 것:

- headless shell의 서랍 시험 `ac2_5`가 수정본에서 가끔 실패했다. 실패한 자리의 튕기는 동작만 같은 부하로 360번씩 반복하니 원본과 수정본 모두 9번 실패했다. 원래 있던 흔들림이다.
- 원본에서만 실패한 것: headless shell의 `test_result_photo` 5개, Chrome의 `test_every_kind_of_artifact_is_shown_without_running_it`. 원인은 찾지 않았다.

`test_webapp_light`(390개)는 수정본을 두 브라우저로 모두 돌렸다. 원본은 시간이 오래 걸려 앞의 약 160개와 수정본에서 실패한 4개만 돌렸다.

## 제품 코드

같은 문제는 없다. 브라우저를 띄우는 곳은 `plugin/hejo_app/head/secure_browser_runtime.py` 하나이고 이미 파이프를 쓴다. 두 브라우저에서 부모를 SIGTERM과 SIGKILL로 끝냈을 때 남은 브라우저가 없었다. 제품 코드는 고치지 않았다.

## 확인하지 못한 것과 한계

- [미확인] 지난번에 남은 21개가 각각 어떤 신호로 남았는지는 알 수 없다.
- [미실행] 실제 브라우저 시험은 시험용 컴퓨터에서 건너뛰고 이 컴퓨터에서만 돌렸다. Python은 3.14만, 운영체제는 macOS만 확인했다.
- [미실행] HejoApp 전체 시험. Swift 코드를 바꾸지 않았다.
- [확인] 강제 종료 뒤 임시 프로필 폴더는 남는다. 프로세스만 다룬 변경이다.
- [확인] 브라우저 본체를 SIGSTOP으로 얼린 채 시험이 강제로 끝나면 남는다. `exec` 없이 fork한 자식이 살아 있는 동안에도 남는다. 현재 그런 시험은 없다.
- [확인] `scripts/webapp/check-webkit.sh`가 SIGKILL로 죽으면 브라우저가 아닌 대역 서버가 남는다. [가정] `scripts/ui-smoke/run.sh`도 앱과 대시보드를 남길 수 있다. 둘 다 이번 범위가 아니라 고치지 않았다.
- [미확인] `/private/tmp`의 `tmp16r5d3jq`, `tmpepoz06oy`, `tmpu8s_emdd`는 이 작업의 검토가 남긴 프로필 폴더로 보이지만 확정하지 못해 지우지 않았다. 쓰는 프로세스는 없었다.
