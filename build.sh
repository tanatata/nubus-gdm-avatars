#!/bin/bash
set -e

PKG_NAME="nubus-gdm-avatars"
VERSION="1.1.0"
ARCH="all"

chmod 755 DEBIAN/postinst DEBIAN/prerm DEBIAN/postrm
chmod 750 usr/local/bin/sync-gdm-avatars-from-nubus
chmod 644 etc/nubus-gdm-avatars/config.conf
chmod 644 etc/dconf/db/gdm.d/99-nubus-gdm-avatars
chmod 644 etc/systemd/system/nubus-gdm-avatars.service
chmod 644 etc/systemd/system/nubus-gdm-avatars.timer

mkdir -p dist
dpkg-deb --build --root-owner-group . "dist/${PKG_NAME}_${VERSION}_${ARCH}.deb"
echo "Paket erstellt unter: dist/${PKG_NAME}_${VERSION}_${ARCH}.deb"
