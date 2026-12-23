# 웹앱 확인 도구

실제 Hermes나 실제 대화에는 닿지 않는다. 임시 폴더에 플러그인을 올리고 가짜 직원이 답하며, 끝나면 지운다.

## 사파리 엔진 확인

```bash
bash scripts/webapp/check-webkit.sh
```

WKWebView로 로그인, 주제 열기, 읽기, 전송, 실시간 답, 승인, 스크립트가 든 글을 확인한다. 투명한 창에서 돌아 화면을 가리거나 클릭과 초점을 가져가지 않는다. 모니터가 켜져 있고 잠겨 있지 않아야 한다. 단계마다 `PASS` 또는 `FAIL`을 출력하고, 모두 통과하면 종료 코드 0이다. macOS의 Command Line Tools(`swift`)와 `uv`가 필요하다.

맥의 WebKit이므로 아이폰의 키보드, 노치, 홈 막대는 확인하지 못한다.

## 손으로 보기

```bash
cd plugin && uv run python tests/webapp_server.py --demo
```

출력된 주소, 아이디, 비밀번호로 들어간다. 이 Mac에서만 열린다. 보낸 글에 `허락`, `결제`, `질문`, `스크립트`가 있으면 그 화면이 나온다. `Ctrl-C`로 끝낸다.

## 브라우저 시험

```bash
cd plugin
HEJO_TEST_BROWSER=<시험용 Chromium 실행 파일> HEJO_WEBAPP_SHOTS=<캡처를 남길 폴더> \
  uv run --with pytest python -m pytest -q -rs tests/test_webapp_browser.py
```

`HEJO_WEBAPP_SHOTS`는 선택이다. 없으면 캡처를 남기지 않는다.
