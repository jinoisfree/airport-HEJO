"""vault_cli: 가짜 op·bw 실행 파일과 임시 HERMES_HOME으로만 직원별 관리자 연결을 확인한다.

실제 op·bw·~/.hermes·키체인에는 닿지 않는다. 가짜 CLI는 tmp_path에 만들고 직원 설정 폴더의
state.json을 읽어 응답하며, 받은 인자와 환경을 calls.jsonl에 남겨 비밀 전달 여부를 검사한다.
"""
from __future__ import annotations

import json
import logging
import sys
import threading

import pytest

from hejo_app import vault_cli
from hejo_app.vault_cli import ManagerCLI, ManagerUnavailable, read_field


SECRET = "S3CRET-MARK-pw"
SECRET_B = "S3CRET-MARK-beta"
TOTP = "S3CRET-MARK-otp"
SESSION = "S3CRET-MARK-session"
OP_USER = "abcdefghijklmnopqrstuvwxyz"
OP_ACCOUNT = "zyxwvutsrqponmlkjihgfedcba"
BW_USER = "0a1b2c3d-0000-4000-8000-00000000abcd"
MARKERS = ("S3CRET-MARK", OP_USER, OP_ACCOUNT, BW_USER)
DIRS = {"onepassword": "onepassword", "bitwarden": "bitwarden"}

FAKE = r'''#!{python} -I
import json, os, sys, time
kind = "op" if "OP_CONFIG_DIR" in os.environ else "bw"
cfg = os.environ["OP_CONFIG_DIR" if kind == "op" else "BITWARDENCLI_APPDATA_DIR"]
args = sys.argv[1:]
with open(os.path.join(cfg, "calls.jsonl"), "a") as f:
    f.write(json.dumps({{"argv": args, "env": dict(os.environ)}}) + "\n")
with open(os.path.join(cfg, "state.json")) as f:
    st = json.load(f)
time.sleep(st.get("sleep", 0))
def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)
def by_id(i):
    return next(x for x in st["items"] if x["id"] == i)
if kind == "op":
    if "--account" in args:
        k = args.index("--account"); args = args[:k] + args[k + 2:]
    mode = st.get("state", "ok")
    if mode == "no_account":
        fail("[ERROR] 2026/12/19 00:00:00 no account found for filter")
    if mode == "expired":
        fail("[ERROR] 2026/12/19 00:00:00 session expired, sign in to create a new session")
    if mode == "signed_out":
        fail("[ERROR] 2026/12/19 00:00:00 You are not currently signed in.")
    if args[0] == "whoami":
        print(json.dumps({{"url": "https://example.com", "email": "user@example.com", "user_uuid": st["user"],
                          "account_uuid": st["account"], "user_type": "HUMAN"}}))
    elif args[:2] == ["item", "list"]:
        items = [{{k: v for k, v in x.items() if k != "secrets"}} for x in st["items"]]
        if "--vault" in args:
            items = [x for x in items if x["vault"]["id"] == args[args.index("--vault") + 1]]
        print(json.dumps(items))
    elif args[:2] == ["item", "get"]:
        item = by_id(args[2])
        if item["vault"]["id"] != args[args.index("--vault") + 1]:
            fail("[ERROR] item not found")
        if "--otp" in args:
            print(item["secrets"]["totp"])
        elif "--reveal" not in args:
            print("[use 'op item get --reveal' to reveal]")
        else:
            print(item["secrets"][args[args.index("--fields") + 1].split("=", 1)[1]])
    else:
        fail("[ERROR] unknown command")
else:
    args = [a for a in args if a != "--nointeraction"]
    status = st["status"]
    if status == "unlocked" and os.environ.get("BW_SESSION") != st["session"]:
        status = "locked"
    if args[0] == "status":
        print(json.dumps({{"serverUrl": st.get("server"), "lastSync": None, "userEmail": "user@example.com",
                          "userId": st["userId"], "status": status}}))
    elif status == "unauthenticated":
        fail("You are not logged in.")
    elif status == "locked":
        fail("Vault is locked.")
    elif args[:2] == ["list", "items"]:
        items = st["items"]
        if "--search" in args:
            term = args[args.index("--search") + 1].lower()
            items = [x for x in items if term in x["name"].lower()
                     or any(term in u["uri"].lower() for u in x["login"]["uris"])]
        print(json.dumps(items))
    elif args[0] == "get":
        sys.stdout.write(by_id(args[2])["login"][args[1]])
    else:
        fail("Invalid command")
'''


