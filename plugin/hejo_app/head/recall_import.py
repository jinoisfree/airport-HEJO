"""소유자가 출처와 참여 범위를 확인한 자료만 메모리에서 변환한다."""

import base64
from datetime import datetime
import io
import json
import re
import stat
import struct
import zipfile
import zlib


_MAX_INPUT = 32 * 1024 * 1024
_MAX_EXPANDED = 64 * 1024 * 1024
_MAX_FILES = 128
_ITEM_KEYS = ("id", "source", "conversation", "branch", "role", "at", "text")


def export_items(rows) -> list[dict]:
    """호출자가 승인한 페이지에서 공개 필드만 반출한다."""
    return [{key: row[key] for key in _ITEM_KEYS} for row in rows]


def _require(condition):
    if not condition:
        raise ValueError


def _unique(pairs):
    obj = dict(pairs)
    _require(len(obj) == len(pairs))
    return obj


def _json(data):
    return json.loads(data.decode("utf-8"), object_pairs_hook=_unique,
                      parse_constant=lambda _: _require(False))


def _string(value):
    _require(isinstance(value, str) and value.strip() and "\0" not in value)
    value.encode("utf-8")
    return value


def _date(value):
    if value is None or value == "":
        return ""
    _require(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)?", value))
    parsed = datetime.fromisoformat(value)
    if parsed.tzinfo:
        parsed.utctimetuple()
    return value


def _participation(record, kind="claude_app"):
    _require(isinstance(record, dict))
    _require(not any(record.get(key) for key in (
        "isSidechain", "agentId", "isAutomated", "automated", "isMeta", "isCompactSummary",
        "isSynthetic", "isApiErrorMessage", "mixed", "partial", "truncated",
        "automation", "isAutomation", "isAgent", "agent_id", "is_sidechain",
    )))
    origins = ("user", "paseo") if kind == "paseo" else ("user", kind, "direct")
    _require(record.get("origin", "user") in origins)
    _require(record.get("complete", True) is True and record.get("userParticipated", True) is True)


def _text(content):
    if isinstance(content, str):
        return _string(content)
    _require(isinstance(content, list) and content)
    parts = []
    for block in content:
        _require(isinstance(block, dict))
        if block["type"] == "text":
            parts.append(_string(block["text"]))
        else:
            _require(block["type"] in (
                "thinking", "redacted_thinking", "tool_use", "tool_result", "image",
                "document", "server_tool_use", "web_search_tool_result",
            ))
    return "\n".join(parts)


def _app_text(msg, counts):
    content = msg.get("content")
    # 블록이 있으면 평문 사본에 섞인 도구 출력이나 추론을 가져오지 않는다.
    if content is None or content == []:
        content = [{"type": "text", "text": msg["text"]}]
    if isinstance(content, str):
        content = [{"type": "text", "text": content}]
    _require(isinstance(content, list) and content)
    parts = []
    for block in content:
        _participation(block)
        if _string(block["type"]) != "text":
            counts["unsupported_blocks"] += 1
            continue
        value = block["text"]
        if isinstance(value, str) and not value.strip():
            counts["blank_blocks"] += 1
        else:
            parts.append(_string(value))
    return "\n".join(parts)


def _app(document, counts, seen):
    if isinstance(document, list):
        document = {"conversations": document}
    _participation(document)
    _require("conversations" in document or "memories" in document)
    conversations = document.get("conversations", [])
    memories = document.get("memories", [])
    _require(isinstance(conversations, list) and isinstance(memories, list))
    for chat in conversations:
        _participation(chat)
        conversation = _string(chat["uuid"])
        branch = _string(chat.get("branch", "main"))
        messages = chat["chat_messages"]
        _require(isinstance(messages, list))
        _require((conversation, branch) not in seen)
        seen.add((conversation, branch))
        rows = []
        for msg in messages:
            _participation(msg)
            role = {"human": "user", "assistant": "assistant"}[msg["sender"]]
            row = dict(conversation=conversation, branch=_string(msg.get("branch", branch)),
                       id=_string(msg["uuid"]), role=role, at=_date(msg.get("created_at")),
                       text=_app_text(msg, counts), modified=_date(msg.get("updated_at")))
            key = (conversation, row["branch"], row["id"])
            _require(key not in seen)
            seen.add(key)
            if row["text"]:
                rows.append(row)
        if not any(row["role"] == "user" for row in rows):
            counts["skipped_conversations"] += 1
            continue
        counts["conversations"] += 1
        counts["messages"] += len(rows)
        yield from rows
    for memory in memories:
        _participation(memory)
        if "conversations_memory" in memory:
            identifier = _string(memory["account_uuid"])
            text = memory["conversations_memory"]
        else:
            identifier = _string(memory["uuid"])
            text = memory["text"]
        key = ("memories", "main", identifier)
        _require(key not in seen)
        seen.add(key)
        yield dict(conversation="memories", branch="main", id=identifier, role="memory",
                   at=_date(memory.get("created_at")), text=_string(text),
                   modified=_date(memory.get("updated_at")))


