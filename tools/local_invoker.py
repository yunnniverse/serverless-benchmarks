#!/usr/bin/env python3
"""Utility for listing and invoking SeBS local benchmark containers."""

from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, List


@dataclass
class BenchmarkEndpoint:
    benchmark: str
    url: str
    cpuset_cpus: str | None
    payload: dict
    source: Path

    @property
    def http_url(self) -> str:
        if not self.url or self.url.startswith(":"):
            raise ValueError(
                f"{self.benchmark} has an invalid URL '{self.url}' in {self.source}"
            )
        return f"http://{self.url}"


def load_endpoint(path: Path) -> BenchmarkEndpoint:
    with path.open("r") as f:
        config = json.load(f)

    function = config["functions"][0]
    payload = config["inputs"][0]
    return BenchmarkEndpoint(
        benchmark=function["benchmark"],
        url=function["url"],
        cpuset_cpus=function.get("cpuset_cpus"),
        payload=payload,
        source=path,
    )


def load_endpoints(root: Path) -> List[BenchmarkEndpoint]:
    endpoints: List[BenchmarkEndpoint] = []
    for path in sorted(root.glob("*.json")):
        try:
            endpoints.append(load_endpoint(path))
        except (KeyError, IndexError, json.JSONDecodeError):
            continue
    return sorted(endpoints, key=lambda item: item.benchmark)


def print_list(endpoints: Iterable[BenchmarkEndpoint]) -> int:
    print("BENCHMARK\tCPUSET\tURL\tSOURCE")
    count = 0
    for endpoint in endpoints:
        url = endpoint.url or "<missing>"
        cpuset = endpoint.cpuset_cpus or "-"
        print(f"{endpoint.benchmark}\t{cpuset}\t{url}\t{endpoint.source}")
        count += 1
    return count


def find_endpoint(endpoints: Iterable[BenchmarkEndpoint], benchmark: str) -> BenchmarkEndpoint:
    for endpoint in endpoints:
        if endpoint.benchmark == benchmark:
            return endpoint
    raise KeyError(f"Benchmark '{benchmark}' not found")


def invoke(endpoint: BenchmarkEndpoint, timeout: float, show_payload: bool) -> int:
    payload = json.dumps(endpoint.payload).encode("utf-8")
    request = urllib.request.Request(
        endpoint.http_url,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    if show_payload:
        print(f"# payload for {endpoint.benchmark}")
        print(json.dumps(endpoint.payload, indent=2, sort_keys=True))

    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = response.read().decode("utf-8")
            print(body)
            return 0
    except urllib.error.HTTPError as exc:
        print(f"HTTP error while invoking {endpoint.benchmark}: {exc}", file=sys.stderr)
        if exc.fp is not None:
            print(exc.fp.read().decode("utf-8"), file=sys.stderr)
        return 1
    except urllib.error.URLError as exc:
        print(f"Request error while invoking {endpoint.benchmark}: {exc}", file=sys.stderr)
        return 1
    except ValueError as exc:
        print(exc, file=sys.stderr)
        return 1


def invoke_all(endpoints: Iterable[BenchmarkEndpoint], timeout: float, show_payload: bool) -> int:
    exit_code = 0
    for endpoint in endpoints:
        print(f"## {endpoint.benchmark} -> {endpoint.url}")
        ret = invoke(endpoint, timeout=timeout, show_payload=show_payload)
        if ret != 0:
            exit_code = ret
        print()
    return exit_code


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        default="out/local-pinned",
        type=Path,
        help="Directory containing SeBS local output JSON files.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("list", help="List benchmark endpoints.")

    invoke_parser = subparsers.add_parser("invoke", help="Invoke one benchmark.")
    invoke_parser.add_argument("benchmark", help="Benchmark name, e.g. 210.thumbnailer")
    invoke_parser.add_argument(
        "--timeout", default=60.0, type=float, help="HTTP timeout in seconds."
    )
    invoke_parser.add_argument(
        "--show-payload", action="store_true", help="Print the JSON payload before invoking."
    )

    invoke_all_parser = subparsers.add_parser("invoke-all", help="Invoke every benchmark.")
    invoke_all_parser.add_argument(
        "--timeout", default=60.0, type=float, help="HTTP timeout in seconds."
    )
    invoke_all_parser.add_argument(
        "--show-payload", action="store_true", help="Print each JSON payload before invoking."
    )

    show_parser = subparsers.add_parser("show", help="Show endpoint metadata for one benchmark.")
    show_parser.add_argument("benchmark", help="Benchmark name, e.g. 210.thumbnailer")

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    endpoints = load_endpoints(args.root)
    if not endpoints:
        print(f"No benchmark JSON files found under {args.root}", file=sys.stderr)
        return 1

    if args.command == "list":
        print_list(endpoints)
        return 0

    if args.command == "show":
        try:
            endpoint = find_endpoint(endpoints, args.benchmark)
        except KeyError as exc:
            print(exc, file=sys.stderr)
            return 1
        print(
            json.dumps(
                {
                    "benchmark": endpoint.benchmark,
                    "url": endpoint.url,
                    "cpuset_cpus": endpoint.cpuset_cpus,
                    "payload": endpoint.payload,
                    "source": str(endpoint.source),
                },
                indent=2,
                sort_keys=True,
            )
        )
        return 0

    if args.command == "invoke":
        try:
            endpoint = find_endpoint(endpoints, args.benchmark)
        except KeyError as exc:
            print(exc, file=sys.stderr)
            return 1
        return invoke(endpoint, timeout=args.timeout, show_payload=args.show_payload)

    if args.command == "invoke-all":
        return invoke_all(endpoints, timeout=args.timeout, show_payload=args.show_payload)

    parser.error(f"Unknown command {args.command}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