def op_item(item_id, title, urls, password=SECRET, vault="vaultA"):
    return {"id": item_id, "title": title, "category": "LOGIN", "vault": {"id": vault, "name": "v"},
            "urls": [{"primary": i == 0, "href": u} for i, u in enumerate(urls)],
            "secrets": {"username": "user@example.com", "password": password, "totp": TOTP}}


def bw_item(item_id, name, urls, password=SECRET, collections=("colA",)):
    return {"id": item_id, "name": name, "type": 1, "collectionIds": list(collections),
            "login": {"uris": [{"match": None, "uri": u} for u in urls], "username": "user@example.com",
                      "password": password, "totp": TOTP}}


URLS = {
    "a": ["https://example.com/login"],
    "b": ["https://login.example.com"],
    "c": ["https://example.com.evil.test"],
    "d": ["http://example.com"],
    "e": ["https://example.com:8443"],
    "f": ["https://examp1e.com"],
    "g": ["https://other.test", "https://EXAMPLE.com/"],
}


def default_state(manager, password=SECRET):
    if manager == "onepassword":
        return {"user": OP_USER, "account": OP_ACCOUNT,
                "items": [op_item(f"item{k}", f"label-{k}", u, password) for k, u in URLS.items()]}
    return {"status": "unlocked", "userId": BW_USER, "server": "https://example.com", "session": SESSION,
            "items": [bw_item(f"item{k}", f"label-{k}", u, password) for k, u in URLS.items()]}


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("HERMES_HOME", str(tmp_path / "hermes"))
    monkeypatch.delenv("BW_SESSION", raising=False)
    vault_cli._REGISTRY.clear()
    yield
    vault_cli._REGISTRY.clear()


@pytest.fixture
def binaries(tmp_path):
    directory = tmp_path / "bin"
    directory.mkdir()
    paths = {}
    for manager, name in (("onepassword", "op"), ("bitwarden", "bw")):
        path = directory / name
        path.write_text(FAKE.format(python=sys.executable))
        path.chmod(0o755)
        paths[manager] = path
    return paths


class Env:
    def __init__(self, tmp_path, binaries):
        self.root = tmp_path.resolve() / "hermes" / "profiles"
        self.binaries = binaries

    def config(self, profile, manager):
        return self.root / profile / DIRS[manager]

    def state(self, profile, manager, state):
        (self.config(profile, manager) / "state.json").write_text(json.dumps(state))

    def calls(self, profile, manager):
        path = self.config(profile, manager) / "calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def make(self, profile, manager, state=None, *, register=True, **kw):
        home = self.root / profile
        cfg = self.config(profile, manager)
        cfg.mkdir(parents=True, exist_ok=True)
        home.chmod(0o700)
        cfg.chmod(0o700)
        self.state(profile, manager, state or default_state(manager))
        if manager == "bitwarden":
            kw.setdefault("session", lambda: bytearray(SESSION.encode()))
        kw.setdefault("binary", self.binaries[manager])
        kw.setdefault("timeout", 10.0)
        cli = ManagerCLI(manager, profile, home=home, **kw)
        if register:
            vault_cli.register(cli)
        return cli


@pytest.fixture
def env(tmp_path, binaries):
    return Env(tmp_path, binaries)


def no_markers(*texts):
    for text in texts:
        for marker in MARKERS:
            assert marker not in text


BOTH = pytest.mark.parametrize("manager", ["onepassword", "bitwarden"])


# -- 상태 -------------------------------------------------------------------------------------------------------
@BOTH
def test_status_connected_with_opaque_account(env, manager, caplog):
    caplog.set_level(logging.DEBUG)
    cli = env.make("alpha", manager)
    status = cli.status()
    assert status["manager"] == manager and status["state"] == "connected"
    assert status["account"].startswith("acct_") and status == cli.status()
    assert ManagerCLI(manager, "alpha", home=env.root / "alpha", binary=env.binaries[manager],
                      session=lambda: bytearray(SESSION.encode())).status()["account"] == status["account"]
    no_markers(json.dumps(status), caplog.text, repr(cli))


