"""수락 시험: 브라우저 도구를 실제로 시작한 전달에서만 일반 미리보기를 연다.

기대값의 출처는 `docs/changes/1095f6b5-fde3-4b76-a0fc-21d01a54cc9d/handoff.md` 2절의 수락 기준(AC-1~8)과 8절의 수락 시험 명세,
계약 6절 **헤드 브라우저 미리보기**다. 이어 물은 답의 화면(밀려남)은 `docs/changes/565b4e38-3a14-4d87-a9e8-38c98452280c/handoff.md`의
AC-2.1~2.3이다. 공개 HTTP 경로와 대역 Hermes(게이트웨이 프레임 → 활동 사건)로 본다. 화면 촬영과 브라우저
전송은 대역으로 바꾸고 호출 횟수를 센다. DB를 직접 고치는 곳은 자격 상실 주입(`lose`) 하나뿐이다.

실행: `cd plugin && PYTHONPATH=".:tests:../tests/acceptance" uv run pytest ../tests/acceptance/browser_preview_used.py`
"""

from __future__ import annotations

from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from fake_hermes import Complete, Gate, ToolEnd, ToolGenerating, ToolStart, Wait
from harness import async_test, make_env, messages, settle, wait_for
from head.test_acceptance_delegation import HEAD, rows, stage, store_of, tool, turns
from hejo_app.head import browser_cdp

EMPTY = {"frame": None}
VIEW = browser_cdp.View(b"\xff\xd8\xffshot\xff\xd9", "http://127.0.0.1:9", "P1", "ws://127.0.0.1:9/devtools/page/P1",
                        800, 600, loader_id="L1")
BROWSER = [ToolStart("b1", "browser_exec"), ToolEnd("b1", "browser_exec")]


@pytest.fixture(autouse=True)
def temporary_home(tmp_path, monkeypatch):
    """임시 HOME·HERMES_HOME에서만 돈다(조작 권한의 잠금 파일 등이 실제 홈에 닿지 않게)."""
    for name, folder in (("HOME", "home"), ("HERMES_HOME", "hermes_home")):
        (tmp_path / folder).mkdir(mode=0o700, exist_ok=True)
        monkeypatch.setenv(name, str(tmp_path / folder))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)


@pytest.fixture
def cdp(monkeypatch):
    """촬영과 전송의 대역. `sent()`는 브라우저에 보낸 횟수(누르기·숫자판·입력)다."""
    fakes = SimpleNamespace(
        capture=AsyncMock(return_value=VIEW), click=AsyncMock(return_value=True),
        digits=AsyncMock(return_value=2), input=AsyncMock(return_value=True), activate=AsyncMock(return_value=True))
    monkeypatch.setattr(browser_cdp, "capture_profile_view", fakes.capture)
    monkeypatch.setattr(browser_cdp, "click", fakes.click)
    monkeypatch.setattr(browser_cdp, "press_digits", fakes.digits)
    monkeypatch.setattr(browser_cdp, "preview_input", fakes.input)
    monkeypatch.setattr(browser_cdp, "activate_view", fakes.activate)
    fakes.sent = lambda: fakes.click.await_count + fakes.digits.await_count + fakes.input.await_count
    return fakes


class Turn:
    """한 직원의 턴 하나를 단계마다 문으로 끊어 진행한다. 마지막 문(`finish`)을 열면 답이 끝난다."""

    def __init__(self, env, profile, phases):
        self.env, self.profile = env, profile
        self.gates = [Gate() for _ in phases]
        self.end = Gate()
        steps = []
        for gate, phase in zip(self.gates, phases):
            steps += [Wait(gate), *phase]
        env.fake.script(profile, *steps, Wait(self.end), Complete(text="끝"))
        self.before = len(turns(env, profile))
        self.topic = self.delivery = None

    async def started(self, topic=None):
        """턴이 시작돼 답 메시지가 생길 때까지 기다리고 그 전달을 기억한다. `topic`이 없으면 DB에서 그 직원의 수행 중 전달을 찾는다."""
        await wait_for(lambda: len(turns(self.env, self.profile)) > self.before)
        await settle(self.env)
        [row] = rows(self.env, "SELECT id, topic_id FROM deliveries WHERE recipient_profile = ? AND state = 'running' "
                               "AND steer_of IS NULL" + (" AND topic_id = ?" if topic else ""),
                     (self.profile, topic) if topic else (self.profile,))
        self.topic, self.delivery = row["topic_id"], row["id"]
        return self

    async def step(self, index):
        self.gates[index].open()
        for _ in range(3):
            await settle(self.env)

    async def finish(self):
        for gate in self.gates:
            gate.open()
        self.end.open()
        await wait_for(lambda: rows(self.env, "SELECT state FROM deliveries WHERE id = ?", (self.delivery,))[0]["state"]
                       in ("done", "failed"), timeout=10)
        await settle(self.env)

    @property
    def preview(self):
        return f"/topics/{self.topic}/deliveries/{self.delivery}/browser-preview"

    async def activities(self):
        [reply] = [m for m in await messages(self.env, self.topic) if m.get("delivery_id") == self.delivery
                   and m["author_kind"] == "agent"]
        return reply


