#!/bin/bash
# SPDX-FileCopyrightText: 2026 tanatata
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/nubus-tests.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK"/{etc,icons,users,bin,state} "$WORK/home"/{alice,bob,carol}

fail() {
    echo "$*" >&2
    exit 1
}

cat > "$WORK/etc/simple.conf" <<EOF
LDAP_USER_FILTER="(objectClass=posixAccount)"
HIDE_FILTERED_USERS="true"
ONLY_LOCAL_HOMES="true"
EOF

cat > "$WORK/etc/sssd.conf" <<EOF
[sssd]
domains = test

[domain/test]
    ldap_uri = ldap://ldap.example.test:7389
    ldap_search_base = dc=example,dc=test
    ldap_default_bind_dn = cn=client1,cn=computers,dc=example,dc=test
EOF

printf 'secret\n' > "$WORK/etc/machine.secret"

cat > "$WORK/bin/ldapsearch" <<'EOF'
#!/bin/bash
set -euo pipefail

filter=""
attrs=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -x|-LLL) shift ;;
        -H|-D|-y|-b|-o) shift 2 ;;
        -*) shift ;;
        *)
            if [ -z "$filter" ]; then
                filter="$1"
            else
                attrs+=("$1")
            fi
            shift
            ;;
    esac
done

attr_string=""
if [ "${#attrs[@]}" -gt 0 ]; then
    attr_string="${attrs[*]}"
fi

if [ "${NUBUS_FAKE_LDAP_FAIL:-0}" = "1" ]; then
    echo "simulated LDAP failure" >&2
    exit 1
fi

# Record filter and requested attributes for later assertions.
printf '%s\t%s\n' "$filter" "$attr_string" >> "${NUBUS_FAKE_LDAP_LOG:-/dev/null}"

if [ -n "${NUBUS_FAKE_LDAP_SLEEP:-}" ]; then
    exec sleep "$NUBUS_FAKE_LDAP_SLEEP"
fi

if [ -n "${NUBUS_FAKE_LDAP_HANG_ATTR:-}" ] && [[ "$attr_string" == *"$NUBUS_FAKE_LDAP_HANG_ATTR"* ]]; then
    exec sleep "${NUBUS_FAKE_LDAP_HANG_SECONDS:-30}"
fi

users=()
case "$filter" in
    *"(uid=alice)"*) users=(alice) ;;
    *"(uid=carol)"*) users=(carol) ;;
    *"(uid=eve)"*) users=(eve) ;;
    *"memberOf"*) users=(alice carol) ;;
    *"objectClass=posixAccount"*) users=(alice carol eve) ;;
    *) users=(alice carol) ;;
esac

if [[ "$attr_string" == *"jpegPhoto"* ]]; then
    case "$filter" in
        *"(uid=alice)"*)
            if [ -n "${NUBUS_FAKE_B64_ALICE:-}" ]; then
                printf 'jpegPhoto:: %s\n' "$NUBUS_FAKE_B64_ALICE"
            else
                photo="${NUBUS_FAKE_PHOTO_ALICE:-hello world}"
                printf 'jpegPhoto:: %s\n' "$(printf '%s' "$photo" | base64 | tr -d '\n')"
            fi
            ;;
        *"(uid=carol)"*)
            if [ -n "${NUBUS_FAKE_PHOTO_CAROL:-}" ]; then
                photo="$NUBUS_FAKE_PHOTO_CAROL"
                printf 'jpegPhoto:: %s\n' "$(printf '%s' "$photo" | base64 | tr -d '\n')"
            fi
            ;;
        *"(uid=eve)"*)
            photo="${NUBUS_FAKE_PHOTO_EVE:-eve-photo}"
            printf 'jpegPhoto:: %s\n' "$(printf '%s' "$photo" | base64 | tr -d '\n')"
            ;;
        *) : ;;
    esac
    exit 0
fi

for u in "${users[@]}"; do
    case "$u" in
        alice) ts="${NUBUS_FAKE_TS_ALICE:-20261201000000Z}" ;;
        carol) ts="${NUBUS_FAKE_TS_CAROL:-20261201000000Z}" ;;
        eve) ts="${NUBUS_FAKE_TS_EVE:-20261201000000Z}" ;;
    esac
    if [ -n "${NUBUS_FAKE_LDAP_BASE64_UID:-}" ]; then
        printf 'dn: cn=%s,dc=example,dc=test\nuid:: %s\nmodifyTimestamp: %s\n\n' \
            "$u" "$(printf '%s' "$u" | base64 | tr -d '\n')" "$ts"
    else
        printf 'dn: cn=%s,dc=example,dc=test\nuid: %s\nmodifyTimestamp: %s\n\n' "$u" "$u" "$ts"
    fi
done
EOF

cat > "$WORK/bin/id" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-u" ]; then
    case "${2:-}" in
        alice) printf '%s\n' 1001 ;;
        bob) printf '%s\n' 1002 ;;
        carol) printf '%s\n' 1003 ;;
        eve) printf '%s\n' 1004 ;;
        *) exit 1 ;;
    esac
    exit 0
