#!/usr/bin/env bash
set -euo pipefail

arm64_only=false
clean=false
usage="Usage: bash scripts/build-macos-dmg.sh [--arm64] [--clean] <output.dmg>"
output=""
for argument in "$@"; do
  case "$argument" in
    --arm64)
      if [[ "$arm64_only" == true ]]; then
        echo "Duplicate option: --arm64" >&2
        exit 1
      fi
      arm64_only=true
      ;;
    --clean)
      if [[ "$clean" == true ]]; then
        echo "Duplicate option: --clean" >&2
        exit 1
      fi
      clean=true
      ;;
    *.dmg)
      if [[ -n "$output" ]]; then
        echo "Only one output path may be provided." >&2
        exit 1
      fi
      output="$argument"
      ;;
    *)
      echo "$usage" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$output" ]]; then
  echo "$usage" >&2
  exit 1
fi

if [[ "$output" != /* ]]; then
  output="$PWD/$output"
fi
if [[ -e "$output" ]]; then
  echo "Output already exists: $output" >&2
  exit 1
fi

developer_id="${DEVELOPER_ID:-false}"
if [[ "$developer_id" == true ]] &&
  [[ -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" || -z "${ASC_KEY_P8_B64:-}" ]]; then
  echo "Developer ID signing requires ASC_KEY_ID, ASC_ISSUER_ID, and ASC_KEY_P8_B64." >&2
  exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cache="$root/.build/macos-dmg"
mkdir -p "$cache"
# Both architectures use the same checkouts. Serialize builds so --clean
# cannot remove a package while another archive is reading it.
exec 9>>"$cache/build.lock"
lockf 9
if [[ -e "$output" ]]; then
  echo "Output already exists: $output" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/aonsoku-macos.XXXXXX")"
trap 'rm -rf "$work"' EXIT

if [[ "$developer_id" == true ]]; then
  key="$work/AuthKey.p8"
  (umask 077; printf '%s' "$ASC_KEY_P8_B64" | base64 --decode > "$key")
  unset ASC_KEY_P8_B64
  test -s "$key"

  signing_settings=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
else
  signing_settings=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
fi

cd "$root"
bash "$root/scripts/build-core-bundle.sh"
bash "$root/scripts/fetch-quickjs-ng.sh"

archive="$work/Aonsoku.xcarchive"
if [[ "$arm64_only" == true ]]; then
  architectures=arm64
  derived_data="$cache/DerivedData-arm64"
else
  architectures="arm64 x86_64"
  derived_data="$cache/DerivedData-universal"
fi
packages="$cache/SourcePackages"
if [[ "$clean" == true ]]; then
  echo "Cleaning DMG package checkouts and build data for $architectures"
  rm -rf -- "$packages" "$derived_data"
fi
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived_data" -clonedSourcePackagesDirPath "$packages" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
  -archivePath "$archive" -skipMacroValidation \
  ARCHS="$architectures" ONLY_ACTIVE_ARCH=NO \
  AONSOKU_BUILD_HASH="$(git rev-parse --short HEAD)" "${signing_settings[@]}" archive

app="$archive/Products/Applications/Aonsoku.app"
if [[ "$developer_id" == true ]]; then
  cat > "$work/ExportOptions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>destination</key>
  <string>export</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>ZW372988NV</string>
</dict>
</plist>
PLIST

  xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
    -exportOptionsPlist "$work/ExportOptions.plist" -allowProvisioningUpdates \
    -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"

  app="$work/export/Aonsoku.app"
  if ! codesign -dvv "$app" 2>&1 | awk '/^Authority=Developer ID Application:/ { found=1 } END { exit !found }'; then
    echo "Xcode did not export Aonsoku with a Developer ID Application signature." >&2
    exit 1
  fi
fi

xcrun lipo "$app/Contents/MacOS/Aonsoku" -verify_arch arm64
if [[ "$arm64_only" != true ]]; then
  xcrun lipo "$app/Contents/MacOS/Aonsoku" -verify_arch x86_64
fi
codesign --verify --deep --strict --all-architectures "$app"
codesign -d --entitlements - --xml "$app" > "$work/entitlements.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$work/entitlements.plist")" = true

if [[ "$developer_id" == true ]]; then
  # Notarize the cloud-signed app and staple it before putting it in the DMG.
  ditto -c -k --keepParent "$app" "$work/Aonsoku.zip"
  notary_auth=(--key "$key" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
  xcrun notarytool submit "$work/Aonsoku.zip" "${notary_auth[@]}" --wait --timeout 20m \
    --output-format json > "$work/notary-result.json"
  if [[ "$(plutil -extract status raw -o - "$work/notary-result.json")" != Accepted ]]; then
    cat "$work/notary-result.json" >&2
    submission_id="$(plutil -extract id raw -o - "$work/notary-result.json")"
    xcrun notarytool log "$submission_id" "${notary_auth[@]}" >&2
    exit 1
  fi
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
fi

mkdir "$work/image"
ditto "$app" "$work/image/Aonsoku.app"
ln -s /Applications "$work/image/Applications"
mkdir -p "$(dirname "$output")"
hdiutil create -volname Aonsoku -srcfolder "$work/image" -format UDZO -ov "$work/Aonsoku.dmg"
hdiutil verify "$work/Aonsoku.dmg"
mv "$work/Aonsoku.dmg" "$output"
