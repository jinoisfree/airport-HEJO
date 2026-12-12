"""시험 도우미: 임시 `HERMES_HOME`의 릴리스 폴더에 게시 스크립트가 하는 일(압축 파일 + `latest.json`)을 흉내 내 게시한다."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Any

from hejo_app.constants import APP_RELEASE_MANIFEST_NAME, APP_RELEASES_DIR_NAME


def releases_dir(home: Path) -> Path:
    return Path(home) / "hejo_app" / APP_RELEASES_DIR_NAME


def archive_name(version: str, build: str) -> str:
    return f"HEJO-{version}-{build}.zip"


def publish(home: Path, content: bytes = b"PK\x05\x06" + b"\0" * 18, *, version: str = "0.1.0", build: str = "202601010000",
            commit: str = "a1b2c3d", keep_others: bool = False, **overrides: Any) -> dict[str, Any]:
    """압축 파일을 쓰고 `latest.json`을 원자적으로 바꾼다. `overrides`는 기록의 키를 바꾼다(값이 `...`이면 키를 뺀다)."""
    folder = releases_dir(home)
    folder.mkdir(parents=True, exist_ok=True)
    name = archive_name(version, build)
    (folder / name).write_bytes(content)
    manifest: dict[str, Any] = {
        "version": version, "build": build, "commit": commit, "size": len(content),
        "sha256": hashlib.sha256(content).hexdigest(), "file": name,
    }
    for key, value in overrides.items():
        if value is ...:
            manifest.pop(key, None)
        else:
            manifest[key] = value
    write_manifest(home, manifest)
    if not keep_others:
        for other in folder.glob("*.zip"):
            if other.name != name:
                other.unlink()
    return manifest


def write_manifest(home: Path, manifest: Any, *, raw: bytes | None = None) -> None:
    folder = releases_dir(home)
    folder.mkdir(parents=True, exist_ok=True)
    tmp = folder / ".latest.json.tmp"
    tmp.write_bytes(raw if raw is not None else json.dumps(manifest).encode())
    os.replace(tmp, folder / APP_RELEASE_MANIFEST_NAME)


def public(manifest: dict[str, Any]) -> dict[str, Any]:
    return {k: manifest[k] for k in ("version", "build", "commit", "size", "sha256")}
