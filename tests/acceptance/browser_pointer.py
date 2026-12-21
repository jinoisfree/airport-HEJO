"""AI 포인터 수락 시험(plan.md 5.5, AC-09a~f, AC-10a~c, 시나리오 7·8·11·12·13). 실제 Chromium, 새 전송 형식만.

- AI 도구 구간은 게이트웨이 훅 대신 시험이 `hejo_app.head.browser_activity.enter/leave`를 직접 불러 연다. 같은 프로세스에서도
  `started`는 다른 파일 기술자의 공유 잠금을 보고 열림을 읽는다(flock은 열린 파일 단위라서). 화면 주인 세션은 서버와 같은 조회
  `head.mem.hermes_session(주제, 프로필)`로 얻는다.
- 시험은 플러그인과 Chromium 사이에 기록용 CDP 중계(browser_stream.Relay)를 둔다. 리스너 설치·제거 명령과 바인딩 알림을 보고,
  AC-09f②③에서는 바인딩 알림을 붙잡았다 놓는다. 시험 자신의 입력(CDP `Input.dispatchMouseEvent`)은 중계를 거치지 않고 브라우저에
  직접 보낸다.
- 좌표는 일부러 흔하지 않은 값을 쓰고, 끝에 로그(caplog)와 임시 HERMES_HOME 아래 파일에 그 문자열이 없는지 본다(AC-10c).
"""

import asyncio
import json
import logging
import secrets
import time
from time import monotonic

import pytest

from browser_stream import (FORMAT, HEAD, NEW_ONLY, Relay, Wire, _emit, _note, _preview_path, isolated,  # noqa: F401
                            launch, marker_page, picture)
from harness import MOUNT_PREFIX, async_test
from hejo_app.head import browser_activity, browser_cdp
from test_browser_direct_handoff import _tab, take_preview
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _evaluate

# 시험이 쓰는 좌표(CSS px). 로그·파일에 이 값과 비율이 남으면 안 된다.
A = (337.5, 211.5)
B = (523.25, 401.75)


def _secrets(view):
    values = []
    for x, y in (A, B):
        values += [repr(x), repr(y), repr(x / view[0]), repr(y / view[1])]
    return values


async def mouse(conn, session, kind: str, point) -> None:
    x, y = point
    if kind == "move":
        await conn.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y}, session)
        return
    for step, buttons in (("mousePressed", 1), ("mouseReleased", 0)):
        await conn.call("Input.dispatchMouseEvent", {"type": step, "x": x, "y": y, "button": "left",
                                                     "clickCount": 1, "buttons": buttons}, session)


def pointers(wire: Wire, start: int = 0) -> list[dict]:
    return [r.header["pointer"] for r in wire.records[start:] if r.kind == "pointer"]


async def expect(wire: Wire, start: int, kind: str, timeout: float = 2.0) -> dict:
    _, record = await wire.wait_for(lambda r: r.kind == "pointer" and r.header["pointer"]["kind"] == kind,
                                    timeout, start)
    return record.header["pointer"]


async def none(wire: Wire, start: int, seconds: float = 0.5) -> list[dict]:
    await asyncio.sleep(seconds)
    return pointers(wire, start)


async def until(predicate, timeout: float = 5.0) -> None:
    deadline = monotonic() + timeout
    while not predicate():
        assert monotonic() < deadline, "기다린 조건이 오지 않았다"
        await asyncio.sleep(0.02)


def _installs(relay: Relay, method: str = "Runtime.addBinding") -> int:
    return sum(1 for _, _, m in relay.methods if m == method)


def _leaks(caplog, root, view) -> list[str]:
    """AC-10c: 시험이 쓴 좌표 문자열이 로그·임시 홈 아래 파일에 있는가."""
    found = []
    text = caplog.text
    for value in _secrets(view):
        if value in text:
            found.append(f"log:{value}")
    for path in root.parent.rglob("*"):
        if path.is_file() and not path.is_symlink():
            try:
                data = path.read_bytes()
            except OSError:
                continue
            for value in _secrets(view):
                if value.encode() in data:
                    found.append(f"{path.relative_to(root.parent)}:{value}")
    return found


