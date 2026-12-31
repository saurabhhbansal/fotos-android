#!/usr/bin/env python3
"""Looks into an app bundle for Google Play: does it only hold and ask for what docs/play-store tells Google about?

    python3 scripts/play_check.py mobile/build/app/outputs/bundle/release/app-release.aab [merged AndroidManifest.xml]
"""
import pathlib
import re
import struct
import sys
import xml.etree.ElementTree as ElementTree
import zipfile

ANDROID = '{http://schemas.android.com/apk/res/android}'
MERGED = 'mobile/build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml'

# Everything the app may ask for. A new one (often from a package) has to be explained in docs/play-store/permissions.md first.
PERMISSIONS = {
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.ACCESS_MEDIA_LOCATION',
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.INTERNET',
    'android.permission.MANAGE_MEDIA',
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.READ_EXTERNAL_STORAGE',
    'android.permission.READ_MEDIA_IMAGES',
    'android.permission.READ_MEDIA_VIDEO',
    'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'android.permission.RUN_USER_INITIATED_JOBS',
    'android.permission.USE_BIOMETRIC',
    'android.permission.USE_FINGERPRINT',
    'android.permission.VIBRATE',
    'android.permission.WAKE_LOCK',
    'android.permission.WRITE_EXTERNAL_STORAGE',
    'com.android.vending.BILLING',
    'dev.saurabhbansal.fotos.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION',
}
# Addresses that have no place in a build from the store: it is updated by Google Play alone
FOREIGN = [b'api.github.com', b'dontkillmyapp.com']
# Google Play: what a phone downloads of the app may be 500 MB at most (answer/9859372, 31 December 2026)
LARGEST = 500 * 1000 * 1000

failed = False


def check(what, good, found=''):
    global failed
    failed |= not good
    print(f'{"ok  " if good else "FAIL"} {what}' + (f': {found}' if found != '' else ''))


def alignment(library):
    """The smallest alignment of the loaded parts of a 64-bit library"""
    if library[4] != 2:
        return 0
    start, = struct.unpack_from('<Q', library, 32)
    size, count = struct.unpack_from('<HH', library, 54)
    parts = [struct.unpack_from('<IIQQQQQQ', library, start + i * size) for i in range(count)]
    return min(part[7] for part in parts if part[0] == 1)


def manifest(path):
    root = ElementTree.parse(path).getroot()
    asked = {node.get(f'{ANDROID}name') for node in root if node.tag.startswith('uses-permission')}
    check('no permission that is not explained', asked <= PERMISSIONS, ', '.join(sorted(asked - PERMISSIONS)))
    check('no explained permission that is gone', PERMISSIONS <= asked, ', '.join(sorted(PERMISSIONS - asked)))
    kinds = {
        node.get(f'{ANDROID}name').split('.')[-1]: node.get(f'{ANDROID}foregroundServiceType')
        for node in root.iter('service')
        if node.get(f'{ANDROID}foregroundServiceType')
    }
    check('foreground services are only there to send data', set(kinds.values()) <= {'dataSync'}, kinds)
    target = root.find('uses-sdk').get(f'{ANDROID}targetSdkVersion')
    check('made for Android 16 or later', int(target) >= 36, target)
    application = root.find('application')
    check('cannot be debugged', application.get(f'{ANDROID}debuggable') != 'true')


def bundle(path):
    with zipfile.ZipFile(path) as file:
        entries = file.infolist()
        libraries = [entry for entry in entries if entry.filename.endswith('.so') and entry.filename.startswith('base/lib/')]
        kinds = {entry.filename.split('/')[2] for entry in libraries}
        check('for 64-bit ARM', kinds == {'arm64-v8a'}, ' '.join(sorted(kinds)))
        narrow = [entry.filename.split('/')[-1] for entry in libraries if alignment(file.read(entry)) < 16384]
        check('every library fits pages of 16 KB', not narrow, ' '.join(narrow))
        code = [file.read(entry) for entry in entries if entry.filename.endswith(('.so', '.dex'))]
        for address in FOREIGN:
            check(f'nothing of {address.decode()}', not any(address in part for part in code))
        # (isFromPlay in app_update.dart: only then the source is linked as a plain folder)
        check('knows that it comes from the store', any(b'fotos-android/tree/main/mobile' in part for part in code))
        dex = sum(entry.file_size for entry in entries if entry.filename.endswith('.dex'))
        names = b''.join(file.read(entry) for entry in entries if entry.filename.endswith('.dex'))
        short = len(set(re.findall(rb'L[a-z0-9]{1,3}/[a-z0-9]{1,4};', names)))
        check('the Java code is shrunk and renamed', short > 1000, f'{dex / 1e6:.1f} MB, {short} short names')
        size = sum(entry.compress_size for entry in entries if not entry.filename.startswith('BUNDLE-METADATA/'))
        check('small enough for the store', size < LARGEST, f'about {size / 1e6:.0f} MB')
        models = [entry for entry in entries if '/assets/models/' in entry.filename]
        check('the models are in it', len(models) > 1, len(models))


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] != '-':
        bundle(sys.argv[1])
    manifest(pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else MERGED))
    sys.exit(1 if failed else 0)
