#!/usr/bin/env bash

# =========================================================
# Doctor
# =========================================================

delete_broken_links() {
  find "${1}" -xtype l -delete
}

find_broken_links() {
  find "${1}" -xtype l
}

doctor_status() {
  echo "Broken symlinks: "
  echo "$(find_broken_links "${HOME}")"
}

doctor_fix() {

  delete_broken_links "${HOME}"
  echo "Deleting broken symlinks..."
  doctor_status
}
