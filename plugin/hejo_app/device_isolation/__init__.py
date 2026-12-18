"""Server-owned web targets. No inherited desktop or model-supplied address."""

import json
import os
from pathlib import Path
import re
import stat
import sys
from urllib.parse import urlsplit


def _targets(pairs):
    result = {}
    for key, url in pairs:
        if (not re.fullmatch(r"[A-Za-z][A-Za-z0-9_.-]{0,63}", key) or key in result
                or not isinstance(url, str) or not 0 < len(url) <= 2048
                or not url.isascii() or not url.isprintable() or " " in url or "\\" in url):
            raise ValueError("invalid target")
        parts = urlsplit(url)
        if (not parts.hostname or parts.username is not None or parts.password is not None
                or parts.query or parts.fragment or parts.port == 0
                or not (parts.scheme == "https" or
                        (parts.scheme == "http" and parts.hostname == "127.0.0.1" and parts.port))):
            raise ValueError("invalid origin")
        result[key] = url
    return result


def configuration() -> tuple[Path, dict[str, str]] | None:
    if sys.platform != "darwin" or os.getenv("HEJO_DISABLE_DEVICE") == "1":
        return None
    helper = Path(os.environ.get("HEJO_WINDOW_EXECUTABLE", ""))
    try:
        if not helper.is_absolute() or helper.resolve(strict=True) != helper:
            return None
        info = helper.stat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid not in (0, os.geteuid())
                or info.st_mode & 0o022 or not os.access(helper, os.X_OK)):
            return None
        targets = json.loads(os.getenv("HEJO_WINDOW_TARGETS", "{}"), object_pairs_hook=_targets)
        if isinstance(targets, dict) and targets:
            return helper, targets
    except (OSError, RuntimeError, ValueError):
        pass
    return None


def resolve(app: str) -> tuple[Path, str] | None:
    config = configuration()
    if config and app in config[1]:
        return config[0], config[1][app]
    return None


def available() -> bool:
    return configuration() is not None
