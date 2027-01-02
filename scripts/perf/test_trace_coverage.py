"""T19 offline evidence shapes. All vectors are synthetic and kept in memory."""
import hashlib
import json
import math
import unittest

import perfkit

B = "4673eb09d930e6f2424122b00e779f6b01d4c33f"
F = "1"*40
INPUT = "67db3a24b01ee84c6394b1d250e43feb7c77d77bf9b2f984157d22d2683f839a"
ORDER = ("idle","scroll","typing","stream","switch","background","monitors")


def seal(row):
    raw = json.dumps(row, sort_keys=True)
    return {"raw":raw,"sha256":hashlib.sha256(raw.encode()).hexdigest()}


def vector(paired=False, *, scheduled=True):
    plan = dict(rounds=3, fixture=INPUT, period_ms={"jobs":10}, events={"mark":1},
                resolution={"main_pct":0.5},
                ticks=["timer","displayLink","paint"],
                environment={k:"synthetic" for k in
                             "machine memory os window refresh power thermal build server collector polling clock".split()})
    if scheduled:
        plan["rechecks"] = {"mark":["jobs","T000","J0",100]}
        plan["sampling"] = {k:[0] for k in ("main_pct","window_pct","rss_bytes","frame_ms")}
        plan["sampling"].update(cpu_pct=list(range(0,30000,1500)), ax_ms=[0,10000,20000])
        plan["tick_offsets"] = {k:[3] for k in plan["ticks"]}
    versions = [B]
    if paired:
        plan["final"] = F
        versions.append(F)
    digest = seal(plan)["sha256"]
    runs = []
    for scene in ORDER*3:
        for commit in versions:
            i = len(runs)
            start = i*40000
            ticks = {t:[{"due":start+3,"begin":start+6,"end":start+10}] for t in plan["ticks"]}
            row = dict(index=i,scene=scene,commit=commit,plan_sha256=digest,
                       start=start,end=start+30000,coverage=[start,start+30000],drops=0,
                       sample=f"synthetic stack {i}",wake=[4,79],ticks=ticks,
                       counts={t:1 for t in ticks},cpu_pct=list(range(20,0,-1)),
                       main_pct=[2],window_pct=[1],rss_bytes=[512],ax_ms=[100,101,99],
                       frame_ms=[16],events={"mark":[start+1,start+25]},
                       requests=[["jobs","T000","J0",start+8,start+9,"mark"]])
            if scheduled:
                row["positions"] = {k:[[j,start+t] for j,t in enumerate(offsets)]
                                    for k,offsets in plan["sampling"].items()}
            if scene == "typing":
                row["keys"] = {"compose":[start+8,start+13],"commit":[start+14,start+23]}
            row.update(sample_sha256=hashlib.sha256(row["sample"].encode()).hexdigest(),
                       trace_complete=True,requests_complete=True,
                       sample_counts=dict(cpu_pct=20,main_pct=1,window_pct=1,
                                          rss_bytes=1,ax_ms=3,frame_ms=1))
            runs.append(seal(row))
    return dict(plan=plan, runs=runs, load={"off":[9,10,11],"on":[10,11,12]})


def edit(data, index=0, **fields):
    row = json.loads(data["runs"][index]["raw"])
    row.update(fields)
    data["runs"][index] = seal(row)


def place_record(data, index, place):
    plan = data["plan"]
    identity = seal(plan)["sha256"]
    row = json.loads(data["runs"][index]["raw"])
    stack = dict(index=index, commit=row["commit"], at=row["start"], plan_sha256=identity,
                 collector=plan["environment"]["collector"], frames=[4096, 8192])
    sample = json.dumps(stack)
    edit(data, index, place=place, plan_sha256=identity, sample=sample,
         sample_sha256=hashlib.sha256(sample.encode()).hexdigest())


def declare_place(data, place):
    data["plan"]["place"] = place
    for index in range(len(data["runs"])):
        place_record(data, index, place)
        if place == "local":
            row = json.loads(data["runs"][index]["raw"])
            row["requests"] = [request + [dict(query={}, outcome="completed")] for request in row["requests"]]
            row.setdefault("request_ids", [f"request-{i}" for i in range(len(row["requests"]))])
            data["runs"][index] = seal(row)


