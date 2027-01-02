"""T19 offline fixture conversion and trace arithmetic. No collection or verdict."""
from decimal import Decimal
from fractions import Fraction
import hashlib
import json
import math
from pathlib import Path
import re
from statistics import median
import sys

BASE = "4673eb09d930e6f2424122b00e779f6b01d4c33f"
FIXTURE = "67db3a24b01ee84c6394b1d250e43feb7c77d77bf9b2f984157d22d2683f839a"
SCENES = ("idle", "scroll", "typing", "stream", "switch", "background", "monitors")
SERIES = ("cpu_pct", "main_pct", "window_pct", "rss_bytes", "ax_ms", "frame_ms")
ENV = "machine memory os window refresh power thermal build server collector polling clock".split()


class Incomplete(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise Incomplete(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def pages(items):
    for start in range(0, len(items), 30):
        stop = start + 30
        yield {"items": items[start:stop], "page": {
            "limit": 30, "before": str(start-30) if start else None,
            "after": str(stop) if stop < len(items) else None}}


def convert(raw):
    """Produce synthetic response fragments, with an explicit hub-to-job join."""
    require(digest(raw) == FIXTURE, "fixture")
    data = json.loads(raw)
    stamp = "2026-01-01T00:00:00Z"
    topics = [dict(id=key, project_id="P", flight_no=i, flight_code=f"HJ{i:03}",
                   agents=["demo"], pending_count=0, created_at=stamp, updated_at=stamp,
                   title=f"연습 {i}", status="DEPARTED", archived=False)
              for i, key in enumerate(data["topics"], 1)]

    def message(key, topic, seq, role, text, streaming=False):
        agent = role == "agent"
        return dict(id=key, topic_id=topic, seq=seq, author_kind=role, text=text,
                    author_profile="demo" if agent else None,
                    delivery_id=f"D{seq-1}" if agent else None,
                    recipients=None if agent else ["demo"], cleared=False, error=None,
                    state="streaming" if streaming else "completed",
                    created_at=stamp, completed_at=None if streaming else stamp,
                    activities=[], activities_truncated=False)

    messages = [message(m["id"],m["topic"],i,m["role"],m["text"])
                for i,m in enumerate(data["messages"],1)]
    initial = message("M400","T000",401,"agent","",streaming=True)
    hub, links = [], []
    for i, item in enumerate(data["monitors"]):
        identity = dict(server_id="demo", agent_id=f"agent_{i}")
        links.append(dict(identity, topic_id=item["topic"], job_id=item["job_id"]))
        hub.append(dict(identity, state=item["state"], name=f"연습 {i}", permissions=0,
                        questions=0, updated_at=stamp))
    stream = [dict(at_ms=s["at_ms"], event="message.delta",
                   data=dict(topic_id=s["topic"], message_id=initial["id"], delivery_id=initial["delivery_id"],
                             author_profile="demo", index=i, text=s["delta"]))
              for i, s in enumerate(data["stream"])]
    return dict(fixture=FIXTURE, topics=list(pages(topics)), messages=list(pages(messages)),
                hub=dict(state="connected", items=hub), links=links, stream_start=initial, stream=stream)


def number(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def count(value):
    return type(value) is int and value >= 0


def stats(xs, reason="samples"):
    require(type(xs) is list and xs and all(map(number, xs)), reason)
    ordered = sorted(xs)
    mid = median(ordered)
    require(number(mid), reason)
    n = len(xs)
    return dict(n=n, median=mid, p95=ordered[(95*n-1)//100], maximum=ordered[-1])


def band(xs, resolution):
    require(len(xs) >= 3 and number(resolution), "band")
    m = stats(xs, "band")["median"]
    d = max(resolution, max(abs(x-m) for x in xs))
    require(number(m+d), "band")
    return dict(m=m, d=d, lower=m-d, upper=m+d)


def load_check(load):
    off, on = load["off"], load["on"]
    require(type(off) is list and type(on) is list and len(off) == len(on) >= 3, "load")

    def exact_samples(values):
        # Preserve the existing finite numeric summary requirement. Decimal
        # tokens from the CLI also need to remain representable in that summary.
        numeric = [float(value) if type(value) is Decimal else value for value in values]
        stats(numeric, "load")
        require(all(amount != 0 or value == 0 for amount, value in zip(numeric, values)), "load")
        return [Fraction(str(value)) for value in values]

    off, on = exact_samples(off), exact_samples(on)
    a, b = median(off), median(on)
    spread = max(abs(x-a) for x in off)
    # The entries share a trial index. A change in one pair can disappear
    # from both medians, but it still perturbs that trial's measurements.
    require(all(abs(enabled-disabled) <= spread
                for disabled, enabled in zip(off, on)), "overload")
    return dict(off=float(a), on=float(b), spread=float(spread))


def unique(pairs):
    require(len(dict(pairs)) == len(pairs), "duplicate_key")
    return dict(pairs)


def read_packet(stream):
    """Keep load tokens exact and preserve the existing plan hash representation."""
    def restore(value):
        if type(value) is Decimal:
            return float(value)
        if type(value) is dict:
            return {key: restore(item) for key, item in value.items()}
        if type(value) is list:
            return [restore(item) for item in value]
        return value

    packet = json.load(stream, parse_float=Decimal, object_pairs_hook=unique)
    if type(packet) is dict:
        return {key: value if key == "load" else restore(value) for key, value in packet.items()}
    return packet


def read_raw(record):
    raw = record.get("raw")
    require(isinstance(raw, str) and digest(raw.encode()) == record.get("sha256"), "raw")
    row = json.loads(raw, object_pairs_hook=unique)
    require(isinstance(row, dict), "raw")
    return row


def validate_plan(plan):
    require(plan["fixture"] == FIXTURE, "fixture")
    require(count(plan["rounds"]) and plan["rounds"] >= 3, "rounds")
    if "place" in plan:
        require(plan["place"] in ("synthetic", "remote", "local"), "identity")
    for k in ENV:
        value = plan["environment"].get(k)
        require(isinstance(value, str) and value.strip(), "environment")
    kinds = plan["ticks"]
    require(type(kinds) is list and len(set(kinds)) == len(kinds)
            and {"timer","displayLink","paint"} <= set(kinds), "ticks")
    for key in ("events", "period_ms"):
        entries = plan[key]
        require(entries and all(k and count(v) for k,v in entries.items()), key)
    if "sampling" in plan:
        require(set(plan.get("rechecks", {})) == set(plan["events"]), "requests")
        for route, topic, job, window in plan["rechecks"].values():
            require(route in plan["period_ms"] and type(topic) is str and type(job) is str
                    and count(window) and window < 30000, "requests")
    commits = [BASE]
    if "final" in plan:
        require(re.fullmatch("[0-9a-f]{40}",plan["final"]) and plan["final"] != BASE, "identity")
        commits.append(plan["final"])
    return commits


def times(values, row, reason):
    require(all(count(t) and row["start"] <= t <= row["end"] for t in values)
            and values[0] < row["end"] and list(values) == sorted(values), reason)
    return values


def intervals(row, field, expected):
    records = row.get(field)
    require(isinstance(records,dict) and set(records) == set(expected), field)
    delays = []
    for pair in records.values():
        require(type(pair) is list and len(pair) == 2, field)
        start, visible = times(pair, row, field)
        delays.append(visible-start)
    return stats(delays)


def ticks(row, kinds):
    require(set(row["ticks"]) == set(row["counts"]) == set(kinds), "ticks")
    out = {}
    for kind in kinds:
        records = row["ticks"][kind]
        n = row["counts"][kind]
        require(type(records) is list and count(n) and n == len(records), "ticks")
        delays, spans = [], []
        for item in records:
            due, begin, end = times([item.get(k) for k in ("due","begin","end")], row, "ticks")
            require(begin < row["end"], "ticks")
            delays.append(begin-due)
            spans.append(end-begin)
        out[kind] = dict(n=n)
        if n:
            out[kind].update(delay_ms=stats(delays), duration_ms=stats(spans))
    return out


def requests(row, plan, history, reasons):
    """Carry latest start and longest outstanding end across scenes, including rest."""
    delays = {name: [] for name in plan["events"]}
    detailed = plan.get("place") == "local"
    duplicates = cancellations = cursor_requests = 0
    require(type(row["requests"]) is list, "requests")
    if detailed or "request_ids" in row or "scenario" in plan:
        ids = row.get("request_ids")
        require(type(ids) is list and all(type(x) is str and x.strip() for x in ids)
                and len(set(ids)) == len(ids) == len(row["requests"]), "request_copy")
        if "scenario" in plan:
            require(set(ids).isdisjoint(name for name, _ in row["scenario"]["calls"]), "request_copy")
    seen = set()
    last_start = row["start"]
    for record in row["requests"]:
        require(type(record) is list and len(record) == (7 if detailed else 6), "requests")
        route, topic, job, start, end, event = record[:6]
        require(all(isinstance(s,str) for s in (route,topic,job,event))
                and route in plan["period_ms"] and count(start) and count(end)
                and row["start"] <= start < row["end"] and start <= end, "requests")
        target = (route, topic, job)
        query = {}
        cancelled = False
        cursor = []
        if detailed:
            details = record[6]
            require(type(details) is dict and details.keys() == {"query", "outcome"}
                    and details["outcome"] in ("completed", "cancelled"), "requests")
            query = details["query"]
            require(type(query) is dict and all(type(name) is str and name.strip() and type(value) is str
                                               for name, value in query.items()), "requests")
            cursor = [query[name] for name in ("before", "after") if name in query]
            require(len(cursor) <= 1 and all(cursor) and start >= last_start, "requests")
            cancelled = details["outcome"] == "cancelled"
            cancellations += cancelled
            cursor_requests += bool(cursor)
            last_start = start
        key = (*target, tuple(sorted(query.items())))
        # A different label or ID alone cannot distinguish two identical
        # observations at this clock resolution. Keep distinct overlaps.
        interval = (key, start, end)
        require(interval not in seen, "request_copy")
        seen.add(interval)
        previous, owner, longest, long_owner = history.get(key, (None, None, -1, None))
        if previous is not None:
            require(previous <= start, "requests")
        fast = previous is not None and start-previous < plan["period_ms"][route]
        overlap = start < longest
        if fast or overlap:
            duplicates += 1
        if (fast and owner != row["index"]) or (overlap and long_owner != row["index"]):
            reasons.add("boundary_duplicate")
        if end >= longest:
            longest, long_owner = end, row["index"]
        # A cancelled attempt counts while it is still outstanding. Once the
        # cancellation is observed, that attempt cannot throttle a fresh retry.
        if not cancelled:
            previous, owner = start, row["index"]
        history[key] = (previous, owner, longest, long_owner)
        if event:
            require(event in delays and start >= row["events"][event][0], "events")
            if "rechecks" in plan:
                path, expected_topic, task, window = plan["rechecks"][event]
                require(target == (path, expected_topic, task) and not cursor and count(window)
                        and start-row["events"][event][0] <= window, "requests")
            if not cancelled:
                delays[event].append(start-row["events"][event][0])
    events = {}
    for name, values in delays.items():
        missing = max(0,plan["events"][name]-len(values))
        if missing:
            reasons.add("event_missing")
        events[name] = dict(count=len(values), delays_ms=values, missing=missing)
    result = dict(duplicates=duplicates, events=events)
    if detailed:
        result.update(cancellations=cancellations, cursor_requests=cursor_requests)
    return result


def check_sample(row, plan):
    """Accept the indexed test marker or an inline stack of positive program counters."""
    sample = row.get("sample")
    require(isinstance(sample, str) and digest(sample.encode()) == row.get("sample_sha256"), "sample")
    if row.get("place", "synthetic") == "synthetic" and sample == f"synthetic stack {row['index']}":
        return
    try:
        stack = json.loads(sample, object_pairs_hook=unique)
    except (ValueError, RecursionError) as exc:
        raise Incomplete("sample") from exc
    require(isinstance(stack, dict) and count(stack.get("index"))
            and stack["index"] == row["index"] and stack.get("commit") == row["commit"]
            and stack.get("plan_sha256") == row["plan_sha256"]
            and stack.get("collector") == plan["environment"]["collector"]
            and count(stack.get("at")) and row["start"] <= stack["at"] < row["end"], "sample")
    frames = stack.get("frames")
    require(isinstance(frames, list) and frames
            and all(count(pc) and 0 < pc < 2**64 for pc in frames), "sample")


def check_sampling(row, plan):
    """The predeclared offsets are independent of the collector's own counts."""
    require(set(plan.get("sampling", {})) == set(row.get("positions", {})) == set(SERIES)
            and set(plan.get("tick_offsets", {})) == set(plan["ticks"]), "sampling")
    def expected_times(offsets):
        require(type(offsets) is list and all(count(t) and t < 30000 for t in offsets)
                and sorted(set(offsets)) == offsets, "sampling")
        return [row["start"]+offset for offset in offsets]

    for key, offsets in plan["sampling"].items():
        expected = expected_times(offsets)
        positions = row["positions"][key]
        require(type(positions) is list and len(positions) == len(row[key]) == len(expected)
                and all(type(p) is list and all(map(count,p)) and p == [i,expected[i]]
                        for i,p in enumerate(positions)), "sampling")
    for key, offsets in plan["tick_offsets"].items():
        require([item["due"] for item in row["ticks"][key]] == expected_times(offsets), "sampling")


def check_display_paints(row, steps):
    """Each observation needs a paint after its stimulus and by its visible time."""
    paints = iter(sorted(row["ticks"]["paint"], key=lambda paint: paint["end"]))
    paint = next(paints, None)
    latest_begin = -1
    for step in sorted(steps, key=lambda step: step["visible"]):
        while paint is not None and paint["end"] <= step["visible"]:
            latest_begin = max(latest_begin, paint["begin"])
            paint = next(paints, None)
        require(latest_begin >= step["at"], "paint")
    if row["scene"] in ("idle", "background"):
        changed, visible = row["events"]["mark"]
        require(all(changed <= at <= visible for _, at in row["positions"]["frame_ms"]),
                "frame_marker")


def summarize(row, plan, history, reasons):
    coverage = row.get("coverage")
    require(isinstance(coverage, list) and all(map(count, coverage))
            and coverage == [row["start"],row["end"]]
            and row.get("trace_complete") is True
            and row.get("requests_complete") is True
            and count(row.get("drops")) and row["drops"] == 0, "coverage")
    check_sample(row, plan)
    result = {k:stats(row.get(k)) for k in SERIES}
    require(set(row.get("sample_counts",{})) == set(SERIES), "samples")
    for key,n in row["sample_counts"].items():
        require(count(n) and n == result[key]["n"], "samples")
    result["ax_over100"] = sum(t > 100 for t in row["ax_ms"])
    a,b = row["wake"]
    require(count(a) and count(b) and a <= b, "wake")
    result["wake_hz"] = (b-a)/30
    result["ticks"] = ticks(row,plan["ticks"])
    if "scenario" in plan or "sampling" in plan or "tick_offsets" in plan or "positions" in row:
        check_sampling(row,plan)
    require(result["ticks"]["paint"]["n"] > 0, "paint")
    if "scenario" in plan:
        # observed() already bound every ID, timestamp and marker to its
        # scheduled step. The legacy mark/compose fields are aliases.
        steps = row["scenario"]["steps"]
        check_display_paints(row, steps)
        delays = {s["id"]:s["visible"]-s["at"] for s in steps}
        result["step_ms"] = delays
        result["refresh_ms"] = stats([delays[s["id"]] for s in steps if s["request"] == "events"])
        if row["scene"] == "typing":
            result["key_ms"] = stats([delays[s["id"]] for s in steps
                                      if s["event"] in ("ime.marked","ime.commit")])
    else:
        result["refresh_ms"] = intervals(row,"events",plan["events"])
        if row["scene"] == "typing":
            result["key_ms"] = intervals(row,"keys",("compose","commit"))
    result.update(requests(row,plan,history,reasons))
    return result


def metrics(row):
    """Expose scalar series without folding counts into durations."""
    out = {k:row[k] for k in ("duplicates","wake_hz","ax_over100")}
    out.update({k: row[k] for k in ("cancellations", "cursor_requests") if k in row})
    for step, delay in row.get("step_ms", {}).items():
        out[f"step_ms.{step}"] = delay

    def include(name, summary):
        out[name] = summary["median"]
        for key in ("p95","maximum"):
            out[f"{name}.{key}"] = summary[key]

    for key in (*SERIES, "refresh_ms","key_ms"):
        if key in row:
            include(key,row[key])
    for kind,tick in row["ticks"].items():
        out[f"ticks.{kind}.n"] = tick["n"]
        if tick["n"]:
            for field in ("delay_ms","duration_ms"):
                include(f"ticks.{kind}.{field}",tick[field])
    for name,event in row["events"].items():
        out[f"events.{name}.count"] = event["count"]
        if event["count"]:
            include(f"events.{name}.delays_ms",stats(event["delays_ms"]))
    return out


def baseline_bands(rows, resolution):
    """Calculate only explicitly requested offline bands, never freeze them."""
    bands = {}
    for scene in SCENES:
        samples = [metrics(row) for row in rows if row["scene"] == scene]
        bands[scene] = {}
        for key, step in resolution.items():
            if key.startswith("key_ms") and scene != "typing":
                continue
            if key.startswith("step_ms."):
                step_scene, separator, _ = key.removeprefix("step_ms.").partition("/")
                require(separator and step_scene in SCENES, "band")
                if scene != step_scene:
                    continue
            require(all(key in sample for sample in samples), "band")
            bands[scene][key] = band([sample[key] for sample in samples],step)
    return bands


def compare(rows, reference):
    require(set(reference) <= set(SCENES), "reference")
    out = {}
    for scene in SCENES:
        pairs = [metrics(r) for r in rows if r["scene"] == scene]
        require(all(p.keys() == pairs[0].keys() for p in pairs), "tick_coverage")
        limits = reference.get(scene,{})
        require(set(limits) <= pairs[0].keys(), "reference")
        out[scene] = {}
        for key in pairs[0]:
            values = [r[key] for r in pairs]
            if key in limits:
                low, high = limits[key]
                require(number(low) and number(high) and low <= high, "reference")
                require(all(low <= x <= high for x in values[::2]), "baseline_drift")
            diffs = [f-b for b,f in zip(values[::2],values[1::2])]
            out[scene][key] = dict(differences=diffs,worst=max(diffs))
    return out


def analyze(data):
    """Return offline arithmetic only. Reject gaps before exposing pair comparisons."""
    reasons, rows = set(), []
    try:
        plan = data["plan"]
        if data.get("coverage") == "scenario" or plan.get("coverage") == "scenario":
            require("scenario" in plan, "scenario")
        commits = validate_plan(plan)
        if "scenario" in plan:
            import scenario_inputs
            try:
                scenario_inputs.check(plan["scenario"], Path(__file__).with_name("fixture.json").read_bytes())
            except (KeyError, TypeError, ValueError, AttributeError) as exc:
                raise Incomplete("scenario") from exc
            require(set(plan["events"]) == {"mark"} and plan["rechecks"]["mark"][:3] ==
                    ["topics","T000",""] and plan["events"]["mark"] > 0, "scenario")
        identity = digest(json.dumps(plan,sort_keys=True,allow_nan=False).encode())
        load = load_check(data["load"])
        runs = data["runs"]
        require(len(runs) == plan["rounds"]*len(SCENES)*len(commits), "rounds")
        # Alternating B/F rows carry independent request histories.
        histories = {commit: {} for commit in commits}
        place = plan.get("place")
        last_end = None
        for i, record in enumerate(runs):
            row = read_raw(record)
            scene = SCENES[i//len(commits)%len(SCENES)]
            commit = commits[i%len(commits)]
            row_place = row.get("place", "synthetic")
            if place is None:
                require(row_place in ("synthetic", "remote"), "identity")
                place = row_place
            require(count(row["index"]) and row["index"] == i and row["scene"] == scene
                    and row_place == place
                    and row["commit"] == commit and row["plan_sha256"] == identity, "identity")
            require(count(row["start"]) and count(row["end"])
                    and row["end"]-row["start"] == 30000, "duration")
            require(last_end is None or row["start"]-last_end >= 10000, "rest")
            last_end = row["end"]
            require(("scenario" in row) == ("scenario" in plan), "scenario")
            if "scenario" in plan:
                try:
                    observed = scenario_inputs.observed(plan["scenario"][SCENES.index(scene)], row,
                                                        i//(len(commits)*len(SCENES)))
                except (KeyError, TypeError, ValueError, AttributeError) as exc:
                    raise Incomplete("scenario") from exc
            result = summarize(row,plan,histories[commit],reasons)
            if "scenario" in plan:
                result["observed_steps"] = observed
            rows.append(dict(result,index=i,scene=scene,commit=commit,sha256=record["sha256"]))
        if not reasons:
            result = dict(status="offline_only",runs=rows,load=load,plan_sha256=identity)
            result["coverage"] = "scenario" if "scenario" in plan else "arithmetic_only"
            if len(commits) == 2:
                result["comparison"] = compare(rows,data.get("reference",{}))
            elif plan.get("resolution"):
                result["bands"] = baseline_bands(rows, plan["resolution"])
            json.dumps(result,allow_nan=False)
            return result
    except Incomplete as exc:
        reasons.add(str(exc))
    except (KeyError,TypeError,ValueError,AttributeError,OverflowError,RecursionError):
        reasons.add("invalid_data")
    return dict(status="hold",reasons=sorted(reasons),runs=rows)


def main():
    try:
        if sys.argv[1:] == ["convert"]:
            result = convert(Path(__file__).with_name("fixture.json").read_bytes())
        elif sys.argv[1:] == ["check"]:
            result = analyze(read_packet(sys.stdin))
        else:
            sys.exit("perfkit.py convert | check < input.json")
        print(json.dumps(result,ensure_ascii=False,allow_nan=False))
        return int(result.get("status") == "hold")
    except (OSError,ValueError,OverflowError,RecursionError):
        print('{"status":"hold","reasons":["invalid_input"]}')
        return 1


if __name__ == "__main__":
    if sys.flags.isolated:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.exit(main())
