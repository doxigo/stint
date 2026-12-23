#!/bin/sh
# Builds and installs both apps without Xcode: "Stint.app" (for Teamwork) and "Stint for Keito.app", the same
# source as an app of its own beside it (see `Product` in Models.swift). Always both on this Mac, so a change to the
# code they share never reaches only one. KEITO=0 makes Stint alone, KEITO=1 Stint for Keito alone, and a release
# is always Stint alone.
set -eu
cd "$(dirname "$0")"
both=
[ -n "${KEITO:-}${CI:-}${SIGNING_IDENTITY:-}${UNSIGNED_RELEASE:-}" ] || both=1
[ "${KEITO:-}" != 0 ] || KEITO=
name=Stint bundle_id=com.doxigo.TeamworkTimer binary=TeamworkTimer
if [ -n "${KEITO:-}" ]; then
    name="Stint for Keito" bundle_id=com.doxigo.StintKeito binary=StintKeito
    # Local builds only: Stint updates itself from the first zip of a release, which must stay Stint's.
    if [ -n "${CI:-}${SIGNING_IDENTITY:-}${UNSIGNED_RELEASE:-}" ]; then
        echo "KEITO=1 makes local builds only, no releases." >&2
        exit 1
    fi
fi
if [ -n "${SIGNING_IDENTITY:-}" ]; then
    case "$SIGNING_IDENTITY" in
        "Developer ID Application:"*) ;;
        *) echo "Public builds require a Developer ID Application identity." >&2; exit 1 ;;
    esac
    : "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool Keychain profile}"
fi
# The built-in app's redirect (register the same one in the Developer Portal): stint://oauth/callback through a
# browser sheet (the default), or Teamwork's callback, caught in Stint's own sign-in window.
redirect="${TEAMWORK_REDIRECT:-stint://oauth/callback}"
case "$redirect" in
    https://www.teamwork.com/callback|stint://oauth/callback) ;;
    *) echo "TEAMWORK_REDIRECT must be stint://oauth/callback (default) or https://www.teamwork.com/callback." >&2; exit 1 ;;
esac
if [ -n "${CI:-}" ] && [ -z "${SIGNING_IDENTITY:-}" ] && [ -z "${UNSIGNED_RELEASE:-}" ]; then
    echo "CI app bundles require SIGNING_IDENTITY and NOTARY_PROFILE (or an explicit UNSIGNED_RELEASE=1). No release was produced." >&2
    exit 1
fi
# Command Line Tools only: pin the macOS 26 SDK, because the CLT's macOS 27 SwiftUI needs Xcode's macro
# plugins. With Xcode selected (CI), its own SDK is used.
clt_sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
case "$(xcode-select -p)" in */CommandLineTools) [ -d "$clt_sdk" ] && export SDKROOT="$clt_sdk" ;; esac
# Stint for Keito's products are its own, so switching between the two doesn't rebuild everything.
compile() {
    if [ -n "$1" ]; then swift build -c release --scratch-path .build/keito -Xswiftc -DKEITO; else swift build -c release; fi
}
if [ -n "$both" ]; then
    # Both compile before either is installed: a slip in one leaves both apps as they were.
    compile "" & stint=$!
    compile 1 & keito=$!
    failed=
    wait "$stint" || failed=1
    wait "$keito" || failed=1
    [ -z "$failed" ] || { echo "Nothing was installed: both apps have to compile." >&2; exit 1; }
    KEITO=0 sh ./bundle.sh
    KEITO=1 sh ./bundle.sh
    exit
fi
compile "${KEITO:-}"
products=.build; [ -z "${KEITO:-}" ] || products=.build/keito
app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/release/TeamworkTimer" "$app/Contents/MacOS/$binary"
cp Info.plist "$app/Contents/"
if [ -n "${KEITO:-}" ]; then
    plutil -replace CFBundleIdentifier -string "$bundle_id" "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "$name" "$app/Contents/Info.plist"
    plutil -replace CFBundleExecutable -string "$binary" "$app/Contents/Info.plist"
    plutil -remove CFBundleURLTypes "$app/Contents/Info.plist" # stint:// is Stint's sign-in
fi
# Stint's built-in Teamwork app ("Sign in with Teamwork"), from the environment: CI passes GitHub secrets.
# Only the built copy gets it, never the repo. Without an ID, sign-in offers an API token or your own app.
client_id="${TEAMWORK_CLIENT_ID:-}"
client_secret="${TEAMWORK_CLIENT_SECRET:-}"
installed="/Applications/$name.app"
owner=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$installed/Contents/Info.plist" 2>/dev/null || true)
# A local install without them keeps the installed Stint's client, so a plain ./bundle.sh never drops it.
# Releases (CI, UNSIGNED_RELEASE, SIGNING_IDENTITY) only ever take it from the environment.
if [ -z "${KEITO:-}$client_id$client_secret" ] && [ -z "${CI:-}${SIGNING_IDENTITY:-}${UNSIGNED_RELEASE:-}" ] \
    && [ "${INSTALL:-1}" != 0 ] && [ "$owner" = com.doxigo.TeamworkTimer ]; then
    client_id=$(plutil -extract TeamworkClientID raw "$installed/Contents/Info.plist" 2>/dev/null || true)
    client_secret=$(plutil -extract TeamworkClientSecret raw "$installed/Contents/Info.plist" 2>/dev/null || true)
    [ -z "$client_id" ] || echo "Kept the built-in Teamwork client of $installed."
