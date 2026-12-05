#!/bin/sh
# tvroot boot runner (module at-hub-persistence). Invoked as root by the
# /opt/etc/parseinfo.sh gawk hook at every boot (AT-HUB.service), and safe
# to run manually. The hook already did the vendor target_version write.
# UEP: run via stdin (cat runner.sh | bash), never as a script-file argument.
#
# This replaces the module-runner role of the old ghservice boot agent
# chain (build.py LAUNCH_SH): proof write, SMACK labels on the evidence
# dir, UI override snapshot, then every enabled module's boot.sh.
MOD=/opt/usr/share/selfroot/modules/at-hub-persistence
EV=${EVIDENCE:-/home/owner/share/tmp/sdk_tools/selfroot-evidence}
UI_ROOT=/home/owner/share/tmp/sdk_tools/selfroot-ui
UI_MODS=$UI_ROOT/modules
UI_STATE=/tmp/selfroot-module-state
BOOT_TS=$(date '+%Y-%m-%d %H:%M:%S')

# self-disable: the module's own disabled flag skips tvroot management for
# this boot (the hook's vendor write is unconditional and unaffected).
if [ -f "$MOD/disabled" ]; then
    mkdir -p "$EV" 2>/dev/null
    echo "$BOOT_TS at-hub-persistence disabled - runner skipped" >> "$EV/modules.log" 2>/dev/null
    exit 0
fi

# proof + evidence dir (AT-HUB context is already uid 0 - no chain needed)
mkdir -p "$EV" 2>/dev/null
chmod 0777 "$EV" 2>/dev/null
chsmack -a _ "$EV" 2>/dev/null
{
    echo "SELFROOT-PROOF uid=$(id -u) gid=$(id -g) via=at-hub-$(cat /proc/self/attr/current 2>/dev/null | tr -d '\n')"
    echo "$BOOT_TS boot runner start (uptime $(cut -d. -f1 /proc/uptime 2>/dev/null)s)"
} > /tmp/selfroot-proof.txt
chsmack -a _ /tmp/selfroot-proof.txt 2>/dev/null
cp /tmp/selfroot-proof.txt "$EV/selfroot-proof.txt" 2>/dev/null
chmod 666 "$EV/selfroot-proof.txt" 2>/dev/null
chsmack -a _ "$EV/selfroot-proof.txt" 2>/dev/null
# manager-app compat: agent.log keeps the User::App::Shared label (the
# manager app can append to it but cannot create or relabel files).
touch "$EV/agent.log" 2>/dev/null
chmod 666 "$EV/agent.log" 2>/dev/null
chsmack -a 'User::App::Shared' "$EV/agent.log" 2>/dev/null
echo "$BOOT_TS at-hub runner: uid=$(id -u) ctx=$(cat /proc/self/attr/current 2>/dev/null | tr -d '\n')" >> "$EV/at-hub.log"

