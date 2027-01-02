"""Uses the app as a person would and checks what comes of it. Started by run.sh."""
import hashlib
import io
import json
import os
import pathlib
import re
import subprocess
import sys
import time
import traceback
import urllib.request
import xml.etree.ElementTree as ET

from PIL import Image

APP = 'dev.saurabhbansal.fotos'
# 30 is Android 11, 31 Android 12, 35 Android 15
ANDROID = int(os.environ.get('ANDROID', '35'))
OUT = pathlib.Path('out')  # (run.sh empties it)
IS_STORE = os.environ.get('FOTOS_STEPS') == 'store'
failed = []
hidden_names = []
shots = 0


def adb(*args, binary=False):
    result = subprocess.run(['adb', *args], capture_output=True, timeout=90)
    return result.stdout if binary else result.stdout.decode(errors='replace')


def shell(command):
    return adb('shell', command)


def drime(path='state', **query):
    query = '&'.join(f'{key}={value}' for key, value in query.items())
    with urllib.request.urlopen(f'http://127.0.0.1:18080/test/{path}?{query}', timeout=20) as answer:
        return json.load(answer)


def check(what, ok, detail=''):
    print(f"CHECK {what}: {'ok' if ok else 'FAILED'}{f' ({detail})' if detail != '' else ''}", flush=True)
    if not ok:
        if gone():
            sys.exit(3)
        failed.append(what)
        shot('failed')
    return ok


def nodes():
    for _ in range(4):
        shell('uiautomator dump /sdcard/ui.xml')
        text = shell('cat /sdcard/ui.xml')
        try:
            root = ET.fromstring(text[text.index('<?xml'):])
        except (ValueError, ET.ParseError):
            time.sleep(1)
            continue
        found = []
        for node in root.iter('node'):
            label = ' | '.join(part for part in (node.get('text'), node.get('content-desc'), node.get('hint')) if part)
            box = [int(n) for n in re.findall(r'-?\d+', node.get('bounds'))]
            found.append((label.replace('\n', ' '), box, node))
        return found
    return []


def find(pattern):
    matches = [n for n in nodes() if re.search(pattern, n[0], re.I)]
    # a button rather than a heading of the same name, and the smallest one that says it
    return min(matches, key=lambda n: (n[2].get('class') != 'android.widget.Button', (n[1][2] - n[1][0]) * (n[1][3] - n[1][1])), default=None)


def wait(pattern, seconds=45):
    end = time.time() + seconds
    while time.time() < end:
        if node := find(pattern):
            return node
        time.sleep(1)
    return None


def press(node):
    left, top, right, bottom = node[1]
    shell(f'input tap {(left + right) // 2} {(top + bottom) // 2}')
    time.sleep(1.5)


def tap(pattern, seconds=30):
    node = wait(pattern, seconds)
    if node is None:
        shot('missing')
        raise RuntimeError(f'"{pattern}" is not on the screen')
    press(node)


def back(times=1):
    for _ in range(times):
        shell('input keyevent BACK')
        time.sleep(1.2)


def scroll():
    # (not from the bar at the bottom, which lies higher for the store's pictures)
    start = 1350 if IS_STORE else 1700
    shell(f'input swipe 540 {start} 540 {start - 1000} 300')
    time.sleep(1)


def to_top():
    for _ in range(3):
        shell('input swipe 540 700 540 1700 300')
    time.sleep(1)


def still(pattern, node):
    """Where it is once the page no longer moves, as it does while parts of it are being read"""
    for _ in range(8):
        time.sleep(1)
        now = find(pattern)
        if now and now[1] == node[1]:
            break
        node = now or node
    return node


def is_in_view(node):
    """Rows beyond the edge are there too, with an empty box or one that is cut off, and tabs lie over the last ones"""
    _, top, _, bottom = node[1]
    return bottom - top > 40 and top >= 200 and bottom <= 2060


def seek(pattern, tries=6):
    node = None
    for _ in range(tries):
        if node := find(pattern):
            node = still(pattern, node)
            if is_in_view(node):
                return node
        scroll()
    return node or find(pattern)


def shot(name):
    global shots
    shots += 1
    path = OUT / f'{shots:02}-{name}'
    path.with_suffix('.png').write_bytes(adb('exec-out', 'screencap', '-p', binary=True))
    path.with_suffix('.txt').write_text('\n'.join(f'{box} {label}' for label, box, _ in nodes() if label))


def camera_files():
    return [name.strip() for name in shell('ls /sdcard/DCIM/Camera').splitlines()]


