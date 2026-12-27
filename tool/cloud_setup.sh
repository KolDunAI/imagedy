#!/usr/bin/env bash
# Prepares a fresh Linux clone (cloud agent, CI) for `flutter analyze` and
# `flutter test`: Flutter SDK, model placeholders, packages.
# Afterwards: export PATH="$HOME/sdk/flutter/bin:$PATH"
set -euo pipefail
cd "$(dirname "$0")/.."

version=3.50.2
sdk="$HOME/sdk/flutter"
if [ ! -x "$sdk/bin/flutter" ]; then
  mkdir -p "$HOME/sdk"
  curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${version}-stable.tar.xz" \
    | tar xJ -C "$HOME/sdk"
fi
git config --global --get-all safe.directory | grep -qxF "$sdk" \
  || git config --global --add safe.directory "$sdk"
export PATH="$sdk/bin:$PATH"

flutter pub get
dart run tool/setup_models.dart --placeholders