async def head_turn(env, topic, *phases):
    turn = Turn(env, HEAD, phases)
    await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "작업해 줘", "to": [HEAD]}), 201)
    return await turn.started(topic)


async def read(env, turn):
    response = await env.get(turn.preview)
    assert response.headers["cache-control"] == "no-store"
    return await env.ok(response)


async def assert_empty(env, turn, cdp):
    """화면 없음이고 그 조회가 화면을 찍지 않았다."""
    before = cdp.capture.await_count
    assert await read(env, turn) == EMPTY
    assert cdp.capture.await_count == before


async def assert_frame(env, turn, profile):
    frame = await read(env, turn)
    assert frame["frame"] and frame["frame_id"] and frame["profile"] == profile
    return frame


def lose(env, turn):
    """자격 상실 주입. 운영에서는 생기지 않는 상태이며 발급 뒤 재검사를 공개 경로에서 보려는 것이다."""
    store_of(env).run("UPDATE deliveries SET browser_used = 0 WHERE id = ?", (turn.delivery,))


# -- 1. 비브라우저 답 (AC-1) ---------------------------------------------------------------------------------------
@async_test
async def test_answer_without_browser_tool_never_opens_preview(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, [], [ToolStart("w1", "web_search"), ToolEnd("w1", "web_search")])
        await turn.step(0)
        await assert_empty(env, turn, cdp)
        await turn.step(1)
        await assert_empty(env, turn, cdp)
        await turn.finish()
        await assert_empty(env, turn, cdp)
        assert cdp.capture.await_count == 0