def on_phone():
    """The originals in the camera folder; small copies of freed photos lie there too"""
    return {name for name in camera_files() if name.startswith('PXL_') and 'Drime preview' not in name}


def small_copy_in_camera(name):
    return f'{name.rsplit(".", 1)[0]} (Drime preview).jpg' in camera_files()


def backed_up():
    mine = {hashlib.sha256(p.read_bytes()).hexdigest(): p.name for p in pathlib.Path('pictures/phone').iterdir()}
    return {mine[f['sha']]: f for f in drime()['files'] if f['sha'] in mine and not f['trashed']}


def until(test, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if test():
            return True
        if gone():
            sys.exit(3)
        time.sleep(2)
    return test()


def memory(when, limit):
    """What Google Play counts since 2027: memory of the app's own, also the part that was packed away. In MB."""
    pid = shell(f'pidof {APP}').split()
    if not pid:
        return
    status = shell(f'su 0 cat /proc/{pid[0]}/status')
    parts = {name: int(size) // 1024 for name, size in re.findall(r'(RssAnon|VmSwap|VmHWM):\s+(\d+) kB', status)}
    used = parts.get('RssAnon', 0) + parts.get('VmSwap', 0)
    (OUT / f'memory-{when.replace(" ", "-")}.txt').write_text(shell(f'dumpsys meminfo {APP}'))
    check(f'memory {when}', 0 < used < limit, f'{used} MB, {parts}')


# --- what a person does


def allow_photos():
    """What the app says it does with photos, and then Android's question"""
    check('it says what it does with photos before Android asks', wait('^Fotos and your photos', 60) is not None)
    shot('photos-asked')
    tap('^Continue$')
    # (Android 14 is the first that offers only some)
    tap('^Allow all$' if ANDROID >= 34 else '^Allow$|^While using the app$')


def connect_drime(keyboard_covers_button=False):
    """From the welcome page through the list of clouds to Drime, its question about the photos, and on into the library"""
    tap('^Continue$', 30)
    shot('clouds')
    tap('^Drime', 30)
    wait('Sign in with Drime', 30)
    shot('sign-in')
    tap('Use an access token')
    # (a password field tells neither its name nor what is in it)
    field = next((node for node in nodes() if node[2].get('class') == 'android.widget.EditText'), None)
    press(field) if field else shell('input tap 540 1310')
    shell('input text access-1')
    time.sleep(1)
    if keyboard_covers_button:
        back()
    tap('^Connect$')
    # (asked right after signing in, over the list of clouds)
    allow_photos()
    check('Drime counts as connected', wait('Connected', 60) is not None)
    tap('^Next$', 10)


def sign_in():
    shell(f'monkey -p {APP} -c android.intent.category.LAUNCHER 1')
    check('the app starts and says what it can do', wait('^Welcome to Fotos', 90) is not None)
    shot('welcome')
    connect_drime()
    asked = lambda: wait('Add this phone to your library', 40) is not None
    check('it tells of the iPhone', asked() and find('Already in this library.*iPhone') is not None)
    time.sleep(3)
    shot('further-phone')
    back()
    check('and waits for the answer', asked())


def without_backup():
    press(seek('^Use without backup$', 4))
    check('it asks before it looks for faces', wait('^Group people in your photos', 60) is not None)
    shot('people-asked')
    press(seek('^Group people$', 4))
    check('the timeline opens', wait('^Photos', 60) is not None)
    time.sleep(12)
    shot('timeline')
    memory('with the timeline open', 2000)
    check('nothing is sent without backup', not backed_up(), len(backed_up()))
    known = devices()
    check('the phone is in the list of devices, without a folder', len(known) == 1 and not known[0].get('folderPath'), len(known))


def devices():
    lists = [f for f in drime()['files'] if f['path'].endswith('/fotos-devices.json') and not f['trashed']]
    return json.loads(lists[0]['text'])['devices'] if len(lists) == 1 else []


def fresh():
    """From the start page, whatever was open before"""
    shell(f'am force-stop {APP}')
    shell(f'monkey -p {APP} -c android.intent.category.LAUNCHER 1')
    wait('^Photos', 60)
    time.sleep(8)


def home():
    tap('^Photos')
    time.sleep(1)


def look_around():
    for tab in ('Search', 'Albums', 'Library'):
        tap(f'^{tab}')
        time.sleep(3)
        shot(tab.lower())
    home()


def account():
    node = find('Test$|Signed in as|Logged in as')
    press(node) if node else shell('input tap 1000 180')
    time.sleep(2)


def the_switch():
    return next(node for node in nodes() if node[2].get('class') == 'android.widget.Switch')


def turn():
    # (the whole row says that it is the switch, but only the right end of it turns)
    _, top, right, bottom = the_switch()[1]
    shell(f'input tap {right - 150} {(top + bottom) // 2}')
    time.sleep(2)


def back_up():
    tap('Backup|cloud|Back up')
    time.sleep(2)
    shot('backup')
    tap('^Select')
    time.sleep(3)
    shot('backup-folders')
    check('kinds can be left out', find('^Screenshots') is not None)
    check('the folders can be chosen', seek('^Camera', 6) is not None)
    back()
    time.sleep(2)
    seek('^Enable backup')
    check('the backup is off on a further phone', the_switch()[2].get('checked') == 'false')
    turn()
    shot('backup-on')
    until(lambda: len(backed_up()) == 6, 180)
    check('all pictures of the phone are in Drime, byte for byte', len(backed_up()) == 6, len(backed_up()))
    shot('backed-up')
    own = [device['folderPath'] for device in devices() if device.get('folderPath')]
    check('they are in a folder of its own', len(own) == 1 and all(f['path'].startswith(own[0] + '/') for f in backed_up().values()) and not own[0].endswith('/iPhone'))
    back()


def folder_pages():
    tap('Backup|cloud|Back up')
    press(seek('^Folder in Drime'))
    check('the folder can be changed', wait('own folder', 20) is not None)
    shot('folder')
    tap('^Camera uploads$')
    tap('^iPhone$')
    time.sleep(2)
    shot('folder-iphone')
    check('a folder can be taken', find('Back up to this folder') is not None)
    back(4)
    tap('^Library')
    press(seek('^iPhone', 8))
    time.sleep(4)
    shot('photos-of-the-iphone')
    # (the library is at its top again)
    fresh()


def later(part):
    """14 new pictures on the phone, in a folder that was not there before. Gives a count of those in Drime."""
    files = sorted(pathlib.Path('pictures/later').iterdir())[part * 14:part * 14 + 14]
    folder = f'/sdcard/Pictures/Later{part}'
    shell(f'mkdir -p {folder}')
    for file in files:
        adb('push', str(file), folder)
    shell('content call --uri content://media --method scan_volume --arg external_primary')
    mine = {hashlib.sha256(file.read_bytes()).hexdigest() for file in files}
    return lambda: len([1 for f in drime()['files'] if f['sha'] in mine])


def in_front():
    return APP in shell('dumpsys activity activities | grep -m1 ResumedActivity')


def leave(what, count):
    check(f'{what}: it runs', until(lambda: count() > 0, 90), count())
    shell('input keyevent HOME')
    time.sleep(1)
    check(f'{what}: the app is left before the end', not in_front() and count() < 14, count())


def leave_after_tap():
    """Switched on by hand: goes on with a notification"""
    tap('Backup|cloud|Back up')
    seek('^Enable backup')
    turn()
    count = later(0)
    time.sleep(3)
    fresh()
    tap('Backup|cloud|Back up')
    time.sleep(5)
    seek('^Enable backup')
    drime('slow', ms=4000)
    turn()
    leave('started with a tap', count)
    (OUT / 'job.txt').write_text(shell(f'dumpsys jobscheduler {APP}'))
    told = lambda: re.search(r'\d+ of \d+ backed up', shell('dumpsys notification --noredact')) is not None
    check('started with a tap: a notification shows how far it is', until(told, 20))
    check('started with a tap: it goes on after the app was left', until(lambda: count() >= 14, 120) and not in_front(), count())
    check('started with a tap: nothing is sent twice', count() == 14, count())
    fresh()


def leave_by_itself():
    drime('slow', ms=4000)
    count = later(1)
    fresh()
    leave('begun by itself', count)
    memory('in the background', 1000)
    check('begun by itself: it goes on after the app was left', until(lambda: count() >= 14, 180) and not in_front(), count())
    check('begun by itself: nothing is sent twice', count() == 14, count())
    services = shell(f'dumpsys activity services {APP}')
    check('begun by itself: no foreground service', 'isForeground=true' not in services)


def stop_in_notification():
    drime('slow', ms=9000)
    count = later(2)
    fresh()
    leave('to be stopped', count)
    time.sleep(3)
    shell('cmd statusbar expand-notifications')
    time.sleep(2)
    shot('notification')
    tap('^Stop\\b', 10)
    shell('cmd statusbar collapse')
    # (Drime may still finish what it had received)
    time.sleep(12)
    before = count()
    time.sleep(12)
    check('Stop in the notification ends the backup', count() == before < 14, f'{before}, {count()}')
    drime('slow', ms=0)
    fresh()
    check('and the rest goes when the app is opened again', until(lambda: count() >= 14, 120), count())


def edit():
    # not the first photo: that one is hidden later
    _, _, _, below = find(r'\bDec 14\b')[1]
    shell(f'input tap 180 {below + 120}')
    time.sleep(3)
    shot('photo')
    tap('^Edit$', 10)
    time.sleep(3)
    shot('editor')
    tap('^Adjust$', 10)
    shot('editor-adjust')
    tap('^Looks$', 10)
    # the looks lie in a row that goes on to the right
    _, top, _, bottom = find('^Original$')[1]
    shell(f'input swipe 950 {(top + bottom) // 2} 150 {(top + bottom) // 2} 400')
    time.sleep(1)
    tap('^Mono$', 10)
    shot('editor-looks')
    memory('in the editor', 2000)
    shell('input tap 1010 200')
    notes = lambda: any('"look":"mono"' in f.get('text', '') for f in drime()['files'])
    check('the edit is kept in Drime, next to the photo', until(notes, 30))
    # the first time the app says why Android asks about the original
    tap('^Continue$', 30)
    check('the original leaves the gallery', until(lambda: 'PXL_0005.jpg' not in on_phone(), 40), ' '.join(sorted(on_phone())))
    check('the edited photo takes its place there', until(lambda: small_copy_in_camera('PXL_0005.jpg'), 20), ' '.join(camera_files()))
    files = lambda: [f['path'] for f in drime()['files'] if not f['trashed'] and 'PXL_0005' in f['path']]
    check('the edited picture lies in Drime, beside the original', until(lambda: len(files()) == 2, 40), ' '.join(files()))
    time.sleep(4)
    shot('edited')
    back()


def collections():
    tap('^Library')
    # (no Trips: none of the test pictures knows where it was taken, and a card with nothing in it goes)
    for page in ('Duplicates', 'People', 'Places'):
        to_top()  # the one before may have been further down, and this one is above it
        node = seek(f'^{page}$', 3)
        if not check(f'{page} is in the library', node is not None):
            continue
        press(node)
        time.sleep(4)
        shot(page.lower())
        back()
        time.sleep(1)
    home()


def settings():
    account()
    press(seek('^About Fotos'))
    time.sleep(3)
    shot('about')
    back()
    tap('^Settings')
    time.sleep(1)
    shot('settings')
    back(2)


def people_in_drime():
    account()
    node = seek('^Search and people')
    if check('people are in the menu', node is not None):
        press(node)
        time.sleep(3)
        shot('people-in-drime')
        tap('^Keep people in Drime')
        time.sleep(2)
        shot('people-in-drime-on')
        parts = lambda: [f for f in drime()['files'] if '/analysis-v2-' in f['path'] and not f['trashed']]
        check('what is on the photos is kept in Drime', until(parts, 180), len(parts()))
        memory('while photos are looked at', 2000)
        back()
    back()


def free_up():
    # one copy in Drime goes bad: that photo has to stay
    if 'missing' in drime('damage', name='PXL_0001.jpg'):
        raise RuntimeError('PXL_0001.jpg is not in Drime')
    account()
    tap('^Free Up Space')
    time.sleep(2)
    shot('free-up')
    # everything, also what is from today
    press(seek('^∞', 3))
    press(seek('^Continue', 4))
    time.sleep(5)
    shot('free-up-found')
    before = on_phone()
    press(seek('^Move to device trash', 4))
    time.sleep(2)
    shot('free-up-asks')
    tap('^Confirm$', 10)
    allow()
    until(lambda: len(on_phone()) <= 1, 60)
    time.sleep(5)
    shot('freed')
    left = on_phone()
    check('the photo whose copy is damaged stays', 'PXL_0001.jpg' in left, ' '.join(left))
    check('the others leave the phone', left <= {'PXL_0001.jpg'}, ' '.join(left))
    without = [name for name in before - left if name.endswith('.jpg') and not small_copy_in_camera(name)]
    check('a small copy of each takes its place, in the same folder', not without, ' '.join(without))
    tap('^OK$|^Done$|^Close$|^Great', 5)


def shas(folder):
    """SHA-256 -> name of what lies in a folder of the phone"""
    lines = shell(f'sha256sum {folder}/* 2>/dev/null').splitlines()
    return {line.split()[0]: line.split('/')[-1] for line in lines if '/' in line}


def bring_back():
    before = shas('/sdcard/DCIM/Camera')
    pictures = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in pathlib.Path('pictures/phone').iterdir()}
    account()
    press(seek('^Restore originals'))
    time.sleep(4)
    shot('restore')
    press(seek('^Start$'))
    shot('restore-asks')
    tap('^Start$', 10)
    # (what is hidden stays in Drime: on the phone every app could see it)
    mine = set(pictures.values()) - set(before) - {pictures.get(name) for name in hidden_names}
    # (into the folder they were in)
    back_again = lambda: mine <= set(shas('/sdcard/DCIM/Camera'))
    is_back = until(back_again, 120)
    check('what was freed is back, byte for byte', is_back and len(mine) == 4, len(mine))
    check('what is hidden does not come back', len(hidden_names) == 1 and pictures[hidden_names[0]] not in shas('/sdcard/DCIM/Camera'), hidden_names)
    # (the page still lists what the other device has, which was never on this phone)
    check('the page says that they are back', wait('^Finished', 60) is not None)
    check('and no longer offers what was taken off', find('Removed by Free Up Space') is None)
    shot('restored')
    back(2)


def duplicates():
    shell('mkdir -p /sdcard/Pictures/Other && cp /sdcard/DCIM/Camera/PXL_0001.jpg /sdcard/Pictures/Other/copy.jpg')
    shell('content call --uri content://media --method scan_volume --arg external_primary')
    same = lambda: len([1 for folder in ('/sdcard/DCIM/Camera', '/sdcard/Pictures/Other') for name in shas(folder).values() if name in ('PXL_0001.jpg', 'copy.jpg')])
    check('there are two copies', same() == 2, same())
    fresh()
    tap('^Library')
    press(seek('^Duplicates$', 3))
    tap('^Merge all', 60)
    shot('duplicates')
    tap('^Merge$', 10)
    until(lambda: same() < 2, 60)
    time.sleep(3)
    check('one of the two copies stays', same() == 1, same())
    shot('duplicates-merged')
    back()


def trash():
    home()
    trashed = lambda: len([f for f in drime()['files'] if f['trashed'] and f['path'].endswith('.jpg')])
    before = trashed()
    shell('input tap 180 800')
    time.sleep(3)
    tap('^Trash$', 10)
    time.sleep(2)
    shot('trash-asks')
    # (asked only when it is on the phone too. "Trash" itself is the button below the next photo by now.)
    if node := find('^(Confirm|Delete|OK)$'):
        press(node)
    check('a deleted photo goes to the trash of Drime', until(lambda: trashed() > before, 40), trashed())
    check('nothing is deleted for good', drime()['erased'] == 0)
    back()
    tap('^Library')
    tap('^Trash', 20)
    time.sleep(3)
    shot('trash')
    # the first photo lies under the first date
    below = find(r'\w+ \d+, 20\d\d$')[1][3] + 120
    shell(f'input swipe 130 {below} 130 {below} 900')
    time.sleep(1)
    shot('trash-chosen')
    tap('^Restore$', 10)
    check('and comes back', until(lambda: trashed() == before, 40), trashed())
    back()


def hide():
    home()
    phone = on_phone()
    shell('input tap 180 800')
    time.sleep(3)
    before = {f['path']: f.get('text') for f in drime()['files'] if 'hidden' in f['path']}
    tap('^Add to$', 10)
    shot('photo-add-to')
    tap('^Move to locked folder', 10)
    time.sleep(1)
    shot('hide-asks')
    tap('^Confirm$', 10)
    allow()
    hidden = lambda: {f['path']: f.get('text') for f in drime()['files'] if 'hidden' in f['path']} != before
    check('what is hidden is noted in Drime, for the iPhone too', until(hidden, 40))
    until(lambda: on_phone() != phone, 30)
    hidden_names.extend(phone - on_phone())
    check('what is hidden leaves the photos of the phone', len(hidden_names) == 1, hidden_names)
    shot('hidden')
    back()


def allow():
    """Before Android 12 no app may remove photos without a question of Android"""
    if ANDROID < 31 and (node := wait('^Allow$', 40)):
        shot('android-asks')
        press(node)


def enter():
    """
    This phone has no lock of its own, so nothing is asked. The page of the library may grow above the row just when it is
    tapped: then another page opened.
    """
    for _ in range(4):
        tap('^Library')
        node = seek('^Locked folder$')
        shot('library-locked-folder')
        print('Locked folder is at', node[1])
        press(node)
        if wait('Dec 1\\d', 20):
            return
        shot('another-page')
        fresh()
    raise RuntimeError('the locked folder does not open')


def locked_folder():
    enter()
    check('the hidden photo is in the locked folder', wait('Dec 1\\d', 30) is not None)
    shot('locked-folder')
    fresh()


def search():
    tap('^Search')
    time.sleep(2)
    field = next((n for n in nodes() if n[2].get('class') == 'android.widget.EditText'), None)
    press(field) if field else shell('input tap 540 200')
    shell('input text IMG_0005')
    shell('input keyevent ENTER')
    time.sleep(6)
    shot('search-results')
    back()
    home()


def assistants():
    account()
    node = seek('^AI assistants')
    if check('AI assistants are in the menu', node is not None):
        press(node)
        time.sleep(3)
        shot('assistants')
        check('they can be set up', find('Set up with Cloudflare') is not None)
        back()
    back()


def gone():
    """The emulator is no more: nothing that follows says anything about the app."""
    return adb('get-state').strip() != 'device'


def run(*steps):
    for step in steps:
        try:
            step()
        except Exception as error:  # noqa: BLE001 - every step gets its try, and its trace
            if gone():
                sys.exit(3)
            traceback.print_exc()
            check(step.__name__.replace('_', ' '), False, error)
            fresh()


# --- what older versions of Android do differently: `run.sh <apk> versions`


def lying():
    """SHA-256 -> paths of all files in the folders for pictures, also of those in the phone's trash (.trashed-...)"""
    found = {}
    for line in shell("su 0 sh -c 'find /data/media/0/DCIM /data/media/0/Pictures -type f -exec sha256sum {} +'").splitlines():
        # (Android's own cache of small pictures goes with them)
        if ' /' in line and '/.thumbnails/' not in line:
            sha, path = line.split(maxsplit=1)
            found.setdefault(sha, []).append(path)
    return found


def in_trash(sha):
    paths = lying().get(sha, [])
    return bool(paths) and all('/.trashed-' in path for path in paths)


def share_of(index, data):
    """How much of a screenshot is the circle of that phone picture: its color is in no other one (see pictures.py)"""
    image = Image.open(io.BytesIO(data)).convert('RGB').convert('HSV')
    hue = (index / 6 + 0.55) % 1 * 255
    pixels = image.getdata()
    return round(100 * sum(1 for h, s, v in pixels if abs(h - hue) < 7 and s > 140 and v > 140) / len(pixels), 2)


SNAPSHOTS = '/data/system_ce/0/snapshots'


def recents(name, index):
    """Leaves the app and looks at the list of recent apps, and at the pictures Android has stored for it."""
    shell(f"su 0 sh -c 'rm -f {SNAPSHOTS}/*'")
    shell('input keyevent HOME')
    time.sleep(4)
    shell('input keyevent APP_SWITCH')
    time.sleep(4)
    shot(f'recents-{name}')
    seen = share_of(index, adb('exec-out', 'screencap', '-p', binary=True))
    stored = [
        share_of(index, adb('exec-out', 'su', '0', 'cat', f'{SNAPSHOTS}/{file}', binary=True))
        for file in shell(f'su 0 ls {SNAPSHOTS}').split()
        if file.endswith('.jpg')
    ]
    shell('input keyevent HOME')
    time.sleep(1)
    shell(f'monkey -p {APP} -c android.intent.category.LAUNCHER 1')
    time.sleep(4)
    print(f'{name}: {seen} % of the list, {stored} % of the stored pictures')
    return seen, max(stored, default=0)


def open_photo(day):
    _, _, _, below = wait(rf'\bDec {day}\b', 30)[1]
    shell(f'input tap 180 {below + 120}')
    time.sleep(4)


def other_photo_in_recents(when):
    """The check can see a photo there at all, and the list is as usual outside the locked folder."""
    home()
    open_photo(14)
    shot(f'open-photo-{when}')
    seen, stored = recents(f'open-photo-{when}', 4)
    check(f'{when}: an open photo is in the list of recent apps', seen > 1 and stored > 1, f'{seen}, {stored}')
    fresh()


def before_hiding():
    other_photo_in_recents('before')


def after_hiding():
    other_photo_in_recents('after')


def hidden_from_phone():
    shas = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in pathlib.Path('pictures/phone').iterdir()}
    check('what is hidden is not in the trash of the phone either', len(hidden_names) == 1 and shas[hidden_names[0]] not in lying())


