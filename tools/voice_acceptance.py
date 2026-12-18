"""Score manually annotated EXTERNAL recordings. Never infer audible output from packet timestamps."""
import argparse
import csv
import json
import math
import statistics
from collections import defaultdict
from pathlib import Path

fields = ("build", "device", "network", "direction", "start", "sample", "recording",
          "source_end_ms", "speaker_start_ms", "third_end_ms", "audible_order",
          "language_ok", "meaning_ok", "terms_ok", "clean_audio")

def score(rows):
    groups = defaultdict(dict)
    for n, row in enumerate(rows, 2):
        key = tuple(row.get(f, "").strip() for f in fields[:5])
        if not all(key) or key[-1] not in {"cold", "warm"}:
            raise ValueError(f"row {n}: incomplete group or start must be cold/warm")
        group = groups[key]
        sample = row["sample"].strip()
        if not sample or sample in group:
            raise ValueError(f"row {n}: sample missing or repeated within group")
        flags = []
        if not row["recording"].strip():
            flags.append("no_external_recording")
        def time(name):
            raw = row[name].strip()
            if not raw:
                flags.append("missing_" + name)
                return None
            v = float(raw)
            if v < 0 or not math.isfinite(v):
                raise ValueError(f"row {n}: invalid {name}")
            return v
        end, audible = time("source_end_ms"), time("speaker_start_ms")
        if row["third_end_ms"].strip() or key[3].endswith("-3"):
            third = time("third_end_ms")
            if third is not None and (end is None or third <= end or audible is None or audible >= third):
                flags.append("first_not_before_third")
            expected = "123"
        else:
            expected = "1"
        if row["audible_order"].strip() != expected:
            flags.append("order_or_count")
        for f in fields[-4:]:
            if row[f].strip() != "1":
                flags.append(f)
        delay = audible - end if audible is not None and end is not None else None
        group[sample] = (delay, flags)

    def metrics(values):
        values = sorted(values)
        return ({"p50_ms": statistics.median(values), "p95_ms": values[math.ceil(.95 * len(values))-1]}
                if values else {"p50_ms": None, "p95_ms": None})

    report = []
    for key, group in groups.items():
        failures = {s:e for s, (_,e) in group.items() if e}
        summary = metrics([t for t, e in group.values() if t is not None and not e])
        passed = (len(group) >= 20 and not failures and summary["p50_ms"] <= 1500 and summary["p95_ms"] <= 3000)
        result = dict(zip(fields[:5], key))
        result.update(summary, samples=len(group), valid=len(group)-len(failures),
                      failures=failures, group_pass=passed)
        if key[0] != "32":
            baseline = groups.get(("32", *key[1:]), {})
            paired = [v - baseline[s][0] for s, (v,e) in group.items()
                      if not e and s in baseline and not baseline[s][1]]
            result["paired_build32_count"] = len(paired)
            result["paired_delta_median_ms"] = statistics.median(paired) if paired else None
            result["complete_comparison"] = len(paired) == len(group) == len(baseline) and len(paired) >= 20
        report.append(result)
    return report

if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("csv", type=Path)
    cli.add_argument("--template", action="store_true")
    args = cli.parse_args()
    if args.template:
        with args.csv.open("x", newline="", encoding="utf-8-sig") as f:
            csv.writer(f).writerow(fields)
    else:
        with args.csv.open(encoding="utf-8-sig", newline="") as f:
            reader = csv.DictReader(f)
            if tuple(reader.fieldnames or []) != fields:
                cli.error("columns differ from the template")
            result = score(reader)
            print(json.dumps(result, indent=2, ensure_ascii=False))
            if not result or not all(g["group_pass"] for g in result):
                raise SystemExit(1)
