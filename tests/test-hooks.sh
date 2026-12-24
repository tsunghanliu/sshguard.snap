#!/bin/sh
# Unit tests for snap/hooks/{install,configure,post-refresh}.
# shellcheck disable=SC2016
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

SNAP="$TMP/snap"
mkdir -p "$SNAP/etc/sshguard" "$TMP/bin"
cp "$REPO_ROOT/confs/sshguard.conf" "$SNAP/etc/sshguard/sshguard.conf"
cp "$REPO_ROOT/confs/whitelist" "$SNAP/etc/sshguard/whitelist"

cat > "$TMP/bin/snapctl" <<'EOF'
#!/bin/sh
case "$1" in
    get) eval "printf '%s\n' \"\${MOCK_CFG_$(printf '%s' "$2" | tr '-' '_')-}\"" ;;
    services) printf 'Service Startup Current Notes\nsshguard-robertliu.sshguard %s %s -\n' "${MOCK_SVC_STARTUP:-enabled}" "${MOCK_SVC_STATE:-inactive}" ;;
    restart) printf 'restarted:%s\n' "$2" > "$MOCK_RESTART_LOG" ;;
    is-connected) eval "[ \"\${MOCK_PLUG_$(printf '%s' "$2" | tr '-' '_')-0}\" = 1 ]" ;;
    start|stop) printf '%s\n' "$*" > "$MOCK_CTL_LOG" ;;
esac
EOF
chmod 0755 "$TMP/bin/snapctl"
export SNAP PATH="$TMP/bin:$PATH"

assert_grep() { grep -qF "$1" "$2" || { echo "FAIL: expected '$1' in $2" >&2; cat "$2" >&2; exit 1; }; }
assert_not_grep() { ! grep -qF "$1" "$2" || { echo "FAIL: unexpected '$1' in $2" >&2; cat "$2" >&2; exit 1; }; }

# 1. install hook: fresh install + non-clobbering rerun
mkdir -p "$TMP/install"
SNAP_DATA="$TMP/install" "$REPO_ROOT/snap/hooks/install"
assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$TMP/install/sshguard.conf"
test -f "$TMP/install/friends"
echo "# custom" >> "$TMP/install/sshguard.conf"
SNAP_DATA="$TMP/install" "$REPO_ROOT/snap/hooks/install"
assert_grep '# custom' "$TMP/install/sshguard.conf"

# 2. configure hook: validation & conditional restart
for val in "" auto nftables iptables iptables-nft iptables-legacy; do
    MOCK_CFG_firewall_backend="$val" MOCK_CFG_debug="false" MOCK_SVC_STATE="inactive" \
        MOCK_RESTART_LOG="$TMP/r.log" "$REPO_ROOT/snap/hooks/configure"
done
test ! -f "$TMP/r.log"
MOCK_CFG_firewall_backend="iptables" MOCK_CFG_debug="true" MOCK_SVC_STATE="active" \
    MOCK_RESTART_LOG="$TMP/r.log" "$REPO_ROOT/snap/hooks/configure"
assert_grep 'restarted:sshguard-robertliu.sshguard' "$TMP/r.log"
if MOCK_CFG_firewall_backend="bogus" "$REPO_ROOT/snap/hooks/configure" 2>/dev/null; then exit 1; fi
if MOCK_CFG_debug="maybe" "$REPO_ROOT/snap/hooks/configure" 2>/dev/null; then exit 1; fi

# 3. post-refresh Era 1 (UC journal-only vs classic host with /var/log/auth.log)
for flavor in uc classic; do
    d="$TMP/era1-$flavor"; mkdir -p "$d"; touch "$d/whitelist"
    printf 'BACKEND="$SNAP/libexec/sshg-fw-iptables"\nFILES="/var/log/auth.log"\nPID_FILE="$SNAP_DATA/sshguard.pid"\nWHITELIST_FILE="$SNAP_DATA/whitelist"\n' > "$d/sshguard.conf"
    auth_path="$TMP/nonexistent-auth.log"
    [ "$flavor" = "classic" ] && { auth_path="$d/auth.log"; touch "$auth_path"; }
    SNAP_DATA="$d" SSHGUARD_AUTH_LOG="$auth_path" "$REPO_ROOT/snap/hooks/post-refresh"
    assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$d/sshguard.conf"
    assert_grep '#PID_FILE="$SNAP_DATA/sshguard.pid"' "$d/sshguard.conf"
    assert_grep 'WHITELIST_FILE="$SNAP_DATA/whitelist"' "$d/sshguard.conf"
    if [ "$flavor" = "uc" ]; then
        assert_grep 'LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session"' "$d/sshguard.conf"
        assert_grep '#FILES="/var/log/auth.log"' "$d/sshguard.conf"
    else
        assert_grep 'FILES="/var/log/auth.log"' "$d/sshguard.conf"
        assert_not_grep 'LOGREADER=' "$d/sshguard.conf"
    fi
