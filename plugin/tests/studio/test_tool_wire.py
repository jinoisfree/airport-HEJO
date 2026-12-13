"""검증한 도구 사본과 격리 실행기 사이의 바이트 전송 대역."""

import base64
import hashlib
import json
import uuid
from unittest.mock import Mock

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.packages import LocalPackages


FILES = {"src/demo.py": b"pass", "manifest.json": b"{}"}
DIGEST = hashlib.sha256(b'{"manifest.json":"e30=","src/demo.py":"cGFzcw=="}').hexdigest()
RECORD = dict(kind="tool", version="1.0.0", service="", scopes=[], dependencies=[],
              commit="a" * 40, sha256=DIGEST)


def invoke(exchange, text="", files=FILES, **changes):
    record = dict(RECORD, **changes)
    def send(data, authorize):
        authorize()
        return exchange(data)

    return LocalPackages.with_transport(send).run_verified(
        record, files, dict(action="invoke", input=text), lambda: record)


def reply(data):
    request = json.loads(data)
    return json.dumps(dict(id=request["id"], commit=request["commit"], sha256=request["sha256"],
                           writersStopped=True, exitCode=0, output="done",
                           outputSHA256=hashlib.sha256(b"done").hexdigest())).encode()


def test_canonical_tool_request():
    exchange = Mock(side_effect=reply)
    text = "가😀" * 4096
    assert invoke(exchange, text) == dict(output="done", version="1.0.0")
    exchange.assert_called_once()
    data, = exchange.call_args.args
    identifier = json.loads(data)["id"]
    assert str(uuid.UUID(identifier, version=4)) == identifier
    expected = dict(kind="tool-v1", id=identifier, input=text, commit="a" * 40, sha256=DIGEST,
                    files={"manifest.json": "e30=", "src/demo.py": "cGFzcw=="})
    assert data == json.dumps(expected, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()


@pytest.mark.parametrize("change", [
    dict(commit="A" * 40), dict(sha256="b" * 64), dict(text="a" * 8193), dict(text="\ud800"),
])
def test_bad_request_never_sent(change):
    exchange = Mock(side_effect=reply)
    with pytest.raises(ApiError) as error:
        invoke(exchange, **change)
    assert error.value.status == 503
    exchange.assert_not_called()


def test_request_size_checked_before_exchange():
    data = b"x" * (1536 * 1024)
    digest = hashlib.sha256(b'{"src/demo.py":"' + base64.b64encode(data) + b'"}').hexdigest()
    exchange = Mock(side_effect=reply)
    with pytest.raises(ApiError) as error:
        invoke(exchange, files={"src/demo.py": data}, sha256=digest)
    assert error.value.status == 503
    exchange.assert_not_called()


@pytest.mark.parametrize("alter", [
    lambda data: b'{"id":"other",' + data[1:],
    lambda data: data.decode().encode("utf-16"),
    lambda data: data.ljust(512 * 1024 + 1),
    lambda data: data.decode(),
    lambda data: data + b"{}",
    lambda data: data.replace(b"true", b"false"),
    lambda data: data.replace(b"done", b"other"),
])
def test_invalid_reply_fails_without_retry(alter):
    exchange = Mock(side_effect=lambda data: alter(reply(data)))
    with pytest.raises(ApiError) as error:
        invoke(exchange)
    assert error.value.status == 503
    exchange.assert_called_once()
