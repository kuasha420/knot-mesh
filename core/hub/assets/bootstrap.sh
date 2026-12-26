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
TLS_DIR="$HOME/.config/knot/tls"
HUB_CERT="$TLS_DIR/hub.crt"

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

# Step 1: Cryptographic TLS Fingerprint Pinning & PEM Persistence
echo -e "${C_CYAN}[•] Cryptographically verifying Anchor TLS certificate...${C_RESET}"
python3 -c '
import os, sys, socket, ssl, hashlib

host = sys.argv[1]
port = int(sys.argv[2])
expected_fp = sys.argv[3].lower()
cert_out = sys.argv[4]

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
            os.makedirs(os.path.dirname(cert_out), mode=0o700, exist_ok=True)
            pem = ssl.DER_cert_to_PEM_cert(der)
            with open(cert_out, "w", encoding="utf-8") as cf:
                cf.write(pem)
            os.chmod(cert_out, 0o644)
            print("[✓] Anchor TLS verified & pinned: " + fp[:16] + "... -> " + cert_out)
except (OSError, ssl.SSLError, ValueError) as e:
    print("TLS verification failed: " + str(e), file=sys.stderr)
    sys.exit(1)
' "$ANCHOR_HOST" "$ANCHOR_PORT" "$FP_SHORT" "$HUB_CERT"

# Step 2: Download distribution bundle directly from Anchor over LAN (pinned TLS)
echo -e "${C_CYAN}[•] Downloading Knot Mesh bundle directly from Anchor over LAN...${C_RESET}"
mkdir -p "$INSTALL_DIR"
curl --cacert "$HUB_CERT" -fsSL "https://${ANCHOR_HOST}:${ANCHOR_PORT}/dist/knot-mesh.tar.gz" | tar -xzf - -C "$(dirname "$INSTALL_DIR")"

# Step 3: Setup command symlinks and permissions
echo -e "${C_CYAN}[•] Configuring Knot binaries and permissions...${C_RESET}"
mkdir -p "$BIN_DIR"
BIN_NAMES=(
  "knot"
  "knot-installer"
  "knot-agent"
  "knot-hub"
  "knot-autounlock"
  "knot-stripd"
  "knot-vmon-keepalive"
  "knot-vmon-patch-krdp"
)
for bin_name in "${BIN_NAMES[@]}"; do
  if [ -f "$INSTALL_DIR/bin/$bin_name" ]; then
    chmod +x "$INSTALL_DIR/bin/$bin_name"
    ln -sf "$INSTALL_DIR/bin/$bin_name" "$BIN_DIR/$bin_name"
  fi
done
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
