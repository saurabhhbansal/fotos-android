# Permissions and declarations

`scripts/play_check.py` compares the finished file with this list.

| Permission | Why |
|---|---|
| `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_VISUAL_USER_SELECTED` | The app is the gallery: it shows all photos and videos, or those that were selected |
| `READ_EXTERNAL_STORAGE`, `WRITE_EXTERNAL_STORAGE` (up to Android 12) | The same on older phones |
| `ACCESS_MEDIA_LOCATION` | The place inside a photo: for the map, and so that the backup is the unchanged original |
| `MANAGE_MEDIA` | Optional, switched on in Android's settings: moving photos to the trash without a question each time |
| `INTERNET`, `ACCESS_NETWORK_STATE` | Backup and showing what is in Drime; waiting for Wi-Fi if wished |
| `POST_NOTIFICATIONS` | How far a backup is, with a Stop button |
| `RUN_USER_INITIATED_JOBS` | A backup started with a tap goes on when the app is left (Android 14 and later) |
| `FOREGROUND_SERVICE` (up to Android 13) | The same on older phones |
| `RECEIVE_BOOT_COMPLETED`, `WAKE_LOCK` | From Android's WorkManager: the planned backup survives a restart |
| `ACCESS_COARSE_LOCATION` | "My location" on the map, asked for when that button is pressed |
| `USE_BIOMETRIC`, `USE_FINGERPRINT` | Opening the locked folder |
| `VIBRATE` | Touch feedback |
| `com.android.vending.BILLING` | Tips through Google Play, only in this build |

Taken out although packages ask for them: `ACCESS_FINE_LOCATION` and `ACCESS_WIFI_STATE` (the map). Not in the app: the advertising ID, installing apps, all files, ignoring battery limits, contacts, camera.

Before Android asks for the photos, the app says on a page of its own what it does with them, with a link to the policy. "Not now" works; then only what is in Drime is shown. The same before faces are looked for.

## Photo and video permissions

Play Console asks why the photo picker isn't enough ([policy](https://support.google.com/googleplay/android-developer/answer/14115180)).

> **Core functionality:** gallery and photo backup.
>
> Fotos is a photo gallery. It shows all photos and videos on the phone in one timeline together with those already backed up, with albums, search, a map, editing and a trash. It backs up new photos to the person's own
> cloud storage in the background, and frees up space by removing photos whose backup was confirmed. All of this needs lasting access to the whole library. The photo picker gives access to single items chosen by hand, so it
> can't show a library, notice new photos or tell which are already backed up.

With only some photos selected, the app works with those, says that some are missing and offers to choose more. A photo it can't see is never treated as deleted.

## Foreground services

No permission for a kind of foreground service (`FOREGROUND_SERVICE_DATA_SYNC` and the like) is in the app, so the form should not appear. The automatic backup consists of plain WorkManager jobs. A backup started with a tap is a
user-initiated data transfer job from Android 14 on, and a `dataSync` service up to Android 13.

If Play Console asks all the same:

> **Data sync, backup started by the user.** The person taps "Enable backup" or "Back up" on the Backup page and the app uploads their photos to their own cloud storage. A notification shows how many are done and has a Stop button. If it is
> deferred, the backup the person is waiting for does not happen, and photos exist only on the phone. Automatic backup does not use a foreground service.

Google also wants a video. Show only this: open Backup, tap the switch, leave the app, the notification counts, tap Stop. **Not** the automatic backup: "The video cannot show fully automatic or background backup or recovery"
([page](https://support.google.com/googleplay/android-developer/answer/13392821)).
