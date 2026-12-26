#!/bin/bash
# Optional local bench. External stretch engines never enter the desktop build.
set -euo pipefail
if [ "$#" -ne 4 ] && ! { [ "$#" -eq 5 ] && [ "$5" = --extreme ]; }; then
  echo "usage: SIGNALSMITH_STRETCH=DIR SIGNALSMITH_LINEAR=DIR $0 NEW_OUTPUT_DIR {DRUMS CHORDS VOCAL | VOCAL CHORDS STRINGS --extreme}" >&2
  exit 2
fi
: "${SIGNALSMITH_STRETCH:?Specify the Signalsmith Stretch checkout}"
: "${SIGNALSMITH_LINEAR:?Specify the Signalsmith Linear checkout}"
pkg-config --atleast-version=3 rubberband
pkg-config --exists sndfile
make live-lib
mkdir -p build
xcrun clang++ -std=c++17 -O2 -Wall -Wno-unused-function -fobjc-arc \
  -framework Foundation -framework AudioToolbox \
  -I"$SIGNALSMITH_STRETCH" -I"$SIGNALSMITH_LINEAR/include" \
  tests/stretch-compare.mm rust/live/target/release/librelay_live.a \
  $(pkg-config --cflags --libs rubberband sndfile) -o build/stretch-compare
mkdir "$1"
build/stretch-compare "$@" | tee "$1/timing.csv"
