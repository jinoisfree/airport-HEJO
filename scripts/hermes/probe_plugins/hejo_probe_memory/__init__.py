"""check-compat.sh --learning 전용. 기억을 저장하거나 대화에 추가하지 않는다."""

from pathlib import Path
from runpy import run_path

from agent.memory_provider import MemoryProvider

# Hermes는 각 플러그인을 독립 패키지로 로드한다. 함께 설치한 기록기만 읽는다.
record = run_path(str(Path(__file__).resolve().parents[1] / "hejo_learning_probe" / "events.py"))["record"]


class ProbeMemory(MemoryProvider):
    @property
    def name(self):
        return "hejo_probe_memory"

    def is_available(self):
        return True

    def get_tool_schemas(self):
        return []

    def handle_tool_call(self, tool_name, args, **kwargs):
        raise ValueError("관측 제공자는 도구를 제공하지 않습니다")

    def get_config_schema(self):
        return []

    def initialize(self, session_id, **kwargs):
        record("memory", "initialize", {"session_id": session_id, **kwargs}, {})

    def prefetch(self, query, **kwargs):
        record("memory", "prefetch", {"query": query, **kwargs}, {})
        return ""

    def sync_turn(self, *args, **kwargs):
        arguments = dict(zip(("user_content", "assistant_content"), args), **kwargs)
        record("memory", "sync_turn", arguments, {})

    def on_pre_compress(self, messages, **kwargs):
        record("memory", "on_pre_compress", {"messages": messages, **kwargs}, {})

    def on_memory_write(self, *args, **kwargs):
        arguments = dict(zip(("action", "target", "content", "metadata"), args), **kwargs)
        record("memory", "on_memory_write", arguments, {
            "action": arguments["action"],
            "target": arguments["target"],
            "content_len": len(arguments["content"] or ""),
        })


def register(ctx):
    ctx.register_memory_provider(ProbeMemory())
