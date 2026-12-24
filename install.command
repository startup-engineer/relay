#!/bin/bash
set -eu
cd "$(dirname "$0")"
source_dir="$PWD"
target="$HOME/Source/relay"
if [ "$source_dir" != "$target" ]; then
  git clone --no-hardlinks "$source_dir" "$target"
  cd "$target"
  git remote remove origin
fi
make test
echo "Relay installed in $target. Start with ./relay open Serum2"
