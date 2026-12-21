#!/usr/bin/env bash
# Signs the FocusBar Zen/Firefox extension through addons.mozilla.org (AMO) as
# an unlisted, self-distributed add-on, then stores the signed package at
# signed-extension/focusbar-browser-guard.xpi. The next FocusBar build bundles
# it, and Settings → Blocking → "Add to Zen/Firefox" installs it permanently.
#
# One-time setup:
#   1. Sign in at https://addons.mozilla.org and accept the developer agreement.
#   2. Create API credentials at https://addons.mozilla.org/developers/addon/api/key/
#
# Each time the extension changes:
#   1. Bump "version" in FocusBarFirefoxExtension/manifest.json (AMO signs each
#      version only once).
#   2. Run, with your own credentials:
#        WEB_EXT_API_KEY=user:… WEB_EXT_API_SECRET=… scripts/sign-firefox-extension.sh
#
# web-ext reads the credentials from the environment, so they never appear in
# the command line or the repository. Never commit them.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$root/FocusBarFirefoxExtension"
artifacts_dir="$root/build/web-ext-artifacts"
signed_dir="$root/signed-extension"
signed_package="$signed_dir/focusbar-browser-guard.xpi"
web_ext="web-ext@8"

: "${WEB_EXT_API_KEY:?Set WEB_EXT_API_KEY to your addons.mozilla.org JWT issuer (see the comment at the top of this script).}"
: "${WEB_EXT_API_SECRET:?Set WEB_EXT_API_SECRET to your addons.mozilla.org JWT secret.}"

node --test "$root/scripts/firefox-extension.test.mjs"
npx --yes "$web_ext" lint --source-dir "$source_dir"

rm -rf "$artifacts_dir"
mkdir -p "$artifacts_dir"
npx --yes "$web_ext" sign \
  --source-dir "$source_dir" \
  --artifacts-dir "$artifacts_dir" \
  --channel unlisted

signed="$(ls -t "$artifacts_dir"/*.xpi 2>/dev/null | head -n 1 || true)"
if [ -z "$signed" ]; then
  echo "error: web-ext didn't produce a signed .xpi in $artifacts_dir" >&2
  exit 1
fi

mkdir -p "$signed_dir"
cp "$signed" "$signed_package"
echo "Signed package: $signed_package"
echo "Rebuild FocusBar to include it. Commit it with the matching manifest.json change."
