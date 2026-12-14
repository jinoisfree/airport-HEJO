"""금융 대화 전용 모델 조회와 한 번의 전송을 위한 미리보기 검증."""

import asyncio
import hmac
import json
import secrets
import time

from . import finance_ai_context, finance_ai_provider


# 프로세스를 다시 시작하면 이전 미리보기는 재발급받는다.
_PREVIEW_KEY = secrets.token_bytes(32)
_TTL = 300


def _digest(cmd, caps, payload, issued):
    # DB나 요청 로그에 미리보기와 질문을 복제하지 않는다.
    fields = [issued, cmd["revision"], cmd["request_id"], cmd["month"], cmd["text"],
              caps["profile"], caps["provider"], caps["model"], payload]
    data = json.dumps(fields, ensure_ascii=False, separators=(",", ":")).encode()
    return f"{issued:08x}" + hmac.digest(_PREVIEW_KEY, data, "sha256").hex()[:56]


def _payload(state, cmd):
    data = finance_ai_context.build(state, cmd["month"], cmd["text"])
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


class FinanceAI:
    def __init__(self, admin):
        self._admin = admin

    async def capabilities(self, profile):
        row = dict(type="chat_capabilities", profile=profile, provider="", model="",
                   ready="false", reason="unassigned")
        if not profile:
            return row
        try:
            model = (await asyncio.to_thread(self._admin.get_agent_config, profile)).model
        except Exception:
            # 외부 설정 오류에는 계정이나 경로가 들어 있을 수 있다.
            return dict(row, reason="unavailable")
        if not model or not model.id or not model.provider:
            return dict(row, reason="unset")
        reason = finance_ai_provider.readiness(model.provider, model.id)
        return dict(row, provider=model.provider, model=model.id, reason=reason,
                    ready="true" if reason == "ready" else "false")

    def preview(self, state, cmd, caps):
        if caps["ready"] != "true":
            return caps
        payload = _payload(state, cmd)
        return dict(type="chat_preview", profile=caps["profile"], provider=caps["provider"],
                    model=caps["model"], payload=payload,
                    digest=_digest(cmd, caps, payload, int(time.monotonic())))

    def verify(self, state, cmd, caps):
        if caps["ready"] != "true" or cmd.get("consent") != "true":
            raise ValueError
        digest = cmd["digest"]
        issued = int(digest[:8], 16)
        if not 0 <= time.monotonic() - issued < _TTL:
            raise ValueError
        payload = _payload(state, cmd)
        if not hmac.compare_digest(digest, _digest(cmd, caps, payload, issued)):
            raise ValueError
        return payload

    async def analyze(self, caps, payload, *, before_send):
        return await finance_ai_provider.analyze(caps["provider"], caps["model"], payload,
                                                 before_send=before_send)
