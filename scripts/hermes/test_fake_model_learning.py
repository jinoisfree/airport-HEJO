"""학습 실측용 가짜 모델의 응답과 기록을 HTTP 처리 경계에서 검사한다."""

import json
import socket
import sys
import unittest
from http.client import HTTPResponse
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fake_model_server as model


def post(messages, tools=(), *, auth="", learning=True, stream=False):
    body = json.dumps({"messages": messages, "tools": tools, "stream": stream}).encode()
    headers = (f"POST /v1/chat/completions HTTP/1.1\r\nConnection: close\r\n"
               f"Content-Length: {len(body)}\r\n")
    if auth:
        headers += f"Authorization: Bearer {auth}\r\n"
    # 포트를 열지 않고 실제 요청 파서와 응답 직렬화를 거친다.
    client, server = socket.socketpair()
    with client, server, patch.object(model, "_learning", learning), patch.object(model, "_log") as log:
        client.sendall(headers.encode() + b"\r\n" + body)
        model.Handler(server, ("127.0.0.1", 0), None)
        server.shutdown(socket.SHUT_WR)
        with HTTPResponse(client) as response:
            response.begin()
            raw = response.read()
        line, = log.call_args.args
        if stream:
            chunks = (json.loads(row[6:]) for row in raw.splitlines() if row.startswith(b"data: {"))
            return "".join(c["choices"][0]["delta"].get("content", "") for c in chunks), line
        return json.loads(raw)["choices"][0]["message"], line


def tool(name, *fields):
    return {"type": "function", "function": {"name": name, "parameters": {
        "type": "object", "properties": {field: {"type": "string"} for field in fields}}}}


MEMORY = tool("memory", "action", "target", "content")
SKILL = tool("skill_manage", "action", "name", "content")
REVIEW = "Review the conversation above."


class LearningTests(unittest.TestCase):
    def test_review_sequence(self):
        for tools, order in (
            ([MEMORY, SKILL], ["skill_manage", "memory"]), ([MEMORY], ["memory"]),
            ([SKILL], ["skill_manage"]), ([], []),
        ):
            with self.subTest(order=order):
                messages = [{"role": "user", "content": [{"type": "text", "text": "[[learn:context-marker]]"}]},
                            {"role": "tool", "content": "previous"}, {"role": "user", "content": REVIEW}]
                for expected in [*order, None]:
                    message, line = post(messages, tools)
                    self.assertIn("scenario=learn_review ", line)
                    self.assertTrue(line.endswith("memory=" + ("yes" if MEMORY in tools else "no")
                                                  + " skill=" + ("yes" if SKILL in tools else "no")
                                                  + " saw_marker=yes"))
                    if expected is None:
                        self.assertEqual(message["content"], "Nothing to save.")
                        break
                    call, = message["tool_calls"]
                    self.assertEqual(call["function"]["name"], expected)
                    args = json.loads(call["function"]["arguments"])
                    if expected == "skill_manage":
                        self.assertEqual(args["action"], "create")
                        self.assertEqual(args["name"], "hejo-probe-skill")
                        self.assertIn("name: hejo-probe-skill", args["content"])
                    else:
                        self.assertEqual(args, {"action": "add", "target": "memory",
                                                "content": "hejo-probe-review-note"})
                    messages.extend([message, {"role": "tool", "tool_call_id": call["id"], "content": "ok"}])

    def test_tool_once_and_stream_finish(self):
        messages = [{"role": "user", "content": "[[learn:tool]]"}]
        response, line = post(messages, [MEMORY])
        self.assertIn("scenario=learn_tool ", line)
        call, = response["tool_calls"]
        self.assertEqual(call["function"]["name"], "memory")
        self.assertEqual(json.loads(call["function"]["arguments"]),
                         {"action": "add", "target": "memory", "content": "hejo-probe-note"})
        messages.extend([response, {"role": "tool", "tool_call_id": call["id"], "content": "ok"}])
        self.assertEqual(post(messages, [MEMORY], stream=True)[0], "learn-tool-ok")

    def test_log_only_metadata(self):
        messages = [{"role": "system", "content": "한글"},
                    {"role": "user", "content": [{"type": "text", "text": "[[learn:plain]]"}]}]
        for key, state in (("fake-model-key", "match"), ("other-key", "mismatch"), ("", "none")):
            message, line = post(messages, auth=key)
            self.assertEqual(message["content"], "learn-plain-ok")
            self.assertEqual(line, "POST /v1/chat/completions scenario=learn_plain stream=False "
                             f"messages=2 auth={state} chars=17")
        _, line = post([{"role": "user", "content": REVIEW}])
        self.assertTrue(line.endswith("memory=no skill=no saw_marker=no"))

    def test_mode_isolation(self):
        message, line = post([{"role": "user", "content": "[[approve]]"}])
        self.assertEqual(message["content"], "learn-default-ok")
        self.assertIn("scenario=learn_other ", line)
        for content in (REVIEW, "[[learn:tool]]", "[[learn:plain]]"):
            message, line = post([{"role": "user", "content": content}], [MEMORY, SKILL], learning=False)
            self.assertEqual(message["content"], "안녕하세요. 가짜 모델의 답입니다.")
            self.assertEqual(line, "POST /v1/chat/completions scenario=text stream=False messages=1")


if __name__ == "__main__":
    unittest.main()
