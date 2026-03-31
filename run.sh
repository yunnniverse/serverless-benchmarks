#!/usr/bin/env bash
set -euo pipefail

ROOT="${SEBS_ROOT:-$HOME/khan_sosp/serverless-benchmarks}"
SEBS_BIN="${SEBS_BIN:-$ROOT/.venv310/bin/sebs}"
CFG="${SEBS_CONFIG:-$ROOT/configs/local_deployment.json}"
OUT="${OUT_DIR:-$ROOT/out/local-pinned}"
SIZE="${SEBS_SIZE:-test}"
LANG="${SEBS_LANG:-python}"
LANG_VER="${SEBS_LANG_VER:-3.10}"
ARCH="${SEBS_ARCH:-x64}"

if [ ! -x "$SEBS_BIN" ]; then
  echo "ERROR: sebs not found at $SEBS_BIN"
  exit 1
fi

if [ ! -f "$CFG" ]; then
  echo "WARN: config not found at $CFG, falling back to $ROOT/configs/example.json"
  CFG="$ROOT/configs/example.json"
fi

SUDO=""
if ! docker info >/dev/null 2>&1; then
  SUDO="sudo -E"
fi

usage() {
  cat <<USAGE
Usage:
  $0 stop
  $0 start <n110> <n130> <n210> <n220> <n311> <n411> <n501> <n502> <n503> <n504>

Notes:
  - Sum of all counts must be <= 31.
  - Containers are pinned to cores 1..31 in benchmark order.
  - Size profile defaults to 'test' (override with SEBS_SIZE env).
USAGE
}

clear_cache() {
  local bench="$1"
  local cfg="$ROOT/cache/$bench/config.json"
  if [ -f "$cfg" ]; then
    local tmp
    tmp=$(mktemp)
    jq '(.local.python.functions) = {}' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
  fi
  if [ "$bench" = "311.compression" ]; then
    rm -rf "$ROOT/cache/$bench/local/$LANG/$LANG_VER/$ARCH/package" || true
  fi
}

stop_all() {
  if [ -d "$OUT" ]; then
    for j in "$OUT"/*.json; do
      [ -e "$j" ] || continue
      $SUDO "$SEBS_BIN" local stop "$j" || true
      ids=$(jq -r '.functions[].instance_id // empty' "$j" 2>/dev/null || true)
      for cid in $ids; do
        $SUDO docker rm -f "$cid" >/dev/null 2>&1 || true
      done
    done
  fi
  # Extra cleanup: any leftover function containers
  img="spcleth/serverless-benchmarks:run.local.${LANG}.${LANG_VER}-1.2.0"
  for cid in $($SUDO docker ps -a --filter "ancestor=$img" -q); do
    $SUDO docker rm -f "$cid" >/dev/null 2>&1 || true
  done
}

start_all() {
  if [ "$#" -ne 10 ]; then
    usage
    exit 1
  fi
  local counts=("$@")
  local sum=0
  for c in "${counts[@]}"; do
    if ! [[ "$c" =~ ^[0-9]+$ ]]; then
      echo "ERROR: counts must be integers"
      exit 1
    fi
    sum=$((sum + c))
  done
  if [ "$sum" -gt 31 ]; then
    echo "ERROR: total count ($sum) exceeds 31"
    exit 1
  fi

  mkdir -p "$OUT"

  local benches=(
    "110.dynamic-html"
    "130.crud-api"
    "210.thumbnailer"
    "220.video-processing"
    "311.compression"
    "411.image-recognition"
    "501.graph-pagerank"
    "502.graph-mst"
    "503.graph-bfs"
    "504.dna-visualisation"
  )

  local core=1
  for idx in "${!benches[@]}"; do
    local bench="${benches[$idx]}"
    local n="${counts[$idx]}"
    local safe="${bench//./_}"

    if [ "$n" -le 0 ]; then
      continue
    fi

    for i in $(seq 1 "$n"); do
      if [ "$core" -gt 31 ]; then
        echo "ERROR: ran out of cores (requested >31)"
        exit 1
      fi
      clear_cache "$bench"
      local out_json="$OUT/${safe}_c${i}.json"
      local out_dir="$OUT/${safe}_c${i}"
      $SUDO "$SEBS_BIN" local start "$bench" "$SIZE" "$out_json" \
        --config "$CFG" \
        --language "$LANG" \
        --language-version "$LANG_VER" \
        --architecture "$ARCH" \
        --cpuset-cpus "$core" \
        --output-dir "$out_dir" \
        --no-remove-containers
      core=$((core + 1))
    done
  done
}

case "${1:-}" in
  start)
    shift
    start_all "$@"
    ;;
  stop)
    stop_all
    ;;
  *)
    usage
    exit 1
    ;;
esac
