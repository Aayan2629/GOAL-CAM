#!/bin/bash
# Double-click this to turn the newest match folder into goal clips and a reel.
cd "$(dirname "$0")" || exit 1

finish() { echo; [ -t 0 ] && read -r -p "Press Return to close." ; exit "$1"; }

build() {  # build PYTHON PACKAGE...
  PY="$1"; shift
  "$PY" -m venv --clear .venv >/dev/null 2>&1 &&
  .venv/bin/python -m pip install --quiet --disable-pip-version-check --only-binary=:all: "$@" 2>/dev/null
}

# "ready" means everything works. "basic" means the player finder couldn't be installed.
if ! { [ -f .venv/ready ] && .venv/bin/python -c 'import numpy, PIL, imageio_ffmpeg, onnxruntime' 2>/dev/null; } && [ ! -f .venv/basic ]; then
  echo "Setting up. This happens once, needs the internet and can take a few minutes."
  # The player finder isn't made for the very newest Python, so try the versions it supports first.
  FOUND=()
  for v in 3.13 3.12 3.11 3.14 3.10 3.9 3; do
    for d in /opt/homebrew/bin /usr/local/bin "/Library/Frameworks/Python.framework/Versions/$v/bin" /usr/bin; do
      p="$d/python$v"
      [ -x "$p" ] && "$p" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null && FOUND+=("$p")
    done
  done
  if [ ${#FOUND[@]} -eq 0 ]; then
    echo "This needs Python. Install Python 3.13 from https://www.python.org/downloads/ and double-click this again."
    finish 1
  fi
  DONE=""
  for p in "${FOUND[@]}"; do
    if build "$p" numpy pillow imageio-ffmpeg onnxruntime && .venv/bin/python -c 'import numpy, PIL, imageio_ffmpeg, onnxruntime' 2>/dev/null; then
      touch .venv/ready; DONE=1; echo "Ready, using $("$p" --version)."; break
    fi
  done
  if [ -z "$DONE" ]; then
    for p in "${FOUND[@]}"; do
      if build "$p" numpy pillow imageio-ffmpeg; then
        touch .venv/basic; DONE=1
        echo "The player finder couldn't be installed, so angles will use simple rules."
        echo "To try again, install Python 3.13 from python.org, delete the hidden .venv folder and run this again."
        break
      fi
    done
  fi
  if [ -z "$DONE" ]; then echo "Setup failed. Check the internet and try again."; finish 1; fi
fi

# caffeinate stops the Mac going to sleep part way through.
KEEP=""; command -v caffeinate >/dev/null && KEEP="caffeinate -i"
$KEEP .venv/bin/python -m goalclips "$@"
RESULT=$?
if [ $RESULT -eq 0 ] && [ $# -eq 0 ] && command -v open >/dev/null; then
  NEWEST=$(ls -td matches/*/finished 2>/dev/null | head -1)
  [ -n "$NEWEST" ] && open "$NEWEST"
fi
finish $RESULT
