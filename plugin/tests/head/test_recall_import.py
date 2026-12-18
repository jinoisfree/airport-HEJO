"""실제 계정·파일 접근 없이 합성 내보내기 자료를 변환한다."""

import base64
import io
import json
import stat
import zipfile

import pytest

from hejo_app.head import recall_import
from hejo_app.head.recall_import import parse_import, export_items


def encoded(data):
    if not isinstance(data, bytes):
        data = json.dumps(data).encode()
    return base64.b64encode(data).decode()


def chat(identifier="c"):
    return {"uuid": identifier, "chat_messages": [
        {"uuid": "a", "sender": "human", "text": "  오늘 일정  ", "content": [],
         "created_at": "2026-01-01T02:03:04Z", "updated_at": "2026-01-01T12:03:04+09:00"},
        {"uuid": "b", "sender": "assistant", "text": "제외",
         "content": [{"type": "thinking", "text": "제외"}, {"type": "text", "text": "답변"}]},
        {"uuid": "d", "sender": "human", "text": "제외",
         "content": [{"type": "tool_result", "text": "제외"}]},
    ]}


def archive(*members):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w", zipfile.ZIP_DEFLATED) as zipped:
        for name, body in members:
            zipped.writestr(name, body if isinstance(body, bytes) else json.dumps(body))
    return encoded(stream.getvalue())


def test_app_and_export_only_public_fields():
    first, second = parse_import("claude_app", "json", encoded([chat()]))
    assert first == dict(conversation="c", branch="main", id="a", role="user",
                         at="2026-01-01T02:03:04Z", modified="2026-01-01T12:03:04+09:00",
                         text="  오늘 일정  ")
    assert second["text"] == "답변"
    assert export_items([dict(second, source="app", internal="제외")]) == [
        dict(id="b", source="app", conversation="c", branch="main",
             role="assistant", at="", text="답변")]


@pytest.mark.parametrize("fmt", ["json", "zip"])
def test_app_counts_only_retained_messages_and_all_excluded_blocks(fmt):
    kept = chat()
    kept["chat_messages"][0]["content"] = [
        dict(type="text", text=" 첫째 "), dict(type="text", text="\t"),
        dict(type="future", text="제외"), dict(type="text", text="둘째")]
    skipped = dict(uuid="skip", chat_messages=[
        dict(uuid="a", sender="human", text=" ", content=[]),
        dict(uuid="b", sender="human", text=""),
        dict(uuid="c", sender="assistant", text="제외"),
        dict(uuid="d", sender="human", text="제외", content=[dict(type="image")])])
    empty = dict(uuid="empty", chat_messages=[])
    memories = [dict(uuid="memory", text="기억")]
    if fmt == "zip":
        data = archive(("conversations-1-of-2.json", [skipped, empty]),
                       ("conversations-2-of-2.json", [kept]), ("memories.json", memories))
    else:
        data = encoded(dict(conversations=[skipped, empty, kept], memories=memories))
    summary = {}
    rows = parse_import("claude_app", fmt, data, summary=summary)
    assert [row["text"] for row in rows] == [" 첫째 \n둘째", "답변", "기억"]
    assert summary == dict(conversations=1, messages=2, skipped_conversations=2,
                           blank_blocks=3, unsupported_blocks=4)


@pytest.mark.parametrize("change", [
    dict(uuid=""), dict(sender="unknown"), dict(branch=""), dict(created_at="bad"),
    dict(updated_at="bad"), dict(userParticipated=False), dict(automated=True),
    dict(content=[{}]), dict(content=[dict(type=1)]), dict(content=[dict(type="text")]),
    dict(content=[dict(type="image", partial=True)]), dict(content=[dict(type="text", text=1)]),
    dict(content=[], text=[]), dict(content=[None]), dict(content=[dict(type="mixed", mixed=True)]),
])
def test_skipped_messages_still_validated(change):
    msg = dict(uuid="s", sender="human", content=[dict(type="image")])
    msg.update(change)
    summary = {}
    with pytest.raises(ValueError, match="^invalid_request$"):
        parse_import("claude_app", "json", encoded([chat(), dict(uuid="skip", chat_messages=[msg])]),
                     summary=summary)
    assert summary == {}


def test_skipped_duplicates_and_empty_result_reject_entire_input():
    empty = dict(uuid="skip", chat_messages=[])
    skipped = dict(uuid="skip", chat_messages=[dict(uuid="a", sender="human", text=" ")])
    duplicate = chat()
    duplicate["chat_messages"].append(dict(uuid="d", sender="assistant", text="답변"))
    for data in (archive(("conversations.json", [skipped])),
                 archive(("conversations.json", [duplicate])),
                 archive(("conversations-1-of-2.json", [chat(), empty]),
                         ("conversations-2-of-2.json", [skipped]))):
        summary = {}
        with pytest.raises(ValueError, match="^invalid_request$"):
            parse_import("claude_app", "zip", data, summary=summary)
        assert summary == {}


