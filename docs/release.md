# Releasing the apps

A release is a signed Android App Bundle built for one deployment and uploaded to the Play internal testing and production tracks.
Studio's URL and the Keycloak settings are compiled into the build, so one Play listing serves one deployment; the store build targets the deployment the maintainer runs.
No key, password or token is ever in the repository: they live in GitHub secrets, and only a tag an organization admin created reaches them.
The same tag also builds the iOS app and uploads it to App Store Connect ([iOS release](#ios-release)).

## How a release flows

1. [release-please](https://github.com/googleapis/release-please) (`.github/workflows/release-please.yml`) keeps a release pull request open on `main`.
   It reads the Conventional Commits merged since the last release, picks the next version, raises the build number in `pubspec.yaml` by one, and writes `CHANGELOG.md`.
   Never edit `CHANGELOG.md` or the version in `pubspec.yaml` by hand; `.release-please-manifest.json` holds the last released version and must equal the version name in `pubspec.yaml`.
2. Merging the release pull request tags the release (`v1.2.3`) and creates the GitHub release.
3. That tag starts `.github/workflows/release.yml` on its own, because release-please pushes it with `RELEASE_PLEASE_TOKEN`, a user token, and a user token's push does start other workflows.
   Nothing calls `release.yml`; it has one entry point for a release, the `v*.*.*` tag, so one tag makes one run.
   It used to be called from `release-please.yml` as well, which built and signed the same version twice and uploaded two sets of symbols for one Sentry release; `v1.1.3` ran it both ways before that was removed.
   `test/architecture/android_release_setup_test.dart` fails when `release-please.yml` names `release.yml` again, or when `release.yml` grows back the `workflow_call` entry point that second path needed.
4. `release.yml` checks that the tagged commit is on `main`, that the tag equals the version name in `pubspec.yaml`, and that the build number behind the `+` is above every build number a released tag carries (`tool/release/check_release_version.sh`); it then runs the localization, format and analyze checks, the full test suite with the coverage gate, and the Android JVM tests.
   That build number is Play's version code (`android/app/build.gradle.kts`: `versionCode = flutter.versionCode`), and Play refuses a bundle whose version code it already holds.
   Checked in the first minute of the run, the refusal costs nothing; unchecked, it arrives at the upload step, with the suite run, the bundle signed with the upload key and the Sentry release already created, which is how `v1.1.2` died.
   The check asks Play nothing, because the Play service account lives in the `play-internal` environment and the verify job does not deploy to it; it compares the tag's build number with the build numbers of the other `v*.*.*` tags, which the verify checkout has because it uses `fetch-depth: 0`.
   So it catches a build number that was never raised, one a merge lowered again, and a tag pushed by hand on a commit that still carries a released build number; it does not catch a full re-run of a release whose upload already succeeded, or a version code uploaded from the Play Console by hand, because neither leaves a tag.
   On a dry run there is no tag: the check only reports what a release of that version would run into, and never fails.
5. The build job deploys to the `release-signing` environment, which only `main` and `v*.*.*` tags may use, and checks out the commit the checks ran on.
   It stops when the build would carry a define meant for checks only (see below), or when a release has no `SENTRY_AUTH_TOKEN` (see "Crash symbols").
   It decodes the upload keystore into the runner's temp directory, builds `flutter build appbundle --release --target lib/main/main_prod.dart --obfuscate --split-debug-info=build/debug-info` with the deployment's defines and `-PrequireReleaseSigning=true`, and checks that the bundle's signing certificate has the fingerprint in `ANDROID_UPLOAD_CERT_SHA256`.
   It then uploads the Dart symbols, the obfuscation map and R8's `mapping.txt` to Sentry; a failed upload stops the release.
6. It keeps the bundle and R8's `mapping.txt` for 7 days as the `release-bundle` workflow artifact, and deletes the keystore and the defines file, also when a step failed.
   The artifact holds exactly those two files: the Dart symbols and the obfuscation map in `build/debug-info` go only to Sentry.
   The bundle holds the deployment's URLs and the Sentry DSN compiled in, so anyone who can read the workflow artifacts can read them.
7. The upload job deploys to the `play-internal` environment and uploads the bundle and the mapping once, assigned to both the internal testing and the production tracks.
   The testers have it as soon as the upload ends; the public waits for Google's review of the production release, which the console shows under Publishing overview and which typically takes a few days.
   A production release replaces whatever is already in review, so the review always runs on the newest release.
   It has to be one upload: Play refuses a second upload of the same bundle with "Version code has already been used", which is how the v1.1.2 release failed before `tracks` replaced two `track` steps.
   `test/architecture/release_tracks_test.dart` fails when a second upload step appears, or when either track is dropped from `tracks`.
   The upload carries no release notes: the workflow sends no `whatsNewDirectory`, so Play shows a release with no notes and `CHANGELOG.md` stays the record of what changed.
   Neither environment has a required reviewer: the `refs/tags/v*` ruleset refuses a tag created by anyone but an organization admin, so nothing a workflow pushes reaches the upload key, and a release runs end to end without a human.

A version tag pushed by hand (`git tag v1.2.3 && git push origin v1.2.3`) runs `release.yml` the same way; use it only on a commit of `main` whose `pubspec.yaml` already names that version and carries a build number above the last release's, since step 4 refuses the tag otherwise.
Only an organization admin can push it: the `refs/tags/v*` ruleset refuses a matching tag from anyone else, which is what lets the build and the upload run without a reviewer.
The build number grows with every release because release-please raises it, and Play refuses a bundle whose version code it already has; a tag that does not raise it never reaches the signing key.

A release pull request is an ordinary pull request, because release-please opens it with `RELEASE_PLEASE_TOKEN`, the owner's fine-grained token, so CI runs on it by itself, as it does on any pull request to `main` (`.github/workflows/build_and_test.yml`).
Opened with `GITHUB_TOKEN`, as it was until 2026-10-30, it started no run of its own and sat at "action_required" until a human pressed Approve, six times on that day alone.
Its branch matches no push trigger of that workflow, so CI runs once, as the pull request's checks; `release.yml` runs the same checks again on the tag before anything is built.
Every job of CI declares a `timeout-minutes` and checks out with `persist-credentials: false`, as the release workflows do: CI runs the branch's own Gradle and shell scripts, and nothing in it pushes, tags or calls the API.
`test/architecture/android_release_setup_test.dart` keeps both rules over every workflow file of the repository, so a new workflow is guarded without a change there.

## Release signing

`android/app/build.gradle.kts` reads the upload key from four values, each from its environment variable, else from `android/key.properties`:

| Environment variable | `key.properties` key |
| --- | --- |
| `ANDROID_UPLOAD_STORE_FILE` | `storeFile` |
| `ANDROID_UPLOAD_STORE_PASSWORD` | `storePassword` |
| `ANDROID_UPLOAD_KEY_ALIAS` | `keyAlias` |
| `ANDROID_UPLOAD_KEY_PASSWORD` | `keyPassword` |

A relative store file resolves against `android/`.
`key.properties`, `*.jks` and `*.keystore` are git-ignored, and `test/architecture/android_release_setup_test.dart` fails when one is tracked.
With all four values a release build signs with the upload key; with none it signs with the debug key, so a pull request build needs no secret.
Some of the values but not all fail the build, and `-PrequireReleaseSigning=true` fails it when any is missing.
`-PrequireReleaseSigning=true` also fails a build given a define from `tool/release/check_only_defines.txt`, so a signed build made by hand refuses them as the workflow does.
The build log names the key: `Release build signed with the upload key in <file name>.` or `Release build signed with the debug key.`

A local signed build, with the four values in `android/key.properties` or the environment:

```bash
fvm flutter build appbundle --release --target lib/main/main_prod.dart \
  --dart-define-from-file=<your deployment's defines file> -PrequireReleaseSigning=true
```

## Secrets and variables

The build job signs in one of two GitHub environments, which hold the same names:

- `release-signing`, for every run a `v*.*.*` tag starts, which is how a release-please release arrives too, with the real upload key; only `main` and `v*.*.*` tags may deploy to it.
- `release-dry-run`, for a manual run, with a throwaway key made only for dry runs.

Secrets and variable of each signing environment:

| Name | Kind | What it holds |
| --- | --- | --- |
| `ANDROID_UPLOAD_KEYSTORE_BASE64` | Secret | The keystore file, base64 encoded on one line |
| `ANDROID_UPLOAD_STORE_PASSWORD` | Secret | The keystore password |
| `ANDROID_UPLOAD_KEY_ALIAS` | Secret | The key's alias |
| `ANDROID_UPLOAD_KEY_PASSWORD` | Secret | The key's password |
| `ANDROID_UPLOAD_CERT_SHA256` | Variable | The SHA-256 fingerprint of the key's certificate, which the build compares with the bundle's |
| `SENTRY_AUTH_TOKEN` | Secret | `release-signing` only: the Sentry organization token the symbol upload uses (see "Crash symbols"); never add it to `release-dry-run` |

Secret of the `play-internal` environment:

| Name | What it holds |
| --- | --- |
| `PLAY_SERVICE_ACCOUNT_JSON` | The JSON key of the Play service account |

Repository secrets:

| Name | What it holds |
| --- | --- |
| `RELEASE_PLEASE_TOKEN` | The owner's fine-grained token, which release-please opens the release pull request and pushes the tag with (step 9 of [One-time steps in outside accounts](#one-time-steps-in-outside-accounts)) |
| `SENTRY_DSN` | Optional; the build reports crashes only with it ([crash-reporting.md](crash-reporting.md)) |

Variables of the repository, or of the build job's environment, which override the repository's, name the deployment the build signs in to ([studio.md](studio.md), [oidc.md](oidc.md), [security.md](security.md)):

| Name | Required |
| --- | --- |
| `PROD_API_URL` | Yes |
| `OIDC_ISSUER` | Yes |
| `OIDC_CLIENT_ID` | Yes |
| `OIDC_SCOPE`, `OIDC_AUDIENCE`, `OIDC_PROMPT`, `OIDC_AUTO_REDIRECT`, `OIDC_LOGOUT_HINT` | No |
| `STUDIO_CERT_PINS`, `OIDC_CERT_PINS` | No; pinning ships off |
| `PLATFORM_API_URL`, `PLATFORM_CERT_PINS` | No; Platform mode only, set by the owner after approval (#302's checklist) |
| `SENTRY_ENVIRONMENT`, `SENTRY_DIST` | No; the native Sentry SDK picks them from the build when unset |
| `PLAY_RELEASE_STATUS` | No, and unset today; `completed` by default, so a release reaches the testers and Google's review on its own. Set it to `draft` to park that one upload's release on both tracks in the console instead |

A variable set only on the `release-dry-run` environment reaches dry runs only.
An empty variable is left out of the build, and the build stops when a required one is missing.
The release workflow passes the Platform defines `PLATFORM_API_URL` and `PLATFORM_CERT_PINS` ([platform.md](platform.md)) when they are set.
While `PLATFORM_API_URL` is unset, the store build stays Studio-only.
The app stops at start when `PROD_API_URL`, `OIDC_ISSUER`, `SENTRY_DSN` or `PLATFORM_API_URL` is set but is not an https URL, so the store build only talks to them over https ([security.md](security.md), "Encryption in transit").
Before the build, `tool/release/check_defines.sh` stops the release on the same rule, naming the variable and never its value, so nothing is signed or uploaded with an http value.
It also stops the release on a pin define that breaks a rule of a prod start, or a `PLATFORM_CERT_PINS` without `PLATFORM_API_URL`, naming the define and never a pin ([security.md](security.md), "Certificate pinning").
`OIDC_REDIRECT_SCHEME` is not read, because an Android build only receives its redirect on the scheme of the manifest placeholder.
`SCREEN_CAPTURE_PROTECTION` is not read either, so the store build keeps screen capture protection on, its default in a prod build ([security.md](security.md)).
`APP_LOCK_REQUIRED` is not read, so the store build leaves the app lock to the user ([security.md](security.md), "App lock").

## Crash symbols

A release build is obfuscated: `--obfuscate --split-debug-info=build/debug-info` renames the Dart symbols and moves their debug information out of the bundle, and R8 shrinks and renames the Java and Kotlin classes.
A crash from such a build is readable only in Sentry, which needs three files from the same build:

- the Dart debug symbols (`build/debug-info/app.android-*.symbols`), which turn the Dart stack's addresses into functions, files and lines;
- the obfuscation map (`build/debug-info/obfuscation.map.json`, from `--extra-gen-snapshot-options=--save-obfuscation-map=`), which turns obfuscated Dart type names in issue titles back into the real ones;
- R8's `mapping.txt`, which turns the Java and Kotlin frames of a native event back into the real class and method names.

After the build, the job deletes the upload keystore, so no Sentry step runs while it is on disk.
It then downloads sentry-cli 2.58.6, the version sentry_dart_plugin 3.4.0 pins, and stops unless its SHA-256 equals the hash written in `release.yml`; the plugin itself only logs a binary whose checksum does not match, so the job never lets the plugin download one.
With that binary, [sentry_dart_plugin](https://pub.dev/packages/sentry_dart_plugin) (a dev dependency, run with `dart run sentry_dart_plugin --sentry-define=bin_path=...`) creates the release in Sentry and uploads the Dart symbols.
The plugin would only log a failed upload of the obfuscation map, so `tool/release/upload_dart_symbol_map.sh` uploads it instead, once for each `app.android-*.symbols` file, and fails on any error or when there is no symbols file.
The plugin does not upload an R8 mapping at all, so the same step runs `sentry-cli upload-proguard` with the same binary.
The workflow gives the mapping a new UUID before each build: Gradle writes it into `BuildConfig.SENTRY_PROGUARD_UUID` from `-PsentryProguardUuid`, `NativeSentry.kt` sets it as the native SDK's `proguardUuid`, and `upload-proguard --uuid` uploads the mapping under it, so Sentry matches each event to its mapping.
The release in Sentry is the `version` of `pubspec.yaml`, such as `1.0.0+1`, the release the app reports on both SDKs.
The bundle also carries the native debug symbols that the Android Gradle plugin puts into its `BUNDLE-METADATA` for Play's own crash reports; Play never delivers them to a device, and the installed `libapp.so` holds no debug information.

The plugin's settings come only from the workflow's environment: the organization `libredb-org`, the project `libredb-mobile`, and the token from the `SENTRY_AUTH_TOKEN` secret of the `release-signing` environment.
The repository holds no `sentry.properties` and no `sentry` section in `pubspec.yaml`; `sentry.properties` is git-ignored, and `test/architecture/sentry_release_symbols_test.dart` fails when one is tracked or when a tracked file holds what looks like a Sentry auth token.
The Sentry wizard writes such a file with a token in it, so do not run it in this repository.

Before the build, `tool/release/check_sentry_upload.sh` decides; it is told only whether the secret is set, never its value:

- a release, which is any run a `v*.*.*` tag started, without the secret fails with `The secret SENTRY_AUTH_TOKEN of the release-signing environment is not set`, before anything is built or signed;
- a dry run never uploads, with or without the secret, and says `Dry run: the Dart symbols and the R8 mapping are not uploaded to Sentry` in the log.

To read a crash from a build whose symbols never reached Sentry, such as a dry run's bundle, keep its `build/debug-info` and run `flutter symbolize -i <stack trace file> -d build/debug-info/app.android-arm64.symbols`.

## Check-only defines

Some defines exist only for a check, such as `SENTRY_DEVICE_CHECK`, which crashes the app on purpose to prove the Sentry scrubber on a device.
`tool/release/check_only_defines.txt` lists them, and a store build must never carry one.
Before the build, `tool/release/check_defines.sh` stops the release when one of them is in the build's defines file, or is set as a variable of the repository or of the build job's GitHub environment.
`test/architecture/android_release_setup_test.dart` fails when the app reads a define that is neither in the release's list nor in `check_only_defines.txt`, so a new check-only define has to be listed there.

## One-time steps in outside accounts

Only the maintainer does these, and no value from them is ever written into an issue, a pull request, a commit or a log.

1. Create the upload key on your own machine, for example with `keytool -genkeypair -v -keystore <path>/upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`, and keep a backup of the keystore and its passwords outside the repository.
2. In the Play Console, create the app with the package name `org.libredb.mobile` and enroll it in Play App Signing, so Google holds the app signing key and the upload key can be reset if it is lost.
3. In the repository settings, create the environment `release-signing`, limit its deployment branches and tags to `main` and `v*.*.*`, and add the four signing secrets and `ANDROID_UPLOAD_CERT_SHA256` of the upload key.
   It needs no required reviewer, because the tag ruleset of step 7 refuses a `v*` tag from anyone but an organization admin, so no workflow can start a signed build by pushing a tag.
   `base64 -w0 <path>/upload-keystore.jks` prints the keystore on one line, and `keytool -list -v -keystore <path>/upload-keystore.jks -alias upload` shows the SHA-256 fingerprint.
4. Create the environment `release-dry-run` with the same names for a throwaway keystore made only for dry runs; never put the upload key there.
5. Create the environment `play-internal` and limit its deployment branches and tags to `main` and `v*.*.*`; GitHub would otherwise create it without protection on the first upload job.
6. Add the deployment's variables to the repository.
   Leave `PLAY_RELEASE_STATUS` unset, so an upload reaches the testers on its own; set it to `draft` only to park a release in the console.
7. Add a tag ruleset for `refs/tags/v*` that blocks creating, updating and deleting matching tags, with the organization's admins in its bypass list, so only an admin can cut, move or remove a released tag.
   The creation rule is what lets both environments run without a reviewer: a workflow on another branch with `contents: write` can no longer push a `v*` tag, so nothing it does reaches the upload key.
   GitHub does not accept the GitHub Actions app as a bypass actor, so release-please cannot tag with `GITHUB_TOKEN`; it tags with the owner's fine-grained token in `RELEASE_PLEASE_TOKEN`, which bypasses as an organization admin, and `test/architecture/release_tag_creation_test.dart` fails when that input is lost.
8. In Sentry, open the organization `libredb-org`, go to Settings > Developer Settings > Organization Tokens, and create a token named for this workflow, such as `libredb-mobile release`.
   An organization token can create releases and upload debug files and mappings for the organization's projects, and nothing else.
   Copy it once into the secret `SENTRY_AUTH_TOKEN` of the `release-signing` environment, and never into `release-dry-run`, a file, an issue or a log.
   Without it every release stops before the build; to replace it, create a new token, update the secret, and revoke the old token in Sentry.
9. Create a fine-grained personal access token of the repository's owner, carrying Contents and Pull requests write on this repository and nothing else, and store it as the repository secret `RELEASE_PLEASE_TOKEN`.
   release-please opens the release pull request and pushes the tag with it: the tag is what the creation rule of step 7 lets an organization admin through with, and the pull request is an ordinary one whose CI runs by itself.
   `test/architecture/release_tag_creation_test.dart` fails when that input is lost, which would leave release-please on `GITHUB_TOKEN`, whose tag the ruleset refuses and whose pull request starts no CI run.
   A signed build still needs a `v*` tag, so no pull request, however it was opened, reaches the upload key.
10. Merge the first release pull request, which releases `1.0.0`: `release-please-config.json` sets `"release-as": "1.0.0"` on the `.` package, because the manifest already names `1.0.0` and release-please would otherwise plan the first release as `1.1.0`.
   Merging it tags `v1.0.0` and starts the release; let the build job finish, stop the upload job, download the `release-bundle` artifact, and upload its `app-release.aab` to the internal testing track by hand, because Play accepts no upload through its API before the first one.
   Do not push the tag `v1.0.0` by hand as well, since release-please then cannot create its release of `1.0.0`.
11. Once `v1.0.0` is tagged, remove `release-as` from `release-please-config.json` in a follow-up commit, or every later release pull request stays at `1.0.0`.
   Done; `test/architecture/android_release_setup_test.dart` now fails while `release-as` names a version `CHANGELOG.md` already holds a released section for.
12. In Google Cloud, create a service account, and in the Play Console invite it with release rights on this app only.
13. Store the service account's JSON key as the `PLAY_SERVICE_ACCOUNT_JSON` secret of the `play-internal` environment.
14. Nothing is left to approve: merging a release pull request tags the release, and the build and the upload run on their own.

## Dry run

Start `release.yml` by hand (Actions, Release, Run workflow) on any branch, or run `gh workflow run release.yml --ref <branch>`.
A dry run checks, tests and builds an obfuscated bundle signed with the throwaway key of the `release-dry-run` environment, keeps it as the `release-bundle` artifact, and never uploads, neither to Play nor to Sentry.
It never reaches the upload key, so its bundle cannot go to Play.

## iOS release

The `ios-build` job builds and uploads the iOS app alongside the Android `build`/`upload` jobs, from the same commit and the same dart-defines.
It runs on a macOS runner, and its gates mirror the Android build's:

- A **dry run** (`workflow_dispatch`) runs under `release-dry-run`: it writes the defines, builds the Flutter iOS product and archives it unsigned, which proves the app compiles and archives for the device, and stops.
  It never signs and never uploads.
- A **release** (a `v*.*.*` tag) runs under `release-signing`: it imports the Apple Distribution certificate and the App Store provisioning profile into a throwaway keychain, exports the signed IPA with `ios/ExportOptions.plist`, and uploads it to App Store Connect with the App Store Connect API key.
  Everything sensitive is deleted afterwards.

The archive is built with `CODE_SIGNING_ALLOWED=NO` and signed only at export, because the plugin Swift Packages reject a provisioning profile and the export signs the app alone.
The app is **iPhone-only** (`TARGETED_DEVICE_FAMILY = 1` in the project): it is portrait-locked with no iPad layout, and a universal build is rejected for the missing iPad multitasking orientations (error 90474).

### iOS signing material and secrets

The Apple Distribution certificate (with its private key), the `org.libredb.mobile` App Store provisioning profile and the App Store Connect API key were created once (SEKOYA GRUP, Team `N4HFYSV9M3`).
Their files are kept off the repo; the `release-signing` environment carries them as:

| Secret | What it is |
| --- | --- |
| `APP_STORE_CONNECT_API_KEY_ID` | the App Store Connect API key id |
| `APP_STORE_CONNECT_API_ISSUER_ID` | the key's issuer id |
| `APP_STORE_CONNECT_API_KEY_P8` | the `.p8` private key, verbatim |
| `IOS_DIST_CERTIFICATE_P12_BASE64` | the Apple Distribution certificate and key as a base64 `.p12` |
| `IOS_DIST_CERTIFICATE_PASSWORD` | the `.p12` password |
| `IOS_PROVISIONING_PROFILE_BASE64` | the App Store `.mobileprovision`, base64 |

### What is not in the workflow

The App Store Connect app record, the screenshots, the listing texts, the App Privacy answers, the age rating, the pricing and the submission for review are console steps, not this workflow's; the upload only makes a build available there.
The store screenshots are captured with `integration_test/store_screenshots_test.dart` run through `flutter drive` on a 6.9" iPhone simulator (`build/screenshots/*.png`).

## Platform mode

This is the ordered checklist that takes the store build from Studio-only to Platform mode (epic #298).
Every step says who does it, the owner or an agent, and the gate that has to pass before it.
An agent never sets a variable, starts a workflow, signs, tags, merges a release pull request, uploads, installs from Play or fills a store form; those steps are the owner's.

### What the store build needs

It needs Platform 1.3.0 or later, the first release with `PATCH /api/v1/connections/{id}`, which enabling and disabling a connection uses.
It belongs to the same deployment as `PROD_API_URL` and `OIDC_ISSUER`, because one access token of the client `libredb-mobile` carries both audiences, Studio's and Platform's (libredb-platform `docs/api/v1.md`, "One token serves Studio and Platform").
It is a deployment that serves Platform mode: a Docker or VM installer install with `mobile.enabled: true`, which creates that client with its audience mappers (libredb-platform `installer/README.md`, "Mobile app"), a Helm install of chart 1.3.1 or later with `mobile.enabled: true`, or Railway platform-dev ([platform.md](platform.md#where-platform-mode-works), "Where Platform mode works").
`PLATFORM_API_URL` is that Platform's origin plus `/api` ([platform.md](platform.md#the-defines)), and the release workflow passes it, with `PLATFORM_CERT_PINS`, only when the owner sets it as a variable ([Secrets and variables](#secrets-and-variables)).

### Gates

They pass in this order, and each one holds before the steps that name it:

1. Gate 1: 1.0.0 is released Studio-only through release pull request #212, and `release-as` is gone from `release-please-config.json` ([One-time steps in outside accounts](#one-time-steps-in-outside-accounts), steps 10 and 11).
2. Gate 2: the M10-P and M11-P walkthroughs passed (#251 and #271).
3. Gate 3: the full-system check inside a Platform installer environment passed (#304).
4. Gate 4: the dry run of a Platform-mode bundle passed (#305), steps 1 and 2 below.
   A dry run whose checks all passed ran on 2026-10-26 ahead of gate 1, on the owner's word, from `main` at `de0b6ad` before the 1.0.0 release ([platform.md](platform.md#release-dry-run)).
   Whether it counts for this gate once gate 1 passes, or a new dry run is needed then, is the owner's call, so this gate is not passed yet.
5. Gate 5: the owner's approval to ship Platform mode is recorded in `.team/decisions.md`.

### Steps

1. Owner, after gates 1 to 3: set `PLATFORM_API_URL` as a variable of the `release-dry-run` environment only, and start a dry run ([Dry run](#dry-run)).
   A variable of that environment reaches dry runs only, and a dry run signs with the throwaway key and never uploads.
2. Agent, after the owner's dry run of step 1 has finished: read its run log and check the `release-bundle` artifact on the test phone, as #305 describes; this passes gate 4.
3. Agent, after gates 4 and 5: open the turn-on pull request (#306), which moves the Platform-mode listing drafts into the live listing and makes the Platform-mode Data safety and App access answers the current ones.
4. Owner, after step 3's checks are green: review the turn-on pull request and merge it.
5. Owner, after step 4: move `PLATFORM_API_URL` from `release-dry-run` to the `release-signing` environment or to the repository.
   Leave `PLATFORM_CERT_PINS` unset, as the owner ruled on 2026-10-26, so a certificate renewal cannot break the app; a pin of a default Caddy site breaks at its next renewal ([security.md](security.md#keys-that-outlive-renewals), "Keys that outlive renewals").
6. Owner, after step 4: publish the privacy policy again ([Privacy policy](#privacy-policy)), fill the Data safety form and the App access entry from this page ([Data safety](#data-safety), [App access](#app-access)), enter the demo Platform admin account in the Play Console only, and paste the listing texts from `android/fastlane/metadata/android/`.
7. Owner, after steps 5 and 6: merge the release pull request that release-please opens; the build and the upload then run on their own.
8. Owner, after step 7's upload job has finished: install the build from internal testing on the test phone, because that install uses the phone's Google account, which agents never touch.
9. Agent, after step 8: run the short smoke check of #306 on the test phone, the Studio entry and the Platform entry each signing in to their shell.

### Rolling back Platform mode

1. Owner: halt the release in the Play Console, as [Rolling back](#rolling-back) says.
2. Owner: remove `PLATFORM_API_URL`, and `PLATFORM_CERT_PINS` if it was ever set, from every place it was set: the repository, `release-signing` and `release-dry-run`.
3. Agent, after step 1: open the rollback pull request, which restores the Studio-only listing texts in `android/fastlane/metadata/android/` from the parent of the turn-on pull request's commit, removes the Platform-mode screenshots from `images/phoneScreenshots/` and keeps the Studio ones, and makes the answers for a build without `PLATFORM_API_URL` the current Data safety and App access answers again.
   Its squash commit is a Conventional Commit that release-please lists, such as `fix(release): ship the store build without Platform mode`, so release-please has a commit to release from in step 6.
4. Owner, after step 3's checks are green: review the rollback pull request and merge it.
5. Owner, after step 4: fill the Data safety form and the App access entry with the answers for a build without Platform mode, paste the listing texts from `android/fastlane/metadata/android/` and replace the Play screenshots with the Studio-only ones from its `images/phoneScreenshots/`.
6. Owner, after steps 2 and 5: merge the release pull request that release-please opens; the build and the upload then run on their own, and the release has a higher build number and is Studio-only.

On a device that updates to that build, a stored Platform session is cleared, and the login page shows only the Studio entry with the `platform.not_configured` message (`lib/app/session/session_cubit.dart`; [platform.md](platform.md), M10-P walkthrough step 10).
A stored Studio session is kept.

## Rolling back

Play never accepts a version code lower than one it has, so a bad build is replaced, not taken back.
In the Play Console, open the internal testing track and halt or pause the release so no further tester receives it.
Then fix the problem on `main` and release again; the next release has a higher build number.
The `release-bundle` artifact of each run keeps the exact bundle and mapping for 7 days; Play keeps every uploaded bundle and its mapping after that, and Sentry keeps the release's symbols and mapping.

## Play requirements

Play requires new apps and app updates to target Android 16 (API level 36) from August 31, 2026 ([Play Console Help, target API level requirements](https://support.google.com/googleplay/android-developer/answer/11926878)).
The app's `targetSdk` is `flutter.targetSdkVersion`, which is 36 in Flutter 3.47.8, so it meets the requirement; check it again with each Flutter upgrade.

## Store listing

The texts the Play Console asks for live in the repository, in English and Turkish, so the maintainer copies them instead of writing them.
The App Store listing has its own copies under `ios/fastlane/metadata/`, because App Store Connect asks for different fields, different lengths and a different Turkish locale code ([App Store listing texts](#app-store-listing-texts)).

### Listing texts

`android/fastlane/metadata/android/en-US/` and `tr-TR/` hold `title.txt`, `short_description.txt` and `full_description.txt` in the fastlane metadata layout, so a later pipeline step can upload them.
`test/architecture/play_listing_metadata_test.dart` fails when a text is missing, empty or longer than Play allows (30, 80 and 4000 characters), or when the two locales do not hold the same files.
The texts say only what the app does today, and that it signs in to the deployment it was built for; change them in the same pull request as a feature they name.

The listing for an upcoming feature is drafted under `android/fastlane/drafts/<feature>/`, in the same layout, and passes the same test, which also requires both locales to hold the same listing texts as the live `en-US`.
`android/fastlane/drafts/platform-mode/` holds the listing for the release that turns Platform mode on.
#306 moves it into `android/fastlane/metadata/android/` in that pull request and deletes the draft directory.
A text the feature does not change is a copy of the live one, so the move replaces whole locale directories.
Its phone screenshots are its own, because a draft shows the feature's own pages: the eight under `android/fastlane/drafts/platform-mode/<locale>/images/phoneScreenshots/` are captured from the `main_mock.dart` fixtures, so they carry demo data only (Platform Admin, Example Org, `@example.org` users), and their names carry the order Play shows them in (#309).
`test/architecture/play_screenshot_drafts_test.dart` pins Play's format rules on every draft screenshot, so an alpha channel, a bit depth other than 8, a side outside 320 to 3840 px, a longest side below 1080 or a long-to-short ratio above 2 fails in the repository instead of being refused in the Console.

### App Store listing texts

`ios/fastlane/metadata/en-US/` and `tr/` hold `name.txt`, `subtitle.txt`, `description.txt`, `keywords.txt` and `promotional_text.txt` in the fastlane deliver layout, so a later pipeline step can upload them.
`test/architecture/app_store_listing_metadata_test.dart` fails when a text is missing, empty or longer than App Store Connect allows (30, 30, 4000, 100 and 170 characters), or when the two locales do not hold the same files.

The App Store texts are not a copy of the Play ones, for three reasons.
Connect asks for a subtitle, keywords and a promotional text that Play has no field for, and has no equivalent of Play's short description.
Its Turkish locale is `tr`, where Play says `tr-TR`, so one directory cannot serve both stores.
And the security section differs because the platform does: iOS offers no API to block a screenshot, so the App Store description says that the app switcher preview is blurred and that a screenshot the reader takes still succeeds, while the Play description says the screens are kept out of screenshots ([`docs/security.md`](security.md), "Screen capture").
A claim that holds on one platform and not the other is a false claim in that store, so each listing says only what its own platform does.

The release notes of each version come from the generated `CHANGELOG.md` and are never written by hand.
The screenshots, the 512 px icon and the 1024 by 500 feature graphic are added during the phone walkthrough (#196), from the tool/studio-dev sample data only.

### Privacy policy

[privacy-policy.md](privacy-policy.md) and [privacy-policy.tr.md](privacy-policy.tr.md) are the policy; the maintainer publishes them at a URL of their choice and enters that URL in the Play Console.
Each sentence states something the app does, with its source in [security.md](security.md), [crash-reporting.md](crash-reporting.md), [architecture.md](architecture.md), `lib/features/object_browser/data/repositories/cached_object_browser_repository.dart`, `NativeSentry.kt` with the sentry-android defaults it keeps, or `android/app/src/main/AndroidManifest.xml` and its backup rules.
Update both files and their date in the pull request that changes what the app keeps or sends, and publish them again before that version ships, for example:

- when #202 removes the temporary file of a shared source, drop the sentence that says it can stay;
The policy covers both platforms and says where they differ: the Keystore against the Keychain, and Android's cloud backup being off against iOS keeping the default, where a backup can carry the files but never the key that opens them.
`test/architecture/privacy_policy_platforms_test.dart` fails when a platform-specific passage answers for one platform only, in either language.

### Data safety

The answers below are for a store build with `SENTRY_DSN` set; without it, every row marked "Sentry" is answered No.
The store build signs in to the deployment the maintainer runs, so what the app sends to that Keycloak and Studio counts as collected by the developer.
Sentry processes crash reports on the developer's behalf, which Play does not count as sharing.

Overview:

| Question | Answer | Why |
| --- | --- | --- |
| Does the app collect or share any of the required user data types? | Yes | The access token, the statements sent to Studio, and the Sentry reports |
| Is all user data encrypted in transit? | Yes | A prod build stops at start when `PROD_API_URL`, `OIDC_ISSUER` or `SENTRY_DSN` is not https, refuses a Keycloak discovery document that names an endpoint that is not https, and follows no redirect from Studio ([security.md](security.md), "Encryption in transit") |
| Account creation | The app does not allow users to create an account | Accounts are made in the deployment's Keycloak by the organisation; the app only signs in |
| Can users request that their data is deleted? | Yes | Remove my data in Settings, uninstalling, and info@libredb.org for crash reports |

Data types (none is shared, none is processed ephemerally, and none is optional):

| Category | Data type | Collected | Purposes | Source |
| --- | --- | --- | --- | --- |
| Personal info | Name | Yes | App functionality, Account management | The access token Studio receives carries what the `profile` scope gives, `OIDC_SCOPE` defaulting to `openid profile email` |
| Personal info | Email address | Yes | App functionality, Account management | The same token; Studio names the user by `email` or `preferred_username` ([architecture.md](architecture.md)) |
| Personal info | User IDs | Yes | App functionality, Account management | The same token's subject and username |
| App activity | Other user-generated content | Yes | App functionality | The statements sent to Studio, which Studio may record in its audit and query logs |
| App activity | App interactions | Yes (Sentry) | Analytics | The navigation breadcrumbs of a crash report ([crash-reporting.md](crash-reporting.md)), and the session record sent for each use, since sentry-android 8.61.0 keeps `enableAutoSessionTracking` on and `NativeSentry.kt` does not change it |
| App info and performance | Crash logs | Yes (Sentry) | Analytics | The crash reports |
| App info and performance | Diagnostics | Yes (Sentry) | Analytics | The device context of a report, the session records (start, end, duration, crashed or not) and the traces of `tracesSampleRate = 0.2` (`lib/app/bootstrap/sentry_start.dart`) |
| Device or other IDs | Device or other IDs | Yes (Sentry) | Analytics | sentry-android 8.61.0 sets the user id of every event to a random installation id when the app sets none (`DefaultAndroidEventProcessor.mergeUser`), and the app sets none |
| Location | Approximate location | Yes (Sentry), until the setting below is on | Analytics | Sentry derives a place from the client IP at ingestion ([crash-reporting.md](crash-reporting.md)) |

Approximate location becomes No once 'Prevent Storing of IP Addresses' is on in the Sentry project ([crash-reporting.md](crash-reporting.md), the user's steps).
Every other data type is No: precise location, financial info, health and fitness, messages, photos and videos, audio, files and docs, calendar, contacts, web browsing, and the other app activity and performance types.
The app keeps its drafts and history on the device, which Play does not count as collection.
Object search terms go only to the deployment's Studio, as part of the request, and the app keeps no search history.

#### A build with Platform mode

The answers below are for a store build with `PLATFORM_API_URL` set as well as `SENTRY_DSN`; they replace the answers above only for such a build, and the owner decides whether the store build carries Platform mode (`lib/main/main_prod.dart`).
LibreDB Platform runs in the same deployment the maintainer operates, beside its Keycloak and Studio ([privacy-policy.md](privacy-policy.md)), so the data this page declares as collected in Platform mode counts as collected by the developer and not as shared, for the same reason as Studio above.
What Platform mode adds is the access token sent to Platform, which carries the admin's name, e-mail address, subject and username; the statements sent to Studio and the Sentry rows stay Yes, as in the answers above.
The search text, the grants, changes and removals of access and the enabling or disabling of a connection are sent to the admin's own Platform to carry out the admin's request and are recorded there; by the owner's ruling of 2026-10-26 they are not collected by the publisher, so they are not declared.
Each Why cell reads the Play Console Help definitions of collection (data transmitted off the user's device) and of the data type in that row ([Data safety help](https://support.google.com/googleplay/android-developer/answer/10787469), "Data types").
What Platform mode sends and shows is listed in [privacy-policy.md](privacy-policy.md); nothing of a Platform session is stored on the device ([security.md](security.md), "Removing the app's data").

Overview, Platform mode:

| Question | Answer | Why |
| --- | --- | --- |
| Does the app collect or share any of the required user data types? | Yes | As above, plus the access token sent to Platform, which carries the name, e-mail address and user ids declared below ([privacy-policy.md](privacy-policy.md)) |
| Is all user data encrypted in transit? | Yes | As above, and a prod build also stops at start when a set `PLATFORM_API_URL` is not https (`lib/infrastructure/config/environment.dart`, [security.md](security.md), "Encryption in transit"), which `tool/release/check_defines.sh` checks before the build |
| Account creation | The app does not allow users to create an account | Unchanged: Platform's first answer to an account creates its Platform user record from the existing Keycloak account and takes an admin seat (libredb-platform `docs/api/v1.md`), so the user creates no account in the app |
| Can users request that their data is deleted? | Yes | A Studio session as above; a Platform session keeps nothing on the device, so Settings shows no Remove my data there, and signing out or uninstalling removes the session ([security.md](security.md), "Removing the app's data"); crash reports through info@libredb.org |

Data types, Platform mode (none is shared, none is processed ephemerally, and none is optional):

| Category | Data type | Collected | Purposes | Why and source |
| --- | --- | --- | --- | --- |
| Personal info | Name | Yes | App functionality, Account management | Unchanged from the Studio answer, which the same access token already gives; Platform's identity answer returns the admin's own name (`GET /api/v1/me`). The names of other users that the grant list and the directory search show are received from Platform, not sent from the device. |
| Personal info | Email address | Yes | App functionality, Account management | Unchanged: the access token carries the admin's e-mail address. The app never sends another user's e-mail address; a grant names its user by Keycloak id (libredb-platform `docs/api/v1.md`, `PUT /api/v1/connections/{id}/grants/{subject}`). |
| Personal info | User IDs | Yes | App functionality, Account management | Unchanged: the access token carries the admin's own subject and username. A grant names the user it gives access to by Keycloak id inside the grant request (libredb-platform `docs/api/v1.md`, `PUT /api/v1/connections/{id}/grants/{subject}`), which by the same ruling as Other actions below goes to the admin's own Platform and is not collected by the publisher. |
| App activity | In-app search history | No | | Owner's ruling of 2026-10-26: the directory search text and the audit statement search text are a query sent to the admin's own Platform to answer that search, not collected by the publisher, and the app keeps no search history ([privacy-policy.md](privacy-policy.md)) |
| App activity | Other user-generated content | Yes | App functionality | Unchanged: the statements sent to Studio. Platform mode adds none: a grant holds a user, a level and an expiry chosen from lists, with no free text. |
| App activity | Other actions | No | | Owner's ruling of 2026-10-26: the grants, changes and removals of access and the enabling or disabling of a connection are sent to the admin's own Platform and recorded there (libredb-platform `src/features/connections/lib/grant.repository.ts`, `database-connection.repository.ts`), not collected by the publisher |
| App activity | App interactions | Yes (Sentry) | Analytics | Unchanged: Sentry's breadcrumbs and session records, the same in either mode ([crash-reporting.md](crash-reporting.md)) |
| App info and performance | Crash logs | Yes (Sentry) | Analytics | Unchanged |
| App info and performance | Diagnostics | Yes (Sentry) | Analytics | Unchanged |
| Device or other IDs | Device or other IDs | Yes (Sentry) | Analytics | Unchanged |
| Location | Approximate location | Yes (Sentry), until the setting above is on | Analytics | Unchanged |

Every other data type is No in Platform mode as well: the audit log, the grant list and the directory results are received from Platform and held in memory only ([security.md](security.md)), which is not collection from the device.
Whether the store build carries Platform mode at all stays the owner's decision, made before the owner fills the form in step 6 of [Platform mode](#platform-mode).

### Content rating

The questionnaire's answers, for the category of utility and productivity apps:

- No violence, fear, sexual content, crude humour, profanity, drugs, alcohol, tobacco or gambling.
- Users cannot talk to each other or exchange content through the app, and the app shares no user's location with other users.
- In a build with Platform mode, an admin who gives another user access to a connection, changes it or removes it is not users talking to each other or exchanging content: the grant carries only a user, a level and an expiry, sends the other user no message, and the content of the databases stays in Studio.
- No digital purchases and no unrestricted web browsing.
- The app shows the content of the organisation's own databases; it supplies no content of its own, and the review deployment holds sample data only.

Other declarations: the app contains no ads, its target audience is 18 and over, it is not a news or government app, and it has no financial or health features.

### App access

Every screen needs a sign-in, so the app access entry is "All or some functionality is restricted".
The maintainer creates the demo account in the review deployment's Keycloak, with a Studio role that reaches the sample connections only, and enters its username and password in that entry of the Play Console; neither is ever written into the repository, an issue or a pull request.
The instructions for the entry, which name no host and no password:
Play limits the entry's "Any other information required to access your app" field to 500 characters, so both blocks are
written to fit it; `test/architecture/release_docs_test.dart` fails when either grows past it. A reviewer on a build
that carries the six-screen introduction (#66) meets it before the login page, which is why both blocks open with Skip.


```text
Every screen needs a sign-in. This build uses the publisher's own deployment; sample databases only, no VPN or code.
1. On a new install the app opens on a six-screen introduction. Tap "Skip", bottom left, which every screen carries.
2. Tap "Sign in with SSO" and enter this entry's username and password in the browser.
3. Connections lists the samples; tap one.
4. Browse: open a table, tap "View rows". Sensitive columns are masked.
5. SQL runs statements, e.g. SELECT 1; a write asks to confirm.
```

In a build with `PLATFORM_API_URL` set, the login page has two entries instead of the single SSO button, so the entry gets the instructions below in place of the block above; they name no host, no username and no password.

The maintainer creates a second demo account in the review deployment's Keycloak with Platform's admin role, and enters both accounts in the App access entry of the Play Console.
The admin account takes one admin seat of that deployment's license on its first Platform sign-in, so the license needs a free one.
A Platform admin sees and can change every connection of the install, so the review deployment must hold sample connections only.
The Studio demo account and its grants stay as they are.

```text
Every screen needs a sign-in. This entry gives a Studio account and a Platform admin account. Sample data only.
1. On a new install tap "Skip", bottom left of the six-screen introduction.
2. Tap "Sign in to Studio", enter the Studio account.
3. Connections lists the samples; Browse opens a table, "View rows" shows rows, SQL runs e.g. SELECT 1.
4. Tap the avatar, "Logout", confirm.
5. Tap "Sign in to Platform", enter the admin account. Home, Connections and Audit are read-only for review.
```

`test/architecture/release_docs_test.dart` fails when a double-quoted string inside a `text` block of this section is not a label of `lib/l10n/intl_en.arb`, so a pull request that renames such a label updates these instructions in the same change.

### App Store (Platform mode)

#199 has not written the iOS section of this page yet, so the App Store answers for a build with a Platform target live here until it does and absorbs them.
They are the Play answers of [A build with Platform mode](#a-build-with-platform-mode) and of [App access](#app-access) read into Apple's own forms, App Privacy and App Review Information, and nothing in them is new policy.
The owner enters them in App Store Connect; this page never holds the demo accounts' usernames or passwords.
iOS is released separately on macOS (#199), and the store build stays Studio-only, without `PLATFORM_API_URL`, until the owner approves a Platform target (#306), so these answers wait for that approval.

An iOS release build carries no `SENTRY_DSN` while native scrubbing is missing on iOS ([crash-reporting.md](crash-reporting.md), "Native scrubbing is not done on iOS yet", roadmap M6 and #198).
Every row below that the Play answers mark "Sentry" is therefore answered No in the first iOS build, and becomes Yes only in a build that carries a DSN once that scrubber ships; the Why column says which row that is.

App Privacy, for a build with a Platform target:

| Apple data type | Collected | Purposes | Linked to the user | Used for tracking | Why |
| --- | --- | --- | --- | --- | --- |
| Contact Info, Name | Yes | App Functionality | Yes | No | The access token the deployment's Studio and Platform receive carries what the `profile` scope gives, and Platform's identity answer returns the admin's own name |
| Contact Info, Email Address | Yes | App Functionality | Yes | No | The same token carries the admin's e-mail address; the app never sends another user's |
| Identifiers, User ID | Yes | App Functionality | Yes | No | The same token's subject and username, and the Keycloak id a grant names |
| User Content, Other User Content | Yes | App Functionality | Yes | No | The statements sent to Studio, which Studio may record in its audit and query logs; Platform mode adds no free text |
| Usage Data, Product Interaction | Yes (Sentry) | Analytics | No | No | The navigation breadcrumbs and session records of a crash report, in a build with a DSN |
| Diagnostics, Crash Data | Yes (Sentry) | Analytics | No | No | The crash reports, in a build with a DSN |
| Diagnostics, Performance Data | Yes (Sentry) | Analytics | No | No | The traces of `tracesSampleRate = 0.2`, in a build with a DSN |
| Diagnostics, Other Diagnostic Data | Yes (Sentry) | Analytics | No | No | The device context and the session records, in a build with a DSN |
| Identifiers, Device ID | Yes (Sentry) | Analytics | No | No | The Sentry SDK's own installation id, which the app does not set; what sentry-cocoa records is #198's subject and is not read yet, so this row is the Play answer for Device or other IDs carried over |
| Location, Coarse Location | Yes (Sentry) | Analytics | No | No | Sentry derives a place from the client IP at ingestion, until 'Prevent Storing of IP Addresses' is on in the project ([crash-reporting.md](crash-reporting.md)) |
| Search History | No | | | | Owner's ruling of 2026-10-26: the directory search text and the audit statement search text are a query sent to the admin's own Platform to answer that search, and the app keeps no search history |

Nothing is used to track the user, so Data Used to Track You is empty and the app asks for no tracking permission; every other Apple data type, Health, Fitness, Financial Info, Precise Location, Physical Address, Sensitive Info, Contacts, Photos or Videos, Audio Data, Gameplay Content, Customer Support, Browsing History, Advertising Data and Purchases, is Data Not Collected.
The app offers no account creation, so Apple's account deletion requirement does not apply: accounts are made in the deployment's Keycloak by the organisation, and Settings' "Remove my data" removes what a Studio session kept on the device, while a Platform session keeps nothing ([security.md](security.md), "Removing the app's data").
The app asks for Face ID with `NSFaceIDUsageDescription` in `ios/Runner/Info.plist` only to unlock the app when the app lock is on, and it reads no camera, microphone, photo library, contacts or location permission.

App Review Information, for a build with a Platform target:

Sign-in is required on every screen, so the review needs the two demo accounts of the Play App access entry, a Studio account and a Platform admin account, both created in the review deployment's Keycloak and entered only in App Store Connect.
The admin account takes one admin seat of that deployment's license on its first Platform sign-in, so the license needs a free one, and a Platform admin sees and can change every connection of the install, so the review deployment must hold sample connections only.
The notes name no host, no username and no password:

```text
LibreDB Mobile is a client of LibreDB Studio and LibreDB Platform, so every screen needs a sign-in.
This build signs in to the publisher's own LibreDB deployment, which holds sample databases only; no VPN, code or other setup is needed.
This entry gives two accounts: a Studio account and a Platform admin account.
Sign-in opens the deployment's sign-in page in an in-app browser sheet and returns to the app; the app never sees a database password.
Studio:
1. Open the app and tap "Sign in to Studio".
2. On the sign-in page that opens, enter the Studio account's username and password.
3. The Connections tab lists the sample connections; tap one to open it.
4. The Browse tab shows its objects; open a table and tap "View rows" to see its rows. Columns with sensitive names, such as email, are masked.
5. The SQL tab runs statements on a SQL connection, for example SELECT 1. A statement that may change data asks for confirmation before it runs.
6. Tap the avatar at the top right, tap "Logout" and confirm.
Platform:
7. Tap "Sign in to Platform" and enter the Platform admin account's username and password on the sign-in page.
8. The "Home" tab shows the organization and the signed-in admin.
9. The "Connections" tab lists every connection of the deployment; tap one to see who holds access to it.
10. The "Audit" tab lists the queries Studio ran on these connections; "Filters" narrows the list.
Please do not tap "Add access", "Change access", "Remove access" or "Disable connection": other reviewers use the same sample connections.
```

The labels quoted above are the ones the Play App access block quotes, so a pull request that renames one updates both blocks; `test/architecture/release_docs_test.dart` guards the Play block only, since it reads the "App access" section alone.

## Actions

Every action in every workflow under `.github/workflows/` is pinned to a full commit SHA with its version in a comment, and `test/architecture/android_release_setup_test.dart` fails on a tag or branch reference or a missing version comment.
To update an action, resolve the new tag to its commit with `gh api repos/<owner>/<repo>/git/ref/tags/<tag>` (an annotated tag needs one more lookup of its object) and change the SHA and the comment together.
The upload uses [r0adkll/upload-google-play](https://github.com/r0adkll/upload-google-play), which talks to the Play Developer API with the service account and uploads the mapping file with the bundle.
