#!/usr/bin/env bash
# Run 22 parallel, per-container latency loops pinned to a single CPU core.

set -u

RESULTS_CSV="${RESULTS_CSV:-/home/yunni/khan_sosp/results.csv}"
OUT_JSON_DIR="${OUT_JSON_DIR:-/home/yunni/khan_sosp/serverless-benchmarks/out/local-pinned}"
OUT_BASE="${OUT_BASE:-/home/yunni/khan_sosp/parallel_results_$(date +%Y%m%d_%H%M%S)}"
ITERATIONS="${ITERATIONS:-100}"
CPU_CORE="${CPU_CORE:-30}"

mkdir -p "$OUT_BASE"

if command -v taskset >/dev/null 2>&1; then
  taskset -cp "$CPU_CORE" $$ >/dev/null 2>&1 || {
    echo "WARN: failed to pin script to core ${CPU_CORE} (permission?)" >&2
  }
else
  echo "WARN: taskset not found; cannot pin to core ${CPU_CORE}" >&2
fi

payloads_tsv="${OUT_BASE}/payloads.tsv"
python3 - "$RESULTS_CSV" "$payloads_tsv" <<'PY'
import csv, re, sys
src, dst = sys.argv[1], sys.argv[2]
bench_map = {}
with open(src, newline="") as f:
    r = csv.DictReader(f)
    for row in r:
        name = row.get("workload name", "").strip()
        if not name:
            continue
        bench = name.split(".")[0]
        if bench == "010":
            continue
        if bench == "011":
            bench = "110"
        cmd = row.get("curl cmd", "")
        if not cmd:
            cmd = row.get("curl 명령어", "")
        cmd = cmd.replace("\\-d", "-d")
        m = re.search(r"-d\s+'(.*)'", cmd)
        if not m:
            m = re.search(r'-d\s+"(.*)"', cmd)
        if not m:
            m = re.search(r"--data(?:-raw)?\s+'(.*)'", cmd)
        if not m:
            m = re.search(r'--data(?:-raw)?\s+"(.*)"', cmd)
        if not m:
            continue
        payload = m.group(1)
        bench_map[bench] = payload

with open(dst, "w") as out:
    for bench in sorted(bench_map.keys()):
        out.write(f"{bench}\\t{bench_map[bench]}\\n")
PY

declare -A PAYLOADS
while IFS=$'\t' read -r bench payload; do
  PAYLOADS["$bench"]="$payload"
done < "$payloads_tsv"

bench_list=(110 120 130 210 220 311 411 501 502 503 504)

find_url() {
  local bench="$1"
  local replica="$2"
  shopt -s nullglob
  local files=( "${OUT_JSON_DIR}/${bench}_"*"_c${replica}.json" )
  shopt -u nullglob
  if [ "${#files[@]}" -eq 0 ]; then
    return 1
  fi
  jq -r '.functions[0].url' "${files[0]}"
}

run_one() {
  local bench="$1"
  local replica="$2"
  local url="$3"
  local payload="$4"
  local out="${OUT_BASE}/${bench}_c${replica}.csv"

  echo "bench,replica,iter,latency_sec,http_code" > "$out"
  for i in $(seq 1 "$ITERATIONS"); do
    local res time code
    res=$(curl -s -o /dev/null -w '%{time_total},%{http_code}' \
      -X POST "http://${url}" \
      -H 'Content-Type: application/json' \
      -d "$payload" || echo "nan,000")
    time="${res%,*}"
    code="${res#*,}"
    echo "${bench},c${replica},${i},${time},${code}" >> "$out"
  done
}

pids=()
for bench in "${bench_list[@]}"; do
  payload="${PAYLOADS[$bench]:-}"
  if [ -z "$payload" ]; then
    echo "WARN: no payload found for bench ${bench} in ${RESULTS_CSV}" >&2
    continue
  fi
  for replica in 1 2; do
    url="$(find_url "$bench" "$replica")" || {
      echo "WARN: no URL found for ${bench} replica ${replica}" >&2
      continue
    }
    run_one "$bench" "$replica" "$url" "$payload" &
    pids+=( "$!" )
  done
done

for pid in "${pids[@]}"; do
  wait "$pid"
done

all_csv="${OUT_BASE}/all_latencies.csv"
cat "${OUT_BASE}/"*_c*.csv > "$all_csv"

avg_csv="${OUT_BASE}/averages.csv"
awk -F, '
NR==1 {next}
{
  key=$1 "," $2
  if ($5=="200") {
    sum[key]+=$4
    cnt[key]+=1
  } else {
    err[key]+=1
  }
}
END {
  print "bench,replica,avg_latency_sec,count_200,error_count"
  for (k in sum) {
    avg = (cnt[k] > 0) ? sum[k] / cnt[k] : "nan"
    printf "%s,%.6f,%d,%d\n", k, avg, cnt[k]+0, err[k]+0
  }
}
' "$all_csv" | sort > "$avg_csv"

echo "DONE: ${all_csv}"
echo "DONE: ${avg_csv}"