def is_unseen(what):
    seen, stored = recents(what, 5)
    check(f'{what}: no hidden photo in the list of recent apps', seen < 0.05 and stored < 0.05, f'{seen}, {stored}')


def locked_in_recents():
    enter()
    shot('locked-folder')
    is_unseen('locked-folder')
    check('the folder is locked again', find('Dec 15') is None or find('^Photos') is not None)
    enter()
    open_photo(15)
    shot('hidden-photo')
    is_unseen('hidden-photo')
    enter()
    open_photo(15)
    # the menu at the top right has no name
    shell('input tap 1010 200')
    time.sleep(2)
    shot('hidden-photo-menu')
    tap('^Slideshow$', 10)
    time.sleep(4)
    data = adb('exec-out', 'screencap', '-p', binary=True)
    (OUT / 'slideshow.png').write_bytes(data)
    is_unseen('slideshow')
    fresh()


def freed_is_in_trash():
    shas = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in pathlib.Path('pictures/phone').iterdir()}
    freed = [sha for name, sha in shas.items() if name not in on_phone() and name not in hidden_names]
    check('what Free Up Space removed is in the trash of the phone, byte for byte', len(freed) == 4 and all(map(in_trash, freed)), len(freed))


def delete_one():
    count = later(0)
    fresh()
    check('new pictures are backed up', until(lambda: count() >= 14, 120), count())
    fresh()
    before = lying()
    trashed = lambda: len([f for f in drime()['files'] if f['trashed']])
    in_drime_trash = trashed()
    shell('input tap 180 800')
    time.sleep(3)
    shot('to-delete')
    tap('^Trash$', 10)
    time.sleep(2)
    if node := find('^(Confirm|Delete|OK)$'):
        press(node)
    allow()
    gone_ones = lambda: [sha for sha, paths in before.items() if '/.trashed-' not in ' '.join(paths) and in_trash(sha)]
    check('a deleted photo is in the trash of the phone, byte for byte', until(lambda: len(gone_ones()) == 1, 40), len(gone_ones()))
    missing = [path for sha in set(before) - set(lying()) for path in before[sha]]
    check('no file of the phone is gone for good', not missing, missing)
    check('its backup is in the trash of Drime', until(lambda: trashed() == in_drime_trash + 1, 30), trashed())
    shot('deleted')
    fresh()