fi
case "${1:-}" in
    alice|bob|carol|eve) exit 0 ;;
    *) exit 1 ;;
esac
EOF

cat > "$WORK/bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF

cat > "$WORK/bin/busctl" <<'EOF'
#!/bin/bash
{
    printf 'BEGIN'
    for arg in "$@"; do
        printf '|%s' "$arg"
    done
    printf '|END\n'
} >> "${NUBUS_FAKE_BUSCTL_LOG:-/dev/null}"

if [ "${NUBUS_FAKE_BUSCTL_FAIL:-0}" = "1" ]; then
    exit 1
fi

if [ -n "${NUBUS_FAKE_BUSCTL_DELETE_EMPTY_ICON:-}" ] && [ -z "${!#}" ]; then
    rm -f "$NUBUS_FAKE_BUSCTL_DELETE_EMPTY_ICON" || true
fi
exit 0
EOF

chmod 755 "$WORK/bin/ldapsearch" "$WORK/bin/id" "$WORK/bin/logger" "$WORK/bin/busctl"

SYNC_EXTRA_ARGS=()
run_sync() {
    local config="${1:-$WORK/etc/simple.conf}"
    shift || true
    env \
        NUBUS_CONFIG_FILE="$config" \
        NUBUS_SSSD_CONF="$WORK/etc/sssd.conf" \
        NUBUS_BIND_PW_FILE="$WORK/etc/machine.secret" \
        NUBUS_ICON_DIR="$WORK/icons" \
        NUBUS_USER_DIR="$WORK/users" \
        NUBUS_HOME_ROOT="$WORK/home" \
        NUBUS_STATE_DIR="$WORK/state" \
        NUBUS_LDAPSEARCH="$WORK/bin/ldapsearch" \
        NUBUS_ID="$WORK/bin/id" \
        NUBUS_LOGGER="$WORK/bin/logger" \
        NUBUS_BUSCTL="$WORK/bin/busctl" \
        NUBUS_BASE64="$(command -v base64)" \
        NUBUS_FAKE_LDAP_LOG="$WORK/ldap.log" \
        NUBUS_FAKE_BUSCTL_LOG="$WORK/busctl.log" \
        "$@" \
        "$ROOT/usr/bin/sync-gdm-avatars-from-nubus" "${SYNC_EXTRA_ARGS[@]}"
}

# The shipped default mode ignores LDAP_USER_FILTER, so the filter must not be
# sent to the LDAP server at all.
: > "$WORK/ldap.log"
run_sync "$ROOT/etc/nubus-gdm-avatars/config.conf"
if grep -Fq 'memberOf=cn=Domain Users' "$WORK/ldap.log"; then
    fail "Domain Users filter was queried in the default ignore-filter mode"
fi

# With filter enforcement enabled, the shipped filter must resolve
# %LDAP_BASE% before it is sent to LDAP.
sed 's/^IGNORE_LDAP_FILTER=.*/IGNORE_LDAP_FILTER="false"/' \
    "$ROOT/etc/nubus-gdm-avatars/config.conf" > "$WORK/etc/shipped-enforce.conf"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/shipped-enforce.conf"
grep -Fq 'memberOf=cn=Domain Users,cn=groups,dc=example,dc=test' "$WORK/ldap.log" || {
    echo "Domain Users filter was not built correctly:" >&2
    cat "$WORK/ldap.log" >&2
    exit 1
}
if grep -Fq '%LDAP_BASE%' "$WORK/ldap.log"; then
    fail "LDAP_BASE placeholder was not replaced"
fi

# First regular sync: alice gets an avatar, carol has no jpegPhoto.
rm -f "$WORK/icons/alice" "$WORK/users/alice" "$WORK/users/bob" "$WORK/state/timestamps"
printf '[User]\nIcon=/old/icon\nLanguage=de_DE.UTF-8\n' > "$WORK/users/carol"
: > "$WORK/ldap.log"
: > "$WORK/busctl.log"
run_sync

[ "$(cat "$WORK/icons/alice")" = "hello world" ] || fail "alice avatar was not written"
[ "$(stat -c %a "$WORK/icons/alice")" = "644" ] || fail "alice avatar has wrong permissions"
grep -q '^Icon=' "$WORK/users/alice" || fail "alice Icon entry is missing"
grep -q '^SystemAccount=false$' "$WORK/users/alice" || fail "alice is not marked as a regular account"
[ "$(stat -c %a "$WORK/users/alice")" = "644" ] || fail "alice profile has wrong permissions"

# bob has a local home directory but is not in LDAP and must remain untouched
# in the default "logged-in users" mode.
[ ! -f "$WORK/users/bob" ] || fail "non-LDAP user bob was touched in logged-in users mode"

