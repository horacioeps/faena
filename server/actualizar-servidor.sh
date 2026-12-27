#!/usr/bin/env bash
# From the Mac: uploads only the server code and restarts the process. No sudo needed (the files and the PM2 process
# belong to that user). For a fresh install, use desplegar.sh.
set -euo pipefail
cd "$(dirname "$0")"
[ -f local.env ] || { echo "Falta server/local.env: copia local.env.example y rellénalo"; exit 1; }
. ./local.env
python3 -m unittest -q test_faena_server
VPS="$FAENA_SSH"
ssh "$VPS" 'cp ~/faena/faena_server.py ~/faena/faena_server.py.anterior'
scp -q faena_server.py "$VPS":faena/faena_server.py
ssh "$VPS" 'chmod 640 ~/faena/faena_server.py; export PATH=$HOME/.npm-global/bin:$PATH; pm2 restart faena >/dev/null'
# On startup it reads the whole vault: with the VPS under load it takes more than 2 s (Apache returns 503 meanwhile).
for _ in $(seq 1 30); do
  curl -sf -o /dev/null "https://$FAENA_DOMAIN/health" && { echo "Servidor actualizado y respondiendo."; exit 0; }
  sleep 2
done
echo "El servidor no contesta 1 minuto después de reiniciar." >&2
exit 1
