#!/usr/bin/env bash
#
# openport-tunnel installer
#
# Installs the OpenPort client (from openport.pw) and sets up one
# always-on systemd service PER PORT you pass in, so each tunnel is
# independently monitored, restarted, and loggable.
#
# Usage:
#   sudo ./install.sh 22
#   sudo ./install.sh 22 25565 8080
#   sudo PORTS="22,25565,8080" ./install.sh
#
# Any valid TCP port (1-65535) is accepted — 22 (SSH), 25565 (Minecraft),
# 8080, 443, whatever you need. There's no fixed list to edit.
#
set -euo pipefail

SERVER_HOST="openport.pw"
SERVER_URL="https://${SERVER_HOST}"
INSTALL_DIR="/usr/local/openport"
BIN_LINK_DIR="/usr/local/bin"
SERVICE_TEMPLATE="/etc/systemd/system/openport@.service"
STATE_DIR="/etc/openport-tunnel"
PORTS_FILE="${STATE_DIR}/ports"

log()  { printf '\033[1;32m[openport]\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33m[openport]\033[0m %s\n' "$1" >&2; }
die()  { printf '\033[1;31m[openport]\033[0m %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------------
# 0. Must run as root (the service runs as root so it can bind/restart
#    reliably across reboots; use a dedicated user if you'd rather not).
# ---------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    die "Run this as root (e.g. 'sudo ./install.sh 22 25565')."
fi

if ! command -v systemctl >/dev/null 2>&1; then
    die "systemd (systemctl) not found. This installer targets systemd-based Linux distros."
fi

# ---------------------------------------------------------------------
# 1. Collect and validate ports from args and/or $PORTS
# ---------------------------------------------------------------------
RAW_PORTS=()
if [ "${PORTS:-}" != "" ]; then
    IFS=',' read -ra FROM_ENV <<< "$PORTS"
    RAW_PORTS+=("${FROM_ENV[@]}")
fi
RAW_PORTS+=("$@")

if [ "${#RAW_PORTS[@]}" -eq 0 ]; then
    die "No ports given. Usage: sudo ./install.sh 22 25565 8080  (or PORTS=22,25565 sudo ./install.sh)"
fi

declare -a PORTS_CLEAN=()
for p in "${RAW_PORTS[@]}"; do
    p="$(echo "$p" | tr -d '[:space:]')"
    [ -z "$p" ] && continue
    if ! [[ "$p" =~ ^[0-9]+$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
        die "Invalid port: '$p' (must be an integer 1-65535)."
    fi
    PORTS_CLEAN+=("$p")
done

# de-duplicate while preserving order
declare -A SEEN=()
declare -a PORTS_FINAL=()
for p in "${PORTS_CLEAN[@]}"; do
    if [ -z "${SEEN[$p]:-}" ]; then
        SEEN[$p]=1
        PORTS_FINAL+=("$p")
    fi
done

log "Will tunnel port(s): ${PORTS_FINAL[*]}"

# ---------------------------------------------------------------------
# 2. Make sure curl exists
# ---------------------------------------------------------------------
if ! command -v curl >/dev/null 2>&1; then
    log "Installing curl..."
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y && apt-get install -y curl
    elif command -v yum >/dev/null 2>&1; then
        yum install -y curl
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache curl
    else
        die "curl is missing and no supported package manager (apt/yum/apk) was found. Install curl manually and re-run."
    fi
fi

# ---------------------------------------------------------------------
# 3. Detect platform/arch for the correct core binary
# ---------------------------------------------------------------------
OS=$(uname -s 2>/dev/null || echo "Linux")
ARCH=$(uname -m 2>/dev/null || echo "x86_64")

if [ "$OS" = "Darwin" ]; then
    case "$ARCH" in
        arm64|aarch64) CORE_TARGET="rathole-darwin-arm64" ;;
        x86_64|amd64)  CORE_TARGET="rathole-darwin-x64" ;;
        *) die "Unsupported macOS architecture ($ARCH)." ;;
    esac
else
    case "$ARCH" in
        x86_64|amd64)      CORE_TARGET="openport-core-x86_64" ;;
        aarch64|arm64)     CORE_TARGET="openport-core-aarch64" ;;
        armv7*|armhf)      CORE_TARGET="openport-core-armhf" ;;
        armv6*|arm)        CORE_TARGET="openport-core-armel" ;;
        armv5*|armv4*)     CORE_TARGET="openport-core-armel" ;;
        mips|mipseb)       CORE_TARGET="openport-core-mips" ;;
        mipsel|mipsle)     CORE_TARGET="openport-core-mipsel" ;;
        riscv64)           CORE_TARGET="openport-core-riscv64" ;;
        i*86|x86)          CORE_TARGET="openport-core-i686" ;;
        *)                 CORE_TARGET="openport-core-x86_64" ;;
    esac
