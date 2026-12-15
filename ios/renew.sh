#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$HOME/.local/share/swiftly/bin:$PATH"
cd "$(dirname "$0")/.."
export MYCAM_WINDOWS_PYTHON="$1/venv/Scripts/python.exe"
if ! command -v xtool >/dev/null || ! command -v swift >/dev/null; then
    echo "Install Swift and xtool in Ubuntu first. See docs/windows-usb.md."
    exit 1
fi
if ! xtool auth status 2>&1 | grep -q 'Logged in'; then
    echo "Run xtool setup in Ubuntu first. For a new login, run Sign in to xtool.cmd."
    exit 1
fi
team=$(xtool auth status | awk '/Team ID:/{print $NF}')
if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Could not identify the active Apple team. Check xtool auth status in Ubuntu."
    exit 1
fi
team_file="$1/xtool-team.txt"
if [[ -f "$team_file" ]]; then
    if [[ "$(tr -d '\r\n' < "$team_file")" != "$team" ]]; then
        echo "This Apple team differs from the one saved for MyCam. Sign in to the original team."
        exit 1
    fi
else
    xtool ds teams list
    read -r -p "Use the active Apple team ($team) for MyCam USB and future renewals? [y/N] " confirm
    [[ "$confirm" == [yY] ]] || exit 1
    printf '%s\n' "$team" > "$team_file"
fi
echo "Connect the unlocked iPhone over USB and tap Trust if asked."
# The Store version of iTunes may still be starting Apple Mobile Device Service.
for attempt in {1..15}; do
    if devices=$(timeout 6 python3 ios/relay.py xtool devices --usb --no-wait 2>/dev/null) && [[ "$devices" == *"[usb]"* ]]; then
        break
    fi
    sleep 1
done
if [[ "$(grep -Fc '[usb]' <<< "$devices")" != 1 ]]; then
    echo "Connect just the trusted iPhone, open iTunes and try again."
    exit 1
fi
if [[ "${2:-}" == "--check" ]]; then
    test -s "$1/usb.key"
    echo "Renewal preflight passed."
    exit 0
fi
bash ios/build.sh "$1"
cp "$HOME/mycam-build/xtool/MyCamUSB.ipa" "$1/MyCamUSB.ipa"
echo "If xtool asks about changing other signing certificates, review the prompt before proceeding."
python3 ios/relay.py xtool install --usb "$HOME/mycam-build/xtool/MyCamUSB.ipa"