grep -q '^Language=de_DE.UTF-8$' "$WORK/users/carol" || fail "carol lost unrelated settings"
grep -q '^SystemAccount=false$' "$WORK/users/carol" || fail "carol is not marked as a regular account"
if grep -q '^Icon=' "$WORK/users/carol"; then
    fail "stale Icon entry for carol was not removed"
fi

[ -f "$WORK/state/timestamps" ] || fail "timestamp state file was not written"
[ "$(stat -c %a "$WORK/state/timestamps")" = "644" ] || fail "timestamp state file has wrong permissions"
grep -Fq "$(printf 'alice\t20261201000000Z\t1')" "$WORK/state/timestamps" || fail "alice timestamp/photo state was not cached"
grep -Fq "$(printf 'carol\t20261201000000Z\t0')" "$WORK/state/timestamps" || fail "carol no-photo state was not cached"

# By default the changed users are refreshed through accounts-daemon;
# carol's removed icon reference is cleared with an empty filename.
grep -Fxq "BEGIN|--system|--timeout=5|call|org.freedesktop.Accounts|/org/freedesktop/Accounts/User1001|org.freedesktop.Accounts.User|SetIconFile|s|$WORK/icons/alice|END" "$WORK/busctl.log" || {
    fail "alice accounts-daemon refresh call was not made"
}
grep -Fxq "BEGIN|--system|--timeout=5|call|org.freedesktop.Accounts|/org/freedesktop/Accounts/User1003|org.freedesktop.Accounts.User|SetIconFile|s||END" "$WORK/busctl.log" || {
    fail "carol accounts-daemon clear call was not made"
}

# An unchanged LDAP object must not trigger another jpegPhoto download.
: > "$WORK/ldap.log"
run_sync
if grep -q $'\tjpegPhoto$' "$WORK/ldap.log"; then
    fail "jpegPhoto was downloaded although the LDAP object did not change"
fi

# A changed modifyTimestamp must trigger a new download and avatar update.
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again"
[ "$(cat "$WORK/icons/alice")" = "hello again" ] || fail "changed avatar was not updated"
grep -q $'\tjpegPhoto$' "$WORK/ldap.log" || fail "jpegPhoto was not downloaded after a change"
grep -Fq "$(printf 'alice\t20261202000000Z\t1')" "$WORK/state/timestamps" || fail "new alice timestamp/photo state was not cached"

# A missing icon file must be restored even if the timestamp is unchanged.
rm -f "$WORK/icons/alice"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again" >/dev/null
[ "$(cat "$WORK/icons/alice" 2>/dev/null)" = "hello again" ] || fail "missing avatar was not restored"
grep -q $'\tjpegPhoto$' "$WORK/ldap.log" || fail "missing avatar did not trigger a download"

# An empty icon file counts as incomplete and must be restored as well.
: > "$WORK/icons/alice"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again" >/dev/null
[ "$(cat "$WORK/icons/alice")" = "hello again" ] || fail "empty avatar file was not restored"
grep -q $'\tjpegPhoto$' "$WORK/ldap.log" || fail "empty avatar file did not trigger a download"

# Missing the Icon= line in the profile must restore the avatar reference.
grep -v '^Icon=' "$WORK/users/alice" > "$WORK/users/alice.tmp"
mv "$WORK/users/alice.tmp" "$WORK/users/alice"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again" >/dev/null
grep -q '^Icon=' "$WORK/users/alice" || fail "missing Icon= entry was not restored"
grep -q $'\tjpegPhoto$' "$WORK/ldap.log" || fail "missing Icon= entry did not trigger a download"

# Legacy two-column state has no photo flag: re-check once and upgrade it.
awk -F '\t' 'BEGIN { OFS = "\t" } $1 == "alice" { print $1, $2; next } { print }' \
    "$WORK/state/timestamps" > "$WORK/state/timestamps.tmp"
mv "$WORK/state/timestamps.tmp" "$WORK/state/timestamps"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again" >/dev/null
grep -q $'\tjpegPhoto$' "$WORK/ldap.log" || fail "legacy state did not trigger a re-check"
grep -Fq "$(printf 'alice\t20261202000000Z\t1')" "$WORK/state/timestamps" || fail "legacy state was not upgraded"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/simple.conf" \
    NUBUS_FAKE_TS_ALICE=20261202000000Z \
    NUBUS_FAKE_PHOTO_ALICE="hello again" >/dev/null
if grep -q $'\tjpegPhoto$' "$WORK/ldap.log"; then
    fail "upgraded state triggered another unnecessary download"
fi