fi
log "Detected system: $OS $ARCH ($CORE_TARGET)"

# ---------------------------------------------------------------------
# 4. Stop any existing instances before replacing binaries
# ---------------------------------------------------------------------
if command -v pgrep >/dev/null 2>&1; then
    for PID in $(pgrep -f "$INSTALL_DIR/openport-core" 2>/dev/null || true); do
        kill "$PID" 2>/dev/null || true
    done
fi

mkdir -p "$INSTALL_DIR"

# ---------------------------------------------------------------------
# 5. Download CLI + core, verify checksums when published
# ---------------------------------------------------------------------
log "Downloading openport CLI..."
TMP_CLI=$(mktemp)
curl -fsSL "$SERVER_URL/openport" -o "$TMP_CLI"

log "Downloading openport core ($CORE_TARGET)..."
TMP_CORE=$(mktemp)
curl -fsSL "$SERVER_URL/client/$CORE_TARGET" -o "$TMP_CORE"

log "Verifying SHA-256 checksums..."
TMP_SUMS=$(mktemp)
if curl -fsSL "$SERVER_URL/checksums.sha256" -o "$TMP_SUMS" 2>/dev/null; then
    compute_hash() {
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$1" | awk '{print $1}'
        elif command -v shasum >/dev/null 2>&1; then
            shasum -a 256 "$1" | awk '{print $1}'
        elif command -v openssl >/dev/null 2>&1; then
            openssl dgst -sha256 "$1" | awk '{print $NF}'
        else
            echo ""
        fi
    }

    CLI_HASH=$(compute_hash "$TMP_CLI")
    CORE_HASH=$(compute_hash "$TMP_CORE")

    EXPECTED_CLI=$(grep -E "[[:space:]](openport|\./openport)$" "$TMP_SUMS" | awk '{print $1}' || true)
    EXPECTED_CORE=$(grep -E "[[:space:]]($CORE_TARGET|\./$CORE_TARGET|client/$CORE_TARGET)$" "$TMP_SUMS" | awk '{print $1}' || true)

    if [ -n "$EXPECTED_CLI" ] && [ -n "$CLI_HASH" ] && [ "$CLI_HASH" != "$EXPECTED_CLI" ]; then
        rm -f "$TMP_CLI" "$TMP_CORE" "$TMP_SUMS"
        die "SHA-256 checksum verification failed for openport CLI."
    fi
    if [ -n "$EXPECTED_CORE" ] && [ -n "$CORE_HASH" ] && [ "$CORE_HASH" != "$EXPECTED_CORE" ]; then
        rm -f "$TMP_CLI" "$TMP_CORE" "$TMP_SUMS"
        die "SHA-256 checksum verification failed for $CORE_TARGET."
    fi
    rm -f "$TMP_SUMS"
    log "Integrity verified (SHA-256 OK)."
else
    warn "Checksum file unavailable — skipping integrity verification."
fi

chmod +x "$TMP_CLI" "$TMP_CORE"
mv -f "$TMP_CLI" "$INSTALL_DIR/openport"
mv -f "$TMP_CORE" "$INSTALL_DIR/openport-core"

ln -sf "$INSTALL_DIR/openport" "$BIN_LINK_DIR/openport"
ln -sf "$INSTALL_DIR/openport-core" "$BIN_LINK_DIR/openport-core"

# ---------------------------------------------------------------------
# 6. Install a systemd TEMPLATE unit (openport@.service).
#    This is what makes "any port" possible: each port becomes its own
#    instance (openport@22, openport@25565, ...) instead of one service
#    hardcoded to port 22.
# ---------------------------------------------------------------------
log "Installing systemd template unit..."
cat > "$SERVICE_TEMPLATE" <<'EOF'
[Unit]
Description=OpenPort tunnel for port %i
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/openport %i
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
EOF

mkdir -p "$STATE_DIR"
touch "$PORTS_FILE"

systemctl daemon-reload

# ---------------------------------------------------------------------
# 7. Enable + start one instance per requested port
# ---------------------------------------------------------------------
for p in "${PORTS_FINAL[@]}"; do
    log "Enabling tunnel for port $p..."
    systemctl enable --now "openport@${p}.service"
    if ! grep -qx "$p" "$PORTS_FILE" 2>/dev/null; then
        echo "$p" >> "$PORTS_FILE"
    fi
done

sleep 2

echo ""
log "Done. Status and public endpoint per port:"
for p in "${PORTS_FINAL[@]}"; do
    echo ""
    echo "  --- port $p ---"
    systemctl status "openport@${p}.service" --no-pager -l | sed -n '1,5p' || true
    echo "  Follow logs with:  journalctl -u openport@${p}.service -f"
done

echo ""
log "To add another port later:   sudo ./install.sh <port>"
log "To see the assigned public endpoint for a port, check its logs above (or run: journalctl -u openport@<port>.service -n 50)"
