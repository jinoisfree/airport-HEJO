"""Bound the window encoder's JPEG and check its structure before forwarding."""

import base64
import re
import struct

_MAX_BYTES = 1_048_576
_MAX_BASE64 = ((_MAX_BYTES + 2) // 3) * 4
_MAX_WIDTH, _MAX_HEIGHT = 1920, 1080
# In entropy data, stuffed FF bytes and restart markers do not end a scan.
_SCAN_END = re.compile(rb"\xff[^\x00\xd0-\xd7]")


def valid_jpeg(value: str | None) -> bool:
    if not isinstance(value, str) or len(value) > _MAX_BASE64:
        return False
    try:
        data = base64.b64decode(value, validate=True)
    except ValueError:
        return False
    if len(data) > _MAX_BYTES or not data.startswith(b"\xff\xd8"):
        return False

    pos = 2
    components = set()
    quantization = huffman = scanned = False
    while pos + 2 <= len(data):
        if data[pos] != 0xFF:
            return False
        marker = data[pos + 1]
        pos += 2
        if marker == 0xD9:  # EOI, no trailing data or second image
            return scanned and pos == len(data)
        if pos + 2 > len(data):
            return False
        size = struct.unpack_from(">H", data, pos)[0]
        end = pos + size
        if size < 2 or end > len(data):
            return False
        if marker in (0xC0, 0xC2):  # baseline or progressive SOF
            if components or size < 8:
                return False
            bits, height, width, count = struct.unpack_from(">BHHB", data, pos + 2)
            if (bits != 8 or not 0 < width <= _MAX_WIDTH or not 0 < height <= _MAX_HEIGHT
                    or count not in (1, 3, 4) or size != 8 + 3 * count):
                return False
            components = set(data[pos + 8:end:3])
            if len(components) != count:
                return False
        elif marker == 0xDB:  # DQT
            if size < 67:
                return False
            quantization = True
        elif marker == 0xC4:  # DHT
            if size < 20:
                return False
            huffman = True
        elif marker == 0xDA:  # SOS
            if not (quantization and huffman and components) or size < 8:
                return False
            count = data[pos + 2]
            ids = set(data[pos + 3:end - 3:2])
            if not count or size != 6 + 2 * count or len(ids) != count or not ids <= components:
                return False
            next_marker = _SCAN_END.search(data, end)
            if not next_marker or next_marker.start() == end:
                return False
            scanned = True
            end = next_marker.start()
        elif not (0xE0 <= marker <= 0xEF or marker in (0xDD, 0xFE)):
            return False
        pos = end
    return False