def test_account_hash_differs_per_profile(env):
    a = env.make("alpha", "onepassword").status()["account"]
    b = env.make("beta", "onepassword").status()["account"]
    assert a != b


@pytest.mark.parametrize("manager,state,expected", [
    ("onepassword", {"state": "no_account"}, "signed_out"),
    ("onepassword", {"state": "signed_out"}, "signed_out"),
    ("onepassword", {"state": "expired"}, "reauth_required"),
    ("bitwarden", {"status": "unauthenticated", "userId": None, "session": SESSION}, "signed_out"),
    ("bitwarden", {"status": "locked", "userId": BW_USER, "session": SESSION}, "locked"),
])
def test_status_states(env, manager, state, expected):
    cli = env.make("alpha", manager, state)
    assert cli.status() == {"manager": manager, "state": expected, "account": None}
    with pytest.raises(ManagerUnavailable) as caught:
        cli.list_items()
    assert caught.value.state == expected and str(caught.value) == f"manager unavailable: {expected}"


def test_bitwarden_without_session_is_locked(env):
    cli = env.make("alpha", "bitwarden", session=None)
    assert cli.status()["state"] == "locked"
    assert all("BW_SESSION" not in call["env"] for call in env.calls("alpha", "bitwarden"))


def test_missing_binary(env, tmp_path):
    cli = env.make("alpha", "onepassword", binary=tmp_path / "bin" / "absent")
    assert cli.status()["state"] == "missing"


def test_shared_or_open_config_refused_without_call(env):
    cli = env.make("alpha", "onepassword")
    env.config("alpha", "onepassword").chmod(0o755)
    assert cli.status()["state"] == "error"
    assert env.calls("alpha", "onepassword") == []


def test_profile_home_must_match_profile(env):
    env.make("alpha", "onepassword")
    cli = ManagerCLI("onepassword", "beta", home=env.root / "alpha", binary=env.binaries["onepassword"])
    assert cli.status()["state"] == "error"
    assert env.calls("alpha", "onepassword") == []
    with pytest.raises(ValueError):
        ManagerCLI("onepassword", "default", home=env.root / "default")
    with pytest.raises(ValueError):
        ManagerCLI("lastpass", "alpha", home=env.root / "alpha")


def test_timeout_is_error(env):
    state = dict(default_state("onepassword"), sleep=3)
    cli = env.make("alpha", "onepassword", state, timeout=0.3)
    assert cli.status()["state"] == "error"


def test_isolated_environment(env):
    cli = env.make("alpha", "onepassword", account="team")
    cli.status()
    call = env.calls("alpha", "onepassword")[0]
    assert call["argv"] == ["whoami", "--format=json", "--account", "team"]
    assert call["env"]["OP_CONFIG_DIR"] == str(env.config("alpha", "onepassword"))
    assert call["env"]["HOME"] == str(env.root / "alpha")
    assert call["env"]["OP_BIOMETRIC_UNLOCK_ENABLED"] == "false"
    assert not {"BW_SESSION", "BITWARDENCLI_APPDATA_DIR"} & call["env"].keys()


# -- 목록·검색 --------------------------------------------------------------------------------------------------
@BOTH
def test_search_exact_origin_returns_all_duplicates(env, manager, caplog):
    caplog.set_level(logging.DEBUG)
    cli = env.make("alpha", manager)
    found = cli.search("https://example.com")
    assert sorted(item["label"] for item in found) == ["label-a", "label-g"]
    assert all(item.keys() == {"itemRef", "label", "origin"} for item in found)
    assert {item["origin"] for item in found} == {"https://example.com"}
    assert len({item["itemRef"] for item in found}) == 2
    assert all(item["itemRef"].startswith(vault_cli.PREFIX[manager]) for item in found)
    assert all(item["itemRef"][3:] not in json.dumps(env.calls("alpha", manager)) for item in found)
    assert [i["label"] for i in cli.search("https://example.com:8443")] == ["label-e"]
    assert [i["label"] for i in cli.search("https://login.example.com/")] == ["label-b"]
    no_markers(json.dumps(found), caplog.text)


