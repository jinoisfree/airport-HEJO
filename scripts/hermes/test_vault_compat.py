"""임시 관리자와 Gateway 대역만 사용한다. Hermes 실행은 check-compat.sh 전용."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compat_vault as probe
from compat_vault_scope import check_listing
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "vault/managers"))
import check_manager


class VaultCompatTests(unittest.TestCase):
    def test_session_listing_requires_exact_profile_manager_and_lock_state(self):
        for manager in probe.MANAGERS:
            peer, = probe.MANAGERS.keys() - {manager}
            entry = dict(backend=manager, label="sample-alpha", origin=probe.ORIGIN)
            opened = dict(success=True, items=[entry], locked=[dict(backend=peer)])
            locked = dict(success=True, items=[], locked=[dict(backend=name) for name in probe.MANAGERS])
            check_listing(json.dumps(opened), "alpha", manager, True)
            check_listing(locked, "alpha", manager, False)
            for result, unlocked in (
                    (opened, False), (locked, True), (opened | dict(items=[]), True),
                    (opened | dict(items=[entry, entry]), True),
                    (opened | dict(items=[dict(entry, label="sample-beta")]), True),
                    (opened | dict(items=[dict(entry, backend=peer)]), True),
                    (opened | dict(items=[dict(entry, origin=probe.ORIGIN + "/other")]), True),
                    (locked | dict(items=[entry]), False), (locked | dict(locked=[]), False),
                    (locked | dict(errors=["fixture"]), False)):
                with self.subTest(manager=manager, unlocked=unlocked), self.assertRaises(ValueError):
                    check_listing(result, "alpha", manager, unlocked)

    @patch("builtins.print")
    @patch("check_manager.subprocess.run")
    @patch("check_manager.getpass.getpass")
    @patch("check_manager.local_terminal", return_value=True)
    def test_owner_comparison_uses_only_current_cli_user(self, tty, prompt, run, output):
        user = "b" * 26
        bw_user = "12345678-1234-1234-1234-123456789abc"
        op = dict(type="USER", account_uuid="a" * 26, user_uuid=user)
        self.manager_environment("onepassword")
        self.manager_environment("bitwarden")
        for manager, expected, payload, status in (
            ("onepassword", user, op, "owner_match"),
            ("onepassword", "a" * 26, op, "owner_mismatch"),
            ("onepassword", user, dict(op, type="SERVICE_ACCOUNT"), "unknown"),
            ("onepassword", user, dict(op, error="expired"), "unknown"),
            ("bitwarden", bw_user, dict(status="locked", userId=bw_user), "owner_match"),
            ("bitwarden", bw_user, dict(status="unlocked", userId=bw_user), "owner_match"),
            ("bitwarden", bw_user, dict(status="unlocked", userId=bw_user[:-1]+"d"), "owner_mismatch"),
            ("bitwarden", bw_user, dict(status="unauthenticated", userId=bw_user), "unauthenticated"),
            ("bitwarden", bw_user, dict(status="unlocked", userId="invalid"), "unknown"),
        ):
            run.reset_mock()
            output.reset_mock()
            prompt.return_value = expected
            run.return_value = subprocess.CompletedProcess([], 0, json.dumps(payload).encode(), b"")
            code = check_manager.main(["atlas", manager, "--verify-owner"])
            self.assertEqual(code, 0 if status == "owner_match" else 1)
            output.assert_called_once_with(status)
            run.assert_called_once()
            self.assertNotIn(expected, str(run.call_args))
            self.assertEqual(run.call_args.kwargs["stdin"], subprocess.DEVNULL)

    @patch("builtins.print")
    @patch("check_manager.subprocess.run")
    @patch("check_manager.getpass.getpass")
    @patch("check_manager.local_terminal", return_value=False)
    def test_owner_comparison_requires_hidden_local_input(self, tty, prompt, run, output):
        self.manager_environment("onepassword")
        command = ["atlas", "onepassword", "--verify-owner"]
        self.assertEqual(check_manager.main(command), 1)
        output.assert_called_with("tty_required")
        tty.return_value = True
        self.assertEqual(check_manager.main(command + ["b" * 26]), 1)
        self.assertEqual(check_manager.main(["nova", *command[1:]]), 1)
        prompt.assert_not_called()
        prompt.side_effect = ["", "b" * 26 + " ", EOFError(), check_manager.getpass.GetPassWarning()]
        for _ in range(4):
            self.assertEqual(check_manager.main(command), 1)
            output.assert_called_with("input_failed")
        run.assert_not_called()

    @patch("check_manager.subprocess.run")
    @patch("check_manager.getpass.getpass")
    @patch("check_manager.local_terminal", return_value=True)
    def test_owner_rejects_config_replaced_during_input(self, tty, prompt, run):
        directory = self.manager_environment("onepassword")
        peer = self.home / "profiles/nova/onepassword"
        peer.mkdir(mode=0o700, parents=True)

        for replacement in ("directory", "link"):
            def replace_config(_, kind=replacement):
                directory.rename(self.home / kind)
                if kind == "link":
                    directory.symlink_to(peer, target_is_directory=True)
                else:
                    directory.mkdir(mode=0o700)
                return "b" * 26

            prompt.side_effect = replace_config
            with self.subTest(replacement=replacement):
                self.assertEqual(check_manager.check("atlas", "onepassword", verify_owner=True), "invalid_selection")
                run.assert_not_called()

    @patch("check_manager.os.isatty", return_value=True)
    @patch("check_manager.os.tcgetpgrp", return_value=os.getpgrp())
    @patch("check_manager.os.fstat")
    @patch.dict(os.environ, {}, clear=True)
    def test_owner_requires_same_foreground_terminal(self, info, group, tty):
        current = Mock(st_uid=os.getuid(), st_ino=1, st_dev=1)
        info.return_value = current
        self.assertTrue(check_manager.local_terminal())
        with patch.dict(os.environ, SSH_TTY="sample"):
            self.assertFalse(check_manager.local_terminal())
        info.side_effect = lambda fd: current if fd != 2 else Mock(st_ino=2, st_dev=1)
        self.assertFalse(check_manager.local_terminal())
        info.side_effect = None
        current.st_uid += 1
        self.assertFalse(check_manager.local_terminal())
        current.st_uid -= 1
        group.return_value += 1
        self.assertFalse(check_manager.local_terminal())

    @patch("check_manager.subprocess.run")
    def test_owner_rechecks_never_reuse_identity_after_lock_or_expiry(self, run):
        self.manager_environment("bitwarden")
        self.manager_environment("onepassword")
        identity = json.dumps(dict(type="USER", account_uuid="a" * 26, user_uuid="b" * 26)).encode()
        for manager, response, expected in (
            ("bitwarden", b'{"status":"unauthenticated"}', "unauthenticated"),
            ("bitwarden", b'{"status":"unlocked","userId":"sample"}', "unlocked"),
            ("onepassword", identity, "cli_identity"),
            ("bitwarden", b'{"status":"locked","userId":"sample"}', "locked"),
            ("onepassword", identity, "cli_identity"),
            ("bitwarden", b'{"status":"unauthenticated"}', "unauthenticated"),
            ("onepassword", b'{"error":"expired"}', "unknown"),
        ):
            run.reset_mock()
            run.return_value = subprocess.CompletedProcess([], 0, response, b"")
            self.assertEqual(check_manager.check("atlas", manager), expected)
            self.assertEqual(check_manager.check("nova", manager), "invalid_selection")
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0], check_manager.COMMANDS[manager][1])

    def setUp(self):
        folder = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        env = patch.dict(os.environ, {"HOME": str(self.home), "HERMES_HOME": str(self.home)}, clear=True)
        env.start()
        self.addCleanup(env.stop)

    def manager_environment(self, manager):
        home = self.home / "profiles/atlas"
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        directory = home / manager
        directory.mkdir(mode=0o700)
        os.environ.update(HERMES_HOME=str(home), BW_SESSION="sample", OP_SESSION="sample",
                          **{check_manager.COMMANDS[manager][0]: str(directory)})
        return directory

    @patch("check_manager.subprocess.run")
    def test_home_alias_resolves_but_config_link_is_rejected(self, run):
        directory = self.manager_environment("bitwarden")
        alias = self.home / "alias"
        alias.symlink_to(directory.parent, target_is_directory=True)
        os.environ.update(HERMES_HOME=str(alias), BITWARDENCLI_APPDATA_DIR=str(alias / "bitwarden"))
        run.return_value = subprocess.CompletedProcess([], 0, b'{"status":"unauthenticated"}', b"")
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "unauthenticated")
        link = self.home / "link"
        link.symlink_to(directory, target_is_directory=True)
        os.environ["BITWARDENCLI_APPDATA_DIR"] = str(link)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        run.assert_called_once()

    @patch("check_manager.subprocess.run")
    def test_named_peer_alias_and_parent_traversal_are_not_employee_paths(self, run):
        directory = self.manager_environment("bitwarden")
        peer = directory.parent.parent / "nova"
        peer.symlink_to(directory.parent, target_is_directory=True)
        for home, config in ((peer, directory), (directory.parent, peer / "bitwarden"),
                             (directory.parent, directory / ".." / "bitwarden")):
            os.environ.update(HERMES_HOME=str(home), BITWARDENCLI_APPDATA_DIR=str(config))
            self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        run.assert_not_called()

    @patch("check_manager.subprocess.run")
    def test_error_with_previous_identity_is_not_success(self, run):
        for manager, payload in (
            ("onepassword", dict(type="USER", account_uuid="a" * 26, user_uuid="b" * 26)),
            ("bitwarden", dict(status="unlocked", userId="sample")),
        ):
            self.manager_environment(manager)
            payload["error"] = "expired"
            run.return_value = subprocess.CompletedProcess([], 0, json.dumps(payload).encode(), b"")
            self.assertEqual(check_manager.check("atlas", manager), "unknown")

    @patch("check_manager.subprocess.run")
    def test_only_selected_employee_environment(self, run):
        directory = self.manager_environment("bitwarden")
        self.assertEqual(check_manager.check("nova", "bitwarden"), "invalid_selection")
        self.assertEqual(check_manager.check("atlas", "onepassword"), "invalid_selection")
        os.environ["BITWARDENCLI_APPDATA_DIR"] = str(self.home)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        os.environ["BITWARDENCLI_APPDATA_DIR"] = str(directory)
        directory.chmod(0o755)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        directory.rmdir()
        directory.symlink_to(self.home, target_is_directory=True)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        run.assert_not_called()

    @patch("check_manager.subprocess.run")
    def test_linked_employee_configuration_is_not_opened(self, run):
        directory = self.manager_environment("bitwarden")
        peer = self.home / "peer"
        peer.write_text("sample")
        nested = directory / "nested"
        nested.mkdir()
        link = nested / "config"
        link.symlink_to(peer)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        link.unlink()
        os.link(peer, link)
        self.assertEqual(check_manager.check("atlas", "bitwarden"), "invalid_selection")
        run.assert_not_called()

    @patch("check_manager.subprocess.run")
    def test_isolated_status_does_not_echo_or_retry(self, run):
        for manager, args, output, expected in (
            ("bitwarden", ["status"], b'{"status":"unauthenticated"}', "unauthenticated"),
            ("onepassword", ["whoami", "--format=json"], b'{"status":"unlocked"}', "unknown"),
        ):
            directory = self.manager_environment(manager)
            run.reset_mock()
            run.return_value = subprocess.CompletedProcess([], 0, output, b"private")
            self.assertEqual(check_manager.check("atlas", manager), expected)
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][1:], args)
            self.assertEqual(run.call_args.kwargs["cwd"], directory)
            self.assertTrue({"OP_SESSION", "BW_SESSION"}.isdisjoint(run.call_args.kwargs["env"]))
            for failure, status in ((FileNotFoundError(), "missing"),
                                    (subprocess.TimeoutExpired("private", 10), "unknown")):
                run.side_effect = failure
                self.assertEqual(check_manager.check("atlas", manager), status)
            run.side_effect = None
            self.assertEqual(run.call_count, 3)

    @patch("check_manager.subprocess.run")
    def test_ambiguous_identity_is_unknown(self, run):
        self.manager_environment("bitwarden")
        for output in (b'{"status":"unlocked"}', b'{"status":"private"}', b"private",
                       b'{"status":"locked","status":"unlocked","userId":"sample"}'):
            run.return_value = subprocess.CompletedProcess([], 0, output, b"")
            self.assertEqual(check_manager.check("atlas", "bitwarden"), "unknown")
        self.manager_environment("onepassword")
        run.return_value = subprocess.CompletedProcess([], 1, b"", b"[ERROR] 2026/01/01 00:00:00 no account found for filter ")
        self.assertEqual(check_manager.check("atlas", "onepassword"), "no_account")
        run.return_value = subprocess.CompletedProcess([], 1, b"", b"private no account found for filter")
        self.assertEqual(check_manager.check("atlas", "onepassword"), "unknown")

    def test_optional_profiles(self):
        names = ("vault.add", "vault.update", "vault.remove", "vault.sources", "vault.preview.fill")
        doc = {"methods": [{"name": name} for name in names]}
        ledger = [{"handler": name, "decision": "undecided", "kind": "rpc"}
                  for name in (*names[:3], "vault.preview.fill", "vault.list")]
        ledger[1]["decision"] = "remove"
        ledger[2]["decision"] = "authority"
        self.assertEqual(set(probe.candidates(doc, ledger)), {"vault.add", "vault.remove"})
        # 프로필이 같은 저장소를 공유하면 교차 수정 성공부터 거부한다.
        ws = Mock()
        ws.recv.side_effect = [json.dumps({"id": rid, "result": {"id": item}})
                               for rid, item in enumerate(("item-a", "item-b", "item-b"), 1)]
        spec = {"params": [{"schema": {"type": "object"}}], "result": {"schema": {"type": "object"}}}
        rpc = probe.checked_rpc(ws, {}, {"vault.add": spec, "vault.update": spec}, "sample")
        with self.assertRaisesRegex(ValueError, "거절"):
            probe.probe_local(rpc, rpc, "sample")

    def test_revision_conflict_requires_5195_and_preserves_saved_row(self):
        schema = {"type": "object"}
        spec = {"params": [{"schema": schema}], "result": {"schema": schema}}
        specs = {name: spec for name in probe.METHODS}

        def gateway(item, fault):
            ws = Mock()
            rows = []

            def respond(timeout):
                req = json.loads(ws.send.call_args.args[0])
                method, params = req["method"], req["params"]
                frame = {"id": req["id"]}
                if method == "vault.add":
                    rows.append(dict(id=item, kind=params["kind"], backend="local", label=params["label"], revision=0))
                    frame["result"] = {"id": item}
                elif method == "vault.list":
                    frame["result"] = {"items": rows}
                elif method == "vault.remove":
                    removed = params["id"] == item
                    if removed:
                        rows.clear()
                    frame["result"] = {"removed": removed}
                elif params["id"] != item or "secret" in params:
                    frame["error"] = {"code": 5095}
                else:
                    self.assertEqual(params["expected_revision"], 0)
                    if rows[0]["revision"] == 0:
                        rows[0].update(label=params["label"], revision=1)
                        frame["result"] = {"id": item}
                    else:
                        frame["error"] = {"code": 5095 if fault == "wrong-code" else 5195}
                        if fault == "overwrite":
                            rows[0].update(label=params["label"])
                return json.dumps(frame)

            ws.recv.side_effect = respond
            return probe.checked_rpc(ws, {}, specs, "sample-canary")

        probe.probe_local(gateway("a", None), gateway("b", None), "sample-canary", revisions=True)
        for fault, reason in (("wrong-code", "거절"), ("overwrite", "항목 보존")):
            with self.subTest(fault=fault), self.assertRaisesRegex(ValueError, reason):
                probe.probe_local(gateway("a", None), gateway("b", fault), "sample-canary", revisions=True)

    def test_rpc_refuses_secret_wrong_schema_and_unknown_method(self):
        ws = Mock()
        schema = {"type": "object", "additionalProperties": False}
        specs = {"vault.list": {"params": [{"schema": schema}], "result": {"schema": {
            "type": "object", "required": ["items"], "properties": {"items": {"type": "array"}}}}}}
        rpc = probe.checked_rpc(ws, {}, specs, "sensitive-marker")
        with self.assertRaises(ValueError):
            rpc("vault.list", {"profile": "other"})
        ws.send.assert_not_called()
        for rid, response in enumerate(({"result": {"items": ["sensitive-marker"]}},
                                        {"result": {"items": ["c2Vuc2l0aXZlLW1hcmtlcg=="]}},
                                        {"result": {"items": {}}}, {"error": {"code": -32601}}), 1):
            ws.recv.return_value = json.dumps({"id": rid, **response})
            with self.assertRaises(ValueError) as error:
                rpc("vault.list")
            self.assertNotIn("sensitive-marker", str(error.exception))
        self.assertEqual(ws.send.call_count, 4)

    def test_manager_profiles_cannot_share_unlock(self):
        # 주입한 결함은 첫 직원의 해제 상태를 다른 직원에게도 복제한다.
        state = {"enabled": True, "unlocked": False}

        def call(method, params=None, *, expected_error=None):
            if method == "vault.source.set":
                state["enabled"] = params["enabled"]
                return params
            if method == "vault.sources":
                return {"sources": [dict(name=name, installed=True, **state)
                                    for name in ("local", "onepassword", "bitwarden")]}
            if method == "vault.list":
                return {"items": []}
            if method == "vault.unlock" and expected_error is None:
                state["unlocked"] = True
                return {"name": "onepassword", "unlocked": True}

        def other(method):
            result = call(method)
            for row in result["sources"]:
                row["enabled"] = True
            return result

        with self.assertRaisesRegex(ValueError, "교차 해제"):
            probe.probe_manager_lock(call, other, "onepassword", "sample")

    def test_manager_lock_and_failed_unlock_preserve_peer(self):
        def profile(fault):
            enabled = {"local": True, "onepassword": True, "bitwarden": True}
            unlocked = set()

            def call(method, params=None, *, expected_error=None):
                if method == "vault.sources":
                    return {"sources": [dict(name=k, enabled=v, installed=True, unlocked=k in unlocked)
                                        for k, v in enabled.items()]}
                if method == "vault.list":
                    return {"items": [dict(backend=k, id=v, origin="https://example.com") for k, v in
                                      (("onepassword", "op:shared"), ("bitwarden", "bw:shared")) if k in unlocked]}
                name = params["name"]
                if method == "vault.source.set":
                    enabled[name] = params["enabled"]
                    return params
                if method == "vault.lock":
                    unlocked.discard(name)
                    if fault == "lock":
                        unlocked.clear()
                    return {"locked": True}
                self.assertEqual(method, "vault.unlock")
                if params["password"] != "sample":
                    self.assertEqual(expected_error, 5095)
                    if fault == "failure":
                        unlocked.clear()
                    return
                unlocked.add(name)
                return {"name": name, "unlocked": True}

            return call

        for name in ("onepassword", "bitwarden"):
            probe.probe_manager_lock(profile(None), profile(None), name, "sample")
            for fault, reason in (("lock", "잠금 격리"), ("failure", "해제 실패 격리")):
                with self.subTest(name=name, fault=fault), self.assertRaisesRegex(ValueError, reason):
                    probe.probe_manager_lock(profile(None), profile(fault), name, "sample")

    def test_installation_requires_per_profile_and_per_manager_detection(self):
        homes = [self.home / profile for profile in ("alpha", "beta")]
        for home in homes:
            home.mkdir()

        def profile(home, shared=False):
            def call(method):
                self.assertEqual(method, "vault.sources")
                rows = [dict(name="local")]
                for name, binary in (("onepassword", "op"), ("bitwarden", "bw")):
                    installed = ((homes[0] if shared else home) / binary).is_file()
                    rows.append(dict(name=name, installed=installed, unlocked=False))
                return {"sources": rows}
            return call

        with self.assertRaisesRegex(ValueError, "설치 격리"):
            probe.probe_installation(homes, [profile(homes[0]), profile(homes[1], shared=True)], "sample")

    def test_manager_fault_checks_active_employee_session_and_items(self):
        homes = [self.home / profile for profile in ("alpha", "beta")]
        for home in homes:
            home.mkdir()

        def profile(home, fault=None):
            sessions = {}
            binaries = {"onepassword": "op", "bitwarden": "bw"}

            def call(method, params=None, *, expected_error=None):
                if method == "vault.sources":
                    rows = [dict(name="local")]
                    for name, binary in binaries.items():
                        rows.append(dict(name=name, installed=(home / binary).exists(), enabled=True,
                                         unlocked=name in sessions))
                    return {"sources": rows}
                if method == "vault.list":
                    return {"items": [dict(backend=k, label=label) for k, label in sessions.items()]}
                name = params["name"]
                if method == "vault.lock":
                    del sessions[name]
                    return {"locked": True}
                self.assertEqual(method, "vault.unlock")
                marker = home / (binaries[name] + ".fault")
                if marker.exists() or params["password"] != "sample":
                    self.assertEqual(expected_error, 5095)
                    if marker.exists() and fault != "ignored":
                        marker.write_text("failed")
                        if fault == "cross":
                            peer_sessions.clear()
                    return
                self.assertIsNone(expected_error)
                sessions[name] = home.name if fault != "stale" else homes[0].name
                return dict(name=name, unlocked=True)

            return call, sessions

        calls = [profile(home)[0] for home in homes]
        probe.probe_installation(homes, calls, "sample")
        for name in ("onepassword", "bitwarden"):
            probe.probe_manager_fault(homes, calls, name, "sample")
            for fault, reason in (("cross", "직원 간 장애 격리"), ("ignored", "CLI 장애 주입"),
                                  ("stale", "직원별 목록 구분")):
                first, peer_sessions = profile(homes[0])
                second, _ = profile(homes[1], fault)
                with self.subTest(name=name, fault=fault), self.assertRaisesRegex(ValueError, reason):
                    probe.probe_manager_fault(homes, [first, second], name, "sample")

    def test_list_fault_requires_5095_without_partial_result(self):
        schema = {"type": "object"}
        spec = {"params": [{"schema": schema}], "result": {"schema": schema}}
        ws = Mock()
        rpc = probe.checked_rpc(ws, {}, {"vault.list": spec}, "sample")
        for rid, frame in enumerate(({"error": {"code": 5195}},
                                     {"error": {"code": 5095}, "result": {"items": []}},
                                     {"result": {"items": []}}), 1):
            ws.recv.return_value = json.dumps(dict(id=rid, **frame))
            with self.assertRaisesRegex(ValueError, "거절"):
                rpc("vault.list", expected_error=5095)
        self.assertEqual(ws.send.call_count, 3)

    def test_list_fault_detects_partial_result_lost_peer_and_retries(self):
        probe.install_managers(self.home, "sample")
        for fault in (None, "partial", "lost", "retry"):
            sessions = {}
            failed = False

            def call(method, params=None, *, expected_error=None):
                nonlocal failed
                if method == "vault.list":
                    rows = []
                    for name, token in sessions.items():
                        binary = probe.MANAGERS[name]
                        args, key = (["item", "list"], "OP_SESSION") if binary == "op" else (["list", "items"], "BW_SESSION")
                        command = [str(self.home / binary), *args]
                        result = subprocess.run(command, env={key: token}, capture_output=True, timeout=5)
                        if result.returncode == 70:
                            if fault == "retry":
                                subprocess.run(command, env={key: token}, capture_output=True, timeout=5)
                            continue
                        self.assertEqual(result.returncode, 0)
                        rows.append(dict(backend=name, id=json.loads(result.stdout)[0]["id"]))
                    if len(rows) == 1:
                        self.assertEqual(expected_error, 5095)
                        failed = True
                        if fault != "partial":
                            return None
                    elif failed and fault == "lost":
                        rows.pop()
                    return {"items": rows}
                name = params["name"]
                if method == "vault.lock":
                    del sessions[name]
                    return {"locked": True}
                self.assertEqual(method, "vault.unlock")
                binary = probe.MANAGERS[name]
                command = [str(self.home / binary), "signin" if binary == "op" else "unlock"]
                sessions[name] = subprocess.run(command, input="sample", text=True, check=True,
                                                env={"HERMES_BW_MASTER": "sample"}, capture_output=True,
                                                timeout=5).stdout.strip()
                return dict(name=name, unlocked=True)

            with self.subTest(fault=fault):
                if fault is None:
                    probe.probe_list_fault(self.home, call, "sample")
                    self.assertFalse(sessions)
                else:
                    reason = {"retry": "호출 횟수", "lost": "항목 보존", "partial": "결과 반환"}[fault]
                    with self.assertRaisesRegex(ValueError, reason):
                        probe.probe_list_fault(self.home, call, "sample")

    def test_fake_managers(self):
        probe.install_managers(self.home, "sample")
        other_home = self.home / "other"
        other_home.mkdir()
        probe.install_managers(other_home, "sample")
        previous_token = None
        for binary, unlock, listing, session in (
            ("op", ["signin", "--raw"], ["item", "list"], "OP_SESSION"),
            ("bw", ["unlock", "--raw"], ["list", "items"], "BW_SESSION"),
        ):
            def cli(args, password="", token="", home=self.home):
                env = {session: token, "HOME": str(home), "HERMES_HOME": str(home)}
                if binary == "bw":
                    env["HERMES_BW_MASTER"] = password
                return subprocess.run([str(home / binary), *args], env=env, capture_output=True,
                                      input=password if binary == "op" else "", text=True, timeout=5)

            self.assertEqual(cli(unlock, "wrong").returncode, 1)
            fault = self.home / (binary + ".fault")
            fault.touch()
            result = cli(unlock, "sample")
            self.assertEqual(result.returncode, 70)
            self.assertFalse(result.stdout or result.stderr)
            self.assertEqual(fault.read_text(), "failed")
            self.assertEqual(cli(unlock, "sample", home=other_home).returncode, 0)
            fault.unlink()
            self.assertNotEqual(cli(listing).returncode, 0)
            token = cli(unlock, "sample").stdout.strip()
            self.assertEqual(cli(listing, token=token, home=other_home).returncode, 1)
            if previous_token:
                self.assertEqual(cli(listing, token=previous_token).returncode, 1)
            previous_token = token
            self.assertEqual(json.loads(cli(listing, token=token).stdout)[0]["id"], "shared")
            self.assertNotEqual(cli(["get", "password"], token=token).returncode, 0)

    @unittest.skipUnless(sys.platform == "darwin", "macOS 실행 제한")
    def test_sandbox_denies_unlisted_executable(self):
        # 실행 제한이 /Users를 읽지 못하게 하므로 그 아래의 파이썬으로는 허용한 대역도 켜지지 않는다.
        for python in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                       "/Library/Developer/CommandLineTools/usr/bin/python3"):
            if not Path(python).is_file():
                continue
            executable, prefix = subprocess.run(
                [python, "-Ic", "import sys; print(sys.executable, sys.base_prefix, sep='\\n')"],
                check=True, capture_output=True, text=True).stdout.splitlines()
            if not any(Path(path).is_relative_to("/Users")
                       for path in (executable, Path(executable).resolve(), Path(prefix).resolve())):
                break
        else:
            self.skipTest("/Users 밖에 파이썬이 없어 실행 제한을 확인할 수 없음")
        profile = self.home / "probe/.hermes/profiles/alpha"
        profile.mkdir(parents=True)
        with patch.multiple(sys, executable=executable, base_prefix=prefix):
            policy = probe.sandbox(self.home)
            probe.install_managers(profile, "sample")
        allowed = subprocess.run(policy + [str(profile / "op"), "signin"], input=b"sample", capture_output=True)
        denied = subprocess.run(policy + ["/usr/bin/true"], capture_output=True)
        self.assertEqual(allowed.returncode, 0)
        self.assertNotEqual(denied.returncode, 0)


if __name__ == "__main__":
    unittest.main()
