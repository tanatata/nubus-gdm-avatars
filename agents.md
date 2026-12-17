<!--
SPDX-FileCopyrightText: 2026 tanatata
SPDX-License-Identifier: GPL-2.0-or-later
-->
# Agents Instructions & Guidelines: nubus-gdm-avatars

This file provides context and rules for AI agents working with the
`nubus-gdm-avatars` package. Read it first and keep it up to date.

## Objective

`nubus-gdm-avatars` synchronizes LDAP profile pictures (`jpegPhoto`) from
Univention Nubus (UCS and Nubus on Kubernetes) into the Ubuntu AccountsService
so that GDM3 on Ubuntu 26.04 Desktop shows avatars, and it hides accounts that
must not appear on the login screen (machine accounts ending in `$`, `nobody`,
`Administrator`, non-members of the configured group).

## Design decisions (do not regress)

- **No own LDAP configuration.** LDAP URI, search base and bind DN are read
  from `/etc/sssd/sssd.conf`; the bind password comes from
  `/etc/machine.secret`. Both are created by `univention-domain-join-cli`
  (hard runtime dependency). Never introduce a separate LDAP server/credential
  configuration.
- **Default user selection:** members of `cn=Domain Users,cn=groups,<base>`
  via the LDAP `memberOf` attribute. `memberOf` is a standard attribute in
  Univention Nubus on both UCS and Kubernetes.
- **`%LDAP_BASE%` placeholder:** the shipped filter uses `%LDAP_BASE%`, which
  the script replaces with the search base from `sssd.conf` *after* sourcing
  the config. Do not reintroduce shell variables such as `$LDAP_BASE` in
  `config.conf` – they would expand to an empty string when sourced.
- **Configuration is a conffile:** `/etc/nubus-gdm-avatars/config.conf` lives
  under `/etc`, so debhelper registers it automatically. Administrator edits
  survive upgrades. Do not add a manual `debian/conffiles` (it causes a
  duplicate-conffile warning).
- **Sync triggers:** once at install (`postinst`), one minute after boot and
  hourly via `nubus-gdm-avatars.timer`, and at interactive PAM login via
  `/usr/share/pam-configs/nubus-gdm-avatars`. The PAM hook starts the systemd
  service asynchronously (`systemctl --no-block --quiet start
  nubus-gdm-avatars.service`) so login never waits for LDAP.
- **Bounded LDAP failures:** every `ldap_query` is limited by configurable
  `LDAP_TIMEOUT` seconds (default `5`) using both `ldapsearch`'s
  `-o nettimeout=...` and an outer `timeout --kill-after=2` wrapper. Never run
  `ldapsearch` without a timeout. Initial query failure exits before modifying
  profiles; a per-user query failure sets `LDAP_FAILED`, aborts the remaining
  users, skips filter-based cleanup for that run, saves already completed
  state, and exits non-zero. This keeps offline desktops, package installation,
  and timer runs responsive while LDAP is unreachable.
