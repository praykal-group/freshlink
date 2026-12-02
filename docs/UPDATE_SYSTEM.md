# Update System

How a new APK reaches the phones (Section 12 of `PROJECT_IMPLEMENTATION.md`; decisions D-17, D-146, D-171 to D-176).

## 1. What needs a new APK

| Change | Delivery | New APK? |
|--------|----------|----------|
| Backend logic, APIs, server bug fixes | `scripts/deploy.sh` (DEPLOYMENT.md) | No |
| AI model versions | upload the model, update `registry.json`, restart `ml` | No |
| Thresholds, timers, feature flags, master lists, buyers | remote config / masters (Control Tower) | No |
| Screens, navigation, Dart code, native code, permissions, icons | GitHub Release + in-app updater (this document) | **Yes** |

## 2. The flow

```
scripts/release.sh <flavor> <bump>   → release/versions.json + release/notes/<flavor>-<ver>.md
(write the notes)
scripts/release.sh <flavor> --tag    → commit "release(<flavor>): v<ver> (<code>)" + tag <flavor>-v<ver>
git push origin HEAD <flavor>-v<ver>
        │
        ▼
.github/workflows/release-android.yml
  build per-ABI APKs (arm64-v8a, armeabi-v7a, same versionCode, D-146) → isolation check
  → sha256 + size → signing certificate SHA-256 (apksigner) → GitHub Release in RELEASES_REPO
     body = notes + <!-- iccms-release {...} -->   (prerelease when beta)
        │  "release" webhook (HMAC)            │  every 15 min (ETag, 304 = free)
        ▼                                      ▼
POST /api/v1/webhooks/github  ──queue──▶  worker: github-release-sync → app_releases (one row per release × ABI)
        │
        ▼
Phone: GET /api/v1/app/updates?flavor&channel&versionCode&abi  (never the GitHub API)
  → download apkUrl (GitHub asset, or /app/updates/:id/download with the proxy)
  → verify SHA-256, package, versionCode, signing certificate → Android's own install dialog
  → next launch: "Updated to vX" sheet + POST /app/updates/installed
```

## 3. One-time setup

### Releases repository
- Use a **separate public repository** for releases (e.g. `<org>/iccms-releases`, with one commit so tags can be created). Phones then download the APK straight from GitHub.
- A **private** releases repository also works: set `UPDATE_DOWNLOAD_PROXY=true` and phones download through the backend (`GET /api/v1/app/updates/:id/download`, which passes `Range` through so downloads can resume). This uses the server's bandwidth.
- Leaving `RELEASES_REPO` unset publishes into this repository instead (only sensible if it is public).

### GitHub Actions (this repository → Settings → Secrets and variables → Actions)
| Kind | Name | Value |
|------|------|-------|
| secret | `ANDROID_KEYSTORE_BASE64` | `base64 -w0 iccms-upload.jks` (BUILD_GUIDE.md §6) |
| secret | `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` | the upload key's values |
| secret | `APP_ENV_PROD_JSON` | the contents of `client/env/prod.json` (public build values only) |
| secret | `RELEASES_TOKEN` | fine-grained token, **Contents: read and write** on the releases repository only (not needed when releasing into this repository) |
| variable | `RELEASES_REPO` | `<org>/iccms-releases` |
| variable | `SIGNING_CERT_SHA256` | optional: the upload certificate's SHA-256; the workflow fails if an APK is signed with anything else |

GitHub does not allow configuration variables that start with `GITHUB_`, so the workflow uses `RELEASES_REPO`; the backend's `GITHUB_RELEASES_REPO` holds the same value.

The workflow refuses to publish without the keystore secrets (it never publishes a debug-signed APK).