# Non-LDAP users must keep their AccountsService profile and avatar in
# logged-in users mode.
printf '[User]\nIcon=%s/dave\nLanguage=fr_FR.UTF-8\n' "$WORK/icons" > "$WORK/users/dave"
printf 'stale-image' > "$WORK/icons/dave"
printf '[User]\nIcon=/old/bob-icon\nLanguage=es_ES.UTF-8\n' > "$WORK/users/bob"
: > "$WORK/ldap.log"
run_sync
grep -q '^Icon=' "$WORK/users/dave" || fail "non-LDAP user dave lost the Icon entry"
grep -q '^Language=fr_FR.UTF-8$' "$WORK/users/dave" || fail "non-LDAP user dave lost unrelated settings"
[ "$(cat "$WORK/icons/dave")" = "stale-image" ] || fail "non-LDAP user dave's icon file was modified"
grep -q '^Icon=/old/bob-icon$' "$WORK/users/bob" || fail "non-LDAP user bob lost the Icon entry"
grep -q '^Language=es_ES.UTF-8$' "$WORK/users/bob" || fail "non-LDAP user bob lost unrelated settings"

# The default logged-in users mode ignores LDAP_USER_FILTER: carol does not
# match the filter, but must still be synchronized and must not be hidden.
cat > "$WORK/etc/ignore.conf" <<EOF
LDAP_USER_FILTER="(uid=alice)"
ONLY_LOCAL_HOMES="true"
EOF
printf '[User]\nIcon=/old/carol-icon\nLanguage=de_DE.UTF-8\n' > "$WORK/users/carol"
: > "$WORK/ldap.log"
SYNC_EXTRA_ARGS=(--debug)
run_sync "$WORK/etc/ignore.conf" \
    NUBUS_FAKE_TS_CAROL=20261204000000Z \
    NUBUS_FAKE_PHOTO_CAROL="carol photo" > "$WORK/debug-ignore.out"
SYNC_EXTRA_ARGS=()
[ "$(cat "$WORK/icons/carol")" = "carol photo" ] || fail "carol avatar was not synchronized with the filter ignored"
grep -q '^SystemAccount=false$' "$WORK/users/carol" || fail "carol was not marked as a regular account with the filter ignored"
grep -q '^Icon=' "$WORK/users/carol" || fail "carol lost the Icon entry with the filter ignored"
if grep -q '^SystemAccount=true$' "$WORK/users/carol"; then
    fail "carol was hidden although the filter should be ignored"
fi
if grep -q '(uid=alice)' "$WORK/ldap.log"; then
    fail "LDAP_USER_FILTER was queried although it should be ignored"
fi
grep -q 'LDAP_USER_FILTER is ignored' "$WORK/debug-ignore.out" || fail "debug output does not mention the ignored filter"
grep -q 'user carol: checking jpegPhoto' "$WORK/debug-ignore.out" || fail "debug output does not mention carol with the filter ignored"
grep -q 'user carol: avatar updated' "$WORK/debug-ignore.out" || fail "debug output does not report carol's update"
if grep -q 'not allowed by LDAP_USER_FILTER' "$WORK/debug-ignore.out"; then
    fail "debug output still applies the filter in ignore mode"
fi

# With IGNORE_LDAP_FILTER=false, a user who is in LDAP but excluded by the
# filter must be hidden. The config intentionally omits HIDE_FILTERED_USERS to
# verify the default of true.
cat > "$WORK/etc/filtered.conf" <<EOF
LDAP_USER_FILTER="(uid=alice)"
ONLY_LOCAL_HOMES="true"
IGNORE_LDAP_FILTER="false"
EOF
printf '[User]\nIcon=/old/carol-icon\nLanguage=de_DE.UTF-8\n' > "$WORK/users/carol"
: > "$WORK/ldap.log"
run_sync "$WORK/etc/filtered.conf"
grep -q '^SystemAccount=true$' "$WORK/users/carol" || fail "filtered LDAP user was not hidden by default"
if grep -q '^Icon=' "$WORK/users/carol"; then
    fail "filtered LDAP user still has an Icon entry"
fi
grep -q '^Language=de_DE.UTF-8$' "$WORK/users/carol" || fail "filtered LDAP user lost unrelated settings"
grep -q '^Icon=/old/bob-icon$' "$WORK/users/bob" || fail "non-LDAP user bob was touched by the filtered run"

# "All LDAP users" mode additionally processes local non-LDAP accounts and
# cleans up their stale icon references.
cat > "$WORK/etc/all.conf" <<EOF
LDAP_USER_FILTER="(uid=alice)"
IGNORE_LDAP_FILTER="true"
HIDE_FILTERED_USERS="true"
ONLY_LOCAL_HOMES="false"
EOF
run_sync "$WORK/etc/all.conf"
grep -q '^SystemAccount=true$' "$WORK/users/bob" || fail "non-LDAP local user was not hidden in all-LDAP mode"
if grep -q '^Icon=' "$WORK/users/dave"; then
    fail "stale icon reference for non-LDAP user was not removed in all-LDAP mode"
fi
grep -q '^Language=fr_FR.UTF-8$' "$WORK/users/dave" || fail "non-LDAP user dave lost unrelated settings"

