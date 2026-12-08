#!/usr/bin/env bash
# FanSymphony v1.1.0 — Linux installer (also works on macOS with Homebrew python).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON_BIN="${PYTHON:-python3}"
VENV_DIR="${REPO_DIR}/.venv"
BIN_DIR="${HOME}/.local/bin"

echo "==> FanSymphony installer (Linux/macOS)"
command -v "${PYTHON_BIN}" >/dev/null 2>&1 || { echo "error: ${PYTHON_BIN} not found"; exit 1; }
"${PYTHON_BIN}" - <<'PY'
import sys
if sys.version_info < (3, 10):
    sys.exit("error: Python >= 3.10 required")
PY

echo "==> Creating venv at ${VENV_DIR}"
"${PYTHON_BIN}" -m venv "${VENV_DIR}"
"${VENV_DIR}/bin/pip" install --upgrade pip >/dev/null
"${VENV_DIR}/bin/pip" install "${REPO_DIR}"

echo "==> Doctor check"
"${VENV_DIR}/bin/fansymphony" doctor || true

mkdir -p "${BIN_DIR}"
ln -sf "${VENV_DIR}/bin/fansymphony" "${BIN_DIR}/fansymphony"
echo "==> Done. Ensure ${BIN_DIR} is on your PATH, then run:"
echo "    fansymphony serve        # open http://127.0.0.1:19110 and install the PWA"
echo "    fansymphony discover     # tailscale + ssh + local autodiscovery"