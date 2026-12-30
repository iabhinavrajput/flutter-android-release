#!/usr/bin/env bash
# Looks into a finished APK instead of trusting the build settings:
# is it the version that was asked for, and who signed it?
#   [EXPECTED_SHA256=...] scripts/check-apk.sh <apk> <version name> <build number> <release key given: true|false>
# Prints key=value lines for GitHub's outputs.
set -euo pipefail
APK=$1
NAME=$2
BUILD=$3
RELEASE_KEY=$4
: "${ANDROID_HOME:?ANDROID_HOME is not set}"
TOOLS=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 | sort -V | tail -1)

BADGING=$("$TOOLS/aapt2" dump badging "$APK")
CODE=$(sed -n "s/^package:.*versionCode='\([^']*\)'.*/\1/p" <<< "$BADGING")
FOUND=$(sed -n "s/^package:.*versionName='\([^']*\)'.*/\1/p" <<< "$BADGING")
if [[ $FOUND != "$NAME" || $CODE != "$BUILD" ]]; then
  echo "The APK is version $FOUND ($CODE), but $NAME ($BUILD) was asked for" >&2
  exit 1
fi

CERTS=$("$TOOLS/apksigner" verify --print-certs "$APK") || { echo "The signature is not valid" >&2; exit 1; }
# Older build tools write "Signer #1 certificate DN:", newer ones "V3.0 Signer: certificate DN:"
SIGNER=$(sed -n 's/^.*certificate DN: //p' <<< "$CERTS" | head -1)
SHA256=$(sed -n 's/^.*certificate SHA-256 digest: //p' <<< "$CERTS" | head -1)
[[ -n $SIGNER && -n $SHA256 ]] || { echo "The APK is not signed" >&2; exit 1; }

# The surest check: the certificate is exactly the one you expect, not just "not the debug key".
# It applies to release builds only: a build without the key (a pull request) is a debug build to try.
EXPECTED=$(tr -d ': ' <<< "${EXPECTED_SHA256:-}" | tr '[:upper:]' '[:lower:]')
if [[ $RELEASE_KEY == true && -n $EXPECTED && $EXPECTED != "$SHA256" ]]; then
  echo "Signed by certificate $SHA256, but $EXPECTED was expected" >&2
  exit 1
fi

# Android's debug key is public: anybody can sign an "update" with it.
DEBUG=false
[[ $SIGNER != *"Android Debug"* ]] || DEBUG=true
if [[ $RELEASE_KEY == true && $DEBUG == true ]]; then
  echo "A release key was given, but the APK carries Android's debug key" >&2
  exit 1
fi

MB=$(awk -v b="$(wc -c < "$APK")" 'BEGIN { printf "%.1f", b / 1048576 }')
SUMMARY="Version $FOUND ($CODE), $MB MB, signed by: $SIGNER"
echo "$SUMMARY" >&2
[[ -z ${GITHUB_STEP_SUMMARY:-} ]] || echo "$SUMMARY" >> "$GITHUB_STEP_SUMMARY"

echo "version-name=$FOUND"
echo "version-code=$CODE"
echo "signer=$SIGNER"
echo "certificate-sha256=$SHA256"
echo "debug-signed=$DEBUG"
