"""서버의 검증 자료와 설치본을 함께 확인한다. 호스트에서 패키지 코드를 불러오지 않는다."""
from __future__ import annotations

import hashlib
import uuid
from dataclasses import dataclass
from typing import Callable

from ..errors import ApiError
from . import evidence, trust
from .bundle import read_bundle
from .guard import require
from .service import trusted, validate_manifest


@dataclass(frozen=True)
class ToolJob:
    id: str
    commit: str
    sha256: str
    files: tuple[tuple[str, bytes], ...]
    input: str


class LocalPackages:
    """격리 실행기는 서버 시작 주체만 제공한다. 기본 구성에서는 도구 호출을 거부한다."""

    def __init__(self, isolated_runner: Callable[[ToolJob], dict] | None = None):
        self._runner = isolated_runner

    @staticmethod
    def _load(key):
        try:
            before = trust._snapshot()
            manifest = evidence.load_manifest(*key)
            files = read_bundle(before[0] / "session" / "Artifacts", manifest)
            require(evidence.load_manifest(*key) == manifest and trust._snapshot() == before, 403)
            return manifest, files
        except ApiError:
            raise
        except trust._ERRORS:
            require(False, 503)

    def verified(self, kind, name, version):
        return self._load((kind, name, version))[0]

    def execute(self, manifest, args, check_access):
        key = validate_manifest(manifest)
        record, files = self._load(key)
        require(record == manifest and args["name"] == record["name"], 403)
        return self.run_verified(record, files, args, check_access)

    def run_verified(self, record, files, args, check_access):
        if args["action"] == "read_skill":
            require(record["kind"] == "skill" and check_access() == record, 403)
            return {"version": record["version"], "instructions": files["SKILL.md"].decode("utf-8")}
        require(args["action"] == "invoke" and record["kind"] == "tool", 403)
        # 서비스 재인가와 의존성 사본 설치를 지원하기 전에는 단독 도구만 허용한다.
        require(not record["service"] and not record["scopes"] and not record["dependencies"], 503)
        job = ToolJob(str(uuid.uuid4()), record["commit"], record["sha256"],
                      tuple(sorted(files.items())), args.get("input", ""))
        require(check_access() == record, 403)
        result = trusted(self._runner, job)
        require(isinstance(result, dict) and result.keys() == {
            "id", "commit", "sha256", "exitCode", "writersStopped", "output", "outputSHA256"
        }, 503)
        require((result["id"], result["commit"], result["sha256"]) == (job.id, job.commit, job.sha256)
                and result["writersStopped"] is True
                and type(result["exitCode"]) is int and result["exitCode"] == 0, 503)
        output = result["output"]
        require(isinstance(output, str) and len(output) <= 65536, 503)
        try:
            encoded = output.encode("utf-8")
        except UnicodeError:
            require(False, 503)
        require(len(encoded) <= 65536 and hashlib.sha256(encoded).hexdigest() == result["outputSHA256"], 503)
        require(check_access() == record, 403)
        return {"version": record["version"], "output": output}
