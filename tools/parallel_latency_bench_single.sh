#!/usr/bin/env bash
# Run 11 benchmarks in parallel, each sending N sequential requests.

set -u

ROOT=/home/yunni/khan_sosp/serverless-benchmarks
RESULTS_CSV="${RESULTS_CSV:-$ROOT/results.csv}"
OUT_JSON_DIR="${OUT_JSON_DIR:-$ROOT/out/local-pinned}"
OUT_BASE="${OUT_BASE:-/home/yunni/khan_sosp/parallel_results_$(date +%Y%m%d_%H%M%S)}"
ITERATIONS="${ITERATIONS:-100}"
CPU_CORE="${CPU_CORE:-30}"

if [ ! -f "$RESULTS_CSV" ]; then
  ALT="/home/yunni/khan_sosp/results.csv"
  if [ -f "$ALT" ]; then
    RESULTS_CSV="$ALT"
  else
    echo "ERROR: results.csv not found at $RESULTS_CSV or $ALT" >&2
    exit 1
  fi
fi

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
        m = re.search(r"-d\s+'(.*?)'", cmd)
        if not m:
            m = re.search(r'-d\s+"(.*?)"', cmd)
        if not m:
            m = re.search(r"--data(?:-raw)?\s+'(.*?)'", cmd)
        if not m:
            m = re.search(r'--data(?:-raw)?\s+"(.*?)"', cmd)
        if not m:
            continue
        payload = m.group(1)
        bench_map[bench] = payload

with open(dst, "w") as out:
    for bench in sorted(bench_map.keys()):
        out.write(f"{bench}\t{bench_map[bench]}\n")
PY

declare -A PAYLOADS
while IFS=$'\t' read -r bench payload; do
  PAYLOADS["$bench"]="$payload"
done < "$payloads_tsv"

bench_list=(110 120 130 210 220 311 411 501 502 503 504)

find_url() {
  local bench="$1"
  local f=""
  local safe="${bench//./_}"
  if [ -f "${OUT_JSON_DIR}/${safe}.json" ]; then
    f="${OUT_JSON_DIR}/${safe}.json"
  else
    shopt -s nullglob
    local files=( "${OUT_JSON_DIR}/${bench}_"*.json )
    shopt -u nullglob
    if [ "${#files[@]}" -eq 0 ]; then
      return 1
    fi
    f="${files[0]}"
  fi
  jq -r '.functions[0].url' "$f"
}

url_log="${OUT_BASE}/urls.tsv"
payload_log="${OUT_BASE}/payloads_used.tsv"
curl_log="${OUT_BASE}/curl_commands.txt"
echo -e "bench\turl" > "$url_log"
echo -e "bench\tpayload" > "$payload_log"
echo -n "" > "$curl_log"

run_one() {
  local bench="$1"
  local url="$2"
  local payload="$3"
  local out="${OUT_BASE}/${bench}.csv"

  echo "bench,iter,latency_sec,http_code" > "$out"
  for i in $(seq 1 "$ITERATIONS"); do
    local res time code
    res=$(curl -s -o /dev/null -w '%{time_total},%{http_code}' \
      -X POST "http://${url}" \
      -H 'Content-Type: application/json' \
      -d "$payload" || echo "nan,000")
    time="${res%,*}"
    code="${res#*,}"
    echo "${bench},${i},${time},${code}" >> "$out"
  done
}

pids=()
for bench in "${bench_list[@]}"; do
  payload="${PAYLOADS[$bench]:-}"
  if [ -z "$payload" ]; then
    echo "WARN: no payload found for bench ${bench} in ${RESULTS_CSV}" >&2
    continue
  fi
  url="$(find_url "$bench")" || {
    echo "WARN: no URL found for ${bench} in ${OUT_JSON_DIR}" >&2
    continue
  }
  echo "BENCH ${bench} -> http://${url}"
  echo "PAYLOAD ${bench} -> ${payload}"
  echo "CURL ${bench} -> curl -X POST \"http://${url}\" -H 'Content-Type: application/json' -d '${payload}'"
  echo -e "${bench}\t${url}" >> "$url_log"
  echo -e "${bench}\t${payload}" >> "$payload_log"
  echo "curl -X POST \"http://${url}\" -H 'Content-Type: application/json' -d '${payload}'" >> "$curl_log"
  run_one "$bench" "$url" "$payload" &
  pids+=( "$!" )
done

for pid in "${pids[@]}"; do
  wait "$pid"
done

all_csv="${OUT_BASE}/all_latencies.csv"
cat "${OUT_BASE}/"*.csv > "$all_csv"

avg_csv="${OUT_BASE}/averages.csv"
awk -F, '
NR==1 {next}
{
  key=$1
  if ($4=="200") {
    sum[key]+=$3
    cnt[key]+=1
  } else {
    err[key]+=1
  }
}
END {
  print "bench,avg_latency_sec,count_200,error_count"
  for (k in sum) {
    avg = (cnt[k] > 0) ? sum[k] / cnt[k] : "nan"
    printf "%s,%.6f,%d,%d\n", k, avg, cnt[k]+0, err[k]+0
  }
}
' "$all_csv" | sort > "$avg_csv"

echo "DONE: ${all_csv}"
echo "DONE: ${avg_csv}"
