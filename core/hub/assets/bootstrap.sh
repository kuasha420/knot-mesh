#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh Zero-Setup Strand Onboarding Bootstrap
# Swarm: __SWARM_NAME__ | Anchor: __ANCHOR_HOST__:__ANCHOR_PORT__

C_RESET=$'\033[0m'
C_BOLD=$'\033[1m'
C_GREEN=$'\033[1;32m'
C_CYAN=$'\033[1;36m'
C_YELLOW=$'\033[1;33m'
C_RED=$'\033[1;31m'
C_DIM=$'\033[2m'

ANCHOR_HOST="__ANCHOR_HOST__"
ANCHOR_PORT="__ANCHOR_PORT__"
TOKEN="__TOKEN__"
PIN="__PIN__"
FP_SHORT="__FP_SHORT__"
INSTALL_DIR="$HOME/.local/share/knot-mesh"
BIN_DIR="$HOME/.local/bin"

echo -e "${C_CYAN}${C_BOLD}"
cat << 'EOF_BANNER'
  ██╗  ██╗███╗   ██╗ ██████╗ ████████╗   ███╗   ███╗███████╗███████╗██╗  ██╗
  ██║ ██╔╝████╗  ██║██╔═══██╗╚══██╔══╝   ████╗ ████║██╔════╝██╔════╝██║  ██║
  █████═╝ ██╔██╗ ██║██║   ██║   ██║█████╗██╔████╔██║█████╗  ███████╗███████║
  ██╔═██╗ ██║╚██╗██║██║   ██║   ██║╚════╝██║╚██╔╝██║██╔══╝  ╚════██║██╔══██║
  ██║ ╚██╗██║ ╚████║╚██████╔╝   ██║      ██║ ╚═╝ ██║███████╗███████║██║  ██║
  ╚═╝  ╚═╝╚═╝  ╚═══╝ ╚═════╝    ╚═╝      ╚═╝     ╚═╝╚══════╝╚══════╝╚═╝  ╚═╝
EOF_BANNER
echo -e "${C_RESET}${C_DIM}         Zero-Setup Strand Onboarding for Arch Linux / KDE Plasma 6 Wayland${C_RESET}\n"
echo -e "${C_CYAN}[•] Initiating onboarding to Anchor at ${C_BOLD}${ANCHOR_HOST}:${ANCHOR_PORT}${C_RESET}..."

# Step 1: Cryptographic TLS Fingerprint Pinning
echo -e "${C_CYAN}[•] Cryptographically verifying Anchor TLS certificate...${C_RESET}"
python3 -c '
import sys, socket, ssl, hashlib

host = sys.argv[1]
port = int(sys.argv[2])
expected_fp = sys.argv[3].lower()

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE

try:
    with socket.create_connection((host, port), timeout=10) as sock:
        with ctx.wrap_socket(sock, server_hostname=host) as ssock:
            der = ssock.getpeercert(binary_form=True)
            if not der:
                print("Error: Could not retrieve peer certificate", file=sys.stderr)
                sys.exit(1)
            fp = hashlib.sha256(der).hexdigest().lower()
            if not fp.startswith(expected_fp):
                print("SECURITY ALERT: Certificate mismatch! Expected " + expected_fp + ", received " + fp, file=sys.stderr)
                sys.exit(1)
            print("[✓] Anchor TLS verified: " + fp[:16] + "...")
except (OSError, ssl.SSLError, ValueError) as e:
    print("TLS verification failed: " + str(e), file=sys.stderr)
    sys.exit(1)
' "$ANCHOR_HOST" "$ANCHOR_PORT" "$FP_SHORT"

# Step 2: Download distribution bundle directly from Anchor over LAN
echo -e "${C_CYAN}[•] Downloading Knot Mesh bundle directly from Anchor over LAN...${C_RESET}"
mkdir -p "$INSTALL_DIR"
curl -kfsSL "https://${ANCHOR_HOST}:${ANCHOR_PORT}/dist/knot-mesh.tar.gz" | tar -xzf - -C "$(dirname "$INSTALL_DIR")"

# Step 3: Setup command symlinks and permissions
echo -e "${C_CYAN}[•] Configuring Knot binaries and permissions...${C_RESET}"
mkdir -p "$BIN_DIR"
ln -sf "$INSTALL_DIR/bin/knot" "$BIN_DIR/knot"
ln -sf "$INSTALL_DIR/bin/knot-installer" "$BIN_DIR/knot-installer"
ln -sf "$INSTALL_DIR/bin/knot-autounlock" "$BIN_DIR/knot-autounlock"
ln -sf "$INSTALL_DIR/bin/knot-agent" "$BIN_DIR/knot-agent"
ln -sf "$INSTALL_DIR/bin/knot-stripd" "$BIN_DIR/knot-stripd"
chmod +x "$INSTALL_DIR/bin/knot" "$INSTALL_DIR/bin/knot-installer" "$INSTALL_DIR/bin/knot-autounlock" "$INSTALL_DIR/bin/knot-agent" "$INSTALL_DIR/bin/knot-stripd"
chmod +x "$INSTALL_DIR/core/installer/display.sh" "$INSTALL_DIR/core/installer/enroll.py"

export PATH="$BIN_DIR:$PATH"

# Pre-authenticate sudo credentials if available so background system setup succeeds seamlessly
if command -v sudo >/dev/null; then
  sudo_test_out=""
  if ! sudo_test_out="$(sudo -n true 2>&1)"; then
    if [ -r /dev/tty ]; then
      echo -e "${C_CYAN}[•] Root privileges requested to configure OpenSSH and system services...${C_RESET}"
      if ! sudo -v </dev/tty; then
        echo -e "${C_YELLOW}[!] Notice: Sudo authentication cancelled. Continuing with user-level setup...${C_RESET}"
      fi
    fi
  fi
fi

# Step 4: Execute enrollment handshake
echo -e "${C_CYAN}[•] Submitting Strand enrollment to Anchor...${C_RESET}"
"$BIN_DIR/knot-installer" join "${ANCHOR_HOST}:${ANCHOR_PORT}" "$TOKEN" --auto

echo -e "\n${C_GREEN}${C_BOLD}[✓] Success! This device is now onboarded and paired with the Swarm Anchor.${C_RESET}\n"