done

# 4. post-refresh Eras 2, 3, 4 + idempotency
for era in era2 era3 era4; do
    d="$TMP/$era"; mkdir -p "$d"; touch "$d/friends"
    case "$era" in
        era2) b='$SNAP/libexec/sshg-fw-iptables'; p='#PID_FILE="$SNAP_DATA/sshguard.pid"' ;;
        era3) b='$SNAP/usr/libexec/sshg-fw-iptables'; p='#PID_FILE="$SNAP_DATA/sshguard.pid"' ;;
        era4) b='$SNAP/usr/libexec/sshg-fw-nft-sets'; p='PID_FILE="$SNAP_DATA/sshguard.pid"' ;;
    esac
    printf 'BACKEND="%s"\nLOGREADER="LANG=C /bin/journalctl -afb -p info -n1 -t sshd -o cat"\n%s\nTHRESHOLD=40\n' "$b" "$p" > "$d/sshguard.conf"
    SNAP_DATA="$d" "$REPO_ROOT/snap/hooks/post-refresh"
    cp "$d/sshguard.conf" "$d/after1"
    SNAP_DATA="$d" "$REPO_ROOT/snap/hooks/post-refresh"
    cmp -s "$d/after1" "$d/sshguard.conf"
    assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$d/sshguard.conf"
    assert_grep 'LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session"' "$d/sshguard.conf"
    assert_grep '#PID_FILE="$SNAP_DATA/sshguard.pid"' "$d/sshguard.conf"
    assert_grep 'THRESHOLD=40' "$d/sshguard.conf"
done

# 5. post-refresh preserves user-customized BACKEND and LOGREADER
d="$TMP/custom"; mkdir -p "$d"; touch "$d/friends"
printf 'BACKEND="/usr/local/bin/my-fw"\nLOGREADER="LANG=C /usr/bin/journalctl -afb -t sshd -t postfix -o cat"\n' > "$d/sshguard.conf"
SNAP_DATA="$d" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep 'BACKEND="/usr/local/bin/my-fw"' "$d/sshguard.conf"
assert_grep 'LOGREADER="LANG=C /usr/bin/journalctl -afb -t sshd -t postfix -o cat"' "$d/sshguard.conf"

# 6. interface hooks: auto-enable/start when both plugs connected, stop/disable on disconnect
MOCK_PLUG_firewall_control=1 MOCK_PLUG_log_observe=0 MOCK_CTL_LOG="$TMP/ctl.log" \
    "$REPO_ROOT/snap/hooks/connect-plug-firewall-control"
test ! -f "$TMP/ctl.log"
MOCK_PLUG_firewall_control=1 MOCK_PLUG_log_observe=1 MOCK_CTL_LOG="$TMP/ctl.log" \
    "$REPO_ROOT/snap/hooks/connect-plug-log-observe"
assert_grep 'start --enable sshguard-robertliu.sshguard' "$TMP/ctl.log"
rm -f "$TMP/ctl.log"
MOCK_SVC_STARTUP=disabled MOCK_SVC_STATE=inactive MOCK_CTL_LOG="$TMP/ctl.log" \
    "$REPO_ROOT/snap/hooks/disconnect-plug-log-observe"
test ! -f "$TMP/ctl.log"
MOCK_SVC_STARTUP=enabled MOCK_SVC_STATE=active MOCK_CTL_LOG="$TMP/ctl.log" \
    "$REPO_ROOT/snap/hooks/disconnect-plug-firewall-control"
assert_grep 'stop --disable sshguard-robertliu.sshguard' "$TMP/ctl.log"

echo "PASS: all hook tests succeeded"
