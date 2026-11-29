#!/usr/bin/env bash
set -euo pipefail

if ! command -v curl &>/dev/null; then
  echo "[neovim] requires curl"
  exit 0
fi

if ! command -v tar &>/dev/null; then
  echo "[neovim] requires tar"
  exit 0
fi

if [ ! -d "/opt/nvim-linux-x86_64/" ]; then

  curl -LO https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz
  sudo rm -rf /opt/nvim-linux-x86_64
  sudo tar -C /opt -xzf nvim-linux-x86_64.tar.gz
  sudo ln -sf /opt/nvim-linux-x86_64/bin/nvim /usr/bin/nvim
  rm nvim-linux-x86_64.tar.gz

  echo "[neovim] done!"
fi
