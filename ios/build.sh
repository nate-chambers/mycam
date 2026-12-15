#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$HOME/.local/share/swiftly/bin:$PATH"
src="$(cd "$(dirname "$0")" && pwd)"
dst="$HOME/mycam-build"
umask 077
python3 "$src/stage.py" "$1" --xtool "$dst"
cd "$dst"
xtool dev build -c release --ipa