@async_test
async def test_ai_pointer_window(isolated, monkeypatch, caplog):
    """AC-09a·b·c·d·e·f①②③, AC-10c."""
    if FORMAT != "frames":
        pytest.skip(NEW_ONLY)
    caplog.set_level(logging.DEBUG, logger="hejo_app")
    root = isolated
    out = {}
    page = marker_page()
    async with launch(page) as (conn, session, endpoint, binding):
        async with Relay(endpoint) as relay:
            monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: relay.endpoint)
            view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
            async with gateway(root) as (call, env, topic):
                preview = await _preview_path(env, topic)
                owner_session = env.runtime.service.head.mem.hermes_session(topic, HEAD)
                out["owner_session_known"] = bool(owner_session)
                assert owner_session, "화면 주인의 Hermes 세션을 구하지 못했다"

                async def enter(name=owner_session):
                    # 서버는 `생성 시각 − 어긋남 − 2ms ≥ 구간 시작`만 받는다(5.5). 구간을 연 직후 1~2ms 안에 만든 이벤트는
                    # 설계상 버려지므로, AI 도구가 실제로 입력을 보내기까지의 간격처럼 잠깐 둔 뒤 입력한다.
                    browser_activity.enter(HEAD, name)
                    await asyncio.sleep(0.02)

                def leave(name=owner_session):
                    browser_activity.leave_session(HEAD, name)

                async with Wire(env.app, MOUNT_PREFIX + preview) as wire:
                    assert wire.status == 200 and wire.mode == "frames"
                    await wire.wait_for(lambda r: r.kind == "verified", 10)
                    await until(lambda: _installs(relay) >= 1)

                    async def alive(point):
                        """양성 대조: 구간 안의 실제 이동은 나온다(앞선 0건이 수집 중단 때문이 아님을 보인다)."""
                        await enter()
                        start = len(wire.records)
                        await mouse(conn, session, "move", point)
                        try:
                            return await expect(wire, start, "move")
                        finally:
                            leave()

                    # AC-09a: 구간 안의 실제 이동·누름 → 같은 좌표(±1 CSS px)의 move·click.
                    await enter()
                    start = len(wire.records)
                    await mouse(conn, session, "move", A)
                    moved = await expect(wire, start, "move")
                    start2 = len(wire.records)
                    await mouse(conn, session, "click", B)
                    clicked = await expect(wire, start2, "click")
                    leave()
                    out["AC-09a"] = {"move_err_px": [round(moved["x"] * view[0] - A[0], 3), round(moved["y"] * view[1] - A[1], 3)],
                                     "click_err_px": [round(clicked["x"] * view[0] - B[0], 3),
                                                      round(clicked["y"] * view[1] - B[1], 3)]}
                    _note(f"[AC-09a] {out['AC-09a']}")
                    assert all(abs(v) <= 1 for v in out["AC-09a"]["move_err_px"] + out["AC-09a"]["click_err_px"])

                    # AC-09b: 구간 밖의 같은 이벤트 → 0건.
                    start = len(wire.records)
                    await mouse(conn, session, "move", B)
                    await mouse(conn, session, "click", A)
                    out["AC-09b"] = {"outside": await none(wire, start), "alive": bool(await alive(A))}
                    _note(f"[AC-09b] {out['AC-09b']}")

                    # AC-09c: 합성 클릭·합성 포인터 이벤트 → 0건.
                    await enter()
                    start = len(wire.records)
                    assert await _evaluate(conn, session, """(() => {
                        document.body.click(); document.querySelector('#outer i').click();
                        for (const type of ['pointermove', 'pointerdown'])
                            dispatchEvent(new PointerEvent(type, {clientX: 10, clientY: 10, bubbles: true}));
                        return true; })()""")
                    out["AC-09c"] = {"synthetic": await none(wire, start)}
                    leave()
                    out["AC-09c"]["alive"] = bool(await alive(B))
                    _note(f"[AC-09c] {out['AC-09c']}")

                    # AC-09d: 다른 탭의 실제 이벤트 → 0건.
                    other, (other_id, _) = await _tab(conn, page)
                    await enter()
                    start = len(wire.records)
                    await mouse(conn, other, "move", A)
                    await mouse(conn, other, "click", B)
                    out["AC-09d"] = {"other_tab": await none(wire, start)}
                    leave()
                    await conn.call("Target.closeTarget", {"targetId": other_id})
                    await conn.call("Target.activateTarget", {"targetId": binding[0]})
                    out["AC-09d"]["alive"] = bool(await alive(A))
                    _note(f"[AC-09d] {out['AC-09d']}")

                    # AC-09e: 같은 프로필의 다른 세션만 구간을 연 경우 → 0건.
                    stranger = "other-" + secrets.token_hex(8)
                    await enter(stranger)
                    start = len(wire.records)
                    await mouse(conn, session, "move", B)
                    await mouse(conn, session, "click", A)
                    out["AC-09e"] = {"other_session": await none(wire, start)}
                    leave(stranger)
                    out["AC-09e"]["alive"] = bool(await alive(B))
                    _note(f"[AC-09e] {out['AC-09e']}")

                    # AC-09f①: 구간 전에 보낸 이벤트의 리스너 실행을 메인 스레드 정체로 구간 시작 뒤로 미룸 → 0건.
                    assert await _evaluate(conn, session, "window.downs = []; addEventListener('pointerdown', "
                                                          "e => downs.push([performance.timeOrigin + e.timeStamp, "
                                                          "Date.now()]), true); true")
                    start = len(wire.records)
                    await conn._ws.send(json.dumps({"id": -701, "method": "Runtime.evaluate", "sessionId": session,
                                                    "params": {"expression": "(() => { const end = performance.now() + 300;"
                                                                             " while (performance.now() < end) {} return 1; })()"}}))
                    await asyncio.sleep(0.03)
                    for number, step in enumerate(("mousePressed", "mouseReleased")):
                        await conn._ws.send(json.dumps({"id": -702 - number, "method": "Input.dispatchMouseEvent",
                                                        "sessionId": session, "params": {
                                                            "type": step, "x": A[0], "y": A[1], "button": "left",
                                                            "clickCount": 1, "buttons": 1 - number}}))
                    await asyncio.sleep(0.05)
                    opened = time.time() * 1000
                    await enter()
                    late = await none(wire, start, 0.8)
                    downs = await _evaluate(conn, session, "downs")
                    leave()
                    out["AC-09f1"] = {"records": late, "listener_delay_ms": [round(h - c, 1) for c, h in downs],
                                      "ran_after_window_open_ms": [round(h - opened, 1) for _, h in downs],
                                      "created_before_window_ms": [round(opened - c, 1) for c, _ in downs]}
                    out["AC-09f1"]["alive"] = bool(await alive(A))
                    _note(f"[AC-09f①] {out['AC-09f1']}")

                    # AC-09f②: 구간 안에서 만들어지고 리스너도 구간 안에 돌았지만 전달을 붙잡아 구간이 닫힌 뒤 도착 → 0건.
                    await enter()
                    start = len(wire.records)
                    relay.hold_bindings = True
                    await mouse(conn, session, "click", B)
                    await until(lambda: relay.held, 2)
                    held = len(relay.held)
                    leave()
                    relay.hold_bindings = False
                    await relay.release_bindings()
                    out["AC-09f2"] = {"held": held, "records": await none(wire, start)}
                    out["AC-09f2"]["alive"] = bool(await alive(B))
                    _note(f"[AC-09f②] {out['AC-09f2']}")

                    # AC-09f③: 같은 전달 지연이라도 구간이 열려 있을 때 도착 → 1건.
                    await enter()
                    start = len(wire.records)
                    relay.hold_bindings = True
                    await mouse(conn, session, "click", A)
                    await until(lambda: relay.held, 2)
                    relay.hold_bindings = False
                    await relay.release_bindings()
                    await asyncio.sleep(0.5)
                    out["AC-09f3"] = {"records": [{"kind": p["kind"]} for p in pointers(wire, start)]}
                    leave()
                    _note(f"[AC-09f③] {out['AC-09f3']}")
            leaks = _leaks(caplog, root, view)
            out["AC-10c"] = {"leaks": leaks}
            _note(f"[AC-10c] {out['AC-10c']}")
    _emit("ai_pointer_window", out)
    assert out["AC-09b"] == {"outside": [], "alive": True}, out["AC-09b"]
    assert out["AC-09c"] == {"synthetic": [], "alive": True}, out["AC-09c"]
    assert out["AC-09d"] == {"other_tab": [], "alive": True}, out["AC-09d"]
    assert out["AC-09e"] == {"other_session": [], "alive": True}, out["AC-09e"]
    assert out["AC-09f1"]["records"] == [] and out["AC-09f1"]["alive"], out["AC-09f1"]
    # 정체가 실제로 일어나 리스너가 구간을 연 뒤에 실행됐어야 이 대조가 의미가 있다.
    assert out["AC-09f1"]["ran_after_window_open_ms"] and min(out["AC-09f1"]["ran_after_window_open_ms"]) > 0, out
    assert out["AC-09f2"]["held"] >= 1 and out["AC-09f2"]["records"] == [] and out["AC-09f2"]["alive"], out
    assert [p["kind"] for p in out["AC-09f3"]["records"]] == ["click"], out["AC-09f3"]
    assert not leaks, leaks


