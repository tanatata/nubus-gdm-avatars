<!--
SPDX-FileCopyrightText: 2026 tanatata
SPDX-License-Identifier: GPL-2.0-or-later
-->
# nubus-gdm-avatars

> [!WARNING]
> **Maintenance notice:** This is a private side project and is not maintained.
> There is no support, no guarantee of bug fixes or updates. Use at your own
> risk, especially in production environments.

> [!NOTE]
> **AI experiment:** Part of this project is an experiment with AI-generated
> implementations. Code, documentation and tests may have been produced with
> AI assistance and should be independently reviewed before production use.

Synchronizes LDAP profile pictures (`jpegPhoto`) from Univention Nubus into the
Ubuntu AccountsService (for Ubuntu 26.04 Desktop / GDM3). By default it
synchronizes every account that has logged in before, and it can filter
unwanted accounts (such as machine accounts ending in `$`) from the login list.

## Components

- `/usr/bin/sync-gdm-avatars-from-nubus`: synchronization script
- `/etc/nubus-gdm-avatars/config.conf`: LDAP filter and sync configuration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: enables the user list in GDM3
- `/usr/share/pam-configs/nubus-gdm-avatars`: starts the sync service
  asynchronously at login without delaying the session
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: automated sync
- `/var/lib/nubus-gdm-avatars/timestamps`: cache of the last synchronized
  LDAP `modifyTimestamp` and whether a photo was present per user (created
  at runtime)

## Integration with univention-domain-join

The package relies on the SSSD and LDAP configuration set up automatically by
the `univention-domain-join` package (`/etc/sssd/sssd.conf` and
`/etc/machine.secret`), avoiding the need for any separate or duplicate LDAP
configuration.

## How it works

The sync runs:

- once during package installation,
- one minute after each boot and hourly via a systemd timer,
- additionally at every interactive PAM login. The PAM profile asks systemd to
  start the sync service asynchronously (`systemctl --no-block`), so the login
  itself does not wait for the LDAP query or avatar download.

Every LDAP query is bounded by `LDAP_TIMEOUT` seconds (default `5`) using both
`ldapsearch`'s network timeout and an outer process timeout. If the LDAP server
is unavailable — for example when the desktop has no access to the corporate
network — the run aborts promptly instead of hanging. An initial query failure
exits before changing any profile; if a per-user `jpegPhoto` query fails, the
remaining users and filter-based cleanup are skipped for that run. The timer
and package installation runs are therefore bounded as well, while existing
AccountsService profiles and icons remain untouched on failure.

The script reads `ldap_uri`, `ldap_search_base` and `ldap_default_bind_dn` from
`/etc/sssd/sssd.conf` and binds with the password from `/etc/machine.secret`.
Depending on the mode, it selects either every logged-in account (default) or
the accounts matching `LDAP_USER_FILTER`, loads their `jpegPhoto` and writes:

- the image to `/var/lib/AccountsService/icons/<user>`,
- `Icon=...` and `SystemAccount=false` to
  `/var/lib/AccountsService/users/<user>`.

After updating a profile or icon, the script notifies a running accounts-daemon
by calling `org.freedesktop.Accounts.User.SetIconFile` on the system D-Bus
(via `busctl`, addressed as `/org/freedesktop/Accounts/User<UID>`). The daemon
updates its cached icon state and emits `User.Changed`, so a running GDM login
screen refreshes the avatar without restarting accounts-daemon or GDM. The
package service runs as root, satisfying the
`org.freedesktop.accounts.user-administration` polkit authorization. Removing
an icon sends an empty filename to clear the daemon state while the script
preserves the stored image file. This refresh is enabled by default and can be
disabled with `ACCOUNTS_DAEMON_REFRESH="false"`; it is best-effort, so a missing
daemon, missing system bus, or failed `SetIconFile` call logs a warning without
failing the run and the files remain authoritative for the next daemon start.
Because `SystemAccount` is read-only in AccountsService 23.13.9 on Ubuntu
26.04, filter-based hiding and unhiding is not updated live by this call;
`SystemAccount=` changes take effect after accounts-daemon is restarted or
reloaded (for example at the next boot).

