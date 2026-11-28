#!/bin/sh
# tvroot module: hosts-block
#
# Pin Samsung's telemetry upload host to loopback on the device itself, ahead of
# any nameserver. One hostname, chosen because it is measured rather than
# suspected: `lcprd1.samsungcloudsolution.net` is where data-service POSTs the
# MonitorData.txt bodies (120 HTTP destinations in its ConfigFile.txt).
#
# WHY A BIND MOUNT AND NOT AN EDIT
# The rootfs is `vdfs ro`; root cannot write /etc/hosts (`test -w` fails), and
# that is what makes this safe rather than merely possible - nothing in this
# module ever writes to a system partition. `mount --bind` works over the
# read-only root anyway (measured rc=0 on T-RSMFUABC-0090), and a mount is
# kernel state: a power cycle removes it by itself. The failure mode of this
# module is therefore "telemetry resumes", never "the set will not boot".
#
# WHY THIS BEATS THE ROUTER
# /etc/nsswitch.conf is `hosts: files dns`, so the file is consulted before any
# nameserver - including the 8.8.8.8 fallback in /etc/resolv.conf, which lets
# the set route around LAN DNS filtering whenever the first server refuses a
# name. A pinned name never reaches either server.
#
# NO FLUSH, NO RESTART
# libnss_files opens /etc/hosts on every lookup and the image runs no caching
# resolver (nscd, systemd-resolved, unbound, dnsmasq: all absent, measured).
# Appending one line to the mounted file made the next `getent` answer
# 127.0.0.1 in the same session, repeatedly, and unmounting returned it to NO
# ANSWER. Only an application that caches a resolved address in its own memory
# would lag; data-service does not - its curlresolvehosterr counter increments
# per attempt, so it re-resolves every upload cycle.
#
# REGENERATED, NEVER ACCUMULATED
# The bind is unmounted first, so the base copy comes from the image rather than
# from our own output; repeated boots cannot pile up lines and a firmware update
# that changes /etc/hosts is picked up. The vendor file is not boilerplate: it
# carries 10.248.249.13 BALLIE_INFOTAINMENT_BOARD and 10.248.249.16
# BALLIE_DRIVE_BOARD, internal entries this firmware shares with an infotainment
# build. A module that wrote a fresh three-line file would silently delete them.
#
# FAILS OPEN
# If the base file cannot be read, the block file cannot be built, or localhost
# has vanished from it, the mount is skipped and the set resolves names
# normally. That validation is the whole safety story: a broken /etc/hosts would
# degrade name resolution TV-wide, so it is checked before it is installed, not
# after. Nothing here calls systemctl, touches the network, or waits - the boot
# chain is serial and a hanging module delays every module after it.
#
# SMACK IS NOT A FACTOR, MEASURED
# Neither /etc/hosts nor any path under /opt/usr/share/selfroot carries a
# security.SMACK64 xattr on this build, so the bind-mounted inode is labelled
# exactly as the vendor one. Mode is forced to 0644 to match the original.
#
# Adding a name: it needs a measured upload and a press test, not a guess.
# Wildcards would take out features the owner uses - *.samsungcloudsolution.com
# carries mobile-remote pairing and the Smart Hub notice feed.
#
# Disabled state: touch <module dir>/disabled
# Undo (run once as root, no reboot): umount /etc/hosts; rm -f \
#   /opt/usr/share/selfroot/hosts.block /opt/usr/share/selfroot/hosts.base
TARGET=/etc/hosts
DIR=/opt/usr/share/selfroot
BASE=$DIR/hosts.base
BLOCK=$DIR/hosts.block
NAMES="
lcprd1.samsungcloudsolution.net
"
log() { printf 'hosts-block: %s\n' "$1"; }

[ -f "$TARGET" ] || { log "ABORT $TARGET is missing - nothing mounted"; exit 1; }
[ -d "$DIR" ] || { log "ABORT $DIR not mounted yet"; exit 1; }

# Rebuild from the image's own file, never from our previous output.
if grep -q ' /etc/hosts ' /proc/mounts; then
    umount "$TARGET" 2>/dev/null || { log "ABORT stale bind will not unmount - not touching it"; exit 1; }
    log "unmounted the previous bind to rebuild from the image file"
fi
cp "$TARGET" "$BASE" 2>/dev/null || { log "ABORT could not copy $TARGET"; exit 1; }

# A newline first: the vendor file may lack a trailing one, and a pinned name
# glued onto the last vendor line would corrupt both.
{ cat "$BASE"; printf '\n'; } > "$BLOCK" 2>/dev/null || { log "ABORT could not build $BLOCK"; exit 1; }
for n in $NAMES; do
    grep -q "[[:space:]]$n" "$BLOCK" || printf '127.0.0.1\t%s\n' "$n" >> "$BLOCK"
done

chmod 644 "$BLOCK" 2>/dev/null
if ! grep -q 'localhost' "$BLOCK"; then
    log "ABORT built file has no localhost entry - refusing to install it"
    exit 1
fi
BASEN=$(wc -l < "$BASE" 2>/dev/null | tr -d ' ')
BLOCKN=$(wc -l < "$BLOCK" 2>/dev/null | tr -d ' ')
[ -n "$BASEN" ] && [ -n "$BLOCKN" ] && [ "$BLOCKN" -ge "$BASEN" ] || {
    log "ABORT block file ($BLOCKN lines) is shorter than the vendor file ($BASEN)"
    exit 1
}

mount --bind "$BLOCK" "$TARGET" || { log "ABORT mount --bind failed"; exit 1; }
grep -q ' /etc/hosts ' /proc/mounts || { log "ABORT mounted but absent from /proc/mounts"; exit 1; }

# Checks below stay inside the files backend on purpose: a name that is NOT in
# the file would fall through to DNS and could stall the chain on an unreachable
# nameserver. Pinned names and localhost answer from the file alone.
FIRST=$(printf '%s\n' $NAMES | head -1)
PINNED=$(getent hosts "$FIRST" 2>/dev/null | head -1)
LOCAL=$(getent hosts localhost 2>/dev/null | head -1)
log "installed: $BLOCK -> $TARGET ($(grep -c ' /etc/hosts ' /proc/mounts) mount)"
log "pinned $FIRST -> ${PINNED:-getent unavailable}"
log "localhost still resolves -> ${LOCAL:-NOTHING}"
[ -n "$LOCAL" ] || log "WARNING localhost did not resolve; check with a key press"
