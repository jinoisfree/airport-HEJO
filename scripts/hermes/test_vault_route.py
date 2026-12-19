"""실제 게이트웨이를 실행하지 않는 직원별 공개 이벤트 검사."""
import hashlib
import io
import json
import os
import runpy
import secrets
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugin"))
import compat_vault_route as route
import fake_model_server

TOOLS = ["hejo_vault_request", "hejo_vault_wait"]
SUCCESS = {"ok": True, "decision": "approved", "state": "succeeded"}
UNKNOWN = {"ok": False, "decision": "approved", "state": "unknown"}


def stream(session, manager, *, events_session=None, result='{"ok":false}', call="call_route_fixture",
           status="complete", context=None, replay_session=None, toolsets=None):
    def event(kind, **payload):
        return dict(method="event", params=dict(type=kind, session_id=events_session or session,
                                                payload=payload))

    tool = dict(name="hejo_vault_request", tool_id=call)
    frames = [
        dict(id=10001, result=dict(session_id=session)),
        event("tool.start", **tool, args={"manager": manager}),
        dict(id=10002, result={}),
        event("tool.complete", **tool, result=result, is_error=False),
        event("message.complete", text="private-message", status=status),
    ]
    ws = Mock()
    if context:
        for index, envelope in zip((1, 3), context):
            frames[index]["params"].update(envelope)
    if replay_session:
        frames[0]["result"].update(replay_epoch="private-epoch", last_sequence=2)
        pair = []
        for seq, index in enumerate((1, 3), 3):
            params = frames[index]["params"]
            params.update(seq=seq, replay_epoch="private-epoch")
            pair.append(dict(params, session_id=replay_session))
        frames.append(dict(id=10003, result=dict(events=pair)))
    if toolsets is None:
        toolsets = [dict(name="hejo_vault_request", enabled=True, tools=TOOLS,
                         description="private-description", tool_count=2)]
    frames.insert(1, dict(id=10004, result=dict(toolsets=toolsets)))
    ws.recv.side_effect = map(json.dumps, frames)
    return ws


def staff_stream(session, manager, request, *, replay=None):
    result = json.dumps({"ok": False, "request": request}, separators=(",", ":"))
    ws = stream(session, manager, replay_session=replay or session, result=result)
    frames = [json.loads(frame) for frame in ws.recv.side_effect]
    frames[0]["result"].update(stored_session_id=session, execution_generation=0)
    frames[3]["result"].update(admission_id="private-admission", execution_generation=None)
    frames.insert(2, dict(method="event", params=dict(type="message.start", session_id=session, payload={})))
    frames[5]["params"]["payload"]["args"] = dict(manager=manager)
    wait = dict(name="hejo_vault_wait", tool_id="call_wait_fixture", args=dict(request=request))
    frames[6]["params"]["payload"]["text"] = "HEJO_VAULT_WAIT_OK"
    frames[6:6] = [dict(method="event", params=dict(session_id=session, type=kind, payload=payload))
                   for kind, payload in (("tool.start", wait), ("tool.complete", dict(wait, is_error=False,
                                                                                     result=json.dumps(SUCCESS))))]
    for seq, index in enumerate((2, 3, 5, 6, 7, 8), 3):
        frames[index]["params"].update(seq=seq, replay_epoch="private-epoch", execution_generation=1,
                                       admission_id="private-admission")
    history = frames[-1]["result"]
    history["events"] = [dict(frames[i]["params"], session_id=replay or session) for i in (2, 3, 5, 6, 7, 8)]
    history.update(snapshot_required=False, truncated=False, count=6, last_sequence=8, latest_seq=8,
                   replay_epoch="private-epoch")
    ws.recv.side_effect = map(json.dumps, frames)
    return ws


