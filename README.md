<!--
SPDX-FileCopyrightText: 2026 tanatata
SPDX-License-Identifier: GPL-2.0-or-later
-->
# nubus-gdm-avatars

> [!WARNING]
> **Wartungshinweis:** Dieses Projekt ist ein privates Nebenprojekt und wird
> nicht gewartet. Es gibt keinen Support, keine Garantie auf Fehlerbehebungen
> oder Updates. Die Nutzung erfolgt vollständig auf eigene Gefahr – insbesondere
> in Produktivumgebungen.
>
> **Maintenance notice:** This is a private side project and is not maintained.
> There is no support, no guarantee of bug fixes or updates. Use at your own
> risk, especially in production environments.
>
> [!NOTE]
> **KI-Experiment:** Teile dieses Projekts dienen dazu, mit KI-generierten
> Implementierungen zu experimentieren. Code, Dokumentation und Tests können
> mit KI-Unterstützung entstanden sein und sollten vor einem produktiven
> Einsatz unabhängig geprüft werden.
>
> **AI experiment:** Part of this project is an experiment with AI-generated
> implementations. Code, documentation and tests may have been produced with
> AI assistance and should be independently reviewed before production use.

Synchronisiert LDAP-Profilbilder (`jpegPhoto`) aus Univention Nubus in den Ubuntu AccountsService (für Ubuntu 26.04 Desktop / GDM3) und filtert unerwünschte Konten (wie Rechnerkonten mit `$`) aus der Login-Liste.

## Komponenten
- `/usr/bin/sync-gdm-avatars-from-nubus`: Synchronisations-Skript
- `/etc/nubus-gdm-avatars/config.conf`: LDAP-Filter- und Sync-Konfiguration
- `/etc/dconf/db/gdm.d/99-nubus-gdm-avatars`: Aktiviert die Benutzerliste im GDM3
- `/usr/share/pam-configs/nubus-gdm-avatars`: Löst einen Sync bei der Anmeldung aus
- `/usr/lib/systemd/system/nubus-gdm-avatars.service` & `.timer`: Automatischer Abgleich

## Integration with univention-domain-join

The package relies on the SSSD and LDAP configuration set up automatically by the `univention-domain-join` package (`/etc/sssd/sssd.conf` and `/etc/machine.secret`), avoiding the need for any separate or duplicate LDAP configuration.

## Funktionsweise
Der Abgleich läuft:

- einmal bei der Paketinstallation,
- eine Minute nach jedem Boot und danach stündlich via systemd-Timer,
- zusätzlich bei jeder interaktiven PAM-Anmeldung.

Das Skript liest `ldap_uri`, `ldap_search_base` und `ldap_default_bind_dn` aus `/etc/sssd/sssd.conf` und bindet mit dem Passwort aus `/etc/machine.secret`. Es ermittelt die erlaubten Benutzer anhand des LDAP-Filters, lädt deren `jpegPhoto` und schreibt:

- das Bild nach `/var/lib/AccountsService/icons/<benutzer>`,
- `Icon=...` und `SystemAccount=false` nach `/var/lib/AccountsService/users/<benutzer>`.

Benutzer, die nicht dem Filter entsprechen, werden mit `SystemAccount=true` im GDM ausgeblendet.

Konten, die nicht mehr im LDAP bzw. nicht mehr im Filter enthalten sind, erscheinen im GDM nicht mehr mit Profilbild: Der `Icon=`-Eintrag wird aus dem AccountsService-Profil entfernt. Dabei werden **keine Dateien gelöscht** – weder das Profil unter `/var/lib/AccountsService/users/` noch das Bild unter `/var/lib/AccountsService/icons/`; GDM fällt lediglich auf das Standardbild zurück. Werden solche Konten später wieder aufgenommen, steht das gespeicherte Bild sofort wieder zur Verfügung.

Der dconf-Eintrag `disable-user-list=false` wird bei Installation und Entfernung mit `dconf update` in die GDM-Datenbank übersetzt. Das PAM-Profil ist über `pam-auth-update` aktiviert und kann dort bei Bedarf deaktiviert werden.

## Konfiguration und Filterung

Die Konfigurationsdatei liegt unter `/etc/nubus-gdm-avatars/config.conf`. Dateien unter `/etc` werden von debhelper automatisch als Debian-Konfigurationsdateien registriert, sodass benutzerdefinierte Anpassungen bei Paket-Updates erhalten bleiben.

- `LDAP_USER_FILTER`: LDAP-Filter zur Auswahl der Benutzer, die synchronisiert und angezeigt werden sollen. Standardmäßig werden Mitglieder der Gruppe "Domain Users" (unter Verwendung des LDAP-Attributs `memberOf`) sowie Konten ohne Rechnerendung (`$`) und ohne Systemkonten ausgewählt. Der Platzhalter `%LDAP_BASE%` wird zur Laufzeit durch die LDAP-Suchbasis aus `/etc/sssd/sssd.conf` ersetzt:
  `LDAP_USER_FILTER="(&(objectClass=posixAccount)(uid=*)(memberOf=cn=Domain Users,cn=groups,%LDAP_BASE%)(!(uid=*$))(!(uid=nobody))(!(uid=Administrator)))"`
- `HIDE_FILTERED_USERS`: `true` setzt `SystemAccount=true` für herausgefilterte lokale Konten.
- `ONLY_LOCAL_HOMES`: steuert den Synchronisationsmodus (siehe unten).

### Synchronisationsmodi

- **`ONLY_LOCAL_HOMES="true"` (Standard, Modus "nur angemeldete Benutzer"):** Es werden ausschließlich Konten verarbeitet, die bereits ein Home-Verzeichnis unter `/home` besitzen – also Benutzer, die sich mindestens einmal angemeldet haben. Nur für diese Konten werden Profilbilder abgeglichen. Zugleich werden angemeldete Konten, die (nicht mehr) dem LDAP-Filter entsprechen, weiterhin aktualisiert: Sie werden gemäß `HIDE_FILTERED_USERS` ausgeblendet und ihr `Icon=`-Eintrag wird entfernt. Das Skript bricht also nicht ab, nur weil ein lokales Konto nicht im Filter enthalten ist.
- **`ONLY_LOCAL_HOMES="false"` (Modus "alle LDAP-Benutzer"):** Zusätzlich zu allen erlaubten LDAP-Konten werden auch lokal angemeldete Konten verarbeitet, die nicht dem Filter entsprechen, damit deren GDM-Anzeige ebenfalls aktuell bleibt.

In beiden Modi gilt: Konten, die nicht mehr im LDAP enthalten sind, verlieren nur ihre Bildreferenz im AccountsService; Dateien werden nicht gelöscht.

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

Das erzeugt unter anderem `../nubus-gdm-avatars_1.4.0_all.deb`.

## Installation
```bash
sudo apt install ../nubus-gdm-avatars_1.4.0_all.deb
```

## Tests
Der Sync-Helper lässt sich ohne echte Domain mit gemocktem LDAP testen:

```bash
./tests/run-tests.sh
```

Die Lizenz- und REUSE-Konformität prüft:

```bash
reuse lint
```

## Lizenz

Alle Dateien dieses Pakets stehen unter der GNU General Public License,
Version 2 oder später (`GPL-2.0-or-later`). Die vollständigen Lizenztexte
liegen unter `LICENSES/` (siehe auch `LICENSE` und `debian/copyright`).
Die Urheber- und Lizenzangaben folgen der
[REUSE-Spezifikation](https://reuse.software/): Jede Datei enthält
SPDX-Header; für Formate ohne Kommentarmöglichkeit ergänzt `REUSE.toml`
die Angaben.
