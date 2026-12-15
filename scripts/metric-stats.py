#!/usr/bin/env python3
"""Calibration aid: how each metric's values spread across boards.

    scripts/metric-stats.py --ref <reports of hand-routed boards...> [--other <reports...>] [--rubric <file>]

For every metric it prints, per set, how many objects were measured, the share at the
best value, percentiles of the measured values and the mean score the rubric gave them.
Then it lists each board's quality and category scores. Reports are copperbench JSON.

With --rubric, the saved metric values are scored again with that rubric's curves, power
mean and floor, so a change of curves can be tried without assessing the boards again.
Changes to metric definitions or parameters still need a new assess run.
"""
import argparse
import json
import math
from collections import defaultdict

PERCENTILES = (50, 75, 90, 95, 99)


def load(paths):
    reports = []
    for path in paths:
        with open(path) as f:
            reports.append((path, json.load(f)))
    return reports


def percentile(values, p):
    if not values:
        return float("nan")
    values = sorted(values)
    k = (len(values) - 1) * p / 100
    lo, hi = math.floor(k), math.ceil(k)
    return values[lo] + (values[hi] - values[lo]) * (k - lo)


def curve(anchors, x):
    if x <= anchors[0][0]:
        return anchors[0][1]
    for (x0, y0), (x1, y1) in zip(anchors, anchors[1:]):
        if x <= x1:
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
    return anchors[-1][1]


def power_mean(items, p, floor):
    items = [(s, w) for s, w in items if w > 0]
    total = sum(w for _, w in items)
    if not total:
        return None
    return (sum(w * max(s, floor) ** p for s, w in items) / total) ** (1 / p)


def rescore(report, rubric):
    """Re-score a report's metric values with a rubric; returns (quality, {category: score})."""
    p, floor = rubric["power_mean_p"], rubric["floor"]
    categories = {c["id"]: c for c in rubric["categories"]}
    for o in report.get("objects", []):
        spec = {m["id"]: m for m in categories[o["category"]]["metrics"]}
        items = []
        for m in o["metrics"]:
            if m.get("score") is None:
                continue
            m["score"] = curve(spec[m["id"]]["curve"], m["value"])
            items.append((m["score"], spec[m["id"]].get("weight", 1)))
        o["score"] = power_mean(items, p, floor)
    by_category = defaultdict(list)
    for o in report.get("objects", []):
        if o["score"] is not None:
            by_category[o["category"]].append((o["score"], o.get("weight", 1)))
    scores = {c: power_mean(items, p, floor) for c, items in by_category.items()}
    quality = power_mean([(s, categories[c]["weight"]) for c, s in scores.items() if s is not None], p, floor)
    for c in report.get("categories", []):
        c["score"] = round(scores[c["id"]], 2) if scores.get(c["id"]) is not None else None
    report.setdefault("score", {})["quality"] = round(quality, 2) if quality is not None else None
    return report


def metric_values(reports):
    out = defaultdict(lambda: {"values": [], "scores": []})
    for _, r in reports:
        for o in r.get("objects", []):
            for m in o["metrics"]:
                key = (o["category"], m["id"])
                if m.get("score") is None:
                    continue
                out[key]["values"].append(m["value"])
                out[key]["scores"].append(m["score"])
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ref", nargs="+", required=True, help="reports of the reference (hand-routed) boards")
    parser.add_argument("--other", nargs="*", default=[], help="reports to compare against the reference")
    parser.add_argument("--rubric", help="score the saved metric values again with this rubric file")
    args = parser.parse_args()
    sets = [("ref", load(args.ref))] + ([("other", load(args.other))] if args.other else [])
    if args.rubric:
        with open(args.rubric) as f:
            rubric = json.load(f)
        for _, reports in sets:
            for _, r in reports:
                rescore(r, rubric)

    stats = {name: metric_values(reports) for name, reports in sets}
    keys = sorted({k for s in stats.values() for k in s})
    header = f"{'metric':34}{'set':6}{'n':>6}{'best%':>7}" + "".join(f"{'p' + str(p):>8}" for p in PERCENTILES) + f"{'max':>8}{'score':>7}"
    print(header)
    for key in keys:
        for name, s in stats.items():
            v = s[key]["values"]
            if not v:
                continue
            best = min(v) if key[1] != "detour" else 1.0
            at_best = sum(1 for x in v if abs(x - best) < 1e-9) / len(v)
            row = f"{key[0] + '.' + key[1]:34}{name:6}{len(v):6}{at_best * 100:7.0f}"
            row += "".join(f"{percentile(v, p):8.3f}" for p in PERCENTILES)
            row += f"{max(v):8.3f}{sum(s[key]['scores']) / len(v):7.2f}"
            print(row)
    print()
    print(f"{'board':38}{'set':6}{'quality':>8}{'strict':>8}{'partial':>8}  categories" + ("  (re-scored: strict and partial are the saved values)" if args.rubric else ""))
    for name, reports in sets:
        for path, r in reports:
            s = r.get("score") or {}
            cats = "  ".join(f"{c['id']} {c['score']}" for c in r.get("categories", []) if c.get("score") is not None)
            board = r["input"]["name"]
            by_mode = s.get("by_mode", {})
            print(f"{board[:37]:38}{name:6}{s.get('quality')!s:>8}{by_mode.get('strict')!s:>8}{by_mode.get('partial')!s:>8}  {cats}")


if __name__ == "__main__":
    main()
