#!/usr/bin/env bash
# From the Mac: uploads the server to your machine and installs it (asks for the sudo password once). Reads
# server/local.env (copy local.env.example): address, users and vault folder.
set -euo pipefail
cd "$(dirname "$0")"
[ -f local.env ] || { echo "Falta server/local.env: copia local.env.example y rellénalo"; exit 1; }
set -a; . ./local.env; set +a
VARS="FAENA_DOMAIN='$FAENA_DOMAIN' FAENA_VAULT='$FAENA_VAULT' FAENA_USER='$FAENA_USER' FAENA_IP='${FAENA_IP:-}'"
python3 -m unittest -q test_faena_server
ssh "$FAENA_SSH_ADMIN" 'rm -rf /tmp/faena && mkdir -p /tmp/faena'
scp -q faena_server.py instalar-en-vps.sh "$FAENA_SSH_ADMIN":/tmp/faena/
# With FAENA_SUDO_PASS in the environment it doesn't ask for the password (sudo reads it from stdin).
if [ -n "${FAENA_SUDO_PASS:-}" ]; then
  printf '%s\n' "$FAENA_SUDO_PASS" | ssh "$FAENA_SSH_ADMIN" "sudo -S -p '' $VARS bash /tmp/faena/instalar-en-vps.sh"
else
  ssh -t "$FAENA_SSH_ADMIN" "sudo $VARS bash /tmp/faena/instalar-en-vps.sh"
fi
# The token isn't printed: it goes to the clipboard, to be pasted into «Ajustes» in the app.
ssh "$FAENA_SSH" "grep '^FAENA_TOKEN=' ~/faena/.env | cut -d= -f2" | tr -d '\n' | pbcopy
echo "Token copiado al portapapeles."
