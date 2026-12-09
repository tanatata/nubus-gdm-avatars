#!/bin/bash
# SPDX-FileCopyrightText: 2026 tanatata
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/nubus-tests.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK"/{etc,icons,users,bin} "$WORK/home"/{alice,bob,carol}

cat > "$WORK/etc/config.conf" <<EOF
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
attribute=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -x|-LLL) shift ;;
        -H|-D|-y|-b) shift 2 ;;
        -*) shift ;;
        *)
            if [ -z "$filter" ]; then
                filter="$1"
            else
                attribute="$1"
            fi
            shift
            ;;
    esac
done

if [ "${NUBUS_FAKE_LDAP_FAIL:-0}" = "1" ]; then
    echo "simulated LDAP failure" >&2
    exit 1
fi

# Filter fuer spaetere Pruefungen mitschreiben
printf '%s\n' "$filter" >> "${NUBUS_FAKE_LDAP_FILTER_LOG:-/dev/null}"

case "$attribute" in
    uid)
        printf 'dn: cn=alice,dc=example,dc=test\nuid: alice\n\n'
        printf 'dn: cn=carol,dc=example,dc=test\nuid: carol\n\n'
        ;;
    jpegPhoto)
        case "$filter" in
            *alice*) printf 'jpegPhoto:: aGVsbG8gd29ybGQ=\n' ;;
            *) : ;;
        esac
        ;;
esac
EOF

cat > "$WORK/bin/id" <<'EOF'
#!/bin/sh
case "${1:-}" in
    alice|bob|carol) exit 0 ;;
    *) exit 1 ;;
esac
EOF

cat > "$WORK/bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF

chmod 755 "$WORK/bin/ldapsearch" "$WORK/bin/id" "$WORK/bin/logger"

printf '[User]\nIcon=/old/icon\nLanguage=de_DE.UTF-8\n' > "$WORK/users/carol"

run_sync() {
    env \
        NUBUS_CONFIG_FILE="${1:-$WORK/etc/config.conf}" \
        NUBUS_SSSD_CONF="$WORK/etc/sssd.conf" \
        NUBUS_BIND_PW_FILE="$WORK/etc/machine.secret" \
        NUBUS_ICON_DIR="$WORK/icons" \
        NUBUS_USER_DIR="$WORK/users" \
        NUBUS_HOME_ROOT="$WORK/home" \
        NUBUS_LDAPSEARCH="$WORK/bin/ldapsearch" \
        NUBUS_ID="$WORK/bin/id" \
        NUBUS_LOGGER="$WORK/bin/logger" \
        NUBUS_BASE64="$(command -v base64)" \
        NUBUS_FAKE_LDAP_FILTER_LOG="$WORK/filter.log" \
        "$ROOT/usr/bin/sync-gdm-avatars-from-nubus"
}

run_sync

# Standardfilter aus der ausgelieferten Konfiguration: Mitglieder von
# "Domain Users" mit aufgeloestem %LDAP_BASE%-Platzhalter.
: > "$WORK/filter.log"
run_sync "$ROOT/etc/nubus-gdm-avatars/config.conf"
if ! grep -Fq 'memberOf=cn=Domain Users,cn=groups,dc=example,dc=test' "$WORK/filter.log"; then
    echo "Domain-Users-Filter wurde nicht korrekt aufgebaut:" >&2
    cat "$WORK/filter.log" >&2
    exit 1
fi
if grep -Fq '%LDAP_BASE%' "$WORK/filter.log"; then
    echo "LDAP_BASE-Platzhalter wurde nicht ersetzt" >&2
    exit 1
fi

# Zurueck auf die einfache Testkonfiguration fuer die restlichen Pruefungen.
run_sync

[ "$(cat "$WORK/icons/alice")" = "hello world" ]
[ "$(stat -c %a "$WORK/icons/alice")" = "644" ]
grep -q '^Icon=' "$WORK/users/alice"
grep -q '^SystemAccount=false$' "$WORK/users/alice"
[ "$(stat -c %a "$WORK/users/alice")" = "644" ]

grep -q '^SystemAccount=true$' "$WORK/users/bob"
if grep -q '^Icon=' "$WORK/users/bob"; then
    echo "filtered user unexpectedly has an Icon entry" >&2
    exit 1
fi

grep -q '^Language=de_DE.UTF-8$' "$WORK/users/carol"
grep -q '^SystemAccount=false$' "$WORK/users/carol"
if grep -q '^Icon=' "$WORK/users/carol"; then
    echo "stale Icon entry was not removed" >&2
    exit 1
fi

# Benutzer, der nicht mehr im LDAP ist (kein Home, id schlaegt fehl): nur das
# Profilbild aus dem Login-Eintrag entfernen, keine Dateien loeschen.
printf '[User]\nIcon=%s/dave\nLanguage=fr_FR.UTF-8\n' "$WORK/icons" > "$WORK/users/dave"
printf 'stale-image' > "$WORK/icons/dave"

run_sync

[ -f "$WORK/users/dave" ] || { echo "user config for removed user was deleted" >&2; exit 1; }
grep -q '^Language=fr_FR.UTF-8$' "$WORK/users/dave" || { echo "unrelated settings were lost" >&2; exit 1; }
if grep -q '^Icon=' "$WORK/users/dave"; then
    echo "avatar of removed LDAP user is still referenced" >&2
    exit 1
fi
[ -f "$WORK/icons/dave" ] || { echo "icon file of removed user was deleted" >&2; exit 1; }
[ "$(cat "$WORK/icons/dave")" = "stale-image" ] || { echo "icon file was modified" >&2; exit 1; }

# Modus "alle LDAP-Benutzer": lokal angemeldete Konten, die nicht dem Filter
# entsprechen, muessen trotzdem aktualisiert (ausgeblendet) werden.
cat > "$WORK/etc/config-all.conf" <<EOF
LDAP_USER_FILTER="(objectClass=posixAccount)"
HIDE_FILTERED_USERS="true"
ONLY_LOCAL_HOMES="false"
EOF
rm -f "$WORK/users/bob"
run_sync "$WORK/etc/config-all.conf"
grep -q '^SystemAccount=true$' "$WORK/users/bob" || {
    echo "filtered logged-in user was not hidden in all-users mode" >&2
    exit 1
}
grep -q '^SystemAccount=false$' "$WORK/users/alice" || {
    echo "allowed user was not updated in all-users mode" >&2
    exit 1
}

if NUBUS_FAKE_LDAP_FAIL=1 run_sync; then
    echo "LDAP failure did not cause a non-zero exit" >&2
    exit 1
fi

mv "$WORK/etc/sssd.conf" "$WORK/etc/sssd.conf.bak"
if run_sync; then
    echo "missing sssd.conf did not cause a non-zero exit" >&2
    exit 1
fi
mv "$WORK/etc/sssd.conf.bak" "$WORK/etc/sssd.conf"

echo "All tests passed."
