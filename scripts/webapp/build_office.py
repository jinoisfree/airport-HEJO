# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy==2.5.5", "pillow==13.0.0"]
# ///
"""맥 앱의 관제실 그림(동작 9가지 413컷, 앞층 213컷, 낮밤)을 웹앱의 `office/` 묶음으로 만들고 확인한다.

  uv run scripts/webapp/build_office.py                            만들기(office/를 통째로 새로 쓴다)
  uv run scripts/webapp/build_office.py --check [--report 파일]    묶음으로 모든 컷을 되살려 원본과 비교

필요한 것: macOS(`sips`로 HEIC를 푼다), `uv`(위의 numpy·pillow를 따로 받는다), 만들 때만 `cwebp`(1.6.0으로 확인,
`brew install webp`). 플러그인과 평소 시험(`plugin/tests/test_webapp_office.py`)은 이 도구들을 쓰지 않는다.

원본은 읽기만 한다. 컷마다 지금 화면에 보이는 칸(16px)과 달라진 칸만 차례대로 `<동작>.webp`에 놓고, 칸 번호를
`<동작>.json`의 `frames`에 적는다. 앞층에서 투명해진 칸은 `-(칸+1)`이고 그림을 쓰지 않는다. 컷 번호는 0부터다.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
PET = ROOT / "apps/macos/HejoApp/Sources/HejoApp/Resources/Pet"
OFFICE = ROOT / "plugin/dashboard/webapp/office"

FRONT = "phone-hunt-fx"
# 오래 걸리는 것부터 나눠 맡긴다.
COUNTS = {"phone-hunt": 213, FRONT: 213, "phone-drop": 72, "look": 32, "sleep": 24, "phone": 20, "work": 16, "glasses": 16,
          "scroll-music": 10, "scroll-heart": 10}
WIDTH, HEIGHT, TILE, COLUMNS = 432, 309, 16, 64
GRID = (WIDTH // TILE, -(-HEIGHT // TILE))
CELLS = GRID[0] * GRID[1]
HEAD = {"version": 1, "size": [WIDTH, HEIGHT], "tile": TILE, "grid": list(GRID), "columns": COLUMNS}
THRESHOLD = 10  # 바탕에서 한 채널이라도 이보다 크게 달라진 칸만 바꾼다. 앞층은 0이다.

MAX_CELL, MAX_PIXEL = 4, 16  # 칸 평균 차이, 픽셀 한 채널 차이(0~255). 앞층은 둘 다 0이다.
MAX_SIDE = 4096
MAX_BYTES, MAX_FIRST_BYTES = 5_500_000, 500_000  # 전체, 첫 화면 뒤에 바로 받는 phone+낮밤
PROCESSES = 3
LISTED = 20  # 동작마다 적는 어긋난 칸 수

NOTICE = ("관제실의 펫 그림과 낮밤 그림은 저작권으로 보호된다. All rights reserved. 저작권자의 서면 허락 없이 사용·복제·수정·배포할 수 없다. "
          "저작권자와 전문은 저장소의 apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/LICENSE에 있다.")


def split(picture: np.ndarray) -> np.ndarray:
    """그림(높이, 너비, 채널)을 왼쪽 위부터 차례로 센 칸(번호, 16, 16, 채널)으로 나눈다."""
    rows, columns, channels = picture.shape[0] // TILE, picture.shape[1] // TILE, picture.shape[2]
    return picture.reshape(rows, TILE, columns, TILE, channels).swapaxes(1, 2).reshape(-1, TILE, TILE, channels)


def join(tiles: np.ndarray, columns: int) -> np.ndarray:
    rows, channels = len(tiles) // columns, tiles.shape[3]
    return tiles.reshape(rows, columns, TILE, TILE, channels).swapaxes(1, 2).reshape(rows * TILE, columns * TILE, channels)


def originals(motion: str) -> list[Path]:
    digits, suffix = (3 if COUNTS[motion] >= 100 else 2), ("png" if motion == FRONT else "heic")
    return [PET / "Office" / f"{motion}-{number:0{digits}}.{suffix}" for number in range(1, COUNTS[motion] + 1)]


def read_originals(motion: str, temp: Path):
    """컷마다 원본을 칸으로 나눠 낸다. 309줄 아래의 남는 11줄은 마지막 줄을 되풀이한다(화면에는 보이지 않는다)."""
    paths = originals(motion)
    if motion != FRONT:
        subprocess.run(["sips", "-s", "format", "png", *map(str, paths), "--out", str(temp)], check=True, capture_output=True)
        paths = [temp / f"{path.stem}.png" for path in paths]
    for path in paths:
        with Image.open(path) as image:
            if image.size != (WIDTH, HEIGHT):
                raise SystemExit(f"{path.stem}: 그림 크기가 {WIDTH}×{HEIGHT}이 아니다")
            picture = np.asarray(image.convert("RGBA" if motion == FRONT else "RGB"))
        if motion == FRONT:  # 완전히 투명한 픽셀에 남은 색은 보이지 않으므로 다른 칸으로 치지 않는다
            picture = np.where(picture[..., 3:] == 0, 0, picture).astype(np.uint8)
        yield split(np.pad(picture, ((0, GRID[1] * TILE - HEIGHT), (0, 0), (0, 0)), mode="edge"))


def build(job: tuple[str, Path]) -> None:
    motion, out = job
    limit = 0 if motion == FRONT else THRESHOLD
    frames, tiles, shown = [], [], None
    with tempfile.TemporaryDirectory() as folder:
        temp = Path(folder)
        for cells in read_originals(motion, temp):
            if shown is None:
                shown, changed = cells.copy(), np.arange(CELLS)
            else:  # 앞 컷이 아니라 지금 화면에 보이는 칸과 비교해야 버린 차이가 쌓이지 않는다
                changed = np.flatnonzero((np.abs(cells.astype(np.int16) - shown) > limit).any((1, 2, 3)))
                shown[changed] = cells[changed]
            clear = ~cells[changed][..., 3].any((1, 2)) if motion == FRONT else np.zeros(len(changed), bool)
            frames.append([int(-(cell + 1) if empty else cell) for cell, empty in zip(changed, clear)])
            tiles.append(cells[changed[~clear]])
        packed = np.concatenate(tiles)
        packed = np.concatenate([packed, np.zeros((-len(packed) % COLUMNS, *packed.shape[1:]), np.uint8)])
        Image.fromarray(join(packed, COLUMNS)).save(temp / "sheet.png", compress_level=1)
        options = ["-lossless", "-exact"] if motion == FRONT else ["-near_lossless", "60"]
        subprocess.run(["cwebp", "-quiet", *options, str(temp / "sheet.png"), "-o", str(out / f"{motion}.webp")], check=True)
    (out / f"{motion}.json").write_text(json.dumps({**HEAD, "frames": frames}, separators=(",", ":")) + "\n", encoding="utf-8")


def source_hashes() -> dict[str, str]:
    paths = [PET / "LICENSE", *(PET / "Daylight").glob("*.png"), *(path for motion in COUNTS for path in originals(motion))]
    return {path.relative_to(PET).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(paths)}


def build_all() -> None:
    if not shutil.which("cwebp"):
        raise SystemExit("cwebp가 없다(brew install webp)")
    version = subprocess.run(["cwebp", "-version"], check=True, capture_output=True, text=True).stdout.split()[0]
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "office"
        (out / "daylight").mkdir(parents=True)
        with ProcessPoolExecutor(PROCESSES) as pool:
            list(pool.map(build, [(motion, out) for motion in COUNTS]))
        for path in (PET / "Daylight").glob("*.png"):
            shutil.copyfile(path, out / "daylight" / path.name)
        notice = {"notice": NOTICE, "cwebp": version, "sources": source_hashes()}
        (out / "NOTICE.json").write_text(json.dumps(notice, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
        shutil.rmtree(OFFICE, ignore_errors=True)
        shutil.copytree(out, OFFICE)


def tables(frames: list[list[int]]) -> tuple[np.ndarray, int]:
    """재생기처럼 컷마다 "칸 → 묶음의 몇 번째 그림" 표를 만든다. 비었으면 -1이다."""
    table, used, result = np.full(CELLS, -1), 0, []
    for number, changed in enumerate(frames):
        for cell in changed:
            if not -CELLS <= cell < CELLS:
                raise ValueError(f"컷 {number}: 없는 칸 {cell}")
            if cell < 0:
                table[-cell - 1] = -1
            else:
                table[cell] = used
                used += 1
        result.append(table.copy())
    return np.array(result), used


def difference(shown: np.ndarray, source: np.ndarray, front: bool) -> tuple[np.ndarray, np.ndarray]:
    """칸(16×16)마다 평균 차이와 가장 큰 차이. 앞층은 화면에 섞이는 값(알파를 곱한 색)과 알파로 잰다."""
    shown, source = shown.astype(np.int32), source.astype(np.int32)
    if front:
        shown, source = (np.concatenate([v[..., :3] * v[..., 3:], v[..., 3:] * 255], 3) for v in (shown, source))
    gap = np.abs(shown - source) / (255 if front else 1)
    return gap.mean((1, 2, 3)), gap.max((1, 2, 3))


def check(motion: str) -> dict:
    front = motion == FRONT
    image_path, json_path = OFFICE / f"{motion}.webp", OFFICE / f"{motion}.json"
    row = {"motion": motion, "frames": 0, "image_bytes": 0, "json_bytes": 0, "problems": [], "bad_cells": 0}
    try:
        row |= {"image_bytes": image_path.stat().st_size, "json_bytes": json_path.stat().st_size}
        data = json.loads(json_path.read_text(encoding="utf-8"))
        with Image.open(image_path) as image:
            sheet = np.asarray(image.convert("RGBA" if front else "RGB"))
        if {key: value for key, value in data.items() if key != "frames"} != HEAD:
            raise ValueError("JSON 머리가 형식과 다르다")
        table, used = tables(data["frames"])
        size = [COLUMNS * TILE, -(-used // COLUMNS) * TILE]
        row |= {"frames": len(table), "tiles": used, "sheet": [sheet.shape[1], sheet.shape[0]]}
        if len(table) != COUNTS[motion]:
            raise ValueError(f"컷이 {len(table)}개다({COUNTS[motion]}개여야 한다)")
        if row["sheet"] != size or max(size) > MAX_SIDE:
            raise ValueError(f"묶음 그림이 {row['sheet']}이다({size}이고 한 변이 {MAX_SIDE} 이하여야 한다)")
    except (OSError, ValueError, KeyError, TypeError) as error:
        return row | {"problems": [str(error).replace(f"{ROOT}/", "")]}

    tiles = split(sheet)
    tiles = np.concatenate([tiles, np.zeros((1, *tiles.shape[1:]), np.uint8)])  # 표의 -1은 이 빈 칸을 고른다
    max_cell, max_pixel = (0, 0) if front else (MAX_CELL, MAX_PIXEL)
    worst_cell, worst_pixel = {"mean": -1.0}, {"difference": -1.0}
    with tempfile.TemporaryDirectory() as folder:
        for frame, (path, cells) in enumerate(zip(originals(motion), read_originals(motion, Path(folder)), strict=True)):
            mean, pixel = difference(tiles[table[frame]], cells, front)
            where = lambda cell: {"frame": frame, "cell": int(cell), "source": path.name}
            if mean.max() > worst_cell["mean"]:
                worst_cell = {"mean": float(mean.max()), **where(mean.argmax())}
            if pixel.max() > worst_pixel["difference"]:
                worst_pixel = {"difference": float(pixel.max()), **where(pixel.argmax())}
            bad = np.flatnonzero((mean > max_cell) | (pixel > max_pixel))
            row["bad_cells"] += len(bad)
            row["problems"] += [f"컷 {frame}({path.name}) 칸 {cell}: 칸 평균 {mean[cell]:.3f}, 픽셀 {pixel[cell]:.3f}"
                                for cell in bad[:LISTED - len(row["problems"])]]
    return row | {"worst_cell": worst_cell, "worst_pixel": worst_pixel}


def check_folder() -> list[str]:
    """그림 비교 밖의 것: 원본 해시, 낮밤 그림, 남는 파일."""
    problems = []
    try:
        notice = json.loads((OFFICE / "NOTICE.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        notice = {}
    if notice.get("notice") != NOTICE:
        problems.append("NOTICE.json: 저작권 표시가 없거나 다르다")
    recorded, current = notice.get("sources", {}), source_hashes()
    changed = sorted(name for name in recorded.keys() | current.keys() if recorded.get(name) != current.get(name))
    if changed:
        problems.append(f"NOTICE.json: 묶음을 만든 뒤 원본 {len(changed)}개가 바뀌었다({', '.join(changed[:LISTED])})")
    daylight = {path.name: path.read_bytes() for path in (PET / "Daylight").glob("*.png")}
    problems += [f"daylight/{name}: 맥 원본과 다르다" for name, data in sorted(daylight.items())
                 if not (OFFICE / "daylight" / name).is_file() or (OFFICE / "daylight" / name).read_bytes() != data]
    expected = {"NOTICE.json", *(f"daylight/{name}" for name in daylight), *(f"{motion}.{kind}" for motion in COUNTS for kind in ("webp", "json"))}
    present = {path.relative_to(OFFICE).as_posix() for path in OFFICE.rglob("*") if path.is_file()}
    return problems + [f"{name}: 묶음에 없는 파일이다" for name in sorted(present - expected)]


def check_all(report: Path | None) -> int:
    with ProcessPoolExecutor(PROCESSES) as pool:
        rows = sorted(pool.map(check, COUNTS), key=lambda row: row["motion"])
    problems = check_folder()
    size = lambda paths: sum(path.stat().st_size for path in paths if path.is_file())
    total, first = size(OFFICE.rglob("*")), size([*OFFICE.glob("phone.*"), *(OFFICE / "daylight").glob("*")])
    if total > MAX_BYTES:
        problems.append(f"전체 {total:,}바이트가 한도 {MAX_BYTES:,}를 넘는다")
    if first > MAX_FIRST_BYTES:
        problems.append(f"phone+낮밤 {first:,}바이트가 한도 {MAX_FIRST_BYTES:,}를 넘는다")
    passed = not problems and not any(row["problems"] for row in rows)

    for row in rows:
        worst = (f"칸 평균 {row['worst_cell']['mean']:.3f}(컷 {row['worst_cell']['frame']} 칸 {row['worst_cell']['cell']}), "
                 f"픽셀 {row['worst_pixel']['difference']:.0f}(컷 {row['worst_pixel']['frame']} 칸 {row['worst_pixel']['cell']})"
                 if "worst_cell" in row else "비교하지 못함")
        print(f"{'FAIL' if row['problems'] else 'PASS'} {row['motion']}: {row['frames']}컷, 그림 {row['image_bytes']:,} + JSON {row['json_bytes']:,}바이트, 최대 {worst}")
        for line in row["problems"]:
            print(f"     {line}")
        if row["bad_cells"] > LISTED:
            print(f"     … 어긋난 칸은 모두 {row['bad_cells']}개")
    for line in problems:
        print(f"FAIL {line}")
    print(f"{'PASS' if passed else 'FAIL'} 전체 {sum(row['frames'] for row in rows)}컷, {total:,}바이트, phone+낮밤 {first:,}바이트")
    if report:
        limits = {"cell_mean": MAX_CELL, "pixel": MAX_PIXEL, "front": 0, "bytes": MAX_BYTES, "first_bytes": MAX_FIRST_BYTES}
        result = {"passed": passed, "limits": limits, "frames": sum(row["frames"] for row in rows), "bytes": total,
                  "first_bytes": first, "problems": problems, "motions": rows}
        report.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    return 0 if passed else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="관제실 그림 묶음 만들기와 확인")
    parser.add_argument("--check", action="store_true", help="묶음으로 모든 컷을 되살려 원본과 비교한다")
    parser.add_argument("--report", type=Path, help="확인 결과를 남길 JSON 파일(--check와 함께)")
    options = parser.parse_args()
    if options.report and not options.check:
        parser.error("--report는 --check와 함께 쓴다")
    if options.check:
        sys.exit(check_all(options.report))
    build_all()
