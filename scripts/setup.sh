#!/usr/bin/env bash
# Eseguito da postCreateCommand: prepara repo git e tema (idempotente).
set -euo pipefail
cd "$(dirname "$0")/.."

THEME_URL="https://github.com/hugo-sid/hugo-blog-awesome.git"
THEME_DIR="themes/hugo-blog-awesome"

[ -d .git ] || git init -b main

if [ ! -f "$THEME_DIR/theme.toml" ]; then
  if [ -f .gitmodules ] && grep -q "$THEME_DIR" .gitmodules; then
    git submodule update --init --recursive
  else
    git submodule add "$THEME_URL" "$THEME_DIR"
  fi
fi

hugo version
echo "Pronto. Avvia con: ./scripts/site.sh start  (oppure Ctrl+Shift+B in VS Code)"