fi
if [ -z "${KEITO:-}" ] && [ -n "$client_id" ]; then
    plutil -insert TeamworkClientID -string "$client_id" "$app/Contents/Info.plist"
    if [ -n "$client_secret" ]; then
        plutil -insert TeamworkClientSecret -string "$client_secret" "$app/Contents/Info.plist"
    fi
    plutil -insert TeamworkRedirect -string "$redirect" "$app/Contents/Info.plist"
fi
# Drawn by Resources/make-icon.swift. ponytail: a flat .icns has no Dark/tinted variants on macOS 26;
# move it to an Icon Composer icon once Xcode is installed.
cp "Resources/AppIcon${KEITO:+-Keito}.icns" "$app/Contents/Resources/AppIcon.icns"
# Teamwork's and Keito's own logos, on a Mac that has them in .logos/ (git-ignored): for telling the two apps apart
# there. Never in a release: neither company lets others use its logo without permission.
logos=.logos/teamwork; [ -z "${KEITO:-}" ] || logos=.logos/keito
if [ -z "${CI:-}${SIGNING_IDENTITY:-}${UNSIGNED_RELEASE:-}" ] && [ -d "$logos" ]; then
    cp "$logos/AppIcon.icns" "$logos/ServiceMark.svg" "$app/Contents/Resources/"
fi

# Release disk image: the app plus an Applications shortcut to drag it onto.
make_dmg() {
    stage=$(mktemp -d)
    chmod 755 "$stage" # mktemp makes it owner-only; the volume root inherits this
    ditto "$app" "$stage/Stint.app"
    ln -s /Applications "$stage/Applications"
    rm -f "$1"
    hdiutil create -volname "Stint" -srcfolder "$stage" -format UDZO -ov "$1" >/dev/null
    rm -rf "$stage"
}

# Sign with a stable local identity, not ad hoc: an ad-hoc signature changes every build, and macOS then
# treats each build as a new app (Keychain sign-in unreadable, notification permission lost).
# The self-signed identity lives in its own keychain under .signing/ and never touches the login keychain.
if [ -n "${SIGNING_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$app"
    codesign --verify --deep --strict "$app"
    # Apple's flow for disk images: sign the image, notarize it (which covers the app inside), staple it.
    archive="build/Stint.dmg"
    make_dmg "$archive"
    codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$archive"
    if [ -n "${NOTARY_KEYCHAIN:-}" ]; then
        xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --keychain "$NOTARY_KEYCHAIN" --wait
    else
        xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait
    fi
    xcrun stapler staple "$archive"
    xcrun stapler validate "$archive"
    # What Stint updates itself from (Updater.swift): unpacked without mounting an image.
    xcrun stapler staple "$app"
    ditto -c -k --keepParent "$app" build/Stint.zip
    echo "$archive"
    exit 0
fi
# Explicit opt-in only (UNSIGNED_RELEASE=1): an ad-hoc signed, un-notarized archive for a release, used
# until Developer ID secrets exist. Gatekeeper blocks its first launch; the release notes say how to open it.
if [ -n "${UNSIGNED_RELEASE:-}" ]; then
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
    archive="build/Stint.dmg"
    make_dmg "$archive"
    ditto -c -k --keepParent "$app" build/Stint.zip # what Stint updates itself from (Updater.swift)
    echo "$archive"
    exit 0
fi
keychain="$PWD/.signing/dev.keychain-db"
identity="Teamwork Timer Local Signing" # internal; renaming it would mint a new identity (new Keychain prompts)
if [ ! -f "$keychain" ]; then
    mkdir -p .signing
    tmp=$(mktemp -d)
    printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=%s\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' "$identity" > "$tmp/cert.cnf"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$identity" -passout pass:dev -out "$tmp/id.p12" 2>/dev/null \
        || openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$identity" -passout pass:dev -out "$tmp/id.p12"
    security create-keychain -p dev "$keychain"
    security import "$tmp/id.p12" -k "$keychain" -P dev -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k dev "$keychain" >/dev/null
    rm -rf "$tmp"
fi
security unlock-keychain -p dev "$keychain"
codesign --force --keychain "$keychain" --sign "$identity" "$app"
# Install the local build where it belongs (Spotlight, Launchpad, login items). INSTALL=0 skips this.
if [ "${INSTALL:-1}" = 0 ]; then
    echo "$app"
elif [ -e "$installed" ] && [ "$owner" != "$bundle_id" ]; then
    # Never replace another app with the same name.
    echo "$installed is another app (${owner:-unknown}); left it alone. This build is at $app" >&2
    echo "$app"
else
    rm -rf "$installed"
    ditto "$app" "$installed"
    # Builds before the rename installed "Teamwork Timer.app": remove that copy if it is this app.
    legacy="/Applications/Teamwork Timer.app"
    if [ -z "${KEITO:-}" ] && [ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$legacy/Contents/Info.plist" 2>/dev/null || true)" = com.doxigo.TeamworkTimer ]; then
        rm -rf "$legacy"
    fi
    echo "$installed"
fi
