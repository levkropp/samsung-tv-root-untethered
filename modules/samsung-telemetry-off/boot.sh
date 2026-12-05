#!/bin/sh
# tvroot module: samsung-telemetry-off
# Masks Samsung's telemetry/account/update units and kills the ACR service
# app, the Bixby/voice stack, SSO and CIS processes at every boot, then
# supervises two loops via systemd (see below).
#
# WHY SYSTEMD SUPERVISION (learned live 2026-10-10): background shell loops
# spawned from the boot chain die young - orphaned grandchildren of the
# short-lived tarlauncher/sdb shells get reaped (session/cgroup cleanup),
# so PID-file singletons kept vanishing. systemd owns these instead:
# unit files live in /run/systemd/system (tmpfs, rewritten every boot),
# Restart=always with burst limits, and the loops stay dormant (not exit)
# while the module is disabled so supervision never hot-loops.
#
# Two kill classes:
# - systemd units (data-service, pushd, bms, appbinary-manager): mask
#   --runtime + stop. Matching .path watchers stopped too.
# - Tizen apps (acr-service-app, voice-*, bixby-*, ssoservice, CIS):
#   children of launchpad-process-pool; aul relaunches kills within ~20s
#   and de-preloading does not stop it, so voice binaries live renamed
#   and a 30s watchdog reaps the rest. csfs is EXCLUDED (SmartHub home UI
#   framework, demand-launched legitimately - decompiled to confirm).
# - org.tizen.voice-app is neither renamed nor killed (1.2.6):
#   app-context-manager (/etc/tvctx-manager/appctx-config.json, rule
#   voice-app.recovery) relaunches it on every stop. A kill, or a launch
#   failing on the renamed binary, counts as a stop, so it looped ~1
#   launch/s. It is deactivated in pkgmgr instead: amd refuses the launch
#   before forking, so no stop is seen. The binary stays in place so a
#   re-enabled app idles instead of looping.
# - acr, bixby-prov, cis-api-service-app and ssoservice are deactivated
#   the same way (1.2.7). Their package rows carry app_autorestart=true,
#   so amd relaunched each one within a second of every kill and the
#   watchdog killed all four every 30 s, for ever (seen on an S95F,
#   T-RSMFDEUC-0090: a 12 MB watchdog log after two weeks). The vendor
#   units that launch them through app_launcher are masked as well, since
#   ssoservice.service (Restart=on-failure, RestartSec=3) would otherwise
#   retry the refused launch in a loop, and its .busname unit starts it on
#   any D-Bus call. bixby-prov also gets its vendor opt-out file.
#   ssoservice is the Samsung account service: with it off, anything that
#   needs the account fails instead of starting it on demand.
# - data-service's two .busname units are masked too (1.2.7). Left
#   active, calls to org.tizen.tv.logger hung instead of failing:
#   hdmicec-service logs each volume key with a synchronous call there,
#   so CEC volume steps were 3 s apart (seen on an S95F, T-RSMFDEUC-0090).
# NEVER match our own shell: collect PIDs first, then kill excluding $$,
# PID 1 and the launchpad pool. (pkill -f once matched the runner's own
# sh -c cmdline and cut its own transport mid-run.)
#
# Note (1.2.3): the old TVPlus/Disney hijack loop is gone. It ran a PS scan
# every 2 s and launched the manager on any "tvplus|deeplink|disney" match,
# which interrupted playback and kept the CPU busy. The manager is opened
# by the user, not by sniffing other apps.
#
# Manager visibility: the agent (SMACK User::Pkg::*) only reads
# User::App::Shared files here; the readable label is re-applied below.
# UEP: interpreters may only run scripts via stdin (cat file | bash),
# never as script-file arguments - the unit files use sh -c 'cat | bash'.
#
# Disabled state: touch <module dir>/disabled (loops go dormant <30s,
# services stopped; revival needs a reboot) - or toggle in the manager.
# Undo units (run once as root): systemctl unmask --runtime <unit>
# Undo voice-app (persistent): pkgcmd -A -t app -n org.tizen.voice-app --global
# The four apps deactivated since 1.2.7 are recorded in $DEACTIVATED and
# re-activated by the watchdog within 30 s of the module being disabled
# (the boot runner skips a disabled module, so it cannot be done at boot;
# the branch below only covers a manual run). Disabled with the watchdog
# not running: pkgcmd -A -t app -n <appid> --global for each line.
#
# Stops are queued with --no-block: the module loop runs inside the boot
# agent's sdb session, and a blocking stop on a unit that is still
# activating (appbinary-manager sat in "deactivating") held that session
# for minutes, so the chain timed out and re-ran and the bridge was
# unusable. The runtime masks already prevent restarts.
MODULE_DIR=${MODULE_DIR:-/opt/usr/share/selfroot/modules/samsung-telemetry-off}
EVIDENCE=${EVIDENCE:-/home/owner/share/tmp/sdk_tools/selfroot-evidence}
UI=/home/owner/share/tmp/sdk_tools/selfroot-ui/modules
# App ids this module deactivated, one per line, so disabling it can undo them.
DEACTIVATED=/opt/usr/share/selfroot/.samsung-telemetry-off-deactivated-apps
AUTORESTART_APPS="com.samsung.tv.acr com.samsung.tv.bixby-prov com.samsung.tv.cis-api-service-app org.tizen.ssoservice"
# pkgcmd -D/-A on one app id. Which flag takes effect depends on where the
# module loop runs: on an S95F (Tizen 9), from the AT-HUB hook `--uid 5001`
# reports ok and changes nothing and only `--global` flips app_disable,
# while in the boot agent's sdb session `--uid 5001` is the one that works;
# on a Q60B (Tizen 6.5), from a host-driven root session, `--global` is the
# one that reports ok and changes nothing. Either flag can therefore
# return success without doing anything, so both are always run: they
# request the same state, making the inert one harmless. app_disabled()
# checks the real row and gates every log/record line below.
# pkgcmd fails with "Failed to get appinfo" when the app is already in
# that state; that error is ignored here.
app_state() {
    pkgcmd "$1" -t app -n "$2" --global >/dev/null 2>&1
    pkgcmd "$1" -t app -n "$2" --uid 5001 >/dev/null 2>&1
    return 0
}
app_disabled() {
    [ "$(sqlite3 /opt/dbspace/.pkgmgr_parser.db \
        "select app_disable from package_app_info where app_id=\"$1\";" \
        2>/dev/null)" = "true" ]
}
chsmack -r -a 'User::App::Shared' /opt/usr/share/selfroot/modules 2>/dev/null

