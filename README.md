# flutter-android-release

[![test](https://github.com/iabhinavrajput/flutter-android-release/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/iabhinavrajput/flutter-android-release/actions/workflows/test.yml)

GitHub Actions that take a Flutter app to its Android testers: build a release APK, sign it with your key, check the finished file, and send it through Firebase App Distribution, **with no Google key stored in GitHub**.

| Action | What it does |
|---|---|
| `iabhinavrajput/flutter-android-release/build` | Builds, signs and checks the APK |
| `iabhinavrajput/flutter-android-release/distribute` | Uploads it to Firebase and gives it to tester groups |

They are two actions on purpose: run them in **two jobs**, so the packages that take part in your build never get near the Google token that can send apps to your testers.

Used by [flutter-mobile-cicd](https://github.com/iabhinavrajput/flutter-mobile-cicd), where every merge to `main` is built, signed with its release key and sent to the testers.

## Set up from scratch

You need a Flutter app in a GitHub repository. Steps 1 and 2 give you signed APKs; steps 3 to 5 also send them to testers.

**1. A release key.** Make it once and keep a copy somewhere safe: Android accepts an update only from the same key.

```bash
keytool -genkeypair -keystore release.jks -storetype PKCS12 -alias release \
  -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=My App"
```

In the repository, **Settings → Secrets and variables → Actions**, add two secrets: `ANDROID_KEYSTORE_BASE64` with the output of `base64 -i release.jks`, and `ANDROID_KEYSTORE_PASSWORD`. Then delete the base64 text from your clipboard and terminal.

Optional but better: under **Variables** add `ANDROID_CERT_SHA256` with the line `SHA256:` from `keytool -list -v -keystore release.jks`. It is not secret, and with it only your own key can pass.

**2. A workflow.** `.github/workflows/android.yml`:

```yaml
name: android
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read

jobs:
  android:
    runs-on: ubuntu-latest
    outputs:
      signed: ${{ steps.build.outputs.release-signed }}
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - id: build
        uses: iabhinavrajput/flutter-android-release/build@v1
        with:
          flutter-version: 3.41.6
          # The key only on main: a pull request never sees it and gets a debug build to try.
          keystore-base64: ${{ github.ref == 'refs/heads/main' && secrets.ANDROID_KEYSTORE_BASE64 || '' }}
          keystore-password: ${{ github.ref == 'refs/heads/main' && secrets.ANDROID_KEYSTORE_PASSWORD || '' }}
          expected-certificate-sha256: ${{ vars.ANDROID_CERT_SHA256 }}
          require-release-key: ${{ github.ref == 'refs/heads/main' }}
      - uses: actions/upload-artifact@v7
        with:
          name: apk
          path: ${{ steps.build.outputs.apk }}
```

**3. Firebase.** In the [Firebase console](https://console.firebase.google.com), add an Android app to your project (or use the one you have), open **App Distribution**, and make a tester group, for example `testers`. The app id (`1:<number>:android:<hex>`) is in the app's settings and in `google-services.json`; it is not secret.

**4. Let GitHub send without a key.** Open [Google Cloud Shell](https://shell.cloud.google.com) in the same project and run:

```bash
git clone https://github.com/iabhinavrajput/flutter-android-release.git
flutter-android-release/scripts/setup-firebase-distribution.sh <project id> <owner>/<repository>
```

It allows only `main` of that one repository (add a third argument for another branch), only for App Distribution, and prints the two values for the next step. Running it again changes nothing.

**5. A job that sends.** Add it to the workflow from step 2:

```yaml
  testers:
    needs: android
    if: github.ref == 'refs/heads/main' && needs.android.outputs.signed == 'true'
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write # proves to Google which repository and branch this run belongs to
    steps:
      - uses: actions/download-artifact@v8
        with:
          name: apk
      - id: google
        uses: google-github-actions/auth@v3
        with: # the two values the setup script printed
          workload_identity_provider: projects/<number>/locations/global/workloadIdentityPools/github/providers/repo-<id>
          service_account: github-app-distribution@<project>.iam.gserviceaccount.com
          token_format: access_token
          access_token_lifetime: 600s
      - uses: iabhinavrajput/flutter-android-release/distribute@v1
        with:
          apk: app-release.apk
          firebase-app-id: 1:123456789:android:abc123
          access-token: ${{ steps.google.outputs.access_token }}
          groups: testers
          release-notes: ${{ github.event.head_commit.message }}
```

The examples use tags to stay short. In your own workflows, pin each action to a commit, as a tag can be moved to other code.

## build

| Input | Default | |
|---|---|---|
| `flutter-version` | required | Fixed, so every build uses the same Flutter |
| `working-directory` | `.` | Folder with `pubspec.yaml` |
| `build-number` | run number | Android `versionCode`; Android refuses an update without a higher one |
| `build-name` | from `pubspec.yaml` | Version name, like `1.4.0` |
| `keystore-base64` | empty | Release keystore (PKCS12 or JKS), base64. Empty means a debug build for trying |
| `keystore-password` | empty | Password of the keystore |
| `key-alias` | empty | Needed only when the keystore holds more than one key |
| `key-password` | empty | Only when the key has its own password (possible in JKS) |
| `expected-certificate-sha256` | empty | Your certificate's SHA-256. A release build signed by any other key fails. Not secret |
| `require-release-key` | `false` | `true` fails when no key is given. Set it where you release from |
| `build-args` | empty | More for `flutter build apk`, like `--dart-define=API=...` |

Outputs: `apk`, `version-name`, `version-code`, `signer`, `certificate-sha256`, `release-signed`. All of them are read from the finished APK, not from the settings.

## distribute

| Input | Default | |
|---|---|---|
| `apk` | required | Path of the APK |
| `firebase-app-id` | required | `1:<number>:android:<hex>`; public, it is in `google-services.json` |
| `access-token` | required | From `google-github-actions/auth` with `token_format: access_token` |
| `groups` | empty | Tester groups, comma separated. Empty only uploads |
| `release-notes` | empty | What the testers read |

Outputs: `release` (Firebase's name of it) and `console-url`.

## Choices

| Choice | Why |
|---|---|
| Signed after the build, with `apksigner` | Works with any Flutter app as it is: no `key.properties`, no change to the Gradle files |
| The finished APK is opened and checked | Version, build number and signer are read from the file. A wrong setting cannot slip through as "it built" |
| `expected-certificate-sha256` | "Not the debug key" is a weak check. With this, only your own key passes |
| Android's debug key is refused when a release key was given | The debug key is public: anybody could sign an "update" with it |
| A missing password fails at once | `apksigner` would otherwise wait for someone to type it, and the job would hang until its timeout |
| The key file is deleted at the end, also when a step fails | Nothing of it stays on the runner |
| Inputs reach the scripts only as environment variables | A version, branch name or note cannot run commands ([script injection](https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions#understanding-the-risk-of-script-injections)) |
| No Google key, only a token for ten minutes | GitHub proves which repository and branch a run belongs to; Google gives a short pass for exactly that |
| The pass is bound to the repository's number, not its name | A new repository with an old name, or a fork, gets another number and no pass |
| Two actions, meant for two jobs | The upload job never runs the packages of your build |
| Firebase's own error is shown | "Permission denied" says what to fix; a bare exit code does not |
| Actions used inside are locked to a commit | A tag can be moved to other code |

## Tests

Every pull request runs [`test.yml`](.github/workflows/test.yml):

- Makes a new Flutter app and builds it with the action **three times**: without a key (debug build, asked version), with a throwaway release key and its expected certificate, and without a key but with `require-release-key` (must fail).
- `tests/sign.sh`, 9 checks: a wrong or missing password, a key with its own password, another certificate, the debug key, a broken APK, and that the 16 KB page alignment Google Play needs survives signing.
- `tests/distribute.sh`, 6 checks against a stand-in for Firebase, so no account or network is needed. It looks at what was sent: the whole APK, the notes, the cleaned-up groups, and that a refused token or a wrong app id fails.
- `tests/setup.sh`, 5 checks against a stand-in for `gcloud`: the pass is limited to one repository and branch, only App Distribution is granted, and a second run makes nothing new.
- Every YAML file is read, [actionlint](https://github.com/rhysd/actionlint) checks the workflows, and ShellCheck every script.

Run the scripts' tests on your computer:

```bash
tests/distribute.sh
tests/setup.sh
tests/sign.sh path/to/app-release.apk   # needs ANDROID_HOME and Java
```

## License

[MIT](LICENSE)
