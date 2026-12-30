#!/usr/bin/env bash
#
# openport-tunnel uninstaller
# Stops and removes every openport@<port> instance, the template unit,
# the binaries, and the PATH lines added for them.
#
set -euo pipefail

STATE_DIR="/etc/openport-tunnel"
PORTS_FILE="${STATE_DIR}/ports"
SERVICE_TEMPLATE="/etc/systemd/system/openport@.service"
INSTALL_DIR="/usr/local/openport"

log()  { printf '\033[1;32m[openport]\033[0m %s\n' "$1"; }

if [ "$(id -u)" -ne 0 ]; then
    echo "Run this as root (e.g. 'sudo ./uninstall.sh')." >&2
    exit 1
fi

log "Stopping and disabling tunnel services..."
if [ -f "$PORTS_FILE" ]; then
    while IFS= read -r p; do
        [ -z "$p" ] && continue
        systemctl disable --now "openport@${p}.service" 2>/dev/null || true
    done < "$PORTS_FILE"
fi

# Catch any instance not tracked in the ports file, just in case.
for unit in $(systemctl list-units --all --plain --no-legend 'openport@*.service' 2>/dev/null | awk '{print $1}'); do
    systemctl disable --now "$unit" 2>/dev/null || true
done

rm -f "$SERVICE_TEMPLATE"
systemctl daemon-reload

log "Killing any running openport-core processes..."
pkill -f "$INSTALL_DIR/openport-core" 2>/dev/null || true

log "Removing binaries and symlinks..."
rm -rf "$INSTALL_DIR"
rm -f /usr/local/bin/openport /usr/local/bin/openport-core

log "Removing state directory..."
rm -rf "$STATE_DIR"

log "Done. OpenPort tunnels and binaries have been removed."
echo "If you added a PATH line manually to a shell rc file, remove it yourself."
