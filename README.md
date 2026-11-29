# nubus-gdm-avatars

Synchronisiert LDAP-Profilbilder (`jpegPhoto`) aus Univention Nubus in den Ubuntu AccountsService (für Ubuntu 26.04 Desktop / GDM3) und filtert unerwünschte Konten (wie Rechnerkonten mit `$`) aus der Login-Liste.

## Komponenten
- `/usr/bin/sync-gdm-avatars-from-nubus`: Synchronisations-Skript
- `/etc/nubus-gdm-avatars/config.conf`: LDAP-Filter- und Sync-Konfiguration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: Aktiviert die Benutzerliste im GDM3
- `/usr/share/pam-configs/nubus-gdm-avatars`: Löst einen Sync bei der Anmeldung aus
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: Automatischer Abgleich

## Voraussetzungen
Für den LDAP-Zugriff werden `sssd`, `ldap-utils`, `dconf-cli`, `accountsservice` und `/etc/machine.secret` benötigt. Letzteres wird während der Domain-Anmeldung durch `univention-domain-join-cli` erzeugt. Das Paket ist daher eine harte Abhängigkeit und wird aus dem [Univention-PPA](https://launchpad.net/~univention-dev/+archive/ubuntu/ppa) bzw. dem Repository [univention-domain-join](https://github.com/univention/univention-domain-join) installiert:

```bash
sudo add-apt-repository ppa:univention-dev/ppa
sudo apt update
sudo apt install univention-domain-join-cli
```

`gdm3` wird empfohlen und ist auf Ubuntu 26.04 Desktop bereits enthalten.

## Funktionsweise
Der Abgleich läuft:

- einmal bei der Paketinstallation,
- eine Minute nach jedem Boot und danach stündlich via systemd-Timer,
- zusätzlich bei jeder interaktiven PAM-Anmeldung.

Das Skript liest `ldap_uri`, `ldap_search_base` und `ldap_default_bind_dn` aus `/etc/sssd/sssd.conf` und bindet mit dem Passwort aus `/etc/machine.secret`. Es ermittelt die erlaubten Benutzer anhand des LDAP-Filters, lädt deren `jpegPhoto` und schreibt:

- das Bild nach `/var/lib/AccountsService/icons/<benutzer>`,
- `Icon=...` und `SystemAccount=false` nach `/var/lib/AccountsService/users/<benutzer>`.

Benutzer, die nicht dem Filter entsprechen, werden mit `SystemAccount=true` im GDM ausgeblendet. Der dconf-Eintrag `disable-user-list=false` wird bei Installation und Entfernung mit `dconf update` in die GDM-Datenbank übersetzt. Das PAM-Profil ist über `pam-auth-update` aktiviert und kann dort bei Bedarf deaktiviert werden.

## Konfiguration
`/etc/nubus-gdm-avatars/config.conf` (eine Konfigurationsdatei im dpkg-Konffile-Stil):

- `LDAP_USER_FILTER`: LDAP-Filter für die im GDM anzuzeigenden Konten. Standardmäßig werden Rechnerkonten (`$`), `nobody` und `Administrator` ausgeschlossen.
- `HIDE_FILTERED_USERS`: `true` setzt `SystemAccount=true` für herausgefilterte lokale Konten.
- `ONLY_LOCAL_HOMES`: `true` verarbeitet nur Konten mit einem Verzeichnis unter `/home`; `false` verarbeitet alle erlaubten LDAP-Konten.

## Prüfen
```bash
systemctl status nubus-gdm-avatars.timer
systemctl list-timers nubus-gdm-avatars.timer
journalctl -u nubus-gdm-avatars.service -n 50

ls -l /var/lib/AccountsService/icons/
grep -H '^\(Icon\|SystemAccount\)=' /var/lib/AccountsService/users/*

grep disable-user-list /etc/dconf/db/gdm.d/99-nubus-gdm-avatars
sudo dconf update
```

Das eigentliche Ergebnis zeigt sich im GDM-Anmeldebildschirm: Benutzerliste sichtbar, Profilbilder vorhanden und keine Rechnerkonten (`...$`).

Bei LDAP-Problemen kann die Abfrage manuell nachgestellt werden:

```bash
sudo ldapsearch -x -LLL \
  -H "$(grep -m1 -E '^[[:space:]]*ldap_uri[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  -D "$(grep -m1 -E '^[[:space:]]*ldap_default_bind_dn[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  -y /etc/machine.secret \
  -b "$(grep -m1 -E '^[[:space:]]*ldap_search_base[[:space:]]*=' /etc/sssd/sssd.conf | sed 's/^[^=]*= *//')" \
  '(objectClass=posixAccount)' uid
```

Falls die UCS-Umgebung StartTLS verlangt, muss dem `ldapsearch`-Aufruf `-Z` hinzugefügt werden.

## Paket selbst bauen
```bash
sudo apt install build-essential debhelper
dpkg-buildpackage -us -uc
```

Das erzeugt unter anderem `../nubus-gdm-avatars_1.2.0_all.deb`.

## Installation
```bash
sudo apt install ../nubus-gdm-avatars_1.2.0_all.deb
```

## Tests
Der Sync-Helper lässt sich ohne echte Domain mit gemocktem LDAP testen:

```bash
./tests/run-tests.sh
```