The script stores each user's LDAP `modifyTimestamp` and whether a photo was
present in `/var/lib/nubus-gdm-avatars/timestamps` (one
`uid<TAB>modifyTimestamp<TAB>has_photo` line per user). On subsequent runs,
`jpegPhoto` is only downloaded when the LDAP object has a different
modification timestamp or the AccountsService entry is missing or incomplete:
for a cached photo, an empty icon file or a missing `Icon=` entry in the
profile also triggers a repair. This keeps the hourly synchronization cheap
even in larger environments. State written by older versions without the
photo flag is re-checked once and upgraded. If the LDAP server does not
provide `modifyTimestamp`, the avatar is downloaded on every run. Failed icon
writes or decodes leave the existing profile and icon untouched and are
retried later.

When `LDAP_USER_FILTER` is enforced (`IGNORE_LDAP_FILTER="false"` or
`ONLY_LOCAL_HOMES="false"`), users that do not match the filter are hidden from
GDM with `SystemAccount=true` (see `HIDE_FILTERED_USERS`), and LDAP accounts
that no longer match the filter no longer show a profile picture: the `Icon=`
entry is removed from the AccountsService profile.

In the default mode the filter is ignored, so this filter-based hiding and icon
removal does not happen. **No files are deleted** in any mode — neither the
profile below `/var/lib/AccountsService/users/` nor the image below
`/var/lib/AccountsService/icons/`; GDM simply falls back to the default
picture if an `Icon=` entry is removed. If such an account is added again
later, the stored image is immediately available again. Local accounts that
are absent from LDAP are never modified.

The dconf entry `disable-user-list=false` is compiled into the GDM database
with `dconf update` on installation and removal. The PAM profile is enabled via
`pam-auth-update` and can be disabled there if needed.

## Configuration and filtering

The configuration file is located at `/etc/nubus-gdm-avatars/config.conf`.
Files below `/etc` are automatically registered as Debian configuration files
by debhelper, so custom changes are preserved across package upgrades.

- `LDAP_USER_FILTER`: LDAP filter selecting the users to synchronize and
  display when the filter is enforced. By default, members of the "Domain
  Users" group (using the `memberOf` LDAP attribute) are selected, excluding
  machine accounts (`$`) and system accounts. In the default logged-in users
  mode the filter is ignored unless `IGNORE_LDAP_FILTER="false"` is set. The
  `%LDAP_BASE%` placeholder is replaced at runtime with the LDAP search base
  from `/etc/sssd/sssd.conf`:
  `LDAP_USER_FILTER="(&(objectClass=posixAccount)(uid=*)(memberOf=cn=Domain Users,cn=groups,%LDAP_BASE%)(!(uid=*$))(!(uid=nobody))(!(uid=Administrator)))"`
- `IGNORE_LDAP_FILTER`: `true` (default) ignores `LDAP_USER_FILTER` in
  logged-in users mode, so every account with a local home directory is
  synchronized if it exists in LDAP. Has no effect in "all LDAP users" mode.
- `HIDE_FILTERED_USERS`: `true` (default) sets `SystemAccount=true` for
  filtered local accounts. Only effective when the filter is enforced.
- `ONLY_LOCAL_HOMES`: selects the synchronization mode (see below).
- `LDAP_TIMEOUT`: maximum time in seconds for each LDAP query (default `5`).
  Increase it for a very large or slow directory.
- `ACCOUNTS_DAEMON_REFRESH`: `true` (default) calls `SetIconFile` on a running
  accounts-daemon after profile or icon changes so GDM updates live. Set to
  `false` to disable the D-Bus refresh call.
- `DEBUG`: `true` prints per-user progress to stdout. It is mainly intended for
  manual runs and can also be enabled with `--debug` (see below).

### Synchronization modes

- **`ONLY_LOCAL_HOMES="true"` + `IGNORE_LDAP_FILTER="true"` (default,
  "logged-in users, filter ignored"):** All accounts that already have a home
  directory below `/home` — i.e. users who have logged in at least once — are
  processed, regardless of group membership or `LDAP_USER_FILTER`. Accounts
  that are not present in LDAP at all are left completely untouched: their
  AccountsService profile, `Icon=` entry and avatar file are neither changed
  nor removed.
