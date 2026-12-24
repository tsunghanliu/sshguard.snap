#!/bin/sh
# Unit tests for bin/sshguard-fw and bin/sshguard-logreader.
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

SNAP="$TMP/snap"
MOCK_BIN="$TMP/mock-bin"
MOCK_IPT="$TMP/mock-ipt"
mkdir -p "$SNAP/usr/libexec" "$SNAP/usr/bin" "$SNAP/libexec/iptables-nft-shim" \
    "$SNAP/libexec/iptables-legacy-shim" "$MOCK_BIN" "$MOCK_IPT"

cat > "$SNAP/usr/libexec/sshg-fw-nft-sets" <<'EOF'
#!/bin/sh
printf 'EXEC:nft-sets\n'
EOF
cat > "$SNAP/usr/libexec/sshg-fw-iptables" <<'EOF'
#!/bin/sh
printf 'EXEC:iptables:%s\n' "$(echo "$PATH" | cut -d: -f1)"
EOF
cat > "$MOCK_BIN/snapctl" <<'EOF'
#!/bin/sh
[ "$1" = "get" ] && [ "$2" = "firewall-backend" ] && printf '%s\n' "${MOCK_FW_MODE-}"
EOF
cat > "$MOCK_BIN/nft" <<'EOF'
#!/bin/sh
[ "$1" = "delete" ] && exit 0
case "${MOCK_NFT_RESULT:-ok}" in
    ok)    exit 0 ;;
    eperm) echo "Error: Operation not permitted" >&2; exit 1 ;;
    *)     echo "Error: Protocol not supported" >&2; exit 1 ;;
esac
EOF
for v in nft legacy; do
    cat > "$MOCK_IPT/iptables-$v" <<'EOF'
#!/bin/sh
[ "${MOCK_IPT_EPERM:-0}" = "1" ] && { echo "Permission denied" >&2; exit 1; }
printf '%s %s\n' "$(basename "$0")" "$*" >> "${MOCK_IPT_LOG:-/dev/null}"
[ "$2" = "-n" ] && [ "$4" = "sshguard" ] && exit 1
[ "$2" = "-C" ] && exit 1
exit 0
EOF
    cp "$MOCK_IPT/iptables-$v" "$MOCK_IPT/ip6tables-$v"
done
chmod 0755 "$SNAP/usr/libexec/"* "$MOCK_BIN/"* "$MOCK_IPT/"*

export SNAP SSHGUARD_IPT_DIR="$MOCK_IPT" PATH="$MOCK_BIN:$PATH"

# 1. auto -> nftables when nft probe succeeds
out=$(MOCK_FW_MODE="auto" MOCK_NFT_RESULT="ok" "$REPO_ROOT/bin/sshguard-fw" 2>/dev/null)
[ "$out" = "EXEC:nft-sets" ] || { echo "FAIL auto nft: $out" >&2; exit 1; }

# 2. auto -> fails with firewall-control hint on EPERM
err=$(MOCK_FW_MODE="auto" MOCK_NFT_RESULT="eperm" "$REPO_ROOT/bin/sshguard-fw" 2>&1 || true)
printf '%s\n' "$err" | grep -q 'firewall-control' || { echo "FAIL eperm: $err" >&2; exit 1; }

# 3. auto -> falls back to iptables-legacy when nft unsupported
out=$(MOCK_FW_MODE="auto" MOCK_NFT_RESULT="unsup" MOCK_IPT_LOG="$TMP/ipt.log" "$REPO_ROOT/bin/sshguard-fw" 2>/dev/null)
[ "$out" = "EXEC:iptables:$SNAP/libexec/iptables-legacy-shim" ] || { echo "FAIL fallback: $out" >&2; exit 1; }
grep -q 'iptables-legacy -w -N sshguard' "$TMP/ipt.log"
grep -q 'iptables-legacy -w -I INPUT -j sshguard' "$TMP/ipt.log"
grep -q 'ip6tables-legacy -w -N sshguard' "$TMP/ipt.log"

# 4. explicit iptables-nft mode and iptables auto-variant (< 5.10 legacy, >= 5.10 nft)
out=$(MOCK_FW_MODE="iptables-nft" "$REPO_ROOT/bin/sshguard-fw" 2>/dev/null)
[ "$out" = "EXEC:iptables:$SNAP/libexec/iptables-nft-shim" ] || { echo "FAIL ipt-nft: $out" >&2; exit 1; }
out=$(MOCK_FW_MODE="iptables" SSHGUARD_KERNEL_RELEASE="5.4.0-259-generic" "$REPO_ROOT/bin/sshguard-fw" 2>/dev/null)
[ "$out" = "EXEC:iptables:$SNAP/libexec/iptables-legacy-shim" ] || { echo "FAIL ipt-5.4: $out" >&2; exit 1; }
out=$(MOCK_FW_MODE="iptables" SSHGUARD_KERNEL_RELEASE="5.15.0-76-generic" "$REPO_ROOT/bin/sshguard-fw" 2>/dev/null)
[ "$out" = "EXEC:iptables:$SNAP/libexec/iptables-nft-shim" ] || { echo "FAIL ipt-5.15: $out" >&2; exit 1; }

# 5. sshguard-logreader defaults to -t sshd -t sshd-session, --preflight-only, and EPERM
cat > "$SNAP/usr/bin/journalctl" <<'EOF'
#!/bin/sh
if [ "${MOCK_JCTL_EPERM:-0}" = "1" ]; then
    echo "No journal files were opened due to insufficient permissions." >&2
    exit 1
fi
[ "$1" = "--no-pager" ] && exit 0
printf 'JCTL:%s\n' "$*"
EOF
chmod 0755 "$SNAP/usr/bin/journalctl"

"$REPO_ROOT/bin/sshguard-logreader" --preflight-only
out=$("$REPO_ROOT/bin/sshguard-logreader")
[ "$out" = "JCTL:-afb -p info -n1 -o cat -t sshd -t sshd-session" ] || { echo "FAIL jctl: $out" >&2; exit 1; }
err=$(MOCK_JCTL_EPERM=1 "$REPO_ROOT/bin/sshguard-logreader" --preflight-only 2>&1 || true)
printf '%s\n' "$err" | grep -q 'log-observe' || { echo "FAIL jctl eperm: $err" >&2; exit 1; }

echo "PASS: all wrapper tests succeeded"
