#!/bin/sh
# tvroot watchdog loop: reaps telemetry respawns every 30s. Run supervised
# (tvroot-watchdog.service runs this via cat|bash - never as a script-file
# argument, UEP forbids that). Goes dormant while the module is disabled
# (never exits - supervision would hot-loop restarts) and re-activates the
# apps boot.sh deactivated.
# Env: MODULE_DIR, EVIDENCE (set by the unit file).
PATTERNS="acr-service-app|ondevice-voice|voice-client|voice-interaction|bixbycapsuleviewer|bixby-prov|ssoservice|bms-service|voice-instant-app|voiceassistant-music|mybixby|wakeup-engine-bixby|iacr|cis-api-service-app"
POOL=$(ps -ef | grep "launchpad-process-pool" | grep -v grep | tr -s " " | cut -d" " -f2 | head -1)
UI=/home/owner/share/tmp/sdk_tools/selfroot-ui/modules
LOG="$EVIDENCE/module-samsung-telemetry-off-watchdog.log"
# App ids boot.sh deactivated in pkgmgr, one per line (see boot.sh).
DEACTIVATED=/opt/usr/share/selfroot/.samsung-telemetry-off-deactivated-apps
# Both pkgcmd scopes are always tried (either can report success without
# changing anything depending on context - see boot.sh), and the row is
# checked in pkgmgr before anything is logged.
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
while true; do
    if [ -s "$UI/disabled/samsung-telemetry-off" ] || { [ -f "$MODULE_DIR/disabled" ] && [ ! -s "$UI/enabled/samsung-telemetry-off" ]; }; then
        # Undo the persistent pkgmgr deactivations here: the boot runner
        # skips a disabled module, so boot.sh never gets the chance.
        if [ -s "$DEACTIVATED" ]; then
            while IFS= read -r a; do
                case "$a" in ""|*[!A-Za-z0-9._-]*) continue ;; esac
                app_state -A "$a"
                if ! app_disabled "$a"; then
                    echo "$(date '+%T') watchdog re-activated $a (module disabled)" >> "$LOG"
                fi
            done < "$DEACTIVATED"
            rm -f "$DEACTIVATED"
        fi
        sleep 30; continue
    fi
    PIDS=$(ps -ef | grep -E "$PATTERNS" | grep -v grep | tr -s " " | cut -d" " -f2)
    for pid in $PIDS; do
        if [ "$pid" != "$$" ] && [ "$pid" != "1" ] && [ "$pid" != "$POOL" ]; then
            cmd=$(tr '\0' ' ' </proc/$pid/cmdline 2>/dev/null | cut -c1-60)
            kill -9 "$pid" >/dev/null 2>&1 && echo "$(date '+%T') watchdog killed $pid $cmd" >> "$LOG"
        fi
    done
    # A process that keeps respawning adds a line every 30 s: keep the log
    # bounded (last 2000 lines once it passes 1 MiB).
    if [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then
        tail -n 2000 "$LOG" > "$LOG.tmp" 2>/dev/null && cat "$LOG.tmp" > "$LOG"
        rm -f "$LOG.tmp"
    fi
    sleep 30
done
