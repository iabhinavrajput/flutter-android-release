#!/usr/bin/env bash
# Tests scripts/setup-firebase-distribution.sh with a stand-in for gcloud that records each call,
# so no Google account is needed. It checks that the pass is limited to one repository and branch.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin"

# The stand-in: "describe" finds nothing the first time (so everything is made),
# and everything once STATE=made.
cat > "$WORK/bin/gcloud" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GCLOUD_LOG"
case "$*" in
  "projects describe"*) echo 424242 ;;
  *" describe "*) [[ ${STATE:-} == made ]] || exit 1 ;;
esac
EOF
chmod +x "$WORK/bin/gcloud"
export PATH="$WORK/bin:$PATH" GCLOUD_LOG="$WORK/log" REPO_ID=1234 RETRY_WAIT=0
passed=0
ok() { passed=$((passed + 1)); echo "ok - $1"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

out=$(scripts/setup-firebase-distribution.sh my-project someone/app)
grep -q "attribute-condition assertion.repository_id == '1234' && assertion.ref == 'refs/heads/main'" "$WORK/log" ||
  fail "the pass is not limited to repository 1234 on main: $(cat "$WORK/log")"
grep -q "workloadIdentityPools/github/attribute.repository_id/1234" "$WORK/log" ||
  fail "the account is not limited to repository 1234"
grep -q -- "--role roles/firebaseappdistro.admin" "$WORK/log" || fail "no App Distribution role"
[[ $(grep -c -- "--role" "$WORK/log") == 2 ]] || fail "it grants more than the two roles"
ok "limits the pass to one repository and main, and grants only App Distribution"

grep -q "workload_identity_provider: projects/424242/locations/global/workloadIdentityPools/github/providers/repo-1234" <<< "$out" ||
  fail "the printed provider is wrong: $out"
grep -q "service_account: github-app-distribution@my-project.iam.gserviceaccount.com" <<< "$out" ||
  fail "the printed account is wrong"
ok "prints the values for google-github-actions/auth"

: > "$WORK/log"
scripts/setup-firebase-distribution.sh my-project someone/app release/1.x > /dev/null
grep -q "assertion.ref == 'refs/heads/release/1.x'" "$WORK/log" || fail "another branch was not used"
ok "takes another branch"

: > "$WORK/log"
STATE=made scripts/setup-firebase-distribution.sh my-project someone/app > /dev/null
! grep -q " create" "$WORK/log" || fail "it made things again that were there: $(grep ' create' "$WORK/log")"
ok "running it again makes nothing new"

: > "$WORK/log"
for args in "my-project" "my-project not-a-repo" "my-project a/b bad;branch"; do
  # shellcheck disable=SC2086 # the words are meant to be split
  scripts/setup-firebase-distribution.sh $args > /dev/null 2>&1 && fail "accepted: $args"
done
REPO_ID=abc scripts/setup-firebase-distribution.sh my-project a/b > /dev/null 2>&1 && fail "accepted REPO_ID=abc"
[[ ! -s $WORK/log ]] || fail "wrong arguments still reached gcloud"
ok "refuses wrong arguments before calling gcloud"

echo "All $passed setup tests passed."