### Backend (SSM, rendered by `scripts/render_env.sh`; see DEPLOYMENT.md)
| Variable | Value |
|----------|-------|
| `GITHUB_RELEASES_REPO` | `<org>/iccms-releases` |
| `GITHUB_TOKEN` | fine-grained token, **Contents: read-only** on the releases repository (5,000 requests/h; 304 answers do not count) |
| `GITHUB_WEBHOOK_SECRET` | 16+ random characters (created by `deploy/aws/provision.sh`) |
| `UPDATE_DOWNLOAD_PROXY` | `false` (public releases repo) or `true` (private) |

Without `GITHUB_TOKEN` and `GITHUB_RELEASES_REPO` the sync is off: no schedule is registered and the manifest serves whatever `app_releases` already holds.

### Webhook (releases repository → Settings → Webhooks)
- Payload URL: `https://api.<domain>/api/v1/webhooks/github`
- Content type: `application/json`; Secret: the `GITHUB_WEBHOOK_SECRET` value
- Events: **Releases** only. GitHub's first `ping` is answered 200; a wrong signature gets 401.

## 4. Releasing

```bash
scripts/release.sh driver minor                    # 1.2.0 → 1.3.0, versionCode + 1, stable
scripts/release.sh driver patch --beta             # prerelease: only phones with "Receive beta updates" see it
scripts/release.sh driver patch --mandatory        # every phone below this version must update
scripts/release.sh driver minor --min-supported 12 # versions below 12 get 426 on every API call
# write release/notes/driver-<ver>.md: one "- item" per line under
#   ### New features / ### Improvements / ### Bug fixes  (leave "- …" for an empty section)
scripts/release.sh driver --tag                    # refuses while the notes are only placeholders
git push origin HEAD driver-v1.3.0
```

- `release.sh` commits as the repository's configured user, with no trailers, and never pushes.
- It refuses to prepare a second release while `release/versions.json` has uncommitted changes, and refuses to tag with other uncommitted changes in the tree.
- To abandon a prepared release before tagging: `git checkout release/versions.json` and delete the notes file.
- **Mandatory** marks this release; `mustUpdate` is true for every phone below it. **min-supported** is stricter: the API answers 426 to older versions on every call (the minimum always comes from the newest *stable* release).

### Metadata comment (written by `scripts/release_meta.py body`)
```
<!-- iccms-release {"flavor":"driver","versionName":"1.3.0","versionCode":13,"minSupportedVersionCode":10,
  "mandatory":false,"channel":"stable","signingCertSha256":"<64 hex>","applicationId":"in.iccms.driver",
  "assets":[{"abi":"arm64-v8a","name":"iccms-driver-1.3.0-13-arm64-v8a.apk","sha256":"…","sizeBytes":33625119},
            {"abi":"armeabi-v7a","name":"iccms-driver-1.3.0-13-armeabi-v7a.apk","sha256":"…","sizeBytes":28311552}]} -->
```
The sync rejects (and logs) a release whose metadata does not parse, whose `applicationId` is not the flavor's, whose `channel` disagrees with GitHub's prerelease flag, or whose asset is missing or has a different size. The older single-APK form (top-level `sha256` + `sizeBytes`, asset `iccms-<flavor>-<ver>-<code>.apk`) is read as one `universal` asset.

## 5. API

| Endpoint | Auth | Notes |
|----------|------|-------|
| `GET /app/updates?flavor=driver&channel=stable&versionCode=12&abi=arm64-v8a` | public | `{current:{versionCode,supported}, latest, updateAvailable, mustUpdate, minSupportedVersionCode, history[]}`. Only that flavor's releases; `beta` includes stable; per versionCode the phone's ABI, else `universal`; without `abi`: arm64-v8a |
| `POST /app/updates/installed` | public | `{deviceId, flavor, fromCode, toCode, status: STARTED/SUCCEEDED/FAILED/REJECTED_INCOMPATIBLE, abi?, reason?}` |
| `GET /app/updates/:id/download` | public | only with `UPDATE_DOWNLOAD_PROXY=true`; streams the asset, `Range` → 206 |
| `POST /webhooks/github` | HMAC `X-Hub-Signature-256` | `release` → queues the sync (202); `ping` → 200 |

