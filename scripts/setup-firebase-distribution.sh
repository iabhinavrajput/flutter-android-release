#!/usr/bin/env bash
# Lets one GitHub repository send apps to Firebase App Distribution, with no stored key.
# Run it once, in Google Cloud Shell (it has gcloud, curl and jq) or anywhere gcloud is signed in:
#
#   scripts/setup-firebase-distribution.sh <Google Cloud project id> <owner/repository> [branch]
#
# GitHub proves with a signed token which repository and branch a run belongs to. Google
# exchanges it for a pass of a few minutes, only for that repository and branch (default main),
# and only for App Distribution. Running it again changes nothing that is already there.
#
# A private repository: set REPO_ID to its number, from
#   gh api repos/<owner>/<repository> --jq .id
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  sed -n '2,13s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
PROJECT=$1
REPOSITORY=$2
BRANCH=${3:-main}
[[ $REPOSITORY =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "Write the repository as owner/name, not \"$REPOSITORY\"" >&2; exit 2; }
[[ $BRANCH =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "\"$BRANCH\" is not a branch name" >&2; exit 2; }

# The repository's number stays when it is renamed or moves, and a new repository with the
# old name gets another number: the pass can never go to somebody else's copy.
if [[ -z ${REPO_ID:-} ]]; then
  REPO_ID=$(curl -fsS "https://api.github.com/repos/$REPOSITORY" | jq -r .id) ||
    { echo "Could not read $REPOSITORY from GitHub. Private? Set REPO_ID." >&2; exit 1; }
fi
[[ $REPO_ID =~ ^[0-9]+$ ]] || { echo "REPO_ID must be a number, not \"$REPO_ID\"" >&2; exit 1; }

NUMBER=$(gcloud projects describe "$PROJECT" --format 'value(projectNumber)')
POOL=github
PROVIDER=repo-$REPO_ID
ACCOUNT=github-app-distribution@$PROJECT.iam.gserviceaccount.com
gcloud config set project "$PROJECT" --quiet

gcloud services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  firebaseappdistribution.googleapis.com

gcloud iam service-accounts describe "$ACCOUNT" > /dev/null 2>&1 ||
  gcloud iam service-accounts create github-app-distribution --display-name "GitHub: send apps to testers"

pool=(--location global)
gcloud iam workload-identity-pools describe "$POOL" "${pool[@]}" > /dev/null 2>&1 ||
  gcloud iam workload-identity-pools create "$POOL" "${pool[@]}" --display-name GitHub
gcloud iam workload-identity-pools providers describe "$PROVIDER" "${pool[@]}" --workload-identity-pool "$POOL" > /dev/null 2>&1 ||
  gcloud iam workload-identity-pools providers create-oidc "$PROVIDER" "${pool[@]}" --workload-identity-pool "$POOL" \
    --display-name "$REPOSITORY" \
    --issuer-uri https://token.actions.githubusercontent.com \
    --attribute-mapping "google.subject=assertion.sub,attribute.repository_id=assertion.repository_id" \
    --attribute-condition "assertion.repository_id == '$REPO_ID' && assertion.ref == 'refs/heads/$BRANCH'"

# A new account is not known everywhere at once, so try again for a minute.
retry() {
  for _ in 1 2 3 4 5 6; do "$@" > /dev/null && return; sleep "${RETRY_WAIT:-10}"; done
  return 1
}
# The account may send apps to testers, and nothing else ...
retry gcloud projects add-iam-policy-binding "$PROJECT" --condition None \
  --member "serviceAccount:$ACCOUNT" --role roles/firebaseappdistro.admin
# ... and only this repository may use it.
retry gcloud iam service-accounts add-iam-policy-binding "$ACCOUNT" --role roles/iam.workloadIdentityUser \
  --member "principalSet://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/$POOL/attribute.repository_id/$REPO_ID"

cat << EOF

Done. Runs of $REPOSITORY on $BRANCH can now send apps to the testers.
Put this into the job that sends (none of it is secret):

    permissions:
      contents: read
      id-token: write
    steps:
      - id: google
        uses: google-github-actions/auth@v3
        with:
          workload_identity_provider: projects/$NUMBER/locations/global/workloadIdentityPools/$POOL/providers/$PROVIDER
          service_account: $ACCOUNT
          token_format: access_token
          access_token_lifetime: 600s
EOF
