"""Hermes 대시보드 로더가 읽는 `api` 파일(`manifest.json`의 `"api": "plugin_api.py"`).

로더(`hermes_cli/web_server_dashboard.py::_mount_plugin_api_routes`)는 이 파일을 `importlib.util.spec_from_file_location`으로
**패키지 밖의 단독 모듈**로 읽고 모듈 속성 `router`(FastAPI `APIRouter`)를 `/api/plugins/hejo_app` 아래에 마운트한다.
단독 모듈이라 상대 import가 안 되고 플러그인 폴더가 `sys.path`에 없으므로, 플러그인 루트(이 파일의 두 단계 위 폴더,
설치 후에는 `$HERMES_HOME/plugins/hejo_app/`)를 `sys.path` 앞에 넣고 `hejo_app` 패키지를 import한다.
게이트웨이와 `hermes doctor`도 이 파일을 읽으므로 여기서는 본체를 켜지 않는다(`router`의 lifespan이 켠다).
"""

from __future__ import annotations

import sys
from pathlib import Path

_PLUGIN_ROOT = Path(__file__).resolve().parent.parent
if str(_PLUGIN_ROOT) not in sys.path:
    sys.path.insert(0, str(_PLUGIN_ROOT))

from hejo_app.api import router  # noqa: E402

__all__ = ["router"]