- **Sync modes:** `ONLY_LOCAL_HOMES=true` (default, "logged-in users") only
  updates accounts that have a home directory below `/home`, i.e. users who
  logged in at least once. With the default `IGNORE_LDAP_FILTER=true`, the
  filter is not evaluated and every such account present in LDAP is
  synchronized. With `IGNORE_LDAP_FILTER=false`, only accounts matching the
  filter are synchronized; filtered accounts are hidden or lose their icon.
  Accounts that are not present in LDAP at all are left completely untouched
  (profile, `Icon=` entry and avatar file). `ONLY_LOCAL_HOMES=false` ("all
  LDAP users") processes all allowed LDAP accounts and always includes
  logged-in local accounts; the filter always applies there, and
  `IGNORE_LDAP_FILTER` has no effect.
- **Filter default:** the shipped default is "all logged-in accounts",
  independent of group membership. Do not reintroduce mandatory filter
  enforcement as the default.
- **Change detection:** the script queries `modifyTimestamp` and caches it per
  user in `/var/lib/nubus-gdm-avatars/timestamps` as
  `uid<TAB>modifyTimestamp<TAB>has_photo` (`1` if a photo was written, `0` if
  the user had no photo). `jpegPhoto` is only downloaded when the timestamp
  changed or the AccountsService profile/icon is missing or incomplete: a
  cached photo requires an `Icon=` entry and a non-empty icon file, while a
  cached no-photo state expects no `Icon=` entry. Legacy two-column state
  lines are treated as unknown and re-checked once. Delete the cache file to
  force a full resynchronization. Never download avatars unconditionally on
  every timer run.
- **Stale accounts:** when the filter is enforced, LDAP accounts that no longer
  match it lose only the `Icon=` entry in their AccountsService profile so GDM
  shows the default picture. Never delete the profile or the icon file; keep
  the image for a later re-add. In logged-in users mode, accounts absent from
  LDAP are not modified at all.
- **AccountsService output and live refresh:** icons in
  `/var/lib/AccountsService/icons/<user>`, `Icon=` and `SystemAccount=` in
  `/var/lib/AccountsService/users/<user>`. Writes are atomic (checked temp
  file creation, `chmod` and `mv`, with temp cleanup on failure), files end up
  mode 0644. A failed icon download/decode/write leaves the existing profile,
  `Icon=` entry and icon intact and does not cache the timestamp/photo state;
  profile or state write failures are counted and reported. After profile or
  icon changes the script calls system D-Bus
  `org.freedesktop.Accounts.User.SetIconFile` via `busctl` on
  `/org/freedesktop/Accounts/User<UID>` (icon path or empty string to clear)
  so accounts-daemon emits `User.Changed` and a running GDM picks up new
  avatars. This is controlled by `ACCOUNTS_DAEMON_REFRESH` (default `true`;
  `false` skips all calls). The refresh is best-effort: missing `busctl`,
  missing accounts-daemon/system bus, UID lookup failure or D-Bus errors log a
  warning without failing the sync; profile/icon files stay authoritative for
  the next daemon start. Call it before the final profile write because
  accounts-daemon's `SetIconFile` also writes its cached profile data. When
  clearing an icon (`SetIconFile("")`), AccountsService deletes
  `$ICON_DIR/<user>`; back the file up first and always restore it so this
  script never deletes icon files. The service runs as root, which satisfies
  the `org.freedesktop.accounts.user-administration` polkit action, and the
  system D-Bus policy permits sending to `org.freedesktop.Accounts`. In
  Ubuntu 26.04 AccountsService 23.13.9, `SystemAccount` is read-only over
  D-Bus, so filter-based hiding/unhiding is not refreshed live by `SetIconFile`
  and takes effect only after accounts-daemon restarts/reloads; document this
  limitation.
- **LDAP parsing and cleanup errors:** LDAP LDIF timestamp output is parsed
  with checked exit status; unsupported base64-encoded `uid`/`modifyTimestamp`
  values are rejected instead of yielding an empty user list, and
  `ldif-wrap=no` avoids folded attribute values. In stale-icon cleanup,
  `grep` exit 1 means "no `Icon=` entry" while exit codes >=2 are logged as
  read errors and fail the run.
- **Licensing:** all files are `GPL-2.0-or-later`, REUSE-compliant
  (SPDX headers in files, `LICENSES/GPL-2.0-or-later.txt`, `REUSE.toml` for
  formats without comment support, DEP-5 `debian/copyright` with `GPL-2+`).

## Core components

- `usr/bin/sync-gdm-avatars-from-nubus`: sync script (bash, `set -euo pipefail`).
  All paths and helper binaries can be overridden with `NUBUS_*` environment
  variables for testing.
- `etc/nubus-gdm-avatars/config.conf`: `LDAP_USER_FILTER`,
  `IGNORE_LDAP_FILTER` (default `true`), `HIDE_FILTERED_USERS` (default
  `true`), `ONLY_LOCAL_HOMES`, `LDAP_TIMEOUT` (default `5`),
  `ACCOUNTS_DAEMON_REFRESH` (default `true`), `DEBUG`.
- `/var/lib/nubus-gdm-avatars/timestamps`: runtime cache of the last
  successfully synchronized `modifyTimestamp` and photo presence
  (`has_photo`) per user (created by the service's `StateDirectory`; safe to
  delete).
- `etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: enables the GDM user list
  (`disable-user-list=false`), compiled with `dconf update` in maintainer
  scripts.
- `usr/share/pam-configs/nubus-gdm-avatars`: PAM profile (managed with
  `pam-auth-update --package`); starts the sync service asynchronously with
  `systemctl --no-block` instead of running the LDAP script synchronously.
- `debian/sync-gdm-avatars-from-nubus.8` (+ `debian/nubus-gdm-avatars.manpages`):
  manual page, keeps lintian's `no-manual-page` warning away.
- `debian/nubus-gdm-avatars.service` + `.timer`: hardened oneshot service
  (`ProtectSystem=strict`, `ProtectHome=read-only`, empty capability set,
  `SystemCallFilter=@system-service`, `StateDirectory=nubus-gdm-avatars`,
  `ReadWritePaths=/var/lib/AccountsService`). `ProtectHome` must stay readable
  because the "logged-in users" mode inspects `/home`. `RestrictAddressFamilies`
  includes `AF_UNIX` for the system D-Bus refresh call.

## Packaging (Debian + Ubuntu best practices)

- Native source format `3.0 (native)`, debhelper compat 13,
  `Rules-Requires-Root: no`, `Standards-Version: 4.7.4`,
  `Testsuite: autopkgtest`.
- Target platform: Ubuntu 26.04 (`resolute`), GDM3 desktop; `gdm3` is a
  Recommends, not a hard dependency.
- Maintainer scripts are idempotent and only act on `configure` (postinst) or
  `remove`/`purge` (postrm).
- `debian/tests/control` + `debian/tests/sync` run the mock suite as
  autopkgtest.
- Build artifacts are ignored via `.gitignore`; never commit them.

## Tests

- `./tests/run-tests.sh` – self-contained suite with mocked `ldapsearch`, `id`,
  `logger`, `busctl`; covers avatar writing, filtering, stale icon removal, both sync
  modes (incl. non-LDAP accounts left untouched, filter ignored and filter
  enforced), `HIDE_FILTERED_USERS` default, `modifyTimestamp` change detection
  (no download for unchanged users, restore of missing/empty icons and missing
  `Icon=` entries, migration of legacy state), failed icon decode and
  `chmod`/`mv` cleanup preserving existing files, stale-icon read-error
  handling, LDAP parser failure/base64 rejection, debug output, LDAP failure
  and timeout handling (including fail-fast per-user queries), accounts-daemon
  refresh calls (default enabled, disabled, failures, icon preservation on
  clear and stale cleanup), asynchronous PAM trigger, missing `sssd.conf`,
  and the Domain Users filter incl. `%LDAP_BASE%` substitution.
  Use `TMPDIR` to relocate its work directory.
- `reuse lint` – must report no missing licensing information.
- Always run the tests before committing. A full `dpkg-buildpackage -us -uc -b`
  must complete without warnings, `lintian` must stay clean.

## Release process

- Bump `debian/changelog` (native versioning, e.g. `0.9.0`).
- `.github/workflows/release-deb.yml` builds on a published GitHub release in
  an `ubuntu:26.04` container: installs tooling (including Node.js for
  JavaScript actions), runs the tests, builds the Debian source package
  (`.dsc`, `.tar.xz`) and the binary package (`.deb`), runs lintian
  (`--fail-on error`), uploads everything as a workflow artifact and attaches
  it to the release. `workflow_dispatch` allows manual test builds.
- Pushing code alone does not publish anything; a GitHub release is required.
- To publish: push the workflow/branch state to `main`, then create a tag and
  release for that commit (e.g. `v0.9.0`). Publishing the release triggers the
  workflow, which attaches the packages a few minutes later. The tag should
  match the `debian/changelog` version; the workflow checks out the tag, so
  the release assets are built from the tagged source.
- Release assets are unsigned (`-us -uc`); there is no GPG signing key in CI.

## Rules for Agents

1. Keep this `agents.md` current when architecture, config or release
   behaviour changes.
2. Preserve administrator configuration (conffile semantics) and the
   "no separate LDAP configuration" design.
3. Never delete user profiles, icons or other files when accounts disappear;
   only remove the picture reference.
4. Keep the package `GPL-2.0-or-later` and REUSE-compliant.
5. Run `./tests/run-tests.sh`, `reuse lint` and a package build before
   finalizing changes.