# HIDE_FILTERED_USERS=false must not hide filtered local accounts, but their
# stale icon reference may still be cleaned up.
cat > "$WORK/etc/all-nohide.conf" <<EOF
LDAP_USER_FILTER="(uid=alice)"
IGNORE_LDAP_FILTER="true"
HIDE_FILTERED_USERS="false"
ONLY_LOCAL_HOMES="false"
EOF
printf '[User]\nIcon=%s/bob\nLanguage=es_ES.UTF-8\n' "$WORK/icons" > "$WORK/users/bob"
printf 'bob-image' > "$WORK/icons/bob"
run_sync "$WORK/etc/all-nohide.conf"
if grep -q '^SystemAccount=true$' "$WORK/users/bob"; then
    fail "filtered user was hidden with HIDE_FILTERED_USERS=false"
fi
grep -q '^Language=es_ES.UTF-8$' "$WORK/users/bob" || fail "filtered user lost unrelated settings"
[ "$(cat "$WORK/icons/bob")" = "bob-image" ] || fail "icon file was modified with HIDE_FILTERED_USERS=false"

# Debug mode reports checked and updated users on stdout.
: > "$WORK/ldap.log"
SYNC_EXTRA_ARGS=(--debug)
run_sync "$WORK/etc/filtered.conf" \
    NUBUS_FAKE_TS_ALICE=20261203000000Z \
    NUBUS_FAKE_PHOTO_ALICE="debug photo" > "$WORK/debug.out"
SYNC_EXTRA_ARGS=()
grep -q 'user alice: checking jpegPhoto' "$WORK/debug.out" || fail "debug output does not mention the checked user"
grep -q 'user alice: avatar updated' "$WORK/debug.out" || fail "debug output does not mention the updated user"
grep -q 'user carol: not allowed by LDAP_USER_FILTER, hiding from GDM' "$WORK/debug.out" || {
    fail "debug output does not mention the filtered user"
}

# On the next debug run the unchanged user is reported as skipped.
: > "$WORK/ldap.log"
SYNC_EXTRA_ARGS=(--debug)
run_sync "$WORK/etc/filtered.conf" NUBUS_FAKE_TS_ALICE=20261203000000Z > "$WORK/debug-unchanged.out"
SYNC_EXTRA_ARGS=()
grep -q 'user alice: jpegPhoto unchanged' "$WORK/debug-unchanged.out" || {
    fail "debug output does not report an unchanged user"
}
if grep -q $'\tjpegPhoto$' "$WORK/ldap.log"; then
    fail "debug run downloaded jpegPhoto for an unchanged user"
fi

# A failed jpegPhoto decode must leave the existing profile and icon intact,
# clean up its temporary file, and not cache the failed timestamp.
cp "$WORK/users/alice" "$WORK/alice.profile.good"
cp "$WORK/icons/alice" "$WORK/alice.icon.good"
SYNC_EXTRA_ARGS=(--debug)
if run_sync "$WORK/etc/filtered.conf" \
    NUBUS_FAKE_TS_ALICE=20261205000000Z \
    NUBUS_FAKE_B64_ALICE='!!!notbase64' > "$WORK/decode-fail.out" 2>&1; then
    fail "invalid jpegPhoto did not cause a non-zero exit"
fi
SYNC_EXTRA_ARGS=()
cmp -s "$WORK/users/alice" "$WORK/alice.profile.good" || fail "failed jpegPhoto decode modified the profile"
cmp -s "$WORK/icons/alice" "$WORK/alice.icon.good" || fail "failed jpegPhoto decode modified the icon"
if find "$WORK/icons" "$WORK/users" -maxdepth 1 -name '.alice.*' | grep -q .; then
    fail "temporary files were left behind after a failed decode"
fi
grep -q 'Could not decode jpegPhoto for alice' "$WORK/decode-fail.out" || fail "decode failure was not reported"
if grep -Fq '20261205000000Z' "$WORK/state/timestamps"; then
    fail "failed decode cached the timestamp"
fi

# Failures while creating, chmod-ing, or installing temp files must be
# detected, leave existing files alone, and clean up temporary files.
mkdir -p "$WORK/failchmod" "$WORK/failmv" "$WORK/failgrep"
REAL_CHMOD=$(command -v chmod)
REAL_MV=$(command -v mv)
REAL_GREP=$(command -v grep)

cat > "$WORK/failchmod/chmod" <<EOF
#!/bin/bash
for arg in "\$@"; do
    if [ -n "\${NUBUS_TEST_FAIL_CHMOD_PREFIX:-}" ]; then
        case "\$arg" in
            "\$NUBUS_TEST_FAIL_CHMOD_PREFIX"*) exit 1 ;;
        esac
    fi
done
exec "$REAL_CHMOD" "\$@"
EOF

cat > "$WORK/failmv/mv" <<EOF
#!/bin/bash
for arg in "\$@"; do
    if [ -n "\${NUBUS_TEST_FAIL_MV_TARGET:-}" ] && [ "\$arg" = "\$NUBUS_TEST_FAIL_MV_TARGET" ]; then
        exit 1
    fi
done
exec "$REAL_MV" "\$@"
EOF