def take_access_away():
    names = ['READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'ACCESS_MEDIA_LOCATION', 'READ_MEDIA_IMAGES', 'READ_MEDIA_VIDEO', 'READ_MEDIA_VISUAL_USER_SELECTED']
    for name in names:
        shell(f'pm revoke {APP} android.permission.{name}')
        shell(f'pm clear-permission-flags {APP} android.permission.{name} user-set user-fixed')


def access():
    trashed = lambda: len([f for f in drime()['files'] if f['trashed']])
    files, in_drime_trash = len(drime()['files']), trashed()
    shell(f'am force-stop {APP}')
    take_access_away()
    count = later(1)
    shell(f'monkey -p {APP} -c android.intent.category.LAUNCHER 1')
    no = "^(Deny|Don.t allow)$"
    node = wait(no, 60)
    shot('access-asked')
    check('without access the app asks again at the start', node is not None)
    if node:
        press(node)
    time.sleep(5)
    tap('^Backup|cloud|Back up')
    check('the Backup page says that there is no access', wait('No access to your photos', 20) is not None)
    shot('access-none')
    check('and shows no counts', find('Remainder') is None)
    time.sleep(10)
    check('nothing is sent without access', count() == 0, count())
    check('nothing counts as deleted', trashed() == in_drime_trash and len(drime()['files']) >= files, trashed())
    tap('^Allow all photos$')
    check('it says what it does with photos before Android asks again', wait('^Fotos and your photos', 20) is not None)
    tap('^Continue$')
    time.sleep(3)
    shot('access-question')
    if ANDROID >= 34:
        some_photos(count)
    else:
        allow_storage()
    check('with access the backup goes on by itself', until(lambda: count() >= 14, 120), count())
    time.sleep(3)
    shot('access-all')
    check('and the page says nothing of access any more', find('No access to your photos|Access to some photos') is None)
    check('nothing counts as deleted after that', trashed() == in_drime_trash, trashed())
    fresh()


def allow_storage():
    """Android 11 and 12 ask in a dialog. Once they ask no more, the app opens its own page in the settings instead."""
    node = wait('^Allow$|^While using the app$|^App info$', 20)
    if node and node[0] == 'App info':
        for permission in ('READ_EXTERNAL_STORAGE', 'ACCESS_MEDIA_LOCATION'):
            shell(f'pm grant {APP} android.permission.{permission}')
        back()
    else:
        tap('^Allow$|^While using the app$', 5)


def some_photos(count):
    tap('^(Select photos|Allow limited access)', 20)
    time.sleep(5)
    shot('access-picker')
    photo = next(node for node in nodes() if re.search('Photo taken|Media taken', node[0], re.I))
    press(photo)
    shot('access-picked')
    tap(r'^(Allow|Add|Done)\b(?!.*(all|limited))', 10)
    check('the Backup page says that it sees only some photos', wait('Access to some photos only', 30) is not None)
    until(lambda: count() >= 1, 60)
    time.sleep(15)
    shot('access-some')
    check('only the chosen photo is sent', count() == 1, count())
    tap('^Allow all photos$')
    time.sleep(3)
    shot('app-settings')
    press(seek('^Permissions', 3))
    tap('^Photos and videos', 15)
    tap('^(Always allow all|Allow all|Allow)$', 15)
    shot('app-settings-allowed')
    back(3)


def store_bar():
    """A quiet status bar"""
    shell('settings put global sysui_demo_allowed 1')
    for command in ('enter', 'clock -e hhmm 0941', 'notifications -e visible false', 'battery -e level 100 -e plugged false',
                    'network -e wifi show -e level 4 -e fully true', 'network -e mobile hide'):
        shell(f'am broadcast -a com.android.systemui.demo -e command {command}')
    time.sleep(1)


def store():
    """The pictures for the entry in Google Play (docs/play-store/listing.md), with free photos"""
    shell(f'monkey -p {APP} -c android.intent.category.LAUNCHER 1')
    wait('^Welcome to Fotos', 90)
    # (on this lower screen the keyboard covers the button)
    connect_drime(keyboard_covers_button=True)
    wait('Add this phone to your library', 60)
    press(seek('^Back up this phone', 4))
    wait('^Group people in your photos', 30)
    if find('^Group people in your photos'):
        press(seek('^Group people$', 4))
    check('all are backed up', until(lambda: len(backed_up()) >= 21, 240), len(backed_up()))
    # the timeline learns a while later that they are in Drime
    time.sleep(45)
    fresh()
    time.sleep(20)
    store_bar()


def store_photos():
    shot('store-photos')
    scroll()
    time.sleep(2)
    shot('store-photos-more')
    fresh()
    # the second photo of the first day
    shell('input tap 405 620')
    time.sleep(4)
    shot('store-photo')
    tap('^Edit$', 10)
    time.sleep(3)
    tap('^Looks$', 10)
    time.sleep(2)
    shot('store-editor')
    fresh()


def store_backup():
    tap('Backup|cloud|Back up')
    time.sleep(3)
    shot('store-backup')
    fresh()


def store_free_up():
    account()
    tap('^Free Up Space')
    time.sleep(2)
    press(seek('^∞', 4))
    press(seek('^Continue', 5))
    time.sleep(6)
    shot('store-free-up')
    fresh()


def store_pages():
    tap('^Library')
    time.sleep(4)
    shot('store-library')
    tap('^Search')
    time.sleep(2)
    press(next(node for node in nodes() if node[2].get('class') == 'android.widget.EditText'))
    shell('input text mountains')
    shell('input keyevent ENTER')
    time.sleep(12)
    shot('store-search')


if IS_STORE:
    run(store, store_photos, store_backup, store_free_up, store_pages)
    sys.exit(1 if failed else 0)
if sys.argv[1:] == ['versions']:
    run(sign_in, without_backup, back_up, before_hiding, home, hide, hidden_from_phone, locked_in_recents, after_hiding, free_up, freed_is_in_trash, delete_one, access)
else:
    run(sign_in, without_backup, look_around, back_up, folder_pages, home, edit, home, collections, settings, people_in_drime, assistants, search, hide, locked_folder, home, free_up, bring_back, duplicates, trash, fresh, leave_after_tap, leave_by_itself, stop_in_notification)
check('nothing was asked of Drime that it does not know', not drime()['refused'], len(drime()['refused']))
log = (OUT / 'logcat.txt').read_text(errors='replace')
check('no crash', 'FATAL EXCEPTION' not in log and f'Fatal signal' not in log)
print('\n'.join(line[:300] for line in log.splitlines() if re.search(r'flutter.*(severe|warning|exception|error)', line, re.I))[:6000])
print(*drime()['refused'], sep='\n')
sys.exit(1 if failed else 0)
