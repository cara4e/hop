#!/bin/sh
set -eu
cd "$(dirname "$0")"

usage() {
  cat <<'EOF'
Usage: ./run.sh [options]

Options:
  --no-build    Skip running ./build.sh before launching
  --logs        Stream unified logs for Hop after launching
  --quit        Quit any running Hop instance and exit
  -h, --help    Show this help message
EOF
}

do_build=1
stream_logs=0
quit_only=0

for arg in "$@"; do
  case "$arg" in
    --no-build) do_build=0 ;;
    --logs) stream_logs=1 ;;
    --quit) quit_only=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; usage; exit 1 ;;
  esac
done

if [ "$quit_only" -eq 1 ]; then
  pkill -x Hop >/dev/null 2>&1 || true
  echo "Stopped Hop (if running)"
  exit 0
fi

if [ "$do_build" -eq 1 ]; then
  ./build.sh
fi

app="build/Hop.app"
if [ ! -d "$app" ]; then
  echo "Missing $app; run ./build.sh first." >&2
  exit 1
fi

pkill -x Hop >/dev/null 2>&1 || true
sleep 0.2

open -n "$app"
echo "Launched $app"

if [ "$stream_logs" -eq 1 ]; then
  echo "Streaming logs for subsystem 'org.hop.monitor' (Ctrl-C to stop)..."
  exec /usr/bin/log stream --style compact --level info --predicate 'subsystem == "org.hop.monitor"'
fi
