"""check-compat.sh --bridge-events 전용. 대행 도구 `tool_call`로 부른 플러그인 도구의 게이트웨이 이벤트 순서를 관측한다.

임시 직원 하나에 무해한 고정 도구(`hejo_bridge_probe`)를 등록한다. 플러그인 도구는 Hermes 기본 설정에서 대행 뒤로
숨겨지며, 임시 프로필 설정에 `tools.tool_search.enabled: on`을 명시한다. 가짜 모델(`[[bridge-probe]]`)은 한 턴에서
시험 도구를 두 차례 부른다: 첫 응답은 직접 보이면 직접, 아니면 `tool_call` 대행으로(어느 쪽인지 모델 기록에 남는다),
첫 결과를 받은 다음 응답은 `tool_call` 대행 스트리밍으로. 두 호출의 고정 인자는 서로 다르다.

판정:
- 각 대행 호출은 `tool.generating {name: tool_call}`이 먼저 오고, 다른 도구 이벤트 없이
  `tool.start {name: hejo_bridge_probe, args: <벗긴 인자>}`가 온다(직접 호출이면 첫 호출에 tool_call 작성 중이 없다).
- 첫 `tool.complete`와 두 번째 `tool.start` 사이(양 끝 제외)의 이벤트는 모두 GAP_ALLOWED 안에 있다.
  `tool.generating`은 이름이 `tool_call`일 때만 허용한다. 목록은 계획 기준(handoff 9.3)에 고정되어 있으며 넓히지 않는다.
관측한 (type, name) 순서, 구간의 `agent.step` 유무와 payload 키 이름, 구간 이벤트의 최상위 필드 유무는 그대로 출력한다.
인자와 결과는 고정 시험값이며 세션 식별자·경로·필드 값은 출력하지 않는다.

    python3 -I compat_bridge.py --self-test     # 판정 함수 자체 시험(Hermes 없이)
"""
from __future__ import annotations

import inspect
import json
import os
from pathlib import Path
import re
import secrets
import sys
import time

TOOL = "hejo_bridge_probe"
BRIDGE = "tool_call"
# 두 호출을 구분하는 고정 인자(fake_model_server.BRIDGE_ARGS와 같다).
ARGS_FIRST = {"action": "echo", "value": "hejo-bridge-first"}
ARGS_SECOND = {"action": "echo", "value": "hejo-bridge-second"}
MARKER = "[[bridge-probe]]"
FINAL = "HEJO_BRIDGE_DONE"
# 첫 tool.complete와 두 번째 tool.start 사이에 허용하는 이벤트(handoff 9.3). tool.generating은 BRIDGE 이름일 때만.
GAP_ALLOWED = frozenset({"agent.step", "session.info", "session.usage", "message.delta", "thinking.delta",
                         "reasoning.available"})
TOP_FIELDS = ("seq", "session_id", "replay_epoch", "execution_generation", "admission_id")


def require(ok, stage):
    if not ok:
        raise ValueError(stage)


def register(ctx):
    # 이 함수만 시험 플러그인에 복사한다. 고정 인자를 받으면 진입 기록을 남기고 고정 결과를 돌려준다.
    import json
    from pathlib import Path

    home = Path(__file__).resolve().parents[2]
    name = "hejo_bridge_probe"

    def handler(args, **kwargs):
        with (home / "bridge-calls").open("a") as out:
            out.write(json.dumps(args, sort_keys=True) + "\n")
        return '{"status":"BRIDGE_ENTERED"}'

    ctx.register_tool(name=name, toolset=name, handler=handler, schema={
        "name": name, "description": "Return a fixed marker for an isolated compatibility probe.",
        "parameters": {"type": "object",
                       "properties": {"action": {"type": "string", "enum": ["echo"]},
                                      "value": {"type": "string"}},
                       "required": ["action", "value"], "additionalProperties": False}})


