"""관제실 그림 묶음의 형식 검사. 원본과의 화질 비교는 scripts/webapp/build_office.py --check가 한다(맥과 그림 도구가 필요하다).

맥 앱의 원본이 바뀌었는데 묶음을 다시 만들지 않으면 여기서 실패한다: uv run scripts/webapp/build_office.py
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
PET = ROOT / "apps" / "macos" / "HejoApp" / "Sources" / "HejoApp" / "Resources" / "Pet"
OFFICE = ROOT / "plugin" / "dashboard" / "webapp" / "office"
FRONT = "phone-hunt-fx"
COUNTS = {"phone": 20, "work": 16, "glasses": 16, "sleep": 24, "scroll-music": 10, "scroll-heart": 10, "phone-drop": 72, "look": 32,
          "phone-hunt": 213, FRONT: 213}
CELLS = 27 * 20


def names(folder: Path, pattern: str = "*") -> set[str]:
    return {path.relative_to(folder).as_posix() for path in folder.rglob(pattern) if path.is_file() and path.name != ".DS_Store"}


def lossless_webp_size(data: bytes) -> tuple[int, int]:
    """무손실 WebP(VP8L) 머리의 너비와 높이. 손실 형식이면 실패한다."""
    assert data[:4] == b"RIFF" and data[8:16] == b"WEBPVP8L" and data[20] == 0x2F
    assert int.from_bytes(data[4:8], "little") + 8 == len(data), "파일이 잘렸다"
    bits = int.from_bytes(data[21:25], "little")
    return (bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1


def test_the_bundle_was_made_from_the_current_mac_pictures():
    notice = json.loads((OFFICE / "NOTICE.json").read_text(encoding="utf-8"))
    current = {name: hashlib.sha256((PET / name).read_bytes()).hexdigest()
               for name in {"LICENSE"} | {f"{folder}/{name}" for folder in ("Office", "Daylight") for name in names(PET / folder)}}
    recorded = notice["sources"]
    assert sorted(name for name in recorded.keys() | current.keys() if recorded.get(name) != current.get(name)) == []
    assert "All rights reserved" in notice["notice"] and "Resources/Pet/LICENSE" in notice["notice"]


def test_the_folder_has_every_motion_and_nothing_else():
    daylight = names(PET / "Daylight", "*.png")
    assert daylight
    assert names(OFFICE) == {"NOTICE.json", *(f"daylight/{name}" for name in daylight),
                             *(f"{motion}.{kind}" for motion in COUNTS for kind in ("webp", "json"))}


def test_daylight_pictures_are_the_mac_files():
    assert [name for name in names(PET / "Daylight", "*.png")
            if (OFFICE / "daylight" / name).read_bytes() != (PET / "Daylight" / name).read_bytes()] == []


@pytest.mark.parametrize("motion", COUNTS)
def test_the_index_matches_the_pictures(motion):
    data = json.loads((OFFICE / f"{motion}.json").read_text(encoding="utf-8"))
    frames = data.pop("frames")
    assert data == {"version": 1, "size": [432, 309], "tile": 16, "grid": [27, 20], "columns": 64}
    assert len(frames) == COUNTS[motion] == len([name for name in names(PET / "Office") if name.rpartition("-")[0] == motion])

    lowest = -CELLS if motion == FRONT else 0  # 투명해진 칸 -(칸+1)은 앞층에만 있다
    tiles = 0
    for number, changed in enumerate(frames):
        assert all(type(cell) is int and lowest <= cell < CELLS for cell in changed), f"컷 {number}: 없는 칸"
        cells = [cell if cell >= 0 else -cell - 1 for cell in changed]
        assert cells == sorted(set(cells)), f"컷 {number}: 칸이 겹치거나 차례가 다르다"
        tiles += sum(cell >= 0 for cell in changed)
        if number == 0:
            assert cells == list(range(CELLS)), "첫 컷은 모든 칸을 그린다"
    width, height = lossless_webp_size((OFFICE / f"{motion}.webp").read_bytes())
    assert (width, height) == (64 * 16, -(-tiles // 64) * 16)
    assert max(width, height) <= 4096


def test_the_download_stays_within_the_limits():
    size = {name: (OFFICE / name).stat().st_size for name in names(OFFICE)}
    assert sum(size.values()) <= 5_500_000
    assert sum(bytes_ for name, bytes_ in size.items() if name.startswith(("phone.", "daylight/"))) <= 500_000
