"""실제 게이트웨이를 실행하지 않는 직원별 공개 이벤트 검사."""
import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compat_vault_route as route


def stream(session, manager, *, events_session=None, result='{"ok":false}', call="call_route_fixture",
           status="complete", context=None, replay_session=None):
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
    ws.recv.side_effect = map(json.dumps, frames)
    return ws


class VaultRouteTests(unittest.TestCase):
    def setUp(self):
        self.output = io.StringIO()
        capture = redirect_stdout(self.output)
        capture.__enter__()
        self.addCleanup(capture.__exit__, None, None, None)
        self.sockets = {"alpha": stream("private-first", "onepassword"),
                        "beta": stream("private-second", "bitwarden")}

    def test_model_ids_and_denial_do_not_authorize_relay(self):
        self.assertFalse(route.probe_route(self.sockets, "canary"))
        report = self.output.getvalue()
        self.assertEqual(report.count("call=model manager=True result=rejected"), 2)
        self.assertIn("BLOCKED", report)
        self.assertNotIn("private-", report)
        self.assertNotIn("call_route_fixture", report)
        for name, session, marker in (("alpha", "private-first", "[[vault-onepassword]]"),
                                      ("beta", "private-second", "[[vault-bitwarden]]")):
            create, submit = (json.loads(c.args[0]) for c in self.sockets[name].send.call_args_list)
            self.assertEqual(create["method"], "session.create")
            self.assertEqual(submit["method"], "prompt.submit")
            self.assertEqual(submit["params"]["session_id"], session)
            self.assertEqual(submit["params"]["text"], marker)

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
        from unittest.mock import patch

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
            create, submit, replay = (json.loads(c.args[0]) for c in ws.send.call_args_list)
            self.assertEqual([create["method"], submit["method"], replay["method"]],
                             ["session.create", "prompt.submit", "session.events.since"])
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