class Coverage(unittest.TestCase):
    def test_T19J_half_open(self):
        for field, i in (("ticks",0), ("events",0), ("keys",4)):
            for offset in (0,1):
                with self.subTest(field=field, offset=offset):
                    # Exercise interval boundaries independently of fixed timer offsets.
                    d = vector(True, scheduled=False)
                    row = json.loads(d["runs"][i]["raw"])
                    end = row["end"]
                    if field == "ticks":
                        row[field]["timer"] = [dict(due=end-offset, begin=end-offset, end=end)]
                    elif field == "keys":
                        row[field]["compose"] = [end-offset,end]
                    else:
                        row[field]["mark"] = [end-offset,end]
                        d["plan"]["events"]["mark"] = 0
                        row["requests"] = []
                        for j in range(len(d["runs"])):
                            edit(d,j,plan_sha256=seal(d["plan"])["sha256"], requests=[])
                        row["plan_sha256"] = seal(d["plan"])["sha256"]
                    d["runs"][i] = seal(row)
                    if offset:
                        self.assertEqual(perfkit.analyze(d)["status"], "offline_only")
                    else:
                        self.hold(d, field)

    def test_T19J_request_copy_is_not_a_second_observation(self):
        d = vector(True)
        d["plan"]["events"]["mark"] = 2
        for i, record in enumerate(d["runs"]):
            row = json.loads(record["raw"])
            row["plan_sha256"] = seal(d["plan"])["sha256"]
            row["requests"] *= 2
            d["runs"][i] = seal(row)
        self.hold(d, "request_copy")

    def test_T19J_fixed_sample_losses(self):
        for mode in ("short","duplicate","no_paint"):
            d = vector(True)
            for i, record in enumerate(d["runs"]):
                r = json.loads(record["raw"])
                if mode == "short":
                    r["cpu_pct"] = [1]
                    r["sample_counts"]["cpu_pct"] = 1
                elif mode == "duplicate":
                    r["ticks"]["timer"] *= 2
                    r["counts"]["timer"] = 2
                else:
                    r["ticks"]["paint"] = []
                    r["counts"]["paint"] = 0
                d["runs"][i] = seal(r)
            with self.subTest(mode=mode):
                self.hold(d,"sampling")

    def test_T19J_recheck_scope(self):
        for request in (["jobs","T999","J999",8,9,"mark"], ["jobs","T000","J0",29998,29999,"mark"]):
            d = vector(True)
            edit(d,requests=[request])
            with self.subTest(request=request):
                self.hold(d,"requests")

    def hold(self, data, reason):
        result = perfkit.analyze(data)
        self.assertEqual(result["status"],"hold")
        self.assertIn(reason,result["reasons"])
        self.assertNotIn("comparison",result)
        self.assertNotIn("bands",result)

    def test_T19G_sample_content(self):
        fingerprint = "a"*64
        for paired, i in ((False,0), (True,0), (True,1)):
            for sample in (fingerprint, "sha256:"+fingerprint, fingerprint+"\n"+"b"*64,
                           "0", " ", "{}", "no stack", f"synthetic stack {i+7}"):
                with self.subTest(paired=paired, i=i, sample=sample):
                    d = vector(paired)
                    edit(d, i, sample=sample, sample_sha256=hashlib.sha256(sample.encode()).hexdigest())
                    self.hold(d,"sample")

    def test_T19G_stack_origin(self):
        for paired in (False, True):
            d = vector(paired)
            edit(d, place="remote")
            with self.subTest(paired=paired, synthetic_as_remote=True):
                self.hold(d,"sample")
            for i, record in enumerate(d["runs"]):
                row = json.loads(record["raw"])
                stack = dict(index=i, commit=row["commit"], at=row["start"],
                             plan_sha256=row["plan_sha256"], collector=d["plan"]["environment"]["collector"],
                             frames=[4096, 8192])
                sample = json.dumps(stack)
                edit(d, i, place="remote", sample=sample,
                     sample_sha256=hashlib.sha256(sample.encode()).hexdigest())
            result = perfkit.analyze(d)
            self.assertEqual(result["status"],"offline_only")
            self.assertIn("comparison" if paired else "bands",result)
            for change in (dict(index=0), dict(commit="2"*40), dict(plan_sha256="0"*64),
                           dict(collector="other"), dict(at=row["end"]), dict(at=row["start"]-1),
                           dict(frames=[]), dict(frames=["a"*64]), dict(frames=[False]), dict(frames=[0])):
                with self.subTest(paired=paired, change=change):
                    sample = json.dumps(dict(stack, **change))
                    edit(d, i, sample=sample, sample_sha256=hashlib.sha256(sample.encode()).hexdigest())
                    self.hold(d,"sample")

    def test_T19G_coverage_types(self):
        for paired in (False, True):
            for bounds in ([False,30000], [0.0,30000], [0,30000.0], [0,False],
                           [None,30000], [0,None], [30000,0], [1,30000], [0,29999], [0], None):
                with self.subTest(paired=paired, bounds=bounds):
                    d = vector(paired)
                    if bounds is None:
                        row = json.loads(d["runs"][0]["raw"])
                        del row["coverage"]
                        d["runs"][0] = seal(row)
                    else:
                        edit(d, coverage=bounds)
                    self.hold(d,"coverage")

    def test_T19_1_baseline(self):
        result = perfkit.analyze(vector())
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual([r["scene"] for r in result["runs"]],list(ORDER)*3)
        row = result["runs"][0]
        self.assertEqual(row["cpu_pct"],dict(n=20,median=10.5,p95=19,maximum=20))
        self.assertEqual((row["ax_over100"],row["wake_hz"]),(1,2.5))
        self.assertEqual(row["refresh_ms"]["median"],24)
        self.assertEqual(row["events"]["mark"],dict(count=1,delays_ms=[7],missing=0))
        for kind in ("timer","displayLink","paint"):
            self.assertEqual(row["ticks"][kind]["delay_ms"]["median"],3)
            self.assertEqual(row["ticks"][kind]["duration_ms"]["median"],4)
        self.assertEqual(result["runs"][2]["key_ms"]["median"],7)

    def test_T19_1_order_duration_and_rest(self):
        for first,last in [(2,3),(7,14)]:
            d = vector()
            del d["runs"][first:last]
            self.hold(d,"rounds")
        for changes,issue in [({"scene":"switch"},"identity"),({"commit":F},"identity"),
                              ({"end":29999},"duration"),({"end":30001},"duration"),
                              ({"plan_sha256":"e"*64},"identity")]:
            d = vector()
            edit(d, **changes)
            self.hold(d,issue)
        d = vector()
        edit(d,1,start=39999,end=69999)
        self.hold(d,"rest")

    def test_T19_1_fingerprint_is_not_evidence(self):
        for record in ({"sha256":"d"*64},dict(vector()["runs"][0],sha256="f"*64)):
            d = vector()
            d["runs"][0] = record
            self.hold(d,"raw")
        d = vector()
        d["runs"][7] = d["runs"][0]
        self.hold(d,"identity")
        d = vector()
        edit(d,sample="")
        self.hold(d,"sample")
        d = vector()
        d["plan"]["environment"]["os"] = "different"
        self.hold(d,"identity")

    def test_T19_1_dropped_and_missing_timestamps(self):
        for kind in ("timer","displayLink","paint"):
            for field in ("due","begin","end"):
                d = vector()
                ticks = json.loads(d["runs"][0]["raw"])["ticks"]
                del ticks[kind][0][field]
                edit(d,ticks=ticks)
                self.hold(d,"ticks")
        for changes,issue in [({"ticks":{}},"ticks"),({"drops":1},"coverage"),
                              ({"coverage":[0,29999]},"coverage"),({"events":{}},"events"),
                              ({"requests":[]},"event_missing")]:
            d = vector()
            edit(d,**changes)
            self.hold(d,issue)
        d = vector()
        edit(d,2,keys={"compose":[80001,80002]})
        self.hold(d,"keys")

    def test_T19_1_sample_hash_and_trace_loss(self):
        for changes,issue in [({"sample":"a"*64},"sample"),
                              ({"sample_sha256":"0"*64},"sample"),
                              ({"trace_complete":False},"coverage"),
                              ({"requests_complete":False},"coverage"),
                              ({"place":"local"},"identity"),
                              ({"frame_ms":[1],"sample_counts":{"frame_ms":2}},"samples")]:
            with self.subTest(changes=changes):
                d = vector()
                edit(d,**changes)
                self.hold(d,issue)

    def test_T19_1_omitted_evidence(self):
        for field in ("trace_complete","requests_complete","sample_sha256","sample_counts"):
            with self.subTest(field=field):
                d = vector()
                row = json.loads(d["runs"][0]["raw"])
                del row[field]
                d["runs"][0] = seal(row)
                self.assertEqual(perfkit.analyze(d)["status"],"hold")

    def test_T19_1_invalid_trace_times(self):
        for changes in ({"due":7},{"begin":11},{"end":30001},{"due":math.inf}):
            d = vector()
            row = json.loads(d["runs"][0]["raw"])
            row["ticks"]["timer"][0].update(changes)
            d["runs"][0] = seal(row)
            self.hold(d,"ticks")

    def test_T19_1_period_only_and_interleaved_jobs(self):
        d = vector()
        edit(d,requests=[["jobs","T000","J0",2,4,"mark"],
                         ["jobs","T000","J1",4,6,""],
                         ["jobs","T000","J0",11,12,""],
                         ["jobs","T000","J0",21,23,""]])
        self.assertEqual(perfkit.analyze(d)["runs"][0]["duplicates"],1)

    def test_T19_1_zero_requires_coverage_and_matching_count(self):
        # Unscheduled arithmetic can describe zero, never prove planned coverage.
        d = vector(scheduled=False)
        row = json.loads(d["runs"][0]["raw"])
        row["ticks"]["timer"] = []
        d["runs"][0] = seal(row)
        self.hold(d,"ticks")
        row["counts"]["timer"] = 0
        d["runs"][0] = seal(row)
        tick = perfkit.analyze(d)["runs"][0]["ticks"]["timer"]
        self.assertEqual(tick,{"n":0})
        edit(d,drops=1)
        self.hold(d,"coverage")

    def test_T19_1_boundary_overlap_each_transition(self):
        for i in range(7):
            d = vector()
            t = i*40000
            edit(d,i,events={"mark":[t+29998,t+30000]},
                 requests=[["jobs","T000","J0",t+29999,t+40012,"mark"]])
            edit(d,i+1,requests=[["jobs","T000","J0",t+40001,t+40002,"mark"],
                                 ["jobs","T000","J1",t+40001,t+40003,""],
                                 ["jobs","T000","J0",t+40012,t+40013,""]])
            self.hold(d,"boundary_duplicate")
            self.assertEqual(perfkit.analyze(d)["runs"][i+1]["duplicates"],1)

    def test_paired_boundary_does_not_mix_builds(self):
        data = vector(paired=True)
        edit(data, 0, requests=[["jobs", "T000", "J0", 8, 40010, "mark"]])
        result = perfkit.analyze(data)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["runs"][1]["duplicates"], 0)

        # Baseline history still applies after the intervening final-build row.
        edit(data, 0, requests=[["jobs", "T000", "J0", 8, 80009, "mark"]])
        self.hold(data, "boundary_duplicate")
        result = perfkit.analyze(data)
        self.assertEqual(result["runs"][1]["duplicates"], 0)
        self.assertEqual(result["runs"][2]["duplicates"], 1)

    def test_T19_1_union_of_period_and_overlap(self):
        d = vector()
        edit(d,requests=[["jobs","T000","J0",1,19,"mark"],
                         ["jobs","T000","J0",6,7,""],
                         ["jobs","T000","J1",6,7,""],
                         ["jobs","T001","J0",6,7,""],
                         ["jobs","T000","J0",16,17,""],
                         ["jobs","T000","J0",26,27,""]])
        result = perfkit.analyze(d)
        self.assertEqual(result["status"],"offline_only")
        self.assertEqual(result["runs"][0]["duplicates"],2)

    def test_T19_1_nonfinite_and_empty(self):
        for xs in ([],[-1],[True],[math.nan],[math.inf],[-math.inf],[1e308,1e308]):
            with self.subTest(xs=xs):
                d = vector()
                edit(d,cpu_pct=xs)
                self.hold(d,"samples")

    def test_T19_2_load_and_spread(self):
        d = vector()
        d["load"]["on"] = [11,12,13]
        self.hold(d,"overload")
        d["load"]["on"] = [9,10]
        self.hold(d,"load")
        self.assertEqual(perfkit.band([9,10,12],0.5),{"m":10,"d":2,"lower":8,"upper":12})
        self.assertEqual(perfkit.band([10,10,10],0.5)["d"],0.5)

    def test_collector_overhead_in_one_pair_cannot_hide_in_the_median(self):
        for paired in (False, True):
            data = vector(paired=paired)
            data["load"] = {"off": [9, 10, 11], "on": [10, 11, 12]}
            self.assertEqual(perfkit.analyze(data)["status"], "offline_only")
            data["load"]["on"][-1] = 13
            self.hold(data, "overload")

    def test_planned_zero_ticks_needs_complete_evidence(self):
        data = vector()
        data["plan"]["tick_offsets"]["timer"] = []
        for index, record in enumerate(data["runs"]):
            row = json.loads(record["raw"])
            row["ticks"]["timer"] = []
            row["counts"]["timer"] = 0
            row["plan_sha256"] = seal(data["plan"])["sha256"]
            data["runs"][index] = seal(row)
        result = perfkit.analyze(data)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["runs"][0]["ticks"]["timer"], {"n": 0})
        edit(data, drops=1)
        self.hold(data, "coverage")

    def test_T19_2_offline_band_only_with_resolution(self):
        d = vector()
        edit(d,7,main_pct=[3])
        edit(d,14,main_pct=[6])
        self.assertEqual(perfkit.analyze(d)["bands"]["idle"],
                         {"main_pct":{"m":3,"d":3,"lower":0,"upper":6}})
        d["load"]["on"] = [1e308,1e308,1e308,1e308]
        d["load"]["off"] = [1,1,1,1]
        self.hold(d,"load")

    def test_T19_2_alternating_pairs(self):
        d = vector(paired=True)
        for i,value in zip((1,15,29),(9,10,12)):
            edit(d,i,main_pct=[value])
        result = perfkit.analyze(d)
        self.assertEqual(result["status"],"offline_only")
        self.assertEqual(result["comparison"]["idle"]["main_pct"],
                         {"differences":[7,8,10],"worst":10})
        d["runs"][0],d["runs"][1] = d["runs"][1],d["runs"][0]
        self.hold(d,"identity")

    def test_D225_local_replay_requires_the_same_place_for_every_row(self):
        for paired in (False, True):
            data = vector(paired)
            declare_place(data, "local")
            result = perfkit.analyze(data)
            self.assertEqual(result["status"], "offline_only")
            self.assertIn("comparison" if paired else "bands", result)

            original = data["runs"][-1]
            for place in ("remote", "synthetic", None):
                with self.subTest(paired=paired, place=place):
                    edit(data, len(data["runs"])-1, place=place)
                    self.hold(data, "identity")
                    data["runs"][-1] = original

            sample = "synthetic stack 0"
            edit(data, sample=sample, sample_sha256=hashlib.sha256(sample.encode()).hexdigest())
            self.hold(data, "sample")

    def test_D225_legacy_runs_cannot_mix_synthetic_and_remote_rows(self):
        data = vector(paired=True)
        place_record(data, 1, "remote")
        self.hold(data, "identity")

    def test_D225_extra_request_counts_separate_pages_and_cancellations(self):
        data = vector(paired=True)
        declare_place(data, "local")
        requests = [
            ["jobs", "T000", "J0", 8, 9, "mark", dict(query={}, outcome="completed")],
            ["jobs", "T000", "J0", 10, 13, "", dict(query={"after": "a"}, outcome="completed")],
            ["jobs", "T001", "J0", 10, 16, "", dict(query={}, outcome="cancelled")],
            ["jobs", "T002", "J0", 11, 13, "", dict(query={}, outcome="cancelled")],
            ["jobs", "T001", "J0", 12, 13, "", dict(query={}, outcome="completed")],
            ["jobs", "T000", "J0", 13, 15, "", dict(query={"after": "b"}, outcome="completed")],
            ["jobs", "T002", "J0", 14, 15, "", dict(query={}, outcome="completed")],
            ["jobs", "T000", "J0", 15, 17, "", dict(query={"after": "a"}, outcome="completed")],
            ["jobs", "T000", "J0", 16, 18, "", dict(query={"before": "a"}, outcome="completed")],
        ]
        edit(data, requests=requests, request_ids=[f"r-{i}" for i in range(len(requests))])
        result = perfkit.analyze(data)
        self.assertEqual(result["status"], "offline_only")
        counts = result["runs"][0]
        for key, expected in dict(duplicates=2, cancellations=2, cursor_requests=4).items():
            self.assertEqual(counts[key], expected)
            self.assertEqual(result["comparison"]["idle"][key]["differences"], [-expected, 0, 0])

    def test_T19_2_baseline_drift_and_missing_timer_pair(self):
        d = vector(paired=True)
        d["reference"] = {"idle":{"main_pct":[1,3]}}
        edit(d,14,main_pct=[4])
        self.hold(d,"baseline_drift")
        d = vector(paired=True, scheduled=False)
        row = json.loads(d["runs"][1]["raw"])
        row["ticks"]["displayLink"] = []
        row["counts"]["displayLink"] = 0
        d["runs"][1] = seal(row)
        self.hold(d,"tick_coverage")

    def test_T19_2_nested_differences(self):
        result = perfkit.analyze(vector(paired=True))
        metrics = result["comparison"]["idle"]
        for key in ("ticks.timer.n","ticks.displayLink.delay_ms","ticks.paint.duration_ms",
                    "events.mark.count","events.mark.delays_ms","ax_ms.p95"):
            self.assertEqual(metrics[key],{"differences":[0,0,0],"worst":0})
