#!/usr/bin/env python3
import csv
import json
import re
from pathlib import Path

RESULTS = Path("/home/yunni/khan_sosp/results.csv")
LOCAL_PINNED = Path("/home/yunni/khan_sosp/serverless-benchmarks/out/local-pinned")

BENCH_ORDER = ["110", "120", "130", "210", "220", "311", "411", "501", "502", "503", "504"]

def extract_payload(cmd: str):
    cmd = cmd.replace("\\-d", "-d")
    patterns = [
        r"-d\s+'(.*?)'",
        r'-d\s+"(.*?)"',
        r"--data(?:-raw)?\s+'(.*?)'",
        r'--data(?:-raw)?\s+"(.*?)"',
    ]
    for pat in patterns:
        m = re.search(pat, cmd)
        if m:
            return m.group(1)
    return None

def load_payloads():
    payloads = {}
    with RESULTS.open(newline="") as f:
        r = csv.DictReader(f)
        for row in r:
            name = (row.get("workload name") or "").strip()
            if not name:
                continue
            code = name.split(".", 1)[0]
            if code == "010":
                continue
            if code == "011":
                code = "110"
            cmd = row.get("curl cmd") or row.get("curl 명령어") or ""
            payload = extract_payload(cmd)
            if payload:
                payloads[code] = payload
    return payloads

def load_urls():
    urls = {}
    for f in LOCAL_PINNED.glob("*.json"):
        name = f.stem  # e.g., 110_dynamic-html
        code = name.split("_", 1)[0]
        try:
            data = json.loads(f.read_text())
        except Exception:
            continue
        url = data.get("functions", [{}])[0].get("url")
        if code and url:
            urls[code] = url
    return urls

def main():
    payloads = load_payloads()
    urls = load_urls()

    for code in BENCH_ORDER:
        if code not in payloads or code not in urls:
            continue
        print(f"# {code}")
        print(f"curl -X POST \"http://{urls[code]}\" -H 'Content-Type: application/json' -d '{payloads[code]}'")
        print()

if __name__ == "__main__":
    main()
