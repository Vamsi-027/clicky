#!/bin/bash
set -euo pipefail

# Add Homebrew to PATH so create-dmg and gh are found in non-interactive shells
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# =============================================================================
# release.sh: turn an exported Clicky.app into a notarized DMG that people can
# download from the web, and optionally publish it as a GitHub Release.
#
# This script does NOT build the app. Build and export it from Xcode instead
# (Product > Archive, then Distribute App > Direct Distribution), because
# running xcodebuild from the terminal resets the app's Screen Recording,
# Accessibility and Microphone permissions on this Mac (see CLAUDE.md).
# Xcode's Direct Distribution signs the app with your Developer ID and
# notarizes it, so this script only has to package, sign and notarize the DMG.
#
# Usage:
#   ./scripts/release.sh path/to/Clicky.app             Make the notarized DMG
#   ./scripts/release.sh path/to/Clicky.app --publish   ...and create a GitHub Release
#   ./scripts/release.sh path/to/Clicky.app --unsigned  Free test build: no Developer
#                                                       ID, no notarization (people
#                                                       must use "Open Anyway")
#
# One-time setup (signed releases):
#   - Paid Apple Developer Program membership, with a "Developer ID Application"
#     certificate in your Keychain (Xcode > Settings > Accounts > Manage Certificates)
#   - Notarization credentials stored in your Keychain under one profile name:
#       xcrun notarytool store-credentials "clicky-notary" \
#         --apple-id "you@example.com" --team-id "YOURTEAMID"
#     (it asks for an app-specific password from account.apple.com)
#   - Optional: `brew install create-dmg` for the drag-to-Applications window
#   - For --publish: `brew install gh` and `gh auth login`
# =============================================================================

# ── Configuration ────────────────────────────────────────────────────────────

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELEASE_OUTPUT_DIR="${PROJECT_DIR}/build/release"
DMG_BACKGROUND_IMAGE="${PROJECT_DIR}/dmg-background.png"
ACKNOWLEDGEMENTS_FILE="${PROJECT_DIR}/leanring-buddy/Acknowledgements.txt"

# Name of the notarytool Keychain profile created during one-time setup.
NOTARY_KEYCHAIN_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-clicky-notary}"

# GitHub repository the DMG is published to with --publish.
GITHUB_RELEASE_REPOSITORY="${GITHUB_RELEASE_REPOSITORY:-Vamsi-027/clicky}"

# ── Arguments ────────────────────────────────────────────────────────────────

if [ $# -lt 1 ]; then
    echo "Usage: ./scripts/release.sh path/to/Clicky.app [--publish] [--unsigned]"
    exit 1
fi

EXPORTED_APP_PATH="${1%/}"
shift

SHOULD_PUBLISH_GITHUB_RELEASE=false
IS_UNSIGNED_TEST_BUILD=false
for releaseOption in "$@"; do
    case "$releaseOption" in
        --publish) SHOULD_PUBLISH_GITHUB_RELEASE=true ;;
        --unsigned) IS_UNSIGNED_TEST_BUILD=true ;;
        *) echo "❌ Unknown option: $releaseOption"; exit 1 ;;
    esac
done

if [ ! -d "$EXPORTED_APP_PATH" ] || [[ "$EXPORTED_APP_PATH" != *.app ]]; then
    echo "❌ Not an app bundle: $EXPORTED_APP_PATH"
    exit 1
fi

APP_BUNDLE_FILE_NAME="$(basename "$EXPORTED_APP_PATH")"
APP_NAME="${APP_BUNDLE_FILE_NAME%.app}"
APP_INFO_PLIST="${EXPORTED_APP_PATH}/Contents/Info.plist"
MARKETING_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_INFO_PLIST")
BUILD_NUMBER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_INFO_PLIST")
BUNDLE_IDENTIFIER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_INFO_PLIST")
RELEASE_TAG="v${MARKETING_VERSION}"
DMG_FILE_NAME="${APP_NAME}-${MARKETING_VERSION}.dmg"
DMG_PATH="${RELEASE_OUTPUT_DIR}/${DMG_FILE_NAME}"

echo ""
echo "📦 ${APP_NAME} ${MARKETING_VERSION} (build ${BUILD_NUMBER}), ${BUNDLE_IDENTIFIER}"
echo ""

# ── Step 1: Check the app's signature ───────────────────────────────────────
# A web download only opens without warnings if the app is signed with a
# Developer ID certificate, uses the hardened runtime, and is notarized.
# Checking here catches an export made with the wrong method (for example a
# Development build) before anything is uploaded.

DEVELOPER_ID_SIGNING_IDENTITY=""
if [ "$IS_UNSIGNED_TEST_BUILD" = true ]; then
    echo "⚠️  Unsigned test build: skipping signature and notarization checks."
    echo "   People who download it must open System Settings > Privacy & Security"
    echo "   and click Open Anyway, and macOS may ask for permissions again after each update."
