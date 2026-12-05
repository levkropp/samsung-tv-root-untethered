#!/bin/sh
# Register the standalone manager (org.tvroot.manager) by hand, as root.
#
# tpk-backend refuses unsigned packages even in its root-only modes
# ("Unsigned applications can not be installed"), so this does what the
# installer would do, without it. Run through stdin (UEP):
#     cat install.sh | SRC=<dir with the files> sh
# SRC must hold org.tvroot.manager.dll, org.tvroot.manager.runtimeconfig.json,
# tizen-manifest.xml and icon.png. Idempotent; every step checks first.
# The app can only be launched after the next reboot (pkginfo-server, amd and
# the app catalogue all read their databases at boot). See README.md.
ID=org.tvroot.manager
VERSION=5.13.0
LABEL="TVRoot Manager"
SRC=${SRC:-/opt/usr/share/selfroot/manager-standalone}
APP=/opt/usr/apps/$ID
RW=/opt/usr/home/owner/apps_rw/$ID
DB=/opt/dbspace/.pkgmgr_parser.db
SMDB=/opt/dbspace/.security-manager.db
WAS=/opt/dbspace/.webappservice.db
ICONS=/opt/share/webappservice/apps_icon/all/$ID
BK=/opt/usr/share/selfroot/backups/manager-standalone
PRIV=http://tizen.org/privilege
umask 022

# A root-agent session lives in its own mount namespace with a stub
# /etc/passwd; security-manager-cmd must run in the real one.
R=""
[ "$(readlink /proc/self/ns/mnt)" = "$(readlink /proc/1/ns/mnt)" ] || R="nsenter -t 1 -m --"

for f in "$ID.dll" "$ID.runtimeconfig.json" tizen-manifest.xml icon.png; do
    [ -s "$SRC/$f" ] || { echo "missing $SRC/$f"; exit 1; }
done
[ "$(id -u)" = 0 ] || { echo "must run as root"; exit 1; }

# 0. one backup of every database this script writes to
if [ ! -d "$BK" ]; then
    mkdir -p "$BK" && cp -p "$DB" "$SMDB" "$WAS" "$BK"/ && echo "databases backed up -> $BK"
fi

# 1. app files (installer: unpack + ownership). Same layout and modes as a
#    stock dotnet-inhouse app; the launcher wants bin/* owned by 201.
mkdir -p "$APP/bin" "$APP/lib" "$APP/res" "$APP/shared/res"
cat "$SRC/$ID.dll" > "$APP/bin/$ID.dll"
cat "$SRC/$ID.runtimeconfig.json" > "$APP/bin/$ID.runtimeconfig.json"
cat "$SRC/tizen-manifest.xml" > "$APP/tizen-manifest.xml"
cat "$SRC/icon.png" > "$APP/shared/res/$ID.png"
chown -R 201:root "$APP"
chmod 755 "$APP/bin/$ID.dll" "$APP/bin/$ID.runtimeconfig.json"
chmod 644 "$APP/tizen-manifest.xml" "$APP/shared/res/$ID.png"
echo "files -> $APP"

# 2. security identity (installer: StepRegisterSecurity): Smack label
#    User::Pkg::<id>, its rules, the ::RO path labels and the cynara
#    privileges. Platform level, like every dotnet-inhouse app.
if [ -z "$(sqlite3 "$SMDB" "select name from app where name='$ID'")" ]; then
    $R /usr/bin/security-manager-cmd --manage-apps a --app "$ID" --pkg "$ID" --uid 201 \
        --install-type global --tizen 8.0 --pkg-type core --pkg-privilege-level platform \
        --path "$APP/bin" ro --path "$APP/lib" ro --path "$APP/res" ro \
        --privilege $PRIV/network.get --privilege $PRIV/internal/default/public \
        --privilege $PRIV/internal/default/partner --privilege $PRIV/internal/default/platform \
        >/dev/null 2>&1
    [ -n "$(sqlite3 "$SMDB" "select name from app where name='$ID'")" ] || { echo "security-manager registration FAILED"; exit 1; }
    echo "security-manager: registered"
else
    echo "security-manager: already registered"
fi

# 3. package database (installer: StepRegisterApplication). The
#    internal/default/platform row is not optional: dotnet-launcher-inhouse
#    (libdotnet_plugin.so, HasPlatformPrivilege) reads the package's
#    privilege list and exits at once without it.
if [ -z "$(sqlite3 "$DB" "select package from package_info where package='$ID'")" ]; then
    NOW=$(date +%s)
    sqlite3 "$DB" <<SQL || { echo "package database insert FAILED"; exit 1; }
