#!/usr/bin/env bash
# Builds the signed release APK for the client demo.
# Usage: mobile/scripts/build-demo-apk.sh https://api.your-demo-host [version-code]
# Signs with the upload key kept outside the repo (default ~/.android/tellus-upload.jks);
# override with TELLUS_UPLOAD_KEYSTORE / TELLUS_UPLOAD_PASSWORD_FILE / TELLUS_UPLOAD_KEY_ALIAS.
set -euo pipefail

api_url="${1:?usage: build-demo-apk.sh https://api-origin [version-code]}"
keystore="${TELLUS_UPLOAD_KEYSTORE:-$HOME/.android/tellus-upload.jks}"
password_file="${TELLUS_UPLOAD_PASSWORD_FILE:-$HOME/.android/tellus-upload.password.txt}"
[ -f "$keystore" ] || { echo "Keystore not found: $keystore" >&2; exit 1; }
[ -f "$password_file" ] || { echo "Password file not found: $password_file" >&2; exit 1; }

password="$(cat "$password_file")"
export TELLUS_UPLOAD_KEYSTORE="$(cygpath -w "$keystore" 2>/dev/null || echo "$keystore")"
export TELLUS_UPLOAD_STORE_PASSWORD="$password" TELLUS_UPLOAD_KEY_PASSWORD="$password"
export TELLUS_UPLOAD_KEY_ALIAS="${TELLUS_UPLOAD_KEY_ALIAS:-tellus-upload}"
export TELLUS_ANDROID_VERSION_CODE="${2:-1}"
export EXPO_PUBLIC_API_URL="$api_url" APP_VARIANT=production NODE_ENV=production

cd "$(dirname "$0")/../android"
./gradlew --no-daemon assembleRelease
echo "APK: $(pwd)/app/build/outputs/apk/release/app-release.apk"
