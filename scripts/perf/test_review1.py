"""Independent expectations for the first N19 review's counterexamples."""
import json
import math
from pathlib import Path
import subprocess
import sys
import unittest

import capture_inputs
import perfkit
from test_capture_inputs import observed_packet, packet
from test_trace_coverage import seal


def edit(data, index, change):
    row = json.loads(data["runs"][index]["raw"])
    change(row)
    data["runs"][index] = seal(row)


def reseal(data, change):
    identity = seal(data["plan"])["sha256"]

    def bind(row):
        row["plan_sha256"] = identity
        change(row)

    for index in range(len(data["runs"])):
        edit(data, index, bind)


class ReviewCounterexamples(unittest.TestCase):
    def assert_held(self, output, reason):
        self.assertEqual(output["status"], "hold")
        self.assertIn(reason, output["reasons"])
        self.assertNotIn("comparison", output)
        self.assertNotIn("bands", output)

    def test_v01_title_order_and_shared_paint(self):
        for paired, late in ((False, 15055), (True, 29999)):
            with self.subTest(paired=paired):
                data = observed_packet(paired)
                row = json.loads(data["runs"][0]["raw"])
                steps = row["scenario"]["steps"]
                self.assertEqual([(steps[i]["event"], steps[i]["marker"]["text"], steps[i]["at"])
                                  for i in (0, 2)],
                                 [("topics.page", "연습 1", 0), ("topic.updated", "표식 1", 15050)])
                steps[0]["visible"] = 15054
                data["runs"][0] = seal(row)
                self.assertEqual(capture_inputs.check(data)["status"], "offline_only")
                steps[0]["visible"] = late
                data["runs"][0] = seal(row)
                self.assert_held(capture_inputs.check(data), "scenario")

    def test_v02_zero_paint_cannot_support_visible_steps(self):
        for kind in ("timer", "paint"):
            with self.subTest(kind=kind):
                data = observed_packet(True)
                data["plan"]["tick_offsets"][kind] = []
                reseal(data, lambda row: (row["ticks"].update({kind: []}),
                                          row["counts"].update({kind: 0})))
                result = capture_inputs.check(data)
                if kind == "paint":
                    self.assert_held(result, "paint")
                else:
                    self.assertEqual(result["status"], "offline_only")
                    stream = result["runs"][6]
                    self.assertEqual(stream["ticks"]["timer"]["n"], 0)
                    self.assertEqual(stream["observed_steps"], 304)
        data = packet()
        data["plan"]["tick_offsets"]["paint"] = []
        reseal(data, lambda row: (row["ticks"].update(paint=[]),
                                  row["counts"].update(paint=0)))
        self.assert_held(capture_inputs.check(data), "paint")

    def test_v02_paint_must_support_each_claim_at_its_time(self):
        data = observed_packet(True)
        # Every paint is still present, but the final stream delta's paint
        # ends at the scene boundary, after its 29904 ms observation.
        def delay_marker_paint(row):
            row["ticks"]["paint"][-1].update(begin=row["end"]-1, end=row["end"])

        edit(data, 6, delay_marker_paint)
        self.assert_held(capture_inputs.check(data), "paint")

    def test_v03_request_identity_and_trigger_are_independent(self):
        data = observed_packet(False)

        def add_request(row):
            row["requests"].append(["topics", "T001", "", 15081, 15082, ""])
            row["request_ids"].append("other-topic")

        edit(data, 0, add_request)
        result = capture_inputs.check(data)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["runs"][0]["duplicates"], 0)
        self.assertEqual(result["runs"][0]["events"]["mark"],
                         {"count": 1, "delays_ms": [30], "missing": 0})
        edit(data, 0, lambda row: row["requests"][-1].__setitem__(-1, "mark"))
        self.assert_held(capture_inputs.check(data), "requests")

    def test_v04_exact_decimal_boundary_and_next_float(self):
        data = observed_packet(False)
        data["load"] = {"off": [0.1, 0.2, 0.3], "on": [0.2, 0.3, 0.4]}
        result = perfkit.analyze(data)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["load"], {"off": 0.2, "on": 0.3, "spread": 0.1})
        data["load"]["on"][-1] = math.nextafter(0.4, math.inf)
        self.assert_held(perfkit.analyze(data), "overload")

    def test_v04_cli_preserves_decimal_input_before_comparing(self):
        data = observed_packet(False)
        data["load"] = None
        packet = json.dumps(data)
        for script, args in (("perfkit.py", ["check"]), ("capture_inputs.py", [])):
            for final, code in (("0.4", 0), ("0.40000000000000001", 1)):
                with self.subTest(script=script, final=final):
                    load = '{"off":[0.1,0.2,0.3],"on":[0.2,0.3,' + final + ']}'
                    raw = packet.replace('"load": null', '"load": ' + load, 1)
                    command = [sys.executable, "-IB", str(Path(__file__).with_name(script)), *args]
                    run = subprocess.run(command, input=raw, text=True, capture_output=True)
                    self.assertEqual(run.returncode, code, run.stderr)
                    result = json.loads(run.stdout)
                    if code:
                        self.assert_held(result, "overload")
                    else:
                        self.assertEqual(result["load"]["spread"], 0.1)

    def test_idle_and_background_frames_need_a_changed_marker(self):
        data = observed_packet(False)
        data["plan"]["sampling"]["frame_ms"] = [10000]
        reseal(data, lambda row: row["positions"].update(frame_ms=[[0, row["start"]+10000]]))
        self.assert_held(capture_inputs.check(data), "frame_marker")

        data = observed_packet(False)
        data["plan"]["sampling"]["frame_ms"] = [15055]

        def move_observation(row):
            visible = row["start"] + 15055
            row["positions"]["frame_ms"] = [[0, visible]]
            row["events"]["mark"][1] = visible
            next(s for s in row["scenario"]["steps"] if s["event"] == "topic.updated")["visible"] = visible

        reseal(data, move_observation)
        self.assertEqual(capture_inputs.check(data)["status"], "offline_only")

        def move_background_marker_back(row):
            row["events"]["mark"][1] -= 1
            row["scenario"]["steps"][2]["visible"] -= 1

        edit(data, 5, move_background_marker_back)
        result = capture_inputs.check(data)
        self.assert_held(result, "frame_marker")
        self.assertEqual([row["scene"] for row in result["runs"]],
                         ["idle", "scroll", "typing", "stream", "switch"])

    def test_local_band_applies_only_to_its_scene(self):
        data = observed_packet(False)
        data["plan"]["resolution"] = {"step_ms.stream/3": 1}
        reseal(data, lambda row: None)
        result = capture_inputs.check(data)
        self.assertEqual(result["status"], "offline_only")
        self.assertEqual(result["bands"]["stream"],
                         {"step_ms.stream/3": {"m": 4, "d": 1, "lower": 3, "upper": 5}})
        self.assertTrue(all(not own for scene, own in result["bands"].items() if scene != "stream"))
        data["plan"]["resolution"] = {"step_ms.stream/999": 1}
        reseal(data, lambda row: None)
        self.assert_held(capture_inputs.check(data), "band")
