"""가짜 모델의 입력 판정과 호환 검사기의 실패 집계 시험."""

import base64
import sys
import unittest
import zlib
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_compat as compat
import fake_model_server as model


def image(png):
    return {"type": "image_url", "image_url": {"url": "data:image/png;base64," + png}}


QUESTION = {"type": "text", "text": model.VISION_QUESTION}
RED, BLUE = map(image, model.VISION_PNGS)


def plan(content, *, history=(), model_id="hejo-fake"):
    return model._plan({"model": model_id, "messages": [*history, {"role": "user", "content": content}]})


class VisionTests(unittest.TestCase):
    def test_pair(self):
        for png, rgb in zip(model.VISION_PNGS, (b"\xff\0\0", b"\0\0\xff")):
            data = base64.b64decode(png, validate=True)
            self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(zlib.decompress(data[41:-16]), b"\0" + rgb)
        self.assertEqual(plan([RED, BLUE, QUESTION]), ("vision", {"text": "HEJO_VISION_RED_BLUE_OK"}))

    def test_only_current_pair_and_model(self):
        previous = [{"role": "user", "content": [RED, BLUE, QUESTION]}, {"role": "assistant", "content": "ok"}]
        for content in (
            model.VISION_QUESTION + " red.png blue.png", [QUESTION], [RED, QUESTION],
            [QUESTION, RED, RED], [QUESTION, BLUE, RED], [QUESTION, RED, BLUE, RED],
            [QUESTION, RED, image("!")], [RED, BLUE],
        ):
            with self.subTest(content_type=type(content).__name__):
                self.assertEqual(plan(content, history=previous)[0], "text")
        self.assertEqual(plan([QUESTION, RED, BLUE], model_id="hejo-fake-alt")[0], "text")
        self.assertEqual(plan("안녕하세요"), ("text", {"text": "안녕하세요. 가짜 모델의 답입니다."}))
        self.assertEqual(plan("[[tool]]")[0], "tool")

    def test_required_delivery(self):
        for answer, failures in (({"text": "HEJO_VISION_RED_BLUE_OK "}, 0), ({"text": "ok"}, 1), (None, 1)):
            api = Mock()
            api.call.side_effect = [(201, {"id": "first"}), (201, {"id": "second"})]
            sent = {"deliveries": [{"id": "new"}]}
            send = Mock(return_value=(201, sent))
            reply = Mock(return_value=answer)
            report = compat.Report()
            with patch.object(compat, "wait_until", lambda check, timeout: check()), patch("builtins.print"):
                compat.check_vision(api, report, "topic", send, reply)
            self.assertEqual([call.args[2]["data_base64"] for call in api.call.call_args_list], list(model.VISION_PNGS))
            send.assert_called_once_with(model.VISION_QUESTION, attachments=["first", "second"])
            reply.assert_called_once_with(sent)
            self.assertEqual(report.failed(), failures)


if __name__ == "__main__":
    unittest.main()