def install(root):
    import yaml

    profiles = root / "probe/.hermes/profiles"
    require(root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and Path(os.environ["HERMES_HOME"]).resolve() == root / "h/.hermes", "격리 경로")
    profiles.mkdir(parents=True)
    profiles.parent.chmod(0o700)
    config = yaml.safe_load((root / "h/.hermes/config.yaml").read_text())
    config["plugins"]["enabled"] = []
    config["gateway"] = {"multiplex_profiles": True}
    # 공개 런처가 프로필 루트에서 찾는 이 시험의 설치 기록만 연결한다(compat_vault와 같다).
    (profiles.parent / "installs").symlink_to(root / "h/.hermes/installs", target_is_directory=True)
    (profiles.parent / "config.yaml").write_text(yaml.safe_dump(config))
    config["plugins"]["enabled"] = ["hejo_app"]
    config["toolsets"] = [TOOL]
    config["platform_toolsets"] = {"cli": [TOOL]}
    # 대행 활성화: 기본값 auto와 같은 동작이지만 판에 따른 기본값 차이를 없애려고 명시한다. defer 목록은 바꾸지 않는다.
    config["tools"] = {"tool_search": {"enabled": "on"}}
    home = profiles / "bridge"
    home.mkdir(mode=0o700)
    (home / "config.yaml").write_text(yaml.safe_dump(config))
    plugin = home / "plugins/hejo_app"
    plugin.mkdir(parents=True)
    (plugin / "__init__.py").write_text(inspect.getsource(register))
    (plugin / "plugin.yaml").write_text(f"name: hejo_app\nversion: 1.0.0\nprovides_tools:\n  - {TOOL}\n")
    return profiles, home


def _name(event):
    payload = event.get("payload")
    name = payload.get("name") if isinstance(payload, dict) else None
    return name if isinstance(name, str) and name else "-"


def order(events):
    """(type, name) 순서. 연속한 같은 쌍(글 조각 등)은 한 번으로 줄이고 횟수를 붙인다."""
    rows = []
    for event in events:
        pair = (str(event.get("type")), _name(event))
        if rows and rows[-1][0] == pair:
            rows[-1][1] += 1
        else:
            rows.append([pair, 1])
    return [(kind, name, n) for (kind, name), n in rows]


def judge(events, args):
    """대행 호출 한 번의 판정(기존 가설). events는 그 호출 하나만 담은 구간. (통과 여부, 이유)."""
    tools = [e for e in events if str(e.get("type", "")).startswith("tool.")]
    starts = [i for i, e in enumerate(tools) if e.get("type") == "tool.start"]
    if not starts:
        return False, "tool.start 없음"
    first = starts[0]
    start = tools[first]
    if _name(start) == BRIDGE:
        return False, "tool.start 이름이 tool_call(벗겨지지 않음)"
    if _name(start) != TOOL:
        return False, "첫 tool.start 이름이 시험 도구가 아님"
    generating = [i for i, e in enumerate(tools[:first]) if e.get("type") == "tool.generating"]
    if not generating:
        return False, "tool.start 앞에 tool.generating 없음"
    last = generating[-1]
    if _name(tools[last]) != BRIDGE:
        return False, "tool.start 직전 tool.generating 이름이 tool_call이 아님"
    between = tools[last + 1:first]
    if between:
        return False, "tool.generating과 tool.start 사이에 다른 도구 이벤트"
    if any(e.get("type") in ("tool.start", "tool.complete") for e in tools[:last]):
        return False, "tool.generating 앞에 다른 도구 실행"
    payload = start.get("payload") or {}
    if payload.get("args") != args:
        return False, "tool.start args가 벗긴 인자와 다름"
    completes = [e for e in tools[first + 1:] if e.get("type") == "tool.complete"]
    if not completes or _name(completes[0]) != TOOL:
        return False, "시험 도구 tool.complete 없음"
    if len(starts) != 1:
        return False, "tool.start가 한 번이 아님"
    return True, "tool.generating(tool_call) → tool.start(실제 도구, 벗긴 인자), 사이 다른 실행 없음"


