#!/usr/bin/env python3
"""Verify SeBS local benchmark containers are pinned to the expected CPU sets."""

from __future__ import annotations

import argparse
import csv
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, List

CGROUP_CPUSET_ROOT = Path("/sys/fs/cgroup/cpuset/docker")


@dataclass
class VerificationRow:
    benchmark: str
    instance_id: str
    expected_cpuset: str
    actual_cpuset: str
    running: bool
    valid_url: bool
    url: str
    source: Path
    process_count: int
    match: bool
    note: str


def parse_cpuset(spec: str) -> set[int]:
    cpus: set[int] = set()
    spec = spec.strip()
    if not spec:
        return cpus

    for chunk in spec.split(","):
        chunk = chunk.strip()
        if not chunk:
            continue
        if "-" in chunk:
            start_str, end_str = chunk.split("-", 1)
            start = int(start_str)
            end = int(end_str)
            cpus.update(range(start, end + 1))
        else:
            cpus.add(int(chunk))
    return cpus


def cpuset_matches(expected: str, actual: str) -> bool:
    if not expected or not actual:
        return False
    try:
        return parse_cpuset(expected) == parse_cpuset(actual)
    except ValueError:
        return expected.strip() == actual.strip()


def load_outputs(root: Path) -> list[dict]:
    outputs: list[dict] = []
    for path in sorted(root.glob("*.json")):
        try:
            with path.open("r", encoding="utf-8") as handle:
                data = json.load(handle)
            function = data["functions"][0]
            outputs.append(
                {
                    "benchmark": function["benchmark"],
                    "instance_id": function["instance_id"],
                    "expected_cpuset": str(function.get("cpuset_cpus") or ""),
                    "url": str(function.get("url") or ""),
                    "source": path,
                }
            )
        except (OSError, KeyError, IndexError, json.JSONDecodeError):
            continue
    return sorted(outputs, key=lambda item: item["benchmark"])


def verify_output(output: dict) -> VerificationRow:
    instance_id = output["instance_id"]
    cgroup_dir = CGROUP_CPUSET_ROOT / instance_id
    cpuset_path = cgroup_dir / "cpuset.cpus"
    procs_path = cgroup_dir / "cgroup.procs"

    actual_cpuset = ""
    if cpuset_path.exists():
        actual_cpuset = cpuset_path.read_text(encoding="utf-8").strip()

    process_count = 0
    if procs_path.exists():
        process_count = len(procs_path.read_text(encoding="utf-8").split())

    running = cgroup_dir.exists() and process_count > 0
    valid_url = bool(output["url"] and not output["url"].startswith(":"))
    match = running and cpuset_matches(output["expected_cpuset"], actual_cpuset)

    if not cgroup_dir.exists():
        note = "cgroup not found; container is not running"
    elif process_count == 0:
        note = "cgroup exists but has no processes"
    elif not output["expected_cpuset"]:
        note = "no expected cpuset recorded in the SeBS output"
    elif not actual_cpuset:
        note = "cpuset.cpus is empty"
    elif not match:
        note = "expected and actual cpuset differ"
    elif not valid_url:
        note = "container is pinned correctly, but the recorded URL is invalid"
    else:
        note = "ok"

    return VerificationRow(
        benchmark=output["benchmark"],
        instance_id=instance_id,
        expected_cpuset=output["expected_cpuset"],
        actual_cpuset=actual_cpuset,
        running=running,
        valid_url=valid_url,
        url=output["url"],
        source=output["source"],
        process_count=process_count,
        match=match,
        note=note,
    )


def write_csv(rows: Iterable[VerificationRow], output_csv: Path) -> None:
    output_csv.parent.mkdir(parents=True, exist_ok=True)
    with output_csv.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "benchmark",
                "instance_id",
                "expected_cpuset",
                "actual_cpuset",
                "running",
                "process_count",
                "valid_url",
                "match",
                "url",
                "source",
                "note",
            ]
        )
        for row in rows:
            writer.writerow(
                [
                    row.benchmark,
                    row.instance_id,
                    row.expected_cpuset,
                    row.actual_cpuset,
                    str(row.running).lower(),
                    row.process_count,
                    str(row.valid_url).lower(),
                    str(row.match).lower(),
                    row.url,
                    row.source,
                    row.note,
                ]
            )


def print_report(rows: list[VerificationRow]) -> None:
    header = (
        "BENCHMARK\tEXPECTED\tACTUAL\tRUNNING\tPROCS\tURL_OK\tMATCH\tNOTE"
    )
    print(header)
    for row in rows:
        print(
            "\t".join(
                [
                    row.benchmark,
                    row.expected_cpuset or "-",
                    row.actual_cpuset or "-",
                    "yes" if row.running else "no",
                    str(row.process_count),
                    "yes" if row.valid_url else "no",
                    "yes" if row.match else "no",
                    row.note,
                ]
            )
        )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        default="out/local-pinned",
        type=Path,
        help="Directory containing SeBS local output JSON files.",
    )
    parser.add_argument(
        "--output-csv",
        type=Path,
        default=Path("out/local-pinned/reports/cpuset_verification.csv"),
        help="Where to write the verification CSV report.",
    )
    parser.add_argument(
        "--running-only",
        action="store_true",
        help="Print and export only rows for currently running containers.",
    )
    parser.add_argument(
        "--fail-on-stale",
        action="store_true",
        help="Return a non-zero exit code if any JSON entry points to a missing container.",
    )
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    outputs = load_outputs(args.root)
    if not outputs:
        print(f"No benchmark JSON files found under {args.root}", file=sys.stderr)
        return 1

    rows = [verify_output(output) for output in outputs]
    visible_rows = [row for row in rows if row.running] if args.running_only else rows
    if not visible_rows:
        print("No matching rows to report.", file=sys.stderr)
        return 1

    print_report(visible_rows)
    write_csv(visible_rows, args.output_csv)
    print(f"\nCSV report written to {args.output_csv}")

    running_rows = [row for row in rows if row.running]
    mismatched_running = [row for row in running_rows if not row.match]
    stale_rows = [row for row in rows if not row.running]

    if args.fail_on_stale and stale_rows:
        return 1
    if mismatched_running:
        return 1
    if not running_rows:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
