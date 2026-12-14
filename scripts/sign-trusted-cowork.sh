#!/usr/bin/env bash
set -euo pipefail
: "${SIGN_IDENTITY:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}" "${DESKTOP_SHA:?}"
cd "$GITHUB_WORKSPACE/desktop/packages/cowork"
export CSC_KEYCHAIN="$RUNNER_TEMP/trcc-signing.keychain-db"
export APPLE_API_KEY="$RUNNER_TEMP/AuthKey.p8"
arch="$(node -p process.arch)"
[[ "$arch" = arm64 || "$arch" = x64 ]]
app="$PWD/dist/release-$arch/Trusted Cowork.app"
bin="$app/Contents/MacOS"
id=com.trustedrouter.cowork.opencodedesktop
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$id" ]]
[[ "$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")" = "Trusted Cowork" ]]
[[ "$(find "$app" -type l -print -quit)" = "" ]]
[[ "$(find "$app" -type f | wc -l | tr -d ' ')" = 5 ]]
cpu=arm64
if [[ "$arch" = x64 ]]; then cpu=x86_64; fi
for exe in "Trusted Cowork" cowork-engine cowork-host; do
  [[ -x "$bin/$exe" && "$(lipo -archs "$bin/$exe")" = "$cpu" ]]
done

# Only the bundled JavaScriptCore processes need JIT. The native UI has no entitlements.
sign=(codesign --force --timestamp --options runtime --keychain "$CSC_KEYCHAIN" --sign "$SIGN_IDENTITY")
for exe in cowork-engine cowork-host; do
  "${sign[@]}" --identifier "$id.$exe" --entitlements "$GITHUB_WORKSPACE/signing/scripts/cowork-jit.plist" "$bin/$exe"
  codesign --verify --strict --verbose=2 "$bin/$exe"
done
"${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
notarize() {
  local result="$RUNNER_TEMP/$(basename "$1").notary.json"
  xcrun notarytool submit "$1" --key "$APPLE_API_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait --output-format json > "$result"
  [[ "$(plutil -extract status raw "$result")" = Accepted ]]
}
zip="$RUNNER_TEMP/trusted-cowork.zip"
ditto -c -k --keepParent "$app" "$zip"
notarize "$zip"
xcrun stapler staple "$app"
codesign --verify --deep --strict --verbose=2 "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
root="$RUNNER_TEMP/trusted-cowork-dmg"
mkdir "$root"
ditto "$app" "$root/Trusted Cowork.app"
ln -s /Applications "$root/Applications"
version="$(node -p "require('./package.json').version")"
dmg="$PWD/dist/Trusted-Cowork-$version-mac-$arch.dmg"
hdiutil create -quiet -fs HFS+ -volname 'Trusted Cowork' -srcfolder "$root" "$dmg"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --verbose=2 "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
cd dist
shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256"
node -e 'require("fs").writeFileSync("source-provenance.json", JSON.stringify({desktop:process.env.DESKTOP_SHA,workflow:process.env.GITHUB_SHA,arch:process.arch,channel:"prod"},null,2)+"\n")'
