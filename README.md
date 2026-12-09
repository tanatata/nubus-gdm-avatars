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
Ubuntu AccountsService (for Ubuntu 26.04 Desktop / GDM3) and filters unwanted
accounts (such as machine accounts ending in `$`) from the login list.

## Components

- `/usr/bin/sync-gdm-avatars-from-nubus`: synchronization script
- `/etc/nubus-gdm-avatars/config.conf`: LDAP filter and sync configuration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: enables the user list in GDM3
- `/usr/share/pam-configs/nubus-gdm-avatars`: triggers a sync at login
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: automated sync

## Integration with univention-domain-join

The package relies on the SSSD and LDAP configuration set up automatically by
the `univention-domain-join` package (`/etc/sssd/sssd.conf` and
`/etc/machine.secret`), avoiding the need for any separate or duplicate LDAP
configuration.

## How it works

The sync runs:

- once during package installation,
- one minute after each boot and hourly via a systemd timer,
- additionally at every interactive PAM login.

The script reads `ldap_uri`, `ldap_search_base` and `ldap_default_bind_dn` from
`/etc/sssd/sssd.conf` and binds with the password from `/etc/machine.secret`.
It determines the allowed users from the LDAP filter, loads their `jpegPhoto`
and writes:

- the image to `/var/lib/AccountsService/icons/<user>`,
- `Icon=...` and `SystemAccount=false` to
  `/var/lib/AccountsService/users/<user>`.

Users that do not match the filter are hidden from GDM with
`SystemAccount=true`.

Accounts that are no longer present in LDAP, or no longer match the filter, no
longer show a profile picture in GDM: the `Icon=` entry is removed from the
AccountsService profile. **No files are deleted** — neither the profile below
`/var/lib/AccountsService/users/` nor the image below
`/var/lib/AccountsService/icons/`; GDM simply falls back to the default
picture. If such an account is added again later, the stored image is
immediately available again.

The dconf entry `disable-user-list=false` is compiled into the GDM database
with `dconf update` on installation and removal. The PAM profile is enabled via
`pam-auth-update` and can be disabled there if needed.

## Configuration and filtering

The configuration file is located at `/etc/nubus-gdm-avatars/config.conf`.
Files below `/etc` are automatically registered as Debian configuration files
by debhelper, so custom changes are preserved across package upgrades.

- `LDAP_USER_FILTER`: LDAP filter selecting the users to synchronize and
  display. By default, members of the "Domain Users" group (using the
  `memberOf` LDAP attribute) are selected, excluding machine accounts (`$`) and
  system accounts. The `%LDAP_BASE%` placeholder is replaced at runtime with
  the LDAP search base from `/etc/sssd/sssd.conf`:
  `LDAP_USER_FILTER="(&(objectClass=posixAccount)(uid=*)(memberOf=cn=Domain Users,cn=groups,%LDAP_BASE%)(!(uid=*$))(!(uid=nobody))(!(uid=Administrator)))"`
- `HIDE_FILTERED_USERS`: `true` sets `SystemAccount=true` for filtered local
  accounts.
- `ONLY_LOCAL_HOMES`: selects the synchronization mode (see below).

### Synchronization modes

- **`ONLY_LOCAL_HOMES="true"` (default, "logged-in users" mode):** Only
  accounts that already have a home directory below `/home` are processed —
  i.e. users who have logged in at least once. Profile pictures are only
  synchronized for these accounts. At the same time, logged-in accounts that
  do not (or no longer) match the LDAP filter are still updated: they are
  hidden according to `HIDE_FILTERED_USERS` and their `Icon=` entry is
  removed. The script does not abort just because a local account is not part
  of the filter.
- **`ONLY_LOCAL_HOMES="false"` ("all LDAP users" mode):** In addition to all
  allowed LDAP accounts, locally logged-in accounts that do not match the
  filter are processed as well, so their GDM entry stays up to date.

In both modes, accounts that are no longer present in LDAP only lose their
picture reference in the AccountsService; no files are deleted.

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
  -b "$(grep -m1 -E '^[[:space:]]*ldap_search_base[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  '(objectClass=posixAccount)' uid
```

If the UCS environment requires StartTLS, add `-Z` to the `ldapsearch`
invocation.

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

This produces, among others, `../nubus-gdm-avatars_0.9.0_all.deb`.

## Installation

```bash
sudo apt install ../nubus-gdm-avatars_0.9.0_all.deb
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
