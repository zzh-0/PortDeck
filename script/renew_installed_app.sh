#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
echo "PortDeck 已改用本地 ad-hoc 签名，无需续签。此命令将构建并安装当前版本。"
exec "$ROOT_DIR/script/build_and_run.sh" --install
