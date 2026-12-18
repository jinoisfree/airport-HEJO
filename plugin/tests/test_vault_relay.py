"""같은 실행 환경에서만 직원 잠금 요청을 한 번 접수한다."""

from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace
from unittest.mock import Mock

from harness import async_test, make_env, new_topic, send
from hejo_app import runtime
from hejo_app.head.vault_request_tool import make_handler


def test_profile_changed_during_home_lookup():
    ctx = SimpleNamespace(profile_name="mira")
    relay = Mock(return_value=True)

    def switch_profile():
        ctx.profile_name = "atlas"
        return "mira"

    home = Mock(return_value="mira")
    tool = make_handler(ctx, home, relay)
    home.side_effect = switch_profile
    assert tool({"manager": "bitwarden"}, session_id="session") == '{"ok":false}'
    relay.assert_not_called()


def test_only_validated_manager_reaches_relay():
    args = {"manager": "onepassword"}
    relay = Mock(return_value=True)
    home = Mock(return_value="mira")
    tool = make_handler(SimpleNamespace(profile_name="mira"), home, relay)

    def switch_manager():
        args["manager"] = "bitwarden"
        return "mira"

    home.side_effect = switch_manager
    assert tool(args, session_id="session") == '{"ok":true}'
    relay.assert_called_once_with("mira", "session", "onepassword")


@async_test
async def test_same_process_concurrent_requests(isolated_home):
    def handler(profile):
        return make_handler(SimpleNamespace(profile_name=profile), lambda: profile, runtime.dispatch_vault_request)

    tool = handler("mira")
    args = {"manager": "bitwarden"}
    assert tool(args, session_id="session") == '{"ok":false}'
    async with make_env(isolated_home) as env:
        scope = env.runtime.service.head.scope
        scope.assign("nova", "")
        for profile in ("mira", "atlas"):
            scope.set_managed(profile, True)
        _, topic = await new_topic(env, members=("mira", "atlas"))
        await send(env, topic, "test", to=["mira"])
        await env.idle()
        session = env.fake.calls_of("run_turn")[-1]["session"]
        assert handler("atlas")(args, session_id=session) == '{"ok":false}'
        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda _: tool(args, session_id=session), range(8)))
        assert results.count('{"ok":true}') == 1
        assert results.count('{"ok":false}') == 7
        assert tool({"manager": "onepassword"}, session_id=session) == '{"ok":true}'
