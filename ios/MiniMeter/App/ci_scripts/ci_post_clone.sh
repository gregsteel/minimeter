#!/bin/sh
# Xcode Cloud: runs after the repository is cloned, before the build.
# 1. Fetches the licensed ECU data (never stored in the public repo) into SGBD/R56_v74.
# 2. Makes the build number unique and increasing.
set -eu

REPO="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/../../../.." && pwd)}"
DEST="$REPO/SGBD"

if [ ! -d "$DEST/R56_v74/ecu" ]; then
    if [ -z "${ECU_DATA_URL:-}" ]; then
        echo "error: ECU_DATA_URL is not set. Add it as a secret environment variable in the Xcode Cloud workflow." >&2
        exit 1
    fi
    mkdir -p "$DEST"
    echo "Downloading ECU data"
    curl --fail --silent --show-error --location -H "Accept: application/octet-stream" \
        ${ECU_DATA_TOKEN:+-H "Authorization: Bearer $ECU_DATA_TOKEN"} "$ECU_DATA_URL" -o /tmp/ecudata.zip
    unzip -q /tmp/ecudata.zip -d "$DEST"
    rm -f /tmp/ecudata.zip
    # accept an archive that holds either R56_v74/... or ecu + daten at its top level
    if [ ! -d "$DEST/R56_v74" ] && [ -d "$DEST/ecu" ]; then
        mkdir -p "$DEST/R56_v74" && mv "$DEST/ecu" "$DEST/R56_v74/"
        [ -d "$DEST/daten" ] && mv "$DEST/daten" "$DEST/R56_v74/"
    fi
    [ -d "$DEST/R56_v74/ecu" ] || { echo "error: archive does not contain R56_v74/ecu" >&2; exit 1; }
fi

if [ -n "${CI_BUILD_NUMBER:-}" ]; then
    # builds 1 and 2 were uploaded by hand, so start above them
    N=$((100 + CI_BUILD_NUMBER))
    sed -i '' "s/CURRENT_PROJECT_VERSION = [0-9]*;/CURRENT_PROJECT_VERSION = $N;/" "$REPO/ios/MiniMeter/App/MiniMeter.xcodeproj/project.pbxproj"
    echo "Build number $N"
fi
