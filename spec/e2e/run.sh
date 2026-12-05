#!/bin/sh
# Runs the e2e suite under LuaJIT from the repo root. Arguments: optional *_e2e.lua files.
set -e
cd "$(dirname "$0")/../.."
if ! command -v luajit >/dev/null 2>&1; then
  echo "luajit not found: brew install luajit" >&2
  exit 2
fi
exec luajit spec/e2e/runner.lua "$@"
