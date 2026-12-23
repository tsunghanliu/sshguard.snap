#!/usr/bin/env bash
# Phase 0 Part A PoC: verify core26 journalctl reads Ubuntu 16.04-26.04 journals.
set -euo pipefail

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/journals"

CORE26_URL=$(curl -s "https://api.snapcraft.io/v2/snaps/info/core26?fields=download" \
    -H "Snap-Device-Series: 16" | jq -r '
    .["channel-map"][] | select(.channel.name=="stable" and .channel.architecture=="amd64")
    | .download.url')
echo "Downloading core26 snap..."
curl -sL "$CORE26_URL" -o "$WORK_DIR/core26.snap"
unsquashfs -q -d "$WORK_DIR/core26" "$WORK_DIR/core26.snap" \
    usr/bin/journalctl usr/lib/x86_64-linux-gnu

LD_SO="$WORK_DIR/core26/usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"
LIB_PATH="$WORK_DIR/core26/usr/lib/x86_64-linux-gnu:$WORK_DIR/core26/usr/lib/x86_64-linux-gnu/systemd"
JCTL="$WORK_DIR/core26/usr/bin/journalctl"

"$LD_SO" --library-path "$LIB_PATH" "$JCTL" --version

PAD=$(python3 -c 'print("A" * 1024)')
for rel in 16.04 18.04 20.04 22.04 24.04 26.04; do
    ident="sshd"
    [ "$rel" = "26.04" ] && ident="sshd-session"
    cat >"$WORK_DIR/journals/in-${rel}.export" <<EOF
__REALTIME_TIMESTAMP=1700000001000000
__MONOTONIC_TIMESTAMP=1000000
_BOOT_ID=11111111111111111111111111111111
_MACHINE_ID=22222222222222222222222222222222
PRIORITY=6
SYSLOG_IDENTIFIER=${ident}
MESSAGE=Failed password for invalid user admin from 203.0.113.42 port 54321 ssh2 (origin=${rel})

__REALTIME_TIMESTAMP=1700000002000000
__MONOTONIC_TIMESTAMP=2000000
_BOOT_ID=11111111111111111111111111111111
_MACHINE_ID=22222222222222222222222222222222
PRIORITY=6
SYSLOG_IDENTIFIER=${ident}
MESSAGE=Invalid user root from 198.51.100.77 port 44444 padding=${PAD}

EOF
    echo "=== Generating journal on ubuntu:${rel} (ident=${ident}) ==="
    docker run --rm -v "$WORK_DIR/journals:/out" "ubuntu:${rel}" bash -c '
        set -euo pipefail
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends systemd systemd-journal-remote >/dev/null
        [ -s /etc/machine-id ] || echo "22222222222222222222222222222222" >/etc/machine-id
        JREMOTE=/usr/lib/systemd/systemd-journal-remote
        [ -x "$JREMOTE" ] || JREMOTE=/lib/systemd/systemd-journal-remote
        "$JREMOTE" --split-mode=none --output=/tmp/out.journal "/out/in-'"$rel"'.export"
        cp /tmp/out.journal "/out/uc-'"$rel"'.journal"
        chmod 644 "/out/uc-'"$rel"'.journal"
    '
done

echo "=== Verifying UC16-UC26 journals with core26 journalctl ==="
for f in "$WORK_DIR/journals"/uc-*.journal; do
    base=$(basename "$f")
    hdr=$(python3 -c '
import struct, sys
h = open(sys.argv[1], "rb").read(96)
sig, _, iflags = struct.unpack_from("<8sII", h, 0)
hsize, = struct.unpack_from("<Q", h, 88)
bits = [(1,"XZ"),(2,"LZ4"),(4,"KEYED_HASH"),(8,"ZSTD"),(16,"COMPACT")]
names = "|".join(n for b, n in bits if iflags & b) or "NONE"
print(f"hdr={hsize} incompat=0x{iflags:02x}({names})")
' "$f")
    err="$WORK_DIR/${base}.err"
    out=$("$LD_SO" --library-path "$LIB_PATH" "$JCTL" --no-pager \
        --file="$f" -p info -t sshd -t sshd-session -o cat 2>"$err")
    if [ -s "$err" ]; then
        echo "FAIL ($base): unexpected stderr: $(cat "$err")" >&2
        exit 1
    fi
    "$LD_SO" --library-path "$LIB_PATH" "$JCTL" --verify --file="$f" >/dev/null 2>&1
    printf '%s\n' "$out" | grep -q "Failed password for invalid user admin"
    printf '%s\n' "$out" | grep -q "Invalid user root from 198.51.100.77"
    echo "PASS: $base [$hdr]"
done
