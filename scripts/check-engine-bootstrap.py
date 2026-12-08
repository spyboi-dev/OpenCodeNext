#!/usr/bin/env python3
"""Guard the guest bootstrap shell payloads in OCEngine.m.

Extracts every bootstrap shell payload from the ObjC string
literals (phase 1 lines in order, the post-serve script, the
diagnostics script, the terminal script), parses each with
bash -n, and asserts the phase 1 typed payload stays tiny:
each line under 256 bytes, groups under 512, under 1024
total, with the password export bracketed by stty -echo /
stty echo in one group. All boot logic lives in the boot
script; phase 1 only receives it from the host when the
overlay copy is stale (hash-checked; the guest never
fetches over its own network — 2026-12-07 the guest-side
fetch died on DNS seconds after the login prompt) and
invokes it.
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
        # The password is 32 hex chars; the boot-script hash is 64;
        # the boot-script size is 5 digits.
        line = line.replace("%lld", "21762")
        return line.replace("%@", "0" * 32) if "OPENCODE_SERVER_PASSWORD=" in line else line.replace("%@", "0" * 64)

    phase1_payload = "".join(fill(line) for line in phase1)
    bash_n("phase1", phase1_payload)

    total = len(phase1_payload.encode())
    print(f"phase1 typed payload: {total} bytes, {len(phase1)} lines")
    # 2048 total: the verified-receive lines (accept-loop
    # receiver written by printf lines, readiness-gated
    # OC-RECV, ready wait with PROGRESS heartbeat, the
    # /tmp run copy with OC-BOOT-LAUNCH / OC-BOOT-EXIT
    # liveness brackets) replaced the one-connection
    # receiver whose single accept a refused bridge
    # stream could burn (2026-12-07 stuck at 10%, then
    # the silent boot-script exit). The load-bearing
    # guards are per-line <256 and prompt-awaited groups
    # <=512 below; the total cap keeps boot logic from
    # creeping back into phase 1.
    if total >= 2048:
        print(f"FAIL: phase1 payload is {total} bytes, at or over the 2048 byte budget (boot logic belongs in the boot script)")
        sys.exit(1)
    for line in phase1:
        if len(fill(line).encode()) >= 256:
            print(f"FAIL: phase1 line at or over 256 bytes: {line[:80]!r}")
            sys.exit(1)
    print("OK every phase1 line under 256 bytes")
    if "opencode-boot.sh" not in phase1_payload:
        print("FAIL: phase1 does not invoke opencode-boot.sh")
        sys.exit(1)
    # The overlay copy wins: the hash compare runs before the
    # receiver starts, so a current script boots offline; the
    # received copy is hash-verified before it replaces the
    # live script. The guest never fetches over its own
    # network: no URL may appear in phase 1. Warm-first
    # split (t7): phase 1 hashes and launches a current
    # script in two groups; the receiver lines live in
    # phase1ReceiverLines and are typed only after the
    # guest answers OC-SCRIPT-STALE.
    receiver = payload_lines(method_body(src, "- (NSArray<NSString *> *)phase1ReceiverLines {"))
    receiver_payload = "".join(fill(line) for line in receiver)
    bash_n("phase1Receiver", receiver_payload)
    combined_payload = phase1_payload + receiver_payload
    for needle in ("sha256sum opencode-boot.sh", "OC-SCRIPT-STALE", "cp opencode-boot.sh /tmp/opencode-boot.sh", "OC-BOOT-LAUNCH", "OC-BOOT-EXIT"):
        if needle not in phase1_payload:
            print(f"FAIL: warm phase1 missing {needle!r} (hash, launch, stale signal)")
            sys.exit(1)
    for needle in ("LocalPort=>$ARGV[0]", "OC-RECV boot.sh 4097", "sha256sum $ARGV[1]", "/tmp/boot.sh.new", "/tmp/boot.ready", "PROGRESS 12 Waiting for tools", "/tmp/recv.ready", "$g<$ARGV[3]", "setsid perl /tmp/recv.pl"):
        if needle not in receiver_payload:
            print(f"FAIL: receiver lines missing {needle!r} (host receive with hash verify)")
            sys.exit(1)
    if "setsid perl" in phase1_payload or "LocalPort" in phase1_payload:
        print("FAIL: warm phase1 types receiver lines (they belong behind OC-SCRIPT-STALE)")
        sys.exit(1)
    if "github.com" in combined_payload or "curl" in combined_payload:
        print("FAIL: phase1 fetches over the guest network (the host delivers the script; guest DNS at boot is the 2026-12-07 failure)")
        sys.exit(1)
    print("OK phase1 prefers the overlay boot script, receives hash-verified from the host when stale")
    for line in receiver:
        if len(fill(line).encode()) >= 256:
            print(f"FAIL: receiver line at or over 256 bytes: {line[:80]!r}")
            sys.exit(1)
    print("OK every receiver line under 256 bytes")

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
    if len(groups) > 2:
        print(f"FAIL: warm phase1 takes {len(groups)} prompt-awaited groups (target 2; every group is a console round trip on the critical path)")
        sys.exit(1)
    print("OK warm phase1 is two groups")
    rgroups: list[str] = []
    current = ""
    for line in receiver:
        line = fill(line)
        if current and len(current.encode()) + len(line.encode()) > 512:
            rgroups.append(current)
            current = ""
        current += line
    if current:
        rgroups.append(current)
    print(f"receiver groups: {len(rgroups)} ({[len(g.encode()) for g in rgroups]} bytes)")

    pw_group = next((g for g in groups if "OPENCODE_SERVER_PASSWORD=" in g), None)
    if pw_group is None:
        print("FAIL: password export missing from phase1")
        sys.exit(1)
    if not (pw_group.index("stty -echo") < pw_group.index("OPENCODE_SERVER_PASSWORD=") < pw_group.index("stty echo")):
        print("FAIL: password export is not bracketed by stty -echo / stty echo in one group")
        sys.exit(1)
    print("OK password group keeps stty -echo / stty echo around the export")

    for marker in ("systemctl stop opencode-vsock-proxy", "PERF guest", "app.py started", "A core tool is missing"):
        if marker in phase1_payload:
            print(f"FAIL: {marker!r} is back in phase1; it belongs in postServeBootstrap")
            sys.exit(1)
    print("OK phase1 carries no post-serve work")

    post_serve = "".join(payload_lines(method_body(src, "- (NSString *)postServeBootstrap {")))
    bash_n("postServe", post_serve)
    for marker in ("systemctl stop opencode-vsock-proxy", "vsock proxy 4096 tuned", "app.py started", "PERF guest", "ERROR A core tool is missing", "extras installing"):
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
