#!/usr/bin/env bash

set -euo pipefail

# skip if already installed
command -v lemonbar >/dev/null 2>&1 && echo "[lemonbar] is already installed. Skipping." && exit 0

if ! command -v git &>/dev/null; then
  print_msg "[lemonbar] requires git"
  exit 0
fi

if ! command -v make >/dev/null 2>&1; then
  print_msg "[lemonbar] requires make"
  exit 0
fi

LB_BUILD_DIR="/tmp/build/lemonbar-xft"
LB_GIT_REPO="https://gitlab.com/protesilaos/lemonbar-xft.git"

rm -rf "$LB_BUILD_DIR"
mkdir -p "$LB_BUILD_DIR"
git -C "$LB_BUILD_DIR" clone "$LB_GIT_REPO" .
make -C "$LB_BUILD_DIR"
sudo make -C "$LB_BUILD_DIR" install
