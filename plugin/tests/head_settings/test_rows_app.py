"""설정 줄: 맥 앱 항목. key와 값의 모양은 계약 6절 **맥 앱 설정**의 표에서, 화면 이름은 맥 앱 소스에서 읽어 견준다."""

from __future__ import annotations

import re

import pytest

from harness import REPO_ROOT, async_test
from hejo_app.head.types import Refused
from hejo_app.head_settings.row import UNKNOWN, At, Ctx
from hejo_app.head_settings.rows_app import ROWS, SCREENS

BY_KEY = {row.key: row for row in ROWS}
MAC_ONLY = {"app.server_add", "app.server_switch", "app.server_remove", "app.logout", "app.update"}
ANCHORS = REPO_ROOT / "apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsAnchor.swift"

BOOL = ([True, False], [1, 0, None, "true"])
SERVER = (["https://example.com", "http://127.0.0.1:9119", "https://example.com:8443/", "http://[::1]:9119"],
          ["example.com", "ftp://example.com", "https://user@example.com", "https://user:pw@example.com", "https://example.com/path",
           "https://example.com?q=1", "https://example.com#a", "https://exa mple.com", "https://exa\nmple.com", "https://", "", None, 1])
# key → (받는 값들, 거절하는 값들)
VALUES = {
    "app.body_size": ([12, 13.5, 15, 17], [12.0, 14, True, "15", None]),
    "app.send_key": (["enter", "commandEnter"], ["Enter", None, 1]),
    "app.send_mode": (["queue", "steer"], ["stop", None]),
    "app.tool_display": (["detailed", "summary", "off"], [False, "on", None]),
    "app.message_buttons": BOOL,
    "app.notify_kinds": ([[], ["approval"], ["approval", "question", "completed", "failed"]],
                         ["approval", ["other"], [1], [["approval"]], None]),
    "app.notify_display": (["system", "petBubble"], ["bubble", None]),
    "app.notify_sound": BOOL,
    "app.pet_name": (["호", "가" * 20], ["", "  ", "가" * 21, 3, None]),
    "app.pet_size": ([25, 100, 200], [24, 201, 100.0, True, "100", None]),
    "app.pet_position": ([None], [{"x": 1, "y": 2}, 0, False, "기본"]),
    "app.pet_bubble": BOOL,
    "app.pet_reply": BOOL,
    "app.three_tap": BOOL,
    "app.control_room_box": BOOL,
    "app.control_room_click": (["chat", "memory"], ["none", None]),
    "app.theme": (["system", "light", "dark"], ["Dark", None, ["dark"]]),
    "app.reduce_motion": (["followSystem", "alwaysOn"], [True, "off", None]),
    "app.menu_bar": BOOL,
    "app.hot_key": BOOL,
    "app.hot_key_combo": (["control+option+H", "command+0", "control+option+shift+command+Space"],
                          ["H", "control", "control+", "control+control+H", "control+HH", "control+F1", "shift+H", "fn+H",
                           "control+A+B", "", None, 4]),
    "app.login_item": BOOL,
    "app.auto_update": BOOL,
    "app.voice_greeting": BOOL,
    "app.voice_keeps": BOOL,
    "app.voice_idle_minutes": ([1, 3, 5, 10], [True, 1.0, 2, "5", None]),
    "app.server_add": SERVER,
    "app.server_switch": SERVER,
    "app.server_remove": SERVER,
    "app.logout": ([True], [False, 1, None, "true"]),
    "app.update": ([True], [False, 1, None, "true"]),
}


class App:
    """맥이 보고한 값의 대역."""

    def __init__(self, value):
        self.value = lambda key: (key, value)


def contract_keys() -> set[str]:
    text = (REPO_ROOT / "docs/api-contract.md").read_text(encoding="utf-8")
    table = text.split("| `key` | 값 |\n", 1)[1].split("\n\n", 1)[0]
    return {key for line in table.splitlines() for key in re.findall(r"`(app\.\w+)`", line.split("|")[1])}


async def parse(key, value):
    return await BY_KEY[key].parse(None, At(), value)


def test_keys_are_the_contract_table():
    assert set(BY_KEY) == contract_keys() == set(VALUES)
    assert all(row.area == "app" and row.write is None and not row.needs for row in ROWS)


@pytest.mark.parametrize("key", sorted(VALUES))
@async_test
async def test_values(key):
    row = BY_KEY[key]
    accepted, rejected = VALUES[key]
    for value in accepted:
        parsed = await parse(key, value)
        assert parsed == value and type(parsed) is type(value)
        assert row.show(parsed) not in ("", "알 수 없음")
    for value in rejected:
        with pytest.raises(Refused, match="[가-힣]"):
            await parse(key, value)
    assert row.show(UNKNOWN) == "알 수 없음" and isinstance(row.show(None), str)
    choices = await row.choices(None, At())
    assert isinstance(choices, str) or choices == accepted


@async_test
async def test_values_are_normalized():
    assert await parse("app.hot_key_combo", "Option + control+h") == "control+option+H"
    assert await parse("app.hot_key_combo", "command+shift+space") == "shift+command+Space"
    assert await parse("app.notify_kinds", ["failed", "approval", "failed"]) == ["approval", "failed"]
    assert await parse("app.pet_name", "  우리   호 ") == "우리 호"
    assert await parse("app.server_add", " https://example.com ") == "https://example.com"


def test_labels_match_the_app():
    show = {key: row.show for key, row in BY_KEY.items()}
    assert show["app.body_size"](12.0) == "작게 12"  # 맥은 실수로 보고할 수 있다
    assert show["app.notify_kinds"](["approval", "failed"]) == "허락 대기, 실패"
    assert show["app.notify_kinds"]([]) == "알리지 않음"
    assert show["app.hot_key_combo"]("control+option+H") == "⌃⌥H"
    assert show["app.pet_position"](None) == "기본 자리" != show["app.pet_position"]({"x": 1, "y": 2})
    assert show["app.pet_size"](80) == "80%"
    assert show["app.server_switch"]("https://example.com:8443") == "https://example.com:8443"


@async_test
async def test_cards_and_reading():
    ctx = Ctx(service=None, app=App("값"))
    for key, row in BY_KEY.items():
        only = key in MAC_ONLY
        assert (row.mac_only, row.card(UNKNOWN, VALUES[key][0][0]), row.undo(UNKNOWN, VALUES[key][0][0])) == (only, only, not only), key
        assert await row.read(ctx, At()) == (UNKNOWN if only else (key, "값"))
        assert bool(row.note(UNKNOWN, True)) == only
    assert "다시 로그인" in BY_KEY["app.logout"].note(UNKNOWN, True)
    assert "앱이 다시 켜" in BY_KEY["app.update"].note(UNKNOWN, True)


def test_screens_are_settings_anchors():
    source = ANCHORS.read_text(encoding="utf-8").split("var tab:", 1)[0]
    cases = {name.strip() for line in re.findall(r"^    case (.+)$", source, re.MULTILINE) for name in line.split(",")}
    assert set(SCREENS) <= cases
    assert all(place.startswith("설정 > ") for _, place in SCREENS.values())