# -- 2. 브라우저 답 (AC-2) -----------------------------------------------------------------------------------------
@async_test
async def test_answer_with_browser_tool_keeps_preview_until_a_newer_turn_uses_the_browser(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        first = await head_turn(env, topic, [ToolStart("b1", "browser_exec")], [ToolEnd("b1", "browser_exec")])
        await assert_empty(env, first, cdp)  # 아직 도구 사건이 오지 않았다
        await first.step(0)
        await assert_frame(env, first, HEAD)
        await first.step(1)
        await assert_frame(env, first, HEAD)
        await first.finish()
        await assert_frame(env, first, HEAD)  # 답이 끝난 뒤에도

        second = await head_turn(env, topic, [])
        await second.step(0)
        await assert_empty(env, second, cdp)  # 새 전달은 브라우저를 쓰지 않았다
        frame = await assert_frame(env, first, HEAD)  # 이어 물어도 보던 화면이 살아 있고 조작된다
        assert await env.ok(await _click(env, first, frame)) == {"clicked": True}
        await second.finish()

        failed = await head_turn(env, topic, [ToolStart("b2", "browser_cdp"), ToolEnd("b2", "browser_cdp", error="boom")])
        frame = await assert_frame(env, first, HEAD)  # 아직 도구가 시작되지 않았다
        await failed.step(0)
        await assert_frame(env, failed, HEAD)  # 실패한 도구도 시작한 것이다
        sent = cdp.sent()
        assert (await _click(env, first, frame)).status_code == 409 and cdp.sent() == sent
        await assert_empty(env, first, cdp)
        await failed.finish()

        last = await head_turn(env, topic, [])
        await last.finish()
        await assert_empty(env, first, cdp)  # 한번 밀려나면 되살아나지 않는다
        await assert_frame(env, failed, HEAD)


@async_test
async def test_control_survives_a_newer_turn_using_the_browser_until_released(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        first = await head_turn(env, topic, BROWSER)
        await first.finish()
        frame = await assert_frame(env, first, HEAD)
        assert await env.ok(await _take(env, first, frame)) == {"owner": "user"}
        second = await head_turn(env, topic, BROWSER)
        await second.step(0)
        env.client.headers["X-Hejo-Control"] = "ab" * 32
        try:
            frame = await assert_frame(env, first, HEAD)
            assert await env.ok(await _input(env, first, frame)) == {"applied": True}
        finally:
            assert await env.ok(await env.post(first.preview + "/control", {"action": "release"})) == {"owner": "ai"}
            del env.client.headers["X-Hejo-Control"]
        await assert_empty(env, first, cdp)
        await assert_frame(env, second, HEAD)
        await second.finish()


@async_test
async def test_secure_input_tool_start_opens_preview(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, [ToolStart("s1", "hejo_secure_input")])
        await turn.step(0)
        await assert_frame(env, turn, HEAD)
        await turn.finish()


# -- 3. 생성만 (AC-3) ----------------------------------------------------------------------------------------------
@async_test
async def test_generating_only_never_opens_preview_even_after_the_answer_ends(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, [ToolGenerating("browser_exec")])
        await turn.step(0)
        await assert_empty(env, turn, cdp)
        assert [a["name"] for a in (await turn.activities())["activities"]] == ["browser_exec"]  # 활동 기록은 그대로다
        await turn.finish()
        await assert_empty(env, turn, cdp)
        assert cdp.capture.await_count == 0


@async_test
async def test_preview_opens_at_the_real_start_after_generating(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, [ToolGenerating("browser_exec")], [ToolStart("b1", "browser_exec")],
                               [ToolGenerating("web_search")])
        await turn.step(0)
        await assert_empty(env, turn, cdp)
        await turn.step(1)
        await assert_frame(env, turn, HEAD)
        assert [a["name"] for a in (await turn.activities())["activities"]] == ["browser_exec"]  # 한 줄로 합쳐진다
        await turn.finish()

        other = await head_turn(env, topic, [ToolGenerating("web_search")])
        await other.step(0)
        await assert_empty(env, other, cdp)
        await other.finish()


# -- 4. 자격 상실 뒤 조작 (AC-4) -----------------------------------------------------------------------------------
async def _click(env, turn, frame):
    return await env.post(turn.preview + "/click", {"frame_id": frame["frame_id"], "x": .5, "y": .5})


async def _keypad(env, turn, frame):
    return await env.post(turn.preview + "/keypad", {"frame_id": frame["frame_id"], "digits": "12"})


async def _input(env, turn, frame):
    return await env.post(turn.preview + "/input", {"frame_id": frame["frame_id"], "text": "a"})


async def _take(env, turn, frame):
    env.client.headers["X-Hejo-Control"] = "ab" * 32
    try:
        return await env.post(turn.preview + "/control", {"action": "take", "frame_id": frame["frame_id"]})
    finally:
        del env.client.headers["X-Hejo-Control"]


OPERATIONS = {
    "click": (_click, {"clicked": True}, 1),
    "keypad": (_keypad, {"pressed": 2}, 1),
    "input": (_input, {"applied": True}, 1),
    "take": (_take, {"owner": "user"}, 0),
}


@pytest.mark.parametrize("operation", list(OPERATIONS))
@pytest.mark.parametrize("lost", [False, True], ids=["control", "lost"])
@async_test
async def test_operation_with_issued_frame_follows_browser_use(tmp_path, cdp, operation, lost):
    """대조군과 상실군은 준비가 같고 `browser_used` 값 하나만 다르다. 발급받은 화면 번호로 조회 없이 한 번 조작한다."""
    act, success, sends = OPERATIONS[operation]
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, BROWSER)
        await turn.step(0)
        frame = await assert_frame(env, turn, HEAD)  # 조회 한 번: 소비되지 않았고 권한을 가져온 적이 없다
        assert cdp.capture.await_count == 1 and cdp.sent() == 0
        if lost:
            lose(env, turn)
        response = await act(env, turn, frame)
        try:
            if not lost:
                assert await env.ok(response) == success
                assert cdp.sent() == sends
                return
            assert response.status_code == 409 and response.json()["error"]["code"] == "preview_stale"
            assert cdp.sent() == 0 and cdp.activate.await_count == 0
            await assert_empty(env, turn, cdp)
            # 권한이 생기지 않았다: 조작 권한 표식 없이도 조회가 거절되지 않는다(위 조회가 200).
        finally:
            if operation == "take" and not lost:
                env.client.headers["X-Hejo-Control"] = "ab" * 32
                await env.post(turn.preview + "/control", {"action": "release"})
                del env.client.headers["X-Hejo-Control"]
            await turn.finish()


# -- 5. 상한 경계 (AC-5) -------------------------------------------------------------------------------------------
def _searches(count):
    steps = []
    for index in range(count):
        steps += [ToolStart(f"w{index}", "web_search"), ToolEnd(f"w{index}", "web_search")]
    return steps


@async_test
async def test_truncated_activities_without_browser_never_open_preview(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, _searches(51))
        await turn.step(0)
        assert (await turn.activities())["activities_truncated"] is True
        await assert_empty(env, turn, cdp)
        await turn.finish()
        await assert_empty(env, turn, cdp)
        assert cdp.capture.await_count == 0


@async_test
async def test_preview_survives_when_the_browser_activity_row_is_trimmed(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        turn = await head_turn(env, topic, BROWSER + _searches(50))
        await turn.step(0)
        reply = await turn.activities()
        assert reply["activities_truncated"] is True
        assert "browser_exec" not in [a["name"] for a in reply["activities"]]
        await assert_frame(env, turn, HEAD)
        await turn.finish()


# -- 6. 위임 직원 (AC-6·7) -----------------------------------------------------------------------------------------
def _connect(session, project, profile):
    linked = tool(session, action="connect", profile=profile, project_id=project, title=f"{profile} 일", instruction="해 줘")
    assert linked["ok"], linked


@async_test
async def test_delegated_staff_preview_needs_that_staff_to_use_the_browser(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        head = await head_turn(env, topic, BROWSER)
        await head.step(0)
        await assert_frame(env, head, HEAD)
        session = turns(env, HEAD)[-1]["session"]

        atlas = Turn(env, "atlas", [[ToolStart("a1", "browser_exec")]])
        _connect(session, project, "atlas")
        await atlas.started()
        # (가) 지금 규칙의 주인은 atlas인데 브라우저를 쓰지 않았다. 헤드 화면으로 대체하지 않는다.
        await assert_empty(env, head, cdp)
        # (나)
        await atlas.step(0)
        await assert_frame(env, head, "atlas")

        mira = Turn(env, "mira", [[ToolStart("m1", "browser_exec")]])
        _connect(session, project, "mira")
        await mira.started()
        # (라) 가장 최근 위임의 직원(mira)만 브라우저를 쓰지 않았다. atlas·헤드 화면으로 대체하지 않는다.
        await assert_empty(env, head, cdp)
        await mira.step(0)
        await assert_frame(env, head, "mira")
        await mira.finish()
        await assert_frame(env, head, "atlas")  # 지금 규칙: 수행 중인 다음 위임
        # (다)
        await atlas.finish()
        await assert_frame(env, head, HEAD)
        await head.finish()


@async_test
async def test_staff_of_a_newer_turn_replaces_the_old_preview(tmp_path, cdp):
    """이전 답의 직원이 아직 일하는 중이어도 새 답의 직원이 브라우저를 시작하면 새 답으로 옮겨 간다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        first = await head_turn(env, topic, BROWSER)
        await first.step(0)
        atlas = Turn(env, "atlas", [BROWSER])
        _connect(turns(env, HEAD)[-1]["session"], project, "atlas")
        await atlas.started()
        await atlas.step(0)
        await first.finish()
        await assert_frame(env, first, "atlas")

        second = await head_turn(env, topic, [])
        mira = Turn(env, "mira", [BROWSER])
        _connect(turns(env, HEAD)[-1]["session"], project, "mira")
        await mira.started()
        await assert_frame(env, first, "atlas")
        await mira.step(0)
        await assert_empty(env, first, cdp)
        await assert_frame(env, second, "mira")
        await second.finish()
        await mira.finish()
        await assert_empty(env, first, cdp)  # 새 답의 직원이 끝난 뒤에도
        await atlas.finish()
        await assert_empty(env, first, cdp)


@async_test
async def test_head_frame_is_stale_once_a_delegated_staff_turn_runs(tmp_path, cdp):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        head = await head_turn(env, topic, BROWSER)
        await head.step(0)
        frame = await assert_frame(env, head, HEAD)
        atlas = Turn(env, "atlas", [[ToolStart("a1", "browser_exec")]])
        _connect(turns(env, HEAD)[-1]["session"], project, "atlas")
        await atlas.started()
        await atlas.step(0)
        response = await _click(env, head, frame)
        assert response.status_code == 409 and response.json()["error"]["code"] == "preview_stale"
        assert cdp.sent() == 0
        await atlas.finish()
        await head.finish()


# -- 7. 인증 차단 (AC-8) -------------------------------------------------------------------------------------------
@async_test
async def test_blocked_profile_hides_preview_even_after_browser_use(tmp_path, cdp, monkeypatch):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        blocked: set[tuple[str, str]] = set()
        monkeypatch.setattr(env.runtime.service.secure_browser_sessions, "blocks_preview",
                            lambda profile, topic_id: (profile, topic_id) in blocked)
        head = await head_turn(env, topic, BROWSER)
        await head.step(0)
        await assert_frame(env, head, HEAD)
        blocked.add((HEAD, topic))
        await assert_empty(env, head, cdp)
        blocked.clear()

        atlas = Turn(env, "atlas", [[ToolStart("a1", "browser_exec")]])
        _connect(turns(env, HEAD)[-1]["session"], project, "atlas")
        await atlas.started()
        await atlas.step(0)
        await assert_frame(env, head, "atlas")
        blocked.add(("atlas", atlas.topic))
        await assert_empty(env, head, cdp)  # 헤드 화면으로 대체하지 않는다
        blocked.clear()
        await atlas.finish()
        await head.finish()