`mustUpdate = versionCode < minSupportedVersionCode (newest stable) OR a newer release up to the latest is mandatory`. These paths are exempt from the 426 gate, so an outdated app can always update.

## 6. What the app does (`client/lib/core/updates/`, `ApkInstallerPlugin.kt`)

- **When it checks:** on start (beside the splash, never blocking it), when the app returns to the foreground at most every 6 hours, and from **Settings → App updates → Check now**.
- **States:** `idle → checking → available → downloading → verifying → readyToInstall → installing → installed / failed`.
- **Download:** to `<app support>/updates/<code>.apk.part` with a plain HTTP client (the API token never goes to GitHub); after a network drop it resumes with `Range` (3 automatic retries, then **Retry** continues the same file). Needs size × 2 free space.
- **Verify:** SHA-256 equals the manifest; the native `inspect` reads the APK: package = this app's, versionCode > installed and = the manifest's, signing certificate = the installed app's and = the manifest's. Any mismatch deletes the file, shows "Incompatible update" and reports `REJECTED_INCOMPATIBLE` with the reason (`checksum`, `package`, `version`, `signature`, `manifestCert`, `unreadable`).
- **Install:** if "Install unknown apps" is off for this app, its settings page opens and the install continues when the user comes back. Then a `PackageInstaller` session; Android always shows its own confirmation (**no silent install exists or is attempted**). Same package + same key = update in place, data kept.
- **Mandatory:** `mustUpdate` from the manifest or a 426 from any API call opens a blocking screen with only **Update now** and **Exit**.
- **After the update:** the first launch with a higher versionCode shows "Updated to vX" once, posts `SUCCEEDED`, and deletes old update files.
- **Beta:** "Receive beta updates" (off by default) asks for the `beta` channel, which also includes stable releases.
- The web console and non-Android platforms have no updater (the settings entry is hidden).

## 7. Troubleshooting

| Symptom | Check |
|---------|-------|
| A published release does not appear in the app | worker log `github release skipped` (reason given); the release must not be a draft; prerelease ⇔ `"channel":"beta"`; asset names and sizes must match the metadata. Force a sync: redeliver the webhook from GitHub, or wait ≤ 15 min |
| Webhook deliveries show 401 | the secret differs from `GITHUB_WEBHOOK_SECRET` |
| Webhook deliveries show 503 | `GITHUB_WEBHOOK_SECRET` is not set on the server |
| Worker log `github rate limit low` | another process uses the same token; the sync itself makes ~96 calls/day, mostly free 304s |
| "Incompatible update" with reason `signature` | the APK was signed with another key (e.g. a debug build). Phones can never update across keys: users must uninstall, which loses local data |
| reason `package` | an APK of another flavor was attached to this flavor's release |
| "Android could not install the update" | the install report's `reason` has the PackageInstaller status (e.g. `INSTALL_FAILED_UPDATE_INCOMPATIBLE` = different key, `INSTALL_FAILED_INSUFFICIENT_STORAGE`) |
| Download stops at the same point every time | the asset changed after the release was made (sizes differ): delete and recreate the release |
| Every API call answers 426 | the newest stable release's `minSupportedVersionCode` is above this build: install the update, or (testing) mark that release inactive |

## 8. Verification status (2026-12-02)

Verified here: the backend sync / manifest / webhook / proxy / install reports (unit tests and a live run against the dev database), `release.sh` + `release_meta.py` in a scratch clone (the generated body parses in the backend), `actionlint` on the workflow, the app's updater state machine, resumable download and APK checks (unit and widget tests), and a release build of the driver APKs with `ApkInstallerPlugin.kt` (compiles; isolation check OK).

**Not run yet** (no phone, no releases repository, no production server): the real-device tests of Section 20 M15 — v1.0.0 → v1.0.1 in place with data kept, interrupted download on a real network, wrong-SHA / operator-APK / other-key rejection on a phone, mandatory + 426 on a phone, beta toggle with a real prerelease, the 304 log check against GitHub. See TESTING.md (M15).
