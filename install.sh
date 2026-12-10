#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-/opt/mdadm-ntfy}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

install -d -m 0755 "$INSTALL_DIR"
install -m 0755 "${SCRIPT_DIR}/mdadm-ntfy.sh" "${INSTALL_DIR}/mdadm-ntfy.sh"

if [[ ! -f "${INSTALL_DIR}/.env" ]]; then
    install -m 0600 "${SCRIPT_DIR}/.env.example" "${INSTALL_DIR}/.env"
    echo "Created ${INSTALL_DIR}/.env from .env.example — edit it with your ntfy settings."
else
    echo "Preserved existing ${INSTALL_DIR}/.env."
fi

echo "Installed to ${INSTALL_DIR}/mdadm-ntfy.sh"
echo "Ensure /etc/mdadm/mdadm.conf contains:"
echo "  PROGRAM ${INSTALL_DIR}/mdadm-ntfy.sh"