# UI override snapshot (same semantics as the old launch.sh runner):
# non-empty markers only; explicit enable beats a module's disabled flag.
mkdir -p "$UI_MODS/enabled" "$UI_MODS/disabled" 2>/dev/null
chmod 0777 "$UI_MODS" "$UI_MODS/enabled" "$UI_MODS/disabled" 2>/dev/null
chsmack -r -a _ "$UI_MODS" 2>/dev/null
# Markers must stay User::App::Shared or the manager (User::Pkg::*) cannot
# toggle them (UnauthorizedAccessException).
for marker in "$UI_ROOT"/safe-mode "$UI_MODS"/enabled/* "$UI_MODS"/disabled/*; do
    [ -f "$marker" ] && chsmack -a 'User::App::Shared' "$marker" 2>/dev/null
done
# The directories too: creating or deleting a marker (a module toggled for
# the first time, the safe-mode file) needs write on the directory label.
# Transmute, so what the manager creates stays User::App::Shared.
for d in "$UI_ROOT" "$UI_MODS" "$UI_MODS/enabled" "$UI_MODS/disabled"; do
    chsmack -a 'User::App::Shared' -t "$d" 2>/dev/null
done
# The manager reads modules.log and the module logs; they carry this
# runner's label unless relabeled (existing files keep it across boots).
share_logs() {
    for l in "$EV"/modules.log "$EV"/module-*.log; do
        [ -f "$l" ] && chsmack -a 'User::App::Shared' "$l" 2>/dev/null
    done
}

# Safe mode: the flag file, or the manager's STATUS-page toggle, skips every
# module (the bridge included) for this boot. Undo it from the manager, or
# rm the file from an sdb shell (the directory is world-writable).
SAFE=""
[ -f /opt/usr/share/selfroot/safe-mode ] && SAFE="flag file"
[ -f "$UI_ROOT/safe-mode" ] && SAFE="manager toggle"
if [ -n "$SAFE" ]; then
    echo "$(date) safe mode ($SAFE) - modules skipped" >> "$EV/modules.log"
    share_logs
    exit 0
fi
rm -rf "$UI_STATE"
mkdir -p "$UI_STATE/enabled" "$UI_STATE/disabled"
for state in enabled disabled; do
    for marker in "$UI_MODS/$state/"*; do
        [ -s "$marker" ] || continue
        touch "$UI_STATE/$state/$(basename "$marker")"
    done
done

# One module's boot.sh, unless it is disabled (UI marker or its own flag;
# an explicit UI enable beats the flag).
MODS=/opt/usr/share/selfroot/modules
run_module() {
    mid=$1
    m="$MODS/$mid/"
    if [ -f "$UI_STATE/disabled/$mid" ] || { [ -f "$m/disabled" ] && [ ! -f "$UI_STATE/enabled/$mid" ]; }; then
        echo "$(date) skip $mid (disabled)" >> "$EV/modules.log"
        return
    fi
    [ -f "$m/boot.sh" ] || return
    echo "$(date) run $mid (at-hub${2:+, $2})" >> "$EV/modules.log"
    ( cd "$m" && cat "$m/boot.sh" | MODULE_DIR="$m" EVIDENCE="$EV" TVROOT_EARLY="$2" bash ) > "$EV/module-$mid.log" 2>&1
    echo "$(date) $mid exit=$?" >> "$EV/modules.log"
}

# The bridge goes first, before the gate below, so management access is
# there seconds after boot instead of minutes. With "early" its boot.sh
# only queues the start. It runs in the background: if it hung anyway,
# the gate and the module loop below would still run, and the loop starts
# the bridge the plain way whenever it is not active by then.
[ -d "$MODS/bridge-service" ] && run_module bridge-service early &

# Boot-settle gate: AT-HUB fires at starter.target while activation jobs
# are still queued; `systemctl stop` on a mid-activation unit BLOCKS until
# that job drains (obs live: module loop stretched to ~2.5 min on 1720.7).
# Proof, labels and the bridge above are safe early; unit-touching modules
# wait for the systemd job queue to empty (or a 150s cap) first.
i=0
while [ "$i" -lt 30 ] && [ "$(systemctl list-jobs --no-pager 2>/dev/null | wc -l)" -gt 1 ]; do
    sleep 5
    i=$((i + 1))
done
if [ "$i" -gt 0 ]; then
    echo "$(date "+%Y-%m-%d %H:%M:%S") runner: waited $((i * 5))s for boot jobs to drain" >> "$EV/at-hub.log"
fi

# module loop. Telemetry modules mask their units - all idempotent.
# Skip this module: boot.sh here is an installer, not a per-boot action.
# The bridge runs again only if the early start did not hold (a restart
# would drop a session that is already connected).
if [ -d "$MODS" ]; then
    for m in "$MODS"/*/; do
        [ -d "$m" ] || continue
        mid=$(basename "$m")
        [ "$mid" = "at-hub-persistence" ] && continue
        if [ "$mid" = "bridge-service" ] && [ "$(systemctl is-active tvroot-bridge.service 2>/dev/null)" = active ]; then
            continue
        fi
        run_module "$mid"
    done
fi
share_logs
sync
exit 0
