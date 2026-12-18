#!/bin/bash
# Lab only (#74, #77): FreePBX 16 on a Debian 11 lab VM, after Sangoma's manual install (FreePBX 16
# needs PHP 7.4; it has no install script for Debian). Asterisk 18 with chan_sip, so the sample
# company can have a chan_sip extension. Copy it to the VM and run it as root (about 40 minutes):
#   QPBX_LAB_DEBIAN=11 QPBX_LAB_NAME=qpbx-freepbx16 lab/create-vm.sh
#   scp lab/tools/freepbx16-install.sh debian@<ip>: && ssh debian@<ip> sudo bash freepbx16-install.sh
# then lab/tools/freepbx_sample.py <ip>.
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
# Debian 11's security updates moved to the archive when its support ended.
sed -i 's#http://security.debian.org/debian-security#http://archive.debian.org/debian-security#' /etc/apt/sources.list
echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99archive
# Asterisk goes to /usr/lib64, which Debian's loader does not search.
echo /usr/lib64 > /etc/ld.so.conf.d/asterisk.conf
apt-get update && apt-get -y upgrade
apt-get install -y build-essential git curl wget libnewt-dev libssl-dev libncurses5-dev subversion \
  libsqlite3-dev libjansson-dev libxml2-dev uuid-dev default-libmysqlclient-dev sngrep lame ffmpeg mpg123 \
  apache2 mariadb-server mariadb-client bison flex php7.4 php7.4-curl php7.4-cli php7.4-common php7.4-mysql \
  php7.4-gd php7.4-mbstring php7.4-intl php7.4-xml php7.4-bcmath php7.4-zip php-pear sox libedit-dev unixodbc \
  odbc-mariadb pkg-config libicu-dev cron sudo net-tools nodejs npm qemu-guest-agent ipset iptables
systemctl enable --now qemu-guest-agent || true
cd /usr/src
[ -d asterisk-18.26.4 ] || { wget -q https://downloads.asterisk.org/pub/telephony/asterisk/old-releases/asterisk-18.26.4.tar.gz; tar xzf asterisk-18.26.4.tar.gz; }
cd asterisk-18.26.4
contrib/scripts/get_mp3_source.sh || true
./configure --libdir=/usr/lib64 --with-pjproject-bundled --with-jansson-bundled
make menuselect.makeopts
menuselect/menuselect --enable format_mp3 --enable app_macro --enable chan_sip menuselect.makeopts
make -j4
make install
make samples
sed -i "s/^;runuser = .*/runuser = asterisk/; s/^;rungroup = .*/rungroup = asterisk/" /etc/asterisk/asterisk.conf
make config || true
ldconfig
getent group asterisk || groupadd asterisk
id asterisk || useradd -r -d /var/lib/asterisk -g asterisk asterisk
usermod -aG audio,dialout asterisk
mkdir -p /etc/asterisk
chown -R asterisk: /etc/asterisk /var/lib/asterisk /var/log/asterisk /var/spool/asterisk /usr/lib64/asterisk
sed -i 's/^#\?AST_USER=.*/AST_USER="asterisk"/; s/^#\?AST_GROUP=.*/AST_GROUP="asterisk"/' /etc/default/asterisk || true
sed -i 's/upload_max_filesize = .*/upload_max_filesize = 120M/; s/memory_limit = .*/memory_limit = 256M/' /etc/php/7.4/apache2/php.ini
sed -i 's/^\(User\|Group\).*/\1 asterisk/' /etc/apache2/apache2.conf
sed -i 's/AllowOverride None/AllowOverride All/' /etc/apache2/apache2.conf
sed -i 's/APACHE_RUN_USER=.*/APACHE_RUN_USER=asterisk/; s/APACHE_RUN_GROUP=.*/APACHE_RUN_GROUP=asterisk/' /etc/apache2/envvars
a2enmod rewrite
rm -f /var/www/html/index.html
cat > /etc/odbcinst.ini <<ODBC
[MySQL]
Description = ODBC for MySQL (MariaDB)
Driver = /usr/lib/x86_64-linux-gnu/odbc/libmaodbc.so
FileUsage = 1
ODBC
cat > /etc/odbc.ini <<ODBC
[MySQL-asteriskcdrdb]
Description = MySQL connection to 'asteriskcdrdb' database
Driver = MySQL
Server = localhost
Database = asteriskcdrdb
Port = 3306
Socket = /var/run/mysqld/mysqld.sock
Option = 3
ODBC
systemctl restart apache2
cd /usr/src
[ -d freepbx ] || { wget -q https://mirror.freepbx.org/modules/packages/freepbx/freepbx-16.0-latest.tgz; tar xzf freepbx-16.0-latest.tgz; }
cd freepbx
./start_asterisk start
./install -n
fwconsole ma disablerepo commercial
fwconsole ma installall || fwconsole ma installall
fwconsole ma downloadinstall miscdests
fwconsole ma delete firewall || true
fwconsole setting ASTSIPDRIVER both || true
fwconsole reload
fwconsole chown
cat > /etc/systemd/system/freepbx.service <<UNIT
[Unit]
Description=FreePBX VoIP Server
After=mariadb.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/fwconsole start -q
ExecStop=/usr/sbin/fwconsole stop -q
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable freepbx
fwconsole restart
echo FREEPBX16_DONE
