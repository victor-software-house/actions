#!/bin/sh
# Runs pass or fail, so it continues past a missing keychain.
set -u
dir="${RUNNER_TEMP:?run only in a GitHub Actions job}/signing"
if [ -f "$dir/installed-profile" ]; then
  while IFS= read -r installed_profile; do
    if [ -n "$installed_profile" ]; then
      rm -f "$installed_profile"
    fi
  done < "$dir/installed-profile"
fi
security list-keychains -d user -s login.keychain-db
security default-keychain -d user -s login.keychain-db
security delete-keychain "$dir/signing.keychain-db"
rm -rf "$dir"
