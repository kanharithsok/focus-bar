#!/usr/bin/env bash
# Packages the FocusBar Zen/Firefox extension as an unsigned .xpi in build/.
#
# The app build bundles the same unsigned package automatically
# (scripts/bundle-firefox-extension.sh). Release Firefox installs only
# Mozilla-signed extensions; Zen installs an unsigned one after the user sets
# xpinstall.signatures.required to false. To sign it for both, run
# scripts/sign-firefox-extension.sh with your addons.mozilla.org credentials.
# For a quick test without installing, load FocusBarFirefoxExtension/manifest.json
# from about:debugging#/runtime/this-firefox ("Load Temporary Add-on…").
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$root/FocusBarFirefoxExtension"
version="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$source_dir/manifest.json")"
output_dir="$root/build"
output="$output_dir/focusbar-firefox-$version-unsigned.xpi"

node --test "$root/scripts/firefox-extension.test.mjs"

mkdir -p "$output_dir"
rm -f "$output"
(
  cd "$source_dir"
  /usr/bin/zip -q -X -r "$output" manifest.json background.js matcher.js blocked.html blocked.js icon.svg
)

echo "Wrote $output"
