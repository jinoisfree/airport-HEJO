"""헤드가 바꾸는 설정의 전체 길(헤드 도구 → 표 → 저장소 → 화면 응답·이벤트). 갈래별 시험은 서로를 대역으로 쓰고 여기서만 잇는다."""

from __future__ import annotations

from harness import async_test

from .conftest import HEAD, settings_env


@async_test
async def test_settings_desk_is_wired_into_the_server(hermes_home):
    """조립: 헤드의 도구가 같은 창구를 찾고, 바꾼 것이 없는 주제에는 표시가 없다."""
    async with settings_env(hermes_home) as (env, ctx):
        assert env.runtime.head.ops.settings() is ctx.service.head_settings
        assert env.runtime.head.scope.head() == HEAD
        topic = await env.ok(await env.get(f"/topics/{ctx.head_topic_id}"))
        assert "setting_waiting" not in topic and "app_request" not in topic
