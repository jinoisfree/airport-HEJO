"""관제실 그림 형식의 계획 단계 측정(제품 코드가 아니다. 제품용은 OFA의 build_office.py가 새로 만든다).

  uv run --no-project --with pillow --with numpy python measure_office.py <맥 앱의 Resources/Pet/Office> <결과.json>

원본은 읽기만 한다. sips로 푼 원본에서 바뀐 16px 칸을 뽑아 묶고, 묶음만으로 모든 컷을 차례로 되살려 원본과 비교한다.
"""
import io, json, re, subprocess, sys, tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
import numpy as np
from PIL import Image

B, COLS, THRESHOLD = 16, 64, 10
MOTIONS = ["phone", "work", "glasses", "sleep", "scroll-music", "scroll-heart", "phone-drop", "look", "phone-hunt"]


def cells(a):
    return a.reshape(a.shape[0] // B, B, a.shape[1] // B, B, -1)


def encode(sheet, how, folder):
    if how == "png256":
        im = Image.fromarray(sheet).quantize(256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
        b = io.BytesIO(); im.save(b, "PNG", optimize=True)
        return b.tell(), np.asarray(im.convert("RGB"))
    src, out = folder / "a.png", folder / "a.webp"
    Image.fromarray(sheet).save(src)
    options = ["-near_lossless", "60"] if how == "near_lossless60" else ["-lossless", "-exact"]
    subprocess.run(["cwebp", "-quiet", *options, str(src), "-o", str(out)], check=True)
    return out.stat().st_size, np.asarray(Image.open(out).convert("RGBA" if sheet.shape[2] == 4 else "RGB"))


def measure(job):
    source, motion, how = job
    fx = motion.endswith("-fx")
    limit = 0 if fx else THRESHOLD
    files = sorted(p for p in Path(source).iterdir() if re.fullmatch(re.escape(motion) + r"-\d+\.(heic|png)", p.name))
    with tempfile.TemporaryDirectory() as temp:
        temp = Path(temp)
        if not fx:
            subprocess.run(["sips", "-s", "format", "png", *map(str, files), "--out", str(temp)], check=True, capture_output=True)
        frames = []
        for p in files:
            a = np.asarray(Image.open(p if fx else temp / (p.stem + ".png")).convert("RGBA" if fx else "RGB"))
            size = a.shape[1], a.shape[0]
            a = np.pad(a, ((0, -a.shape[0] % B), (0, -a.shape[1] % B), (0, 0)), mode="edge")
            frames.append(np.where(a[..., 3:] == 0, 0, a) if fx else a)
        shown, tiles, plan = None, [], []
        for a in frames:
            c = cells(a.astype(int))
            changed = np.ones((c.shape[0], c.shape[2]), bool) if shown is None else (np.abs(c - shown).max(4) > limit).any((1, 3))
            shown = c.copy() if shown is None else shown
            row = []
            for y, x in zip(*np.nonzero(changed)):  # 앞 컷이 아니라 지금 화면에 보이는 칸과 비교한다
                shown[y, :, x] = c[y, :, x]
                clear = fx and not c[y, :, x, :, 3].any()
                row.append((int(y), int(x), -1 if clear else len(tiles)))
                if not clear:
                    tiles.append(c[y, :, x].astype("uint8"))
            plan.append(row)
        sheet = np.zeros((-(-len(tiles) // COLS) * B, COLS * B, 4 if fx else 3), "uint8")
        for i, t in enumerate(tiles):
            y, x = divmod(i, COLS); sheet[y * B:y * B + B, x * B:x * B + B] = t
        size_bytes, decoded = encode(sheet, how, temp)
    index = json.dumps([[-(y * (frames[0].shape[1] // B) + x + 1) if i < 0 else y * (frames[0].shape[1] // B) + x for y, x, i in r] for r in plan], separators=(",", ":"))
    screen = np.zeros_like(frames[0])
    worst_cell, worst_pixel = (-1.0, None), (-1.0, None)
    for n, (a, row) in enumerate(zip(frames, plan)):
        for y, x, i in row:
            q, s = divmod(max(i, 0), COLS)
            screen[y * B:y * B + B, x * B:x * B + B] = 0 if i < 0 else decoded[q * B:q * B + B, s * B:s * B + B]
        if fx:  # 화면에 실제로 섞이는 값(알파를 곱한 색)과 알파
            p, q = (v[..., :3] * (v[..., 3:] / 255.0) for v in (screen, a))
            e = np.concatenate([np.abs(p - q), np.abs(screen[..., 3:].astype(float) - a[..., 3:])], 2)
        else:
            e = np.abs(screen.astype(float) - a)
        mean = cells(e).mean((1, 3, 4)); y, x = np.unravel_index(mean.argmax(), mean.shape)
        if mean.max() > worst_cell[0]: worst_cell = (float(mean.max()), [n, int(y), int(x)])
        if e.max() > worst_pixel[0]: worst_pixel = (float(e.max()), [n])
    return dict(motion=motion, how=how, frames=len(frames), size=size, tiles=len(tiles), sheet=[sheet.shape[1], sheet.shape[0]],
                image_bytes=size_bytes, index_bytes=len(index), worst_cell_mean=round(worst_cell[0], 3), worst_cell_at_frame_row_column=worst_cell[1],
                worst_pixel=round(worst_pixel[0], 3), worst_pixel_at_frame=worst_pixel[1])


if __name__ == "__main__":
    source, result = sys.argv[1:3]
    jobs = [(source, m, how) for how in ("near_lossless60", "png256") for m in MOTIONS] + [(source, "phone-hunt-fx", "lossless")]
    with ProcessPoolExecutor(8) as pool:
        rows = list(pool.map(measure, sorted(jobs, key=lambda j: "hunt" not in j[1])))
    total = lambda how: dict(frames=sum(r["frames"] for r in rows if r["how"] == how), image_bytes=sum(r["image_bytes"] for r in rows if r["how"] == how),
                             index_bytes=sum(r["index_bytes"] for r in rows if r["how"] == how),
                             worst_cell_mean=max(r["worst_cell_mean"] for r in rows if r["how"] == how), worst_pixel=max(r["worst_pixel"] for r in rows if r["how"] == how))
    out = dict(cwebp=subprocess.run(["cwebp", "-version"], capture_output=True, text=True).stdout.split()[0], tile=B, threshold=THRESHOLD,
               totals={h: total(h) for h in ("near_lossless60", "png256", "lossless")}, rows=sorted(rows, key=lambda r: (r["how"], r["motion"])))
    Path(result).write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(out["totals"], indent=1))