cat > "$WORK/failgrep/grep" <<EOF
#!/bin/bash
for arg in "\$@"; do
    if [ -n "\${NUBUS_TEST_GREP_FAIL_FILE:-}" ] && [ "\$arg" = "\$NUBUS_TEST_GREP_FAIL_FILE" ]; then
        exit 2
    fi
done
exec "$REAL_GREP" "\$@"
EOF
chmod +x "$WORK/failchmod/chmod" "$WORK/failmv/mv" "$WORK/failgrep/grep"

SYNC_EXTRA_ARGS=(--debug)
if run_sync "$WORK/etc/filtered.conf" \
    PATH="$WORK/failchmod:$PATH" \
    NUBUS_TEST_FAIL_CHMOD_PREFIX="$WORK/icons" \
    NUBUS_FAKE_TS_ALICE=20261206000000Z \
    NUBUS_FAKE_PHOTO_ALICE="chmod replacement" > "$WORK/chmod-icon-fail.out" 2>&1; then
    fail "chmod failure for an icon did not cause a non-zero exit"
fi
cmp -s "$WORK/icons/alice" "$WORK/alice.icon.good" || fail "chmod failure replaced the icon"
cmp -s "$WORK/users/alice" "$WORK/alice.profile.good" || fail "icon chmod failure modified the profile"
if find "$WORK/icons" -maxdepth 1 -name '.alice.*' | grep -q .; then
    fail "chmod failure left a temporary icon behind"
fi
grep -q 'Could not set permissions on icon for alice' "$WORK/chmod-icon-fail.out" || fail "icon chmod failure was not reported"
if grep -Fq '20261206000000Z' "$WORK/state/timestamps"; then
    fail "icon chmod failure cached the timestamp"
fi

if run_sync "$WORK/etc/filtered.conf" \
    PATH="$WORK/failmv:$PATH" \
    NUBUS_TEST_FAIL_MV_TARGET="$WORK/icons/alice" \
    NUBUS_FAKE_TS_ALICE=20261207000000Z \
    NUBUS_FAKE_PHOTO_ALICE="mv replacement" > "$WORK/mv-icon-fail.out" 2>&1; then
    fail "mv failure for an icon did not cause a non-zero exit"
fi
cmp -s "$WORK/icons/alice" "$WORK/alice.icon.good" || fail "mv failure replaced the icon"
cmp -s "$WORK/users/alice" "$WORK/alice.profile.good" || fail "icon mv failure modified the profile"
if find "$WORK/icons" -maxdepth 1 -name '.alice.*' | grep -q .; then
    fail "mv failure left a temporary icon behind"
fi
grep -q 'Could not install icon for alice' "$WORK/mv-icon-fail.out" || fail "icon mv failure was not reported"
if grep -Fq '20261207000000Z' "$WORK/state/timestamps"; then
    fail "icon mv failure cached the timestamp"
fi

if run_sync "$WORK/etc/filtered.conf" \
    PATH="$WORK/failchmod:$PATH" \
    NUBUS_TEST_FAIL_CHMOD_PREFIX="$WORK/users" \
    NUBUS_FAKE_TS_ALICE=20261208000000Z \
    NUBUS_FAKE_PHOTO_ALICE="profile chmod replacement" > "$WORK/chmod-profile-fail.out" 2>&1; then
    fail "chmod failure for a profile did not cause a non-zero exit"
fi
cmp -s "$WORK/users/alice" "$WORK/alice.profile.good" || fail "profile chmod failure changed the profile"
if find "$WORK/users" -maxdepth 1 -name '.alice.*' | grep -q .; then
    fail "profile chmod failure left a temporary profile behind"
fi
grep -q 'Could not write AccountsService entry for alice' "$WORK/chmod-profile-fail.out" || fail "profile chmod failure was not reported"
if grep -Fq '20261208000000Z' "$WORK/state/timestamps"; then
    fail "profile chmod failure cached the timestamp"
fi

# A failing chmod during stale-icon cleanup must also be reported.
printf '[User]\nIcon=%s/eve\nLanguage=de_DE.UTF-8\n' "$WORK/icons" > "$WORK/users/eve"
cp "$WORK/users/eve" "$WORK/eve.profile.good"
if run_sync "$WORK/etc/filtered.conf" \
    PATH="$WORK/failchmod:$PATH" \
    NUBUS_TEST_FAIL_CHMOD_PREFIX="$WORK/users" \
    NUBUS_FAKE_TS_ALICE=20261201000000Z > "$WORK/chmod-remove-fail.out" 2>&1; then
    fail "chmod failure during stale-icon removal did not cause a non-zero exit"
fi
cmp -s "$WORK/users/eve" "$WORK/eve.profile.good" || fail "failed stale-icon removal changed the profile"
if find "$WORK/users" -maxdepth 1 -name '.eve.*' | grep -q .; then
    fail "failed stale-icon removal left a temporary profile behind"
fi
grep -q 'Could not remove Icon entry for eve' "$WORK/chmod-remove-fail.out" || fail "stale-icon removal failure was not reported"