BEGIN IMMEDIATE;
INSERT INTO package_info VALUES('$ID','tpk','$VERSION','8.0',NULL,NULL,'auto',NULL,'true','false','false','false','false','false','false',NULL,NULL,NULL,'$NOW','installed_internal',NULL,'$ID',NULL,'$APP',NULL,NULL,'0','false','false','default');
INSERT INTO package_localized_info VALUES('$ID','No Locale','$LABEL','$APP/shared/res/$ID.png','$LABEL',NULL,NULL);
INSERT INTO package_privilege_info VALUES('$ID','$PRIV/network.get','tpk');
INSERT INTO package_privilege_info VALUES('$ID','$PRIV/internal/buxton/network.get','tpk');
INSERT INTO package_privilege_info VALUES('$ID','$PRIV/internal/default/public','tpk');
INSERT INTO package_privilege_info VALUES('$ID','$PRIV/internal/default/partner','tpk');
INSERT INTO package_privilege_info VALUES('$ID','$PRIV/internal/default/platform','tpk');
INSERT INTO package_update_info VALUES('$ID','$VERSION','none');
INSERT INTO package_app_info VALUES('$ID','uiapp','$APP/bin/$ID.dll','false','dotnet-inhouse','false','false','false','true','default','use-system-setting','true','false','false','true',NULL,NULL,'true','normal','false','false',NULL,'installed_internal','false','single','false','0','false','false','tpk','false','true','$NOW','false','uiapp','$ID',NULL,NULL,0,'$APP','8.0',NULL,'true',NULL,NULL,'default');
INSERT INTO package_app_localized_info VALUES('$ID','No Locale','$LABEL','$APP/shared/res/$ID.png');
COMMIT;
SQL
    echo "package database: registered"
else
    echo "package database: already registered"
fi

# 4. per-user directory (installer: StepCreateStorageDirectories +
#    StepCreateGlobalAppSymlinks). Without it the process dies at launch.
mkdir -p "$RW/data" "$RW/cache" "$RW/shared"
for e in bin lib res tizen-manifest.xml; do
    [ -e "$RW/$e" ] || ln -s "$APP/$e" "$RW/$e"
done
[ -e "$RW/shared/res" ] || ln -s "$APP/shared/res" "$RW/shared/res"
chown -h 5001:users "$RW" "$RW/shared" "$RW/shared/res" "$RW/bin" "$RW/lib" "$RW/res" "$RW/tizen-manifest.xml"
chown 5001:system_share "$RW/data" "$RW/cache"
chmod 2775 "$RW/data" "$RW/cache"
chsmack -a "User::Pkg::$ID" -t "$RW/data" "$RW/cache"
echo "user directory -> $RW"

# 5. app catalogue (WAS, .webappservice.db): what the Apps list shows. It
#    is fed by installer signals this script never sends, so add the entry
#    by hand, modelled on an existing sideloaded ('user') app. Optional:
#    without it the app still launches with app_launcher -s.
if [ ! -f "$WAS" ]; then
    echo "app catalogue: $WAS not found - skipped"
elif [ -n "$(sqlite3 "$WAS" "select id from widgetinfo where id='$ID'")" ]; then
    echo "app catalogue: already listed"
else
    TPL=$(sqlite3 "$WAS" "select id from widgetinfo where install_type='user' limit 1")
    if [ -z "$TPL" ]; then
        echo "app catalogue: no sideloaded app to model the entry on - skipped (not in the Apps list)"
    else
        mkdir -p "$ICONS"
        cat "$SRC/icon.png" > "$ICONS/icon.png"
        chown -R 5001:users "$ICONS"; chmod 777 "$ICONS"; chmod 644 "$ICONS/icon.png"
        sqlite3 "$WAS" <<SQL && echo "app catalogue: listed (modelled on $TPL)"
BEGIN IMMEDIATE;
CREATE TEMP TABLE t AS SELECT * FROM widgetinfo WHERE id='$TPL';
UPDATE t SET id='$ID', app_index=(SELECT max(app_index)+1 FROM widgetinfo), title='$LABEL', install_path='$RW/', icon_path='$ICONS/', version='$VERSION', size=40000, install_date=datetime('now','localtime'), is_network=0, tizen_id='$ID', pkgname='$ID', use_count=0, pkg_type='tpk', launch_date='', resources_path='$RW/';
INSERT INTO widgetinfo SELECT * FROM t;
COMMIT;
SQL
    fi
fi

echo "done - reboot, then open \"$LABEL\" from Apps (or: app_launcher -u 5001 -s $ID)"
exit 0
