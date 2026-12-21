#!/bin/sh
# Xcode build phase: packages the Zen/Firefox extension into FocusBar.app.
#
#   FocusBarBrowserGuard.xpi         always; unsigned, zipped from the source.
#                                    Zen installs it once the user allows
#                                    unsigned add-ons in about:config.
#   FocusBarBrowserGuard-signed.xpi  only when signed-extension/
#                                    focusbar-browser-guard.xpi exists and its
#                                    files match FocusBarFirefoxExtension/
#                                    byte for byte (see
#                                    scripts/sign-firefox-extension.sh).
#                                    Zen and Firefox both accept it.
#
# A stale signed package (older code than the source) is left out with a build
# warning instead of shipping outdated blocking logic.
set -eu

source_dir="${SRCROOT}/FocusBarFirefoxExtension"
signed_source="${SRCROOT}/signed-extension/focusbar-browser-guard.xpi"
destination="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"
unsigned_output="${destination}/FocusBarBrowserGuard.xpi"
signed_output="${destination}/FocusBarBrowserGuard-signed.xpi"

source_files() {
  (cd "$source_dir" && find . -type f ! -name '.*' | sed 's#^\./##' | LC_ALL=C sort)
}

# True when the signed package holds exactly the source files (plus Mozilla's
# META-INF signature files) with identical contents.
signed_package_matches_source() {
  package_files="$(/usr/bin/unzip -Z1 "$signed_source" | grep -v '^META-INF/' | grep -v '/$' | LC_ALL=C sort)"
  [ "$package_files" = "$(source_files)" ] || return 1
  for file in $package_files; do
    /usr/bin/unzip -p "$signed_source" "$file" | /usr/bin/cmp -s - "$source_dir/$file" || return 1
  done
}

mkdir -p "$destination"

rm -f "$unsigned_output"
(cd "$source_dir" && source_files | /usr/bin/zip -q -X "$unsigned_output" -@)

rm -f "$signed_output"
if [ -f "$signed_source" ]; then
  if signed_package_matches_source; then
    cp "$signed_source" "$signed_output"
  else
    echo "warning: signed-extension/focusbar-browser-guard.xpi doesn't match FocusBarFirefoxExtension/. Bump the version in manifest.json and run scripts/sign-firefox-extension.sh; this build includes only the unsigned extension."
  fi
fi
