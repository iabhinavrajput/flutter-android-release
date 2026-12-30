#!/usr/bin/env bash
# Tests scripts/sign-apk.sh and scripts/check-apk.sh on a copy of a real APK.
#   tests/sign.sh <apk>
# Needs ANDROID_HOME with build tools, and Java (keytool, apksigner).
set -euo pipefail
cd "$(dirname "$0")/.."
ORIG=$1
: "${ANDROID_HOME:?ANDROID_HOME is not set}"
TOOLS=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 | sort -V | tail -1)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

read -r NAME CODE < <("$TOOLS/aapt2" dump badging "$ORIG" |
  sed -n "s/^package:.*versionCode='\([^']*\)' versionName='\([^']*\)'.*/\2 \1/p")
passed=0
ok() { passed=$((passed + 1)); echo "ok - $1"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
key() { # file, password, alias, name
  keytool -genkeypair -keystore "$1" -storetype PKCS12 -storepass "$2" -alias "$3" \
    -keyalg RSA -keysize 2048 -validity 365 -dname "$4" 2> /dev/null
}
check() { scripts/check-apk.sh "$@" 2> "$WORK/err"; }

key "$WORK/release.jks" pass-123456 release "CN=Test Release"
cp "$ORIG" "$WORK/app.apk"
KEYSTORE_PASSWORD=pass-123456 scripts/sign-apk.sh "$WORK/app.apk" "$WORK/release.jks" > /dev/null
out=$(check "$WORK/app.apk" "$NAME" "$CODE" true) || fail "check after signing: $(cat "$WORK/err")"
grep -qx "signer=CN=Test Release" <<< "$out" || fail "wrong signer: $out"
grep -qx "debug-signed=false" <<< "$out" || fail "a release build is marked as debug"
ok "signs with the release key, and the check reads it back"

"$TOOLS/zipalign" -c -P 16 4 "$WORK/app.apk" > /dev/null || fail "signing broke the 16 KB alignment"
ok "keeps native libraries on 16 KB pages"

SHA=$(sed -n 's/^certificate-sha256=//p' <<< "$out")
COLONS=$(sed 's/../&:/g; s/:$//' <<< "$SHA" | tr '[:lower:]' '[:upper:]')
EXPECTED_SHA256=$COLONS check "$WORK/app.apk" "$NAME" "$CODE" true > /dev/null ||
  fail "the expected certificate was refused: $(cat "$WORK/err")"
EXPECTED_SHA256=00${SHA:2} check "$WORK/app.apk" "$NAME" "$CODE" true > /dev/null &&
  fail "another certificate passed"
ok "accepts exactly the expected certificate, written in any case and with colons"

cp "$ORIG" "$WORK/alias.apk"
KEYSTORE_PASSWORD=pass-123456 scripts/sign-apk.sh "$WORK/alias.apk" "$WORK/release.jks" release > /dev/null ||
  fail "signing with a named alias"
ok "signs with a named alias"

cp "$ORIG" "$WORK/wrong.apk"
before=$(sha256sum "$WORK/wrong.apk")
KEYSTORE_PASSWORD=wrong scripts/sign-apk.sh "$WORK/wrong.apk" "$WORK/release.jks" > /dev/null 2>&1 &&
  fail "a wrong password passed"
[[ $(sha256sum "$WORK/wrong.apk") == "$before" ]] || fail "a failed signing changed the APK"
KEYSTORE_PASSWORD='' scripts/sign-apk.sh "$WORK/wrong.apk" "$WORK/release.jks" > /dev/null 2>&1 &&
  fail "an empty password passed"
ok "a wrong or empty password fails and leaves the APK as it was"

# A JKS keystore can give the key its own password.
keytool -genkeypair -keystore "$WORK/two.jks" -storetype JKS -storepass store-pass-1 -keypass key-pass-22 \
  -alias release -keyalg RSA -keysize 2048 -validity 365 -dname "CN=Two Passwords" 2> /dev/null
cp "$ORIG" "$WORK/two.apk"
KEYSTORE_PASSWORD=store-pass-1 scripts/sign-apk.sh "$WORK/two.apk" "$WORK/two.jks" > /dev/null 2>&1 &&
  fail "a key with its own password was used without that password"
KEYSTORE_PASSWORD=store-pass-1 KEY_PASSWORD=key-pass-22 scripts/sign-apk.sh "$WORK/two.apk" "$WORK/two.jks" > /dev/null ||
  fail "a key with its own password could not be used with it"
out=$(check "$WORK/two.apk" "$NAME" "$CODE" true) || fail "check of the JKS-signed APK: $(cat "$WORK/err")"
grep -qx "signer=CN=Two Passwords" <<< "$out" || fail "wrong signer for the JKS key: $out"
ok "a key with its own password needs KEY_PASSWORD, fails at once without it, and signs with it"

check "$WORK/app.apk" "$NAME" "$((CODE + 1))" true > /dev/null && fail "a wrong build number passed"
check "$WORK/app.apk" 9.9.9 "$CODE" true > /dev/null && fail "a wrong version name passed"
ok "a wrong version name or build number fails"

# A key with the debug key's name stands in for Android's debug key.
key "$WORK/debug.jks" android androiddebugkey "CN=Android Debug,O=Android,C=US"
cp "$ORIG" "$WORK/debug.apk"
KEYSTORE_PASSWORD=android scripts/sign-apk.sh "$WORK/debug.apk" "$WORK/debug.jks" > /dev/null
check "$WORK/debug.apk" "$NAME" "$CODE" true > /dev/null && fail "the debug key passed as a release key"
grep -q "debug key" "$WORK/err" || fail "the error does not name the debug key"
out=$(check "$WORK/debug.apk" "$NAME" "$CODE" false) || fail "a debug build for trying was refused"
grep -qx "debug-signed=true" <<< "$out" || fail "a debug build is not marked as one"
EXPECTED_SHA256=$SHA check "$WORK/debug.apk" "$NAME" "$CODE" false > /dev/null ||
  fail "a debug build without a key was held to the release certificate"
ok "refuses the debug key when a release key was given, marks debug builds, and does not hold them to the release certificate"

head -c 1000 "$ORIG" > "$WORK/broken.apk"
check "$WORK/broken.apk" "$NAME" "$CODE" false > /dev/null && fail "a broken APK passed"
ok "a broken APK fails"

echo "All $passed signing tests passed."
