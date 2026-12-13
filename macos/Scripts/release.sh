#!/usr/bin/env bash
# Build per-architecture WeChatBridge release DMGs (Apple Silicon arm64 and Intel x86_64).
# No Universal binary is produced. Pass ARCHS=arm64 or ARCHS=x86_64 to build a single slice.
# The source commit and tag must already exist; secrets stay in the login keychain
# and are referenced only by identity hash / profile name.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# site/ (the Sparkle feed + release notes GitHub Pages serves) lives at the
# repository root, one level above this macOS package.
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
# shellcheck source=share-slots.sh
source "$ROOT/Scripts/share-slots.sh"
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ROOT/Resources/Info.plist")}"
TAG="${TAG:-v$VERSION}"
ARCHS="${ARCHS:-arm64 x86_64}"
NOTARIZE="${NOTARIZE:-0}"
REQUIRE_TAG="${REQUIRE_TAG:-1}"
REQUIRE_CLEAN="${REQUIRE_CLEAN:-1}"
REPOSITORY_SLUG="${REPOSITORY_SLUG:-tluo-github/WeChatKB}"
NOTARY_PROFILE="${NOTARY_PROFILE:-WeChatKB-Notary}"
APP="$ROOT/dist/$APP_BUNDLE_NAME"

read -r -a ARCH_LIST <<< "$ARCHS"
if [ "${#ARCH_LIST[@]}" -eq 0 ]; then
	echo "ARCHS must contain at least one architecture (arm64 and/or x86_64)" >&2
	exit 1
fi

if [ "$REQUIRE_CLEAN" = "1" ] && [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
	echo "release requires a clean Git working tree" >&2
	exit 1
fi
if [ "$REQUIRE_TAG" = "1" ]; then
	HEAD_TAG="$(git -C "$ROOT" describe --tags --exact-match HEAD 2>/dev/null || true)"
	if [ "$HEAD_TAG" != "$TAG" ]; then
		echo "HEAD must be tagged $TAG before creating a release" >&2
		exit 1
	fi
fi

# Pin the identity to one team. Picking "the first Developer ID in the
# keychain" signs with whichever certificate happens to be installed, which is
# how a release ends up under somebody else's name or not notarizable at all.
TEAM_ID="${TEAM_ID:-}"
if [ -z "${IDENTITY:-}" ]; then
	if [ -z "$TEAM_ID" ]; then
		echo "set TEAM_ID to the Apple Developer team that owns the Developer ID certificate" >&2
		security find-identity -v -p codesigning | grep 'Developer ID Application:' >&2 || true
		exit 1
	fi
	IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
		| awk -v team="($TEAM_ID)\"" '/Developer ID Application:/ && index($0, team) {print $2; exit}')"
fi
if [ -z "$IDENTITY" ]; then
	echo "no valid Developer ID Application identity for team $TEAM_ID was found" >&2
	echo "create one at developer.apple.com → Certificates → Developer ID Application" >&2
	exit 1
fi

notarize_artifact() {
	local artifact="$1"
	local label="$2"
	local result="$ROOT/dist/notary-$label-result.json"
	local log="$ROOT/dist/notary-$label-log.json"
	local submission_id status

	xcrun notarytool submit "$artifact" \
		--keychain-profile "$NOTARY_PROFILE" \
		--wait --output-format json > "$result"
	submission_id="$(plutil -extract id raw -o - "$result")"
	status="$(plutil -extract status raw -o - "$result")"
	xcrun notarytool log "$submission_id" \
		--keychain-profile "$NOTARY_PROFILE" > "$log"
	if [ "$status" != "Accepted" ]; then
		echo "Apple notarization status for $label: $status" >&2
		echo "see $log" >&2
		exit 1
	fi
}

if [ "$NOTARIZE" = "1" ]; then
	# Fail before the expensive build if the Keychain profile is
	# missing, expired or tied to the wrong Developer team.
	xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null
fi

ARTIFACTS=()
for ARCH in "${ARCH_LIST[@]}"; do
	APP_ZIP="$ROOT/dist/WeChatKB-$VERSION-$ARCH.app.zip"
	DMG="$ROOT/dist/WeChatKB-$VERSION-$ARCH.dmg"

	VERSION="$VERSION" BUILD_NUMBER="$BUILD_NUMBER" ARCHS="$ARCH" \
		IDENTITY="$IDENTITY" DISTRIBUTION=1 CONFIG=release \
		"$ROOT/Scripts/make-app.sh"

	# The app needs its own stapled ticket before it is sealed inside the DMG.
	# That preserves offline Gatekeeper validation after Finder, Homebrew or
	# Sparkle copies the bundle out of the mounted image.
	if [ "$NOTARIZE" = "1" ]; then
		rm -f "$APP_ZIP"
		ditto -c -k --keepParent "$APP" "$APP_ZIP"
		notarize_artifact "$APP_ZIP" "app-$ARCH"
		xcrun stapler staple "$APP"
		xcrun stapler validate "$APP"
	fi

	"$ROOT/Scripts/make-dmg.sh" \
		"$APP" "$DMG" "$VERSION" "$ROOT/Resources/DMG/background.png"
	codesign --force --sign "$IDENTITY" --timestamp "$DMG"
	hdiutil verify "$DMG"

	if [ "$NOTARIZE" = "1" ]; then
		notarize_artifact "$DMG" "dmg-$ARCH"
		xcrun stapler staple "$DMG"
		xcrun stapler validate "$DMG"
		# The same check a downloaded copy will face on a user's Mac.
		EXPECTED_ARCHS="$ARCH" "$ROOT/Scripts/verify-gatekeeper.sh" "$DMG"
	else
		echo "warning: NOTARIZE=0; $DMG is not publishable" >&2
	fi

	(cd "$(dirname "$DMG")" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
	ARTIFACTS+=("$DMG")
done

for DMG in "${ARTIFACTS[@]}"; do
	echo "release artifact: $DMG"
	echo "checksum: $DMG.sha256"
done
