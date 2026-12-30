#!/usr/bin/env bash
# Uploads an APK to Firebase App Distribution and gives it to tester groups.
#   ACCESS_TOKEN=... scripts/distribute.sh <apk> <firebase app id> <groups, comma separated> <notes>
# Prints key=value lines for GitHub's outputs.
set -euo pipefail
APK=$1
APP_ID=$2
TESTER_GROUPS=$3
NOTES=$4
: "${ACCESS_TOKEN:?ACCESS_TOKEN is empty: get one with google-github-actions/auth}"
API=${API:-https://firebaseappdistribution.googleapis.com}

# An app id looks like 1:123456789:android:abc123; the middle number is the project.
[[ $APP_ID =~ ^1:([0-9]+):android:[0-9a-f]+$ ]] || {
  echo "\"$APP_ID\" is not a Firebase Android app id (1:<number>:android:<hex>)" >&2
  exit 1
}
APP=projects/${BASH_REMATCH[1]}/apps/$APP_ID

call() { # method, path, more for curl
  local answer
  answer=$(curl -sS --fail-with-body --max-time 300 -X "$1" "$API/$2" \
    -H "Authorization: Bearer $ACCESS_TOKEN" "${@:3}") ||
    { printf 'Firebase refused %s %s\n%s\n' "$1" "$2" "$answer" >&2; return 1; }
  printf %s "$answer"
}

RESULT=$(call POST "upload/v1/$APP/releases:upload" -H "X-Goog-Upload-Protocol: raw" \
  -H "X-Goog-Upload-File-Name: app.apk" -H "Content-Type: application/octet-stream" \
  --data-binary "@$APK")

# Firebase first looks into the app, which takes a while.
for ((try = 0; try < 60; try++)); do
  [[ $(jq -r '.done // false' <<< "$RESULT") != true ]] || break
  sleep "${WAIT:-5}"
  RESULT=$(call GET "v1/$(jq -r .name <<< "$RESULT")")
done
RELEASE=$(jq -r '.response.release.name // empty' <<< "$RESULT")
[[ -n $RELEASE ]] || {
  echo "No release came out of the upload: $(jq -c '.error // .' <<< "$RESULT")" >&2
  exit 1
}

if [[ -n $NOTES ]]; then
  call PATCH "v1/$RELEASE?updateMask=release_notes.text" -H "Content-Type: application/json" \
    -d "$(jq -n --arg text "$NOTES" '{releaseNotes: {text: $text}}')" > /dev/null
fi

# "a, b,,c " becomes ["a","b","c"]
GROUP_LIST=$(jq -cn --arg g "$TESTER_GROUPS" '$g | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))')
if [[ $GROUP_LIST != "[]" ]]; then
  call POST "v1/$RELEASE:distribute" -H "Content-Type: application/json" \
    -d "$(jq -n --argjson groups "$GROUP_LIST" '{groupAliases: $groups}')" > /dev/null
fi

VERSION=$(jq -r '.response.release | "\(.displayVersion) (\(.buildVersion))"' <<< "$RESULT")
if [[ $GROUP_LIST == "[]" ]]; then
  SUMMARY="Uploaded $VERSION to Firebase, not given to any group"
else
  SUMMARY="Sent $VERSION to $(jq -r 'join(", ")' <<< "$GROUP_LIST")"
fi
echo "$SUMMARY" >&2
[[ -z ${GITHUB_STEP_SUMMARY:-} ]] || echo "$SUMMARY" >> "$GITHUB_STEP_SUMMARY"

echo "release=$RELEASE"
echo "console-url=$(jq -r '.response.release.firebaseConsoleUri // empty' <<< "$RESULT")"
