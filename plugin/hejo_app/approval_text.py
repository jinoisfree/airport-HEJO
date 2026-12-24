"""Hermes 승인 문구에서 연결 도구(MCP) 요청을 알아본다. 이 문구 형식을 아는 유일한 모듈이다.

Hermes는 요청의 종류를 필드로 주지 않아 고정 문구로만 구분할 수 있다(출처: Hermes `tools/mcp/policy.py`의 신뢰 검사).
`command`에는 도구 인자가, 터미널 승인의 `description`에는 명령 일부가 섞일 수 있어 한쪽만 보면 흉내 낼 수 있다.
그래서 `description`은 전체가, `command`는 맨 앞이 맞고 두 곳의 서버와 도구 이름이 같을 때만 인정한다.
문구가 바뀌면 알아보지 못하고, 그러면 자동 허용 없이 계속 묻는다.
"""

from __future__ import annotations

import re
from typing import Any, Mapping, NamedTuple

_NAME = r"[^'\r\n]+"
_DESCRIPTION = re.compile(
    rf"Server '(?P<server>{_NAME})' is configured 'trust: untrusted'\. "
    rf"Approve to run '(?P<tool>{_NAME})' (?:once|once, for this session, or always), or deny to block it\."
)
_COMMAND = re.compile(rf"MCP tool '(?P<tool>{_NAME})' on UNTRUSTED server '(?P<server>{_NAME})' wants to run\.")


class McpRequest(NamedTuple):
    server: str
    tool: str


def mcp_request(payload: Mapping[str, Any]) -> McpRequest | None:
    """신뢰하지 않는 연결 서버의 도구 승인이면 서버와 도구 이름, 아니면 None."""
    description, command = payload.get("description"), payload.get("command")
    if not isinstance(description, str) or not isinstance(command, str):
        return None
    said, asked = _DESCRIPTION.fullmatch(description), _COMMAND.match(command)
    if said is None or asked is None:
        return None
    request = McpRequest(said["server"], said["tool"])
    return request if request == McpRequest(asked["server"], asked["tool"]) else None
