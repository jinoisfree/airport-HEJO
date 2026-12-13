"""게시한 파일과 등록 정보를 대조한다. 소스는 실행하거나 파일로 풀지 않는다."""

import base64
import json
import re
from pathlib import Path

from .guard import require


_FIELDS = {"kind", "name", "version", "description", "features", "dependencies", "service", "scopes"}
# StudioPublisher.prepare와 inspect의 허용 목록 및 개인정보 검사.
_PATH = re.compile(
    r"manifest\.json|README\.md|SKILL\.md|(?:src|tests/fake|docs)/(?:[\w-]+/)*[\w-]+\.(py|js|ts|swift|md)",
    re.ASCII,
)
_PRIVATE = re.compile(
    r"\x00|/(?:Users|home)/[^/]+/|(?<![\w.+%-])[\w.+%-]+@[\w.-]+\.[A-Za-z]{2,}"
    r"|\b(?:10|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d+\."
    r"|(?i:(?:gh[pousr]_|github_pat_|glpat-|sk-|xox[baprs]-|AKIA|ASIA|AIza|npm_|[srp]k_(?:live|test)_|eyJ)[\w.-]{10,}"
    r"|Bearer\s+\S+|BEGIN [A-Z ]*PRIVATE KEY|(?:password|token|cookie|secret|api[_-]?key|authorization)[\"']?\s*[:=]\s*\S+)"
)


def _unique_object(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), 403)
    return obj


def read_bundle(directory: Path, manifest: dict) -> dict[str, bytes]:
    from .bridge import _artifact

    require(isinstance(manifest, dict) and manifest.keys() == _FIELDS | {"commit", "sha256"}, 403)
    require(manifest["kind"] in ("skill", "tool"), 403)
    try:
        encoded = _artifact(directory, manifest["sha256"])
        files = {}
        has_source = False
        for path, payload in encoded.items():
            # 경로 중간에 점을 허용하지 않아 파일명이 상위 폴더가 될 수 없다.
            match = _PATH.fullmatch(path)
            require(match and not _PRIVATE.search(path), 403)
            data = base64.b64decode(payload, validate=True)
            require(base64.b64encode(data).decode("ascii") == payload, 403)
            text = data.decode("utf-8")
            require(not _PRIVATE.search(text), 403)
            if path.startswith("src/") and match[1] != "md" and text.strip():
                has_source = True
            files[path] = data

        declared = json.loads(files["manifest.json"].decode("utf-8"), object_pairs_hook=_unique_object)
        require(declared == {key: manifest[key] for key in _FIELDS}, 403)
        require(not _PRIVATE.search(json.dumps(declared, ensure_ascii=False)), 403)
        if manifest["kind"] == "skill":
            require(files["SKILL.md"].decode("utf-8").strip(), 403)
        else:
            require(has_source, 403)
        return files
    except OSError:
        status = 503
    except (ValueError, KeyError, TypeError, RecursionError):
        status = 403
    require(False, status)
