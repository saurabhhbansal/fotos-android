# Beta testing Fotos for Android

Thank you for testing **Fotos for Android** (`0.1.0-beta.1`, build `1`).

Fotos backs up your photos and videos to your own [Drime](https://drime.cloud) account. Nothing goes through a third-party photo server: the app talks directly to Drime from your phone.

> [!IMPORTANT]
> This is a **beta**. Keep a second copy of anything irreplaceable while testing, and please report anything unexpected with the app's logs (see [Reporting problems](#reporting-problems)).

## Before you install

- An **Android 11 or newer** phone with an **arm64** processor (almost every Android phone made in the last 8 years).
- A **Drime** account.
- **Note for iPhone users:** use the same Drime account as on the iPhone. Both show one library, and each device backs up to its own folder.

## 1. Download and install

1. Open the **App file** run link shared with you on GitHub (you must be signed in to GitHub to download Actions artifacts).
2. Download the **Fotos for Android** artifact (a `.zip` containing `Fotos-0.1.0-beta.1.apk`, about 284 MB).
3. Extract the `.zip` on your phone to get `Fotos-0.1.0-beta.1.apk`.
   - Optional checksum for `0.1.0-beta.1` (build `1`, commit `e1f2bc0`):
     `d13d8245831120b20b20d9aa2ba01a14a86f11dc1fe9966a38d535c8e590d2ec`
4. Tap the `.apk` to install it. If Android asks, allow installs from your browser or file manager.
5. Open **Fotos**.

Every official build carries the same signing certificate (`01999c38f33c98edb06af179c7817c1550703ad4d8d070daff74205c2cac8b67`), so later betas will install right over this one without losing settings.

## 2. Sign in

On the welcome screen you will see:

- **Sign in with Drime** — opens your browser to sign in to Drime directly.
- **Use an access token** — paste a Drime access token instead and tap **Connect**.

Before Android asks for your photos, a page says what Fotos does with them. **Not now** is fine: then you see what is in Drime, and **Backup** offers to allow the photos later. After the question about the backup, Fotos asks
once whether it may group people. **Check:** with **Not now** no people appear under **Library** → **People**, and the page there offers to turn it on.

At the bottom of the welcome screen, **Logs** is available even before signing in (useful if sign-in fails).

### If other devices already use this Drime

- If your Drime has workspaces, **Which library?** comes first. Photos, hidden photos and the trash of a library lie in one workspace.
- **Add this phone to your library?** then names the devices that are there. **Use without backup** shows the whole library and sends nothing by
  itself. **Back up this phone too** backs up to a new folder of this phone. What you hide, delete, edit or like changes for all your devices.
- Under **Its folder** you can go on in a folder that is there already. Choose this only if no other device backs up to it any more.
- **Backup** later shows the name of this phone and its folder in Drime; tap them to change them. **Library → Devices** shows the photos of one device.

### Signing out, another account, and an ended sign-in

- **Sign Out** signs out this phone only. Your other devices stay signed in, and your files stay in Drime.
- Signing in with a different Drime account while this phone still has the library of the old one is refused; use **Sign out of the old account** first.
- If Drime ends the sign-in (for example after signing out all devices on Drime's website), the library stays visible, **Reconnect Drime** appears on the **Backup** page and in the account sheet, and one notification comes if notifications are allowed. After signing in again with the same account the backup goes on by itself.

## 3. Navigation overview

Bottom tabs: **Photos**, **Search**, **Albums**, **Library**.

Top bar on **Photos**:

- **Backup** (cloud icon) — open backup settings and progress.
- **Profile circle** (top right) — opens the account sheet showing **Drime Storage**, **App Version**, **Logs**, **Free Up Space**, **Settings**, and **Sign Out**.

## 4. What to test

### A. Backup
1. After the first sign-in, **Back up your photos to Drime?** opens. It shows the folder in Drime, how many photos and videos there are, and what is backed up. Close the app and open it again: the question is still there.
2. Tap **Choose what to back up**. Everything is backed up unless you leave a folder out, or switch to only the folders you choose. Then tap **Back up to Drime**.
3. Open **Backup** (cloud icon) and check **Total**, **Backup** and **Remainder**. Wait until **Remainder** reaches `0 assets`.
4. **Check:** the photos appear in your Drime account and stay intact.
5. Save a picture into a folder that did not exist before (for example from a messenger). **Check:** it is backed up as well, unless only chosen folders are.
6. With one very large video among small photos, the photos must not wait for it.
7. In Android's settings, take the photo permission away or allow only some photos. **Check:** the Backup page says so, offers a way to change it, and no longer shows counts as if all was done.
8. Tap **View details** under **Remainder**. **Check:** a file that could not be backed up is listed with the reason, how often it was tried, and **Retry**.
9. With 10 or more photos waiting, tap **Back up now** at the top of the page (or switch the backup on) and leave the app. **Check:** a notification shows the progress, **Stop** in it ends the run, and the backup goes on while the screen is off.
10. Leave the app while a backup runs that began by itself. **Check:** it goes on for some minutes at a time. Open the app again: it still runs, and no photo is sent twice.
11. Swipe the app away from the list of recent apps while a backup runs. **Check:** it goes on by itself after a short while.
12. In the settings of the backup, switch **Continue in background** off. **Check:** the backup stops when you leave the app.
13. Switch Wi-Fi off while a large video is sent. **Check:** the backup stops, the card at the top says what it waits for, nothing is listed as failed, and it goes on by itself once Wi-Fi is back.
14. Tap **Pause for a day**. **Check:** nothing is sent, also in the background, until you tap **Resume**.
15. Take a photo with another app while Fotos stays open (split screen). **Check:** it shows and is backed up within a minute.
16. In **Choose what to back up**, leave out **Videos**. **Check:** no video is sent, whatever folder it is in, and the counts follow.
17. Edit a photo with the phone's gallery so that it is changed in place, wait for the backup, and do it again. **Check:** Drime has the first version and the last edit (`IMG_E…` or `…_edited`), the edit before is in the trash, and the photo shows once with its heart and albums.
18. Share a photo from another app to Fotos without a connection. **Check:** the page says that it is kept, and it is sent once the connection is back. Its day in Drime is the one in the file.
19. Rename a folder that is left out. **Check:** it stays left out.
20. In the settings of the backup, switch **Notifications** on. **Check:** after 10 or more photos were sent with the app closed, a notice says that the backup is finished.

### B. Editing (non-destructive)
1. Open a backed-up photo from **Photos**.
2. The bottom bar shows **Share**, **Edit**, **Add to**, and **Trash**. Tap **Edit**.
3. Try the three tabs:
   - **Crop** (`Free`, `Original`, `1:1`, `16:9`, `3:2`, `7:5`)
   - **Adjust** (`Brightness`, `Contrast`, `Saturation`, `Warmth`)
   - **Looks** (swipe the row for `Original`, ..., `Cool`, `Soft`, `Mono`, `Silver`, `Sepia`)
4. Tap the checkmark (top right) to save.
5. **Check:** the edited look appears in Fotos, and your original file in Drime stays untouched (the edit is stored next to it).

### C. Search and Library
1. Open **Search**. Try the filter chips (**People**, **Location**, **Camera**, **Date**) and quick lists (**Recently taken**, **Recently added**, **Videos**, **Favorites**). Try searching by filename or description.
2. Open **Library**. Check that the tiles load properly:
   - **Favorites**, **Locked Folder**, **Duplicates**, **Trash**
   - **People**, **Places** (map), **On this device**, **Memories**, **Featured Photos**, **Trips**

3. Copy a photo to a second folder of the phone. **Check:** it shows once in **Photos**.
4. Share a photo with **Location** off. **Check:** the copy the other app gets has no place in it.
5. Zoom into a photo that is on the phone. **Check:** it gets sharp after a moment, and swiping to the next photo stays quick.
6. Open a photo with text and a QR code and tap the text button. **Check:** text can be marked over several lines, and a tap on a link shows the whole address before anything opens.
7. Play a video. **Check:** it starts without sound, and a slow motion video plays slowly.
8. Write a description for a photo that is not backed up yet. **Check:** it is still there after the backup.

9. Take a photo with location on and don't back it up. **Check:** after a moment it is on the map (**Library** → **Places**) and under its town. The map opens where most of your photos are.
10. In **Photos**, pick a filter such as **Screenshots**. **Check:** only those show, and the app says that a filter is on.
11. In **Search**, type the name of a person, a town and a year. **Check:** suggestions show while typing, each can be taken away again, and albums and people show above the photos.
12. Put the widget **Backup** on the home screen. **Check:** its numbers fit those in the app, also after a backup at night.
13. Leave the phone on the charger over night. **Check:** **Settings** → **Search and people** says that more pictures were looked at.
14. Open a person and use **Review more photos**, the heart, and **Make key photo** on one of the photos. Put two people into a group. **Check:** all of it is still there after the app was closed.
15. In **Library**, pin an album and a kind, change the order of the sections, and open one of the **Recent Days**. **Check:** all of it is the same after the app was closed.
16. Press the app icon for a while. **Check:** it offers **Search** and the albums you open most.

### D. Locked Folder (hiding photos)
1. Open a photo, tap **Add to**, then under **Move to** tap **Move to locked folder**.
2. Confirm in the dialog (**Move to locked folder** → **Confirm**). The toast says *1 added to the locked folder*, and the photo is removed from the phone's gallery while remaining in Drime.
3. Open **Library** → **Locked Folder**.
4. **Check:** the phone's own lock is asked for: fingerprint, face, or the PIN, pattern or password of the phone. There is no PIN of the app any more.
5. Lock the phone or switch to another app and come back. **Check:** the folder is closed and asks again.
6. **Check:** the hidden photo is inside **Locked Folder** and no longer appears in the main **Photos** grid.
7. Hide a photo and say no when Android asks. **Check:** **Locked Folder** says how many hidden photos are still in the phone's gallery and why. **Retry** asks again and takes them away.
8. Switch to the list of recent apps with the locked folder open. **Check:** the app's picture shows no hidden photo.
9. Open **Library** → **Trips** and hide a photo of an open trip. **Check:** it is gone at once, and the page stays where it was.
10. In flight mode, hide a photo that is not backed up. **Check:** it is in **Locked Folder** at once, and leaves the gallery after the connection is back and Android's question is answered.
11. In flight mode, open **Locked Folder**. **Check:** photos hidden on this phone have a picture.
12. Take a photo out of **Locked Folder**. **Check:** it is in **Photos** at once, and in the phone's gallery again on Wi-Fi.

### E. Free Up Space
1. Open your profile circle (top right) → **Free Up Space** (also available under **Settings** → **Free Up Space**).
2. Review **Keep on device** (keeps **Favorites** by default).
3. Under **1 Select cutoff date**, choose how old a photo has to be (`7 days`, `30 days`, `90 days`, `1 year`, `2 years`, `All`) or a **Custom date**, then tap **Continue**. It starts at 30 days and keeps the choice.
4. Wait for **2 Scan** to finish. It lists what the backup has already put in Drime.
5. Review **Preview**, then tap **Move to device trash** → **Confirm** in **Remove from this device?**. Only now each photo is compared with its copy in Drime, so fewer may move than were found.
6. On the **Success** dialog, verify the count moved and the size it names, and tap **Done**. To actually reclaim storage on Android, empty the system gallery's trash.
7. **Check:** any photo that could not be verified byte-for-byte against Drime stays on the phone.
8. Turn on flight mode and try again. **Check:** it says that Drime can't be reached and that nothing was removed.
9. While **Restore originals** is running or paused, **Check:** Free Up Space and **Delete from device** remove nothing and say why.

### Favorites
1. Mark a photo as a favorite in the phone's gallery, then open Fotos and wait for the backup.
2. **Check:** the photo has a heart in Fotos, also after it was backed up.
3. Tap the heart in Fotos off, or give another photo one. **Check:** the phone's gallery shows the same.

### F. Restore originals
1. Open your profile circle → **Settings** → **Restore originals**.
2. **Removed by Free Up Space or Hide** is switched on. Photos you deleted in the gallery yourself, and those of other devices, are listed by device and switched off. Notice the toggles: **Only on Wi-Fi**, **Only while charging**, and **Space to leave free 10 GB**.
3. Tap **Start**, then confirm **Start** in the dialog.
4. **Check:** the photos download into the folder they came from, or into **`DCIM/Fotos`**. An edited photo comes back as the original with the edited picture beside it. Hidden photos intentionally stay in Drime (take a photo out of **Locked Folder** to have it with the others again).
5. **Check:** what could not be restored is still named after the restore ended, with **Retry**.
6. On a photo that is only in Drime, use **Download**. **Check:** the unchanged original arrives, and the message says so.
7. Sign out after freeing photos. **Check:** the question says how many originals are only in Drime and offers **Restore originals**.

### G. Duplicates
1. Open **Library** → **Duplicates**.
2. Check both tabs: **On this device** and **Drime**. Only exact copies count (not similar-looking shots).
3. If exact copies are found, tap **Merge all** → **Merge**.
4. **Check:** one copy stays and the extra copy goes to the phone's trash.

### H. Trash and Restore
1. Open a photo and tap **Trash**. Confirm if asked (the phone prompts when a local copy exists too).
2. Open **Library** → **Trash**. It asks for the phone's lock, as hidden photos that were deleted are in it, too.
3. Long-press a photo to select it. The bottom bar shows **Delete** and **Restore**.
4. Tap **Restore**.
5. **Check:** the photo returns to your library and is removed from Drime's trash.
6. Delete a photo that is in two folders of the phone. **Check:** Fotos asks once about all copies, and **Undo** brings back every file and the photo in Drime. If you say no to Android, the photo stays in Drime, too.
7. Delete a backed-up photo on Drime's website, not in Fotos. **Check:** it is not sent again. **Backup** shows it under **Deleted in Drime**, where you can send it again.

### I. AI assistants *(optional)*
1. Open your profile circle → **Settings** → **AI assistants**.
2. Review the setup options (**Set up with Cloudflare**, **Use a Cloudflare token instead**, **Connect a server you made yourself**) and the permission switches (**Allow changes**, **Share people**, **Share locations**, **Share originals**).
3. Hidden photos are never included in the assistant's index.

### J. About & Updates
1. Open your profile circle → **Settings** → **About**.
2. Check the version (`0.1.0-beta.1 (1)`), **Updates**, **Website**, **Report a problem**, **Source code**, and **Licenses**.

### Shared albums: report, block and hide
1. Open a shared album somebody else made, then **…** of a photo → **Report…**. **Check:** your mail app opens with the reason, and the photo is hidden if you left that switched on.
2. Block the person who made the album. **Check:** their albums are gone from **Albums**, also on your other devices. **Blocked and hidden** at the end of the shared albums brings them back.

### Delete the Drime account
Account sheet → **About** → **Delete Drime account…**. **Check:** the page says what is lost and opens Drime's own page. You don't have to go on there.

## Reporting problems

1. Open your profile circle (top right) → **Logs** (or **Logs** at the bottom of the sign-in screen).
2. Share the log along with:
   - Your phone model and Android version
   - What you tapped and what you expected to happen
   - Whether you signed in with **Sign in with Drime** or **Use an access token**
   - Whether another phone (e.g. iPhone) also uses the same Drime account
3. The list of problems is public: leave out private photos, email addresses and access tokens, and look through the log before you share it.
4. Open an issue at <https://github.com/saurabhhbansal/fotos-android/issues> (also linked from **Settings** → **About** → **Report a problem**).

## Known notes in `0.1.0-beta.1`

- After **Restore originals** has finished, its page can still list the photos as missing, with **Start** to press again. They are back in `DCIM/Fotos` and don't come twice. (Fixed for the next file.)
- In logs, `refreshSupportedFileExtensions` returning HTTP `501` and an initial `401` logout check before sign-in are expected and harmless in this beta.
- Official release builds are arm64 only (`app-arm64-v8a-release.apk`). For testing in an Android emulator on a Windows laptop, use the native `x86_64` build from the **Android x86_64 APK** workflow (`.github/workflows/x64-apk.yml`), which runs much faster without arm64 translation.

## Testing on a Windows laptop (Android emulator)

If you don't have an Android phone, you can run Fotos on Windows using **Android Studio's emulator** (free):

1. **Get the right APK:** run (or open the latest run of) the **Android x86_64 APK** workflow on GitHub Actions (`.github/workflows/x64-apk.yml`), download the **Fotos for Android (x86_64)** zip, and extract `Fotos-0.1.0-beta.1-x86_64.apk`.
   - *(The regular `arm64` APK also installs on Android 11+ `google_apis` x86_64 images through translation, but runs noticeably slower.)*
2. **Install Android Studio** from <https://developer.android.com/studio> and open **Device Manager** (More Actions → Virtual Device Manager).
3. **Create a virtual phone:**
   - Hardware: **Pixel 7** (or Pixel 8).
   - System image: **Android 15 (API 35)** or **Android 14 (API 34)** — **Google APIs x86_64** (or Google Play x86_64).
   - Under **Show Advanced Settings**, set **Internal Storage** to at least **16 GB** (24 GB if you want to test **Restore originals**, which leaves 10 GB free) and RAM to **4096 MB**.
4. **Start the emulator**, wait until the home screen loads, then **drag and drop** `Fotos-0.1.0-beta.1-x86_64.apk` onto the emulator window to install it.
5. **Add test photos** (optional): drag and drop a few `.jpg` files onto the emulator window (they land in `Downloads`, or use `adb push photo.jpg /sdcard/DCIM/Camera/` so they appear in **Camera**).
6. **Sign in to Drime:** open **Fotos** and tap **Sign in with Drime** (opens Chrome inside the emulator and returns via `fotos://drime-connected`), or tap **Use an access token**.
   - If you also use Fotos on your iPhone with the same Drime account, tap **Only view photos here** so the emulator doesn't conflict with your phone.
7. **If the emulator is slow or won't start:** enable **Windows Hypervisor Platform** in *Turn Windows features on or off* (and virtualization/VT-x/SVM in BIOS if disabled).
