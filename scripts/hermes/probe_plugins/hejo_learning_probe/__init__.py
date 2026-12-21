"""check-compat.sh --learning 전용. 훅의 동작이나 반환값에 개입하지 않는다."""

import logging
from collections.abc import Mapping
from functools import partial

from .events import record


def _observe(event, /, **kwargs):
    try:
        if event == "pre_background_review":
            extra = {"review_memory": kwargs["review_memory"]}
        elif event == "post_compaction":
            extra = {key: kwargs.get(key) or "" for key in ("kind", "reason", "old_session_id")}
        elif event == "post_llm_call":
            signals = kwargs.get("review_signals")
            extra = {}
            for key in ("memory_review_due", "skill_review_due"):
                value = signals.get(key) if isinstance(signals, Mapping) else None
                extra[key] = value if isinstance(value, bool) else None
        else:
            extra = {key: kwargs.get(key) or "" for key in ("action", "skill_name")}
        record("hook", event, kwargs, extra)
    except Exception:
        logging.getLogger(__name__).warning("학습 훅 기록 실패 (%s)", event)


def register(ctx):
    for event in ("pre_background_review", "post_compaction", "on_skill_lifecycle", "post_llm_call"):
        ctx.register_hook(event, partial(_observe, event))
