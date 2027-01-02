#!/usr/bin/env python3
"""Makes mobile/assets/agent-server.js, the server for AI assistants that people put into their own Cloudflare account.

It is that of the iPhone app (https://github.com/saurabhhbansal/fotos, Resources/agent-server.js), with the words for
assistants changed where they speak of an iPhone. The code is the same.

It stays at PINNED: the last version the iPhone app published under the GPL. Later ones are not free to use here
(this app is AGPL-3.0, and whatever it ships may be reused), so taking one is the owner's decision.

    git -C path/to/fotos show PINNED:Resources/agent-server.js > server.js
    python3 scripts/agent_server.py server.js
    python3 scripts/agent_server.py --check    # fails if the copy here is not made from PINNED
"""

import hashlib
import json
import pathlib
import re
import sys
import urllib.request

PINNED = "cd8141e331b1d205c5c5d6161fa5d4b8425baf33"
SOURCE = f"https://github.com/saurabhhbansal/fotos/tree/{PINNED[:7]}/worker"
ORIGINAL = f"https://raw.githubusercontent.com/saurabhhbansal/fotos/{PINNED}/Resources/agent-server.js"
TARGET = pathlib.Path(__file__).parents[1] / "mobile/assets/agent-server.js"

WORDS = [
    ("with a preview on the iPhone", ""),
    ("(a preview stays, the photo stays in the library)", "(the photo stays in the library)"),
    ("cannot be in an iPhone album", "cannot be in an album"),
    ("the question iOS asks", "the question the phone asks"),
    ("The iPhone", "The phone"),
    ("the iPhone", "the phone"),
    ("(iPhone + Drime cloud)", "(Android phone + Drime cloud)"),
]


def for_android(text: str) -> str:
    for old, new in WORDS:
        text = text.replace(old, new)
    text = text.replace("only in Drime ,", "only in Drime,")
    left = re.findall(r".{0,40}(?:iPhone|\biOS\b).{0,40}", text)
    if left:
        sys.exit(f"Still about the iPhone: {left}")
    lines = text.split("\n")
    # the folder on `main` there is no longer under the GPL
    lines = [f"// Source: {SOURCE}" if line.startswith("// Source: ") else line for line in lines]
    at = next(i for i, line in enumerate(lines) if line.startswith("// about: "))
    about = json.loads(lines[at].removeprefix("// about: "))
    rest = "\n".join(lines[at + 1 :])
    # another one than the iPhone's, so that the app sees which of the two is there
    about["build"] = hashlib.sha256(rest.encode()).hexdigest()[:12]
    lines[at] = "// about: " + json.dumps(about, separators=(",", ":"))
    lines[at - 1] = "// Made by worker/scripts/app-bundle.mjs from worker/src, and by scripts/agent_server.py of fotos-android."
    return "\n".join(lines)


def main() -> None:
    if sys.argv[1:] != ["--check"]:
        TARGET.write_text(for_android(pathlib.Path(sys.argv[1]).read_text()))
        return
    with urllib.request.urlopen(ORIGINAL, timeout=30) as response:
        original = response.read().decode()
    if for_android(original) != TARGET.read_text():
        sys.exit(
            "::error file=mobile/assets/agent-server.js::This is not the server made from the pinned version. "
            "See scripts/agent_server.py."
        )


main()
