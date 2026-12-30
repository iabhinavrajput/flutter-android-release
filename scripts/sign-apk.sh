#!/usr/bin/env bash
# Signs a finished APK with your release key, whatever the app's Gradle files say.
#   KEYSTORE_PASSWORD=... [KEY_PASSWORD=...] scripts/sign-apk.sh <apk> <keystore file> [key alias]
# KEY_PASSWORD is needed only when the key has another password than the keystore (JKS).
# The APK is replaced by the signed one. Passwords are read from the environment,
# never from the command line, so they do not show up in the list of processes.
set -euo pipefail
APK=$1
KEYSTORE=$2
ALIAS=${3:-}
: "${KEYSTORE_PASSWORD:?KEYSTORE_PASSWORD is empty}"
: "${ANDROID_HOME:?ANDROID_HOME is not set}"

# The newest build tools that are installed
TOOLS=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 | sort -V | tail -1)
[[ -x $TOOLS/apksigner ]] || { echo "No apksigner in $ANDROID_HOME/build-tools" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

args=(sign --ks "$KEYSTORE" --ks-pass env:KEYSTORE_PASSWORD --out "$WORK/signed.apk")
[[ -z $ALIAS ]] || args+=(--ks-key-alias "$ALIAS")
[[ -z ${KEY_PASSWORD:-} ]] || args+=(--key-pass env:KEY_PASSWORD)
# apksigner replaces any signature the build put on, such as Android's debug key, and keeps
# the alignment the build made (native libraries on 16 KB pages, which Google Play requires).
# Aligning again after this would break the signature.
# Nothing to read from: a missing password fails at once instead of waiting for someone to type it.
"$TOOLS/apksigner" "${args[@]}" --alignment-preserved "$APK" < /dev/null

mv "$WORK/signed.apk" "$APK"
echo "Signed $APK"
