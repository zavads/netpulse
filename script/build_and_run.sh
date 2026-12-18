#!/bin/zsh
set -eu
cd "$(dirname "$0")/../macos"
if [[ "${1:-}" != --build-only ]]; then
  /usr/bin/pkill -TERM -x NetPulse || true
fi
./make_app.sh
if [[ "${1:-}" != --build-only ]]; then
  /usr/bin/open -n "$HOME/Applications/NetPulse.app"
  if [[ "${1:-}" == --verify ]]; then
    sleep 2
    /usr/bin/pgrep -x NetPulse
  fi
fi
