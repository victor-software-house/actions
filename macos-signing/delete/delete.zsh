#!/bin/zsh -f
# Removes the temporary keychain, notary key, and installed provisioning
# profiles. Runs under if: always(), so cleanup continues past missing files.
emulate -L zsh
setopt nounset

() {
  local -r dir="${RUNNER_TEMP:?run only in a GitHub Actions job}/signing"
  local -r manifest="$dir/installed-profile"

  if [[ -r $manifest ]]; then
    local -a installed=( "${(@f)$(<$manifest)}" )
    local profile_path
    for profile_path in "${installed[@]}"; do
      if [[ -n $profile_path ]]; then
        rm -f "$profile_path"
      fi
    done
  fi

  security list-keychains -d user -s login.keychain-db
  security default-keychain -d user -s login.keychain-db
  security delete-keychain "$dir/signing.keychain-db"
  rm -rf "$dir"
}
