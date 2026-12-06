#!/bin/sh
# Packages each manifest in AssetPacks/ into an archive under build/AssetPacks/, ready to
# upload to App Store Connect (Transporter, or the App Store Connect API) or to serve to
# a test device with `xcrun ba-serve`.
#
#     Tools/package-asset-packs.sh
#
# The word lists the keyboard chooses from live in these packs rather than in the app, so
# that only readers who type in a language carry its list.
set -e
cd "$(dirname "$0")/../AssetPacks"
mkdir -p ../build/AssetPacks
for manifest in *.json; do
    name="${manifest%.json}"
    # A pack whose list has not been built yet is passed over, not packed short. The
    # Japanese list is not kept in the repository: Tools/japanese-lexicon.py makes it.
    missing=""
    for file in $(sed -n 's/.*"fileSource": "\([^"]*\)".*/\1/p' "$manifest"); do
        [ -f "$file" ] || missing="$missing $file"
    done
    if [ -n "$missing" ]; then
        echo "skipping $name: not built yet (missing$missing)"
        continue
    fi
    rm -f "../build/AssetPacks/$name.aar"
    xcrun ba-package package "$manifest" --output-path "../build/AssetPacks/$name.aar"
done
ls -lh ../build/AssetPacks
