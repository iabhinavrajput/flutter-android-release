#!/usr/bin/env bash
# Tests scripts/distribute.sh against tests/fake_firebase.py. Needs bash, curl, jq and python3.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
SERVER=
stop() { [[ -z $SERVER ]] || { kill "$SERVER" 2>/dev/null; wait "$SERVER" 2>/dev/null || true; }; SERVER=; }
trap 'stop; rm -rf "$WORK"' EXIT

head -c 4096 /dev/urandom > "$WORK/app.apk"
APP_ID=1:123:android:abc
passed=0

start() { # [refuse]
  stop
  rm -f "$WORK/port" "$WORK/log"
  python3 -I tests/fake_firebase.py "$WORK/port" "$WORK/log" "$@" &
  SERVER=$!
  for _ in $(seq 50); do [[ -s $WORK/port ]] && break; sleep 0.1; done
  API="http://127.0.0.1:$(cat "$WORK/port")"
  export API
}
run() { WAIT=0 ACCESS_TOKEN=${TOKEN:-test-token} scripts/distribute.sh "$@" 2> "$WORK/err"; }
fail() { echo "FAIL: $*" >&2; cat "$WORK/err" >&2; exit 1; }
ok() { passed=$((passed + 1)); echo "ok - $1"; }

start
out=$(run "$WORK/app.apk" "$APP_ID" " testers, qa ,," "Fixes the login") || fail "a good upload failed"
grep -qx "release=projects/123/apps/1:123:android:abc/releases/r1" <<< "$out" || fail "no release output: $out"
grep -qx "console-url=https://console.firebase.google.com/fake" <<< "$out" || fail "no console-url: $out"
[[ $(jq -s -c '[.[] | select(.path | endswith(":distribute")) | .json.groupAliases][0]' "$WORK/log") == '["testers","qa"]' ]] ||
  fail "groups were not cleaned up: $(cat "$WORK/log")"
[[ $(jq -s -r '.[] | select(.method == "PATCH") | .json.releaseNotes.text' "$WORK/log") == "Fixes the login" ]] ||
  fail "release notes were not sent"
[[ $(jq -s '.[0].bytes' "$WORK/log") == 4096 ]] || fail "the whole APK was not uploaded"
[[ $(jq -s '[.[] | select(.method == "GET")] | length' "$WORK/log") == 2 ]] || fail "it did not wait for Firebase"
ok "uploads, waits for Firebase, sets the notes and sends to the cleaned-up groups"

start
out=$(run "$WORK/app.apk" "$APP_ID" "" "") || fail "an upload without groups failed"
[[ $(jq -s '[.[] | select(.method == "PATCH" or (.path | endswith(":distribute")))] | length' "$WORK/log") == 0 ]] ||
  fail "it sent notes or groups that were not given"
grep -q "not given to any group" "$WORK/err" || fail "the summary does not say that nobody got it"
ok "without groups and notes it only uploads"

start refuse
run "$WORK/app.apk" "$APP_ID" "testers" "" > /dev/null && fail "a refused upload passed"
grep -q "PERMISSION_DENIED" "$WORK/err" || fail "Firebase's reason is not shown"
ok "fails and shows Firebase's reason when the token is refused"

start
TOKEN=wrong run "$WORK/app.apk" "$APP_ID" "testers" "" > /dev/null && fail "a wrong token passed"
ok "fails with a wrong token"

: > "$WORK/log"
for bad in "123" "1:123:ios:abc" "1:abc:android:abc" "1:123:android:xyz;rm"; do
  run "$WORK/app.apk" "$bad" "" "" > /dev/null && fail "app id \"$bad\" was accepted"
done
[[ ! -s $WORK/log ]] || fail "a bad app id still reached Firebase"
ok "refuses app ids that are not Android app ids, before calling Firebase"

ACCESS_TOKEN="" WAIT=0 scripts/distribute.sh "$WORK/app.apk" "$APP_ID" "" "" > /dev/null 2> "$WORK/err" &&
  fail "an empty token passed"
grep -q "google-github-actions/auth" "$WORK/err" || fail "the error does not say where a token comes from"
ok "an empty token fails and says where to get one"

echo "All $passed distribute tests passed."
