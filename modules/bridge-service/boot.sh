#!/bin/sh
# tvroot module: bridge-service
# Owns the management bridge permanently. The relay used to live inside the
# manager UI process, so closing the manager (or the platform reaping it on
# input switch) killed management access. This runs the same relay logic as
# headless managed IL under a supervised systemd service instead: no window,
# no app lifecycle, Restart=always. The manager keeps only a port probe.
# Relay needs no root, but starting it here keeps one owner + one log.
MODULE_DIR=${MODULE_DIR:-/opt/usr/share/selfroot/modules/bridge-service}
EVIDENCE=${EVIDENCE:-/home/owner/share/tmp/sdk_tools/selfroot-evidence}
UI=/home/owner/share/tmp/sdk_tools/selfroot-ui/modules
if [ -s "$UI/disabled/bridge-service" ] || { [ -f "$MODULE_DIR/disabled" ] && [ ! -s "$UI/enabled/bridge-service" ]; }; then
    systemctl stop tvroot-bridge.service >/dev/null 2>&1
    exit 0
fi
RD=/run/systemd/system
WAS_LOADED=$(systemctl show -p LoadState tvroot-bridge.service 2>/dev/null | cut -d= -f2)
cat > $RD/tvroot-bridge.service <<EOF
[Unit]
Description=TVRoot management bridge (token-gated sdb relay)
DefaultDependencies=false
[Service]
Type=simple
ExecStart=/usr/bin/dotnet $MODULE_DIR/TvRootBridgeRelay.dll
Restart=always
RestartSec=5
StartLimitIntervalSec=60
StartLimitBurst=3
EOF
if [ -n "$TVROOT_EARLY" ]; then
    # Early pass: the boot runner calls this seconds after boot, while
    # systemd's job queue is still busy, so nothing here may wait on it.
    # The unit file is new on a fresh boot (tmpfs): a reload is only needed
    # when systemd already holds an older copy. The start is queued, not
    # awaited. If it does not hold, the runner calls this again without
    # TVROOT_EARLY once boot has settled.
    if [ "$WAS_LOADED" = loaded ]; then
        systemctl daemon-reload 2>/dev/null
    fi
    systemctl restart --no-block tvroot-bridge.service 2>/dev/null
    i=0
    while [ "$i" -lt 10 ] && [ "$(systemctl is-active tvroot-bridge.service 2>/dev/null)" != active ]; do
        sleep 1
        i=$((i + 1))
    done
else
    systemctl daemon-reload 2>/dev/null
    systemctl reset-failed tvroot-bridge.service >/dev/null 2>&1
    systemctl restart tvroot-bridge.service 2>/dev/null
fi
systemctl is-active tvroot-bridge.service 2>&1
exit 0
