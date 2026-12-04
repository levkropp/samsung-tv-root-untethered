#!/bin/sh
# Remove the standalone manager registered by install.sh. Run as root
# through stdin (UEP): cat uninstall.sh | sh. Reboot afterwards.
ID=org.tvroot.manager
APP=/opt/usr/apps/$ID
RW=/opt/usr/home/owner/apps_rw/$ID
DB=/opt/dbspace/.pkgmgr_parser.db
WAS=/opt/dbspace/.webappservice.db
ICONS=/opt/share/webappservice/apps_icon/all/$ID
R=""
[ "$(readlink /proc/self/ns/mnt)" = "$(readlink /proc/1/ns/mnt)" ] || R="nsenter -t 1 -m --"
[ "$(id -u)" = 0 ] || { echo "must run as root"; exit 1; }

$R /usr/bin/app_launcher -u 5001 -k "$ID" >/dev/null 2>&1
[ -f "$WAS" ] && sqlite3 "$WAS" "DELETE FROM widgetinfo WHERE id='$ID';"
rm -rf "$ICONS"
sqlite3 "$DB" "BEGIN IMMEDIATE;
DELETE FROM package_app_localized_info WHERE app_id='$ID';
DELETE FROM package_app_info WHERE app_id='$ID';
DELETE FROM package_update_info WHERE package='$ID';
DELETE FROM package_privilege_info WHERE package='$ID';
DELETE FROM package_localized_info WHERE package='$ID';
DELETE FROM package_info WHERE package='$ID';
COMMIT;"
$R /usr/bin/security-manager-cmd --manage-apps r --app "$ID" --pkg "$ID" --uid 201 >/dev/null 2>&1
rm -rf "$APP" "$RW"
echo "package rows left: $(sqlite3 "$DB" "select count(*) from package_info where package='$ID'")"
echo "security-manager rows left: $(sqlite3 /opt/dbspace/.security-manager.db "select count(*) from app where name='$ID'")"
echo "done - reboot to drop the cached entries"
exit 0
