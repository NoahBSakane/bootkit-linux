#!/usr/bin/env python3
"""Tests use tiny fake USB directories, fake commands and a TMPDIR workspace."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parent
SCRIPT = BASE / "usb-update.sh"
MAX_ARTIFACT = 3210000000
ARTIFACTS = ["bootkit-linux-iso-amd64", "bootkit-linux-iso-arm64"]
WINDOWS_NAMES = ["Windows_Test_A.iso", "Windows_Test_B.iso"]
WINDOWS_REMOVE = ["Win_Old_1.iso", "Win_Old_2.iso"]
PROTECTED = [
    "ISO/installer/OldWindows.iso",
    "ISO/installer/netinst-test.iso",
    "ISO/installer/Win_Old_Keep.iso",
    "ISO/live/sample-desktop-amd64.iso",
    "ISO/asset/asset.bin",
    "notes/data",
    "archive/data",
    "misc-user/data",
    "ventoy/config",
    "ISO/asset/.keep.partial-OLD123",
]
OLD_WINDOWS = ["ISO/installer/" + name for name in WINDOWS_REMOVE]
OBSOLETE_BOOTKIT = ["ISO/live/bootkit-linux-old.iso", "ISO/live/bootkit-linux-ancient.iso"]
EXISTING_NEW = ["ISO/live/bootkit-linux-amd64.iso", "ISO/live/bootkit-linux-arm64.iso"]


def invoke(label, script, env, expected_code, expected_texts=(), args=("--check",)):
    try:
        result = subprocess.run(
            ["/bin/bash", str(script), *args], env=env, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False,
            timeout=120,
        )
    except subprocess.TimeoutExpired as exc:
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        raise AssertionError(
            f"{label}: timed out after 120 seconds\n{output}") from exc
    assert result.returncode == expected_code, (label, result.returncode, result.stdout)
    for text in expected_texts:
        assert text in result.stdout, (label, text, result.stdout)
    first = expected_texts[0] if expected_texts else ""
    print(f"PASS {label}: exit={result.returncode}; {first}")
    return result


def snapshot(root):
    result = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        base = Path(dirpath)
        for name in list(dirnames):
            path = base / name
            if path.is_symlink():
                result[str(path.relative_to(root))] = "symlink:" + os.readlink(path)
                dirnames.remove(name)
        for name in filenames:
            path = base / name
            relative = str(path.relative_to(root))
            if path.is_symlink():
                result[relative] = "symlink:" + os.readlink(path)
            else:
                result[relative] = hashlib.sha256(path.read_bytes()).hexdigest()
    return result


def write_windows_source(directory, entries):
    directory.mkdir(parents=True, exist_ok=True)
    lines = []
    for filename, data, override in entries:
        (directory / filename).write_bytes(data)
        digest = override or hashlib.sha256(data).hexdigest()
        lines.append(f"{digest}  {filename}")
    (directory / "SHA256SUMS").write_text("\n".join(lines) + "\n")


def main():
    work = Path(tempfile.mkdtemp(prefix="usb-update-test.", dir=tempfile.gettempdir()))
    try:
        run_all(work)
    finally:
        shutil.rmtree(work, ignore_errors=True)
        print(f"Removed test workspace: {work}")


def run_all(work):
    source = work / "windows-source"
    source_bad = work / "windows-bad"
    source_missing = work / "windows-no-manifest"
    source_unsafe = work / "windows-unsafe"
    usb = work / "usb"
    binary = work / "bin"
    temp = work / "internal-temp"
    for directory in (usb / "ISO/installer", usb / "ISO/live", binary, temp,
                      source_missing, source_unsafe):
        directory.mkdir(parents=True, exist_ok=True)
    case_probe = work / "CaseSensitivityProbe"
    case_probe.write_text("probe\n")
    workspace_case_sensitive = not (work / "casesensitivityprobe").exists()
    case_probe.unlink()

    write_windows_source(source, [
        (WINDOWS_NAMES[0], b"windows A data\n", None),
        (WINDOWS_NAMES[1], b"windows B longer data\n", None),
    ])
    write_windows_source(source_bad, [
        (WINDOWS_NAMES[0], b"windows A data\n", "0" * 64),
    ])
    (source_unsafe / "SHA256SUMS").write_text("0" * 64 + "  ../evil.iso\n")
    source_symlink = work / "windows-symlink"
    source_symlink.mkdir()
    (source_symlink / "real.iso").write_bytes(b"real iso data\n")
    (source_symlink / "Windows_Symlink.iso").symlink_to(source_symlink / "real.iso")
    symlink_digest = hashlib.sha256((source_symlink / "real.iso").read_bytes()).hexdigest()
    (source_symlink / "SHA256SUMS").write_text(
        f"{symlink_digest}  Windows_Symlink.iso\n")

    source_nonascii = work / "windows-nonascii"
    source_nonascii.mkdir()
    nonascii_name = "Ä_test.iso"
    (source_nonascii / nonascii_name).write_bytes(b"nonascii iso data\n")
    nonascii_digest = hashlib.sha256(b"nonascii iso data\n").hexdigest()
    (source_nonascii / "SHA256SUMS").write_text(
        f"{nonascii_digest}  {nonascii_name}\n")
    source_dash = work / "windows-dash"
    source_dash.mkdir()
    (source_dash / "-evil.iso").write_bytes(b"dash iso data\n")
    dash_digest = hashlib.sha256(b"dash iso data\n").hexdigest()
    (source_dash / "SHA256SUMS").write_text(f"{dash_digest}  -evil.iso\n")
    source_dotdot = work / "windows-dotdot"
    source_dotdot.mkdir()
    (source_dotdot / "..evil.iso").write_bytes(b"dotdot iso data\n")
    dotdot_digest = hashlib.sha256(b"dotdot iso data\n").hexdigest()
    (source_dotdot / "SHA256SUMS").write_text(f"{dotdot_digest}  ..evil.iso\n")
    source_dupcase = work / "windows-dupcase"
    source_dupcase.mkdir()
    (source_dupcase / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    dup_digest = hashlib.sha256(b"windows A data\n").hexdigest()
    (source_dupcase / "SHA256SUMS").write_text(
        f"{dup_digest}  {WINDOWS_NAMES[0]}\n"
        f"{dup_digest}  {WINDOWS_NAMES[0].lower()}\n")
    source_dot = work / "windows-dot"
    write_windows_source(source_dot, [
        (".hidden.iso", b"dot iso data\n", None),
    ])
    source_partialname = work / "windows-partialname"
    write_windows_source(source_partialname, [
        ("Windows.partial-test.iso", b"partial name iso data\n", None),
    ])
    source_dotpartial = work / "windows-dotpartial"
    write_windows_source(source_dotpartial, [
        (".partial-test.iso", b"dot partial iso data\n", None),
    ])
    source_crlf = work / "windows-crlf"
    source_crlf.mkdir()
    (source_crlf / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_crlf / WINDOWS_NAMES[1]).write_bytes(b"windows B longer data\n")
    crlf_digest_a = hashlib.sha256(b"windows A data\n").hexdigest()
    crlf_digest_b = hashlib.sha256(b"windows B longer data\n").hexdigest()
    (source_crlf / "SHA256SUMS").write_bytes(
        f"{crlf_digest_a}  {WINDOWS_NAMES[0]}\n{crlf_digest_b}  {WINDOWS_NAMES[1]}\r\n".encode())
    source_upper = work / "windows-upper-ext"
    source_upper.mkdir()
    (source_upper / "Windows_Upper.ISO").write_bytes(b"upper iso data\n")
    upper_digest = hashlib.sha256(b"upper iso data\n").hexdigest()
    (source_upper / "SHA256SUMS").write_text(f"{upper_digest}  Windows_Upper.ISO\n")
    source_skip = work / "windows-skip-noniso"
    source_skip.mkdir()
    (source_skip / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_skip / "Windows_Notes.txt").write_bytes(b"notes\n")
    skip_digest = hashlib.sha256(b"windows A data\n").hexdigest()
    notes_digest = hashlib.sha256(b"notes\n").hexdigest()
    (source_skip / "SHA256SUMS").write_text(
        f"{notes_digest}  Windows_Notes.txt\n{skip_digest}  {WINDOWS_NAMES[0]}\n")
    source_trailing_space = work / "windows-trailing-space"
    source_trailing_space.mkdir()
    (source_trailing_space / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    trailing_digest = hashlib.sha256(b"windows A data\n").hexdigest()
    (source_trailing_space / "SHA256SUMS").write_text(
        f"{trailing_digest}  {WINDOWS_NAMES[0]} \n")
    source_trailing_dot = work / "windows-trailing-dot"
    source_trailing_dot.mkdir()
    (source_trailing_dot / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_trailing_dot / "SHA256SUMS").write_text(
        f"{trailing_digest}  {WINDOWS_NAMES[0]}.\n")
    source_trailing_tab = work / "windows-trailing-tab"
    source_trailing_tab.mkdir()
    (source_trailing_tab / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_trailing_tab / "SHA256SUMS").write_text(
        f"{trailing_digest}  {WINDOWS_NAMES[0]}\t\n")
    source_empty_name = work / "windows-empty-name"
    source_empty_name.mkdir()
    (source_empty_name / "SHA256SUMS").write_text(f"{trailing_digest}  \n")
    source_tilde = work / "windows-tilde"
    source_tilde.mkdir()
    (source_tilde / "Windows~Test.iso").write_bytes(b"tilde iso data\n")
    tilde_digest = hashlib.sha256(b"tilde iso data\n").hexdigest()
    (source_tilde / "SHA256SUMS").write_text(f"{tilde_digest}  Windows~Test.iso\n")
    source_bad_digest = work / "windows-bad-digest"
    source_bad_digest.mkdir()
    (source_bad_digest / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_bad_digest / "SHA256SUMS").write_text(
        "g" * 64 + f"  {WINDOWS_NAMES[0]}\n")
    source_bad_separator = work / "windows-bad-separator"
    source_bad_separator.mkdir()
    (source_bad_separator / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_bad_separator / "SHA256SUMS").write_text(
        f"{trailing_digest}XX{WINDOWS_NAMES[0]}\n")
    source_noiso = work / "windows-noiso"
    source_noiso.mkdir()
    (source_noiso / "Windows_Notes.txt").write_bytes(b"notes\n")
    (source_noiso / "SHA256SUMS").write_text(f"{notes_digest}  Windows_Notes.txt\n")
    source_skip_control = work / "windows-skip-control"
    source_skip_control.mkdir()
    (source_skip_control / WINDOWS_NAMES[0]).write_bytes(b"windows A data\n")
    (source_skip_control / "Windows\tNotes.txt").write_bytes(b"notes\n")
    (source_skip_control / "SHA256SUMS").write_text(
        f"{notes_digest}  Windows\tNotes.txt\n{trailing_digest}  {WINDOWS_NAMES[0]}\n")

    fake_gh = f"#!{sys.executable}\n" + r'''
import hashlib, os, pathlib, sys
args = sys.argv[1:]
expected_account = os.environ.get("MOCK_EXPECT_ACCOUNT", "NoahBSakane")
if args[:2] == ["auth", "token"]:
    assert args[2:] == ["-u", expected_account], args
    print("fake-test-token")
    raise SystemExit(0)
assert os.environ.get("GH_TOKEN") == "fake-test-token"
if args[0] == "api":
    url = args[1]
    run_id = os.environ.get("MOCK_RUN_ID", "987654321")
    if "/actions/workflows/build-iso.yml/runs" in url:
        if os.environ.get("MOCK_FORBID_WORKFLOW") == "1":
            print("unexpected workflow run lookup", file=sys.stderr)
            raise SystemExit(91)
        assert "branch=main" in url and "status=success" in url, url
        print(run_id)
    elif "/actions/runs/" in url and "/artifacts" in url:
        assert f"/runs/{run_id}/artifacts" in url, url
        if "size_in_bytes" in " ".join(args):
            mode = os.environ.get("MOCK_SIZE_MODE", "ok")
            if mode == "fail":
                raise SystemExit(2)
            rows = [
                ("bootkit-linux-iso-amd64", "2000000001"),
                ("bootkit-linux-iso-arm64", str(3210000000)),
            ]
            if mode == "missing":
                rows = rows[:1]
            elif mode == "invalid":
                rows = [rows[0], (rows[1][0], "invalid")]
            elif mode == "duplicate":
                rows = [rows[0], rows[0]]
            for name, size in rows:
                print(f"{name}\t{size}")
        elif os.environ.get("MOCK_ARTIFACT_MISSING", "0") == "0":
            print("12345")
    else:
        raise SystemExit(92)
elif args[0] == "run" and args[1] == "download":
    run_id = os.environ.get("MOCK_RUN_ID", "987654321")
    assert args[2] == run_id, args
    assert "--repo" in args and "--name" in args and "--dir" in args
    name = args[args.index("--name") + 1]
    directory = pathlib.Path(args[args.index("--dir") + 1])
    assert name in ("bootkit-linux-iso-amd64", "bootkit-linux-iso-arm64"), name
    arch = name.rsplit("-", 1)[1]
    filename = f"bootkit-linux-{arch}.iso"
    if os.environ.get("MOCK_DUP_BOOTKIT_CASE") == "1" and arch == "arm64":
        filename = "bootkit-linux-AMD64.iso"
    data = ("new " + name + "\n").encode()
    digest = hashlib.sha256(data).hexdigest()
    if name == os.environ.get("BAD_ARTIFACT"):
        digest = "0" * 64
    mode = os.environ.get("MOCK_DOWNLOAD_MODE", "")
    if mode == "oversize":
        with open(directory / filename, "wb") as handle:
            handle.truncate(16 * 1024**3 + 1)
        (directory / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
    elif mode == "no-iso":
        (directory / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
    elif mode == "unsafe-name":
        filename = "evil.iso"
        (directory / filename).write_bytes(data)
        (directory / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
    elif mode == "iso-outside-manifest":
        sub = directory / "sub"
        sub.mkdir()
        (directory / filename).write_bytes(data)
        (sub / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
    elif mode == "sha-no-entry":
        (directory / filename).write_bytes(data)
        (directory / "SHA256SUMS").write_text(digest + "  other.iso\n")
    elif mode == "sha-bad-digest":
        (directory / filename).write_bytes(data)
        (directory / "SHA256SUMS").write_text("g" * 64 + "  " + filename + "\n")
    elif mode == "sha-bad-separator":
        (directory / filename).write_bytes(data)
        (directory / "SHA256SUMS").write_text(digest + "XX" + filename + "\n")
    else:
        (directory / filename).write_bytes(data)
        (directory / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
        if mode == "symlink":
            (directory / "linked.iso").symlink_to(filename)
    (directory / "build.log").write_text("fake build log\n")
    print(f"fake gh download {name}")
else:
    print("ERROR: test forbids GitHub mutations", file=sys.stderr)
    raise SystemExit(90)
'''
    mock_scripts = {
        "gh": fake_gh,
        "diskutil": '''#!/bin/bash
strip_slash() {
    p=$1
    while [ ${#p} -gt 1 ]; do
        case "$p" in */) p=${p%/} ;; *) break ;; esac
    done
    printf '%s' "$p"
}
arg=$(strip_slash "${2:-}")
root=$(strip_slash "${USB_ROOT:-}")
if [ "${1:-}" = "info" ] && [ "$arg" = "$root" ]; then
    printf '%s\\n' "${MOCK_USB_DISK_INFO-   Device Node: /dev/disk4s1
   Device Location: External
   Protocol: USB
   Removable Media: Fixed}"
else
    printf '%s\\n' "${MOCK_DISK_INFO-   Device Node: /dev/disk3s5
   Device Location: Internal
   Protocol: Apple Fabric
   Removable Media: Fixed}"
fi
exit "${MOCK_DISK_EXIT:-0}"
''',
        "df": '''#!/bin/bash
if [ -n "${MOCK_DF_MARKER:-}" ]; then
    printf '%s\\n' "${2:-}" >> "$MOCK_DF_MARKER"
fi
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n'
target=${2:-}
usb_root=${USB_ROOT:-}
while [ ${#usb_root} -gt 1 ]; do
    case "$usb_root" in */) usb_root=${usb_root%/} ;; *) break ;; esac
done
if [ "$target" = "$usb_root" ] && [ -n "${MOCK_USB_FREE_KIB:-}" ]; then
    printf 'mock 2097152000 0 %s 0%% mock\\n' "$MOCK_USB_FREE_KIB"
elif [ "$target" = "$TMPDIR" ] && [ -n "${MOCK_INTERNAL_FREE_KIB:-}" ]; then
    printf 'mock 2097152000 0 %s 0%% mock\\n' "$MOCK_INTERNAL_FREE_KIB"
elif [ "${MOCK_SPACE_LOW:-0}" = 1 ]; then
    printf 'mock 100 99 1 99%% mock\\n'
else
    printf 'mock 2097152000 0 2097152000 0%% mock\\n'
fi
''',
        "mount": f"#!{sys.executable}\n" + r'''
import os
if os.environ.get("MOCK_MOUNTED", "0") == "1":
    point = os.environ.get("USB_ROOT", "")
    while len(point) > 1 and point.endswith("/"):
        point = point[:-1]
    print(f"mock on {point} (mock)")
''',
        "stat": f"#!{sys.executable}\n" + r'''
import os, sys
args = sys.argv[1:]
assert args[:2] in (["-f", "%z"], ["-f", "%l"], ["-f", "%d"], ["-f", "%i"]), args
st = os.stat(args[2])
if args[1] == "%l":
    print(st.st_nlink)
elif args[1] == "%d":
    print(st.st_dev)
elif args[1] == "%i":
    print(st.st_ino)
else:
    print(st.st_size)
''',
        "shasum": f"#!{sys.executable}\n" + r'''
import hashlib, pathlib, sys
args = sys.argv[1:]
assert args[:2] == ["-a", "256"], args
path = pathlib.Path(args[2])
print(hashlib.sha256(path.read_bytes()).hexdigest() + "  " + str(path))
''',
    }
    for name, body in mock_scripts.items():
        path = binary / name
        path.write_text(body)
        path.chmod(0o700)
    (binary / "sync").write_text(f"#!{sys.executable}\n" + r'''
import os, pathlib, signal
for directory in ("installer", "live"):
    root = pathlib.Path(os.environ["USB_ROOT"]) / "ISO" / directory
    for partial in root.glob(".*.partial-*"):
        if os.environ.get("BREAK_COPY", "never") in partial.name:
            partial.write_bytes(b"corrupted after sync")
        swap = os.environ.get("SWAP_TARGET_COPY", "")
        if swap and swap in partial.name:
            target_name = partial.name[1:].split(".partial-", 1)[0]
            target = root / target_name
            if target.is_symlink() or target.exists():
                target.unlink()
            target.symlink_to(root.parent / "asset" / "asset.bin")
        if os.environ.get("INTERRUPT_COPY", "never") in partial.name:
            os.kill(os.getppid(), signal.SIGTERM)
        if os.environ.get("REPLACE_LOG_PATH") == "1":
            log_path = pathlib.Path(os.environ.get("USB_UPDATE_LOG", ""))
            replacement = pathlib.Path(str(log_path) + ".replacement")
            if log_path.exists() and replacement.exists():
                os.replace(replacement, log_path)
''')
    (binary / "sync").chmod(0o700)
    (binary / "cp").write_text('''#!/bin/bash
if [ "${FAIL_COPY:-0}" = 1 ]; then
    printf 'fake cp error\\n' >&2
    printf truncated > "$3"
    exit 2
fi
exec /bin/cp "$@"
''')
    (binary / "cp").chmod(0o700)
    (binary / "tee-always-fail").write_text("#!/bin/bash\nexit 1\n")
    (binary / "tee-always-fail").chmod(0o700)
    # Background copy dies after the first Verified line. With
    # MOCK_TEE_FAIL_SYNC_AFTER_VERIFIED=1 it also fails foreground
    # (synchronous, USB_UPDATE_LOG_SYNC=1) records that come after that
    # Verified line: a marker file next to the log (written by the
    # background copy when it sees Verified), the Verified line already
    # present in the log, or a second tagged REPLACE record (in program
    # order the first REPLACE precedes the first Verified and the second
    # follows it, so counting tagged REPLACE records gates the second
    # copy synchronously regardless of background tee scheduling).
    (binary / "tee-fail-after-verified").write_text(f"#!{sys.executable}\n" + r'''
import os, pathlib, sys
args = sys.argv[1:]
log = None
if "/dev/fd/12" in args:
    log = os.fdopen(os.dup(12), "a")
elif "-a" in args:
    log = pathlib.Path(args[args.index("-a") + 1]).open("a")
# Marker files are test sidecars next to the log named in the
# environment; the log itself is written through inherited fd 12.
log_path = os.environ.get("USB_UPDATE_LOG")
tagged = os.environ.get("USB_UPDATE_LOG_SYNC") == "1"
fail_after_verified = os.environ.get("MOCK_TEE_FAIL_SYNC_AFTER_VERIFIED") == "1"
for line in sys.stdin:
    if tagged and fail_after_verified and log_path is not None:
        if "REPLACE:" in line:
            count_path = pathlib.Path(log_path + ".replace-count")
            count = 0
            if count_path.exists():
                try:
                    count = int(count_path.read_text().strip() or "0")
                except ValueError:
                    count = 0
            count += 1
            count_path.write_text(str(count))
            if count > 1:
                sys.exit(1)
        seen = pathlib.Path(log_path + ".verified-seen").exists()
        if not seen:
            try:
                seen = "Verified USB SHA256" in open(log_path, errors="ignore").read()
            except OSError:
                seen = False
        if seen:
            sys.exit(1)
    if log is not None:
        log.write(line)
        log.flush()
    sys.stdout.write(line)
    sys.stdout.flush()
    if "Verified USB SHA256" in line:
        if log_path is not None:
            try:
                pathlib.Path(log_path + ".verified-seen").write_text("verified\n")
            except OSError:
                pass
        sys.exit(1)
''')
    (binary / "tee-fail-after-verified").chmod(0o700)
    # Foreground (synchronous) log records are tagged USB_UPDATE_LOG_SYNC=1
    # by log_sync. This fake mimics tee except that a tagged record whose
    # text contains $MOCK_TEE_FAIL_SYNC fails without writing anything, so
    # the parent's wait returns failure before the USB change. The
    # background stream copy (untagged) always passes lines through.
    (binary / "tee-fail-on-sync").write_text(f"#!{sys.executable}\n" + r'''
import os, pathlib, sys
args = sys.argv[1:]
log = None
if "/dev/fd/12" in args:
    log = os.fdopen(os.dup(12), "a")
elif "-a" in args:
    log = pathlib.Path(args[args.index("-a") + 1]).open("a")
fail_sync = os.environ.get("MOCK_TEE_FAIL_SYNC", "")
tagged = os.environ.get("USB_UPDATE_LOG_SYNC") == "1"
for line in sys.stdin:
    if tagged and fail_sync and fail_sync in line:
        sys.exit(1)
    if log is not None:
        log.write(line)
        log.flush()
    sys.stdout.write(line)
    sys.stdout.flush()
''')
    (binary / "tee-fail-on-sync").chmod(0o700)

    cleared_keys = (
        "USB_ROOT", "WINDOWS_SOURCE_DIR", "WINDOWS_REMOVE", "BOOTKIT_RUN_ID",
        "USB_UPDATE_LOG",
        "USB_UPDATE_MOUNT_CMD", "USB_UPDATE_DISKUTIL_CMD", "USB_UPDATE_DF_CMD",
        "USB_UPDATE_STAT_CMD", "USB_UPDATE_SHASUM_CMD", "USB_UPDATE_CP_CMD",
        "USB_UPDATE_MV_CMD", "USB_UPDATE_SYNC_CMD", "USB_UPDATE_GH_CMD",
        "USB_UPDATE_TEE_CMD", "USB_UPDATE_TR_CMD", "USB_UPDATE_FIND_CMD",
        "USB_UPDATE_MKTEMP_CMD", "USB_UPDATE_DIRNAME_CMD",
        "USB_UPDATE_MKDIR_CMD", "USB_UPDATE_RMDIR_CMD", "USB_UPDATE_DATE_CMD",
        "GH_ACCOUNT", "MOCK_DISK_INFO", "MOCK_USB_DISK_INFO",
        "MOCK_SIZE_MODE", "MOCK_SPACE_LOW", "MOCK_ARTIFACT_MISSING", "MOCK_RUN_ID",
        "MOCK_FORBID_WORKFLOW", "MOCK_EXPECT_ACCOUNT", "MOCK_MOUNTED",
        "MOCK_USB_FREE_KIB", "MOCK_INTERNAL_FREE_KIB", "MOCK_DF_MARKER",
        "BAD_ARTIFACT", "BREAK_COPY", "INTERRUPT_COPY", "FAIL_COPY",
        "MOCK_DISK_EXIT", "MOCK_DUP_BOOTKIT_CASE", "MOCK_DOWNLOAD_MODE",
        "SWAP_TARGET_COPY",
        "MOCK_TEE_FAIL_SYNC", "MOCK_TEE_FAIL_SYNC_AFTER_VERIFIED",
        "REPLACE_LOG_PATH",
        "USB_UPDATE_LOG_SYNC",
    )

    def base_env():
        env = dict(os.environ)
        # Drop every USB_UPDATE_* substitution port the parent environment
        # may carry (all *_CMD ports included), then set only the test
        # values below, so a stray parent value cannot run an unintended
        # command or interfere with a test.
        for key in list(env):
            if key.startswith("USB_UPDATE_"):
                env.pop(key, None)
        for key in cleared_keys:
            env.pop(key, None)
        # Fakes are passed through the test-only USB_UPDATE_*_CMD ports, not
        # through PATH, so PATH stays the plain system path here.
        env.update(
            USB_ROOT=str(usb),
            TMPDIR=str(temp),
            PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            USB_UPDATE_MOUNT_CMD=str(binary / "mount"),
            USB_UPDATE_DISKUTIL_CMD=str(binary / "diskutil"),
            USB_UPDATE_DF_CMD=str(binary / "df"),
            USB_UPDATE_STAT_CMD=str(binary / "stat"),
            USB_UPDATE_SHASUM_CMD=str(binary / "shasum"),
            USB_UPDATE_CP_CMD=str(binary / "cp"),
            USB_UPDATE_SYNC_CMD=str(binary / "sync"),
            USB_UPDATE_GH_CMD=str(binary / "gh"),
        )
        return env

    def reset_temp():
        for child in temp.iterdir():
            if child.is_dir() and not child.is_symlink():
                shutil.rmtree(child)
            else:
                child.unlink()

    def setup_usb():
        shutil.rmtree(usb)
        (usb / "ISO/installer").mkdir(parents=True)
        (usb / "ISO/live").mkdir(parents=True)
        for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT + EXISTING_NEW:
            path = usb / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("original " + relative)
        (usb / "ISO/live/.old.iso.partial-ABC123").write_text("previous interrupted copy")
        (usb / "ISO/installer/.partial-ABC123").write_text("stale installer")
        reset_temp()
        return snapshot(usb)

    def partials_clean():
        assert not list((usb / "ISO/live").glob(".*.partial-*"))
        assert not list((usb / "ISO/live").glob(".partial-*"))
        assert not list((usb / "ISO/installer").glob(".*.partial-*"))
        assert not list((usb / "ISO/installer").glob(".partial-*"))

    def assert_rejected(label, env, marker, args=("--check",)):
        before_reject = snapshot(usb)
        invoke(label, SCRIPT, env, 1, (marker,), args)
        assert snapshot(usb) == before_reject, label + " changed the fake USB"

    syntax = subprocess.run(["/bin/bash", "-n", str(SCRIPT)], check=False)
    assert syntax.returncode == 0
    print("PASS bash-3.2-syntax: exit=0")

    missing_env = base_env()
    missing_env.pop("USB_ROOT")
    missing_log = work / "missing-usb-root.log"
    missing_env["USB_UPDATE_LOG"] = str(missing_log)
    invoke("missing-usb-root-check", SCRIPT, missing_env, 1, ("USB_ROOT is required",))
    invoke("missing-usb-root-run", SCRIPT, missing_env, 1, ("USB_ROOT is required",), ("--run",))
    assert not missing_log.exists(), "missing USB_ROOT created a log"

    before = setup_usb()
    check = invoke("check-skip-windows", SCRIPT, base_env(), 0, (
        "CHECK OK", "SKIP: Windows ISO copy", "Run ID: 987654321",
        "Capacity artifacts: two verified", "two remote artifacts",
        "Mock/read-only USB_ROOT override",
    ))
    assert "six" not in check.stdout.lower() and "eight" not in check.stdout.lower()
    invoke("dry-run-skip-windows", SCRIPT, base_env(), 0, (
        "DRY RUN", "SKIP: Windows ISO copy", "COPY: two bootkit artifacts",
        "keep the two downloaded ISO names", "two remote artifacts",
        "TEMP: one internal TMPDIR/bootkit-usb.XXXXXX",
    ), ())
    assert snapshot(usb) == before, "read-only checks changed the fake USB"
    assert not list(temp.iterdir()), "read-only checks created temporary files"
    default_dry = invoke("dry-run-default-log-path", SCRIPT, base_env(), 0, ("DRY RUN",), ())
    default_log_lines = [line[len("Log: "):] for line in default_dry.stdout.splitlines()
                         if line.startswith("Log: ")]
    assert len(default_log_lines) == 1, default_dry.stdout
    default_log = Path(default_log_lines[0])
    home = os.environ.get("HOME")
    assert home, "HOME environment variable is not set; cannot check the default log path"
    expected_log_dir = Path(home) / "Library/Logs/bootkit-usb-update"
    assert default_log.parent == expected_log_dir, default_log
    assert default_log.name.startswith("usb-update-") and default_log.name.endswith(".log")
    assert not default_log.exists(), "dry-run created the default log"
    custom_log = work / "custom-dry.log"
    invoke("dry-run-log-override", SCRIPT,
           dict(base_env(), USB_UPDATE_LOG=str(custom_log)), 0,
           (f"Log: {custom_log}", "DRY RUN"), ())
    assert not custom_log.exists(), "dry-run created the override log"

    invoke("run-id-auto", SCRIPT, dict(base_env(), MOCK_RUN_ID="5566778899"), 0, (
        "Run ID: 5566778899", "CHECK OK",
    ))
    invoke("run-id-override-and-account", SCRIPT, dict(
        base_env(), BOOTKIT_RUN_ID="123456789", GH_ACCOUNT="test-user",
        MOCK_RUN_ID="123456789", MOCK_FORBID_WORKFLOW="1",
        MOCK_EXPECT_ACCOUNT="test-user",
    ), 0, ("Run ID: 123456789", "CHECK OK"))

    disk_cases = (
        ("location-internal", "   Device Location:           Internal", 0, "CHECK OK"),
        ("location-external", "   Device Location:           External\n   Protocol: USB", 1,
         "disk is external"),
        ("legacy-internal", "   Internal: Yes", 0, "CHECK OK"),
        ("location-missing", "   Protocol: Apple Fabric", 1,
         "Device Location and Internal fields are missing"),
        ("location-conflicting", "   Device Location: Internal\n   Internal: No", 1,
         "conflicting Device Location/Internal values"),
        ("location-unknown", "   Device Location: Unknown\n   Internal: Yes", 1,
         "unrecognized Device Location or Internal value"),
        ("legacy-external", "   Internal: No", 1, "disk is external"),
        ("legacy-unknown", "   Internal: Maybe", 1,
         "unrecognized Device Location or Internal value"),
        ("location-consistent", "   Device Location: Internal\n   Internal: Yes", 0, "CHECK OK"),
    )
    for label, info, code, marker in disk_cases:
        invoke("check-" + label, SCRIPT, dict(base_env(), MOCK_DISK_INFO=info),
               code, (marker,))
    invoke("check-diskutil-failed", SCRIPT, dict(base_env(), MOCK_DISK_EXIT="2"), 1,
           ("cannot read diskutil info for TMPDIR device",))

    required_usb = MAX_ARTIFACT + 10 * 1024**3
    above_env = dict(base_env(), MOCK_USB_FREE_KIB=str((required_usb + 1023) // 1024))
    below_env = dict(base_env(), MOCK_USB_FREE_KIB=str((required_usb - 1) // 1024))
    capacity = invoke("usb-capacity-above", SCRIPT, above_env, 0, ("CHECK OK",))
    assert (f"Capacity USB: 0 Windows bytes + {MAX_ARTIFACT} "
            f"M (one temporary copy) + {10 * 1024**3} reserve = {required_usb} bytes") in capacity.stdout
    invoke("usb-capacity-below", SCRIPT, below_env, 1,
           (f"required={required_usb} bytes)",))

    internal_required = 2 * MAX_ARTIFACT + 5 * 1024**3
    assert (f"Capacity internal: 2 * {MAX_ARTIFACT} M (ZIP + extracted ISO) + "
            f"{5 * 1024**3} reserve = {internal_required} bytes") in capacity.stdout
    invoke("internal-capacity-above", SCRIPT,
           dict(base_env(), MOCK_INTERNAL_FREE_KIB=str((internal_required + 1023) // 1024)),
           0, ("CHECK OK",))
    invoke("internal-capacity-below", SCRIPT,
           dict(base_env(), MOCK_INTERNAL_FREE_KIB=str((internal_required - 1) // 1024)),
           1, ("insufficient space",))

    fallback_internal = 37 * 1024**3
    fallback_usb = 26 * 1024**3
    for mode in ("fail", "missing", "invalid", "duplicate"):
        fallback = invoke("artifact-size-fallback-" + mode, SCRIPT,
                          dict(base_env(), MOCK_SIZE_MODE=mode), 0,
                          ("fallback M=17179869184 bytes (16GiB)", "CHECK OK"))
        assert f"required={fallback_internal} bytes" in fallback.stdout
        assert f"required={fallback_usb} bytes" in fallback.stdout
    invoke("fallback-internal-exact", SCRIPT,
           dict(base_env(), MOCK_SIZE_MODE="fail",
                MOCK_INTERNAL_FREE_KIB=str(fallback_internal // 1024)),
           0, ("CHECK OK",))
    invoke("fallback-internal-below", SCRIPT,
           dict(base_env(), MOCK_SIZE_MODE="fail",
                MOCK_INTERNAL_FREE_KIB=str(fallback_internal // 1024 - 1)),
           1, ("insufficient space",))
    invoke("missing-artifact", SCRIPT, dict(base_env(), MOCK_ARTIFACT_MISSING="1"), 1,
           ("artifact missing, expired or ambiguous",))
    invoke("low-space", SCRIPT, dict(base_env(), MOCK_SPACE_LOW="1"), 1,
           ("insufficient space",))

    windows_bytes = sum((source / name).stat().st_size for name in WINDOWS_NAMES)
    windows_env = dict(base_env(), WINDOWS_SOURCE_DIR=str(source),
                       WINDOWS_REMOVE=" ".join(WINDOWS_REMOVE))
    windows_check = invoke("check-with-windows", SCRIPT, windows_env, 0, (
        "CHECK OK", "COPY: Windows ISOs listed",
        "DELETE only after ALL Windows destination SHA256 checks pass",
        f"Capacity Windows: {WINDOWS_NAMES[0]}={(source / WINDOWS_NAMES[0]).stat().st_size} bytes",
        f"required={windows_bytes + MAX_ARTIFACT + 10 * 1024**3} bytes",
    ))
    assert f"Capacity USB: {windows_bytes} Windows bytes" in windows_check.stdout
    invoke("windows-source-sha256-mismatch", SCRIPT,
           dict(base_env(), WINDOWS_SOURCE_DIR=str(source_bad)), 1,
           ("SHA256 mismatch:", WINDOWS_NAMES[0]))
    invoke("windows-missing-manifest", SCRIPT,
           dict(base_env(), WINDOWS_SOURCE_DIR=str(source_missing)), 1,
           ("missing source SHA256SUMS or symlink",))
    invoke("windows-unsafe-manifest-name", SCRIPT,
           dict(base_env(), WINDOWS_SOURCE_DIR=str(source_unsafe)), 1,
           ("unsafe Windows ISO name: ../evil.iso",))
    (source_bad / WINDOWS_NAMES[0]).unlink()
    invoke("windows-missing-source", SCRIPT,
           dict(base_env(), WINDOWS_SOURCE_DIR=str(source_bad)), 1,
           ("missing source or symlink",))
    for label, value, marker in (
        ("slash", "sub/old.iso", "invalid WINDOWS_REMOVE name"),
        ("absolute", "/tmp/old.iso", "invalid WINDOWS_REMOVE name"),
        ("dotdot", "..", "invalid WINDOWS_REMOVE name: .."),
        ("leading-dash", "-old.iso", "must not start with -"),
        ("leading-dot", ".hidden.iso", "invalid WINDOWS_REMOVE name: .hidden.iso"),
        ("partial-name", "Old.partial-test.iso",
         "invalid WINDOWS_REMOVE name: Old.partial-test.iso"),
        ("dot-partial-name", ".partial-test.iso",
         "invalid WINDOWS_REMOVE name: .partial-test.iso"),
        ("not-iso", "old.txt", "must end with .iso"),
        ("tilde", "Old~1.iso", "must not contain ~"),
    ):
        invoke("windows-remove-" + label, SCRIPT,
               dict(base_env(), WINDOWS_REMOVE=value), 1, (marker,))
    assert_rejected("windows-remove-carriage-return", dict(
        base_env(), WINDOWS_REMOVE="Win_Old_1.iso\rWin_Old_2.iso",
    ), "invalid WINDOWS_REMOVE value")
    assert_rejected("windows-remove-without-source", dict(
        base_env(), WINDOWS_REMOVE=WINDOWS_REMOVE[0],
    ), "WINDOWS_REMOVE requires WINDOWS_SOURCE_DIR")
    assert_rejected("windows-remove-without-source-run", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "remove-nosource.log"),
        WINDOWS_REMOVE=WINDOWS_REMOVE[0],
    ), "WINDOWS_REMOVE requires WINDOWS_SOURCE_DIR", ("--run",))
    invoke("windows-remove-whitespace-only", SCRIPT,
           dict(base_env(), WINDOWS_REMOVE="   "), 0,
           ("SKIP: Windows ISO copy", "CHECK OK"))
    invoke("windows-remove-whitespace-with-source", SCRIPT,
           dict(base_env(), WINDOWS_SOURCE_DIR=str(source),
                WINDOWS_REMOVE="  "), 0, ("CHECK OK",))
    assert_rejected("windows-source-nonascii-name", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_nonascii),
    ), "non-ASCII")
    assert_rejected("windows-remove-nonascii-name", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source),
        WINDOWS_REMOVE="Ä_old.iso",
    ), "non-ASCII")
    assert_rejected("windows-remove-unicode-overlap-nonascii", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_nonascii),
        WINDOWS_REMOVE="ä_test.iso",
    ), "non-ASCII")
    assert_rejected("windows-source-leading-dash", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_dash),
    ), "must not start with -")
    assert_rejected("windows-source-dotdot-prefix", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_dotdot),
    ), "unsafe Windows ISO name: ..evil.iso")
    assert_rejected("windows-source-leading-dot", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_dot),
    ), "unsafe Windows ISO name: .hidden.iso")
    assert_rejected("windows-source-partial-name", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_partialname),
    ), "unsafe Windows ISO name: Windows.partial-test.iso")
    assert_rejected("windows-source-dot-partial-name", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_dotpartial),
    ), "unsafe Windows ISO name: .partial-test.iso")
    assert_rejected("windows-source-duplicate-case-insensitive", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_dupcase),
    ), "duplicate Windows ISO name")
    assert_rejected("windows-source-crlf-line", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_crlf),
    ), "invalid SHA256SUMS line (CR)")
    assert_rejected("windows-source-uppercase-extension", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_upper),
    ), "must end with .iso")
    invoke("windows-source-noniso-skip", SCRIPT, dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_skip),
    ), 0, ("SKIP: Windows_Notes.txt", "CHECK OK"))
    assert snapshot(usb) == before, "read-only checks changed the fake USB after extended checks"

    def run_rejected(label, changes, marker):
        setup_usb()
        assert_rejected(label, dict(
            base_env(), MOCK_MOUNTED="1",
            USB_UPDATE_LOG=str(work / (label + ".log")), **changes,
        ), marker, ("--run",))

    # --run versions of the CRLF / uppercase-extension / non-ISO-skip
    # checks: the first two stop in preflight with stale partials and
    # old ISOs untouched; the .txt line is skipped by a real run whose
    # progress denominator counts only the copied ISO.
    run_rejected("windows-source-crlf-line-run",
                 {"WINDOWS_SOURCE_DIR": str(source_crlf)},
                 "invalid SHA256SUMS line (CR)")
    run_rejected("windows-source-uppercase-extension-run",
                 {"WINDOWS_SOURCE_DIR": str(source_upper)},
                 "must end with .iso")
    before = setup_usb()
    invoke("run-windows-source-noniso-skip", SCRIPT, dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source_skip),
        USB_UPDATE_LOG=str(work / "skip-run.log"),
    ), 0, ("SKIP: Windows_Notes.txt", "1/3 " + WINDOWS_NAMES[0],
           "2/3 bootkit-linux-amd64.iso", "3/3 bootkit-linux-arm64.iso",
           "DONE: 3 destination ISOs verified"), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS:
        assert after[relative] == before[relative], relative
    for relative in OBSOLETE_BOOTKIT:
        assert relative not in after, relative
    assert (usb / "ISO/installer" / WINDOWS_NAMES[0]).read_bytes() == (
        source_skip / WINDOWS_NAMES[0]).read_bytes()
    assert not (usb / "ISO/installer" / "Windows_Notes.txt").exists()
    partials_clean()

    # A name that only ends in .iso after trailing blanks/dots are
    # removed, and an empty name, are refused instead of skipped, so a
    # WINDOWS_REMOVE naming the old ISO cannot delete it alone.
    for label, src in (("trailing-space", source_trailing_space),
                       ("trailing-dot", source_trailing_dot),
                       ("trailing-tab", source_trailing_tab)):
        run_rejected("windows-source-" + label + "-run", {
            "WINDOWS_SOURCE_DIR": str(src),
            "WINDOWS_REMOVE": " ".join(WINDOWS_REMOVE),
        }, "trailing characters after .iso")
    run_rejected("windows-source-empty-name-run",
                 {"WINDOWS_SOURCE_DIR": str(source_empty_name)},
                 "empty filename")
    run_rejected("windows-skip-with-remove-run", {
        "WINDOWS_SOURCE_DIR": str(source_skip),
        "WINDOWS_REMOVE": WINDOWS_REMOVE[0],
    }, "has SKIP entries")
    run_rejected("windows-source-tilde-name-run",
                 {"WINDOWS_SOURCE_DIR": str(source_tilde)},
                 "must not contain ~")
    invoke("windows-source-skip-control-sanitized", SCRIPT, dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_skip_control),
    ), 0, ("SKIP: Windows?Notes.txt", "CHECK OK"))

    # Windows manifest digest / separator / no-ISO refusals.
    setup_usb()
    assert_rejected("windows-source-bad-digest", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_bad_digest),
    ), "invalid SHA256SUMS digest")
    assert_rejected("windows-source-bad-separator", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_bad_separator),
    ), "invalid SHA256SUMS separator")
    assert_rejected("windows-source-no-iso-entries", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source_noiso),
    ), "no .iso entries in SHA256SUMS")
    # --run versions: refusal must precede stale-partial deletion, so the
    # snapshot (stale partials and old ISOs included) is unchanged.
    run_rejected("windows-source-bad-digest-run",
                 {"WINDOWS_SOURCE_DIR": str(source_bad_digest)},
                 "invalid SHA256SUMS digest")
    run_rejected("windows-source-bad-separator-run",
                 {"WINDOWS_SOURCE_DIR": str(source_bad_separator)},
                 "invalid SHA256SUMS separator")
    run_rejected("windows-source-no-iso-entries-run",
                 {"WINDOWS_SOURCE_DIR": str(source_noiso)},
                 "no .iso entries in SHA256SUMS")

    # A symlinked USB_ROOT is refused before anything is touched.
    setup_usb()
    usb_real = work / "usb-real-link-target"
    usb.rename(usb_real)
    usb.symlink_to(usb_real, target_is_directory=True)
    try:
        assert_rejected("run-symlink-usb-root-refused", dict(
            base_env(), MOCK_MOUNTED="1",
            USB_UPDATE_LOG=str(work / "symlink-usb-root.log"),
        ), "symlink USB_ROOT refused", ("--run",))
    finally:
        usb.unlink()
        usb_real.rename(usb)

    # A missing USB_ROOT directory is refused as not mounted.
    setup_usb()
    assert_rejected("check-usb-root-missing-refused", dict(
        base_env(), USB_ROOT=str(work / "usb-missing"),
    ), "USB is not mounted")
    assert_rejected("run-usb-root-missing-refused", dict(
        base_env(), MOCK_MOUNTED="1", USB_ROOT=str(work / "usb-missing"),
        USB_UPDATE_LOG=str(work / "usb-missing.log"),
    ), "cannot resolve USB_ROOT", ("--run",))

    # Invalid run IDs: an auto-fetched null and a traversal-shaped value.
    setup_usb()
    assert_rejected("run-id-auto-null-refused", dict(
        base_env(), MOCK_RUN_ID="null",
    ), "invalid GitHub Actions run ID: null")
    assert_rejected("run-id-traversal-refused", dict(
        base_env(), BOOTKIT_RUN_ID="1/../2", MOCK_FORBID_WORKFLOW="1",
    ), "invalid GitHub Actions run ID: 1/../2")
    run_rejected("run-id-auto-null-refused-run",
                 {"MOCK_RUN_ID": "null"},
                 "invalid GitHub Actions run ID: null")
    run_rejected("run-id-traversal-refused-run",
                 {"BOOTKIT_RUN_ID": "1/../2", "MOCK_FORBID_WORKFLOW": "1"},
                 "invalid GitHub Actions run ID: 1/../2")

    # Argument errors.
    setup_usb()
    assert_rejected("usage-invalid-argument-refused", base_env(),
                    "usage:", ("--bogus",))
    assert_rejected("too-many-arguments-refused", base_env(),
                    "too many arguments", ("--check", "extra"))

    # Downloaded-artifact structure refusals, switched in the fake gh.
    artifact_modes = (
        ("symlink", "symlink in artifact"),
        ("no-iso", "expected one ISO and one SHA256SUMS"),
        ("unsafe-name", "unsafe ISO name: evil.iso"),
        ("iso-outside-manifest", "ISO must be beneath SHA256SUMS directory"),
        ("sha-no-entry", "exactly one SHA256SUMS entry"),
        ("sha-bad-digest", "invalid SHA256SUMS digest"),
        ("sha-bad-separator", "invalid SHA256SUMS separator"),
        ("oversize", "artifact exceeds 16 GiB cap"),
    )
    for mode, marker in artifact_modes:
        before = setup_usb()
        invoke("run-artifact-" + mode + "-refused", SCRIPT, dict(
            base_env(), MOCK_MOUNTED="1", MOCK_DOWNLOAD_MODE=mode,
            USB_UPDATE_LOG=str(work / ("artifact-" + mode + ".log")),
        ), 1, (marker,), ("--run",))
        after = snapshot(usb)
        for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT + EXISTING_NEW:
            assert after[relative] == before[relative], (mode, relative)
        partials_clean()

    setup_usb()
    assert_rejected("windows-source-iso-symlink",
                    dict(base_env(), WINDOWS_SOURCE_DIR=str(source_symlink)),
                    "missing source or symlink")

    setup_usb()
    remove_target = usb / "ISO/installer" / WINDOWS_REMOVE[0]
    remove_target.unlink()
    remove_target.symlink_to("Win_Old_Keep.iso")
    assert_rejected("windows-remove-target-symlink", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "remove-symlink.log"),
        WINDOWS_SOURCE_DIR=str(source), WINDOWS_REMOVE=WINDOWS_REMOVE[0],
    ), "symlink target refused", ("--run",))

    setup_usb()
    installer_dest = usb / "ISO/installer" / WINDOWS_NAMES[0]
    installer_dest.symlink_to("Win_Old_Keep.iso")
    assert_rejected("windows-copy-destination-symlink",
                    dict(base_env(), WINDOWS_SOURCE_DIR=str(source)),
                    "symlink target refused")

    setup_usb()
    live_dest = usb / "ISO/live/bootkit-linux-amd64.iso"
    live_dest.unlink()
    live_dest.symlink_to("sample-desktop-amd64.iso")
    assert_rejected("live-copy-destination-symlink", base_env(),
                    "symlink target refused")

    setup_usb()
    (usb / "ISO/installer").rename(usb / "ISO/installer-real")
    (usb / "ISO/installer").symlink_to("installer-real")
    assert_rejected("installer-directory-symlink", base_env(),
                    "missing directory or symlink")

    setup_usb()
    (usb / "ISO/live").rename(usb / "ISO/live-real")
    (usb / "ISO/live").symlink_to("live-real")
    assert_rejected("live-directory-symlink", base_env(),
                    "missing directory or symlink")

    setup_usb()
    assert_rejected("windows-remove-overlap-case-insensitive", dict(
        base_env(), WINDOWS_SOURCE_DIR=str(source),
        WINDOWS_REMOVE=WINDOWS_NAMES[0].lower(),
    ), "WINDOWS_REMOVE overlaps copied ISO")
    assert_rejected("windows-remove-overlap-run", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "overlap-run.log"),
        WINDOWS_SOURCE_DIR=str(source), WINDOWS_REMOVE=WINDOWS_NAMES[0],
    ), "WINDOWS_REMOVE overlaps copied ISO", ("--run",))

    setup_usb()
    assert_rejected("windows-remove-newline", dict(
        base_env(), WINDOWS_REMOVE="Win_Old_1.iso\nWin_Old_2.iso",
    ), "invalid WINDOWS_REMOVE value")
    assert_rejected("windows-remove-tab", dict(
        base_env(), WINDOWS_REMOVE="Win_Old_1.iso\tWin_Old_2.iso",
    ), "invalid WINDOWS_REMOVE value")

    setup_usb()
    log_target = work / "log-target.log"
    log_target.write_text("original log\n")
    log_link = work / "log-link.log"
    log_link.symlink_to(log_target)
    assert_rejected("log-symlink-refused", dict(
        base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(log_link),
    ), "symlink log refused", ("--run",))
    assert log_target.read_text() == "original log\n", "symlink log target was written"

    setup_usb()
    log_is_dir = work / "log-is-directory"
    log_is_dir.mkdir()
    assert_rejected("log-directory-refused", dict(
        base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(log_is_dir),
    ), "log is a directory", ("--run",))

    # Mode bits do not stop root (or any user with CAP_DAC_OVERRIDE), so
    # these two cases run only where the mode bits actually deny writing.
    readonly_log = work / "readonly.log"
    readonly_log.write_text("previous log\n")
    readonly_log.chmod(0o444)
    if os.access(readonly_log, os.W_OK):
        print("SKIP log-unwritable-refused: mode 0444 does not deny writing here")
    else:
        setup_usb()
        assert_rejected("log-unwritable-refused", dict(
            base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(readonly_log),
        ), "cannot open log for writing", ("--run",))
        assert readonly_log.read_text() == "previous log\n", "unwritable log was changed"
    readonly_log.chmod(0o644)

    readonly_log_dir = work / "log-readonly-dir"
    readonly_log_dir.mkdir()
    readonly_log_dir.chmod(0o555)
    if os.access(readonly_log_dir, os.W_OK):
        print("SKIP log-unwritable-directory-refused: mode 0555 does not deny writing here")
    else:
        setup_usb()
        assert_rejected("log-unwritable-directory-refused", dict(
            base_env(), MOCK_MOUNTED="1",
            USB_UPDATE_LOG=str(readonly_log_dir / "inside.log"),
        ), "cannot open log for writing", ("--run",))
    readonly_log_dir.chmod(0o755)

    setup_usb()
    assert_rejected("tee-fails-at-start-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "tee-always-fail.log"),
        USB_UPDATE_TEE_CMD=str(binary / "tee-always-fail"),
    ), "cannot open log for writing", ("--run",))

    # A log destination inside the USB (here an ISO to be replaced) is
    # refused before the log is opened, so no append can corrupt it and
    # the whole fake USB keeps its hashes.
    setup_usb()
    assert_rejected("log-on-usb-iso-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(usb / "ISO/live/bootkit-linux-amd64.iso"),
    ), "log must not be on the USB", ("--run",))

    # A not-yet-existing folder inside the USB is refused through its
    # nearest existing ancestor, before mkdir can create anything there.
    setup_usb()
    assert_rejected("log-on-usb-new-subdir-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(usb / "ISO/live/newdir/new.log"),
    ), "log must not be on the USB", ("--run",))
    assert not (usb / "ISO/live/newdir").exists(), "log check created a USB folder"

    # Same refusal when only the case of the USB path spelling differs
    # and the destination is a Windows ISO name that does not exist on
    # the USB yet: pwd -P keeps the typed case, so neither the mv that
    # would land the verified ISO there nor the log appends after it
    # may happen, and the whole fake USB keeps its hashes.
    setup_usb()
    usb_case_variant = usb.with_name(usb.name.upper())
    assert_rejected("log-on-usb-case-variant-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(usb_case_variant / "ISO/installer" / WINDOWS_NAMES[0]),
    ), "log must not be on the USB", ("--run",))
    assert not (usb / "ISO/installer" / WINDOWS_NAMES[0]).exists(), \
        "case-variant log check created the Windows ISO path on the USB"

    # Same refusal when the log path reaches a folder on the USB through
    # a symlinked directory outside it: the physical parent resolves
    # inside the USB.
    setup_usb()
    log_link_dir = work / "log-link-dir"
    log_link_dir.symlink_to(usb / "ISO/live")
    assert_rejected("log-on-usb-via-symlink-dir-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(log_link_dir / "bootkit-linux-amd64.iso"),
    ), "log must not be on the USB", ("--run",))

    # A hard link outside the USB to an ISO on it has a link count of 2
    # and is refused before anything is appended; the shared inode (and
    # therefore the USB hash) is unchanged. The fake USB and the link
    # live under the same test workspace, so the link can be created.
    setup_usb()
    iso_on_usb = usb / "ISO/live/bootkit-linux-amd64.iso"
    hardlinked_log = work / "hardlinked-log.log"
    os.link(iso_on_usb, hardlinked_log)
    hardlinked_before = hardlinked_log.read_bytes()
    assert_rejected("log-hardlink-to-usb-iso-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(hardlinked_log),
    ), "hard-linked log refused", ("--run",))
    assert hardlinked_log.read_bytes() == hardlinked_before, "hardlinked ISO was written"

    # A log path that goes through a not-yet-created folder and '..'
    # back to an ISO on the USB is refused before mkdir can create the
    # folder or the log can append to the ISO: the whole-USB snapshot
    # hashes stay unchanged and not-created is never made.
    setup_usb()
    assert_rejected("log-dotdot-via-not-created-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=f"{work}/not-created/../usb/ISO/live/bootkit-linux-amd64.iso",
    ), "log path must not contain '.' or '..' components", ("--run",))
    assert not (work / "not-created").exists(), "log check created the not-created folder"

    # A '.' component is refused even when every folder already exists.
    setup_usb()
    assert_rejected("log-dot-component-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=f"{usb}/./ISO/live/bootkit-linux-amd64.iso",
    ), "log path must not contain '.' or '..' components", ("--run",))

    # A relative log path is refused in --run before anything is created.
    setup_usb()
    assert_rejected("log-relative-refused", dict(
        base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG="relative-out.log",
    ), "log path must be absolute", ("--run",))
    assert not (Path.cwd() / "relative-out.log").exists(), "relative log was created"

    # A log destination inside WINDOWS_SOURCE_DIR is refused before the
    # log is opened, so neither the source SHA256SUMS nor a source ISO
    # is appended to and corrupted before preflight can read it.
    setup_usb()
    source_manifest = source / "SHA256SUMS"
    manifest_before = source_manifest.read_bytes()
    assert_rejected("log-in-windows-source-manifest-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(source_manifest),
    ), "log must not be in WINDOWS_SOURCE_DIR", ("--run",))
    assert source_manifest.read_bytes() == manifest_before

    setup_usb()
    source_iso = source / WINDOWS_NAMES[0]
    source_iso_before = source_iso.read_bytes()
    assert_rejected("log-in-windows-source-iso-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(source_iso),
    ), "log must not be in WINDOWS_SOURCE_DIR", ("--run",))
    assert source_iso.read_bytes() == source_iso_before

    setup_usb()
    assert_rejected("log-in-windows-source-new-subdir-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(source / "newdir" / "run.log"),
    ), "log must not be in WINDOWS_SOURCE_DIR", ("--run",))
    assert not (source / "newdir").exists(), "log check created a source folder"

    setup_usb()
    source_link_dir = work / "source-link-dir"
    source_link_dir.symlink_to(source)
    assert_rejected("log-in-windows-source-via-symlink-dir-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(source_link_dir / "SHA256SUMS"),
    ), "log must not be in WINDOWS_SOURCE_DIR", ("--run",))
    assert source_manifest.read_bytes() == manifest_before

    # A case-only spelling of the source directory is refused too: its
    # device and inode match the source even though pwd -P keeps the
    # typed case, so the manifest is never appended to.
    setup_usb()
    source_case_variant = source.with_name(source.name.upper())
    assert_rejected("log-in-windows-source-case-variant-refused", dict(
        base_env(), MOCK_MOUNTED="1", WINDOWS_SOURCE_DIR=str(source),
        USB_UPDATE_LOG=str(source_case_variant / "SHA256SUMS"),
    ), "log must not be in WINDOWS_SOURCE_DIR", ("--run",))
    assert source_manifest.read_bytes() == manifest_before

    # An existing file is only accepted as a log when its name ends with
    # .log; a not-yet-existing destination may use any name.
    setup_usb()
    existing_notes = work / "existing-notes.txt"
    existing_notes.write_text("keep me\n")
    assert_rejected("log-existing-non-dot-log-refused", dict(
        base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(existing_notes),
    ), "existing log file must end with .log", ("--run",))
    assert existing_notes.read_text() == "keep me\n"

    setup_usb()
    invoke("run-log-new-non-dot-log-name-accepted", SCRIPT, dict(
        base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(work / "run-output"),
    ), 0, ("DONE:",), ("--run",))
    assert (work / "run-output").exists()
    partials_clean()

    setup_usb()
    assert_rejected("tmpdir-relative-refused", dict(
        base_env(), TMPDIR=".",
    ), "TMPDIR must be absolute")
    assert_rejected("tmpdir-on-usb-refused", dict(
        base_env(), TMPDIR=str(usb),
    ), "TMPDIR must not be on the USB")
    assert_rejected("tmpdir-on-usb-trailing-slash-refused", dict(
        base_env(), TMPDIR=str(usb), USB_ROOT=str(usb) + "/",
    ), "TMPDIR must not be on the USB")
    if workspace_case_sensitive:
        print("SKIP tmpdir-on-usb-case-variant-refused: test workspace "
              "is case-sensitive, so a case-variant TMPDIR is a "
              "different directory there")
    else:
        assert_rejected("tmpdir-on-usb-case-variant-refused", dict(
            base_env(), TMPDIR=str(usb.with_name(usb.name.upper())),
        ), "TMPDIR must not be on the USB")

    setup_usb()
    installer_partial = usb / "ISO/installer/.partial-ABC123"
    installer_partial.unlink()
    installer_partial.symlink_to("../asset/asset.bin")
    assert_rejected("stale-partial-symlink-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "partial-link.log"),
    ), "symlink target refused", ("--run",))

    setup_usb()
    installer_partial = usb / "ISO/installer/.partial-ABC123"
    installer_partial.unlink()
    installer_partial.mkdir()
    assert_rejected("stale-partial-directory-refused", dict(
        base_env(), MOCK_MOUNTED="1",
        USB_UPDATE_LOG=str(work / "partial-dir.log"),
    ), "non-file target refused", ("--run",))

    # Run without WINDOWS_SOURCE_DIR: skip Windows, replace two bootkit ISOs.
    before = setup_usb()
    run_log = work / "run.log"
    run_env = dict(base_env(), MOCK_MOUNTED="1", USB_UPDATE_LOG=str(run_log))
    run = invoke("run-skip-windows-success", SCRIPT, run_env, 0, (
        "DONE: 2 destination ISOs verified", "SKIP: Windows ISO copy",
        "1/2 bootkit-linux-amd64.iso", "2/2 bootkit-linux-arm64.iso",
        "DELETE stale partial:", "Run ID: 987654321",
        "Capacity USB: 0 Windows bytes",
    ), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED:
        assert after[relative] == before[relative], relative
    for relative in OBSOLETE_BOOTKIT:
        assert relative not in after, relative
    for relative in OLD_WINDOWS:
        assert after[relative] == before[relative], relative
    for arch in ("amd64", "arm64"):
        filename = f"bootkit-linux-{arch}.iso"
        assert (usb / "ISO/live" / filename).read_bytes() == (
            f"new bootkit-linux-iso-{arch}\n").encode()
    assert not list(temp.iterdir()), "success leaked internal temporary storage"
    partials_clean()
    assert run_log.exists(), "run did not create its USB_UPDATE_LOG"
    log_text = run_log.read_text()
    assert "Started:" in log_text and "DONE:" in log_text
    assert "fake gh download bootkit-linux-iso-amd64" in log_text
    assert "fake gh download bootkit-linux-iso-amd64" in run.stdout
    assert "six" not in run.stdout.lower() and "eight" not in run.stdout.lower()
    after_skip = snapshot(usb)

    # Native macOS utilities (except fake mount/diskutil/gh/df, passed via
    # the test-only *_CMD ports) produce the same result.
    if sys.platform == "darwin":
        df_marker = work / "native-df.called"
        native_env = dict(
            run_env,
            PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            USB_UPDATE_LOG=str(work / "native.log"),
            MOCK_USB_FREE_KIB=str((MAX_ARTIFACT + 10 * 1024**3 + 1023) // 1024),
            MOCK_INTERNAL_FREE_KIB=str((2 * MAX_ARTIFACT + 5 * 1024**3 + 1023) // 1024),
            MOCK_DF_MARKER=str(df_marker),
        )
        for key in ("USB_UPDATE_STAT_CMD", "USB_UPDATE_SHASUM_CMD",
                    "USB_UPDATE_CP_CMD", "USB_UPDATE_SYNC_CMD"):
            native_env.pop(key, None)
        setup_usb()
        invoke("run-native-bsd-utilities", SCRIPT, native_env, 0, ("DONE:",), ("--run",))
        assert snapshot(usb) == after_skip, "native utility run differs from normal run"
        assert not list(temp.iterdir()), "native utility success leaked temporary storage"
        assert "DONE:" in (work / "native.log").read_text()
        assert df_marker.exists(), "native run did not use the fake df"
        df_targets = df_marker.read_text().splitlines()
        assert str(usb) in df_targets and str(temp) in df_targets, df_targets

    # Run with Windows ISOs and named removals: delete only after all Windows checks pass.
    before = setup_usb()
    win_run_env = dict(base_env(), MOCK_MOUNTED="1",
                       WINDOWS_SOURCE_DIR=str(source),
                       WINDOWS_REMOVE=" ".join(WINDOWS_REMOVE),
                       USB_UPDATE_LOG=str(work / "windows-run.log"))
    invoke("run-with-windows-success", SCRIPT, win_run_env, 0, (
        "DONE: 4 destination ISOs verified",
        "1/4 " + WINDOWS_NAMES[0], "2/4 " + WINDOWS_NAMES[1],
        "3/4 bootkit-linux-amd64.iso", "4/4 bootkit-linux-arm64.iso",
    ), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED:
        assert after[relative] == before[relative], relative
    for relative in OBSOLETE_BOOTKIT + OLD_WINDOWS:
        assert relative not in after, relative
    for filename in WINDOWS_NAMES:
        assert (usb / "ISO/installer" / filename).read_bytes() == (source / filename).read_bytes()
    for arch in ("amd64", "arm64"):
        filename = f"bootkit-linux-{arch}.iso"
        assert (usb / "ISO/live" / filename).read_bytes() == (
            f"new bootkit-linux-iso-{arch}\n").encode()
    assert "DONE:" in (work / "windows-run.log").read_text()
    assert not list(temp.iterdir()), "Windows run leaked internal temporary storage"
    partials_clean()

    before = setup_usb()
    invoke("windows-copy-mismatch-preserves-old", SCRIPT,
           dict(win_run_env, BREAK_COPY=WINDOWS_NAMES[1]), 1,
           ("USB SHA256 mismatch", "FAILED:"), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT:
        assert after[relative] == before[relative], relative
    assert (usb / "ISO/installer" / WINDOWS_NAMES[0]).read_bytes() == (
        source / WINDOWS_NAMES[0]).read_bytes()
    assert not (usb / "ISO/installer" / WINDOWS_NAMES[1]).exists()
    partials_clean()

    failure_cases = (
        ("download-mismatch-first", {"BAD_ARTIFACT": ARTIFACTS[0]},
         "download SHA256 mismatch", "ISO/live/bootkit-linux-amd64.iso"),
        ("download-mismatch-second", {"BAD_ARTIFACT": ARTIFACTS[1]},
         "download SHA256 mismatch", "ISO/live/bootkit-linux-arm64.iso"),
        ("usb-copy-mismatch-second", {"BREAK_COPY": "bootkit-linux-arm64.iso"},
         "USB SHA256 mismatch", "ISO/live/bootkit-linux-arm64.iso"),
        ("copy-command-failed", {"FAIL_COPY": "1"},
         "FAILED: exit=2", "ISO/live/bootkit-linux-amd64.iso"),
        ("copy-interrupted", {"INTERRUPT_COPY": "bootkit-linux-amd64.iso"},
         "FAILED: exit=1", "ISO/live/bootkit-linux-amd64.iso"),
    )
    for label, changes, message, target in failure_cases:
        before = setup_usb()
        failure_log = work / (label + ".log")
        result = invoke(label, SCRIPT, dict(
            run_env, USB_UPDATE_LOG=str(failure_log), **changes,
        ), 1, (message,), ("--run",))
        after = snapshot(usb)
        for relative in PROTECTED + OBSOLETE_BOOTKIT:
            assert after[relative] == before[relative], (label, relative)
        assert after.get(target) == before.get(target), (label, target)
        partials_clean()
        assert "Temporary download retained after failure" in result.stdout
        assert "Recreate: gh run download 987654321" in result.stdout
        assert "(NoahBSakane token required)" in result.stdout
        failure_log_text = failure_log.read_text()
        assert "Started:" in failure_log_text and message in failure_log_text, label
        assert "FAILED:" in failure_log_text, label
        if label == "copy-command-failed":
            assert "fake cp error" in result.stdout
            assert "fake cp error" in failure_log_text

    before = setup_usb()
    invoke("run-unmounted-refused", SCRIPT,
           dict(base_env(), USB_UPDATE_LOG=str(work / "unmounted.log")), 1,
           ("USB_ROOT is not a mount point",), ("--run",))
    assert snapshot(usb) == before, "unmounted run changed fake USB"

    external_cases = (
        ("external", "   Device Location: External", 0, "DONE:"),
        ("internal", "   Device Location: Internal", 1, "disk is internal"),
        ("legacy-no", "   Internal: No", 0, "DONE:"),
        ("missing", "   Protocol: USB", 1, "fields are missing"),
        ("conflicting", "   Device Location: External\n   Internal: Yes", 1, "conflicting"),
        ("unknown", "   Device Location: Unknown", 1, "unrecognized"),
    )
    for label, info, code, marker in external_cases:
        before = setup_usb()
        invoke("run-location-" + label, SCRIPT,
               dict(run_env, MOCK_USB_DISK_INFO=info,
                    USB_UPDATE_LOG=str(work / ("loc-" + label + ".log"))),
               code, (marker,), ("--run",))
        if code:
            assert snapshot(usb) == before, "rejected disk changed fake USB"

    # USB_ROOT with a trailing slash matches the canonical mount output.
    before = setup_usb()
    invoke("run-usb-root-trailing-slash", SCRIPT,
           dict(run_env, USB_ROOT=str(usb) + "/",
                USB_UPDATE_LOG=str(work / "slash.log")), 0,
           ("DONE: 2 destination ISOs verified", f"USB_ROOT={usb}"), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED:
        assert after[relative] == before[relative], relative
    for relative in OBSOLETE_BOOTKIT:
        assert relative not in after, relative
    partials_clean()

    # A backslash in the mount point survives the mount check (ENVIRON).
    usb_back = work / "usb\\back"
    (usb_back / "ISO/installer").mkdir(parents=True)
    (usb_back / "ISO/live").mkdir(parents=True)
    for relative in PROTECTED + OBSOLETE_BOOTKIT + EXISTING_NEW:
        path = usb_back / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("original " + relative)
    before_back = snapshot(usb_back)
    invoke("run-backslash-mount-point", SCRIPT,
           dict(run_env, USB_ROOT=str(usb_back),
                USB_UPDATE_LOG=str(work / "backslash.log")), 0,
           ("DONE: 2 destination ISOs verified",), ("--run",))
    after_back = snapshot(usb_back)
    for relative in PROTECTED:
        assert after_back[relative] == before_back[relative], relative
    for relative in OBSOLETE_BOOTKIT:
        assert relative not in after_back, relative
    assert not list(temp.iterdir()), "backslash run leaked temporary storage"

    # External USB_UPDATE_LOG_ACTIVE / USB_UPDATE_LOG_TOKEN values are
    # ignored: --run always logs through the descriptor opened at start.
    setup_usb()
    forged_log = work / "forged-external-vars.log"
    invoke("run-external-log-vars-ignored", SCRIPT,
           dict(run_env, USB_UPDATE_LOG=str(forged_log),
                USB_UPDATE_LOG_ACTIVE="1",
                USB_UPDATE_LOG_TOKEN=f"{os.getpid()}-forged"),
           0, ("DONE:",), ("--run",))
    assert forged_log.exists(), "external log variables bypassed the log"
    forged_log_text = forged_log.read_text()
    assert "Started:" in forged_log_text and "DONE:" in forged_log_text
    assert "fake gh download bootkit-linux-iso-amd64" in forged_log_text
    assert not list(work.glob(".usb-update-log.*")), "log FIFO directory was left behind"

    # tee dies after the first verified copy: the run fails, the second
    # Windows copy never replaces its target, and no named or obsolete
    # ISO is deleted afterwards. MOCK_TEE_FAIL_SYNC_AFTER_VERIFIED makes
    # the fake tee also fail the synchronous (foreground) log record
    # after Verified, so the second copy stops at the log_sync gate
    # before its mv, independent of background tee scheduling.
    before = setup_usb()
    tee_fail_log = work / "tee-mid-fail.log"
    tee_fail_env = dict(
        base_env(), MOCK_MOUNTED="1",
        WINDOWS_SOURCE_DIR=str(source),
        WINDOWS_REMOVE=" ".join(WINDOWS_REMOVE),
        USB_UPDATE_LOG=str(tee_fail_log),
        USB_UPDATE_TEE_CMD=str(binary / "tee-fail-after-verified"),
        MOCK_TEE_FAIL_SYNC_AFTER_VERIFIED="1",
    )
    invoke("run-tee-fails-mid-run", SCRIPT, tee_fail_env, 1,
           ("log write failed",), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT:
        assert after[relative] == before[relative], relative
    assert (usb / "ISO/installer" / WINDOWS_NAMES[0]).read_bytes() == (
        source / WINDOWS_NAMES[0]).read_bytes()
    assert not (usb / "ISO/installer" / WINDOWS_NAMES[1]).exists()
    partials_clean()
    tee_fail_log_text = tee_fail_log.read_text()
    assert "Verified USB SHA256" in tee_fail_log_text
    assert "DONE:" not in tee_fail_log_text
    assert not list(work.glob(".usb-update-log.*")), "log FIFO directory was left behind"

    # The synchronous record right before a deletion fails (foreground
    # fake tee exits 1 without writing): the run must fail before rm, so
    # the obsolete ISO that was about to be deleted keeps its hash.
    before = setup_usb()
    sync_delete_log = work / "sync-delete-fail.log"
    result = invoke("run-sync-log-fails-before-bootkit-delete", SCRIPT, dict(
        run_env, USB_UPDATE_LOG=str(sync_delete_log),
        USB_UPDATE_TEE_CMD=str(binary / "tee-fail-on-sync"),
        MOCK_TEE_FAIL_SYNC="DELETE:",
    ), 1, ("log write failed before USB change",), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT:
        assert after[relative] == before[relative], relative
    assert "DONE:" not in result.stdout
    partials_clean()
    assert not list(work.glob(".usb-update-log.*")), "log FIFO directory was left behind"

    # Same gate on the named Windows deletions: copies already passed,
    # but the first pre-delete synchronous record fails, so neither old
    # Windows ISO is removed and the bootkit copies never start.
    before = setup_usb()
    invoke("run-sync-log-fails-before-windows-delete", SCRIPT, dict(
        win_run_env, USB_UPDATE_LOG=str(work / "sync-win-delete-fail.log"),
        USB_UPDATE_TEE_CMD=str(binary / "tee-fail-on-sync"),
        MOCK_TEE_FAIL_SYNC="DELETE:",
    ), 1, ("log write failed before USB change",), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT + EXISTING_NEW:
        assert after[relative] == before[relative], relative
    partials_clean()

    # Same gate before the mv replacement: the first copy's pre-replace
    # synchronous record fails, so the destination keeps its old hash
    # and the .partial copy is cleaned up.
    before = setup_usb()
    invoke("run-sync-log-fails-before-replace", SCRIPT, dict(
        run_env, USB_UPDATE_LOG=str(work / "sync-replace-fail.log"),
        USB_UPDATE_TEE_CMD=str(binary / "tee-fail-on-sync"),
        MOCK_TEE_FAIL_SYNC="REPLACE:",
    ), 1, ("log write failed before USB change",), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT + EXISTING_NEW:
        assert after[relative] == before[relative], relative
    partials_clean()
    assert not list(work.glob(".usb-update-log.*")), "log FIFO directory was left behind"

    # Same gate before the stale-partial deletion at the start of the
    # run: the synchronous "DELETE stale partial:" record fails, so the
    # run exits before rm and both stale partials keep their hashes.
    before = setup_usb()
    stale_partials = [
        usb / "ISO/installer/.partial-ABC123",
        usb / "ISO/live/.old.iso.partial-ABC123",
    ]
    stale_hashes = [hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in stale_partials]
    result = invoke("run-sync-log-fails-before-stale-partial-delete", SCRIPT, dict(
        run_env, USB_UPDATE_LOG=str(work / "sync-stale-partial-fail.log"),
        USB_UPDATE_TEE_CMD=str(binary / "tee-fail-on-sync"),
        MOCK_TEE_FAIL_SYNC="DELETE stale partial",
    ), 1, ("log write failed before USB change",), ("--run",))
    assert [hashlib.sha256(p.read_bytes()).hexdigest()
            for p in stale_partials] == stale_hashes
    assert snapshot(usb) == before, \
        "sync failure before stale-partial deletion changed the fake USB"
    assert "DONE:" not in result.stdout
    assert not list(work.glob(".usb-update-log.*")), "log FIFO directory was left behind"

    # Without USB_UPDATE_MOUNT_CMD the production default /sbin/mount is
    # used, and the fake USB is refused as unmounted on macOS.
    if sys.platform == "darwin":
        setup_usb()
        default_mount_env = dict(
            base_env(), USB_UPDATE_LOG=str(work / "default-mount.log"))
        default_mount_env.pop("USB_UPDATE_MOUNT_CMD", None)
        assert_rejected("run-default-mount-unmounted", default_mount_env,
                        "USB_ROOT is not a mount point", ("--run",))

    # Target swapped to a symlink after the copy: safe_target right before
    # the rename refuses it, and nothing else changes or is deleted.
    before = setup_usb()
    swap_env = dict(
        base_env(), MOCK_MOUNTED="1",
        WINDOWS_SOURCE_DIR=str(source),
        WINDOWS_REMOVE=" ".join(WINDOWS_REMOVE),
        USB_UPDATE_LOG=str(work / "swap-target.log"),
        SWAP_TARGET_COPY=WINDOWS_NAMES[0],
    )
    invoke("run-target-swapped-to-symlink-refused", SCRIPT, swap_env, 1,
           ("symlink target refused", "FAILED:"), ("--run",))
    after = snapshot(usb)
    swapped_relative = "ISO/installer/" + WINDOWS_NAMES[0]
    assert after[swapped_relative] == "symlink:" + str(usb / "ISO/asset/asset.bin"), after[swapped_relative]
    for relative in PROTECTED + OLD_WINDOWS + OBSOLETE_BOOTKIT:
        assert after[relative] == before[relative], relative
    partials_clean()

    # The log path itself is replaced mid-run (the fake sync moves a
    # prepared file over it during the first copy): every later record
    # still goes to the descriptor opened at the start, so the file now
    # at the log path keeps its bytes and the run completes.
    setup_usb()
    replaced_log = work / "replaced-log.log"
    (work / "replaced-log.log.replacement").write_bytes(b"replacement bytes\n")
    invoke("run-log-path-replaced-mid-run", SCRIPT, dict(
        win_run_env, USB_UPDATE_LOG=str(replaced_log), REPLACE_LOG_PATH="1",
    ), 0, ("DONE: 4 destination ISOs verified",), ("--run",))
    assert replaced_log.read_bytes() == b"replacement bytes\n", \
        "log records were redirected into the replaced log path"
    partials_clean()

    # Two bootkit downloads whose names differ only in case are duplicates.
    before = setup_usb()
    invoke("run-duplicate-bootkit-case-insensitive", SCRIPT,
           dict(run_env, USB_UPDATE_LOG=str(work / "dup-bootkit.log"),
                MOCK_DUP_BOOTKIT_CASE="1"), 1,
           ("duplicate ISO name: bootkit-linux-AMD64.iso",), ("--run",))
    after = snapshot(usb)
    for relative in PROTECTED + OBSOLETE_BOOTKIT:
        assert after[relative] == before[relative], relative
    assert (usb / "ISO/live/bootkit-linux-amd64.iso").read_bytes() == (
        b"new bootkit-linux-iso-amd64\n")
    partials_clean()

    # The existing bootkit ISO differs only in case from the new name:
    # on a case-insensitive filesystem mv -f keeps the old name with the
    # new contents, so the cleanup must keep it by case-insensitive
    # comparison instead of deleting the verified new ISO. On a
    # case-sensitive workspace volume the two names are distinct
    # files and the run cannot show that behaviour, so skip there.
    if workspace_case_sensitive:
        print("SKIP run-bootkit-old-name-case-variant-kept: test "
              "workspace is case-sensitive, so the case-variant name "
              "is a distinct file and mv -f cannot keep its name")
    else:
        before = setup_usb()
        (usb / "ISO/live/bootkit-linux-amd64.iso").rename(
            usb / "ISO/live/bootkit-linux-AMD64.iso")
        assert "bootkit-linux-AMD64.iso" in os.listdir(usb / "ISO/live")
        invoke("run-bootkit-old-name-case-variant-kept", SCRIPT,
               dict(run_env, USB_UPDATE_LOG=str(work / "case-variant.log")), 0,
               ("DONE: 2 destination ISOs verified",), ("--run",))
        assert (usb / "ISO/live/bootkit-linux-amd64.iso").read_bytes() == (
            b"new bootkit-linux-iso-amd64\n")
        assert (usb / "ISO/live/bootkit-linux-arm64.iso").read_bytes() == (
            b"new bootkit-linux-iso-arm64\n")
        amd64_names = [name for name in os.listdir(usb / "ISO/live")
                       if name.lower() == "bootkit-linux-amd64.iso"]
        assert len(amd64_names) == 1, amd64_names
        after = snapshot(usb)
        for relative in PROTECTED:
            assert after[relative] == before[relative], relative
        for relative in OBSOLETE_BOOTKIT:
            assert relative not in after, relative
        partials_clean()

    print("PASS all usb-update tests")


if __name__ == "__main__":
    main()
