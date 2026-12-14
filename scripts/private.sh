#!/usr/bin/env bash
set -euo pipefail
for p in .env .venv/bin/python data/dialog.mp3 output/results.txt build/live.json; do
  git check-ignore -v -- "$p" || { echo "Stop. $p needs an ignore rule."; exit 1; }
done
if git ls-files -ci --exclude-standard | grep .; then
  echo "Ignored files are already tracked. Inspect them before pushing."
  exit 1
fi
echo 'Private paths are excluded.'