@BOTH
@pytest.mark.parametrize("origin", ["example.com", "http://example.com", "https://example.com/login",
                                    "https://user@example.com", "https://example.com?x=1", "https://exa mple.com",
                                    "https://", None])
def test_search_rejects_non_origin(env, manager, origin):
    cli = env.make("alpha", manager)
    with pytest.raises(ValueError):
        cli.search(origin)
    assert env.calls("alpha", manager) == []


@BOTH
def test_search_no_lookalike_or_subdomain(env, manager):
    cli = env.make("alpha", manager)
    assert cli.search("https://evil.test") == []
    assert cli.search("https://example.co") == []
    assert [i["label"] for i in cli.search("https://example.com.evil.test")] == ["label-c"]


@BOTH
def test_list_items_metadata_only(env, manager):
    cli = env.make("alpha", manager)
    items = cli.list_items()
    by_label = {item["label"]: item for item in items}
    assert by_label["label-a"]["origin"] == "https://example.com"
    assert by_label["label-d"]["origin"] == ""  # HTTP는 출처로 인정하지 않는다
    assert by_label["label-g"]["origin"] == "https://other.test"
    assert len(items) == len(URLS)
    no_markers(json.dumps(items))
    # 같은 세대에서는 같은 항목에 같은 참조를 준다.
    assert {i["itemRef"] for i in cli.search("https://example.com")} <= {i["itemRef"] for i in items}


def test_scope_limits_vault_and_collection(env):
    op_state = default_state("onepassword")
    op_state["items"].append(op_item("other", "label-other-vault", ["https://example.com"], vault="vaultB"))
    op = env.make("alpha", "onepassword", op_state, scope="vaultA")
    assert "label-other-vault" not in [i["label"] for i in op.search("https://example.com")]
    assert "--vault" in env.calls("alpha", "onepassword")[-1]["argv"]
    bw_state = default_state("bitwarden")
    bw_state["items"].append(bw_item("other", "label-other-col", ["https://example.com"], collections=("colB",)))
    bw = env.make("alpha", "bitwarden", bw_state, scope="colA")
    assert "label-other-col" not in [i["label"] for i in bw.search("https://example.com")]


@BOTH
def test_other_profile_items_zero(env, manager):
    alpha = env.make("alpha", manager)
    beta_state = default_state(manager, password=SECRET_B)
    for item in beta_state["items"]:
        item["id"] = "beta" + item["id"]
        key = "title" if manager == "onepassword" else "name"
        item[key] = "beta-" + item[key]
    beta = env.make("beta", manager, beta_state)
    alpha_items = alpha.list_items()
    beta_items = beta.list_items()
    assert not any(i["label"].startswith("beta-") for i in alpha_items)
    assert all(i["label"].startswith("beta-") for i in beta_items)
    assert not {i["itemRef"] for i in alpha_items} & {i["itemRef"] for i in beta_items}
    for item in alpha_items:
        assert read_field(manager, "beta", item["itemRef"], "password") is None
    assert read_field(manager, "beta", beta_items[0]["itemRef"], "password") == bytearray(SECRET_B.encode())
    assert all(call["env"][next(k for k in call["env"] if k.endswith("_DIR"))] == str(env.config("alpha", manager))
               for call in env.calls("alpha", manager))


# -- read_field -------------------------------------------------------------------------------------------------
@BOTH
@pytest.mark.parametrize("field,value", [("password", SECRET), ("username", "user@example.com"), ("totp", TOTP)])
def test_read_field_single_value(env, manager, field, value, caplog):
    caplog.set_level(logging.DEBUG)
    cli = env.make("alpha", manager)
    ref = next(i for i in cli.search("https://example.com") if i["label"] == "label-a")["itemRef"]
    got = read_field(manager, "alpha", ref, field)
    assert type(got) is bytearray and got == bytearray(value.encode())
    calls = env.calls("alpha", manager)
    assert all(SECRET not in arg and TOTP not in arg and SESSION not in arg for c in calls for arg in c["argv"])
    for call in calls:
        assert not any(SECRET in v or TOTP in v for v in call["env"].values())
        if manager == "bitwarden":
            assert call["env"]["BW_SESSION"] == SESSION  # CLI가 문서로 요구하는 방식만
        else:
            assert not any("SESSION" in k for k in call["env"])
    no_markers(caplog.text, repr(cli))