def _judge_direct(events, args):
    """직접 호출 한 번의 판정: tool_call 작성 중 없이 실제 도구 이름·인자로 시작하고 완료된다."""
    starts = [e for e in events if e.get("type") == "tool.start"]
    if len(starts) != 1 or _name(starts[0]) != TOOL:
        return False, "직접 호출 tool.start가 시험 도구 한 번이 아님"
    if any(e.get("type") == "tool.generating" and _name(e) != TOOL for e in events):
        return False, "직접 호출 앞에 다른 이름의 tool.generating"
    if (starts[0].get("payload") or {}).get("args") != args:
        return False, "tool.start args가 고정 인자와 다름"
    if not any(e.get("type") == "tool.complete" and _name(e) == TOOL for e in events):
        return False, "시험 도구 tool.complete 없음"
    return True, "직접 호출"


def _gap_allowed(event):
    kind = event.get("type")
    return kind in GAP_ALLOWED or (kind == "tool.generating" and _name(event) == BRIDGE)


def bounds(events):
    """(첫 tool.complete 위치, 두 번째 tool.start 위치). 첫 시작 < 첫 완료 < 두 번째 시작이 아니면 None."""
    starts = [i for i, e in enumerate(events) if e.get("type") == "tool.start"]
    completes = [i for i, e in enumerate(events) if e.get("type") == "tool.complete"]
    if len(starts) < 2 or not completes or not starts[0] < completes[0] < starts[1]:
        return None
    return completes[0], starts[1]


def judge_two(events, first_bridged):
    """두 차례 판정. 첫 호출(직접/대행) → 첫 tool.complete → 허용 목록 구간 → 대행 두 번째 호출. (통과 여부, 이유)."""
    starts = [e for e in events if e.get("type") == "tool.start"]
    if len(starts) != 2:
        return False, f"tool.start가 두 번이 아님({len(starts)})"
    edge = bounds(events)
    if edge is None:
        return False, "첫 tool.start → 첫 tool.complete → 두 번째 tool.start 순서가 아님"
    done, second = edge
    ok, why = (judge if first_bridged else _judge_direct)(events[:done + 1], ARGS_FIRST)
    if not ok:
        return False, "첫 호출: " + why
    outside = [f"{e.get('type')}:{_name(e)}" for e in events[done + 1:second] if not _gap_allowed(e)]
    if outside:
        return False, "구간에 목록 밖 이벤트: " + " ".join(outside)
    ok, why = judge(events[done + 1:], ARGS_SECOND)
    if not ok:
        return False, "두 번째 호출: " + why
    return True, ("첫 호출(" + ("대행" if first_bridged else "직접") + ") 완료 → 허용 목록 안 구간 → "
                  "tool.generating(tool_call) → tool.start(실제 도구, 벗긴 두 번째 인자)")


def fields(events):
    """이벤트 종류별 최상위 필드 유무. {종류: (개수, {필드: 'all'|'none'|'k/n'})}. 값은 담지 않는다(None이면 없음)."""
    table = {}
    for event in events:
        table.setdefault(str(event.get("type")), []).append(event)
    out = {}
    for kind, group in table.items():
        marks = {}
        for field in TOP_FIELDS:
            have = sum(1 for e in group if e.get(field) is not None)
            marks[field] = "all" if have == len(group) else "none" if have == 0 else f"{have}/{len(group)}"
        out[kind] = (len(group), marks)
    return out


