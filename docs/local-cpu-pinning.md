# Local CPU Pinning Manual

This manual explains how to run the full 12-benchmark local set in SeBS,
with each benchmark container pinned to a single CPU core.

It assumes you already ran:

```bash
sebs storage start all configs/storage.json --output-json out_storage.json
jq '.deployment.local.storage = input' configs/example.json out_storage.json > configs/local_deployment.json
```

## What This Setup Does

- SeBS starts one Docker container per benchmark with `sebs local start`.
- The new `--cpuset-cpus` option passes Docker's `cpuset_cpus` setting to the container.
- Each benchmark can therefore be pinned to a dedicated core such as `0`, `1`, `2`, and so on.

## Important Constraints

- The local SeBS backend supports only `python` and `nodejs` runtime images.
- To keep the full 12-benchmark set simple and consistent, this manual uses `python 3.10`.
- On this machine, `0-31` are the online CPU ids.
- If CPU `0` is reserved, use `1-12` for the 12 benchmark containers.

Check your CPU availability with:

```bash
nproc
lscpu | grep -E 'On-line CPU|NUMA node'
```

## 1. Build the Local Runtime Images

Run these once:

```bash
cd ~/khan_sosp/serverless-benchmarks
. .venv310/bin/activate

sebs docker build --deployment local --language python --language-version 3.10 --image-type build
sebs docker build --deployment local --language python --language-version 3.10 --image-type run
```

## 2. Start One Benchmark on One Core

Example: pin `110.dynamic-html` to core `3`.

```bash
sebs local start 110.dynamic-html test out_dynamic_html.json \
  --config configs/local_deployment.json \
  --language python \
  --language-version 3.10 \
  --architecture x64 \
  --cpuset-cpus 3 \
  --output-dir out/local/110.dynamic-html \
  --no-remove-containers
```

Notes:

- `--cpuset-cpus 3` pins the container to CPU core 3.
- `out_dynamic_html.json` stores the container id, URL, input payload, and the chosen CPU set.
- `--no-remove-containers` keeps the container around after `stop`, which is useful for debugging.

## 3. Start the Full 12-Benchmark Set

The list below uses the 11 application benchmarks plus `010.sleep`:

1. `010.sleep`
2. `110.dynamic-html`
3. `120.uploader`
4. `130.crud-api`
5. `210.thumbnailer`
6. `220.video-processing`
7. `311.compression`
8. `411.image-recognition`
9. `501.graph-pagerank`
10. `502.graph-mst`
11. `503.graph-bfs`
12. `504.dna-visualisation`

Run them like this:

```bash
cd ~/khan_sosp/serverless-benchmarks
. .venv310/bin/activate

mkdir -p out/local-pinned

benchmarks=(
  "010.sleep test 1"
  "110.dynamic-html test 2"
  "120.uploader test 3"
  "130.crud-api test 4"
  "210.thumbnailer test 5"
  "220.video-processing test 6"
  "311.compression test 7"
  "411.image-recognition test 8"
  "501.graph-pagerank test 9"
  "502.graph-mst test 10"
  "503.graph-bfs test 11"
  "504.dna-visualisation test 12"
)

for entry in "${benchmarks[@]}"; do
  read -r benchmark size core <<< "$entry"
  safe_name="${benchmark//./_}"

  sebs local start "$benchmark" "$size" "out/local-pinned/${safe_name}.json" \
    --config configs/local_deployment.json \
    --language python \
    --language-version 3.10 \
    --architecture x64 \
    --cpuset-cpus "$core" \
    --output-dir "out/local-pinned/${safe_name}" \
    --no-remove-containers
done
```

After this, you will have 12 output JSON files in `out/local-pinned/`.

## 4. Verify the CPU Pinning

Check what SeBS recorded:

```bash
jq -r '.functions[0] | [.name, .instance_id, .cpuset_cpus, .url] | @tsv' out/local-pinned/*.json
```

Check the actual cgroup cpuset and export a CSV report:

```bash
python tools/verify_local_cpuset.py \
  --root out/local-pinned \
  --output-csv out/local-pinned/reports/cpuset_verification.csv
```

If you want to see only running containers:

```bash
python tools/verify_local_cpuset.py \
  --root out/local-pinned \
  --running-only \
  --output-csv out/local-pinned/reports/cpuset_verification_running.csv
```

Check Docker directly if your user can access the Docker socket:

```bash
for f in out/local-pinned/*.json; do
  cid=$(jq -r '.functions[0].instance_id' "$f")
  name=$(jq -r '.functions[0].name' "$f")
  cpuset=$(docker inspect -f '{{.HostConfig.CpusetCpus}}' "$cid")
  echo "$name -> $cpuset"
done
```

## 5. Invoke a Benchmark Container

For a simple unified interface over all local benchmark JSON files, use:

```bash
python tools/local_invoker.py --root out/local-pinned list
python tools/local_invoker.py --root out/local-pinned show 210.thumbnailer
python tools/local_invoker.py --root out/local-pinned invoke 210.thumbnailer
python tools/local_invoker.py --root out/local-pinned invoke-all
```

The helper reads each `out/local-pinned/*.json` file, discovers the benchmark URL
and payload, and invokes the container with the correct JSON body.

Invoke one benchmark:

```bash
URL=$(jq -r '.functions[0].url' out/local-pinned/110_dynamic-html.json)
PAYLOAD=$(jq -c '.inputs[0]' out/local-pinned/110_dynamic-html.json)

curl -X POST "http://$URL" \
  -H 'Content-Type: application/json' \
  -d "$PAYLOAD"
```

Invoke all 12 once:

```bash
for f in out/local-pinned/*.json; do
  url=$(jq -r '.functions[0].url' "$f")
  payload=$(jq -c '.inputs[0]' "$f")
  echo "Invoking $f -> $url"
  curl -s -X POST "http://$url" \
    -H 'Content-Type: application/json' \
    -d "$payload" | jq .
done
```

## 6. Stop the Benchmark Containers

```bash
for f in out/local-pinned/*.json; do
  sebs local stop "$f"
done
```

If you are done with storage too:

```bash
sebs storage stop all out_storage.json
```

## 7. Troubleshooting

### Docker permission denied

If `sebs docker build` or `docker inspect` fails with `permission denied` on
`/var/run/docker.sock`, add your user to the `docker` group:

```bash
sudo usermod -aG docker $USER
newgrp docker
```

### A benchmark fails on startup

Check the SeBS log in the benchmark output directory:

```bash
sed -n '1,200p' out/local-pinned/110_dynamic-html/out.log
```

Then inspect the container:

```bash
cid=$(jq -r '.functions[0].instance_id' out/local-pinned/110_dynamic-html.json)
docker logs "$cid"
docker inspect "$cid" | less
```

### I want a different core layout

Edit only the third field in the `benchmarks=(...)` array. For example:

```bash
"110.dynamic-html test 12"
```

pins `110.dynamic-html` to core `12`.