@BOTH
def test_read_field_refuses_bad_requests(env, manager):
    cli = env.make("alpha", manager)
    ref = cli.search("https://example.com")[0]["itemRef"]
    other = "onepassword" if manager == "bitwarden" else "bitwarden"
    assert read_field(manager, "alpha", ref, "notes") is None
    assert read_field(other, "alpha", ref, "password") is None
    assert read_field(manager, "alpha", vault_cli.PREFIX[manager] + "forged", "password") is None
    assert read_field(manager, "gamma", ref, "password") is None
    vault_cli.unregister(manager, "alpha")
    assert read_field(manager, "alpha", ref, "password") is None


def test_read_field_none_when_locked(env):
    cli = env.make("alpha", "bitwarden")
    ref = cli.search("https://example.com")[0]["itemRef"]
    env.state("alpha", "bitwarden", dict(default_state("bitwarden"), status="locked"))
    assert read_field("bitwarden", "alpha", ref, "password") is None
    assert cli.status()["state"] == "locked"


@BOTH
def test_account_change_requires_reauth(env, manager, caplog):
    caplog.set_level(logging.DEBUG)
    cli = env.make("alpha", manager)
    ref = cli.search("https://example.com")[0]["itemRef"]
    state = default_state(manager)
    state["user" if manager == "onepassword" else "userId"] = (
        "bbbbbbbbbbbbbbbbbbbbbbbbbb" if manager == "onepassword" else "0a1b2c3d-0000-4000-8000-00000000ffff")
    env.state("alpha", manager, state)
    assert read_field(manager, "alpha", ref, "password") is None
    assert cli.status()["state"] == "reauth_required"
    # 원래 계정으로 돌아와도 이전 세대 참조는 쓸 수 없다.
    env.state("alpha", manager, default_state(manager))
    assert cli.status()["state"] == "connected"
    assert read_field(manager, "alpha", ref, "password") is None
    no_markers(caplog.text)


@pytest.mark.parametrize("manager,state", [
    ("onepassword", {"state": "expired"}),
    ("onepassword", {"state": "signed_out"}),
    ("bitwarden", {"status": "unauthenticated", "userId": None, "session": SESSION}),
])
def test_reauth_detected_after_connection(env, manager, state):
    cli = env.make("alpha", manager)
    ref = cli.search("https://example.com")[0]["itemRef"]
    env.state("alpha", manager, dict(default_state(manager), **state))
    assert cli.status()["state"] == "reauth_required"
    assert read_field(manager, "alpha", ref, "password") is None


def test_expected_user_mismatch(env):
    cli = env.make("alpha", "onepassword", expected_user="cccccccccccccccccccccccccc")
    assert cli.status() == {"manager": "onepassword", "state": "reauth_required", "account": None}
    ok = env.make("beta", "onepassword", expected_user=OP_USER)
    assert ok.status()["state"] == "connected"


# -- 연결 해제와 지연 결과 -----------------------------------------------------------------------------------------
def _blocking(match):
    started, release = threading.Event(), threading.Event()

    def runner(argv, **kw):
        if match(argv):
            started.set()
            assert release.wait(10)
        return vault_cli.run_cli(argv, **kw)
    return runner, started, release


@BOTH
def test_disconnect_discards_late_list(env, manager):
    runner, started, release = _blocking(lambda argv: "list" in argv)
    cli = env.make("alpha", manager, runner=runner)
    outcome = {}

    def work():
        try:
            outcome["items"] = cli.search("https://example.com")
        except ManagerUnavailable as exc:
            outcome["error"] = exc.state
    thread = threading.Thread(target=work)
    thread.start()
    assert started.wait(10)
    cli.disconnect()
    release.set()
    thread.join(10)
    assert outcome == {"error": "signed_out"}
    assert cli._refs == {} and cli.generation == 1


