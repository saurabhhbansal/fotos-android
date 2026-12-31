# The app on an emulator

`run.sh` starts an Android emulator with a few made-up pictures, installs a release build of Fotos that talks to the small
Drime of the tests (`mobile/test/drime/serve_fake_drime.dart`) instead of the real one, and `drive.py` uses it as a person
would: signing in, looking around, backing up, freeing up space, hiding a photo. It checks what Drime and the phone hold
afterwards. Screenshots and what was on the screen land in `out/`.

On GitHub: `.github/workflows/emulator.yml`. On a computer: Android's SDK and KVM are needed.

`ANDROID=30 run.sh <apk> versions` checks on another version of Android what differs there: the phone's trash, the list of
recent apps with the locked folder open, and access to all, some or none of the photos. On GitHub: start the workflow with
`versions`, such as `30 31 35`, or `30 31 35 all` for everything else as well.
