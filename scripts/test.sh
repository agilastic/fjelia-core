#!/usr/bin/env bash
# Analyze and test every package with the installed Flutter SDK.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  -h|--help)
    echo "Usage: scripts/test.sh  (resolve dependencies, analyze and test all packages)"
    exit 0 ;;
  "") ;;
  *) echo "Usage: scripts/test.sh" >&2; exit 2 ;;
esac
# A standalone dart can be older than the SDK the apps need; Flutter's own
# Dart is the one the apps build with.
flutter_bin="$(command -v flutter)"
while [ -L "$flutter_bin" ]; do
  link="$(readlink "$flutter_bin")"
  case "$link" in /*) flutter_bin="$link" ;; *) flutter_bin="$(dirname "$flutter_bin")/$link" ;; esac
done
dart="$(dirname "$flutter_bin")/cache/dart-sdk/bin/dart"
[ -x "$dart" ] || { echo "Run flutter --version once to download its Dart SDK." >&2; exit 1; }
"$dart" --version
"$flutter_bin" pub get
"$dart" analyze --fatal-warnings packages
for package in packages/*; do
  [[ -d "$package/test" ]] || continue
  echo "Testing $package"
  if [[ "$package" == packages/fjelia_ui ]]; then
    (cd "$package" && "$flutter_bin" test --no-pub --no-dds)
  else
    (cd "$package" && "$dart" test)
  fi
done
