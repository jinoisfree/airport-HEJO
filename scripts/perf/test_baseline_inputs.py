"""T19-1. Independent checks on the 19D synthetic fixture and offline response pages."""
import hashlib
import json
from pathlib import Path
import unittest

import perfkit


class BaselineInputs(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.raw = Path(__file__).with_name("fixture.json").read_bytes()

    def test_T19_1_pinned_input(self):
        self.assertEqual(hashlib.sha256(self.raw).hexdigest(),
                         "67db3a24b01ee84c6394b1d250e43feb7c77d77bf9b2f984157d22d2683f839a")
        self.assertEqual(json.loads(self.raw)["seed"], 10819)
        for altered in (self.raw+b" ", self.raw.replace(b'"M399"', b'"M398"')):
            with self.assertRaises(ValueError):
                perfkit.convert(altered)

    def test_T19_1_pages_and_stream(self):
        result = perfkit.convert(self.raw)
        original = json.loads(self.raw)
        for key, count in (("messages",400), ("topics",120)):
            pages = result[key]
            self.assertEqual(len(pages), 14 if key == "messages" else 4)
            for page_no, page in enumerate(pages):
                indices = range(30*page_no, min(count,30*page_no+30))
                expected = [f"M{i}" if key=="messages" else f"T{i:03}" for i in indices]
                self.assertEqual([r["id"] for r in page["items"]], expected)
                self.assertEqual(page["page"]["after"],
                                 str(indices.stop) if indices.stop < count else None)
        for i, row in enumerate(r for p in result["messages"] for r in p["items"]):
            self.assertEqual((row["topic_id"],row["seq"],row["author_kind"]),
                             ("T000", i+1, ("agent","user")[i%2]))
            self.assertEqual(row["text"], original["messages"][i]["text"])
        self.assertEqual([(s["at_ms"],s["event"],s["data"]["index"],s["data"]["text"])
                          for s in result["stream"]],
                         [(i*100,"message.delta",i,f"조각{i} ") for i in range(300)])
        self.assertEqual({s["data"]["topic_id"] for s in result["stream"]},{"T000"})

    def test_T19_1_response_fields_and_stream_target(self):
        out = perfkit.convert(self.raw)
        for page in out["topics"]:
            for topic in page["items"]:
                self.assertTrue({"agents","pending_count","created_at","updated_at"} <= topic.keys())
        for page in out["messages"]:
            for row in page["items"]:
                self.assertTrue({"cleared","created_at","activities","activities_truncated"} <= row.keys())
        initial = out["stream_start"]
        self.assertEqual((initial["state"],initial["seq"],initial["text"]),("streaming",401,""))
        for chunk in out["stream"]:
            self.assertEqual(chunk["data"]["message_id"],initial["id"])
            self.assertEqual(chunk["data"]["delivery_id"],initial["delivery_id"])

    def test_T19_1_hub_mapping(self):
        out = perfkit.convert(self.raw)
        ids = [(r["server_id"],r["agent_id"]) for r in out["hub"]["items"]]
        self.assertEqual(len(set(ids)),4)
        self.assertEqual([r["state"] for r in out["hub"]["items"]],["running"]*4)
        mapping = {(r["server_id"],r["agent_id"]):(r["topic_id"],r["job_id"])
                   for r in out["links"]}
        self.assertEqual([mapping[k] for k in ids],
                         [("T000","J0"),("T001","J1"),("T002","J2"),("T003","J3")])