# A profile read error during stale-icon cleanup must not be silently ignored.
printf '[User]\nIcon=%s/eve\nLanguage=de_DE.UTF-8\n' "$WORK/icons" > "$WORK/users/eve"
cp "$WORK/users/eve" "$WORK/eve.profile.good"
if run_sync "$WORK/etc/all.conf" \
    PATH="$WORK/failgrep:$PATH" \
    NUBUS_TEST_GREP_FAIL_FILE="$WORK/users/eve" > "$WORK/grep-cleanup-fail.out" 2>&1; then
    fail "profile read error during cleanup did not cause a non-zero exit"
fi
cmp -s "$WORK/users/eve" "$WORK/eve.profile.good" || fail "unreadable profile was modified during cleanup"
grep -q 'Could not read AccountsService entry for eve (grep exit 2)' "$WORK/grep-cleanup-fail.out" || {
    fail "profile read error during cleanup was not reported"
}

# Unsupported base64-encoded UID LDIF or parser failures must abort the run
# instead of silently treating the result as an empty user list.
if run_sync "$WORK/etc/simple.conf" NUBUS_FAKE_LDAP_BASE64_UID=1 > "$WORK/parse-all-fail.out" 2>&1; then
    fail "base64 UID in the all-users query did not cause a non-zero exit"
fi
grep -q 'Could not parse LDAP query results for all users' "$WORK/parse-all-fail.out" || fail "all-users parse failure was not reported"
if run_sync "$WORK/etc/filtered.conf" NUBUS_FAKE_LDAP_BASE64_UID=1 > "$WORK/parse-allowed-fail.out" 2>&1; then
    fail "base64 UID in the filtered-user query did not cause a non-zero exit"
fi
grep -q 'Could not parse LDAP user query results' "$WORK/parse-allowed-fail.out" || fail "filtered-user parse failure was not reported"
SYNC_EXTRA_ARGS=()

# LDAP failure must cause a non-zero exit status.
if run_sync "$WORK/etc/simple.conf" NUBUS_FAKE_LDAP_FAIL=1; then
    fail "LDAP failure did not cause a non-zero exit"
fi

# An unreachable or hanging LDAP server must be aborted after LDAP_TIMEOUT
# instead of blocking the caller indefinitely.
cat > "$WORK/etc/timeout.conf" <<EOF
LDAP_TIMEOUT="1"
DEBUG="true"
EOF
start=$(date +%s)
if run_sync "$WORK/etc/timeout.conf" NUBUS_FAKE_LDAP_SLEEP=30 > "$WORK/timeout.out" 2>&1; then
    fail "LDAP timeout did not cause a non-zero exit"
fi
end=$(date +%s)
[ $((end - start)) -lt 5 ] || fail "LDAP timeout took too long to abort"
grep -q 'timed out after 1s' "$WORK/timeout.out" || fail "LDAP timeout was not reported"

# A mid-run LDAP failure must abort the remaining users instead of waiting
# LDAP_TIMEOUT again for every account.
rm -f "$WORK/state/timestamps"
: > "$WORK/ldap.log"
start=$(date +%s)
if run_sync "$WORK/etc/timeout.conf" NUBUS_FAKE_LDAP_HANG_ATTR=jpegPhoto > "$WORK/timeout-user.out" 2>&1; then
    fail "LDAP timeout during a user query did not cause a non-zero exit"
fi
end=$(date +%s)
[ $((end - start)) -lt 5 ] || fail "LDAP user timeout did not abort promptly"
[ "$(grep -c $'\tjpegPhoto$' "$WORK/ldap.log" || true)" -eq 1 ] || {
    fail "LDAP failure did not stop the remaining user queries"
}
grep -q 'jpegPhoto query for alice timed out after 1s' "$WORK/timeout-user.out" || {
    fail "user LDAP timeout was not reported"
}

# Interactive login must not wait for LDAP: PAM starts the systemd service
# asynchronously.
grep -Fq '/usr/bin/systemctl --no-block --quiet start nubus-gdm-avatars.service' \
    "$ROOT/usr/share/pam-configs/nubus-gdm-avatars" || {
    fail "PAM profile runs the LDAP sync synchronously"
}

# AccountsService refresh: disabling, failure handling and icon preservation.
cat > "$WORK/etc/refresh.conf" <<EOF
ONLY_LOCAL_HOMES="true"
HIDE_FILTERED_USERS="true"
EOF
cat > "$WORK/etc/refresh-disabled.conf" <<EOF
ONLY_LOCAL_HOMES="true"
HIDE_FILTERED_USERS="true"
ACCOUNTS_DAEMON_REFRESH="false"
EOF

# Establish a known photo state for alice and carol.
rm -f "$WORK/state/timestamps"
run_sync "$WORK/etc/refresh.conf" \
    NUBUS_FAKE_TS_ALICE=20261220000000Z \
    NUBUS_FAKE_PHOTO_ALICE="refresh alice" \
    NUBUS_FAKE_TS_CAROL=20261220000000Z \
    NUBUS_FAKE_PHOTO_CAROL="refresh carol" >/dev/null
