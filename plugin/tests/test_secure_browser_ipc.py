"""임시 홈에서 실제 Unix 소켓을 통해 호출 대조와 반환 경계를 확인한다."""

import json
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import Mock

import pytest

from hejo_app.head import secure_browser_ipc as ipc

_READ = {"action": "read"}
_RESULT = {"status": "ok", "text": "내용", "controls": [{"ref": "b" * 32, "label": "계속"}]}


def _call(root, perform, *, args=_READ, live=lambda: True):
    identity = (root, "head", "topic")
    with ThreadPoolExecutor(1) as pool:
        server = pool.submit(ipc.serve, *identity, _READ, live, perform)
        result = ipc.request(*identity, args)
        server.result()
    assert not any((root / "hejo_app" / "sb").iterdir())
    return json.loads(result)


def test_browser_ipc(tmp_path):
    perform = Mock(return_value=_RESULT)
    assert _call(tmp_path, perform) == _RESULT
    perform.assert_called_once()


def test_wrong_arguments_never_execute(tmp_path):
    perform = Mock()
    assert _call(tmp_path, perform, args={"action": "scroll", "delta": 1}) == {"status": "failed"}
    perform.assert_not_called()


@pytest.mark.parametrize("case", ["revoked", "extra", "error"])
def test_discard_unsafe_response(tmp_path, caplog, case):
    valid = True
    observations = []

    def perform(connected):
        nonlocal valid
        observations.append(connected())
        if case == "error":
            raise RuntimeError("페이지 자료")
        if case == "extra":
            return dict(_RESULT, cookie="페이지 자료")
        valid = False
        observations.append(connected())
        return _RESULT

    operation = Mock(side_effect=perform)
    assert _call(tmp_path, operation, live=lambda: valid) == {"status": "failed"}
    operation.assert_called_once()
    assert observations == ([True, False] if case == "revoked" else [True])
    assert "페이지 자료" not in caplog.text
