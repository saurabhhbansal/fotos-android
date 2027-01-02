#!/usr/bin/env python3
"""Makes mobile/assets/agent-server.js, the server for AI assistants that people put into their own Cloudflare account.

It is that of the iPhone app (https://github.com/saurabhhbansal/fotos, Resources/agent-server.js), with the words for
assistants changed where they speak of an iPhone. The code is the same.

    python3 scripts/agent_server.py path/to/fotos/Resources/agent-server.js
    python3 scripts/agent_server.py --check    # warns if the iPhone app has a newer one
"""

import hashlib
import json
import pathlib
import re
import sys
import urllib.request

NEWEST = "https://raw.githubusercontent.com/saurabhhbansal/fotos/main/Resources/agent-server.js"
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
    with urllib.request.urlopen(NEWEST, timeout=30) as response:
        newest = response.read().decode()
    if for_android(newest) != TARGET.read_text():
        print(
            "::warning file=mobile/assets/agent-server.js::The iPhone app has a newer server for AI assistants. "
            "Run scripts/agent_server.py with it."
        )


main()
