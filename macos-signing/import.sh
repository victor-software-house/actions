#!/bin/sh
# The identities go into a temporary keychain that becomes the only one
# searched, so signing by name finds them and nothing else: codesign takes the
# first matching identity in the search list, whatever --keychain names.
# macos-signing/delete removes it. The notary key goes to a private file whose
# path, with its ids, reaches the next steps through GITHUB_ENV.
set -eu
dir="${RUNNER_TEMP:?run only in a GitHub Actions job}/signing"
keychain="$dir/signing.keychain-db"
password=$(uuidgen)
mkdir -m 700 "$dir"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"

identity() {
  printf %s "$1" | base64 --decode > "$dir/identity.p12"
  security import "$dir/identity.p12" -k "$keychain" -f pkcs12 -P "$2" -T /usr/bin/codesign -T /usr/bin/productbuild -T /usr/bin/security
  rm "$dir/identity.p12"
}
identity "${MACOS_APP_P12_BASE64:?the Environment lacks MACOS_APP_P12_BASE64}" "$MACOS_APP_P12_PASSWORD"
if [ -n "$MACOS_INSTALLER_P12_BASE64" ]; then
  identity "$MACOS_INSTALLER_P12_BASE64" "$MACOS_INSTALLER_P12_PASSWORD"
fi
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"
security find-identity -v "$keychain"

printf %s "${NOTARY_KEY_P8_BASE64:?the Environment lacks NOTARY_KEY_P8_BASE64}" | base64 --decode > "$dir/AuthKey.p8"
{
  echo "NOTARY_KEY_PATH=$dir/AuthKey.p8"
  echo "NOTARY_KEY_ID=$NOTARY_KEY_ID"
  echo "NOTARY_ISSUER_ID=$NOTARY_ISSUER_ID"
} >> "$GITHUB_ENV"

if [ -n "${MACOS_PROVISIONING_PROFILE_BASE64:-}" ]; then
  profile_path="$dir/profile.provisionprofile"
  plist_path="$dir/profile.plist"
  printf %s "$MACOS_PROVISIONING_PROFILE_BASE64" | base64 --decode > "$profile_path"
  security cms -D -i "$profile_path" > "$plist_path"
  team_id=$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$plist_path")
  profile_uuid=$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$plist_path")
  rm -f "$plist_path"
  if [ -z "$team_id" ] || [ -z "$profile_uuid" ]; then
    echo "provisioning profile lacks TeamIdentifier or UUID" >&2
    exit 1
  fi
  case "$profile_uuid" in
    */*|*..*|*[!A-Za-z0-9-]*)
      echo "provisioning profile has invalid UUID: $profile_uuid" >&2
      exit 1
      ;;
  esac
  for profiles_dir in \
    "$HOME/Library/MobileDevice/Provisioning Profiles" \
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    installed_profile="$profiles_dir/$profile_uuid.provisionprofile"
    mkdir -p "$profiles_dir"
    if [ ! -e "$installed_profile" ]; then
      cp "$profile_path" "$installed_profile"
      printf '%s\n' "$installed_profile" >> "$dir/installed-profile"
    fi
  done
  {
    echo "MACOS_TEAM_ID=$team_id"
    echo "MACOS_PROFILE_UUID=$profile_uuid"
    echo "MACOS_PROFILE_PATH=$profile_path"
  } >> "$GITHUB_ENV"
  {
    echo "team-id=$team_id"
    echo "profile-uuid=$profile_uuid"
    echo "profile-path=$profile_path"
  } >> "$GITHUB_OUTPUT"
fi
