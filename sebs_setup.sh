#!/usr/bin/env bash
set -euo pipefail

ROOT="${SEBS_ROOT:-$HOME/khan_sosp/serverless-benchmarks}"
REPO_URL="${SEBS_REPO:-}"
REPO_REF="${SEBS_REF:-main}"
PY_BIN="${PYTHON_BIN:-python3.10}"

if [ -z "$REPO_URL" ]; then
  cat <<'EOF'
ERROR: fork/branch mode needs your modified repository URL.

Example:
  export SEBS_REPO=https://github.com/<your-id>/serverless-benchmarks.git
  export SEBS_REF=<your-branch>
  ./sebs_setup.sh
EOF
  exit 1
fi

if ! command -v "$PY_BIN" >/dev/null 2>&1; then
  PY_BIN="python3"
fi

if command -v apt-get >/dev/null 2>&1; then
  sudo apt-get update -y
  sudo apt-get install -y git jq curl "$PY_BIN" "$PY_BIN"-venv docker.io
fi

if [ ! -d "$ROOT/.git" ]; then
  mkdir -p "$(dirname "$ROOT")"
  git clone "$REPO_URL" "$ROOT"
fi

cd "$ROOT"
git remote set-url origin "$REPO_URL"
git fetch --all --tags
git checkout "$REPO_REF"
git pull --ff-only origin "$REPO_REF"

"$PY_BIN" -m venv .venv310
# shellcheck disable=SC1091
source .venv310/bin/activate
python -m pip install -U pip setuptools wheel
pip install -e '.[dev]'

SUDO=""
if ! docker info >/dev/null 2>&1; then
  SUDO="sudo -E"
fi

mkdir -p out
SEBS_BIN="$ROOT/.venv310/bin/sebs"
$SUDO "$SEBS_BIN" storage start all configs/storage.json --output-json out_storage.json
jq '.deployment.local.storage = input' configs/example.json out_storage.json > configs/local_deployment.json

echo "Setup done with repo=$REPO_URL ref=$REPO_REF"