# 1.2.3 cleanup: remove the legacy hijack unit on upgrade. /run is tmpfs, so
# this only matters when the module is re-run without a reboot; a reboot
# would have cleared it anyway.
systemctl stop tvroot-hijack.service >/dev/null 2>&1
rm -f /run/systemd/system/tvroot-hijack.service >/dev/null 2>&1
systemctl reset-failed tvroot-hijack.service >/dev/null 2>&1

if [ -s "$UI/disabled/samsung-telemetry-off" ] || { [ -f "$MODULE_DIR/disabled" ] && [ ! -s "$UI/enabled/samsung-telemetry-off" ]; }; then
    systemctl stop tvroot-watchdog.service tvroot-hijack.service >/dev/null 2>&1
    if [ -s "$DEACTIVATED" ]; then
        while IFS= read -r a; do
            case "$a" in ""|*[!A-Za-z0-9._-]*) continue ;; esac
            app_state -A "$a"
            app_disabled "$a" || echo "re-activated $a"
        done < "$DEACTIVATED"
        rm -f "$DEACTIVATED"
    fi
    exit 0
fi

# vendor opt-out switches (negated ConditionPathExists - persistent).
OPTOUT=/opt/usr/share/systemd/system
mkdir -p $OPTOUT 2>/dev/null
for o in bms org.tizen.voice-app com.samsung.tv.ondevice-voice com.samsung.tv.bixby-prov; do
    touch $OPTOUT/$o 2>/dev/null
done
# (Also found, unused: bms honors /run/user/5001/bms_block, creatable
# even without root.)
# data-service owns org.tizen.tv.logger and org.tizen.tv.dataservice. With
# the service masked, their .busname units stay "running" with nothing
# behind them, so every caller blocks until its D-Bus timeout. Masked and
# stopped, the names are gone and callers get an error at once.
for b in org.tizen.tv.logger.busname \
         org.tizen.tv.dataservice.busname; do
    systemctl mask --runtime "$b" >/dev/null 2>&1
    systemctl stop --no-block "$b" >/dev/null 2>&1
