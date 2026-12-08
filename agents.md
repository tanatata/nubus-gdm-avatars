# Agents Instructions & Guidelines: nubus-gdm-avatars

This file provides guidelines and context for AI agents working with the `nubus-gdm-avatars` package.

## Package Overview

`nubus-gdm-avatars` is a Debian package designed to synchronize LDAP profile pictures (`jpegPhoto`) from Univention Nubus into the Ubuntu AccountsService (for Ubuntu 26.04 Desktop / GDM3). It also filters out unwanted accounts (such as machine accounts ending with `$`) from the GDM login list. It reuses the LDAP and SSSD configuration established by `univention-domain-join` without requiring any separate LDAP configuration.

## Core Components

- `/usr/bin/sync-gdm-avatars-from-nubus`: Core synchronization script.
- `/etc/nubus-gdm-avatars/config.conf`: Configuration file for LDAP filtering and sync options (defaulting to members of group "Domain Users" via `memberOf`, excluding machine/system accounts). Registered as a dpkg `conffile` so administrator modifications are preserved across package upgrades.
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: dconf configuration enabling user list in GDM3.
- `/usr/share/pam-configs/nubus-gdm-avatars`: PAM module integration triggering sync upon interactive login.
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: Systemd timer/service for automated periodic synchronization.

## Development & Testing

- **Tests**: Located in `tests/run-tests.sh`. Can be run with `./tests/run-tests.sh` inside the package directory.
- **Package Building**: Standard Debian packaging (`dpkg-buildpackage -us -uc`).

## Rules for Agents
1. Maintain this `agents.md` file whenever significant changes or additions are made to the package.
2. Ensure tests pass before finalizing changes.
