#!/usr/bin/env bash

set -euo pipefail
xdg-user-dirs-update
if [ ! -d "${HOME}/Screenshots" ]; then
  mkdir "${HOME}/Screenshots"
fi

if [ ! -d "${HOME}/Workspace" ]; then
   mkdir "${HOME}/Workspace"
fi