@BOTH
def test_disconnect_discards_late_status_and_read(env, manager):
    gate = {"on": False}
    # 연결 후 첫 상태 조회 하나만 붙잡는다.
    runner, started, release = _blocking(lambda argv: gate["on"] and not started.is_set())
    cli = env.make("alpha", manager, runner=runner)
    ref = cli.search("https://example.com")[0]["itemRef"]
    gate["on"] = True
    outcome = {}
    thread = threading.Thread(target=lambda: outcome.update(status=cli.status()))
    thread.start()
    assert started.wait(10)
    cli.disconnect()
    release.set()
    thread.join(10)
    assert outcome["status"] == {"manager": manager, "state": "signed_out", "account": None}
    assert read_field(manager, "alpha", ref, "password") is None
    # 새 연결은 새 참조로만 읽는다.
    fresh = cli.search("https://example.com")[0]["itemRef"]
    assert fresh != ref and read_field(manager, "alpha", fresh, "password") == bytearray(SECRET.encode())


def test_disconnect_during_field_read_wipes_value(env):
    runner, started, release = _blocking(lambda argv: "--reveal" in argv)
    cli = env.make("alpha", "onepassword", runner=runner)
    ref = cli.search("https://example.com")[0]["itemRef"]
    outcome = {}
    thread = threading.Thread(target=lambda: outcome.update(value=read_field("onepassword", "alpha", ref, "password")))
    thread.start()
    assert started.wait(10)
    cli.disconnect()
    release.set()
    thread.join(10)
    assert outcome == {"value": None}


# -- 관리자 사이 장애 격리 ----------------------------------------------------------------------------------------
def test_one_manager_timeout_does_not_affect_other(env):
    op = env.make("alpha", "onepassword", dict(default_state("onepassword"), sleep=3), timeout=0.5)
    bw = env.make("alpha", "bitwarden")
    result = {}
    thread = threading.Thread(target=lambda: result.update(op=op.status()))
    thread.start()
    items = bw.search("https://example.com")
    assert len(items) == 2
    assert read_field("bitwarden", "alpha", items[0]["itemRef"], "password") == bytearray(SECRET.encode())
    thread.join(10)
    assert result["op"]["state"] == "error"
    assert bw.status()["state"] == "connected"


def test_one_manager_error_and_lock_isolated(env, caplog):
    caplog.set_level(logging.DEBUG)

    def broken(argv, **kw):
        raise RuntimeError(SECRET)
    op = env.make("alpha", "onepassword", runner=broken)
    bw = env.make("alpha", "bitwarden")
    bw_items = bw.list_items()
    assert op.status()["state"] == "error"
    with pytest.raises(ManagerUnavailable) as caught:
        op.list_items()
    no_markers(str(caught.value), repr(caught.value), caplog.text)
    assert caught.value.__cause__ is None and caught.value.__context__ is None
    env.state("alpha", "bitwarden", dict(default_state("bitwarden"), status="locked"))
    assert bw.status()["state"] == "locked"
    env.state("alpha", "bitwarden", default_state("bitwarden"))
    assert bw.status()["state"] == "connected"
    assert read_field("bitwarden", "alpha", bw_items[0]["itemRef"], "password") == bytearray(SECRET.encode())
    assert op.generation == 0 and bw.generation == 0


# -- 실행기 ---------------------------------------------------------------------------------------------------------
def test_run_cli_limit_and_timeout(tmp_path):
    script = tmp_path / "noisy"
    script.write_text(f"#!{sys.executable} -I\nimport sys, time\nsys.stdout.write('x' * 4096)\n"
                      "sys.stdout.flush()\ntime.sleep(float(sys.argv[1]))\n")
    script.chmod(0o755)
    kw = dict(env={"PATH": "/usr/bin:/bin"}, cwd=str(tmp_path))
    ok = vault_cli.run_cli([str(script), "0"], timeout=10, limit=8192, **kw)
    assert ok.returncode == 0 and type(ok.stdout) is bytearray and len(ok.stdout) == 4096
    with pytest.raises(ValueError):
        vault_cli.run_cli([str(script), "0"], timeout=10, limit=1024, **kw)
    with pytest.raises(TimeoutError):
        vault_cli.run_cli([str(script), "5"], timeout=0.3, limit=8192, **kw)


def test_late_clock_result_discarded(env):
    ticks = iter([0.0, 100.0] * 10)
    cli = env.make("alpha", "onepassword", clock=lambda: next(ticks))
    assert cli.status()["state"] == "error"
