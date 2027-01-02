"""Synthetic expectations only. No transport, screen or clock."""
from copy import deepcopy
import json
from pathlib import Path
import unittest

import scenario_inputs as scenario


class ScenarioInputs(unittest.TestCase):
    def test_T19J_topic_preload(self):
        for s in self.table:
            pages = s["setup"]
            self.assertEqual(len(pages), 4)
            ids = []
            for n, page in enumerate(pages):
                spec = s["requests"][page["request"]]
                self.assertEqual((spec["method"],spec["path"]), ("GET","/projects/P/topics"))
                self.assertEqual(spec["query"].get("after"), str(n*30) if n else None)
                self.assertEqual(page["response"]["page"]["after"], str((n+1)*30) if n<3 else None)
                ids.extend(t["id"] for t in page["response"]["items"])
            self.assertEqual(ids, self.fixture["topics"])
            self.assertEqual(len(set(ids)), 120)
        for mutate in (lambda p:p.pop(1), lambda p:p.__setitem__(2,p[1]),
                       lambda p:p[1]["response"]["page"].update(after="90")):
            t = deepcopy(self.table)
            mutate(t[0]["setup"])
            with self.assertRaises(ValueError):
                scenario.check(t, self.raw)

    def test_T19J_independent_initial_state(self):
        t = scenario.build(self.raw)
        t[0]["steps"][0]["data"]["items"][0]["title"] = "changed"
        t[0]["steps"][1]["data"]["items"][0]["text"] = "changed"
        self.assertEqual(t[1:], self.table[1:])

    @classmethod
    def setUpClass(cls):
        cls.raw = Path(__file__).with_name("fixture.json").read_bytes()
        cls.fixture = json.loads(cls.raw)
        cls.table = scenario.build(cls.raw)

    def test_scene_schedule_and_common_visible_change(self):
        scenario.check(self.table, self.raw)
        self.assertEqual([s["scene"] for s in self.table],
                         ["idle","scroll","typing","stream","switch","background","monitors"])
        for i, s in enumerate(self.table):
            self.assertEqual((s["start_ms"], s["end_ms"]), (40000*i, 40000*i+30000))
            self.assertEqual(s["foreground"], i != 5)
            self.assertFalse(s["occluded"])
            self.assertEqual(s["requests"]["events"], {"method":"GET", "path":"/events"})
            self.assertEqual(s["requests"]["topics"]["path"], "/projects/P/topics")
            self.assertEqual(s["requests"]["latest"]["path"], "/topics/T000/messages")
            steps = s["steps"]
            self.assertEqual([x["at_ms"] for x in steps], sorted(x["at_ms"] for x in steps))
            self.assertEqual(len(set(x["id"] for x in steps)), len(steps))
            self.assertTrue(all(x["marker"]["source"] == x["id"] for x in steps))
            self.assertEqual({x["request"] for x in steps if x["request"] is not None}
                             | {x["request"] for x in s["setup"]},
                             set(s["requests"]))
            mark, = [x for x in steps if x["event"] == "topic.updated"]
            self.assertEqual((mark["at_ms"], mark["request"], mark["data"]["reason"]),
                             (15050, "events", "renamed"))
            self.assertEqual(mark["data"]["topic"]["id"], "T000")
            self.assertEqual(mark["marker"]["text"], mark["data"]["topic"]["title"])
            self.assertNotEqual(mark["marker"]["text"], "연습 1")

    def test_latest_then_older_and_local_input(self):
        scroll, typing = self.table[1:3]
        pages = [x for x in scroll["steps"] if x["event"] == "messages.page"]
        self.assertEqual(len(pages), 14)
        messages = []
        for i, step in enumerate(pages):
            request = scroll["requests"][step["request"]]
            self.assertEqual(request["path"], "/topics/T000/messages")
            self.assertEqual(request["query"].get("before"), pages[i-1]["data"]["before"] if i else None)
            items = step["data"]["items"]
            self.assertEqual(len(items), 30 if i < 13 else 10)
            self.assertEqual(step["marker"]["message_id"], items[0]["id"])
            messages = items + messages
        self.assertEqual([(m["id"],m["text"]) for m in messages],
                         [(m["id"],m["text"]) for m in self.fixture["messages"]])
        self.assertEqual([(x["event"],x["marker"]["text"],x["request"]) for x in typing["steps"]
                          if x["event"].startswith("ime.")],
                         [("ime.marked","ㅎ",None), ("ime.marked","하",None),
                          ("ime.marked","한",None), ("ime.commit","한",None)])
        switch = self.table[4]
        self.assertEqual([switch["requests"][x["request"]]["path"] for x in switch["steps"]
                          if x["event"] == "topic.select"],
                         ["/topics/T001/messages","/topics/T000/messages"])

    def test_stream_join_and_cumulative_display(self):
        steps = self.table[3]["steps"]
        created, = [x for x in steps if x["event"] == "message.created"]
        self.assertEqual(created["data"]["message"]["id"], "M400")
        self.assertEqual(created["data"]["message"]["state"], "streaming")
        self.assertLess(steps.index(created), next(i for i,x in enumerate(steps)
                                                  if x["event"] == "message.delta"))
        deltas = [x for x in steps if x["event"] == "message.delta"]
        self.assertEqual(len(deltas), 300)
        length = 0
        for i, x in enumerate(deltas):
            data = x["data"]
            self.assertEqual((x["request"], x["at_ms"], data["topic_id"], data["message_id"],
                              data["delivery_id"], data["index"]),
                             ("events", i*100, "T000", "M400", "D400", i))
            self.assertEqual(data["text"], self.fixture["stream"][i]["delta"])
            length += len(data["text"].encode())
            self.assertEqual(x["marker"]["utf8_bytes"], length)

    def test_monitor_identity_is_not_job_payload(self):
        s = self.table[6]
        self.assertEqual(s["requests"]["hub"]["body"], {"command":"hub_list"})
        listing, = [x for x in s["steps"] if x["event"] == "hub.list"]
        self.assertEqual(listing["marker"]["names"], [f"연습 {i}" for i in range(4)])
        details = [x for x in s["steps"] if x["event"] == "hub.detail"]
        self.assertEqual(len(details), 4)
        for i, x in enumerate(details):
            self.assertEqual(s["requests"][x["request"]],
                             dict(method="POST", path="/studio/jobs", body=dict(
                                 command="hub_detail", server_id="demo", agent_id=f"agent_{i}")))
            self.assertEqual((x["topic"], x["job"]), (f"T00{i}", f"J{i}"))
            item = listing["data"]["items"][i]
            self.assertEqual(x["marker"]["item"], item["server_id"]+"/"+item["agent_id"])
            self.assertEqual(x["marker"]["text"], x["data"]["timeline"][-1]["text"])

    def test_wrong_links_and_incomplete_input(self):
        def first(table, scene, event):
            return next(x for x in table[scene]["steps"] if x["event"] == event)

        for change in (
            lambda t: t.reverse(), lambda t: t.pop(), lambda t: t.append(t[0]),
            lambda t: t[0].update(scene="typing"), lambda t: t[5].update(foreground=True),
            lambda t: t[1]["requests"]["latest"].update(path="/topics/T001/messages"),
            lambda t: t[0]["requests"].update(extra={"path":"/unknown"}),
            lambda t: t[3]["requests"].pop("events"),
            lambda t: t[3]["steps"].reverse(), lambda t: t[3]["steps"].pop(8),
            lambda t: t[3]["steps"].insert(3, t[3]["steps"][2]),
            lambda t: t[3]["steps"][7].update(event="unknown"),
            lambda t: t[3]["steps"][7].update(request="latest"),
            lambda t: t[3]["steps"][7]["data"].update(topic_id="T001"),
            lambda t: t[3]["steps"][7]["data"].update(index=9),
            lambda t: t[3]["steps"][7]["marker"].update(source=t[3]["steps"][6]["id"]),
            lambda t: t[3]["steps"][7].pop("marker"),
            lambda t: t[0]["steps"][-1]["marker"].update(text="연습 1"),
            lambda t: first(t,4,"topic.select").update(topic="T002"),
            lambda t: first(t,4,"topic.select").update(request="select-2"),
            lambda t: first(t,6,"hub.detail").update(job="J1"),
            lambda t: first(t,6,"hub.detail").update(request="detail-1"),
            lambda t: first(t,6,"hub.detail")["marker"].update(item="demo/agent_1"),
            lambda t: first(t,5,"topic.updated")["marker"].update(
                source=first(t,0,"topic.updated")["id"]),
            lambda t: t[0].update(start_ms=False),
        ):
            with self.subTest(line=change.__code__.co_firstlineno):
                table = deepcopy(self.table)
                change(table)
                with self.assertRaises(ValueError):
                    scenario.check(table, self.raw)
        with self.assertRaises(ValueError):
            scenario.check(self.table, self.raw + b" ")
