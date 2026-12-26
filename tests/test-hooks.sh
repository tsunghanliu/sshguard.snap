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

# 1. install hook: fresh install, version stamp, non-clobbering rerun, and refresh skip
mkdir -p "$TMP/install"
SNAP_DATA="$TMP/install" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/install"
assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$TMP/install/sshguard.conf"
test -f "$TMP/install/friends"
assert_grep '2.6.0+2' "$TMP/install/.migration-version"
echo "# custom" >> "$TMP/install/sshguard.conf"
SNAP_DATA="$TMP/install" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/install"
assert_grep '# custom' "$TMP/install/sshguard.conf"
# Refreshing a fresh 2.6.0+2 install to 2.6.0+3 skips 2.6.0+2 migration and preserves comments.
SNAP_DATA="$TMP/install" SNAP_VERSION="2.6.0+3" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep '# custom' "$TMP/install/sshguard.conf"
assert_grep '2.6.0+3' "$TMP/install/.migration-version"
test ! -e "$TMP/install/sshguard.conf.bak"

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
    d="$TMP/era1-$flavor"; mkdir -p "$d"
    printf '127.0.0.0/8\n10.0.0.5\n' > "$d/whitelist"
    printf 'BACKEND="$SNAP/libexec/sshg-fw-iptables"\nFILES="/var/log/auth.log"\nPID_FILE="$SNAP_DATA/sshguard.pid"\nWHITELIST_FILE="$SNAP_DATA/whitelist"\n' > "$d/sshguard.conf"
    auth_path="$TMP/nonexistent-auth.log"
    [ "$flavor" = "classic" ] && { auth_path="$d/auth.log"; touch "$auth_path"; }
    SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" SSHGUARD_AUTH_LOG="$auth_path" "$REPO_ROOT/snap/hooks/post-refresh"
    # Latest template applied + backup created + whitelist renamed to friends + version stamped
    test ! -e "$d/whitelist"
    test -f "$d/friends"
    assert_grep '10.0.0.5' "$d/friends"
    test -f "$d/sshguard.conf.bak"
    assert_grep 'BACKEND="$SNAP/libexec/sshg-fw-iptables"' "$d/sshguard.conf.bak"
    assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$d/sshguard.conf"
    assert_grep 'BLOCK_TIME_MULTIPLIER=2' "$d/sshguard.conf"
    assert_grep '#PID_FILE="$SNAP_DATA/sshguard.pid"' "$d/sshguard.conf"
    assert_grep '#BLACKLIST_FILE=90:$SNAP_DATA/enemies' "$d/sshguard.conf"
    assert_grep 'WHITELIST_FILE="$SNAP_DATA/friends"' "$d/sshguard.conf"
    assert_grep '#STATS_DIR="/var/metrics"' "$d/sshguard.conf"
    assert_grep '2.6.0+2' "$d/.migration-version"
    if [ "$flavor" = "uc" ]; then
        assert_grep 'LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session"' "$d/sshguard.conf"
        assert_grep '#FILES="/var/log/auth.log' "$d/sshguard.conf"
        cmp -s "$SNAP/etc/sshguard/sshguard.conf" "$d/sshguard.conf"
    else
        assert_grep 'FILES="/var/log/auth.log"' "$d/sshguard.conf"
        assert_grep '#LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session"' "$d/sshguard.conf"
        if grep -q '^LOGREADER=' "$d/sshguard.conf"; then exit 1; fi
    fi
    # Subsequent refresh skips already-applied migration and preserves new user comments
    echo "# user note after migration" >> "$d/sshguard.conf"
    cp "$d/sshguard.conf" "$d/after1"
    SNAP_DATA="$d" SNAP_VERSION="2.6.0+3" SSHGUARD_AUTH_LOG="$auth_path" "$REPO_ROOT/snap/hooks/post-refresh"
    cmp -s "$d/after1" "$d/sshguard.conf"
    assert_grep '2.6.0+3' "$d/.migration-version"
    test ! -e "$d/sshguard.conf.bak.1"
done

