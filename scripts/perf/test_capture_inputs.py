"""T19F. Synthetic declarations and counterexamples only. No capture or filesystem I/O."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

import perfkit
import scenario_inputs
from test_trace_coverage import B, F, INPUT, declare_place, edit, seal, vector


def fingerprint(label):
    return hashlib.sha256(label.encode()).hexdigest()


def packet(paired=True, *, place=None):
    data = vector(paired)
    plan = data["plan"]
    environment = plan["environment"]
    for key in ("machine", "build", "collector", "server"):
        environment[key] = fingerprint(key)
    plan["profile"] = dict(configuration="release", optimization="-O", bundle="example.com.test",
                           toolchain=fingerprint("swift"), resources=fingerprint("assets"),
                           dependencies=fingerprint("deps"))
    plan["outputs"] = {
        commit: dict(binary=fingerprint("binary"+commit), path=fingerprint("path"+commit))
        for commit in ([B, F] if paired else [B])
    }
    for i, record in enumerate(data["runs"]):
        row = json.loads(record["raw"])
        row["plan_sha256"] = seal(plan)["sha256"]
        commit = row["commit"]
        target = dict(plan["outputs"][commit], pid=101+i, window=500+i)
        spans = [[row["start"], row["start"]+10000], [row["start"]+10000, row["end"]]]
        row["capture"] = dict(
            scope="whole_app", entry="application", hardware="mac" if place == "local" else "macbook",
            observer="external", prepare=place or "remote", execution=place or "remote", synthetic=True,
            environment=environment, profile=plan["profile"], fixture=INPUT, source=commit,
            clean=True, target=target,
            observed={kind: dict(target=target, spans=spans)
                      for kind in ("process", "trace", "ax", "frames", "audit")},
            isolation=dict(
                markers={"inside":"read", "outside":"denied"},
                separated=["home", "hermes_home", "settings", "keychain", "device", "sync",
                           "input", "updater", "services", "credentials", "network", "session"],
                before=fingerprint("before"+str(i)), after=fingerprint("after"+str(i)),
                unexpected_files=[], unexpected_processes=[], unexpected_connections=[],
                permission_prompts=[], unexpected_access=[]),
            activation="background" if row["scene"] == "background" else "front",
            occluded=False, marker_visible=True,
        )
        data["runs"][i] = seal(row)
    if place is not None:
        declare_place(data, place)
    return data


def change(data, fn, index=1):
    row = json.loads(data["runs"][index]["raw"])
    fn(row["capture"])
    data["runs"][index] = seal(row)


def observed_packet(paired=True, *, place=None):
    data = packet(paired)
    plan = data["plan"]
    table = scenario_inputs.build(Path(__file__).with_name("fixture.json").read_bytes())
    plan["scenario"] = table
    plan["period_ms"] = {"topics":10}
    plan["rechecks"] = {"mark":["topics","T000","",100]}
    # Fixed trace clock, including the title update between stream offsets.
    paint_offsets = sorted([*range(0, 30000, 100), 15050])
    plan["tick_offsets"]["paint"] = paint_offsets
    plan["sampling"]["frame_ms"] = [15054]
    identity = seal(plan)["sha256"]
    for i, record in enumerate(data["runs"]):
        r = json.loads(record["raw"])
        r["plan_sha256"] = identity
        start = r["start"]
        r["ticks"]["paint"] = [
            dict(due=start+offset, begin=start+offset+1, end=start+offset+4)
            for offset in paint_offsets
        ]
        r["counts"]["paint"] = len(paint_offsets)
        r["positions"]["frame_ms"] = [[0, start+15054]]
        s = next(x for x in table if x["scene"] == r["scene"])
        r["requests"] = [["topics","T000","",start+15080,start+15090,"mark"]]
        r["request_ids"] = ["refresh"]
        r["events"] = {"mark":[start+15050,start+15054]}
        if r["scene"] == "typing":
            r["keys"] = {"compose":[start+1000,start+1004],"commit":[start+4000,start+4004]}
        steps = []
        for step in s["steps"]:
            at = start+step["at_ms"]
            steps.append(dict(id=step["id"], event=step["event"], request=step["request"],
                              topic=step["topic"], job=step.get("job"), marker=step["marker"],
                              payload=seal(step["data"])["sha256"], at=at, visible=at+4))
        r["scenario"] = dict(index=i, round=i//(14 if paired else 7), commit=r["commit"],
                             scene=s["scene"], calls=list(s["requests"].items()),
                             setup=[seal(p)["sha256"] for p in s.get("setup",[])], steps=steps)
        data["runs"][i] = seal(r)
    if place == "local":
        for i in range(len(data["runs"])):
            change(data, lambda c: c.update(hardware="mac", prepare="local", execution="local"), i)
        declare_place(data, "local")
    return data


class CaptureInputs(unittest.TestCase):
    def test_scroll_page_markers_follow_page_order(self):
        data = observed_packet(False)
        index = 1
        row = json.loads(data["runs"][index]["raw"])
        pages = [step for step in row["scenario"]["steps"] if step["event"] == "messages.page"]
        pages[0]["visible"] = pages[1]["visible"]
        data["runs"][index] = seal(row)
        self.assertEqual(self.check(data)["status"], "offline_only")

        pages[0]["visible"] += 1
        data["runs"][index] = seal(row)
        self.held(data, "scenario")

    def test_T19K1_center_selection_order(self):
        for paired, index in ((False, 4), (True, 8), (True, 9)):
            data = observed_packet(paired)
            row = json.loads(data["runs"][index]["raw"])
            start = row["start"]
            selections = [s for s in row["scenario"]["steps"] if s["event"] == "topic.select"]
            self.assertEqual([(s["marker"]["view"], s["topic"], s["at"]-start) for s in selections],
                             [("CenterView", "T001", 6000), ("CenterView", "T000", 12000)])
            # Separate selection receipts can share a paint. The title at 15054
            # can also paint before a delayed selection without reversing it.
            for first, second in ((6004, 12004), (12004, 12004), (6004, 16000), (29000, 12004)):
                with self.subTest(paired=paired, index=index, first=first, second=second):
                    selections[0]["visible"] = start + first
                    selections[1]["visible"] = start + second
                    data["runs"][index] = seal(row)
                    result = self.check(data)
                    if first > second:
                        self.assertEqual(result["status"], "hold")
                        self.assertIn("scenario", result["reasons"])
                        self.assertNotIn("bands", result)
                        self.assertNotIn("comparison", result)
                    else:
                        self.assertEqual(result["status"], "offline_only")
                        self.assertIn("comparison" if paired else "bands", result)

    def test_T19K_causal_display_order(self):
        for paired in (False, True):
            for scene, event, n, offset in (
                ("stream", "message.created", 0, 29999),
                ("typing", "ime.marked", 0, 26999),
                ("typing", "ime.marked", 1, 3500),
                ("typing", "ime.marked", 2, 4005),
            ):
                with self.subTest(paired=paired, event=event, n=n):
                    d = observed_packet(paired)
                    i = (3 if scene == "stream" else 2)*(1+int(paired)) + int(paired)
                    r = json.loads(d["runs"][i]["raw"])
                    group = [s for s in r["scenario"]["steps"] if s["event"] == event]
                    group[n]["visible"] = r["start"] + offset
                    if event == "ime.marked" and n == 0:
                        r["keys"]["compose"][1] = group[n]["visible"]
                    d["runs"][i] = seal(r)
                    self.held(d,"scenario")
                    self.assertNotIn("bands", self.check(d))

    def test_T19K_every_marker_contributes_to_comparison(self):
        d = observed_packet()
        for i, event, n, delay, metric, count in (
            (7,"message.delta",-1,99,"refresh_ms",302),
            (5,"ime.marked",1,500,"key_ms",4),
        ):
            with self.subTest(event=event):
                r = json.loads(d["runs"][i]["raw"])
                step = [s for s in r["scenario"]["steps"] if s["event"] == event][n]
                step["visible"] = step["at"] + delay
                d["runs"][i] = seal(r)
                result = self.check(d)
                self.assertEqual(result["status"],"offline_only")
                comparison = result["comparison"][r["scene"]]
                expected = dict(differences=[delay-4,0,0], worst=delay-4)
                self.assertEqual(comparison[metric+".maximum"], expected)
                self.assertEqual(result["runs"][i][metric]["n"], count)
                self.assertEqual(comparison["step_ms."+step["id"]], expected)

    def test_T19K_tick_and_series_are_independent(self):
        d = packet()
        plan = d["plan"]
        plan["ticks"].append("main_pct")
        plan["tick_offsets"]["main_pct"] = [0]
        identity = seal(plan)["sha256"]
        for i, record in enumerate(d["runs"]):
            row = json.loads(record["raw"])
            row["plan_sha256"] = identity
            row["ticks"]["main_pct"] = []
            row["counts"]["main_pct"] = 0
            d["runs"][i] = seal(row)
        with self.subTest(missing=True):
            self.held(d,"sampling")
        for i, record in enumerate(d["runs"]):
            row = json.loads(record["raw"])
            t = row["start"]
            row["ticks"]["main_pct"] = [dict(due=t,begin=t,end=t+1)]
            row["counts"]["main_pct"] = 1
            d["runs"][i] = seal(row)
        self.assertEqual(self.check(d)["status"], "offline_only")

    def test_T19J_scenario_bindings(self):
        for paired in (False, True):
            d = observed_packet(paired)
            result = self.check(d)
            self.assertEqual(result["status"], "offline_only", result.get("reasons"))
            self.assertEqual(result["coverage"], "scenario")
            stream = result["runs"][6 if paired else 3]
            self.assertEqual(stream["observed_steps"], len(d["plan"]["scenario"][3]["steps"]))
            self.assertEqual(stream["refresh_ms"]["median"], 4)
            self.assertEqual(stream["events"]["mark"]["delays_ms"], [30])
        self.assertEqual(self.check(packet())["coverage"], "arithmetic_only")

    def test_T19J_resealed_counterexamples(self):
        d = observed_packet()
        original = d["runs"][6]
        for mutate,reason in (
            (lambda r:r.pop("scenario"),"scenario"),
            (lambda r:r["scenario"].update(round=1),"scenario"),
            (lambda r:r["scenario"].update(commit=F),"scenario"),
            (lambda r:r["scenario"]["steps"].pop(8),"scenario"),
            (lambda r:r["scenario"]["steps"].reverse(),"scenario"),
            (lambda r:r["scenario"]["steps"].__setitem__(3,r["scenario"]["steps"][2]),"scenario"),
            (lambda r:r["scenario"]["steps"][4].update(topic="T999"),"scenario"),
            (lambda r:r["scenario"]["steps"][4].update(request="latest"),"scenario"),
            (lambda r:r["scenario"]["steps"][4]["marker"].update(source="stream/0"),"scenario"),
            (lambda r:r["scenario"]["steps"][4].update(at=120100),"scenario"),
            (lambda r:r["scenario"]["steps"][4].update(visible=r["end"]+1),"scenario"),
            (lambda r:r["scenario"]["calls"].append(["events",{"path":"/events"}]),"scenario"),
            (lambda r:r["scenario"]["setup"].clear(),"scenario"),
            (lambda r:r["events"].update(mark=[240001,240025]),"scenario"),
            (lambda r:r["requests"][0].__setitem__(slice(1,3),["T999","J999"]),"requests"),
            (lambda r:r["requests"][0].__setitem__(slice(3,5),[269998,269999]),"requests"),
            (lambda r:(r["requests"].append(r["requests"][0]),r["request_ids"].append("refresh")),"request_copy"),
            (lambda r:(r.update(cpu_pct=[1]),r["sample_counts"].update(cpu_pct=1)),"sampling"),
            (lambda r:r["positions"]["cpu_pct"][2].__setitem__(0,1),"sampling"),
            (lambda r:r["positions"]["cpu_pct"][2].__setitem__(1,270000),"sampling"),
            (lambda r:(r["ticks"]["timer"].extend(r["ticks"]["timer"]),r["counts"].update(timer=2)),"sampling"),
            (lambda r:(r["ticks"].update(paint=[]),r["counts"].update(paint=0)),"sampling"),
            (lambda r:r["capture"]["isolation"]["separated"].append("home"),"isolation"),
        ):
            with self.subTest(line=mutate.__code__.co_firstlineno):
                row = json.loads(original["raw"])
                mutate(row)
                d["runs"][6] = seal(row)
                self.held(d, reason)
        row = json.loads(original["raw"])
        row["requests"].append(row["requests"][0])
        row["request_ids"].append("second")
        d["runs"][6] = seal(row)
        with self.subTest(id_only=True):
            self.held(d,"request_copy")
        # A distinct interval still counts as a real overlapping request.
        row["requests"][1] = row["requests"][0].copy()
        row["requests"][1][3] += 2
        d["runs"][6] = seal(row)
        result = self.check(d)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["runs"][6]["duplicates"], 1)
        self.assertEqual(result["runs"][6]["events"]["mark"]["count"], 2)

    def test_T19J_modified_schedule(self):
        for mutation in ("omit","duplicate","remove"):
            d = observed_packet(False)
            steps = d["plan"]["scenario"][3]["steps"]
            if mutation == "remove":
                del d["plan"]["scenario"]
            elif mutation == "omit":
                steps.pop(10)
            else:
                steps[10] = steps[9]
            identity = seal(d["plan"])["sha256"]
            for i,record in enumerate(d["runs"]):
                row = json.loads(record["raw"])
                row["plan_sha256"] = identity
                d["runs"][i] = seal(row)
            self.held(d,"scenario")

    def test_T19J_no_implicit_claim(self):
        self.held({**packet(), "coverage":"scenario"}, "scenario")
        d = packet()
        del d["plan"]["sampling"], d["plan"]["tick_offsets"]
        identity = seal(d["plan"])["sha256"]
        for i,record in enumerate(d["runs"]):
            row = json.loads(record["raw"])
            row.pop("positions")
            row["plan_sha256"] = identity
            d["runs"][i] = seal(row)
        self.held(d,"sampling")

    def test_T19J_distinct_calls_and_same_clock_order(self):
        data = observed_packet(False)
        for i, mutate, reason in (
            (3, lambda r:r["request_ids"].__setitem__(0,"events"), "request_copy"),
            (3, lambda r:r["requests"][0].__setitem__(slice(1,3),["T999","J999"]), "requests"),
            (3, lambda r:r["scenario"]["steps"].__setitem__(slice(2,4),r["scenario"]["steps"][3:1:-1]), "scenario"),
            (6, lambda r:r["scenario"]["steps"][3].update(job="J1"), "scenario"),
            (6, lambda r:r["scenario"]["steps"][3].update(request="detail-1"), "scenario"),
        ):
            with self.subTest(line=mutate.__code__.co_firstlineno):
                original = data["runs"][i]
                row = json.loads(original["raw"])
                mutate(row)
                data["runs"][i] = seal(row)
                self.held(data,reason)
                data["runs"][i] = original
        # Two receipts may share one paint, but both source IDs must survive.
        row = json.loads(data["runs"][3]["raw"])
        steps = row["scenario"]["steps"]
        steps[3]["visible"] = steps[4]["visible"]
        data["runs"][3] = seal(row)
        self.assertEqual(self.check(data)["status"], "offline_only")

    def setUp(self):
        import capture_inputs
        self.check = capture_inputs.check

    def held(self, data, reason):
        result = self.check(data)
        self.assertEqual(result["status"], "hold")
        self.assertIn(reason, result["reasons"])
        self.assertNotIn("comparison", result)

    def test_T19F_isolated_cli(self):
        command = [sys.executable, "-IB", str(Path(__file__).with_name("capture_inputs.py"))]
        for paired, count in ((False,21),(True,42)):
            data = packet(paired)
            for missing in (False,True):
                if missing:
                    change(data,lambda c: c.pop("isolation"))
                run = subprocess.run(command, input=json.dumps(data), text=True, capture_output=True)
                self.assertEqual(run.returncode, int(missing), run.stderr)
                result = json.loads(run.stdout)
                if missing:
                    self.assertEqual(result["status"], "hold")
                    self.assertNotIn("comparison", result)
                else:
                    self.assertEqual(result["scope"], "synthetic")
                    self.assertEqual(result["status"], "offline_only")
                    self.assertEqual(len(result["runs"]), count)

    def test_T19F_baseline_and_pairs_remain_offline(self):
        order = ["idle","scroll","typing","stream","switch","background","monitors"]
        for paired in (False, True):
            data = packet(paired)
            original = deepcopy(data)
            result = self.check(data)
            self.assertEqual(result["status"], "offline_only")
            self.assertEqual(result["scope"], "synthetic")
            expected = [(scene, version) for scene in order*3 for version in ([B,F] if paired else [B])]
            self.assertEqual([(r["scene"],r["commit"]) for r in result["runs"]], expected)
            self.assertEqual(data, original)

    def test_D225_local_capture_requires_one_mac_and_one_release_profile(self):
        for paired in (False, True):
            data = packet(paired, place="local")
            result = self.check(data)
            self.assertEqual(result["status"], "offline_only")
            self.assertEqual(result["scope"], "synthetic")
            self.assertIn("comparison" if paired else "bands", result)

        data = packet(place="local")
        original = data["runs"][1]
        for key, value in (("hardware", "macbook"), ("prepare", "remote"), ("execution", "remote")):
            with self.subTest(key=key), patch.object(perfkit, "compare", side_effect=AssertionError):
                change(data, lambda c: c.update({key: value}))
                self.held(data, "diagnostic")
                data["runs"][1] = original
        edit(data, 1, place="remote")
        self.held(data, "identity")
        data["runs"][1] = original

        for key in ("machine", "os", "refresh", "window", "power", "thermal", "server", "collector"):
            with self.subTest(key=key), patch.object(perfkit, "compare", side_effect=AssertionError):
                change(data, lambda c: c["environment"].update({key: fingerprint("changed")}))
                self.held(data, "environment")
                data["runs"][1] = original
        change(data, lambda c: c["profile"].update(optimization="-Osize"))
        self.held(data, "profile")
        data["runs"][1] = original
        change(data, lambda c: c["isolation"].update(permission_prompts=["unexpected"]))
        self.held(data, "isolation")

    def test_D225_extra_page_requires_a_distinct_query_and_observed_outcome(self):
        data = observed_packet(False, place="local")
        row = json.loads(data["runs"][0]["raw"])
        row["requests"] += [
            ["topics", "T000", "", 15081, 15082, "", dict(query={"after": "A"}, outcome="completed")],
            ["topics", "T000", "", 15083, 15084, "", dict(query={"after": "A"}, outcome="cancelled")],
        ]
        row["request_ids"] += ["more", "repeat"]
        data["runs"][0] = seal(row)
        result = self.check(data)
        self.assertEqual(result["status"], "offline_only")
        run = result["runs"][0]
        self.assertEqual((run["duplicates"], run["cancellations"], run["cursor_requests"]), (1, 1, 2))
        for details in (None, {"query": {}, "outcome": "unknown"},
                        {"query": {"before": "A", "after": "A"}, "outcome": "completed"}):
            with self.subTest(details=details):
                invalid = deepcopy(row)
                invalid["requests"][-1][6:] = [] if details is None else [details]
                data["runs"][0] = seal(invalid)
                self.held(data, "requests")

        row["requests"][0][6]["outcome"] = "cancelled"
        data["runs"][0] = seal(row)
        self.held(data, "event_missing")

    def test_T19F_reuses_existing_order_and_hash_checks(self):
        data = packet()
        # Exchange two scenes and keep every other field (including the index) valid.
        for i, scene in [(0,"scroll"), (2,"idle")]:
            row = json.loads(data["runs"][i]["raw"])
            data["runs"][i] = seal(dict(row, scene=scene))
        self.held(data,"identity")
        data = packet()
        data["runs"][0]["sha256"] = "0"*64
        self.held(data,"raw")

    def test_T19F_legacy_arithmetic_is_insufficient(self):
        data = vector()
        self.assertEqual(perfkit.analyze(data)["status"],"offline_only")
        self.held(data,"capture")

    def test_T19F_actual_values_must_match_even_when_resealed(self):
        for group, keys in {
            "environment": ("machine","memory","os","window","refresh","power","thermal",
                            "build","collector","server","polling","clock"),
            "profile": ("configuration","optimization","toolchain","bundle","resources","dependencies"),
        }.items():
            for key in keys:
                with self.subTest(key=key):
                    data = packet()
                    change(data,lambda c: c[group].update({key:fingerprint("changed")}))
                    self.held(data,group)
        data = packet()
        change(data,lambda c: c.update(fixture=fingerprint("wrong input")))
        self.held(data,"fixture")

    def test_T19F_equal_debug_builds_still_invalid(self):
        data = packet()
        data["plan"]["profile"]["optimization"] = "-Onone"
        for i, record in enumerate(data["runs"]):
            row = json.loads(record["raw"])
            row["plan_sha256"] = seal(data["plan"])["sha256"]
            row["capture"]["profile"]["optimization"] = "-Onone"
            data["runs"][i] = seal(row)
        self.held(data,"profile")

    def test_T19F_target_and_artifact_binding(self):
        for key in ("pid","window","binary","path"):
            with self.subTest(key=key):
                data = packet()
                change(data,lambda c: c["observed"]["frames"]["target"].update({key:999}))
                self.held(data,"target")
        data = packet()
        def substitute(c):
            c["target"].update(data["plan"]["outputs"][B])
            for stream in c["observed"].values():
                stream["target"] = c["target"]
        change(data,substitute)
        self.held(data,"target")
        for values in ({"source":B},{"clean":False}):
            data = packet()
            change(data,lambda c: c.update(values))
            self.held(data,"source")

    def test_T19F_distinct_outputs_and_exact_target_types(self):
        data = packet()
        data["plan"]["outputs"][F]["path"] = data["plan"]["outputs"][B]["path"]
        for index, record in enumerate(data["runs"]):
            row = json.loads(record["raw"])
            row["plan_sha256"] = seal(data["plan"])["sha256"]
            capture = row["capture"]
            capture["target"]["path"] = data["plan"]["outputs"][B]["path"]
            for channel in capture["observed"].values():
                channel["target"] = capture["target"]
            data["runs"][index] = seal(row)
        self.held(data,"target")
        data = packet()
        change(data,lambda c: c["observed"]["ax"]["target"].update(pid=102.0))
        self.held(data,"target")

    def test_T19F_mismatched_provenance_and_bundle(self):
        for scope in ("measured", "terminal_diagnostic"):
            data = packet()
            data["scope"] = scope
            self.held(data,"provenance")
        data = packet()
        data["plan"]["profile"]["bundle"] = "app.hejo.HEJO"
        for i, record in enumerate(data["runs"]):
            row = json.loads(record["raw"])
            row["plan_sha256"] = seal(data["plan"])["sha256"]
            row["capture"]["profile"] = data["plan"]["profile"]
            data["runs"][i] = seal(row)
        self.held(data,"profile")

    def test_T19F_internal_gaps_precede_comparison(self):
        for spans in ([], [[40000,50000],[50001,70000]], [[40000,69999]],
                      [[40000,50000],[49999,70000]], [[40000,70001]], [[40000,40000],[40000,70000]]):
            data = packet()
            change(data,lambda c: c["observed"]["audit"].update(spans=spans))
            with self.subTest(spans=spans), patch.object(perfkit,"compare",side_effect=AssertionError):
                self.held(data,"observation")
        data = packet()
        change(data,lambda c: c["observed"].pop("ax"))
        self.held(data,"observation")

    def test_T19F_missing_and_negative_isolation_evidence(self):
        data = packet()
        change(data,lambda c: c.pop("isolation"))
        self.held(data,"isolation")
        for key in ("markers","before","after","separated","unexpected_files","unexpected_processes",
                    "unexpected_connections","permission_prompts","unexpected_access"):
            with self.subTest(key=key):
                data = packet()
                change(data,lambda c: c["isolation"].pop(key))
                self.held(data,"isolation")
        for key in ("unexpected_files","unexpected_processes","unexpected_connections",
                    "permission_prompts","unexpected_access"):
            data = packet()
            change(data,lambda c: c["isolation"][key].append("unexpected"))
            self.held(data,"isolation")
        for mutate in (lambda x: x["separated"].remove("keychain"),
                       lambda x: x["markers"].update(inside="denied"),
                       lambda x: x["markers"].update(outside="read")):
            data = packet()
            change(data,lambda c: mutate(c["isolation"]))
            self.held(data,"isolation")

    def test_T19F_diagnostic_cannot_be_promoted(self):
        for key, value in (("scope","terminal"),("entry","TerminalHarness"),("observer","in_process"),
                           ("hardware","vm"),("execution","local"),("prepare","local")):
            with self.subTest(key=key):
                data = packet()
                change(data,lambda c: c.update({key:value}))
                self.assertEqual(perfkit.analyze(data)["status"],"offline_only")
                self.held(data,"diagnostic")
        data = packet()
        change(data,lambda c: c.update(synthetic=False))
        self.held(data,"provenance")

    def test_T19F_background_must_still_be_observable(self):
        for values in ({"occluded":True},{"activation":"front"},{"marker_visible":False}):
            data = packet()
            change(data,lambda c: c.update(values),10)
            self.held(data,"visibility")