done
for u in data-service \
         pushd \
         bms \
         appbinary-manager; do
    systemctl mask --runtime "$u.service" >/dev/null 2>&1
    systemctl stop --no-block "$u.service" >/dev/null 2>&1
    printf '%s -> %s\n' "$u" "$(systemctl is-active "$u.service" 2>&1)"
done
for p in bms.path \
         com.samsung.tv.ondevice-voice.path \
         org.tizen.voice-app.path \
         slive-provider-daemon.path; do
    systemctl mask --runtime "$p" >/dev/null 2>&1
    systemctl stop --no-block "$p" >/dev/null 2>&1
done
# launchers of the auto-restarting apps (see header): each unit only runs
# app_launcher -s <app id>, which the deactivation below makes fail.
for u in com.samsung.tv.bixby-prov.path \
         com.samsung.tv.bixby-prov.service \
         com.samsung.tv.cis-api-service-app.service \
         org.tizen.tv.ssoservice.server.busname \
         org.tizen.ssoservice.service; do
    systemctl mask --runtime "$u" >/dev/null 2>&1
    systemctl stop --no-block "$u" >/dev/null 2>&1
done
# Deactivate before the sweep below kills them, so amd refuses the
# auto-restart instead of forking a new process.
for a in $AUTORESTART_APPS; do
    app_state -D "$a"
    if app_disabled "$a"; then
        echo "deactivated $a"
        grep -qx "$a" "$DEACTIVATED" 2>/dev/null || echo "$a" >> "$DEACTIVATED"
    fi
done
# voice-app: deactivate, and undo the rename done by <= 1.2.5 (see header).
app_state -D org.tizen.voice-app
app_disabled org.tizen.voice-app && echo "deactivated org.tizen.voice-app"
VA=/opt/usr/apps/org.tizen.voice-app/bin/voice-app
[ -f "$VA.tvroot-disabled" ] && [ ! -e "$VA" ] && mv "$VA.tvroot-disabled" "$VA" 2>/dev/null && echo "restored $VA"
# binary rename floor: voice binaries stay renamed so aul launches fail.
for b in /opt/usr/apps/com.samsung.tv.ondevice-voice/bin/ondevice-voice \
         /opt/usr/apps/org.tizen.voice-client/bin/stt-client \
         /opt/usr/apps/org.tizen.voice-client/bin/voice-client \
         /opt/usr/apps/com.samsung.tv.vif/bin/voice-interaction-framework \
         /opt/usr/apps/com.samsung.tv.bixbycapsuleviewer/bin/bixbycapsuleviewer; do
    [ -f "$b" ] && mv "$b" "$b.tvroot-disabled" 2>/dev/null && echo "renamed $b"
done
PATTERNS="acr-service-app|ondevice-voice|voice-client|voice-interaction|bixbycapsuleviewer|bixby-prov|ssoservice|bms-service|voice-instant-app|voiceassistant-music|mybixby|wakeup-engine-bixby|iacr|cis-api-service-app"
POOL=$(ps -ef | grep "launchpad-process-pool" | grep -v grep | tr -s " " | cut -d" " -f2 | head -1)
sweep() {
    PIDS=$(ps -ef | grep -E "$PATTERNS" | grep -v grep | tr -s " " | cut -d" " -f2)
    for pid in $PIDS; do
        if [ "$pid" != "$$" ] && [ "$pid" != "1" ] && [ "$pid" != "$POOL" ]; then
            cmd=$(tr '\0' ' ' </proc/$pid/cmdline 2>/dev/null | cut -c1-60)
            kill -9 "$pid" >/dev/null 2>&1 && echo "killed $pid $cmd"
        fi
    done
}
sweep
# supervised loop (unit file below runs this via cat|bash for UEP).
WD=/opt/usr/share/selfroot/modules/samsung-telemetry-off/watchdog.sh
RD=/run/systemd/system
cat > $RD/tvroot-watchdog.service <<EOF
[Unit]
Description=TVRoot telemetry watchdog
DefaultDependencies=false
[Service]
Type=simple
ExecStart=/bin/sh -c 'cat $WD | MODULE_DIR=$MODULE_DIR EVIDENCE=$EVIDENCE bash'
Restart=always
RestartSec=5
StartLimitIntervalSec=60
StartLimitBurst=3
EOF
systemctl daemon-reload 2>/dev/null
systemctl restart tvroot-watchdog.service 2>/dev/null
systemctl is-active tvroot-watchdog.service 2>&1
exit 0
