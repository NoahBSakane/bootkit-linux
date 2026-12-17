#!/usr/bin/env python3
"""Tests use only tiny fake USB directories and mocked downloads beside this file."""

import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys

BASE = Path(__file__).resolve().parent
SCRIPT = BASE / "usb-update.sh"
REPORT = BASE / ".agent-handoff" / "usb-update-test-results.json"
FIXTURE = BASE / ("mactl-usb-test." + secrets.token_hex(4).upper())
RESULTS = []
MAX_ARTIFACT = 4247329912
ARTIFACT_NAMES = [f"bootkit-linux-iso-{arch}-{flavor}"
                  for arch in ("amd64", "arm64") for flavor in ("cli", "lxqt", "icewm")]
NAMES = ["Windows_10_11_6editions.iso", "Windows_10_English_3editions.iso"]
HASHES = [
    "2d69ef4b0f35cac088b0dbe6b666f6884aa30c83515d0ed83815f5749c8a5e82",
    "7797f4a9da38500baffe6397fe90e53500cf04af2438cfc788600f320eef0bf2",
]


def invoke(label, script, env, expected_code, expected_text, args=("--check",)):
    result = subprocess.run(
        ["/bin/bash", str(script), *args], env=env, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False,
    )
    RESULTS.append({"test": label, "code": result.returncode, "output": result.stdout})
    assert result.returncode == expected_code, (label, result.returncode, result.stdout)
    assert expected_text in result.stdout, (label, result.stdout)
    print(f"PASS {label}: exit={result.returncode}; {expected_text}")
    return result


def snapshot(root):
    return {
        str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in root.rglob("*") if p.is_file()
    }


