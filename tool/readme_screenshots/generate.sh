#!/usr/bin/env bash
# Rebuild README showcase cards from the current Flutter UI.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
python3 tool/readme_screenshots/generate_covers.py
if [[ ! -f /tmp/podavio-demo.wav ]]; then
  ffmpeg -y -f lavfi -i "sine=frequency=220:duration=90" -ar 22050 /tmp/podavio-demo.wav >/dev/null
fi
PODAVIO_README_SCREENSHOTS=1 xvfb-run -a flutter test integration_test/readme_screenshots_test.dart -d linux --timeout 120s
python3 tool/readme_screenshots/compose_cards.py
