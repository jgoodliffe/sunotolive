#!/usr/bin/env bash
# Builds a signed, notarized "Suno to Live.app" and zips it for a GitHub release.
#
#   scripts/release.sh 0.2.0            # build, sign, notarize, staple, zip
#   scripts/release.sh 0.2.0 --publish  # ...and upload to GitHub release v0.2.0
#
# Needs:
#   - a "Developer ID Application" certificate in the keychain (or set SIGN_IDENTITY)
#   - notary credentials saved with:
#       xcrun notarytool store-credentials "sunolive-notary" --apple-id <email> --team-id <TEAM>
#     (or set NOTARY_PROFILE to another profile name)
#   - gh, signed in, for --publish. Release notes come from RELEASE_NOTES=<file> if set,
#     otherwise GitHub generates them. An existing release keeps its notes and gets the new zip.
set -euo pipefail

VERSION="${1:-}"
PUBLISH="${2:-}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ -n "$PUBLISH" && "$PUBLISH" != "--publish" ]]; then
    echo "usage: $0 <version, e.g. 0.2.0> [--publish]" >&2
    exit 64
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
APP="$OUT/DerivedData/Build/Products/Release/Suno to Live.app"
ZIP="$OUT/SunoLive-$VERSION-macOS.zip"
NOTARY_PROFILE="${NOTARY_PROFILE:-sunolive-notary}"
TAG="v$VERSION"

# xcodebuild needs full Xcode, not the Command Line Tools.
if [[ "$(xcode-select -p)" != *Xcode*.app* ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi

step() { printf '\n==> %s\n' "$*"; }

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)"
fi
[[ -n "$SIGN_IDENTITY" ]] || { echo "No Developer ID Application certificate found in the keychain." >&2; exit 1; }
TEAM_ID="$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$SIGN_IDENTITY")"
[[ -n "$TEAM_ID" ]] || { echo "Can't read the team ID from \"$SIGN_IDENTITY\"." >&2; exit 1; }

if [[ "$PUBLISH" == "--publish" ]]; then
    command -v gh >/dev/null || { echo "--publish needs the gh CLI." >&2; exit 1; }
    if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
        echo "Commit your changes before publishing: the release is tagged at the current commit." >&2
        exit 1
    fi
fi

step "Building SunoLive $VERSION (universal), signed by $SIGN_IDENTITY"
rm -rf "$OUT"
mkdir -p "$OUT"
xcodebuild -project "$ROOT/SunoLive.xcodeproj" -scheme SunoLive -configuration Release \
    -derivedDataPath "$OUT/DerivedData" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGN_IDENTITY" DEVELOPMENT_TEAM="$TEAM_ID" \
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS="--timestamp" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build > "$OUT/xcodebuild.log" 2>&1 || { tail -30 "$OUT/xcodebuild.log"; echo "Build failed; full log: $OUT/xcodebuild.log" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/Suno to Live")"

step "Notarizing with profile \"$NOTARY_PROFILE\" (usually a few minutes)"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m \
    | tee "$OUT/notarize.log"
if ! grep -q "status: Accepted" "$OUT/notarize.log"; then
    ID="$(sed -n 's/^  id: //p' "$OUT/notarize.log" | head -1)"
    echo "Notarization was not accepted. Details: xcrun notarytool log $ID --keychain-profile $NOTARY_PROFILE" >&2
    exit 1
fi
rm "$OUT/notarize.zip"

step "Stapling and packaging"
xcrun stapler staple "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# Check it the way a downloaded copy is checked: unzip it and add the browser's quarantine flag.
CHECK="$OUT/gatekeeper-check"
mkdir -p "$CHECK"
ditto -x -k "$ZIP" "$CHECK"
xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$CHECK/Suno to Live.app"
spctl -a -t exec -vv "$CHECK/Suno to Live.app"
rm -rf "$CHECK"

SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "Built $ZIP"
echo "SHA-256: $SHA"

if [[ "$PUBLISH" == "--publish" ]]; then
    cd "$ROOT"
    REPO_ARGS=()
    [[ -n "${GH_REPO:-}" ]] && REPO_ARGS=(-R "$GH_REPO")
    if gh release view "$TAG" ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} >/dev/null 2>&1; then
        step "Replacing the zip on existing release $TAG"
        gh release upload "$TAG" "$ZIP" --clobber ${REPO_ARGS[@]+"${REPO_ARGS[@]}"}
    else
        step "Creating release $TAG at $(git -C "$ROOT" rev-parse --short HEAD)"
        NOTES_ARGS=(--generate-notes)
        [[ -n "${RELEASE_NOTES:-}" ]] && NOTES_ARGS=(--notes-file "$RELEASE_NOTES")
        gh release create "$TAG" "$ZIP" --target "$(git -C "$ROOT" rev-parse HEAD)" \
            --title "Suno to Live $VERSION" "${NOTES_ARGS[@]}" ${REPO_ARGS[@]+"${REPO_ARGS[@]}"}
    fi
fi