- **`ONLY_LOCAL_HOMES="true"` + `IGNORE_LDAP_FILTER="false"` ("logged-in
  users, filtered"):** Only logged-in accounts matching `LDAP_USER_FILTER` are
  synchronized. Logged-in accounts that are in LDAP but do not match the filter
  are hidden according to `HIDE_FILTERED_USERS` and their `Icon=` entry is
  removed. Non-LDAP accounts remain untouched.
- **`ONLY_LOCAL_HOMES="false"` ("all LDAP users" mode):** All allowed LDAP
  accounts are processed. In addition, locally logged-in accounts are processed
  as well, including accounts that do not match the filter. `LDAP_USER_FILTER`
  always applies in this mode; `IGNORE_LDAP_FILTER` has no effect here.

## Verifying

```bash
systemctl status nubus-gdm-avatars.timer
systemctl list-timers nubus-gdm-avatars.timer
journalctl -u nubus-gdm-avatars.service -n 50

ls -l /var/lib/AccountsService/icons/
grep -H '^\(Icon\|SystemAccount\)=' /var/lib/AccountsService/users/*

grep disable-user-list /etc/dconf/db/gdm.d/99-nubus-gdm-avatars
sudo dconf update
```

The actual result is visible on the GDM login screen: user list visible,
profile pictures present and no machine accounts (`...$`).

For LDAP problems, the query can be reproduced manually:

```bash
sudo ldapsearch -x -LLL \
  -H "$(grep -m1 -E '^[[:space:]]*ldap_uri[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  -D "$(grep -m1 -E '^[[:space:]]*ldap_default_bind_dn[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  -y /etc/machine.secret \
  -o nettimeout=5 \
  -b "$(grep -m1 -E '^[[:space:]]*ldap_search_base[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  '(objectClass=posixAccount)' uid
```

If the UCS environment requires StartTLS, add `-Z` to the `ldapsearch`
invocation.

## Debugging a manual run

Run the synchronization script manually with `--debug` (or set `DEBUG="true"`
in the configuration file) to see which users are checked and which avatars are
updated. The progress output is written to stdout:

```bash
sudo /usr/bin/sync-gdm-avatars-from-nubus --debug
```

Example output:

```text
nubus-gdm-avatars: found 57 LDAP user(s); no filter evaluation
nubus-gdm-avatars: mode: only accounts with a local home directory; LDAP_USER_FILTER ignored; accounts absent from LDAP are left untouched
nubus-gdm-avatars: user alice: checking jpegPhoto (modifyTimestamp 20261210120000Z, cached none)
nubus-gdm-avatars: user alice: avatar updated
nubus-gdm-avatars: user bob: jpegPhoto unchanged (modifyTimestamp 20261201093000Z), skipping download
nubus-gdm-avatars: user carol: checking jpegPhoto (modifyTimestamp 20261211101500Z, cached none)
nubus-gdm-avatars: user carol: avatar updated
nubus-gdm-avatars: sync finished: 3 user(s) processed, 2 updated, 1 unchanged
```

A user's timestamp and photo flag are only cached after a successful update,
so a failed update is retried on the next run while the existing profile and
icon remain intact.

## Prebuilt packages (binary and source)

Prebuilt packages for Ubuntu 26.04 are built by GitHub Actions and can be
found in two places:

- **Releases:** <https://github.com/tanatata/nubus-gdm-avatars/releases>
  – published releases contain the binary package (`.deb`) as well as the
  Debian source package (`.dsc` and `.tar.xz`), plus `.changes` and
  `.buildinfo`. GitHub additionally offers the repository snapshot as
  "Source code (zip)" and "Source code (tar.gz)".
- **Actions artifacts:**
  <https://github.com/tanatata/nubus-gdm-avatars/actions/workflows/release-deb.yml>
  – every build (including a merge to `main`) provides the package as the
  `nubus-gdm-avatars-ubuntu-26.04` artifact. Artifacts are retained for a
  limited time (GitHub retention period) and downloading them may require
  signing in to GitHub.

There is no dedicated APT repository/PPA; alternatively, the package can be
built from source as described below.

## Building the package

```bash
sudo apt install build-essential debhelper
dpkg-buildpackage -us -uc
```

This produces, among others, `../nubus-gdm-avatars_0.9.5_all.deb`.

## Installation

```bash
sudo apt install ../nubus-gdm-avatars_0.9.5_all.deb
```

## Tests

The sync helper can be tested without a real domain using a mocked LDAP setup:

```bash
./tests/run-tests.sh
```

License and REUSE compliance is checked with:

```bash
reuse lint
```

## License

All files in this package are licensed under the GNU General Public License,
version 2 or later (`GPL-2.0-or-later`). The full license texts are located
under `LICENSES/` (see also `LICENSE` and `debian/copyright`). Copyright and
license information follows the
[REUSE specification](https://reuse.software/): every file contains SPDX
headers; for formats that cannot carry comments, `REUSE.toml` provides the
information.
