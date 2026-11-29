# nubus-gdm-avatars

Synchronisiert LDAP-Profilbilder (`jpegPhoto`) aus Univention Nubus in den Ubuntu AccountsService (für Ubuntu 26.04 Desktop / GDM3) und filtert unerwünschte Konten (wie Rechnerkonten mit `$`) aus der Login-Liste.

## Komponenten
- `/usr/local/bin/sync-gdm-avatars-from-nubus`: Synchronisations-Skript
- `/etc/nubus-gdm-avatars/config.conf`: LDAP-Filter- und Sync-Konfiguration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: Aktiviert die Benutzerliste im GDM3
- `/etc/systemd/system/nubus-gdm-avatars.service` & `.timer`: Automatischer Abgleich

## Paket selbst bauen
```bash
chmod +x build.sh
./build.sh
```

## Installation
```bash
sudo apt install ./nubus-gdm-avatars_1.1.0_all.deb
```