def test_split_and_memory():
    data = archive(("conversations-2-of-2.json", [chat("two")]),
                   ("memories.json", [{"account_uuid": "sample", "conversations_memory": "약속"}]),
                   ("conversations-1-of-2.json", [chat()]), ("projects.json", [{"text": "제외"}]))
    rows = parse_import("claude_app", "zip", data)
    assert [(row["conversation"], row["text"]) for row in rows] == [
        ("c", "  오늘 일정  "), ("c", "답변"), ("two", "  오늘 일정  "), ("two", "답변"),
        ("memories", "약속")]
    assert rows[-1]["role"] == "memory"


@pytest.mark.parametrize("members", [
    [("conversations-1-of-2.json", [chat()])],
    [("conversations-1-of-2.json", [chat()]), ("conversations-2-of-2.json", b"{")],
    [("conversations-1-of-2.json", [chat()]), ("conversations-2-of-2.json", [chat()])],
    [("conversations.json", [chat()]), ("../other.json", [])],
    [("conversations.json", [chat()]), ("conversations-1-of-1.json", [chat("two")])],
    [("conversations.json", [chat()]), ("memories.json", [{"mixed": True, "text": "제외"}])],
])
def test_bad_bundle_rejected_as_a_whole(members):
    with pytest.raises(ValueError, match="^invalid_request$"):
        parse_import("claude_app", "zip", archive(*members))


def test_link_and_expansion_limit(monkeypatch):
    link = zipfile.ZipInfo("conversations.json")
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    with pytest.raises(ValueError):
        parse_import("claude_app", "zip", archive((link, [chat()])))
    monkeypatch.setattr(recall_import, "_MAX_EXPANDED", 100)
    with pytest.raises(ValueError):
        parse_import("claude_app", "zip", archive(("conversations.json", [chat()])))


def line(identifier="a", role="user", content="질문", **extra):
    record = dict(type=role, sessionId="s", uuid=identifier,
                  message=dict(role=role, content=content), **extra)
    return json.dumps(record).encode() + b"\n"


@pytest.mark.parametrize("kind", ["paseo", "claude_code"])
def test_session_retains_strict_text_rules_without_summary(kind):
    summary = {}
    parse_import(kind, "jsonl", encoded(line()), summary=summary)
    assert summary == {}
    for content in (" ", [dict(type="text", text="")], [dict(type="future")]):
        with pytest.raises(ValueError):
            parse_import(kind, "jsonl", encoded(line() + line("b", content=content)))


@pytest.mark.parametrize("kind", ["paseo", "claude_code"])
def test_session_filters_control_and_tool_blocks(kind):
    data = (line() + line("b", "assistant", [{"type": "tool_use", "text": "제외"}])
            + line("c", content=[{"type": "tool_result", "text": "제외"}])
            + line("d", content="<local-command-stdout>제외")
            + b'{"type":"progress","text":"ignore"}\n'
            + line("e", "assistant", [{"type": "thinking", "text": "제외"},
                                     {"type": "text", "text": "답변"}], branch="alternate"))
    rows = parse_import(kind, "jsonl", encoded(data))
    assert [(r["branch"], r["text"]) for r in rows] == [("main", "질문"), ("alternate", "답변")]


def test_paseo_does_not_mix_with_direct_source():
    data = encoded(line(origin="paseo"))
    assert parse_import("paseo", "jsonl", data)[0]["text"] == "질문"
    with pytest.raises(ValueError):
        parse_import("claude_code", "jsonl", data)
    with pytest.raises(ValueError):
        parse_import("paseo", "jsonl", encoded(line(userParticipated=False)))


@pytest.mark.parametrize("suffix", [
    line("b")[:-1], b"{\n", line("b", automated=True), line("b", isSidechain=True),
    line("b", agentId="agent"), line("b", isMeta=True), line("b", timestamp="invalid"),
    line("b", content=[{"type": "unknown", "text": "제외"}]), line("a"),
    b'{"type":"user","type":"progress"}\n',
])
def test_reject_partial_mixed_and_duplicate_then_retry(suffix):
    with pytest.raises(ValueError, match="^invalid_request$"):
        parse_import("claude_code", "jsonl", encoded(line() + suffix))
    assert len(parse_import("claude_code", "jsonl", encoded(line()))) == 1


@pytest.mark.parametrize("kind,fmt,data", [
    ("unknown", "json", encoded([chat()])), ("claude_app", "json", "abc!"),
    ("claude_app", "json", encoded({"unexpected": []})), ("claude_app", "zip", encoded(b"bad")),
    ("claude_code", "jsonl", encoded(line("b", "assistant"))),
])
def test_unknown_and_invalid_formats(kind, fmt, data):
    with pytest.raises(ValueError, match="^invalid_request$"):
        parse_import(kind, fmt, data)
