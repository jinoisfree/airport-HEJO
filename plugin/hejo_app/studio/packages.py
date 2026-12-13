"""서버의 검증 자료와 설치본을 함께 확인한다. 호스트에서 패키지 코드를 불러오지 않는다."""
from __future__ import annotations

import base64
import json
import uuid
from dataclasses import dataclass
from typing import Callable

from ..errors import ApiError
from . import evidence, trust
from .bridge import _canonical, _digest
from .bundle import read_bundle
from .guard import require
from .service import matches, trusted, validate_manifest


_OUTPUT_LIMIT = 65536
_REQUEST_LIMIT = 2 * 1024 * 1024
_RESPONSE_LIMIT = 512 * 1024
_Exchange = Callable[[bytes, Callable[[], None]], bytes]


@dataclass(frozen=True)
class ToolJob:
    id: str
    commit: str
    sha256: str
    files: tuple[tuple[str, bytes], ...]
    input: str

    def request(self) -> bytes:
        identifier = uuid.UUID(self.id)
        require(identifier.version == 4 and str(identifier) == self.id, 503)
        require(matches(self.commit, "[a-f0-9]{40}"), 503)
        require(isinstance(self.input, str) and len(self.input) <= 8192, 503)
        files = {path: base64.b64encode(data).decode("ascii") for path, data in self.files}
        require(len(files) == len(self.files) and _digest(_canonical(files)) == self.sha256, 503)
        data = _canonical(dict(kind="tool-v1", id=self.id, commit=self.commit,
                               sha256=self.sha256, input=self.input, files=files))
        require(len(data) <= _REQUEST_LIMIT, 503)
        return data


def _unique_result(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), 503)
    return result


class LocalPackages:
    """격리 실행기는 서버 시작 주체만 제공한다. 기본 구성에서는 도구 호출을 거부한다."""

    def __init__(self, isolated_runner: Callable[[ToolJob], dict] | None = None):
        self._runner = isolated_runner
        self._exchange: _Exchange | None = None

    @classmethod
    def with_transport(cls, exchange: _Exchange) -> LocalPackages:
        require(callable(exchange), 503)
        packages = cls()
        packages._exchange = exchange
        return packages

    def _invoke(self, job: ToolJob, authorize: Callable[[], None]) -> dict:
        if self._exchange is None:
            require(self._runner is not None, 503)
            return self._runner(job)
        reply = self._exchange(job.request(), authorize)
        require(isinstance(reply, bytes) and len(reply) <= _RESPONSE_LIMIT, 503)
        return json.loads(reply.decode("utf-8"), object_pairs_hook=_unique_result,
                          parse_constant=lambda _: require(False, 503))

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

        def authorize():
            require(check_access() == record, 403)

        authorize()
        result = trusted(self._invoke, job, authorize)
        require(isinstance(result, dict) and result.keys() == {
            "id", "commit", "sha256", "exitCode", "writersStopped", "output", "outputSHA256"
        }, 503)
        require((result["id"], result["commit"], result["sha256"]) == (job.id, job.commit, job.sha256)
                and result["writersStopped"] is True
                and type(result["exitCode"]) is int and result["exitCode"] == 0, 503)
        output = result["output"]
        require(isinstance(output, str) and len(output) <= _OUTPUT_LIMIT, 503)
        try:
            encoded = output.encode("utf-8")
        except UnicodeError:
            require(False, 503)
        require(len(encoded) <= _OUTPUT_LIMIT and _digest(encoded) == result["outputSHA256"], 503)
        authorize()
        return {"version": record["version"], "output": output}
