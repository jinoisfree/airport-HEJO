"""PRE01 격리 시험을 통과한 개발 세션 조건(유일한 원본).

- 제공자 claude, 모드 default.
- 내장 도구는 하위 생성·하위 메시지(Agent, SendMessage) 둘만 남긴다.
- 내장 파일·셸·웹 도구와 Paseo 관리 MCP 서버(mcp__paseo) 전체를 차단 목록에 둔다.
- 사용자 MCP 설정은 무시하고(strict-mcp-config) 슬래시 명령은 끈다.
- 도구 정책은 게스트 도구 하나만 미리 승인하고 그 밖은 거절한다.
- MCP 서버는 정확히 "guest" 하나. 생성 요청에 첫 요청을 넣지 않는다.
"""

from __future__ import annotations

import copy
import hashlib
import json
import re
from typing import Any

GUEST_SERVER = "guest"
GUEST_TOOL = "guest"

SESSION_POLICY: dict = {
    "control_tools": ["Agent", "SendMessage"],
    "inert": ["DeferredToolPlaceholder"],
    "initialPrompt": False,
    "mcpServers": [GUEST_SERVER],
    "modeId": "default",
    "provider": "claude",
    "providerOptions": {
        "disallowedTools": [
            "Bash", "Read", "Write", "Edit", "NotebookEdit", "WebFetch", "WebSearch", "Glob", "Grep",
            "mcp__paseo",
        ],
        "extraArgs": {
            "disable-slash-commands": None,
            "strict-mcp-config": None,
            "tools": "Agent,SendMessage",
        },
    },
    "toolPolicy": {
        "denyMessage": "denied by policy",
        "preapproved": [{"kind": "mcp", "server": GUEST_SERVER, "tool": GUEST_TOOL}],
        "unmatched": "deny",
    },
    "work_tools": {f"mcp__{GUEST_SERVER}__{GUEST_TOOL}": GUEST_TOOL},
}

MAX_TITLE_CHARS = 200  # @getpaseo/protocol agent-title-limits MAX_EXPLICIT_AGENT_TITLE_CHARS
_AGENT_ID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.IGNORECASE)


def is_agent_id(value) -> bool:
    return isinstance(value, str) and _AGENT_ID.fullmatch(value) is not None


def canonical_json(value: Any) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def policy_hash() -> str:
    return hashlib.sha256(canonical_json(SESSION_POLICY)).hexdigest()


def guest_server(guest_tool: dict) -> dict:
    """`{"command": str, "args": [str], "env": {str: str}}` → stdio MCP 서버 설정. 다른 키는 거절한다."""
    if not isinstance(guest_tool, dict) or set(guest_tool) != {"command", "args", "env"}:
        raise ValueError("guest_tool must have exactly command, args, env")
    command, args, env = guest_tool["command"], guest_tool["args"], guest_tool["env"]
    if not isinstance(command, str) or not command.startswith("/"):
        raise ValueError("guest_tool.command must be an absolute path")
    if not isinstance(args, list) or not all(isinstance(a, str) for a in args):
        raise ValueError("guest_tool.args must be a list of strings")
    if not isinstance(env, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in env.items()):
        raise ValueError("guest_tool.env must map strings to strings")
    return {"type": "stdio", "command": command, "args": list(args), "env": dict(env)}


def session_config(*, cwd: str, title: str, model: str | None, reasoning: str | None, guest_tool: dict) -> dict:
    """agent.create.request 의 `config`(AgentSessionConfigSchema). 첫 요청·시스템 프롬프트는 넣지 않는다."""
    if not isinstance(cwd, str) or not cwd.startswith("/"):
        raise ValueError("cwd must be an absolute path")
    if not isinstance(title, str) or not title.strip():
        raise ValueError("title must be non-empty")
    title = title.strip()[:MAX_TITLE_CHARS]
    config: dict = {
        "provider": SESSION_POLICY["provider"],
        "cwd": cwd,
        "modeId": SESSION_POLICY["modeId"],
        "title": title,
        "providerOptions": copy.deepcopy(SESSION_POLICY["providerOptions"]),
        "toolPolicy": copy.deepcopy(SESSION_POLICY["toolPolicy"]),
        "mcpServers": {GUEST_SERVER: guest_server(guest_tool)},
    }
    if model is not None:
        if not isinstance(model, str) or not model:
            raise ValueError("model must be a non-empty string")
        config["model"] = model
    if reasoning is not None:
        if not isinstance(reasoning, str) or not reasoning:
            raise ValueError("reasoning must be a non-empty string")
        config["thinkingOptionId"] = reasoning
    return config