# 4. post-refresh Eras 2, 3, 4 + idempotency + blacklist->enemies rename
for era in era2 era3 era4; do
    d="$TMP/$era"; mkdir -p "$d"
    printf '127.0.0.0/8\n' > "$d/whitelist"
    printf '1700000000|100|4|198.51.100.10\n' > "$d/blacklist"
    case "$era" in
        era2) b='$SNAP/libexec/sshg-fw-iptables'; p='#PID_FILE="$SNAP_DATA/sshguard.pid"'; bl='BLACKLIST_FILE=120:$SNAP_DATA/blacklist' ;;
        era3) b='$SNAP/usr/libexec/sshg-fw-iptables'; p='#PID_FILE="$SNAP_DATA/sshguard.pid"'; bl='BLACKLIST_FILE="120:$SNAP_DATA/blacklist"' ;;
        era4) b='$SNAP/usr/libexec/sshg-fw-nft-sets'; p='PID_FILE="$SNAP_DATA/sshguard.pid"'; bl='#BLACKLIST_FILE=90:$SNAP_DATA/blacklist' ;;
    esac
    printf 'BACKEND="%s"\nLOGREADER="LANG=C /bin/journalctl -afb -p info -n1 -t sshd -o cat"\n%s\n%s\nWHITELIST_FILE="$SNAP_DATA/whitelist"\nTHRESHOLD=40\n' "$b" "$p" "$bl" > "$d/sshguard.conf"
    SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
    test ! -e "$d/whitelist" && test -f "$d/friends"
    test ! -e "$d/blacklist" && test -f "$d/enemies"
    assert_grep '198.51.100.10' "$d/enemies"
    test -f "$d/sshguard.conf.bak"
    assert_grep '2.6.0+2' "$d/.migration-version"
    cp "$d/sshguard.conf" "$d/after1"
    # Even if version file were removed, re-running migration is still idempotent
    rm -f "$d/.migration-version"
    SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
    cmp -s "$d/after1" "$d/sshguard.conf"
    test ! -e "$d/sshguard.conf.bak.1"
    assert_grep 'BACKEND="$SNAP/bin/sshguard-fw"' "$d/sshguard.conf"
    assert_grep 'LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session"' "$d/sshguard.conf"
    assert_grep '#PID_FILE="$SNAP_DATA/sshguard.pid"' "$d/sshguard.conf"
    assert_grep 'WHITELIST_FILE="$SNAP_DATA/friends"' "$d/sshguard.conf"
    assert_grep 'BLOCK_TIME_MULTIPLIER=2' "$d/sshguard.conf"
    assert_grep 'THRESHOLD=40' "$d/sshguard.conf"
    assert_grep '#BLACKLIST_FILE=90:/var/lib/sshguard/enemies' "$d/sshguard.conf"
    case "$era" in
        era2) assert_grep 'BLACKLIST_FILE=120:$SNAP_DATA/enemies' "$d/sshguard.conf" ;;
        era3) assert_grep 'BLACKLIST_FILE="120:$SNAP_DATA/enemies"' "$d/sshguard.conf" ;;
        era4) assert_grep '#BLACKLIST_FILE=90:$SNAP_DATA/enemies' "$d/sshguard.conf"
              if grep -q '^BLACKLIST_FILE=' "$d/sshguard.conf"; then exit 1; fi ;;
    esac
done

# 5. post-refresh preserves user-customized settings, dual LOGREADER+FILES, special chars, and unknown keys
d="$TMP/custom"; mkdir -p "$d"; touch "$d/friends"
cat > "$d/sshguard.conf" <<'EOF'
BACKEND="/usr/local/bin/my-fw"
FILES="/var/log/apache2/access.log /var/log/nginx/access.log"
LOGREADER="LANG=C /usr/bin/journalctl -afb -t sshd -t postfix -o cat"
POST_PARSER="grep -v '1.2.3.4' | sed 's/a/b&c/'"
CUSTOM_EXTRA="keep-me"
EOF
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep 'BACKEND="/usr/local/bin/my-fw"' "$d/sshguard.conf"
assert_grep 'FILES="/var/log/apache2/access.log /var/log/nginx/access.log"' "$d/sshguard.conf"
assert_grep 'LOGREADER="LANG=C /usr/bin/journalctl -afb -t sshd -t postfix -o cat"' "$d/sshguard.conf"
assert_grep "POST_PARSER=\"grep -v '1.2.3.4' | sed 's/a/b&c/'\"" "$d/sshguard.conf"
assert_grep 'CUSTOM_EXTRA="keep-me"' "$d/sshguard.conf"
# Idempotent even if rerun with version reset
cp "$d/sshguard.conf" "$d/after1"
rm -f "$d/.migration-version"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
cmp -s "$d/after1" "$d/sshguard.conf"
test ! -e "$d/sshguard.conf.bak.1"

