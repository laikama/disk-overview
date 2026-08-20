#!/usr/bin/env bash

set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${1:-release}"
app_bundle="$project_dir/dist/Disk Overview.app"
contents_dir="$app_bundle/Contents"

swift build --package-path "$project_dir" --configuration "$configuration"
binary_dir="$(swift build --package-path "$project_dir" --configuration "$configuration" --show-bin-path)"

# Recreate the current generated bundle so a renamed executable or removed
# resource cannot survive inside it from an earlier package.
rm -rf "$app_bundle"
mkdir -p "$contents_dir/MacOS" "$contents_dir/Resources"
install -m 755 "$binary_dir/SpaceHog" "$contents_dir/MacOS/Disk Overview"
install -m 644 "$project_dir/Packaging/Info.plist" "$contents_dir/Info.plist"

# The app's display name and the TCC permission prompts come from the app
# bundle's own InfoPlist.strings, not from the SwiftPM resource bundles —
# without these an English user gets Chinese permission dialogs.
for lproj in "$project_dir"/Packaging/*.lproj; do
    lang_dir="$contents_dir/Resources/$(basename "$lproj")"
    mkdir -p "$lang_dir"
    install -m 644 "$lproj/InfoPlist.strings" "$lang_dir/InfoPlist.strings"
done

# The icon is generated from source; regenerate it if it is missing so a fresh
# clone does not silently produce an app with the blank default icon.
if [[ ! -f "$project_dir/Packaging/AppIcon.icns" ]]; then
    swift "$project_dir/scripts/make-icon.swift"
fi
install -m 644 "$project_dir/Packaging/AppIcon.icns" "$contents_dir/Resources/AppIcon.icns"

# SwiftPM emits one resource bundle per target that declares resources. The
# runtime-relative localisation resolver expects both bundles beside the app's
# other resources; omitting them would make the interface fall back to its
# Simplified Chinese source keys.
shopt -s nullglob
resource_bundles=("$binary_dir"/*.bundle)
if (( ${#resource_bundles[@]} == 0 )); then
    echo "error: no resource bundles found in $binary_dir" >&2
    exit 1
fi
for bundle in "${resource_bundles[@]}"; do
    rm -rf "$contents_dir/Resources/$(basename "$bundle")"
    cp -R "$bundle" "$contents_dir/Resources/"
done

# `--deep` is deprecated and signs nested code that this bundle does not have.
codesign --force --sign - "$app_bundle"

# Successful brand migrations must not leave multiple same-identifier apps in
# dist: LaunchServices may register either copy, and an old bundle can then be
# launched or published by mistake. These are fixed, project-owned build paths
# from the two superseded public names; clean them only after the new bundle is
# fully built and signed so a failed build never destroys the last usable app.
legacy_app_bundles=(
    "$project_dir/dist/DiskSift.app"
    "$project_dir/dist/大块头.app"
)
for legacy_app_bundle in "${legacy_app_bundles[@]}"; do
    rm -rf "$legacy_app_bundle"
done

echo "$app_bundle"
