# From the code to the file for Google Play

## 1. Build it

On GitHub: Actions, "Android build", Run workflow, tick "Build the file for Google Play instead". It uses the key from the secrets, checks the file and keeps it. "App file" with
the commit and the same tick hands it out for a week; anybody signed in to GitHub can download it there.

On a computer, after `scripts/models.py` and `scripts/codegen.sh`, with the key in `mobile/android/key.jks`:

    ALIAS=fotos ANDROID_KEY_PASSWORD=… ANDROID_STORE_PASSWORD=… scripts/play-build.sh

Without the key it stops. `FOTOS_UNSIGNED=yes` builds a file to look at, which Google Play refuses.

## 2. The key

Google Play signs what phones get, so it needs a key. When the app is created it offers to make one. **Don't take that.** Choose to use an existing key and upload the one Fotos already has
(Play Console: Test and release, Setup, App signing; it gives a small program that encrypts the key for the way).

Why: Android only updates an app over one with the same key. With another key, everybody who has the APK would have to uninstall it first and lose what is kept on the phone.
The certificate every file must carry is `01999c38…8b67` (`CERTIFICATE` in `.github/workflows/android.yml`).

Keep the key and its password outside of GitHub too, in two places.

## 3. Version numbers

`version` in `mobile/pubspec.yaml` is `name+number`. The number has to grow with every upload. Flutter adds 2000 to it for the APK, because that is split by processor, and
`play-build.sh` does the same for the bundle. So both carry the same number and one updates the other.

## 3a. Size

About 300 MB, most of it the models for search, people and text. Google allows 500 MB ([page](https://support.google.com/googleplay/android-developer/answer/9859372)); above 200 MB the store asks people on mobile data before the download.
If that keeps people away, the models can become an asset pack of the store that is loaded later. The app already finds them in another part of its package (`SmartApiImpl.model`).

## 4. Verifying the developer

Since 30 September 2026 phones in Brazil, Indonesia, Singapore and Thailand only install apps of verified developers without extra steps; the rest of the world follows in 2027
([Google's page](https://developer.android.com/developer-verification)). It also concerns the APK from GitHub.

- With a Play Console account, `dev.saurabhbansal.fotos` and its key are registered when the app is created there. Look at it once under "Android developer verification".
- Without one: an account in the Android Developer Console, and the same package name and key.
- Builds for trying things have other names (`.debug`, `.pr…`). Install those over USB.
- Look at the dates for India at the start of each quarter of 2027.

## 5. Before each upload

- The rules have dates. Known today: **15 February 2027** memory (memory.md) and shrunk code, **April 2027** signing in on a new phone (new-phone.md), **27 January 2027** a declaration for the exact location, which Fotos
  doesn't ask for, **August 2027** target Android 17, with a permission for the local network.
- Is there anything new that leaves the phone? Then data-safety.md, the policy and the form change together.
- Is there a new permission? `play_check.py` stops. Explain it in permissions.md first.