def _turn(ws):
    deadline = time.monotonic() + 120
    session = None
    events = []
    rid = 0

    def request(method, **params):
        nonlocal rid
        rid += 1
        ws.send(json.dumps(dict(jsonrpc="2.0", id=rid, method=method, params=params)))
        reply = None
        while reply is None or (method == "prompt.submit"
                                and not any(e.get("type") == "message.complete" for e in events)):
            frame = json.loads(ws.recv(timeout=deadline - time.monotonic()))
            if "id" in frame:
                require(reply is None and frame["id"] == rid and "error" not in frame
                        and isinstance(frame.get("result"), dict), method + " 응답")
                reply = frame["result"]
            elif frame.get("method") == "event":
                event = frame.get("params") or {}
                if session and event.get("session_id") == session:
                    events.append(event)
        return reply

    snapshot = request("session.create", source="gui", client={"name": "hejo"},
                       request_id="tsess_" + secrets.token_hex(12))
    session = snapshot.get("session_id")
    require(isinstance(session, str) and session, "세션 생성")
    request("prompt.submit", session_id=session, submission_id="dlv_" + secrets.token_hex(12), text=MARKER)
    return events


def run(src, binary):
    from compat_vault import connection, gateway

    root = src.parent
    require(src.name == "hermes" and binary == src / ".hermes/bin/hermes"
            and Path(sys.prefix).resolve() == root / "venv", "임시 복제본")
    profiles, home = install(root)
    canary = secrets.token_hex(24)
    with gateway(profiles.parent, binary, root, canary) as server, connection(home, *server) as ws:
        events = _turn(ws)
    def say(line):
        print("OBSERVED Bridge " + line, flush=True)

    def row(kinds):
        return " ".join(f"{kind}:{name}" + (f"x{n}" if n > 1 else "") for kind, name, n in order(kinds)) or "(비어 있음)"

    def marks(kinds):
        for kind, (n, have) in fields(kinds).items():
            say(f"fields type={kind} n={n} " + " ".join(f"{k}={v}" for k, v in have.items()))

    scenarios = re.findall(r"scenario=(bridge\w*) stream=(\w+)", (root / "model.log").read_text())
    say("model " + " ".join(f"{name}(stream={stream})" for name, stream in scenarios))
    names = [name for name, _ in scenarios]
    first_bridged = "bridge_first_bridged" in names
    mode = "bridged" if first_bridged else "direct" if "bridge_first_direct" in names else "none"
    say(f"first call={mode}")
    second_streamed = any(name.startswith("bridge_second_bridged") and stream == "True" for name, stream in scenarios)
    say(f"second call bridged_stream={second_streamed} toolVisible={any(n.endswith('_visible') for n in names)}")
    say("order " + row(events))
    for event in events:
        if event.get("type") == "tool.start":
            args = (event.get("payload") or {}).get("args")
            shape = json.dumps(args, sort_keys=True) if args in (ARGS_FIRST, ARGS_SECOND, {}) else (
                "keys=" + ",".join(sorted(args)) if isinstance(args, dict) else type(args).__name__)
            say(f"tool.start name={_name(event)} args={shape} "
                f"fixed={'first' if args == ARGS_FIRST else 'second' if args == ARGS_SECOND else 'no'}")
        elif event.get("type") == "tool.generating":
            say(f"tool.generating name={_name(event)} payloadKeys={','.join(sorted(event.get('payload') or {}))}")
    edge = bounds(events)
    if edge is None:
        say("gap 없음(첫 완료와 두 번째 시작을 찾지 못함)")
    else:
        done, second = edge
        gap = events[done + 1:second]
        say("gap order " + row(gap))
        steps = [e for e in gap if e.get("type") == "agent.step"]
        say(f"gap agent.step={'present' if steps else 'absent'} count={len(steps)}")
        for keys in sorted({",".join(sorted(p)) if isinstance(p, dict) else "payload=" + type(p).__name__
                            for p in (e.get("payload") for e in steps)}):
            say(f"gap agent.step payloadKeys={keys or '(없음)'}")
        outside = [f"{e.get('type')}:{_name(e)}" for e in gap if not _gap_allowed(e)]
        say("gap outside=" + (" ".join(outside) if outside else "(없음)"))
        say("gap fields(구간, 양 끝 제외):")
        marks(gap)
        say("edge fields(양 끝: 첫 tool.complete, 두 번째 tool.start):")
        marks([events[done], events[second]])
    calls = home / "bridge-calls"
    handled = calls.read_text().splitlines() if calls.exists() else []
    expected = [json.dumps(ARGS_FIRST, sort_keys=True), json.dumps(ARGS_SECOND, sort_keys=True)]
    say(f"handler calls={len(handled)} fixedArgs={handled == expected}")
    final = next((e.get("payload") or {} for e in events if e.get("type") == "message.complete"), {})
    say(f"final status={final.get('status')} text={FINAL if FINAL in str(final.get('text')) else 'other'}")
    ok, reason = judge_two(events, first_bridged)
    extra = []
    if mode == "none":
        extra.append("첫 호출 각본 없음")
    if not second_streamed:
        extra.append("두 번째 응답이 tool_call 대행 스트리밍이 아님")
    if handled != expected:
        extra.append(f"handler={len(handled)}")
    if FINAL not in str(final.get("text")):
        extra.append("마무리 글 없음")
    if ok and not extra:
        print(f"PASS Bridge 두 차례 호출 이벤트 순서: {reason}", flush=True)
        return True
    print(f"FAIL Bridge 가설 불일치: {reason}" + ("; " + "; ".join(extra) if extra else ""), flush=True)
    return False