# 6. post-refresh does not clobber existing friends/enemies when legacy files also exist
d="$TMP/conflict"; mkdir -p "$d"
echo "legacy-wl" > "$d/whitelist"
echo "existing-friends" > "$d/friends"
echo "legacy-bl" > "$d/blacklist"
echo "existing-enemies" > "$d/enemies"
printf 'WHITELIST_FILE="$SNAP_DATA/whitelist"\nBLACKLIST_FILE=90:$SNAP_DATA/blacklist\n' > "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep 'existing-friends' "$d/friends"
assert_grep 'legacy-wl' "$d/whitelist"
assert_grep 'existing-enemies' "$d/enemies"
assert_grep 'legacy-bl' "$d/blacklist"
assert_grep 'WHITELIST_FILE="$SNAP_DATA/whitelist"' "$d/sshguard.conf"
assert_grep 'BLACKLIST_FILE=90:$SNAP_DATA/blacklist' "$d/sshguard.conf"

# 7. post-refresh backup rotation: .bak -> .bak.1 (overwriting old .bak.1) and no backup when unchanged
d="$TMP/backup"; mkdir -p "$d"; touch "$d/friends"
cp "$SNAP/etc/sshguard/sshguard.conf" "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
test ! -e "$d/sshguard.conf.bak"
test ! -e "$d/sshguard.conf.bak.1"
assert_grep '2.6.0+2' "$d/.migration-version"

printf '2.6.0+1\n' > "$d/.migration-version"
printf '# v1 legacy\nTHRESHOLD=31\n' > "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep '# v1 legacy' "$d/sshguard.conf.bak"
test ! -e "$d/sshguard.conf.bak.1"

printf '2.6.0+1\n' > "$d/.migration-version"
printf '# v2 legacy\nTHRESHOLD=32\n' > "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep '# v2 legacy' "$d/sshguard.conf.bak"
assert_grep '# v1 legacy' "$d/sshguard.conf.bak.1"

printf '2.6.0+1\n' > "$d/.migration-version"
printf '# v3 legacy\nTHRESHOLD=33\n' > "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep '# v3 legacy' "$d/sshguard.conf.bak"
assert_grep '# v2 legacy' "$d/sshguard.conf.bak.1"
assert_not_grep '# v1 legacy' "$d/sshguard.conf.bak.1"
assert_grep 'THRESHOLD=33' "$d/sshguard.conf"

# 8. post-refresh version comparison edge cases (+10 vs +2, higher version, corrupt file)
for cur in 2.6.0+2 2.6.0+10 2.7.0+1; do
    d="$TMP/ver-$cur"; mkdir -p "$d"; touch "$d/friends"
    printf '%s\n' "$cur" > "$d/.migration-version"
    printf '# keep untouched\nTHRESHOLD=35\n' > "$d/sshguard.conf"
    SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
    assert_grep '# keep untouched' "$d/sshguard.conf"
    assert_grep "$cur" "$d/.migration-version"
    test ! -e "$d/sshguard.conf.bak"
done

d="$TMP/ver-corrupt"; mkdir -p "$d"; touch "$d/friends"
printf 'not-a-version\n' > "$d/.migration-version"
printf '# legacy\nTHRESHOLD=36\n' > "$d/sshguard.conf"
SNAP_DATA="$d" SNAP_VERSION="2.6.0+2" "$REPO_ROOT/snap/hooks/post-refresh"
assert_grep 'BLOCK_TIME_MULTIPLIER=2' "$d/sshguard.conf"
assert_grep 'THRESHOLD=36' "$d/sshguard.conf"
assert_grep '2.6.0+2' "$d/.migration-version"

# 9. interface hooks: auto-enable/start when both plugs connected, stop/disable on disconnect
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
