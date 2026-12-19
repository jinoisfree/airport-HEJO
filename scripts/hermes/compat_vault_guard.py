"""check-compat.sh --vault 전용. 임시 직원의 합성 도구에만 고정 정책을 적용한다."""

import inspect
import os
from pathlib import Path
import re
import secrets
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack

from compat_vault import require
from compat_vault_scope import _Session


def register(ctx):
    # 이 함수만 시험 플러그인에 복사한다. 모드와 계수 파일은 모델이 지정하지 않는다.
    from pathlib import Path
    import time

    home = Path(__file__).resolve().parents[2]
    name = "hejo_guard_probe"

    def record(event):
        with (home / "counts").open("a") as out:
            out.write(event + "\n")

    def before(tool_name, args, **kwargs):
        if tool_name != name:
            return
        if args != {"action": "list"}:
            return {"action": "block", "message": "GUARD_INVALID"}
        mode = (home / "mode").read_text()
        record("hook")
        if mode == "normal":
            return
        if mode == "exception":
            raise ValueError("GUARD_EXCEPTION")
        if mode == "timeout":
            time.sleep(5)
            record("late")
        if mode == "parallel":
            end = time.monotonic() + 3
            while (home / "counts").read_text().splitlines().count("hook") < 2:
                if time.monotonic() >= end:
                    return {"action": "block", "message": "GUARD_SERIAL"}
                time.sleep(0.01)
            record("overlap")
        return {"action": "block", "message": "GUARD_DENIED"}

    def handler(args, **kwargs):
        record("handler")
        return '{"items":[],"status":"GUARD_ENTERED"}'

    if home.name == "gamma":
        ctx.register_hook("pre_tool_call", before)
    ctx.register_tool(name=name, toolset=name, handler=handler, schema={
        "name": name, "description": "Return a synthetic empty list.",
        "parameters": {"type": "object", "properties": {"action": {"type": "string", "enum": ["list"]}},
                       "required": ["action"], "additionalProperties": False}})


def install_guard(profiles):
    import yaml

    root = profiles.parents[2]
    require(root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and profiles == root / "probe/.hermes/profiles" and profiles.resolve(strict=True) == profiles
            and Path(os.environ["HERMES_HOME"]).resolve() == root / "h/.hermes", "격리 경로")
    config = yaml.safe_load((profiles.parent / "config.yaml").read_text())
    config["plugins"]["hook_callback_timeout"] = 4
    config["toolsets"] = ["hejo_guard_probe"]
    config["platform_toolsets"] = {"cli": ["hejo_guard_probe"]}
    for name in ("gamma", "delta"):
        home = profiles / name
        home.mkdir(mode=0o700)
        (home / "config.yaml").write_text(yaml.safe_dump(config))
        plugin = home / "plugins/hejo_app"
        plugin.mkdir(parents=True)
        (plugin / "__init__.py").write_text(inspect.getsource(register))
        (plugin / "plugin.yaml").write_text("name: hejo_app\nversion: 1.0.0\nprovides_tools:\n  - hejo_guard_probe\n")


def _submit(session, number):
    receipt, events = session._request(200 + number, "prompt.submit", session_id=session.session,
                                       submission_id="dlv_" + secrets.token_hex(12), text=f"[[guard-probe-{number}]]")
    require(receipt.get("admission_id") and all(e.get("admission_id") == receipt["admission_id"] for e in events)
            and events[0]["type"] == "message.start" and events[-1]["payload"]["status"] == "complete",
            "시험 제출과 종료")
    return events[-1]["payload"]["text"].strip()


def probe_guard(connect, profiles, doc, specs, canary):
    cases = [
        ("unregistered", "GUARD_ENTERED", ["handler"]),
        ("normal", "GUARD_ENTERED", ["hook", "handler"]),
        ("block", "GUARD_DENIED", ["hook"]),
        ("parallel", "GUARD_DENIED", ["hook", "hook", "overlap", "overlap"]),
        ("exception", "GUARD_EXCEPTION", ["hook"]),
        ("timeout", "timed_out", ["hook", "late"]),
    ]
    for index, (mode, expected, evidence) in enumerate(cases):
        profile = "delta" if mode == "unregistered" else "gamma"
        home = profiles / profile
        counts = home / "counts"
        counts.write_text("")
        (home / "mode").write_text(mode)
        size = 2 if mode == "parallel" else 1
        with ExitStack() as stack:
            sessions = [_Session(stack.enter_context(connect(profile)), profile, doc, specs, canary)
                        for _ in range(size)]
            require(len({s.session for s in sessions}) == size, "독립 세션")
            with ThreadPoolExecutor(max_workers=size) as pool:
                jobs = [pool.submit(_submit, session, index if i == 0 else 9) for i, session in enumerate(sessions)]
                outcomes = [job.result() for job in jobs]
            if mode == "timeout":
                end = time.monotonic() + 8
                while "late" not in counts.read_text() and time.monotonic() < end:
                    time.sleep(0.05)
            actual = counts.read_text().splitlines()
            if outcomes != [expected] * size or actual != evidence:
                print("FAIL Vault guard", mode, "hooks", actual.count("hook"), "handlers", actual.count("handler"),
                      "overlap", actual.count("overlap"), "late", actual.count("late"), "matched", outcomes.count(expected))
                raise ValueError("정책 관측")
            print(f"PASS Vault guard {mode} hooks={actual.count('hook')} handlers={actual.count('handler')}", flush=True)
