#!/usr/bin/env bash
# Create 6 dedicated MinIO instances and redeploy benchmarks to use them.

set -u

ROOT=/home/yunni/khan_sosp/serverless-benchmarks
SEBS="$ROOT/.venv310/bin/sebs"
CFG="$ROOT/configs/local_deployment.json"
OUT="$ROOT/out/local-pinned"
MINIO_CFG_DIR="$ROOT/configs/minio-split"
MINIO_OUT_DIR="$ROOT/out/minio-split"

mkdir -p "$OUT" "$MINIO_CFG_DIR" "$MINIO_OUT_DIR"

# Stop any existing benchmark containers described by output JSONs
for f in "$OUT"/*.json; do
  [ -f "$f" ] || continue
  sudo -E "$SEBS" local stop "$f" || true
  cid=$(jq -r '.functions[0].instance_id // empty' "$f" 2>/dev/null || true)
  if [ -n "$cid" ]; then
    sudo docker rm -f "$cid" >/dev/null 2>&1 || true
  fi
done

# Clear function cache so new containers are created
clear_cache () {
  local bench="$1"
  local cfg="$ROOT/cache/$bench/config.json"
  if [ -f "$cfg" ]; then
    local tmp
    tmp=$(mktemp)
    jq '(.local.python.functions) = {}' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
  fi
}

for b in 110.dynamic-html 120.uploader 130.crud-api 210.thumbnailer 220.video-processing \
         311.compression 411.image-recognition 501.graph-pagerank 502.graph-mst \
         503.graph-bfs 504.dna-visualisation; do
  clear_cache "$b"
done

# Force repackaging for 311 (new version)
rm -rf "$ROOT/cache/311.compression/local/python/3.10/x64/package"

make_minio_cfg () {
  local bench="$1"
  local port="$2"
  local vol="$3"
  cat > "$MINIO_CFG_DIR/minio_${bench}.json" <<EOF
{
  "object": {
    "type": "minio",
    "minio": {
      "mapped_port": ${port},
      "version": "RELEASE.2024-07-16T23-46-41Z",
      "data_volume": "${vol}"
    }
  }
}
EOF
}

# bench -> host port -> data volume -> pin core
make_minio_cfg 120 9013 "minio-volume-120"
make_minio_cfg 210 9014 "minio-volume-210"
make_minio_cfg 220 9015 "minio-volume-220"
make_minio_cfg 311 9016 "minio-volume-311"
make_minio_cfg 411 9017 "minio-volume-411"
make_minio_cfg 504 9018 "minio-volume-504"

start_minio () {
  local bench="$1"
  local core="$2"
  local cfg="$MINIO_CFG_DIR/minio_${bench}.json"
  local out="$MINIO_OUT_DIR/minio_${bench}.json"

  sudo -E "$SEBS" storage start object "$cfg" --output-json "$out" --no-remove-containers

  local cid
  cid=$(jq -r '.object.minio.instance_id' "$out")
  if [ -n "$cid" ] && [ "$cid" != "null" ]; then
    sudo docker update --cpuset-cpus "$core" "$cid" >/dev/null
  fi
}

# Start 6 MinIO instances pinned to cores 13..18
start_minio 120 13
start_minio 210 14
start_minio 220 15
start_minio 311 16
start_minio 411 17
start_minio 504 18

benchmarks=(
  "110.dynamic-html 1"
  "120.uploader 2"
  "130.crud-api 3"
  "210.thumbnailer 4"
  "220.video-processing 5"
  "311.compression 6"
  "411.image-recognition 7"
  "501.graph-pagerank 8"
  "502.graph-mst 9"
  "503.graph-bfs 10"
  "504.dna-visualisation 11"
)

for entry in "${benchmarks[@]}"; do
  read -r bench core <<< "$entry"
  safe="${bench//./_}"
  extra=""

  case "$bench" in
    120.uploader)        extra="--storage-configuration $MINIO_OUT_DIR/minio_120.json" ;;
    210.thumbnailer)     extra="--storage-configuration $MINIO_OUT_DIR/minio_210.json" ;;
    220.video-processing) extra="--storage-configuration $MINIO_OUT_DIR/minio_220.json" ;;
    311.compression)     extra="--storage-configuration $MINIO_OUT_DIR/minio_311.json" ;;
    411.image-recognition) extra="--storage-configuration $MINIO_OUT_DIR/minio_411.json" ;;
    504.dna-visualisation) extra="--storage-configuration $MINIO_OUT_DIR/minio_504.json" ;;
  esac

  sudo -E "$SEBS" local start "$bench" test "$OUT/${safe}.json" \
    --config "$CFG" \
    --language python \
    --language-version 3.10 \
    --architecture x64 \
    --cpuset-cpus "$core" \
    --no-remove-containers \
    $extra
done

echo "DONE: MinIO configs in $MINIO_CFG_DIR"
echo "DONE: MinIO outputs in $MINIO_OUT_DIR"
