# nubus-gdm-avatars

Synchronisiert LDAP-Profilbilder (`jpegPhoto`) aus Univention Nubus in den Ubuntu AccountsService (für Ubuntu 26.04 Desktop / GDM3) und filtert unerwünschte Konten (wie Rechnerkonten mit `$`) aus der Login-Liste.

## Komponenten
- `/usr/bin/sync-gdm-avatars-from-nubus`: Synchronisations-Skript
- `/etc/nubus-gdm-avatars/config.conf`: LDAP-Filter- und Sync-Konfiguration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: Aktiviert die Benutzerliste im GDM3
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: Automatischer Abgleich

## Voraussetzungen
Für den LDAP-Zugriff werden `sssd`, `ldap-utils`, `dconf-cli` und `/etc/machine.secret` benötigt. Letzteres wird während der Domain-Anmeldung durch `univention-domain-join-cli` erzeugt. Das Paket ist daher eine harte Abhängigkeit und wird aus dem [Univention-PPA](https://launchpad.net/~univention-dev/+archive/ubuntu/ppa) bzw. dem Repository [univention-domain-join](https://github.com/univention/univention-domain-join) installiert:

```bash
sudo add-apt-repository ppa:univention-dev/ppa
sudo apt update
sudo apt install univention-domain-join-cli
```

## Paket selbst bauen
```bash
sudo apt install build-essential debhelper
dpkg-buildpackage -us -uc
```

Das erzeugt unter anderem `../nubus-gdm-avatars_1.1.0_all.deb`.

## Installation
```bash
sudo apt install ../nubus-gdm-avatars_1.1.0_all.deb
```
