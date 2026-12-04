#!/bin/zsh -f
# Loads CI Developer ID identities, notary key, and an optional profile into a
# temporary keychain. macos-signing/delete removes them.
emulate -L zsh
setopt errexit nounset pipefail

() {
  local -r dir="${RUNNER_TEMP:?run only in a GitHub Actions job}/signing"
  local -r keychain="$dir/signing.keychain-db"
  local -r password="$(uuidgen)"

  import_identity() {
    local -r encoded=$1
    local -r p12_password=$2
    local -r p12_path="$dir/identity.p12"

    print -rn -- "$encoded" | base64 --decode > "$p12_path"
    security import "$p12_path" \
      -k "$keychain" \
      -f pkcs12 \
      -P "$p12_password" \
      -T /usr/bin/codesign \
      -T /usr/bin/productbuild \
      -T /usr/bin/security
    rm -f "$p12_path"
  }

  mkdir -m 700 -p "$dir"
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 21600 "$keychain"
  security unlock-keychain -p "$password" "$keychain"

  import_identity \
    "${MACOS_APP_P12_BASE64:?the Environment lacks MACOS_APP_P12_BASE64}" \
    "${MACOS_APP_P12_PASSWORD:?the Environment lacks MACOS_APP_P12_PASSWORD}"

  if [[ -n ${MACOS_INSTALLER_P12_BASE64:-} ]]; then
    import_identity \
      "$MACOS_INSTALLER_P12_BASE64" \
      "${MACOS_INSTALLER_P12_PASSWORD:?the Environment lacks MACOS_INSTALLER_P12_PASSWORD}"
  fi

  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" > /dev/null
  security list-keychains -d user -s "$keychain"
  security default-keychain -d user -s "$keychain"
  security find-identity -v "$keychain"

  local -r notary_key_path="$dir/AuthKey.p8"
  print -rn -- "${NOTARY_KEY_P8_BASE64:?the Environment lacks NOTARY_KEY_P8_BASE64}" \
    | base64 --decode > "$notary_key_path"

  {
    print -r -- "NOTARY_KEY_PATH=$notary_key_path"
    print -r -- "NOTARY_KEY_ID=$NOTARY_KEY_ID"
    print -r -- "NOTARY_ISSUER_ID=$NOTARY_ISSUER_ID"
  } >> "$GITHUB_ENV"

  if [[ -z ${MACOS_PROVISIONING_PROFILE_BASE64:-} ]]; then
    return
  fi

  local -r profile_path="$dir/profile.provisionprofile"
  local -r plist_path="$dir/profile.plist"
  print -rn -- "$MACOS_PROVISIONING_PROFILE_BASE64" | base64 --decode > "$profile_path"
  security cms -D -i "$profile_path" > "$plist_path"

  local -r team_id="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$plist_path")"
  local -r profile_uuid="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$plist_path")"
  rm -f "$plist_path"

  if [[ -z $team_id || -z $profile_uuid ]]; then
    print -u2 -- "provisioning profile lacks TeamIdentifier or UUID"
    return 1
  fi
  if [[ ! $profile_uuid =~ '^[A-Za-z0-9-]+$' ]]; then
    print -u2 -- "provisioning profile has invalid UUID: $profile_uuid"
    return 1
  fi
  if [[ ! $team_id =~ '^[A-Z0-9]{10}$' ]]; then
    print -u2 -- "provisioning profile has invalid TeamIdentifier: $team_id"
    return 1
  fi

  local -a profiles_dirs=(
    "$HOME/Library/MobileDevice/Provisioning Profiles"
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  )
  local profiles_dir installed_profile
  for profiles_dir in "${profiles_dirs[@]}"; do
    installed_profile="$profiles_dir/$profile_uuid.provisionprofile"
    mkdir -p "$profiles_dir"
    if [[ ! -e $installed_profile ]]; then
      cp "$profile_path" "$installed_profile"
      print -r -- "$installed_profile" >> "$dir/installed-profile"
    fi
  done

  {
    print -r -- "MACOS_TEAM_ID=$team_id"
    print -r -- "MACOS_PROFILE_UUID=$profile_uuid"
    print -r -- "MACOS_PROFILE_PATH=$profile_path"
  } >> "$GITHUB_ENV"

  {
    print -r -- "team-id=$team_id"
    print -r -- "profile-uuid=$profile_uuid"
    print -r -- "profile-path=$profile_path"
  } >> "$GITHUB_OUTPUT"
}