class VaultRouteTests(unittest.TestCase):
    def test_guard_model_separates_calls_with_identical_arguments(self):
        steps = []
        for number in (3, 9):
            messages = [dict(role="user", content=f"[[guard-probe-{number}]]")]
            step = fake_model_server._plan(dict(messages=messages))[1]
            self.assertEqual(step["tool"], ("hejo_guard_probe", {"action": "list"}))
            steps.append(step)
            for reply in ("GUARD_ENTERED", "GUARD_DENIED", "GUARD_EXCEPTION", "timed out"):
                result = dict(role="tool", content=reply, tool_call_id=step["call_id"])
                self.assertEqual(fake_model_server._plan(dict(messages=messages + [result]))[1],
                                 {"text": reply.replace(" ", "_")})
                result["tool_call_id"] = "other"
                self.assertEqual(fake_model_server._plan(dict(messages=messages + [result]))[1],
                                 {"text": "GUARD_INVALID"})
        self.assertNotEqual(steps[0]["call_id"], steps[1]["call_id"])

    def setUp(self):
        self.output = io.StringIO()
        capture = redirect_stdout(self.output)
        capture.__enter__()
        self.addCleanup(capture.__exit__, None, None, None)
        self.sockets = {"alpha": stream("private-first", "onepassword"),
                        "beta": stream("private-second", "bitwarden")}

    def test_real_handler_context_is_independent_of_matching_events(self):
        root = Path("/tmp").resolve() / ("hcc." + secrets.token_hex(3))
        root.mkdir(mode=0o700)
        self.addCleanup(shutil.rmtree, root)
        profiles = root / "probe/.hermes/profiles"
        source = Path(__file__).resolve().parents[2] / "plugin/hejo_app/head/vault_request_tool.py"
        relative = "plugins/hejo_app/hejo_app/head/vault_request_tool.py"
        for home in (profiles.parent, profiles / "alpha", profiles / "beta"):
            tool = home / relative
            tool.parent.mkdir(parents=True)
            shutil.copyfile(source, tool)
        with patch.dict(os.environ, HERMES_HOME=str(root / "h/.hermes")):
            route.install_observer(profiles)

        def invoke(profile, session, manager):
            tool = profiles / profile / "plugins/hejo_app/vault_request_tool.py"
            if profile == "beta":
                tool = profiles / profile / relative
            make = runpy.run_path(str(tool))["make_handler"]
            ctx = SimpleNamespace(profile_name=profile)
            handler = make(ctx, lambda: profile, None)
            runtime = SimpleNamespace(__file__=str(tool.parents[1] / "runtime.py"), _current=object())
            if profile == "beta":
                ctx.profile_name = "alpha"
                runtime._current = None

            def send(raw):
                if json.loads(raw)["method"] == "prompt.submit":
                    with patch.dict(sys.modules, {"hejo_app.runtime": runtime}):
                        self.assertEqual(handler({"manager": manager}, session_id=session), '{"ok":false}')

            return send

        self.sockets["alpha"].send.side_effect = invoke("alpha", "private-first", "onepassword")
        self.sockets["beta"].send.side_effect = invoke("beta", "private-first", "bitwarden")
        self.assertFalse(route.probe_route(self.sockets, "canary", profiles))
        report = self.output.getvalue()
        self.assertIn("registered=True profile=True origin=True home=True session=True process=True runtime=True", report)
        self.assertIn("registered=True profile=False origin=True home=True session=False process=True runtime=False", report)
        self.assertNotIn("private-", report)
        self.assertEqual(list((profiles.parent / "route").iterdir()), [])

    def test_execution_observation_is_scoped_and_does_not_retry(self):
        ctx = Mock()
        local, seen, matched, execution = route._watch_start(ctx)
        hook = ctx.register_hook.call_args.args[1]
        wrap = ctx.register_middleware.call_args.args[1]
        hook(tool_name="other", tool_call_id="call_route_fixture")
        self.assertFalse(seen.is_set())
        hook(tool_name="hejo_vault_request", tool_call_id="other")
        self.assertTrue(local.seen and seen.is_set())
        self.assertFalse(matched.is_set())
        args = {"manager": "bitwarden"}

        def handle(payload):
            self.assertEqual(payload, args)
            self.assertEqual(execution.get(), ("session", True, "turn", False, False))
            raise ValueError

        downstream = Mock(side_effect=handle)
        with self.assertRaises(ValueError):
            wrap(downstream, "hejo_vault_request", args, session_id="session",
                 tool_call_id="call_route_fixture", turn_id="turn")
        downstream.assert_called_once_with(args)
        self.assertIsNone(execution.get())
        self.assertEqual(wrap(lambda payload: payload, "other", args), args)

    def test_turn_probe_reports_only_equal_field_names(self):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            for turn_id in ("private-turn", "private-other"):
                path = directory / "turn-digest"
                path.write_text(hashlib.sha256(turn_id.encode()).hexdigest())
                ws = stream("first", "onepassword")
                frames = list(ws.recv.side_effect)
                frames.insert(2, json.dumps(dict(method="event", params=dict(type="message.start",
                              session_id="first", payload=dict(turn_id="private-turn")))))
                ws.recv.side_effect = frames
                route._turn(ws, "onepassword", (), profile="alpha", directory=directory)
                self.assertFalse(path.exists())
            report = self.output.getvalue()
            self.assertEqual(report.count("matches=messageTurn"), 1)
            self.assertEqual(report.count("matches=none"), 1)
            self.assertNotIn("private-", report)

    def test_invalid_or_duplicate_observation_is_never_reported(self):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            with self.assertRaises(ValueError):
                route.install_observer(directory / "probe/.hermes/profiles")
            with self.assertRaises(FileNotFoundError):
                route._context(directory)
            for value in (("1" * 22 + "\n") * 2, "private-text", "111111\n"):
                (directory / "observed").write_text(value)
                with self.assertRaises(ValueError):
                    route._context(directory)
        self.assertEqual(self.output.getvalue(), "")

    def test_fake_model_uses_original_request_and_reports_only_a_verified_result(self):
        for manager in ("onepassword", "bitwarden"):
            for marker, args in (("vault", {"manager": manager}),
                                 ("unlock", {"manager": manager, "action": "vault.unlock"})):
                with self.subTest(manager=manager, marker=marker):
                    self.check_model_wait(f"[[{marker}-{manager}]]", args)

    def test_scope_reads_once_per_turn_and_never_echoes_tool_data(self):
        messages = []
        failed = {"text": "HEJO_SCOPE_FAILED"}
        for number in range(1, 7):
            call = f"call_scope_{number}"
            messages.append(dict(role="user", content=f"[[scope-{number}]]"))
            self.assertEqual(fake_model_server._plan(dict(messages=messages))[1],
                             {"tool": ("browser_vault", {"action": "list"}), "call_id": call})
            reply = dict(role="tool", content="private-marker", tool_call_id=call)
            wrong = reply | {"tool_call_id": "call_scope_0"}
            self.assertEqual(fake_model_server._plan(dict(messages=messages + [wrong]))[1], failed)
            messages.append(reply)
            self.assertEqual(fake_model_server._plan(dict(messages=messages))[1], {"text": "HEJO_SCOPE_DONE"})
        for marker in ("[[scope-0]]", "[[scope-7]]", "[[scope-1]][[scope-2]]"):
            self.assertEqual(fake_model_server._plan(dict(messages=[dict(role="user", content=marker)]))[1], failed)

    def test_discovery_requires_matching_lock_and_success_before_resuming(self):
        messages = [{"role": "user", "content": "[[discover-bitwarden]]"}]

        def step(call, result):
            return fake_model_server._plan({"messages": messages + [
                dict(role="tool", tool_call_id=call, content=json.dumps(result))]})[1]

        listing = ("browser_vault", {"action": "list"})
        self.assertEqual(fake_model_server._plan({"messages": messages})[1]["tool"], listing)
        locked = dict(success=True, items=[], locked=[dict(backend="bitwarden")])
        wrapped = '<untrusted_tool_result source="browser_vault">\nDATA\n\n' + json.dumps(locked) + '\n</untrusted_tool_result>'
        entry = dict(role="tool", tool_call_id="call_detect", content=wrapped)
        self.assertEqual(fake_model_server._plan({"messages": messages + [entry]})[1], step("call_detect", locked))
        entry["content"] = wrapped.replace("browser_vault", "other")
        self.assertNotIn("tool", fake_model_server._plan({"messages": messages + [entry]})[1])
        self.assertEqual(step("call_detect", locked)["tool"],
                         ("hejo_vault_request", dict(manager="bitwarden", action="vault.unlock")))
        for change in (dict(locked=[]), dict(locked=[dict(backend="onepassword")]),
                       dict(errors=[dict(backend="bitwarden")]), dict(success=False)):
            self.assertNotIn("tool", step("call_detect", locked | change))
        self.assertNotIn("tool", step("call_wait_fixture", UNKNOWN))
        self.assertEqual(step("call_wait_fixture", SUCCESS)["tool"], listing)
        self.assertNotIn("tool", step("call_resume", locked))
        item = dict(backend="bitwarden", origin="https://example.com")
        self.assertEqual(step("call_resume", dict(success=True, items=[item]))["text"], "HEJO_VAULT_WAIT_OK")

    def check_model_wait(self, marker, args):
        messages = [{"role": "user", "content": marker}]
        body = {"messages": messages}
        request = fake_model_server._plan(body)[1]
        self.assertEqual(request["tool"], ("hejo_vault_request", args))
        ref = "a" * 64
        messages.append(dict(role="tool", tool_call_id=request["call_id"],
                             content=json.dumps({"ok": False, "request": ref})))
        wait = fake_model_server._plan(body)[1]
        self.assertEqual(wait["tool"], ("hejo_vault_wait", {"request": ref}))
        self.assertNotEqual(wait["call_id"], request["call_id"])
        messages.append(dict(role="tool", tool_call_id=wait["call_id"], content=json.dumps(SUCCESS)))
        self.assertEqual(fake_model_server._plan(body)[1], {"text": "HEJO_VAULT_WAIT_OK"})
        for invalid in (UNKNOWN, dict(SUCCESS, ok=1), dict(SUCCESS, extra=ref), {"ok": False, "request": ref}):
            messages[-1]["content"] = json.dumps(invalid)
            self.assertEqual(fake_model_server._plan(body)[1], {"text": "HEJO_VAULT_WAIT_FAILED"})

    def test_unlock_requires_matching_action_approved_outcome_and_model_text(self):
        manager = "bitwarden"
        ws = staff_stream("second", manager, "b" * 64)
        frames = [json.loads(frame) for frame in ws.recv.side_effect]
        timeline = [frame["params"] for frame in frames if "params" in frame]
        binding = (frames[0]["result"], frames[4]["result"], timeline, manager)
        for event in timeline[1:3]:
            event["payload"]["args"]["action"] = "vault.unlock"
        self.assertFalse(route._binding(*binding)[0])
        with patch.dict(timeline[5]["payload"], text="HEJO_VAULT_WAIT_FAILED"):
            for result in ({"ok": False}, {"ok": 0}, SUCCESS, UNKNOWN, {"ok": False, "decision": "approved"}):
                with patch.dict(timeline[4]["payload"], result=json.dumps(result)):
                    self.assertEqual(route._binding(*binding, "disconnected")[0],
                                     result.keys() == {"ok"} and result["ok"] is False)
        with patch.dict(timeline[4]["payload"], result='{"ok":false}'):
            self.assertFalse(route._binding(*binding, "disconnected")[0])
        for result, message, other in ((SUCCESS, "HEJO_VAULT_WAIT_OK", "HEJO_VAULT_WAIT_FAILED"),
                                       (UNKNOWN, "HEJO_VAULT_WAIT_FAILED", "HEJO_VAULT_WAIT_OK")):
            state = result["state"]
            timeline[4]["payload"]["result"] = json.dumps(result)
            timeline[5]["payload"]["text"] = message
            with self.subTest(state=state):
                self.assertTrue(route._binding(*binding, state)[0])
                for index in (1, 2):
                    with patch.dict(timeline[index]["payload"], args={"manager": manager}):
                        self.assertFalse(route._binding(*binding, state)[0])
                with patch.dict(timeline[5]["payload"], text=other):
                    self.assertFalse(route._binding(*binding, state)[0])
                for invalid in (dict(result, decision="denied"), dict(result, ok=int(result["ok"])),
                                dict(result, ok=not result["ok"]), dict(result, state="failed"),
                                dict(result, extra=True)):
                    with patch.dict(timeline[4]["payload"], result=json.dumps(invalid)):
                        self.assertFalse(route._binding(*binding, state)[0])

    @patch("hejo_app.head.vault_wait.serve_wait", return_value=True)
    def test_current_turn_staff_intent_and_replay(self, serve):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder) / "route"
            directory.mkdir()
            for token, replay, flags, expected in (
                    ("b" * 64, "second", "1111110", True),
                    ("a" * 64, "second", "1111110", False),
                    ("b" * 64, "first", "1111110", False),
                    ("b" * 64, "second", "1111010", False)):
                sockets = {"alpha": staff_stream("first", "onepassword", "a" * 64),
                           "beta": staff_stream("second", "bitwarden", token, replay=replay)}

                def observe(raw):
                    if json.loads(raw)["method"] == "prompt.submit":
                        (directory / "observed").write_text(flags + "0" * 15 + "\n")

                for ws in sockets.values():
                    ws.send.side_effect = observe
                    frames = list(ws.recv.side_effect)
                    frames.insert(7, json.dumps(dict(id=10005, result={"locked": True})))
                    ws.recv.side_effect = frames
                with self.subTest(token=token[:1], replay=replay, flags=flags):
                    serve.reset_mock()
                    self.assertEqual(route.probe_route(sockets, "canary", Path(folder) / "profiles"), expected)
                    self.assertEqual([call.args[1:4] for call in serve.call_args_list],
                                     [("alpha", "first", "a" * 64), ("beta", "second", token)])
                    self.assertNotIn(token, self.output.getvalue())
                    self.assertNotIn("private-", self.output.getvalue())

    def test_replay_requires_one_original_completion_after_wait(self):
        for change in ("missing", "duplicate", "early", "receipt", "session_id", "replay_epoch",
                       "execution_generation", "admission_id", "seq", "status", "text", "truncated",
                       "snapshot_required", "count", "last_sequence", "echo_cursor", "wrong_submission", "valid"):
            with self.subTest(change=change):
                ws = staff_stream("first", "onepassword", "a" * 64)
                frames = [json.loads(raw) for raw in ws.recv.side_effect]
                history = frames[-1]["result"]
                events = history["events"]
                timeline = [frame["params"] for frame in frames if "params" in frame]
                if change == "missing":
                    events.pop()
                elif change == "duplicate":
                    events.append(events[-1])
                elif change == "early":
                    events[-2:] = events[-2:][::-1]
                elif change == "receipt":
                    frames[4]["result"]["admission_id"] = "other"
                elif change in ("status", "text"):
                    events[-1]["payload"][change] = "other"
                elif change in ("truncated", "snapshot_required", "last_sequence"):
                    history[change] = True
                elif change == "echo_cursor":
                    history["last_sequence"] = frames[0]["result"]["last_sequence"]
                elif change == "wrong_submission":
                    events[-1]["submission_id"] = timeline[-1]["submission_id"] = "other"
                elif change not in ("valid", "count"):
                    events[-1][change] = True
                history["count"] = len(events) if change != "count" else 0
                result = route._replay_check(frames[0]["result"], frames[4]["result"], "original", timeline, history)
                self.assertEqual(result == "matched", change == "valid")

    def test_new_connection_catches_wait_end_and_completion_once(self):
        for change in ("valid", "missing", "duplicate", "late_duplicate", "reverse", "overlap",
                       "wrong_session", "no_session", "wrong_epoch", "still_running", "early_end", "secret", "changed"):
            with self.subTest(change=change):
                original = staff_stream("first", "onepassword", "a" * 64)
                frames = [json.loads(raw) for raw in original.recv.side_effect]
                snapshot, history = frames[0]["result"], frames[-1]["result"]
                before, after = history["events"][:4], history["events"][4:]
                resumed = dict(snapshot, last_sequence=8, running=False)
                if change == "missing":
                    after.pop(0)
                elif change == "duplicate":
                    after.append(after[-1])
                elif change == "reverse":
                    after.reverse()
                elif change == "overlap":
                    after.insert(0, before[-1])
                elif change == "wrong_session":
                    after[0] = dict(after[0], session_id="other")
                elif change == "no_session":
                    after.append(dict(after[-1], session_id=None))
                elif change == "wrong_epoch":
                    resumed["replay_epoch"] = "other"
                elif change == "still_running":
                    resumed["running"] = True
                elif change == "early_end":
                    before.append(after.pop(0))
                elif change in ("changed", "secret"):
                    after[-1] = dict(after[-1], payload=dict(text=change))
                prefix = dict(history, events=before, count=len(before), last_sequence=before[-1]["seq"],
                              latest_seq=before[-1]["seq"])
                packets = [dict(method="event", params=dict(type="gateway.notice")),
                           dict(id=1, result=prefix), dict(method="event", params=after[0]),
                           dict(id=2, result=resumed)]
                packets.extend(dict(method="event", params=e) for e in after[1:])
                if change == "late_duplicate":
                    packets.append(dict(method="event", params=after[-1]))
                packets.append(dict(id=3, result={}))
                ws = Mock()
                ws.recv.side_effect = map(json.dumps, packets)
                if change == "valid":
                    route._CatchUp(ws, (b"secret",), snapshot).finish(history)
                    self.assertEqual([json.loads(c.args[0])["method"] for c in ws.send.call_args_list],
                                     ["session.events.since", "session.resume", "tools.list"])
                else:
                    with self.assertRaises(ValueError) as caught:
                        route._CatchUp(ws, (b"secret",), snapshot).finish(history)
                    self.assertNotIn("secret", str(caught.exception))

    def test_no_anchor_on_stale_or_missing_public_fields(self):
        for index, field, value in ((2, "admission_id", "old"), (3, "execution_generation", True),
                                    (5, "seq", 4), (5, "replay_epoch", "old"),
                                    (5, "admission_id", None), (6, "execution_generation", 2),
                                    (5, "payload", {}), (6, "admission_id", "old"), (7, "seq", 6),
                                    (7, "execution_generation", True), (8, "execution_generation", 2),
                                    (8, "payload", {"text": "HEJO_VAULT_WAIT_FAILED"})):
            ws = staff_stream("first", "onepassword", "a" * 64)
            frames = [json.loads(frame) for frame in ws.recv.side_effect]
            frames[index]["params"][field] = value
            timeline = [frame["params"] for frame in frames if "params" in frame]
            with self.subTest(index=index, field=field):
                self.assertFalse(route._binding(frames[0]["result"], frames[4]["result"], timeline, "onepassword")[0])

    def test_wait_must_match_request_and_return_the_exact_success_shape(self):
        for index, key, value in ((6, "args", {"request": "b" * 64}), (7, "tool_id", "another"),
                                  (7, "is_error", True), (7, "result", dict(SUCCESS, ok=1)),
                                  (7, "result", dict(SUCCESS, state="unknown")), (7, "result", "invalid")):
            ws = staff_stream("first", "onepassword", "a" * 64)
            frames = [json.loads(frame) for frame in ws.recv.side_effect]
            frames[index]["params"]["payload"][key] = value
            timeline = [frame["params"] for frame in frames if "params" in frame]
            with self.subTest(index=index, key=key):
                self.assertFalse(route._binding(frames[0]["result"], frames[4]["result"], timeline, "onepassword")[0])

    @patch("hejo_app.head.vault_wait.serve_wait", return_value=False)
    def test_model_success_cannot_replace_a_failed_socket_delivery(self, serve):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder) / "route"
            directory.mkdir()
            ws = staff_stream("first", "onepassword", "a" * 64)
            frames = list(ws.recv.side_effect)
            frames.insert(6, frames.pop(4))  # 접수 응답이 대기 시작보다 늦다.
            frames.insert(7, json.dumps(dict(id=10005, result={"locked": True})))
            ws.recv.side_effect = frames
            with self.assertRaisesRegex(ValueError, "금고 대기 응답"):
                route._turn(ws, "onepassword", (), profile="alpha", directory=directory)
            serve.assert_called_once()

    @patch("hejo_app.head.vault_wait.serve_wait")
    def test_failed_manager_never_sends_success(self, serve):
        with tempfile.TemporaryDirectory() as folder:
            ws = staff_stream("first", "onepassword", "a" * 64)
            frames = list(ws.recv.side_effect)
            frames.insert(7, json.dumps(dict(id=10005, result={"locked": False})))
            ws.recv.side_effect = frames
            with self.assertRaisesRegex(ValueError, "관리자 잠금 실패"):
                route._turn(ws, "onepassword", (), profile="alpha", directory=Path(folder))
            serve.assert_not_called()

    def test_detached_acceptance_fails_compatibility(self):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder) / "route"
            directory.mkdir()
            (directory / "observed").write_text("1100110" + "0" * 15 + "\n")
            self.sockets["alpha"] = stream("first", "onepassword", result={"ok": True})
            with self.assertRaises(ValueError):
                route.probe_route(self.sockets, "canary", Path(folder) / "profiles")

    def test_model_ids_and_denial_do_not_authorize_relay(self):
        self.assertFalse(route.probe_route(self.sockets, "canary"))
        report = self.output.getvalue()
        self.assertEqual(report.count("call=model manager=True result=rejected"), 2)
        self.assertIn("BLOCKED", report)
        self.assertNotIn("private-", report)
        self.assertNotIn("call_route_fixture", report)
        for name, session, marker in (("alpha", "private-first", "[[vault-onepassword]]"),
                                      ("beta", "private-second", "[[vault-bitwarden]]")):
            create, listing, submit = (json.loads(c.args[0]) for c in self.sockets[name].send.call_args_list)
            self.assertEqual(create["method"], "session.create")
            self.assertEqual(listing["method"], "tools.list")
            self.assertEqual(listing["params"], {"session_id": session})
            self.assertIn(f"staff={name} tools.list=True restartRequired=False", report)
            self.assertEqual(submit["method"], "prompt.submit")
            self.assertEqual(submit["params"]["session_id"], session)
            self.assertEqual(submit["params"]["text"], marker)

    def test_missing_or_disabled_request_tool_blocks_only_that_staff_prompt(self):
        row = dict(name="hejo_vault_request", enabled=True, tools=TOOLS)
        for rows in ([], [dict(row, enabled=False)], [dict(row, enabled=1)], [row, row],
                     [dict(row, tools=["private-other"])], [dict(row, name="private-other")],
                     [dict(row, tools=["hejo_vault_request"])]):
            with self.subTest(rows=rows):
                sockets = {"alpha": stream("first", "onepassword", toolsets=rows),
                           "beta": stream("second", "bitwarden")}
                self.assertFalse(route.probe_route(sockets, "canary"))
                self.assertEqual([json.loads(c.args[0])["method"] for c in sockets["alpha"].send.call_args_list],
                                 ["session.create", "tools.list"])
                self.assertEqual(sockets["beta"].send.call_count, 3)
                self.assertIn("alpha 요청 도구 미확인", self.output.getvalue())
                self.assertNotIn("private-", self.output.getvalue())

    def test_replay_self_report_and_duplicate_acceptance(self):
        self.sockets["alpha"] = stream("first", "onepassword", call="duplicate", result={"ok": True})
        self.sockets["beta"] = stream("second", "onepassword", call="duplicate",
                                      result={"profile": "beta", "ok": True, "session": "private-session"})
        self.assertFalse(route.probe_route(self.sockets, "canary"))
        report = self.output.getvalue()
        self.assertIn("call=distinct manager=True result=already-accepted", report)
        self.assertIn("call=replayed manager=False result=unknown", report)
        self.assertNotIn("private-session", report)

    def test_profile_and_session_isolation(self):
        for beta in (self.sockets["alpha"], stream("private-first", "bitwarden"),
                     stream("second", "bitwarden", events_session="private-first")):
            with self.assertRaises(ValueError):
                route.probe_route({**self.sockets, "beta": beta}, "canary")
            self.sockets["alpha"] = stream("private-first", "onepassword")

    def test_matching_public_context_alone_cannot_authorize_a_transfer(self):
        current = dict(execution_generation=2, submission_id="dlv_private")
        stale = dict(execution_generation=1, submission_id="dlv_previous")
        sockets = {"alpha": stream("first", "onepassword", context=(current, current)),
                   "beta": stream("second", "bitwarden", context=(current, stale))}
        with patch.object(route.secrets, "token_hex", return_value="private"):
            self.assertFalse(route.probe_route(sockets, "canary"))
        report = self.output.getvalue()
        self.assertIn("generation=True submission=True", report)
        self.assertIn("generation=False submission=False", report)
        self.assertNotIn("dlv_", report)
        self.assertIn("BLOCKED", report)

    def test_replay_is_compared_with_the_original_call_without_resubmitting(self):
        sockets = {"alpha": stream("first", "onepassword", replay_session="first"),
                   "beta": stream("second", "bitwarden", replay_session="first")}
        self.assertFalse(route.probe_route(sockets, "canary"))
        for ws, session in zip(sockets.values(), ("first", "second")):
            create, listing, submit, replay = (json.loads(c.args[0]) for c in ws.send.call_args_list)
            self.assertEqual([create["method"], listing["method"], submit["method"], replay["method"]],
                             ["session.create", "tools.list", "prompt.submit", "session.events.since"])
            self.assertEqual(replay["params"], dict(session_id=session, last_sequence=2,
                                                    replay_epoch="private-epoch"))
        report = self.output.getvalue()
        self.assertEqual(report.count("replay=matched"), 1)
        self.assertEqual(report.count("replay=unbound"), 1)
        self.assertEqual(report.count("result=rejected"), 2)
        self.assertNotIn("private-", report)

    def test_replayed_numeric_result_is_not_a_boolean_receipt(self):
        sockets = {"alpha": stream("first", "onepassword", result={"ok": True}, replay_session="first"),
                   "beta": stream("second", "bitwarden", result={"ok": False}, replay_session="second")}
        for ws in sockets.values():
            frames = list(ws.recv.side_effect)
            replay = json.loads(frames[-1])
            result = replay["result"]["events"][1]["payload"]["result"]
            result["ok"] = int(result["ok"])
            frames[-1] = json.dumps(replay)
            ws.recv.side_effect = frames
        self.assertFalse(route.probe_route(sockets, "canary"))
        self.assertEqual(self.output.getvalue().count("replay=unbound"), 2)

    def test_cancelled_message_cannot_complete_a_request(self):
        self.sockets["alpha"] = stream("first", "onepassword", status="cancelled", result={"ok": True})
        with self.assertRaises(ValueError):
            route.probe_route(self.sockets, "canary")
        self.sockets["beta"].send.assert_not_called()
        self.assertNotIn("already-accepted", self.output.getvalue())

    def test_no_model_text_missing_or_reordered_tool_pair(self):
        start = dict(type="tool.start", payload=dict(name="hejo_vault_request"))
        end = dict(type="tool.complete", payload=dict(name="hejo_vault_request"))
        for events in ([], [start], [end, start], [start, start, end],
                       [start, dict(type="tool.complete", payload=dict(name="other"))]):
            with self.assertRaises(ValueError):
                route._evidence(events, "onepassword", set())

    def test_inconsistent_ids_extra_arguments_and_failed_handler(self):
        start = dict(type="tool.start", payload=dict(name="hejo_vault_request", tool_id="one",
                     args=dict(manager="onepassword", profile="alpha")))
        end = dict(type="tool.complete", payload=dict(name="hejo_vault_request", tool_id="two",
                   result={"ok": True}, is_error=True))
        self.assertEqual(route._evidence([start, end], "onepassword", set()),
                         ("unbound", False, "error-or-unknown"))

    def test_canary_does_not_reach_report(self):
        for marker in ("canary", "Y2FuYXJ5", "63616e617279"):
            self.sockets["alpha"] = stream("first", "onepassword", result=marker)
            with self.assertRaises(ValueError) as caught:
                route.probe_route(self.sockets, "canary")
            self.assertNotIn(marker, str(caught.exception) + self.output.getvalue())


if __name__ == "__main__":
    unittest.main()