else
    echo "🔍 Checking the app's signature..."
    codesign --verify --deep --strict --verbose=2 "$EXPORTED_APP_PATH"

    APP_SIGNATURE_DETAILS=$(codesign --display --verbose=4 "$EXPORTED_APP_PATH" 2>&1)
    DEVELOPER_ID_SIGNING_IDENTITY=$(echo "$APP_SIGNATURE_DETAILS" | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -1)
    if [ -z "$DEVELOPER_ID_SIGNING_IDENTITY" ]; then
        echo "❌ The app is not signed with a Developer ID Application certificate."
        echo "   In Xcode's Organizer choose Distribute App > Direct Distribution."
        exit 1
    fi
    if ! echo "$APP_SIGNATURE_DETAILS" | grep -q "flags=.*runtime"; then
        echo "❌ The app was signed without the hardened runtime, so notarization would fail."
        exit 1
    fi
    echo "   Signed by: ${DEVELOPER_ID_SIGNING_IDENTITY}"

    # Direct Distribution notarizes and staples the app itself. If it is not
    # stapled yet, people offline at first launch would see a warning.
    if xcrun stapler validate "$EXPORTED_APP_PATH" >/dev/null 2>&1; then
        echo "   Notarization ticket is stapled to the app."
    else
        echo "❌ The app has no notarization ticket. Export it again with"
        echo "   Distribute App > Direct Distribution and wait until Xcode says it is notarized."
        exit 1
    fi

    spctl --assess --type execute --verbose=2 "$EXPORTED_APP_PATH"
    echo "✅ App signature and notarization look right"
fi

# ── Step 2: Make the DMG ─────────────────────────────────────────────────────

mkdir -p "$RELEASE_OUTPUT_DIR"
rm -f "$DMG_PATH"

echo ""
echo "💿 Making ${DMG_FILE_NAME}..."
# Stage the app and the license notices together, so the DMG carries the
# notices that the MIT and Apache licenses of Clicky and its packages ask
# for, right next to the app.
DMG_STAGING_DIR=$(mktemp -d)
ditto "$EXPORTED_APP_PATH" "${DMG_STAGING_DIR}/${APP_BUNDLE_FILE_NAME}"
cp "$ACKNOWLEDGEMENTS_FILE" "${DMG_STAGING_DIR}/Acknowledgements.txt"

if command -v create-dmg >/dev/null 2>&1; then
    # create-dmg gives the familiar window with the app on the left, an arrow,
    # and the Applications folder on the right. The notices sit below them.
    create-dmg \
        --volname "${APP_NAME}" \
        --window-pos 200 120 \
        --window-size 660 400 \
        --icon-size 100 \
        --icon "${APP_BUNDLE_FILE_NAME}" 160 195 \
        --icon "Acknowledgements.txt" 330 340 \
        --app-drop-link 500 195 \
        --background "${DMG_BACKGROUND_IMAGE}" \
        "${DMG_PATH}" \
        "${DMG_STAGING_DIR}"
else
    # Without create-dmg, build a plain DMG with the app and an Applications
    # shortcut so people can still drag it across.
    echo "   (create-dmg not installed, making a plain DMG)"
    ln -s /Applications "${DMG_STAGING_DIR}/Applications"
    hdiutil create -volname "${APP_NAME}" -srcfolder "$DMG_STAGING_DIR" -ov -format UDZO "$DMG_PATH"
fi
rm -rf "$DMG_STAGING_DIR"
echo "✅ DMG made: ${DMG_PATH}"

# ── Step 3: Sign, notarize and staple the DMG ───────────────────────────────
# The app inside is already notarized, but the DMG is what the browser
# downloads and quarantines, so it is signed and notarized too.

if [ "$IS_UNSIGNED_TEST_BUILD" = false ]; then
    echo ""
    echo "🔏 Signing the DMG..."
    codesign --sign "$DEVELOPER_ID_SIGNING_IDENTITY" --timestamp "$DMG_PATH"

    echo "📨 Sending the DMG to Apple for notarization (usually a few minutes)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait

    echo "📎 Stapling the notarization ticket to the DMG..."
    xcrun stapler staple "$DMG_PATH"

    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG_PATH"
    echo "✅ DMG notarized and stapled"
fi

# ── Step 4 (optional): Publish a GitHub Release ─────────────────────────────

if [ "$SHOULD_PUBLISH_GITHUB_RELEASE" = true ]; then
    echo ""
    if gh release view "$RELEASE_TAG" --repo "$GITHUB_RELEASE_REPOSITORY" >/dev/null 2>&1; then
        echo "❌ Release ${RELEASE_TAG} already exists on ${GITHUB_RELEASE_REPOSITORY}."
        echo "   Raise the version in Xcode (target > General > Version) and export again."
        exit 1
    fi

    read -p "🏷️  Publish ${RELEASE_TAG} with ${DMG_FILE_NAME} to ${GITHUB_RELEASE_REPOSITORY}? (y/N) " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo "   Not published. The DMG is at ${DMG_PATH}"
        exit 0
    fi

    RELEASE_NOTES="${APP_NAME} ${MARKETING_VERSION} for macOS 14.2 or later. Open the DMG and drag ${APP_NAME} into Applications."
    if [ "$IS_UNSIGNED_TEST_BUILD" = true ]; then
        RELEASE_NOTES="${RELEASE_NOTES} This test build is not notarized: after the first launch is blocked, open System Settings > Privacy & Security and click Open Anyway."
        gh release create "$RELEASE_TAG" "$DMG_PATH" --repo "$GITHUB_RELEASE_REPOSITORY" \
            --title "${APP_NAME} ${MARKETING_VERSION}" --notes "$RELEASE_NOTES" --prerelease
    else
        gh release create "$RELEASE_TAG" "$DMG_PATH" --repo "$GITHUB_RELEASE_REPOSITORY" \
            --title "${APP_NAME} ${MARKETING_VERSION}" --notes "$RELEASE_NOTES" --latest
    fi

    echo ""
    echo "✅ Published: https://github.com/${GITHUB_RELEASE_REPOSITORY}/releases/tag/${RELEASE_TAG}"
    echo "   Download link: https://github.com/${GITHUB_RELEASE_REPOSITORY}/releases/download/${RELEASE_TAG}/${DMG_FILE_NAME}"
fi

echo ""
echo "Done. DMG: ${DMG_PATH}"
