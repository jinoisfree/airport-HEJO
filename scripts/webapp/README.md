# 웹앱 확인 도구

실제 Hermes나 실제 대화에는 닿지 않는다. 임시 폴더에 플러그인을 올리고 가짜 직원이 답하며, 끝나면 지운다.

## 사파리 엔진 확인

```bash
bash scripts/webapp/check-webkit.sh
```

WKWebView로 로그인, 첫 주제, 창 여닫기, 읽기, 전송, 실시간 답, 승인, 스크립트가 든 글, 결과물 보기, 로그아웃을 확인하고, 서비스 워커와 푸시가 없는 브라우저로도 한 번 더 연다. 투명한 창에서 돌아 화면을 가리거나 클릭과 초점을 가져가지 않는다. 모니터가 켜져 있고 잠겨 있지 않아야 한다. 단계마다 `PASS` 또는 `FAIL`을 출력하고, 모두 통과하면 종료 코드 0이다. macOS의 Command Line Tools(`swift`)와 `uv`가 필요하다.

맥의 WebKit이므로 아이폰의 키보드, 노치, 홈 막대는 확인하지 못한다.

## 손으로 보기

```bash
cd plugin && uv run python tests/webapp_server.py --demo
```

출력된 주소, 아이디, 비밀번호로 들어간다. 이 Mac에서만 열린다. 보낸 글에 `허락`, `결제`, `질문`, `스크립트`가 있으면 그 화면이 나온다. `Ctrl-C`로 끝낸다.

## 브라우저 시험

기본 플러그인 시험(`scripts/test-plugin.sh`)은 `HEJO_TEST_BROWSER`가 없으면 이 시험을 건너뛴다. 웹앱이 바뀐 릴리스는 게시하기 전에 한 번 돌린다.

```bash
cd plugin
HEJO_TEST_BROWSER=<시험용 Chromium 실행 파일> HEJO_WEBAPP_SHOTS=<캡처를 남길 폴더> \
  uv run --with pytest python -m pytest -q -rs tests/test_webapp_browser.py tests/test_webapp_light.py \
  tests/test_webapp_drawer.py tests/test_webapp_days.py tests/test_webapp_photo.py tests/test_webapp_newbutton.py
```

`HEJO_WEBAPP_SHOTS`는 선택이다. 없으면 캡처를 남기지 않는다.

끊김은 따로 잰다. 다른 일과 함께 돌리면 값이 흔들리므로 이것만 돌린다.

```bash
HEJO_TEST_BROWSER=<시험용 Chromium 실행 파일> uv run --with pytest python -m pytest -q -rs -s tests/test_webapp_smooth.py
```

## 맥 앱에서 가져온 사본

원본은 맥 앱의 자원이다. 사본을 직접 고치지 않고, 원본이 바뀌면 다시 만들어 함께 커밋한다.

| 사본 | 만들기 | 확인 |
| --- | --- | --- |
| 관제실 그림 `webapp/office/` | `uv run scripts/webapp/build_office.py` | `… build_office.py --check`. 모든 컷을 되살려 가장 나쁜 칸으로 판정한다 |
| 통화 코드 `webapp/js/voice/` | `python3 -I scripts/webapp/sync_voice.py` | `… sync_voice.py --check` |
| 관제실 동작 기록 `tests/webapp/fixtures/office-motion.json` | `bash scripts/webapp/office_trace/record.sh` | `… record.sh --check`(약 20초) |
| 관제실 낮밤 기록 `tests/webapp/fixtures/office-daylight.json` | `bash scripts/webapp/daylight_trace/trace.sh` | `… trace.sh --check` |

두 기록은 맥 원본 Swift를 고치지 않고 함께 컴파일해 만든다(`swiftc` 필요). 단위 시험이 이 기록과 웹 코드를 대조하고, 원본 Swift가 바뀌면 실패한다. 그때 웹 코드를 맞춘 뒤 다시 만든다. 낮밤 기록에는 macOS의 시스템 색이 들어 있어 macOS가 바뀌면 원본이 같아도 `--check`가 다를 수 있다.

그림을 만들 때만 `cwebp`가 필요하다. 필요한 도구는 각 스크립트의 머리말에 있다. 맥 앱의 컷 수가 바뀌면 `build_office.py`와 `test_webapp_office.py`의 `COUNTS`를 함께 고친다.