[ "$(cat "$WORK/icons/carol")" = "refresh carol" ] || fail "refresh setup did not write carol icon"

# Disabling ACCOUNTS_DAEMON_REFRESH skips all SetIconFile calls but still
# updates profiles and icons.
: > "$WORK/busctl.log"
run_sync "$WORK/etc/refresh-disabled.conf" \
    NUBUS_FAKE_TS_ALICE=20261221000000Z \
    NUBUS_FAKE_PHOTO_ALICE="disabled alice" \
    NUBUS_FAKE_TS_CAROL=20261221000000Z \
    NUBUS_FAKE_PHOTO_CAROL="disabled carol" >/dev/null
[ "$(cat "$WORK/icons/alice")" = "disabled alice" ] || fail "disabled refresh did not update alice avatar"
[ "$(cat "$WORK/icons/carol")" = "disabled carol" ] || fail "disabled refresh did not update carol avatar"
[ ! -s "$WORK/busctl.log" ] || fail "SetIconFile was called with ACCOUNTS_DAEMON_REFRESH=false"

# A failing SetIconFile call is a warning, not a sync failure, and files are
# still updated.
: > "$WORK/busctl.log"
run_sync "$WORK/etc/refresh.conf" \
    NUBUS_FAKE_TS_ALICE=20261222000000Z \
    NUBUS_FAKE_PHOTO_ALICE="failed refresh alice" \
    NUBUS_FAKE_TS_CAROL=20261222000000Z \
    NUBUS_FAKE_PHOTO_CAROL="failed refresh carol" \
    NUBUS_FAKE_BUSCTL_FAIL=1 \
    NUBUS_DEBUG=true > "$WORK/refresh-fail.out" 2>&1 || {
    fail "accounts-daemon refresh failure caused a non-zero exit"
}
[ "$(cat "$WORK/icons/alice")" = "failed refresh alice" ] || fail "refresh failure prevented alice update"
[ "$(cat "$WORK/icons/carol")" = "failed refresh carol" ] || fail "refresh failure prevented carol update"
grep -q 'warning: Could not refresh accounts-daemon for alice (SetIconFile failed)' "$WORK/refresh-fail.out" || {
    fail "accounts-daemon refresh failure was not reported"
}

# Clearing the AccountsService icon must not delete the stored image file,
# even though SetIconFile("") removes $ICON_DIR/<user>.
: > "$WORK/busctl.log"
run_sync "$WORK/etc/refresh.conf" \
    NUBUS_FAKE_TS_ALICE=20261222000000Z \
    NUBUS_FAKE_TS_CAROL=20261223000000Z \
    NUBUS_FAKE_PHOTO_CAROL= \
    NUBUS_FAKE_BUSCTL_DELETE_EMPTY_ICON="$WORK/icons/carol" >/dev/null
[ "$(cat "$WORK/icons/carol")" = "failed refresh carol" ] || {
    fail "icon file was not restored after clearing the AccountsService icon"
}
grep -Fxq "BEGIN|--system|--timeout=5|call|org.freedesktop.Accounts|/org/freedesktop/Accounts/User1003|org.freedesktop.Accounts.User|SetIconFile|s||END" "$WORK/busctl.log" || {
    fail "clear refresh call for carol was not recorded"
}
if grep -q '^Icon=' "$WORK/users/carol"; then
    fail "carol Icon entry remained after no-photo refresh"
fi
if find "$WORK/icons" -maxdepth 1 -name '.carol.*' | grep -q .; then
    fail "icon refresh left a temporary backup behind"
fi

# Filter-based stale-icon cleanup also refreshes the daemon and preserves the
# image file.
printf '[User]\nIcon=%s/eve\nLanguage=de_DE.UTF-8\n' "$WORK/icons" > "$WORK/users/eve"
printf 'eve image' > "$WORK/icons/eve"
: > "$WORK/busctl.log"
run_sync "$WORK/etc/filtered.conf"
if grep -q '^Icon=' "$WORK/users/eve"; then
    fail "stale Icon entry for eve was not removed"
fi
[ "$(cat "$WORK/icons/eve")" = "eve image" ] || fail "stale icon cleanup deleted eve's image"
grep -Fxq "BEGIN|--system|--timeout=5|call|org.freedesktop.Accounts|/org/freedesktop/Accounts/User1004|org.freedesktop.Accounts.User|SetIconFile|s||END" "$WORK/busctl.log" || {
    fail "stale-icon cleanup did not refresh accounts-daemon for eve"
}

mv "$WORK/etc/sssd.conf" "$WORK/etc/sssd.conf.bak"
if run_sync; then
    fail "missing sssd.conf did not cause a non-zero exit"
fi
mv "$WORK/etc/sssd.conf.bak" "$WORK/etc/sssd.conf"

echo "All tests passed."
