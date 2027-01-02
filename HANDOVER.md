# Handover — Fotos for Android

State on 27 Dec 2026. Read this first, then [`README.md`](README.md), [`TESTING.md`](TESTING.md), and [`emulator/README.md`](emulator/README.md).

## Goal

The Android sister of [Fotos for iPhone and iPad](https://github.com/saurabhhbansal/fotos): photos and videos backed up directly to the user's own [Drime](https://drime.cloud) account, with no third-party photo server.

It is built on top of [Immich's mobile app](https://github.com/immich-app/immich) (at `18a49e6`, AGPL-3.0) with a small in-process HTTP server (`mobile/lib/drime/`) answering Immich's API calls from Drime. The server listens only on `127.0.0.1` and requires a per-run secret.

## App identity & signing

- **Application ID:** `dev.saurabhbansal.fotos` (debug suffix `.debug`)
- **App name:** `Fotos`
- **Current version:** `0.1.0-beta.1+1` (`mobile/pubspec.yaml`)
- **Minimum SDK:** Android 30 (Android 11): older versions have no trash for photos
- **Target architecture for releases:** `android-arm64` (`app-arm64-v8a-release.apk`)
- **Signing key:** stored in GitHub Actions secrets (`ANDROID_KEY`, base64-encoded JKS, alias `fotos`, `ANDROID_KEY_PASSWORD`)
- **Required certificate SHA-256:** `01999c38f33c98edb06af179c7817c1550703ad4d8d070daff74205c2cac8b67` — verified in `.github/workflows/android.yml` on every signed build so updates always install cleanly over earlier builds
- **Update check:** `mobile/lib/drime/app_update.dart` queries GitHub Releases for `saurabhhbansal/fotos-android` and matches releases with an `.apk` asset newer than the installed version (betas sort before the matching release)

## Current build (ready to distribute)

- **Commit:** `a4f21025f73a465c0ec8db6b7c375d42362fb44c`
- **Workflow run (`arm64`):** `Android build` run `52139258778` — **success**
- **File (`arm64`):** `Fotos-0.1.0-beta.1.apk` (297,526,848 bytes)
- **SHA-256 (`arm64`):** `f98694266804d4848257a2f35da816329838761ab06f9a9036992fa939a70a5f`
- **Workflow run (`x86_64`, Windows/PC emulator):** `Android x86_64 APK` run `52139261472` — **success**
- **File (`x86_64`):** `Fotos-0.1.0-beta.1-x86_64.apk` (403,434,006 bytes)
- **SHA-256 (`x86_64`):** `082ad2ac6b59422a440ea69acb4dc8465020b0ab2b361ef3811d478b61341ee1`
- **Certificate check (both):** `CHECK same key as before: ok`
- **Startup check (`emulator/start.sh`, both):**
  - `CHECK the file installs: ok`
  - `CHECK it starts: ok`
  - `CHECK signing in opens the browser: ok`
  - `CHECK no crash: ok`
- **Cache key (`arm64`):** `app-file-a4f21025f73a465c0ec8db6b7c375d42362fb44c` (served via `.github/workflows/app-file.yml`, run `52142801237`)

> **Note:** No GitHub Release or tag exists yet. To hand the signed APK to testers without publishing a public release, dispatch `.github/workflows/app-file.yml` with the 40-character `commit` SHA; it uploads `Fotos for Android` as a workflow artifact retained for 7 days (anyone signed in to GitHub can download it).

## Architecture

| Area | Path |
| --- | --- |
| Drime API client & OAuth/token login | `mobile/lib/drime/drime_api.dart`, `drime_login.dart`, `drime_oauth.dart` |
| In-process Immich-compatible server | `mobile/lib/drime/drime_server.dart`, `drime_server_library.dart`, `drime_server_shared.dart`, `drime_server_edits.dart`, `drime_server_duplicates.dart`, `drime_server_featured.dart`, `drime_server_categories.dart`, `drime_server_smart.dart`, `drime_server_agents.dart` |
| Library, records & cross-device sync | `mobile/lib/drime/drime_library.dart`, `drime_records.dart`, `shared_notes.dart` |
| Several devices in one library (list, folder of each, workspace) | `mobile/lib/drime/device_list.dart` (rules), `drime_devices.dart`, `drime_server_devices.dart`, `mobile/lib/pages/backup/backup_folder.page.dart` |
| Backup proof & storage safety | `mobile/lib/drime/drime_proof.dart`, `restore_originals.dart`, `small_copies.dart`, `phone_copies.dart` |
| Keeping originals when the library is on a cloud the app can't check (`fotos-library.json`) | `mobile/lib/drime/shared_library.dart`, asked by the server before every proof |
| Non-destructive edits | `mobile/lib/drime/edit_recipe.dart`, `drime_server_edits.dart` |
| Media details, geocoding, trips, featured, media types and utilities | `mobile/lib/drime/drime_media_details.dart`, `drime_place_names.dart`, `trip_rules.dart`, `featured_rules.dart`, `category_rules.dart` |
| Shared albums & links | `mobile/lib/drime/shared_albums.dart`, `drime_sharing.dart` |
| On-device search / people / OCR | `mobile/lib/drime/smart/` + ONNX models built by `scripts/models.py` |
| AI assistants (Cloudflare Worker) | `mobile/lib/drime/agents/`, `scripts/agent_server.py` (the server stays at the last GPL version of the iPhone app's `Resources/agent-server.js`, pinned in the script; a later one is the owner's decision) |
| Update checker | `mobile/lib/drime/app_update.dart` |
| First start, clouds and the menu behind the profile picture | `mobile/lib/presentation/pages/onboarding/`, `pages/cloud/`, `widgets/cloud/`, `widgets/setup/`, `widgets/account/` (the iPhone app is the reference; only Drime can be connected, a store build lists only what works; pCloud and OneDrive marks are our own drawings and need consent or another look before a store build lists them) |
| Photos sliding when the library changes | `mobile/lib/presentation/widgets/timeline/tile_motion.widget.dart` |
| Unit tests | `mobile/test/drime/` (includes `fake_drime.dart` and `serve_fake_drime.dart`) |
| Live Drime check | `live_check/` (`.github/workflows/drime-live.yml`) |
| Emulator end-to-end tests | `emulator/` (`.github/workflows/emulator.yml`) |

## CI workflows (GitHub Actions, `ubuntu-24.04`)

| Workflow | File | Trigger | Purpose |
| --- | --- | --- | --- |
| Android build | `.github/workflows/android.yml` | Push touching `pubspec.yaml`, `scripts/codegen.sh`, `scripts/models.*`, or `android.yml`; or manual | Codegen, `dart analyze`, `flutter test test/drime`, build signed `app-arm64-v8a-release.apk`, verify cert, boot APK via `emulator/start.sh`, cache APK under `app-file-<sha>` |
| Android build, for Google Play | the same, with the tick `play` | Manual | Builds the `.aab` with `scripts/play-build.sh`, looks into it with `scripts/play_check.py`, keeps it under `play-file-<sha>`. Sends nothing to Google |
| App file | `.github/workflows/app-file.yml` | Manual (`commit` input, 40-char SHA; `play` for the `.aab`) | Restores `app-file-<commit>` from cache and uploads it as `Fotos for Android` artifact (7-day retention) |
| Emulator | `.github/workflows/emulator.yml` | Push touching `emulator/**` or `emulator.yml`; or manual (`store`: takes the pictures for Google Play) | Builds/caches `android-x64` release APK wired to `serve_fake_drime.dart`, runs `emulator/run.sh` + `emulator/drive.py`, uploads screenshots, UI text dumps, `drime.log`, `emulator.log`, and `logcat.txt` |
| Drime live check | `.github/workflows/drime-live.yml` | Push / manual | Tests `mobile/lib/drime/` against the real Drime account (`TEST_TOKEN_DRIME` secret) — prints counts/booleans only (public repo) |

## Verification status

### Drime live check
- Latest run `52137610214` (`edf8642`) — **success**.

### Emulator suite (`emulator/run.sh` + `emulator/drive.py`)
- Graphics switched from SwiftShader (crashed on the Backup switch) to **Mesa + Xvfb** (`for gpu in host lavapipe host` in `emulator/run.sh`).
- `serve_fake_drime.dart` runs directly with `dart --packages=.dart_tool/package_config.json` to avoid slow native builds on CI.
- **Latest run `52139264046` (`a4f2102`) — success (28 / 28 checks passed):**
  - Start, iPhone detection, view-only timeline, take over (`Back up from here`)
  - Account sheet shows real **`Drime Storage`** (`1.0 KiB of 1.0 TiB used`) instead of `0 B used / ∞`
  - Backup switch & byte-for-byte upload of all 6 phone photos
  - Non-destructive edit (`Mono` look) saved next to original in Drime
  - Library pages (`Trips`, `Duplicates`, `People`, `Places`), `Settings` → `AI assistants`
  - Hiding photo noted in Drime for iPhone, removed from phone gallery, and visible inside `Locked Folder` after PIN setup + unlock (keeping its `Mono` edit)
  - Free Up Space with a damaged Drime copy (`PXL_0001.jpg` kept with `"1 stays on this phone"`; other 4 moved to trash)
  - Restore originals (4 freed photos restored byte-for-byte to `DCIM/Fotos`; hidden photo kept in Drime)
  - Duplicates (`On this device`, including unbacked-up folders: 2 copies → 1 after `Merge all`)
  - Trash & Restore (deleted photo moved to Drime trash, nothing permanently erased, restored cleanly)
  - Zero unknown Drime requests (`0`), zero crashes

### APK downloads
- **`arm64` (`app-file.yml`):** run `52142801237` (from `a4f2102`) — **success**, `Fotos-0.1.0-beta.1.apk`, SHA-256 `f98694266804d4848257a2f35da816329838761ab06f9a9036992fa939a70a5f`, expires `2027-01-03T17:09:55Z`.
- **`x86_64` (`x64-apk.yml`):** run `52139261472` (from `a4f2102`) — **success**, `Fotos-0.1.0-beta.1-x86_64.apk`, SHA-256 `082ad2ac6b59422a440ea69acb4dc8465020b0ab2b361ef3811d478b61341ee1`, expires `2027-01-10T17:01:32Z`.

## Known minor items & next steps

1. **Distribute beta 1** using `Fotos-0.1.0-beta.1.apk` (run `52142801237`) and [`TESTING.md`](TESTING.md). Windows emulator testers use `Fotos-0.1.0-beta.1-x86_64.apk` (run `52139261472`).
2. **First GitHub Release** (`v0.1.0-beta.1`) once beta testing feedback is ready, and update `fotos-website` (`src/release.py`) if/when Android launches publicly.
3. **Minor polish / cleanup items (not release blockers):**
   - `refreshSupportedFileExtensions` returns HTTP `501` in logs (harmless in first version).
   - Initial splash screen logs a `401` logout attempt before first sign-in (harmless).
   - Larger dead-code / unused-package cleanup (Partners, Immich Shared Links, Activities, Change Password/Passkeys, Networking/Proxy/SSL Cert, Profile Picture Crop, Cast, Immich What's New, unused pubspec packages) can be done in a dedicated follow-up PR.

## Several devices in one library (#39, #136)

- The files shared with the iPhone app are described in `docs/devices-format.md` of the `fotos` repository. Change them there first.
- `<app files>/devices.json` holds this phone's ID, name, library (workspace), folder and every backup folder it ever knew. Never drop it on an
  update: without it a phone could take another folder.
- An update keeps the folder a phone backed up to (its own backup must have sent something there, or be switched on). If two phones shared one
  folder, the first to update keeps it and the other one gets a new one. Nothing is moved and nothing is sent again.
- The entry in `fotos-devices.json` is written after the person has answered the question about the backup. A folder is made with the first upload.
- One library is one Drime workspace, chosen after signing in. Shared albums and the AI assistants stay in the personal workspace.
- The backup waits (status `folderIsGone`) when a chosen folder is no longer in Drime. It never goes elsewhere by itself.
- An edited picture that was replaced stays in Drime while other devices are known, since they may still show it.
- Phone and Drime copies in the folders of other devices are matched by name and size only for showing, never for deleting or freeing.
- All phones of one Drime account, Android or iPhone, can share one assistants' server (#181). A further phone joins with a code that a
  connected one shows; only one phone writes the list and applies changes, named in `agent-writer-v1.json` in the agent folder, and another one
  takes over only when its owner asks. The rules are section 8b of `docs/mcp-format.md` in the `fotos` repository: change them there first. The
  code holds the server's keys, so it is never written to Drime or to a log. Not tried with two real phones yet.
- Not tried with two real phones yet.

## Google Play (#42 to #60)

- Everything for the store is in [`docs/play-store/`](docs/play-store/README.md), with a list of what only the owner can do. Nothing is published.
- One switch makes the build for the store: `FOTOS_STORE=play` in the environment (Gradle) and as `--dart-define` (`isFromPlay` in `app_update.dart`). It has no update check and no link to the website's start page.
- Tips through Google's billing are only in that build (`src/play/`, `drime/tips.dart`; decided by the owner on 31 December 2026). They unlock nothing. Set-up and what is untried: `docs/play-store/tips.md`.
- `scripts/play_check.py` holds the list of permissions. A package that brings a new one stops the build for the store.
- Photos: `askForPhotos` shows the app's own page before Android's question. "Not now" is kept (`StoreKey.photosNotNow`) and nothing asks again by itself.
- Faces are only looked for after a yes (`SmartStore.mayFindPeople`, table `choice`). Who had people before the question keeps them, and is asked once; until then no new faces are looked for. Without a yes a picture is marked `without_faces` and
  looked at again after one.
- Shared albums: whom somebody blocks and what they hide is in `shared-hidden.json` and, one file per device, in `Fotos/Shared/shared-hidden-<device>.json` in Drime, in the iPhone app's format. Never lose it: a blocked person would come back.
- No foreground service starts by itself. A backup started with a tap is a user-initiated job (Android 14 on).
- Casting and the backup by the name of the Wi-Fi are gone, with the permissions they needed.
- The pages the app links to are in `fotos-website` under `/android/` (pull request 4 there). They go online with the next version; until then the links in a build from here lead nowhere.

## Hidden photos and the trash

- The locked folder and the trash open with the phone's own lock (`LockedGuard`), and close when the app is left (`LockedView`). The PIN of
  earlier versions is asked for only on a phone without a lock. A phone with neither opens them right away.
- The trash also shows deleted photos that are hidden. Restoring one puts it back into the locked folder.
- When the list of hidden photos in Drime can't be read, its older copies and this phone's own marks count, the backup goes on, and the locked
  folder says so. The broken file is left alone.
- Archive is gone. Photos that were archived are in the library again; the mark stays in `fotos-android.json`.
- Delete asks Drime first whether it can be reached and still knows the photos. If it fails in between, the message says what is where, and a
  second Delete finishes it.
- Hiding works at once, also without a connection: `hidden_here_entity` holds the checksums hidden on this phone. The gallery question, the
  upload and the mark in Drime follow in the background (`HideFinisher`). The gallery file goes only once Drime has the photo and its picture.
- `freed_asset_entity.hidden` says that a photo left the gallery because it was hidden, and in which form. Unhide puts it back into the
  gallery, at once on unmetered networks, else later (`HideFinisher.putBack`).
- `drime-photos-hidden.json` says in "contents" when a photo that Drime does not have yet was hidden or shown again (agreed with the iPhone
  app, docs/devices-format.md there). Without it a photo that was shown again came back hidden.
- What was hidden or blocked in shared albums and not sent when somebody signs out waits in `kept-shared-hidden-<account>.json`. Never
  remove it: a person who was blocked would come back.
- `hidden-pictures/<id>.jpg` keeps a picture of hidden photos on the phone, shown only while Drime can't be reached. It goes when the photo is
  no longer hidden.

## Backup rules

- `BackupGate` says whether the backup may send: pause, charger, connection, Wi-Fi, Data Saver. It is asked before each file, and every two
  seconds while a file goes out. What waits for one of them is not a failure and is listed nowhere as one.
- With the app open `PhoneWatch` starts the backup again when the network, the charger or the photos change, at most every 30 seconds.
  With the backup off or signed out no work is planned in the background.
- What to back up (`BackupScope`) holds folders and kinds in the same lists, as on the iPhone. `BackupScopeSql` answers it in the database;
  the kinds are read from the setting each time. A folder that was renamed is known again by its photos (`lookForGone`).
- Drime is listed again every 15 minutes with the app open and every 6 hours in the background, never in the middle of a backup. The names
  of a folder are read anew for each run. Before anything leaves the phone Drime is still asked about that file
  and every folder above it (`DrimeTrash`): a file in a trashed folder need not say that it is in the trash.
- What leaves the phone is noted first (`FreedAssetRepository.addAhead`). If the app ends in between, `CleanupService.settle` compares the
  notes with the phone at the next start, before anything relies on them: a file that is still here did not leave.
- A photo that another app changed in place is sent as an edit of the one before (`_takePlace`): the stack in `fotos-android.json` says which
  is the first version (`original`, never removed) and which the last edit (`edit`, goes to the trash when a newer one is there, unless
  another photo or another device may need it).
- Files that other apps share lie in `share-inbox/` until Drime has them (`ShareInbox`). Never empty that folder. Day and place come from
  the file; without a day Drime only gets the time of the last change.

## Library page

- Pinned items, the order of the sections and what is hidden are kept for each account (`LibraryArrangement`), also after signing out.
- Recently viewed and shared stay on the phone, 300 each, and go with signing out.
- The shortcuts of the app icon (Search, the albums opened most) go with signing out and when an album is deleted.

## Albums

- Photos put into an album before their backup are kept in `album_wish_entity` and join it once Drime has them, whoever sends them
  (`SyncLinkedAlbumService.fulfilWishes`). `linked_asset_entity` remembers what was in the album of a phone folder: a photo taken out by hand
  stays out, and an album that was deleted is made again only when "Sync albums" is switched on anew.
- The page of a phone folder also shows photos that were freed from it (`former_local_album_asset_entity`).
- Photos added to a shared album at the same time go in one after the other (`SharedAlbums._inTurn`), so that no note is lost. Copying an
  album runs once; opening the page again follows it.
- Likes and comments are Drime's own comments on files (`album_talk.dart`, the same as `AlbumTalk*.swift`; docs/devices-format.md of the
  iPhone app, 5). They are kept in `album-talk.json` for offline and can be read from Drime again.
- Drime puts a file in the place of one with the same name, and the one before is gone for good, not even in the trash. So whoever uploads
  picks a name that is free (`DrimeLibrary.available`); in shared albums, where several people write, one that only this content has
  (`AlbumNames`, as on the iPhone). `fake_drime.dart` does the same, and its `replaced` has to stay empty in every test.
- "Save to library" in a shared album writes the file to DCIM/Fotos with the time from the album's notes. That folder is always backed up
  unless somebody takes it off by hand (`BackupScope.savedFolder`).
- An album can't be sorted by hand; the iPhone app can't do that either.
- `packages/ok_http` is a copy of the published package with one change: the request objects are held until Java is done with them.
- Smart albums and folders for albums are kept on the phone for each account (`StoreKey.smartAlbums`, `albumFolders`), as on the iPhone. The
  server looks up what fits (`/api/drime/find`), each rule on its own, and only what fits all of them counts.
- iCloud Shared Albums that the iPhone app copied to "Synced Albums" are listed with the shared albums, only for looking (`synced_album.dart`).
  They belong to `SharedAlbums.icloudId` in the app, and their files never count as a backup.

## Library, sharing and the viewer

- A photo that another app opens here comes on top of what is open (`AndroidViewIntentHandler`); only an open viewer, the locked folder and the
  trash make room, and the editor asks first. A file that is not in the phone's gallery is a `ViewedFile`: it can be shared and saved, and
  every other action has to leave it out.
- `LockedView` covers its page while the app is not in front and doesn't take it away: an action that asked Android something goes on.
- Dialogs that save and then close use `SaveAndCloseButtons`; whatever closes a page after waiting uses `ModalRoute.close`, or a second tap
  closes the page behind.

- The same photo in several folders, or in Drime and on the phone, shows once. Hide, delete and restore cover every copy.
- A photo with another form of it (RAW, a Live Photo's video) shows once, and the backup sends every form.
- "Location" off in the share options writes pictures anew without it (HEIC becomes JPEG) and cleans videos as they are (`ShareFiles.kt`).
  What can't be cleaned is left out, and a message says so.
- Details and captions of a photo that is not backed up yet are kept on the phone and go to Drime with it.
- A photo on the phone is shown with up to 4,096 pixels on its longer side once it has been at rest for a moment (`SharpWhenAtRest`). Only two
  such pictures are kept in memory.
- Text in a picture is read by the app's own model (`POST /api/drime/text`), QR codes by ZXing (`PictureCodes.kt`), both on the phone only.
  A link is never opened before its whole address was shown.
- Videos start muted unless the sound was switched on. Slow motion videos play slowly, with slower sound of the same pitch.

## Collections, memories and widgets

- Memories, trips and Featured Photos are worked out by the server in the app from Drime and from photos that are only on this phone. What
  somebody chose (favorites, hidden memories, "show less of this") stays on the phone (`memories.json` of the server). Hidden
  people and folders excluded from All Photos stay out of all of it.
- All Photos has filters (`TimelineFilter`). Kinds of photos (screenshots, portraits and so on) are kept in `photo_kind_entity` only while a
  filter needs them, and can be made anew at any time.
- A heart, a date or a place given to a photo that is not backed up yet is kept in `waiting_change_entity`, shows at once, and goes to Drime
  after the backup. The heart also goes into the phone's gallery.
- `phone_detail_entity` holds camera and place of photos that are only on this phone, read from their files (`PhoneDetails.readAll`), as
  Android does not know them. It can be read again.
- The map puts photos of a small square together in the database, so no photo is left out in a large library, and opens where most of the
  photos are.
- The widget "Backup" shows numbers only (`BackupGlance`): anybody can see a home screen.

## Search and people

- Pictures are looked at on the charger (the job "LookWorkerV1", one run after the other, also without a connection) and a few with the app open. Settings > Search and people
  says how far it is, and holds the switches.
- Words of a search become filters as on the iPhone (`SearchPlan`): people, albums, places, years, months (English and German) and kinds.
  "Near" a town uses the list of towns in the app. Nothing of it leaves the phone.
- Text on the picture counts more than text elsewhere, and that more than a picture that only looks alike.
- QR codes count once ZXing has read one (`picture.has_code`). Pictures looked at before that go by their look.
- Faces are looked for a second time on a smaller copy, which finds people at the back. "Group again" keeps names and everything somebody
  corrected by hand.
- `person.favorite`, `person.cover`, `person.not_people` and `people_group` (all in `smart-<account>.sqlite`) are made by hand: never lose them.
- Recent searches (eight) are kept for each account and go with signing out.

## Problem reports (#362)

- **What**: Settings → About → *Report a problem* (also the send button on the Logs page, and the start-up error page), and the same page offered after a crash (*Fotos closed unexpectedly*).
  Nothing is sent before Send, and the page shows what goes along. The owner chose that reports arrive **by email through the website's worker** (`fotos-website`, `src/report.js`,
  `POST /report`), the same as for the iPhone app (saurabhhbansal/fotos#275). The app holds no key.
- **In the app**: `utils/report_rules.dart` (the rules of the iPhone's `ReportRules`), `services/report_sender.dart`, `services/crash_ask.service.dart`,
  `pages/common/report_problem.page.dart`. The text is `ImmichLogger.report`, capped at 150 000 characters.
- **When it asks**: `noteStart` finds a crash, a native crash, a freeze or a failed start among Android's exit reasons (an end for lack of memory is not one). At most once a day, not
  about crashes older than 3 days, switched off on the report page. It shows once the tabs are up; before signing in there is no question.
- Marked beta ("About" says so) until it was tried on real phones. Before a release: the website's Cloudflare setup (fotos-website's README), a section on problem reports in the
  privacy policy for Android, and the Data safety answers in `docs/play-store/data-safety.md`.