def _self_test():
    def ev(kind, name=None, args=None):
        payload = {} if name is None else {"name": name}
        if args is not None:
            payload["args"] = args
        return {"type": kind, "payload": payload}

    ARGS = ARGS_FIRST
    good = [ev("message.start"), ev("tool.generating", BRIDGE), ev("tool.start", TOOL, ARGS),
            ev("tool.complete", TOOL, ARGS), ev("message.complete")]
    cases = {
        "good": (good, True),
        "wrapped": ([good[0], good[1], ev("tool.start", BRIDGE, {"calls": []}), ev("tool.complete", BRIDGE)], False),
        "no_generating": ([good[0], good[2], good[3]], False),
        "direct_name": ([good[0], ev("tool.generating", TOOL), good[2], good[3]], False),
        "other_between": ([good[0], good[1], ev("tool.start", "terminal", {}), ev("tool.complete", "terminal"),
                           good[2], good[3]], False),
        "progress_between": ([good[0], good[1], ev("tool.progress", "terminal"), good[2], good[3]], False),
        "wrong_args": ([good[0], good[1], ev("tool.start", TOOL, {"calls": [{"name": TOOL, "arguments": ARGS}]}),
                        good[3]], False),
        "no_complete": ([good[0], good[1], good[2]], False),
    }
    failed = [name for name, (events, expected) in cases.items() if judge(events, ARGS)[0] is not expected]
    rows = order([ev("message.delta"), ev("message.delta"), good[1]])
    if rows != [("message.delta", "-", 2), ("tool.generating", BRIDGE, 1)]:
        failed.append("order")

    # 두 차례: 첫 호출 → 첫 완료 → 구간 → 대행 두 번째 호출.
    first = [ev("message.start"), ev("session.info"), ev("agent.step"), ev("thinking.delta"),
             ev("tool.generating", BRIDGE), ev("thinking.delta"), ev("tool.start", TOOL, ARGS_FIRST),
             ev("tool.complete", TOOL)]
    direct = [ev("message.start"), ev("agent.step"), ev("tool.generating", TOOL),
              ev("tool.start", TOOL, ARGS_FIRST), ev("tool.complete", TOOL)]
    gap = [ev("agent.step"), ev("session.usage"), ev("thinking.delta"), ev("reasoning.available"),
           ev("message.delta"), ev("session.info"), ev("tool.generating", BRIDGE), ev("thinking.delta")]
    second = [ev("tool.start", TOOL, ARGS_SECOND), ev("tool.complete", TOOL), ev("agent.step"),
              ev("message.delta"), ev("message.complete")]
    two = first + gap + second
    cases_two = {
        "two_good": (two, True, True),
        "two_good_direct_first": (direct + gap + second, False, True),
        "two_direct_judged_as_bridged": (direct + gap + second, True, False),
        "two_minimal_gap": (first + [ev("tool.generating", BRIDGE)] + second, True, True),
        "two_outside_progress": (first + gap[:2] + [ev("tool.progress", TOOL)] + gap[2:] + second, True, False),
        "two_outside_message_start": (first + [ev("message.start")] + gap + second, True, False),
        "two_outside_message_complete": (first + [ev("message.complete")] + gap + second, True, False),
        "two_outside_other_tool": (first + gap[:1] + [ev("tool.start", "terminal", {}),
                                                      ev("tool.complete", "terminal")] + gap[1:] + second, True, False),
        "two_generating_direct_name": (first + gap[:-2] + [ev("tool.generating", TOOL)] + second, True, False),
        "two_generating_other_name": (first + gap + [ev("tool.generating", "terminal")] + second, True, False),
        "two_unknown_event": (first + [ev("status.update")] + gap + second, True, False),
        "two_second_start_bridge": (first + gap + [ev("tool.start", BRIDGE, {"calls": []}), ev("tool.complete", BRIDGE),
                                                   ev("message.complete")], True, False),
        "two_second_wrong_args": (first + gap + [ev("tool.start", TOOL, ARGS_FIRST)] + second[1:], True, False),
        "two_second_wrapped_args": (first + gap + [ev("tool.start", TOOL, {"calls": [{"name": TOOL,
                                                                                    "arguments": ARGS_SECOND}]})]
                                    + second[1:], True, False),
        "two_no_second_generating": (first + [e for e in gap if e.get("type") != "tool.generating"] + second,
                                     True, False),
        "two_only_one_call": (first + gap[:1] + [ev("message.complete")], True, False),
        "two_three_calls": (two[:-1] + [ev("tool.start", TOOL, ARGS_SECOND), ev("tool.complete", TOOL)], True, False),
        "two_no_first_complete": (first[:-1] + gap + second, True, False),
        "two_second_no_complete": (first + gap + second[:1], True, False),
        "two_first_not_stripped": ([ev("tool.generating", BRIDGE), ev("tool.start", BRIDGE, {"calls": []}),
                                    ev("tool.complete", BRIDGE)] + gap + second, True, False),
    }
    failed += [name for name, (events, bridged, expected) in cases_two.items()
               if judge_two(events, bridged)[0] is not expected]
    if bounds(two) != (len(first) - 1, len(first) + len(gap)):
        failed.append("bounds")
    table = fields([{"type": "agent.step", "seq": 1, "session_id": "s"}, {"type": "agent.step", "seq": 2},
                    {"type": "thinking.delta", "seq": None}])
    if (table["agent.step"] != (2, {"seq": "all", "session_id": "1/2", "replay_epoch": "none",
                                    "execution_generation": "none", "admission_id": "none"})
            or table["thinking.delta"][1]["seq"] != "none"):
        failed.append("fields")
    print("self-test " + ("ok" if not failed else "failed: " + ",".join(failed)))
    return not failed


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(0 if _self_test() else 1)
    try:
        require(len(sys.argv) == 3, "인수")
        binary = Path(sys.argv[2])
        sys.exit(0 if run(Path(sys.argv[1]).resolve(), binary.parent.resolve() / binary.name) else 1)
    except Exception as exc:
        # 외부 예외에는 요청·응답·주소가 포함될 수 있다. 실패 위치만 보고한다.
        import traceback

        here = {Path(__file__), Path(__file__).with_name("compat_vault.py")}
        lines = [f"{Path(f.filename).stem}:{f.lineno}" for f in traceback.extract_tb(exc.__traceback__)
                 if Path(f.filename) in here]
        stage = exc.args[0] if isinstance(exc, ValueError) and exc.args and isinstance(exc.args[0], str) else ""
        print(f"FAIL Bridge {type(exc).__name__} {stage} 검사 위치 " + "/".join(lines))
        sys.exit(1)
