#!/usr/bin/env bash
set -euo pipefail

case_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export JOREK_BIN_DIR=${JOREK_BIN_DIR:-"$case_dir/bin"}
exec "$case_dir/run_demo.sh" --fresh "$@"
