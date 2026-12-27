# Handover — Fotos for Android

State on 27 Dec 2026. Read this first, then [`README.md`](README.md), [`TESTING.md`](TESTING.md), and [`emulator/README.md`](emulator/README.md).

## Goal

The Android sister of [Fotos for iPhone and iPad](https://github.com/saurabhhbansal/fotos): photos and videos backed up directly to the user's own [Drime](https://drime.cloud) account, with no third-party photo server.

It is built on top of [Immich's mobile app](https://github.com/immich-app/immich) (at `18a49e6`, AGPL-3.0) with a small in-process HTTP server (`mobile/lib/drime/`) answering Immich's API calls from Drime. The server listens only on `127.0.0.1` and requires a per-run secret.

## App identity & signing

- **Application ID:** `dev.saurabhbansal.fotos` (debug suffix `.debug`)
- **App name:** `Fotos`
- **Current version:** `0.1.0-beta.1+1` (`mobile/pubspec.yaml`)
- **Minimum SDK:** Android 26 (Android 8.0)
- **Target architecture for releases:** `android-arm64` (`app-arm64-v8a-release.apk`)
- **Signing key:** stored in GitHub Actions secrets (`ANDROID_KEY`, base64-encoded JKS, alias `fotos`, `ANDROID_KEY_PASSWORD`)
- **Required certificate SHA-256:** `01999c38f33c98edb06af179c7817c1550703ad4d8d070daff74205c2cac8b67` — verified in `.github/workflows/android.yml` on every signed build so updates always install cleanly over earlier builds
- **Update check:** `mobile/lib/drime/app_update.dart` queries GitHub Releases for `saurabhhbansal/fotos-android` and matches releases with an `.apk` asset newer than the installed version (betas sort before the matching release)

## Current build (ready to distribute)

- **Commit:** `e716f3e07b7c2cdf555eb620ea317b3d92cf9303`
- **Workflow run:** `Android build` run `52082560797` — **success**
- **File:** `Fotos-0.1.0-beta.1.apk` (297,592,824 bytes)
- **SHA-256:** `aea6f6dfe65a335dc3b7158a09e041b9349c99cba8dcc20256e271feaeebc7df`
- **Certificate check:** `CHECK same key as before: ok`
- **Startup check (`emulator/start.sh`):**
  - `CHECK the file installs: ok`
  - `CHECK it starts: ok`
  - `CHECK signing in opens the browser: ok`
  - `CHECK no crash: ok`
- **Cache key:** `app-file-e716f3e07b7c2cdf555eb620ea317b3d92cf9303` (served via `.github/workflows/app-file.yml`)

> **Note:** No GitHub Release or tag exists yet. To hand the signed APK to testers without publishing a public release, dispatch `.github/workflows/app-file.yml` with the 40-character `commit` SHA; it uploads `Fotos for Android` as a workflow artifact retained for 7 days (anyone signed in to GitHub can download it).

## Architecture

| Area | Path |
| --- | --- |
| Drime API client & OAuth/token login | `mobile/lib/drime/drime_api.dart`, `drime_login.dart`, `drime_oauth.dart` |
| In-process Immich-compatible server | `mobile/lib/drime/drime_server.dart`, `drime_server_library.dart`, `drime_server_shared.dart`, `drime_server_edits.dart`, `drime_server_duplicates.dart`, `drime_server_featured.dart`, `drime_server_smart.dart`, `drime_server_agents.dart` |
| Library, records & cross-device sync | `mobile/lib/drime/drime_library.dart`, `drime_records.dart`, `shared_notes.dart`, `drime_view_only.dart` |
| Backup proof & storage safety | `mobile/lib/drime/drime_proof.dart`, `restore_originals.dart`, `small_copies.dart`, `phone_copies.dart` |
| Non-destructive edits | `mobile/lib/drime/edit_recipe.dart`, `drime_server_edits.dart` |
| Media details, geocoding, trips, featured | `mobile/lib/drime/drime_media_details.dart`, `drime_place_names.dart`, `trip_rules.dart`, `featured_rules.dart` |
| Shared albums & links | `mobile/lib/drime/shared_albums.dart`, `drime_sharing.dart` |
| On-device search / people / OCR | `mobile/lib/drime/smart/` + ONNX models built by `scripts/models.py` |
| AI assistants (Cloudflare Worker) | `mobile/lib/drime/agents/`, `scripts/agent_server.py` |
| Update checker | `mobile/lib/drime/app_update.dart` |
| Unit tests | `mobile/test/drime/` (includes `fake_drime.dart` and `serve_fake_drime.dart`) |
| Live Drime check | `live_check/` (`.github/workflows/drime-live.yml`) |
| Emulator end-to-end tests | `emulator/` (`.github/workflows/emulator.yml`) |

## CI workflows (GitHub Actions, `ubuntu-24.04`)

| Workflow | File | Trigger | Purpose |
| --- | --- | --- | --- |
| Android build | `.github/workflows/android.yml` | Push touching `pubspec.yaml`, `scripts/codegen.sh`, `scripts/models.*`, or `android.yml`; or manual | Codegen, `dart analyze`, `flutter test test/drime`, build signed `app-arm64-v8a-release.apk`, verify cert, boot APK via `emulator/start.sh`, cache APK under `app-file-<sha>` |
| App file | `.github/workflows/app-file.yml` | Manual (`commit` input, 40-char SHA) | Restores `app-file-<commit>` from cache and uploads it as `Fotos for Android` artifact (7-day retention) |
| Emulator | `.github/workflows/emulator.yml` | Push touching `emulator/**` or `emulator.yml`; or manual | Builds/caches `android-x64` release APK wired to `serve_fake_drime.dart`, runs `emulator/run.sh` + `emulator/drive.py`, uploads screenshots, UI text dumps, `drime.log`, `emulator.log`, and `logcat.txt` |
| Drime live check | `.github/workflows/drime-live.yml` | Push / manual | Tests `mobile/lib/drime/` against the real Drime account (`TEST_TOKEN_DRIME` secret) — prints counts/booleans only (public repo) |

## Verification status

### Drime live check
- Latest run `52077119770` (`4ce3ce4`) — **success**.

### Emulator suite (`emulator/run.sh` + `emulator/drive.py`)
- Graphics switched from SwiftShader (crashed on the Backup switch) to **Mesa + Xvfb** (`for gpu in host lavapipe host` in `emulator/run.sh`).
- `serve_fake_drime.dart` runs directly with `dart --packages=.dart_tool/package_config.json` to avoid slow native builds on CI.
- **Latest run `52093915096` (`d194681`) — success (28 / 28 checks passed):**
  - Start, iPhone detection, view-only timeline, take over (`Back up from here`)
  - Backup switch & byte-for-byte upload of all 6 phone photos
  - Non-destructive edit (`Mono` look) saved next to original in Drime
  - Library pages (`Trips`, `Duplicates`, `People`, `Places`), `Settings` → `AI assistants`
  - Hiding photo noted in Drime for iPhone, removed from phone gallery, and visible inside `Locked Folder` after PIN setup + unlock (keeping its `Mono` edit)
  - Free Up Space with a damaged Drime copy (`PXL_0001.jpg` kept; other 4 moved to trash)
  - Restore originals (4 freed photos restored byte-for-byte to `DCIM/Fotos`; hidden photo kept in Drime)
  - Duplicates (`On this device`, including unbacked-up folders: 2 copies → 1 after `Merge all`)
  - Trash & Restore (deleted photo moved to Drime trash, nothing permanently erased, restored cleanly)
  - Zero unknown Drime requests (`0`), zero crashes

### APK download (`app-file.yml`)
- Run `52093903050` (from `e716f3e07b7c2cdf555eb620ea317b3d92cf9303`) — **success**. Uploaded `Fotos for Android` (`Fotos-0.1.0-beta.1.apk`, SHA-256 `aea6f6dfe65a335dc3b7158a09e041b9349c99cba8dcc20256e271feaeebc7df`, expires `2027-01-03T10:19:21Z`).

## Known minor items & next steps

1. **Distribute beta 1** using `Fotos-0.1.0-beta.1.apk` (run `52093903050`, or re-dispatch `app-file.yml` later) and [`TESTING.md`](TESTING.md).
2. **First GitHub Release** (`v0.1.0-beta.1`) once beta testing feedback is ready, and update `fotos-website` (`src/release.py`) if/when Android launches publicly.
3. **Minor polish items (not release blockers):**
   - Free Up Space result dialog says *"1 stay on this phone"* when count is 1 (singular/plural wording).
   - `refreshSupportedFileExtensions` returns HTTP `501` in logs (harmless in first version).
   - Initial splash screen logs a `401` logout attempt before first sign-in (harmless).
   - Full multi-phone concurrent write sync is not supported yet (second phone defaults to view-only mode with explicit handoff).