def main():
    FIXTURE.mkdir()
    source = FIXTURE / "source"
    usb = FIXTURE / "usb"
    binary = FIXTURE / "bin"
    temp = FIXTURE / "internal-temp"
    for directory in (source, usb / "ISO/installer", usb / "ISO/live", binary, temp):
        directory.mkdir(parents=True, exist_ok=True)
    derived_text = SCRIPT.read_text()
    for index, name in enumerate(NAMES):
        data = f"small fake ISO {index}\n".encode()
        (source / name).write_bytes(data)
        derived_text = derived_text.replace(HASHES[index], hashlib.sha256(data).hexdigest())
    derived = FIXTURE / "fixture-script.sh"
    derived.write_text(derived_text)
    mock_scripts = {
        "gh": '''#!/bin/bash
set -eu
if [ "$1 $2" = "auth token" ]; then
    printf 'fake-test-token\\n'
elif [ "$1" = api ]; then
    [ "$GH_TOKEN" = fake-test-token ]
    if [[ "$*" == *size_in_bytes* ]]; then
        [ "${MOCK_SIZE_MODE:-ok}" != fail ] || exit 2
        count=0
        for arch in amd64 arm64; do
            for flavor in cli lxqt icewm; do
                count=$((count + 1))
                if [ "${MOCK_SIZE_MODE:-ok}" = five ] && [ "$count" = 6 ]; then continue; fi
                size=$((1000000000 + count))
                if [ "$arch-$flavor" = arm64-lxqt ]; then size=4247329912; fi
                if [ "${MOCK_SIZE_MODE:-ok}" = invalid ] && [ "$count" = 6 ]; then size=invalid; fi
                if [ "${MOCK_SIZE_MODE:-ok}" = duplicate ] && [ "$count" = 6 ]; then flavor=lxqt; fi
                printf 'bootkit-linux-iso-%s-%s\\t%s\\n' "$arch" "$flavor" "$size"
            done
        done
        exit 0
    fi
    if [ "${MOCK_ARTIFACT_MISSING:-0}" = 0 ]; then printf '12345\\n'; fi
else
    echo 'ERROR: test forbids GitHub downloads and mutations' >&2
    exit 90
fi
''',
        "diskutil": '''#!/bin/bash
printf '%s\\n' "${MOCK_DISK_INFO-   Device Node: /dev/disk3s5
   Device Location: Internal
   Protocol: Apple Fabric
   Removable Media: Fixed}"
exit "${MOCK_DISK_EXIT:-0}"
''',
        "df": '''#!/bin/bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n'
if [ "$2" = "$USB_ROOT" ] && [ -n "${MOCK_USB_FREE_KIB:-}" ]; then
    printf 'mock 2097152000 0 %s 0%% mock\\n' "$MOCK_USB_FREE_KIB"
elif [ "$2" = "$TMPDIR" ] && [ -n "${MOCK_INTERNAL_FREE_KIB:-}" ]; then
    printf 'mock 2097152000 0 %s 0%% mock\\n' "$MOCK_INTERNAL_FREE_KIB"
elif [ "${MOCK_SPACE_LOW:-0}" = 1 ]; then
    printf 'mock 100 99 1 99%% mock\\n'
else
    printf 'mock 2097152000 0 2097152000 0%% mock\\n'
fi
''',
    }
    for name, body in mock_scripts.items():
        path = binary / name
        path.write_text(body)
        path.chmod(0o700)
    (usb / "ISO/installer/Win10_22H2-JA-EN_plus_1809-GB_Home_x64.iso").write_text("old Windows")
    (usb / "ISO/live/bootkit-linux-old.iso").write_text("old bootkit")
    (usb / "ISO/live/ubuntu-26.04.1-desktop-amd64.iso").write_text("keep Ubuntu")
    before = snapshot(usb)
    log = BASE / "usb-update.log"
    log_before = log.read_bytes() if log.exists() else None
    env = dict(os.environ, USB_ROOT=str(usb), WINDOWS_SOURCE_DIR=str(source),
               TMPDIR=str(temp), PATH=f"{binary}:{os.environ['PATH']}")
    # -n must be a bash option, not a script argument.
    syntax = subprocess.run(["/bin/bash", "-n", str(SCRIPT)], check=False)
    assert syntax.returncode == 0
    print("PASS bash-3.2-syntax: exit=0")
    invoke("fake-usb-disconnected", derived, dict(env, USB_ROOT=str(FIXTURE / "absent")),
           1, "USB is not mounted")
    invoke("valid-tiny-fixtures", derived, env, 0, "CHECK OK")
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
        invoke(label, derived, dict(env, MOCK_DISK_INFO=info), code, marker)
    invoke("diskutil-failed", derived, dict(env, MOCK_DISK_EXIT="2"), 1,
           "cannot read diskutil info for TMPDIR device")
    # Disable the parser itself, keeping preflight and the fake diskutil intact.
    start = derived_text.index("disk_location_status() {")
    end = derived_text.index("require_internal_disk() {", start)
    mutant = FIXTURE / "disabled-internal-guard.sh"
    mutant.write_text(derived_text[:start] +
                      "disk_location_status() { cat >/dev/null; return 0; }\n" + derived_text[end:])
    for label, info, code, marker in disk_cases:
        if label not in ("location-external", "location-missing", "location-conflicting"):
            continue
        try:
            invoke("mutant-" + label, mutant, dict(env, MOCK_DISK_INFO=info), code, marker)
        except AssertionError:
            result = RESULTS.pop()
            assert result["code"] == 0 and "CHECK OK" in result["output"], result
            next(r for r in RESULTS if r["test"] == label)["output"] += (
                "\nMutant detected: disabled-internal-guard; broken version exit=0\n" + result["output"])
            print(f"PASS {label} detects disabled internal guard: rejection assertion failed")
        else:
            raise AssertionError("disabled internal guard escaped rejection test: " + label)
    windows_bytes = sum((source / name).stat().st_size for name in NAMES)
    required = windows_bytes + MAX_ARTIFACT + 10 * 1024**3
    above_env = dict(env, MOCK_USB_FREE_KIB=str((required + 1023) // 1024))
    below_env = dict(env, MOCK_USB_FREE_KIB=str((required - 1) // 1024))
    capacity = invoke("usb-capacity-above", derived, above_env, 0, "CHECK OK")
    assert (f"Capacity USB: {windows_bytes} Windows bytes + {MAX_ARTIFACT} "
            f"M (one temporary copy) + {10 * 1024**3} reserve = {required} bytes") in capacity.stdout
    for name in NAMES:
        assert f"Capacity Windows: {name}={(source / name).stat().st_size} bytes" in capacity.stdout
    invoke("usb-capacity-below", derived, below_env, 1,
           f"required={required} bytes)")
    # These two boundary tests must reject both the old overestimate and a
    # disabled free-space guard. Do not count the intentionally broken runs
    # as additional test cases.
    mutants = (
        ("old-six-artifact-estimate", derived_text.replace("    total=0", "    total=$((5 * ARTIFACT_CAP))"),
         above_env, 1, "insufficient space"),
        ("disabled-space-guard", derived_text.replace('[ "$available" -ge "$2" ]', '[ 1 -eq 1 ]'),
         below_env, 0, "CHECK OK"),
    )
    for label, mutant_text, mutant_env, code, marker in mutants:
        assert mutant_text != derived_text
        mutant = FIXTURE / (label + ".sh")
        mutant.write_text(mutant_text)
        result = subprocess.run(["/bin/bash", str(mutant), "--check"], env=mutant_env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
        assert result.returncode == code and marker in result.stdout, (label, result.stdout)
        boundary = "usb-capacity-above" if code == 1 else "usb-capacity-below"
        next(r for r in RESULTS if r["test"] == boundary)["output"] += (
            f"\nMutant detected: {label}; exit={code}\n" + result.stdout)
        print(f"PASS boundary detects {label}: broken version exit={code}")
    internal_required = 2 * MAX_ARTIFACT + 5 * 1024**3
    expected_internal = (f"Capacity internal: 2 * {MAX_ARTIFACT} M (ZIP + extracted ISO) + "
                         f"{5 * 1024**3} reserve = {internal_required} bytes")
    assert expected_internal in capacity.stdout
    for label, free, code, marker in (
        ("internal-capacity-above", (internal_required + 1023) // 1024, 0, "CHECK OK"),
        ("internal-capacity-below", (internal_required - 1) // 1024, 1, "insufficient space"),
    ):
        invoke(label, derived, dict(env, MOCK_INTERNAL_FREE_KIB=str(free)), code, marker)
    # Use a multiple of 1024 to exercise exact equality, not just rounding above.
    # Fallback is exactly GiB-aligned; test each drive at and below its boundary.
    fallback_internal = 37 * 1024**3
    fallback_usb = windows_bytes + 26 * 1024**3
    for mode in ("fail", "five", "invalid", "duplicate"):
        fallback = invoke("artifact-size-fallback-" + mode, derived,
                          dict(env, MOCK_SIZE_MODE=mode), 0, "fallback M=17179869184 bytes (16GiB)")
        assert f"required={fallback_internal} bytes" in fallback.stdout
        assert f"required={fallback_usb} bytes" in fallback.stdout
    invoke("fallback-internal-exact", derived,
           dict(env, MOCK_SIZE_MODE="fail", MOCK_INTERNAL_FREE_KIB=str(fallback_internal // 1024)),
           0, "CHECK OK")
    invoke("fallback-internal-below", derived,
           dict(env, MOCK_SIZE_MODE="fail", MOCK_INTERNAL_FREE_KIB=str(fallback_internal // 1024 - 1)),
           1, "insufficient space")
    fixed = FIXTURE / "fixed-artifact-cap.sh"
    fixed.write_text(derived_text.replace("        ARTIFACT_MAX=$maximum", "        : fixed estimate mutant"))
    # Apply the SAME normal expectation to a broken implementation.
    try:
        invoke("mutant-fixed-size", fixed, above_env, 0, "CHECK OK")
    except AssertionError:
        broken = RESULTS.pop()
        assert broken["code"] == 1 and "insufficient space" in broken["output"], broken
        RESULTS.append({"test": "fixed-size-mutant-detected", "code": 0,
                        "output": "Normal success assertion rejected fixed-size mutant\n" + broken["output"]})
        print("PASS fixed-size-mutant-detected: normal success assertion failed as required")
    else:
        raise AssertionError("fixed-size mutant escaped normal expectation")
    invoke("valid-dry-run", derived, env, 0, "DRY RUN", args=())
    invoke("wrong-sha256", SCRIPT, env, 1, "SHA256 mismatch")
    invoke("low-space", derived, dict(env, MOCK_SPACE_LOW="1"), 1, "insufficient space")
    invoke("missing-artifact", derived, dict(env, MOCK_ARTIFACT_MISSING="1"), 1,
           "artifact missing, expired or ambiguous")
    (source / NAMES[1]).unlink()
    invoke("missing-source", derived, env, 1, "missing source or symlink")
    assert snapshot(usb) == before, "read-only checks changed the fake USB"
    assert (log.read_bytes() if log.exists() else None) == log_before, "checks changed the log"
    assert not list(temp.iterdir()), "checks created temporary downloads"
    output = next(r["output"] for r in RESULTS if r["test"] == "valid-tiny-fixtures")
    for marker in ("DELETE", "KEEP: Win7, Debian netinst", "ubuntu-26.04.1", "ISO/asset",
                   "iPad", "Osmo", "@b4e4l4z4a", "ventoy/"):
        assert marker in output, marker
    RESULTS.append({"test": "readonly-plan-and-destinations", "code": 0,
                    "output": "USB tree, log and temporary storage unchanged; deletion/preservation targets shown"})
    print("PASS read-only checks: USB tree, log and temporary storage unchanged")
    for index, name in enumerate(NAMES):
        (source / name).write_text(f"small fake ISO {index}\n")
    run_tests(derived_text, env, usb, binary, temp)


def run_tests(text, env, usb, binary, temp):
    # Mount validation remains mandatory in production; only the fixture script
    # replaces this function. diskutil, gh, sync and disk space are fake utilities.
    text = text.replace('/sbin/mount | awk -v point="$USB_ROOT"',
                        'printf "%s\\n" "mock on $USB_ROOT (mock)" | awk -v point="$USB_ROOT"')
    text = text.replace('LOG=/Users/nbs/Downloads/usb-update-20261028/usb-update.log',
                        f'LOG="{FIXTURE}/run.log"')
    # macOS execution sandbox refuses output process-substitution /dev/fd opens.
    # Keep captured stdout; logging transport alone is excluded from run fixtures.
    text = text.replace('    exec 3>>"$LOG"\n    exec > >(tee -a /dev/fd/3) 2>&1',
                        '    : "fixture captures stdout instead of tee"')
    script = FIXTURE / "run-fixture.sh"
    script.write_text(text)
    (binary / "diskutil").write_text('''#!/bin/bash
if [ "$2" = "$USB_ROOT" ]; then
    printf '%s\\n' "${MOCK_USB_DISK_INFO-   Device Node: /dev/disk4s1
   Device Location: External
   Protocol: USB
   Removable Media: Fixed}"
else
    printf '%s\\n' '   Device Node: /dev/disk3s5
   Device Location: Internal
   Protocol: Apple Fabric
   Removable Media: Fixed'
fi
''')
    (binary / "gh").write_text(f"#!{sys.executable}\n" + r'''
import hashlib, os, pathlib, sys
args = sys.argv[1:]
if args[:2] == ["auth", "token"]:
    print("fake-test-token")
else:
    assert os.environ["GH_TOKEN"] == "fake-test-token"
    if args[0] == "api":
        if "size_in_bytes" in " ".join(args):
            for arch in ("amd64", "arm64"):
                for flavor in ("cli", "lxqt", "icewm"):
                    size = 4247329912 if (arch, flavor) == ("arm64", "lxqt") else 1000000000
                    print(f"bootkit-linux-iso-{arch}-{flavor}\t{size}")
        else:
            print("12345")
    else:
        assert args[:2] == ["run", "download"]
        name = args[args.index("--name") + 1]
        directory = pathlib.Path(args[args.index("--dir") + 1])
        filename = name.replace("-iso-", "-") + ".iso"
        data = ("new " + name + "\n").encode()
        (directory / filename).write_bytes(data)
        digest = hashlib.sha256(data).hexdigest()
        if name == os.environ.get("BAD_ARTIFACT"):
            digest = "0" * 64
        (directory / "SHA256SUMS").write_text(digest + "  " + filename + "\n")
''')
    (binary / "sync").write_text(f"#!{sys.executable}\n" + r'''
import os, pathlib, signal
for directory in ("installer", "live"):
    root = pathlib.Path(os.environ["USB_ROOT"]) / "ISO" / directory
    for partial in root.glob(".*.partial-*"):
        if os.environ.get("BREAK_COPY", "never") in partial.name:
            partial.write_bytes(b"corrupted after sync")
        if os.environ.get("INTERRUPT_COPY", "never") in partial.name:
            os.kill(os.getppid(), signal.SIGTERM)
''')
    (binary / "sync").chmod(0o700)
    (binary / "cp").write_text('''#!/bin/bash
if [ "${FAIL_COPY:-0}" = 1 ]; then
    printf truncated > "$3"
    exit 2
fi
exec /bin/cp "$@"
''')
    (binary / "cp").chmod(0o700)
    artifacts = [f"bootkit-linux-{arch}-{flavor}.iso"
                 for arch in ("amd64", "arm64") for flavor in ("cli", "lxqt", "icewm")]
    old_windows = ["ISO/installer/Win10_22H2-JA-EN_plus_1809-GB_Home_x64.iso",
                   "ISO/installer/Win11_26H2_JA-EN_Home-Pro_x64.iso"]
    protected = ["ISO/installer/Win7.iso", "ISO/installer/debian-netinst.iso",
                 "ISO/live/ubuntu-26.04.1-desktop-amd64.iso", "ISO/asset/asset.bin",
                 "iPad/data", "Osmo/data", "@b4e4l4z4a/data", "ventoy/config",
                 "ISO/asset/.keep.partial-OLD123"]
    obsolete = ["ISO/live/bootkit-linux-old.iso", "ISO/live/bootkit-linux-ancient.iso"]

    def setup():
        shutil.rmtree(usb)
        for d in ("ISO/installer", "ISO/live"):
            (usb / d).mkdir(parents=True)
        for relative in protected + old_windows + obsolete + [
                "ISO/live/" + n for n in artifacts] + ["ISO/installer/" + n for n in NAMES]:
            path = usb / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("original " + relative)
        stale = usb / "ISO/live/.old.iso.partial-ABC123"
        stale.write_text("previous interrupted copy")
        (usb / "ISO/installer/.partial-ABC123").write_text("stale installer")
        return snapshot(usb)

    def verify_failure(before, target):
        after = snapshot(usb)
        for relative in protected + obsolete:
            assert after[relative] == before[relative], relative
        assert all((usb / "ISO/live" / n).exists() for n in artifacts)
        assert after[target] == before[target], "failed copy replaced original: " + target
        assert not list((usb / "ISO/live").glob(".*.partial-*"))
        assert not list((usb / "ISO/installer").glob(".*.partial-*"))

    external_cases = (
        ("external", "Device Location: External", 0, "DONE:"),
        ("internal", "Device Location: Internal", 1, "disk is internal"),
        ("legacy-no", "Internal: No", 0, "DONE:"),
        ("missing", "Protocol: USB", 1, "fields are missing"),
        ("conflicting", "Device Location: External\nInternal: Yes", 1, "conflicting"),
        ("unknown", "Device Location: Unknown", 1, "unrecognized"),
    )
    for label, info, code, marker in external_cases:
        before = setup()
        invoke("run-location-" + label, script, dict(env, MOCK_USB_DISK_INFO=info),
               code, marker, ("--run",))
        if code:
            assert snapshot(usb) == before, "rejected disk changed fake USB"
    start = text.index("disk_location_status() {")
    end = text.index("require_internal_disk() {", start)
    mutant = FIXTURE / "disabled-location-guard.sh"
    mutant.write_text(text[:start] +
                      "disk_location_status() { cat >/dev/null; return 0; }\n" + text[end:])
    for label, info, code, marker in external_cases:
        if code == 0:
            continue
        setup()
        try:
            invoke("mutant-run-location-" + label, mutant,
                   dict(env, MOCK_USB_DISK_INFO=info), code, marker, ("--run",))
        except AssertionError:
            broken = RESULTS.pop()
            assert broken["code"] == 0 and "DONE:" in broken["output"], broken
            next(r for r in RESULTS if r["test"] == "run-location-" + label)["output"] += (
                "\nMutant detected: always-pass location guard; normal rejection assertion failed\n" +
                broken["output"])
            print("PASS run-location-" + label + " detects always-pass guard")
        else:
            raise AssertionError("always-pass guard escaped rejection test: " + label)

    before = setup()
    result = invoke("run-success", script, env, 0, "DONE:", ("--run",))
    after = snapshot(usb)
    for relative in protected:
        assert after[relative] == before[relative], relative
    assert all(relative not in after for relative in old_windows + obsolete)
    for name in NAMES:
        assert (usb / "ISO/installer" / name).read_bytes() == (Path(env["WINDOWS_SOURCE_DIR"]) / name).read_bytes()
    for name in artifacts:
        artifact = name.removesuffix(".iso").replace("bootkit-linux-", "bootkit-linux-iso-")
        assert (usb / "ISO/live" / name).read_bytes() == ("new " + artifact + "\n").encode()
    assert not list(temp.iterdir()), "success leaked internal temporary storage"
    assert "DELETE stale partial:" in result.stdout
    assert not list((usb / "ISO/live").glob(".*.partial-*"))
    assert not list((usb / "ISO/installer").glob(".*.partial-*"))
    assert f"required={2 * MAX_ARTIFACT + 5 * 1024**3} bytes" in result.stdout
    windows_bytes = sum((Path(env["WINDOWS_SOURCE_DIR"]) / name).stat().st_size for name in NAMES)
    assert f"required={windows_bytes + MAX_ARTIFACT + 10 * 1024**3} bytes" in result.stdout

    # Run the whole successful update with macOS utilities, including real df,
    # sync and cp. Only disk identity/mount and GitHub stay simulated. The
    # PATH excludes Homebrew/GNU alternatives; /bin/bash is macOS bash 3.2.
    native_bin = FIXTURE / "native-bin"
    native_bin.mkdir()
    for name in ("diskutil", "gh"):
        (native_bin / name).symlink_to(binary / name)
    native_env = dict(env, PATH=f"{native_bin}:/usr/bin:/bin:/usr/sbin:/sbin")
    before_native = setup()
    native = invoke("run-native-bsd-utilities", script, native_env, 0, "DONE:", ("--run",))
    after_native = snapshot(usb)
    assert after_native == after, "native utility run differs from normal successful run"
    assert all(after_native[p] == before_native[p] for p in protected)
    assert not list(temp.iterdir()), "native utility success leaked temporary storage"
    RESULTS[-1]["output"] += (
        "\nNative PATH: /usr/bin:/bin:/usr/sbin:/sbin after fake gh/diskutil only. "
        "Real df/stat/shasum/mktemp/cp/sync/mv/find/awk/tr/dirname/date/rm/rmdir exercised.\n")

    cases = [
        ("download-mismatch-first", {"BAD_ARTIFACT": "bootkit-linux-iso-amd64-cli"},
         "download SHA256 mismatch", "ISO/live/" + artifacts[0]),
        ("download-mismatch-sixth", {"BAD_ARTIFACT": "bootkit-linux-iso-arm64-icewm"},
         "download SHA256 mismatch", "ISO/live/" + artifacts[-1]),
        ("usb-copy-mismatch-sixth", {"BREAK_COPY": artifacts[-1]},
         "USB SHA256 mismatch", "ISO/live/" + artifacts[-1]),
        ("same-name-windows-rerun", {"BREAK_COPY": NAMES[0]},
         "USB SHA256 mismatch", "ISO/installer/" + NAMES[0]),
        ("copy-command-failed", {"FAIL_COPY": "1"},
         "FAILED: exit=2", "ISO/installer/" + NAMES[0]),
        ("copy-interrupted", {"INTERRUPT_COPY": NAMES[0]},
         "FAILED: exit=1", "ISO/installer/" + NAMES[0]),
    ]
    for label, changes, message, target in cases:
        before = setup()
        invoke(label, script, dict(env, **changes), 1, message, ("--run",))
        verify_failure(before, target)

    cleanup = FIXTURE / "cleanup-fixture.sh"
    function = text[text.index("clean_temp() {"):text.index("clean_stale_partials() {")]
    cleanup.write_text('set -eu\nsay() { printf "%s\\n" "$*"; }\n' + function + '\nclean_temp\n')
    for label, unsafe_path in (("wrong-name", temp / "unrelated.ABC123"),
                               ("wrong-parent", FIXTURE / "mactl-usb.ABC123"),
                               ("lowercase-suffix", temp / "mactl-usb.abcdef")):
        unsafe_path.mkdir()
        marker = unsafe_path / "keep"
        marker.write_text("keep")
        invoke("cleanup-refuses-" + label, cleanup, dict(env, TMP_WORK=str(unsafe_path)),
               1, "WARNING: unsafe temporary path", args=())
        assert marker.read_text() == "keep"
    safe = temp / "mactl-usb.ABC123"
    safe.mkdir()
    (safe / "remove").write_text("generated fixture")
    invoke("cleanup-valid-path", cleanup, dict(env, TMP_WORK=str(safe)), 0, "Cleanup:", args=())
    assert not safe.exists()

    # Prove the assertions reject the original destructive copy algorithm.
    unsafe = FIXTURE / "unsafe-copy.sh"
    start = text.index('    PARTIAL=$(mktemp ')
    end = text.index('    say "Verified USB SHA256:', start)
    unsafe.write_text(text[:start] + '''    cp -f "$source" "$target"
    sync
    actual=$(hash_file "$target")
    [ "$actual" = "$expected" ] || die "USB SHA256 mismatch: $target"
''' + text[end:])
    # Corrupt the actual destination too, so both algorithms see the same fault.
    sync = binary / "sync"
    sync.write_text(sync.read_text() + r'''
if os.environ.get("MUTANT_CORRUPT"):
    target = pathlib.Path(os.environ["USB_ROOT"]) / "ISO/installer" / os.environ["BREAK_COPY"]
    target.write_bytes(b"corrupted destination")
''')
    before = setup()
    invoke("mutant-direct-overwrite", unsafe,
           dict(env, BREAK_COPY=NAMES[0], MUTANT_CORRUPT="1"),
           1, "USB SHA256 mismatch", ("--run",))
    try:
        verify_failure(before, "ISO/installer/" + NAMES[0])
    except AssertionError as error:
        assert "failed copy replaced original" in str(error), str(error)
        RESULTS.append({"test": "mutant-detected", "code": 0, "output": str(error)})
        print("PASS mutant-detected: unsafe overwrite rejected by preservation assertion")
    else:
        raise AssertionError("unsafe copy mutant escaped the preservation check")


try:
    main()
finally:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps(RESULTS, indent=2) + "\n")
    if FIXTURE.exists():
        # Only this invocation's generated fixtures; reproduce by rerunning this file.
        shutil.rmtree(FIXTURE)
        print(f"Removed generated fixtures: {FIXTURE}")
