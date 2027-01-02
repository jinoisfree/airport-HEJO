#!/usr/bin/env python3
"""window-perf.sh 로그를 수락 기준 T19 방식으로 판정한다.

python3 -IB scripts/perf/judge_window.py --base base-run[123].log --recheck base-run[456].log --cand cand-run[456].log

--base는 오차를 고정한 기준 회차, --recheck는 후보와 번갈아 잰 기준 회차다. 재측정 중앙값이 m±d를 벗어난 지표는 미판정이다.
지표마다 기준 회차 값의 중앙값 m, d = max(최대 절대 편차, 계측 해상도)를 구하고 후보 회차 중앙값과 비교한다.
병목(입력 지연, 조각 갱신 구간의 CPU·메모리)은 후보 < m-d, 나머지는 후보 <= m+d.
회차가 3 미만이거나 표본이 빠졌거나 가려진 기록이 있으면 미판정이다.
stream은 구간 전후에 맨 아래였다는 N19BOTTOM 줄이 없는 회차가 있어도 미판정이다.
같은 로그 파일을 두 번 넣으면 거부한다.
"""
import argparse
import json
import os
from statistics import median

SEGMENTS = ("scroll", "ime", "stream", "switch")
# 지표와 계측 해상도. 조각·전환 지연은 1ms 간격으로 확인한다.
METRICS = {"median_ms": 0.1, "p95_ms": 0.1, "max_ms": 0.1, "cpu_process_ms": 1.0, "cpu_main_ms": 1.0, "rss_max_mib": 1.0}
BOTTLENECK = {("ime", name) for name in ("median_ms", "p95_ms", "max_ms")} | {
    ("stream", name) for name in ("cpu_process_ms", "cpu_main_ms", "rss_max_mib")}


def rounds(paths, build):
    result = []
    for path in paths:
        rows = {}
        bottom = False
        with open(path, encoding="utf-8", errors="replace") as log:
            for line in log:
                if line.startswith("N19PERF "):
                    row = json.loads(line[len("N19PERF "):])
                    if row["segment"] in rows or row["build"] != build:
                        raise SystemExit(f"{path}: 구간이 겹치거나 빌드 표시가 다르다")
                    rows[row["segment"]] = row
                elif line.startswith("N19BOTTOM "):
                    check = json.loads(line[len("N19BOTTOM "):])
                    bottom = (check["build"] == build and check["segment"] == "stream"
                              and max(check["before_pt"], check["after_pt"]) <= check["tolerance_pt"])
        if "stream" in rows:
            rows["stream"]["bottom"] = bottom
        result.append(rows)
    return result


def complete(runs, segment):
    return len(runs) >= 3 and all(
        segment in run and run[segment]["samples"] == run[segment]["expected"] and run[segment]["visible"]
        and run[segment].get("bottom", segment != "stream") for run in runs)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", nargs="+", required=True)
    parser.add_argument("--recheck", nargs="+", required=True)
    parser.add_argument("--cand", nargs="+", required=True)
    args = parser.parse_args()
    paths = [os.path.realpath(path) for path in args.base + args.recheck + args.cand]
    if len(set(paths)) != len(paths):
        raise SystemExit("같은 로그 파일을 두 번 넣었다")
    base, cand = rounds(args.base, "baseline"), rounds(args.cand, "candidate")
    again = rounds(args.recheck, "baseline")
    failed = False
    for segment in SEGMENTS:
        if not all(complete(runs, segment) for runs in (base, again, cand)):
            print(f"{segment}: 미판정(회차·표본·창 표시·맨 아래 확인 부족)")
            failed = True
            continue
        for name, resolution in METRICS.items():
            if name.endswith("_ms") and not name.startswith("cpu") and segment in ("stream", "switch"):
                resolution = 1.0
            values = [run[segment][name] for run in base]
            m = median(values)
            d = max(max(abs(value - m) for value in values), resolution)
            c = median(run[segment][name] for run in cand)
            if abs(median(run[segment][name] for run in again) - m) > d:
                ok, verdict = False, "미판정(재측정 기준 이탈)"
            elif (segment, name) in BOTTLENECK:
                ok, verdict = c < m - d, ("개선" if c < m - d else "개선 미입증")
            else:
                ok, verdict = c <= m + d, ("통과" if c <= m + d else "악화")
            failed = failed or not ok
            print(f"{segment} {name}: 기준 m={m:.3f} d={d:.3f} 후보={c:.3f} {verdict}")
    raise SystemExit(1 if failed else 0)


if __name__ == "__main__":
    main()
