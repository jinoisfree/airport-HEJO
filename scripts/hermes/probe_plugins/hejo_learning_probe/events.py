"""두 관측 플러그인의 공용 기록기. 호출 인자는 이름과 세션 식별값만 남긴다."""

import json
import os
from pathlib import Path

from hermes_constants import get_hermes_home


def record(probe, event, arguments, extra):
    root = Path(os.environ["HERMES_HOME"]).resolve()
    if root.parent.name == "profiles":
        root = root.parent.parent
    active = Path(get_hermes_home()).resolve()
    row = {
        "probe": probe,
        "event": event,
        "keys": sorted(arguments),
        "session_id": arguments.get("session_id") or "",
        "home": "default" if active == root else active.name,
        "extra": extra,
    }
    directory = root / "hejo_probe"
    directory.mkdir(exist_ok=True)
    with (directory / "events.jsonl").open("a", encoding="utf-8") as stream:
        stream.write(json.dumps(row) + "\n")
