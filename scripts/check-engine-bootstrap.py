#!/usr/bin/env python3
"""Guard the guest bootstrap shell payloads in OCEngine.m.

Extracts every bootstrap shell payload from the ObjC string
literals (phase 1 lines in order, the post-serve script, the
diagnostics script, the terminal script), parses each with
bash -n, and asserts the phase 1 typed payload stays tiny:
each line under 256 bytes, under 640 total, with the password
export bracketed by stty -echo / stty echo in one group. All
boot logic lives in the boot script; phase 1 only fetches it
(when the overlay copy is stale, hash-checked) and invokes it.
Typed multi-line scripts lost whole groups on the serial
console twice (f114063: ~3 KB typed, bytes dropped while the
shell blocked; 2026-12-06: prompt-awaited groups still
swallowed the serve launch); this check makes that regression
fail the build instead of reaching a device.
"""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

ENGINE = Path(__file__).resolve().parent.parent / "OpenCode" / "Engine" / "OCEngine.m"

LITERAL = r'@"((?:\\.|[^"\\])*)"'


def unescape(s: str) -> str:
    out = []
    i = 0
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s):
            n = s[i + 1]
            out.append({"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'"}.get(n, n))
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def method_body(src: str, signature: str) -> str:
    start = src.index(signature)
    end = src.index("\n}\n", start)
    return src[start:end]


def payload_lines(body: str) -> list[str]:
    lines = []
    for raw in body.splitlines():
        stripped = raw.strip()
        m = None
        if stripped.startswith('@"') or stripped.startswith("[NSString stringWithFormat:@"):
            m = re.search(LITERAL, raw)
        else:
            m = re.search(r"(?:appendString:|appendFormat:)\s*" + LITERAL, raw)
        if m:
            lines.append(unescape(m.group(1)))
    return lines


def bash_n(name: str, payload: str) -> None:
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as f:
        f.write(payload)
        path = f.name
    result = subprocess.run(["bash", "-n", path], capture_output=True, text=True)
    if result.returncode != 0:
        print(f"FAIL: bash -n rejected {name}:\n{result.stderr}")
        sys.exit(1)
    print(f"OK bash -n {name} ({len(payload.encode())} bytes)")


def main() -> None:
    src = ENGINE.read_text()

    phase1 = payload_lines(method_body(src, "- (NSArray<NSString *> *)phase1Lines {"))

    def fill(line: str) -> str:
        # The password is 32 hex chars; the boot-script hash is 64.
        return line.replace("%@", "0" * 32) if "OPENCODE_SERVER_PASSWORD=" in line else line.replace("%@", "0" * 64)

    phase1_payload = "".join(fill(line) for line in phase1)
    bash_n("phase1", phase1_payload)

    total = len(phase1_payload.encode())
    print(f"phase1 typed payload: {total} bytes, {len(phase1)} lines")
    if total >= 640:
        print(f"FAIL: phase1 payload is {total} bytes, at or over the 640 byte budget (boot logic belongs in the boot script)")
        sys.exit(1)
    for line in phase1:
        if len(fill(line).encode()) >= 256:
            print(f"FAIL: phase1 line at or over 256 bytes: {line[:80]!r}")
            sys.exit(1)
    print("OK every phase1 line under 256 bytes")
    if "opencode-boot.sh" not in phase1_payload:
        print("FAIL: phase1 does not invoke opencode-boot.sh")
        sys.exit(1)
    # The overlay copy wins: the hash compare runs before any
    # fetch, so a current script boots offline; the fetch is
    # hash-verified before it replaces the live script.
    for needle in ("sha256sum opencode-boot.sh", "curl -fsSL", "releases/download/t1/boot.sh", "sha256sum opencode-boot.sh.new", "opencode-boot.sh.new"):
        if needle not in phase1_payload:
            print(f"FAIL: phase1 missing {needle!r} (overlay-first fetch with hash verify)")
            sys.exit(1)
    if phase1_payload.index("sha256sum opencode-boot.sh") > phase1_payload.index("curl -fsSL"):
        print("FAIL: phase1 fetches before checking the overlay copy (offline boot would break)")
        sys.exit(1)
    print("OK phase1 prefers the overlay boot script, fetches hash-verified when stale")

    groups: list[str] = []
    current = ""
    for line in phase1:
        line = fill(line)
        if len(line.encode()) > 512:
            print(f"FAIL: phase1 line over 512 bytes: {line[:80]!r}")
            sys.exit(1)
        if current and len(current.encode()) + len(line.encode()) > 512:
            groups.append(current)
            current = ""
        current += line
    if current:
        groups.append(current)
    print(f"phase1 groups: {len(groups)} ({[len(g.encode()) for g in groups]} bytes)")

    pw_group = next((g for g in groups if "OPENCODE_SERVER_PASSWORD=" in g), None)
    if pw_group is None:
        print("FAIL: password export missing from phase1")
        sys.exit(1)
    if not (pw_group.index("stty -echo") < pw_group.index("OPENCODE_SERVER_PASSWORD=") < pw_group.index("stty echo")):
        print("FAIL: password export is not bracketed by stty -echo / stty echo in one group")
        sys.exit(1)
    print("OK password group keeps stty -echo / stty echo around the export")

    for marker in ("systemctl stop opencode-vsock-proxy", "PERF guest", "app.py started", "A tool is missing"):
        if marker in phase1_payload:
            print(f"FAIL: {marker!r} is back in phase1; it belongs in postServeBootstrap")
            sys.exit(1)
    print("OK phase1 carries no post-serve work")

    post_serve = "".join(payload_lines(method_body(src, "- (NSString *)postServeBootstrap {")))
    bash_n("postServe", post_serve)
    for marker in ("systemctl stop opencode-vsock-proxy", "vsock proxy 4096 tuned", "app.py started", "PERF guest", "ERROR A tool is missing"):
        if marker not in post_serve:
            print(f"FAIL: {marker!r} missing from postServeBootstrap")
            sys.exit(1)
    print("OK postServe carries the moved work with identical markers")

    bash_n("diagnostics", "".join(payload_lines(method_body(src, "- (NSString *)diagnosticsBootstrap {"))))
    bash_n("terminal", "".join(payload_lines(method_body(src, "- (NSString *)terminalBootstrap {"))))

    for needle in ('sendConsoleText:@"cat /tmp/opencode-serve.log', 'sendConsoleText:@"ss -ltn'):
        if needle not in src:
            print(f"FAIL: serve recovery line missing: {needle}")
            sys.exit(1)
    print("OK serve recovery lines present")
    print("all bootstrap checks passed")


if __name__ == "__main__":
    main()
