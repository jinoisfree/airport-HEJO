"""Hermes 대시보드 로더가 읽는 `api` 파일(`manifest.json`의 `"api": "plugin_api.py"`).

로더(`hermes_cli/web_server_dashboard.py::_mount_plugin_api_routes`)는 이 파일을 `importlib.util.spec_from_file_location`으로
**패키지 밖의 단독 모듈**로 읽고 모듈 속성 `router`(FastAPI `APIRouter`)를 `/api/plugins/hejo_app` 아래에 마운트한다.
단독 모듈이라 상대 import가 안 되고 플러그인 폴더가 `sys.path`에 없으므로, 플러그인 루트(이 파일의 두 단계 위 폴더,
설치 후에는 `$HERMES_HOME/plugins/hejo_app/`)를 `sys.path` 앞에 넣고 `hejo_app` 패키지를 import한다.
`router`를 읽은 뒤 실행 기록(`$HERMES_HOME/hejo_app/running.json`, 이 프로세스가 올린 커밋)을 한 번 쓴다(실패해도 마운트는 그대로).
"""

from __future__ import annotations

import sys
from pathlib import Path

_PLUGIN_ROOT = Path(__file__).resolve().parent.parent
if str(_PLUGIN_ROOT) not in sys.path:
    sys.path.insert(0, str(_PLUGIN_ROOT))

from hejo_app.api import router  # noqa: E402

try:
    from hejo_app.running_record import write_running_record  # noqa: E402

    write_running_record(plugin_root=_PLUGIN_ROOT)
except Exception as _exc:  # noqa: BLE001 - 실행 기록 실패가 마운트를 막지 않는다(함수 자체도 예외를 내지 않는다)
    import logging

    logging.getLogger("hejo_app").warning("실행 기록을 쓰지 못했습니다: %s", type(_exc).__name__)

__all__ = ["router"]
