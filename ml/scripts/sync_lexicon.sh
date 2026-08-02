#!/usr/bin/env bash
#
# Copy the gold lexicons into the Swift package so the app can load them at runtime.
#
# ml/data/lexicon is the single source of truth — it is what the Python pipeline trains from and what
# the Swift tests read. The package copy exists only because SPM cannot reference resources outside its
# own target directory. Run this after editing any lexicon; CI checks the two are identical.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/ml/data/lexicon"
DEST="$ROOT/Packages/PulseKit/Sources/PulseParse/Resources"

mkdir -p "$DEST"
for lang in uz ru en mixed; do
  cp "$SRC/$lang.json" "$DEST/$lang.json"
done
echo "synced $(ls "$DEST"/*.json | wc -l | tr -d ' ') lexicons into the package"