@async_test
async def test_pointer_hidden_under_user_control(isolated, monkeypatch, caplog):
    """AC-10a·b(시나리오 7·8·12), 도움 화면 스트림에는 포인터 없음, AC-10c."""
    if FORMAT != "frames":
        pytest.skip(NEW_ONLY)
    caplog.set_level(logging.DEBUG, logger="hejo_app")
    root = isolated
    out = {}
    async with launch(marker_page()) as (conn, session, endpoint, binding):
        async with Relay(endpoint) as relay:
            monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: relay.endpoint)
            view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
            async with gateway(root) as (call, env, topic):
                preview = await _preview_path(env, topic)
                owner_session = env.runtime.service.head.mem.hermes_session(topic, HEAD)
                assert owner_session
                browser_activity.enter(HEAD, owner_session)   # AI가 도구를 실행하는 중(시나리오 7)
                await asyncio.sleep(0.02)
                try:
                    async with Wire(env.app, MOUNT_PREFIX + preview) as ai:
                        await ai.wait_for(lambda r: r.kind == "verified", 10)
                        await until(lambda: _installs(relay) >= 1)
                        start = len(ai.records)
                        await mouse(conn, session, "move", A)
                        before_take = await expect(ai, start, "move")

                        # 권한 가져오기: AI 화면 연결은 끝나고 리스너를 걷는다. 제어 중에는 다시 설치하지 않는다.
                        installs = _installs(relay)
                        await take_preview(env, preview)
                        control = env.client.headers["X-Hejo-Control"]
                        taken = len(ai.records)
                        await until(lambda: ai.ended, 5)
                        removed = _installs(relay, "Runtime.removeBinding")
                    async with Wire(env.app, MOUNT_PREFIX + preview, control=control) as manual:
                        _, frame = await manual.wait_for(lambda r: r.kind == "verified", 10)
                        clicked = await env.post(preview + "/click", {"frame_id": frame.header["frame_id"],
                                                                      "x": A[0] / view[0], "y": A[1] / view[1]})
                        await mouse(conn, session, "move", B)
                        await mouse(conn, session, "click", B)
                        await asyncio.sleep(0.6)
                        out["AC-10a"] = {"user_click": clicked.status_code, "manual_records": pointers(manual),
                                         "ai_records_after_take": pointers(ai, taken),
                                         "listener_removed": removed >= 1,
                                         "installs_while_manual": _installs(relay) - installs}
                        _note(f"[AC-10a] {out['AC-10a']}")
                        # 반환 직전에 발생한 이벤트.
                        await mouse(conn, session, "click", A)
                        released = await env.post(preview + "/control", {"action": "release"})
                        env.client.headers.pop("X-Hejo-Control", None)
                    async with Wire(env.app, MOUNT_PREFIX + preview) as again:
                        await again.wait_for(lambda r: r.kind == "verified", 10)
                        await until(lambda: _installs(relay) > installs, 5)
                        stale = await none(again, 0, 0.4)
                        start = len(again.records)
                        await mouse(conn, session, "move", B)
                        resumed = await expect(again, start, "move")
                        out["AC-10b"] = {"release": released.status_code, "before_release_event": stale,
                                         "new_event_after_release": resumed["kind"]}
                        _note(f"[AC-10b] {out['AC-10b']}")

                        async def help_user(env, topic):
                            [item] = env.runtime.service.secure_inputs.list(topic)
                            path = "/secure-inputs/" + item["id"]
                            proof = secrets.token_hex(32)
                            env.client.headers["X-Hejo-Control"] = proof
                            async with Wire(env.app, MOUNT_PREFIX + path + "/screen", control=proof) as screen:
                                await screen.wait_for(picture, 10)
                                await mouse(conn, session, "move", A)
                                await mouse(conn, session, "click", B)
                                await asyncio.sleep(0.6)
                                out["help"] = {"pointer_records": pointers(screen), "kinds": sorted(set(screen.kinds()))}
                            current = await env.ok(await env.get(path + "/screen"))
                            assert current.get("frame_id")
                            assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                            del env.client.headers["X-Hejo-Control"]

                        args = {"mode": "screen", "label": "화면 도움"}
                        assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
                        _note(f"[도움 화면] {out['help']}")
                finally:
                    browser_activity.leave_session(HEAD, owner_session)
            leaks = _leaks(caplog, root, view)
            out["AC-10c"] = {"leaks": leaks}
            _note(f"[AC-10c] {out['AC-10c']}")
    _emit("pointer_hidden_under_user_control", out)
    assert before_take["kind"] == "move"
    assert out["AC-10a"]["user_click"] == 200 and out["AC-10a"]["manual_records"] == [], out["AC-10a"]
    assert out["AC-10a"]["ai_records_after_take"] == [] and out["AC-10a"]["listener_removed"], out["AC-10a"]
    assert out["AC-10a"]["installs_while_manual"] == 0, out["AC-10a"]
    assert out["AC-10b"] == {"release": 200, "before_release_event": [], "new_event_after_release": "move"}, out
    assert out["help"]["pointer_records"] == [] and "pointer" not in out["help"]["kinds"], out["help"]
    assert not leaks, leaks
