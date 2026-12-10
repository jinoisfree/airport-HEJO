"""hejo_app 플러그인 루트(`$HERMES_HOME/plugins/hejo_app/`로 복사되는 폴더).

이 플러그인은 대시보드 API 전용이라 에이전트 쪽에 등록할 것이 없다. Hermes의 에이전트 플러그인 로더가 폴더를 읽더라도
아무것도 하지 않게 빈 `register`만 둔다([미확인 U3]: 실제 로더가 이 파일을 요구하는지는 3단계에서 확인).
백엔드 API는 `dashboard/manifest.json`의 `api` 파일(`dashboard/plugin_api.py`)이 `router`를 내놓아 마운트된다.
"""


def register(ctx) -> None:  # noqa: ARG001 - Hermes 플러그인 규약의 시그니처
    return None
