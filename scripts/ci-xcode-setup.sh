#!/usr/bin/env bash
# CI helper: selects the newest stable Xcode on the runner and makes sure the
# Metal toolchain is installed (CueTip/Glass/*.metal needs it).
#
# Usage: scripts/ci-xcode-setup.sh
# Env:
#   XCODE_CHANNEL  stable (default) | any   "any" also allows beta / RC Xcodes.
set -euo pipefail

channel="${XCODE_CHANNEL:-stable}"
case "$channel" in
  stable | any) ;;
  *) echo "XCODE_CHANNEL must be 'stable' or 'any', got '$channel'" >&2; exit 64 ;;
esac

# Runner images ship /Applications/Xcode_<version>.app (plus Xcode.app symlinks).
candidates=()
for app in /Applications/Xcode_*.app /Applications/Xcode-*.app; do
  [[ -d "$app" ]] || continue
  name="$(basename "$app" .app)"
  version="${name#Xcode[_-]}"
  if [[ "$channel" == "stable" && "$version" =~ [A-Za-z] ]]; then
    continue # beta / RC / Release_Candidate
  fi
  candidates+=("$version $app")
done

if ((${#candidates[@]} == 0)); then
  echo "No versioned Xcode found under /Applications; keeping $(xcode-select -p)" >&2
else
  newest="$(printf '%s\n' "${candidates[@]}" | sort -V | tail -n 1 | cut -d' ' -f2-)"
  echo "Selecting $newest"
  sudo xcode-select -s "$newest/Contents/Developer"
fi

xcodebuild -version

if xcrun metal -v >/dev/null 2>&1; then
  echo "Metal toolchain present"
else
  echo "Downloading Metal toolchain"
  xcodebuild -downloadComponent MetalToolchain
  xcrun metal -v >/dev/null 2>&1 || { echo "Metal toolchain still missing" >&2; exit 1; }
fi
