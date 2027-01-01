#!/bin/zsh
# Builds "Agent CLI.app" into ./build.
#
#   ./build.sh                 build for this Mac
#   ./build.sh --install       also copy it to ~/Applications
#   ./build.sh --universal     build for Apple silicon and Intel
#   ./build.sh --distribution  universal, signed with Developer ID and timestamped, ready to
#                              notarize (release.sh uses this)
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0 UNIVERSAL=0 DISTRIBUTION=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --universal) UNIVERSAL=1 ;;
    --distribution) DISTRIBUTION=1 UNIVERSAL=1 ;;
    *) echo "usage: $0 [--install] [--universal] [--distribution]" >&2; exit 2 ;;
  esac
done

APP="build/Agent CLI.app"
mkdir -p build
# The "native" build system, because Swift 6.4's default one stamps the app as built with the
# macOS 13 SDK (so newer macOS draws it the old way) and puts both architectures in one folder.
# SwiftPM has deprecated it, so this needs another answer before it's removed.
SWIFT_BUILD=(swift build -c release --build-system native)
if (( UNIVERSAL )); then
  # SwiftPM's own multi-arch build trips over SwiftTerm's build plug-in, so build each
  # architecture on its own and merge them with lipo.
  "${SWIFT_BUILD[@]}" --triple arm64-apple-macosx13.0
  "${SWIFT_BUILD[@]}" --triple x86_64-apple-macosx13.0
  BINARY="build/AgentCLI-universal"
  lipo -create -output "$BINARY" \
    .build/arm64-apple-macosx/release/AgentCLI .build/x86_64-apple-macosx/release/AgentCLI
else
  "${SWIFT_BUILD[@]}"
  BINARY="$("${SWIFT_BUILD[@]}" --show-bin-path)/AgentCLI"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/AgentCLI"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/MenuIcon.png Resources/MenuIcon@2x.png "$APP/Contents/Resources/"
# Sparkle (automatic updates). Its prebuilt framework is already universal.
mkdir -p "$APP/Contents/Frameworks"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework \
  "$APP/Contents/Frameworks/Sparkle.framework"
# App icon: compile the Icon Composer file into Assets.car (Liquid Glass on macOS 26,
# pre-rendered images on older macOS) plus an AppIcon.icns fallback.
xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 13.0 --app-icon AppIcon \
  --output-partial-info-plist "build/AppIcon-partial.plist" >/dev/null 2>&1 \
  || { echo "error: actool couldn't compile Resources/AppIcon.icon (needs Xcode 26 or later)" >&2; exit 1; }
mkdir -p "$APP/Contents/Resources/Fonts"
cp Resources/Fonts/*.ttf Resources/Fonts/OFL.txt "$APP/Contents/Resources/Fonts/"   # Courier Prime Code + its SIL OFL 1.1 license
# SwiftTerm is compiled into the app; its MIT license must ship with it.
mkdir -p "$APP/Contents/Resources/Licenses"
cp .build/checkouts/SwiftTerm/LICENSE "$APP/Contents/Resources/Licenses/SwiftTerm-LICENSE.txt"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Licenses/Sparkle-LICENSE.txt"
cp Resources/Fonts/OFL.txt "$APP/Contents/Resources/Licenses/CourierPrimeCode-OFL.txt"

# Signing.
# - Everyday builds use a stable identity (Developer ID if you have one, else Apple Development)
#   so macOS keeps the permissions you've granted across rebuilds. Ad-hoc signing ("-") changes
#   the app's identity on every build, so macOS asks again.
# - Distribution builds need a Developer ID Application certificate and a secure timestamp.
# - Both use the hardened runtime, which notarization requires.
# Override with SIGN_IDENTITY="<name or SHA-1>".
identities="$(security find-identity -v -p codesigning 2>/dev/null)"
if (( DISTRIBUTION )); then
  IDENTITY="${SIGN_IDENTITY:-$(print -r -- "$identities" | awk '/"Developer ID Application:/ {print $2; exit}')}"
  if [[ -z "$IDENTITY" ]]; then
    echo "error: no Developer ID Application certificate found." >&2
    echo "Create one in Xcode › Settings › Accounts › Manage Certificates… › + › Developer ID Application." >&2
    exit 1
  fi
  TIMESTAMP=(--timestamp)
else
  # Prefer Developer ID, so local builds share the released app's identity and macOS keeps
  # its permissions when you switch between them; fall back to Apple Development.
  IDENTITY="${SIGN_IDENTITY:-$(print -r -- "$identities" | awk '/"Developer ID Application:/ {print $2; exit}')}"
  [[ -n "$IDENTITY" ]] || IDENTITY="$(print -r -- "$identities" | awk '/"Apple Development:/ {print $2; exit}')"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY="-"
    echo "warning: no code-signing certificate found; signing ad-hoc (macOS will re-ask for permissions after each build)" >&2
  fi
  TIMESTAMP=()
fi
# Sign inside out: Sparkle's helpers, then the framework, then the app (Sparkle's documented order).
sign() { codesign --force --options runtime "${TIMESTAMP[@]}" --sign "$IDENTITY" "$@"; }
SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPK/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
sign "$SPK/Autoupdate"
sign "$SPK/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/AgentCLI"))"

if (( INSTALL )); then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Agent CLI.app"
  ditto "$APP" "$HOME/Applications/Agent CLI.app"
  echo "Installed to ~/Applications/Agent CLI.app"
fi
