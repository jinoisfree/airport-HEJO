"""On-demand device frames, independent of any user window or device."""

import base64
import struct
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import Mock

import pytest

from hejo_app.device_preview import Preview


def jpeg(width=1, height=1):
    """Uniform gray baseline JPEG. Each block encodes DC difference 0 and EOB."""
    table = b"\x01" + bytes(16)
    blocks = ((width + 7) // 8) * ((height + 7) // 8)
    fill = (-2 * blocks) % 8
    return (
        b"\xff\xd8\xff\xdb\x00\x43\x00" + b"\x01" * 64
        + b"\xff\xc0\x00\x0b\x08" + struct.pack(">HH", height, width) + b"\x01\x01\x11\x00"
        + b"\xff\xc4\x00\x26\x00" + table + b"\x10" + table
        + b"\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00"
        + bytes(blocks // 4) + (bytes([(1 << fill) - 1]) if fill else b"") + b"\xff\xd9"
    )


def encode(data):
    return base64.b64encode(data).decode("ascii")


def test_sequence_and_closed_subscriptions():
    preview = Preview()
    capture = Mock(return_value=encode(jpeg()))
    assert preview.frame("a", 1, capture) == {"frame": {"sequence": 1, "jpeg": capture.return_value}}
    assert preview.frame("a", 1, capture)["frame"]["sequence"] == 2
    assert not preview.unsubscribe("b", 1)
    assert preview.frame("b", 1, capture) == {"frame": None}
    assert preview.unsubscribe("a", 1)
    assert not preview.unsubscribe("a", 1)
    assert preview.frame("a", 1, capture) == {"frame": None}
    assert preview.unsubscribe("b", 3)  # unsubscribe arrived before first frame
    assert preview.frame("a", 2, capture) == {"frame": None}
    assert preview.frame("b", 3, capture) == {"frame": None}
    assert capture.call_count == 2
    assert preview.frame("b", 4, capture)["frame"]["sequence"] == 3
    preview.clear("a")
    assert not preview.unsubscribe("a", 2)
    assert preview.frame("b", 4, capture)["frame"]["sequence"] == 4


@pytest.mark.parametrize("action", ["clear", "unsubscribe", "replace"])
def test_late_capture_is_discarded(action):
    preview = Preview()
    started, release = Event(), Event()
    capture = Mock(return_value=encode(jpeg(16)))

    def delayed():
        started.set()
        assert release.wait(5)
        return encode(jpeg())

    with ThreadPoolExecutor(max_workers=1) as executor:
        result = executor.submit(preview.frame, "a", 1, delayed)
        try:
            assert started.wait(5)
            assert preview.frame("a", 1, capture) == {"frame": None}
            if action == "clear":
                preview.clear("a")
            elif action == "unsubscribe":
                assert preview.unsubscribe("a", 1)
            else:
                assert preview.frame("a", 2, capture) == {"frame": None}
            capture.assert_not_called()
            assert Preview().frame("b", 1, capture)["frame"]["jpeg"] == capture.return_value
        finally:
            release.set()
        assert result.result() == {"frame": None}
    assert preview.frame("a", 1, capture) == {"frame": None}
    capture.assert_called_once()
    assert preview.frame("a", 2, capture)["frame"]["jpeg"] == capture.return_value


def test_invalid_subscription_never_captures_or_advances():
    preview = Preview()
    capture = Mock(return_value=encode(jpeg()))
    for invalid in (True, -1, 0, None, "2", 2.0):
        assert preview.frame("a", invalid, capture) == {"frame": None}
        assert not preview.unsubscribe("a", invalid)
    capture.assert_not_called()
    assert preview.frame("a", 1, capture)["frame"]


def test_reject_bad_images_and_recover():
    preview = Preview()
    good = jpeg()
    for invalid in (None, "!", "한글", encode(b"\xff\xd8\xff\xd9"), encode(good + good),
                    encode(good[:-3] + b"\xff\xd9"), encode(good[:4] + b"\xff\xff" + good[6:]),
                    encode(jpeg(0)), encode(jpeg(1921)), encode(jpeg(1, 1081))):
        assert preview.frame("a", 1, lambda: invalid) == {"frame": None}
    with pytest.raises(OSError):
        preview.frame("a", 1, Mock(side_effect=OSError))
    assert preview.frame("a", 1, lambda: encode(jpeg(1920, 1080)))["frame"]["sequence"] == 1


def test_decoded_limit_even_when_base64_lengths_match():
    # Legal JPEG comment segments fill the space before SOF.
    image = jpeg()
    space = 1_048_576 - len(image)
    count, extra = divmod(space, 16)
    comments = (b"\xff\xfe" + struct.pack(">H", count - 2) + bytes(count - 4)) * 15

    def padded(n):
        tail = b"\xff\xfe" + struct.pack(">H", n - 2) + bytes(n - 4)
        return encode(image[:2] + comments + tail + image[2:])

    valid, oversized = padded(count + extra), padded(count + extra + 1)
    assert len(valid) == len(oversized)
    preview = Preview()
    assert preview.frame("a", 1, lambda: valid)["frame"]["jpeg"] == valid
    assert preview.frame("a", 1, lambda: oversized) == {"frame": None}
