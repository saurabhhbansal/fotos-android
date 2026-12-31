# Memory

Google Play counts from **15 February 2027** how much memory of its own an app holds, also the part that was packed away (anonymous RSS and swap), on phones with Android 13 and later. The value that 90 of 100 measurements stay below must be under the
limit ([page](https://support.google.com/googleplay/android-developer/answer/18852573)).

| Phone | On the screen | Working noticeably, e.g. the backup started with a tap | In the background |
|---|---|---|---|
| 4 GB | 2 GB | 1 GB | 1 GB |
| 6 GB | 2.25 GB | 1.25 GB | 1.25 GB |
| 8 GB | 2.25 GB | 1.5 GB | 1.5 GB |
| 12 GB | 3.25 GB | 1.75 GB | 1.75 GB |

## Measured

The emulator run (Android 15, 4 GB, release build) measures it each time and fails above the limits (`memory` in `emulator/drive.py`). 31 December 2026:

| When | Own memory | Limit |
|---|---|---|
| Timeline open, photos being looked at for the search | 287 MB | 2 GB |
| Editor | 154 MB | 2 GB |
| Photos being looked at, second time | 191 MB | 2 GB |
| Backup in the background | 333 MB | 1 GB |

The emulator has a few dozen small photos. **Still to measure on real phones** with 4 and 8 GB: fast scrolling through some thousand photos, a photo with 50 megapixels, looking at 1,000 photos at once. With the phone on a cable:

    adb shell dumpsys meminfo dev.saurabhbansal.fotos

"TOTAL RSS" there is more than what Google counts. If even that is below the limit, it is fine.

## What keeps it low

- The models run in a part of their own that ends 45 seconds after the last photo, and give memory back between two photos (`smart_brain.dart`, `onnx.dart`).
- Photos are decoded in the size they are shown in.
- `largeHeap` is on. It only raises Java's own limit and has no effect on these numbers.