def _session(data, kind):
    _require(data.endswith(b"\n"))
    session = None
    has_user = False
    for line in io.BytesIO(data):
        record = _json(line)
        _participation(record, kind)
        role = record["type"]
        if role in ("system", "progress", "file-history-snapshot", "queue-operation",
                    "summary", "last-prompt", "permission-mode", "custom-title"):
            continue
        _require(role in ("user", "assistant"))
        conversation = _string(record["sessionId"])
        _require(session is None or session == conversation)
        session = conversation
        message = record["message"]
        _participation(message, kind)
        _require(message["role"] == role)
        text = _text(message["content"])
        if not text or text.lstrip().startswith((
            "<local-command-", "<command-", "<system-reminder>", "<task-notification>",
            "<teammate-message", "<bash-", "<user-prompt-submit-hook>",
        )):
            continue
        has_user |= role == "user"
        yield dict(conversation=conversation, branch=_string(record.get("branch", "main")),
                   id=_string(record["uuid"]), role=role, at=_date(record.get("timestamp")),
                   text=text, modified=_date(record.get("updated_at")))
    _require(has_user)


def _archive(data, counts, seen):
    """분할 파일은 conversations-1-of-2.json처럼 전체 수를 명시해야 한다."""
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        entries = archive.infolist()
        _require(len(entries) <= _MAX_FILES)
        _require(sum(item.file_size for item in entries) <= _MAX_EXPANDED)
        names = set()
        parts = {}
        total = None
        for item in entries:
            name = item.filename
            _require(name == item.orig_filename and name not in names)
            names.add(name)
            _require(stat.S_IFMT(item.external_attr >> 16) in (0, stat.S_IFREG))
            _require(item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED))
            _require(not item.flag_bits & 1)
            if name in ("memories.json", "users.json", "projects.json"):
                continue
            match = re.fullmatch(r"conversations(?:-([1-9]\d*)-of-([1-9]\d*))?\.json", name)
            _require(match)
            number, count = (int(value or 1) for value in match.groups())
            _require(total is None or total == count)
            _require(number <= count <= _MAX_FILES and number not in parts)
            total = count
            parts[number] = item
        _require(len(parts) == total)
        for number in sorted(parts):
            chats = _json(archive.read(parts[number]))
            _require(isinstance(chats, list) and (chats or total == 1))
            yield from _app(chats, counts, seen)
        if "memories.json" in names:
            yield from _app({"memories": _json(archive.read("memories.json"))}, counts, seen)


def parse_import(kind: str, format: str, data: str, *, summary: dict | None = None) -> list[dict]:
    """모든 행이 유효해야 반환한다. 입력값과 파서 예외는 외부에 내지 않는다."""
    try:
        if kind == "claude_app":
            _require(format in ("json", "zip"))
        else:
            _require(kind in ("claude_code", "paseo") and format == "jsonl")
        _require(isinstance(data, str) and len(data) <= 4 * ((_MAX_INPUT + 2) // 3))
        raw = base64.b64decode(data, validate=True)
        _require(0 < len(raw) <= _MAX_INPUT and base64.b64encode(raw).decode("ascii") == data)
        if format == "jsonl":
            rows = list(_session(raw, kind))
            keys = {(row["conversation"], row["branch"], row["id"]) for row in rows}
            _require(rows and len(rows) == len(keys))
            return rows
        counts = dict(conversations=0, messages=0, skipped_conversations=0,
                      blank_blocks=0, unsupported_blocks=0)
        if format == "zip":
            rows = list(_archive(raw, counts, set()))
        else:
            rows = list(_app(_json(raw), counts, set()))
        _require(rows)
        if summary is not None:
            summary.update(counts)
        return rows
    except (ValueError, TypeError, KeyError, RecursionError, OverflowError, OSError,
            zipfile.BadZipFile, NotImplementedError, EOFError, struct.error, zlib.error):
        raise ValueError("invalid_request") from None
