#!/usr/bin/env bash
# Installs or updates the Faena server on your server (Debian or Ubuntu, with Apache and PM2). Run as root from
# desplegar.sh, which first copies the files to /tmp/faena.
#
# - Code and token in $FAENA_HOME/faena (user $FAENA_USER, the same one as `ob sync`).
# - A copy of each note before touching it, and a change log in $FAENA_HOME/.faena.
# - PM2 process owned by that user (like ob sync), listening only on 127.0.0.1:8770.
# - Apache publishes https://$FAENA_DOMAIN → 127.0.0.1:8770 (certbot if DNS already points here).
set -euo pipefail

DOMAIN="${FAENA_DOMAIN:?Falta FAENA_DOMAIN (p. ej. faena.example.com)}"
VAULT="${FAENA_VAULT:?Falta FAENA_VAULT (la carpeta del vault en el servidor)}"
USR="${FAENA_USER:-obsidian}"
HOME_DIR=$(getent passwd "$USR" | cut -d: -f6)
TZONE="${FAENA_TZ:-Europe/Madrid}"
SRC=/tmp/faena
DIR="$HOME_DIR/faena"
DATA="$HOME_DIR/.faena"
PORT=8770
VPS_IP="${FAENA_IP:-$(hostname -I | cut -d" " -f1)}"

[ "$(id -u)" = 0 ] || { echo "Lánzalo con sudo"; exit 1; }
[ -d "$VAULT" ] || { echo "No existe $VAULT"; exit 1; }

install -d -o "$USR" -g "$USR" -m 750 "$DIR" "$DATA"
install -o "$USR" -g "$USR" -m 640 "$SRC/faena_server.py" "$DIR/faena_server.py"

if [ ! -f "$DIR/.env" ]; then
  umask 077
  cat > "$DIR/.env" <<EOF
FAENA_VAULT=$VAULT
FAENA_TOKEN=$(openssl rand -hex 24)
FAENA_PORT=$PORT
FAENA_DATA=$DATA
TZ=$TZONE
EOF
  chown "$USR:$USR" "$DIR/.env"
  echo "Token nuevo creado."
fi

cat > "$DIR/run.sh" <<'EOF'
#!/usr/bin/env bash
set -a; . "$(dirname "$0")/.env"; set +a
exec python3 "$(dirname "$0")/faena_server.py"
EOF
chown "$USR:$USR" "$DIR/run.sh"; chmod 750 "$DIR/run.sh"

sudo -u "$USR" -H bash -lc "
  export PATH=\$HOME/.npm-global/bin:\$PATH
  if pm2 describe faena >/dev/null 2>&1; then pm2 restart faena --update-env; else pm2 start $DIR/run.sh --name faena --interpreter bash --cwd $DIR; fi
  pm2 save
"

sleep 2
curl -fsS "http://127.0.0.1:$PORT/health" && echo " ← servidor en marcha"

# Apache: reverse proxy with HTTPS
a2enmod -q proxy proxy_http headers >/dev/null
CONF=/etc/apache2/sites-available/$DOMAIN.conf
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<EOF
<VirtualHost *:80>
    ServerName $DOMAIN
    ProxyPreserveHost On
    ProxyPass / http://127.0.0.1:$PORT/
    ProxyPassReverse / http://127.0.0.1:$PORT/
    ErrorLog \${APACHE_LOG_DIR}/faena-error.log
    CustomLog \${APACHE_LOG_DIR}/faena-access.log combined
</VirtualHost>
EOF
  a2ensite -q "$DOMAIN" >/dev/null
fi
apache2ctl configtest && systemctl reload apache2

if [ "$(dig +short "$DOMAIN" | tail -1)" = "$VPS_IP" ]; then
  [ -f "/etc/apache2/sites-enabled/$DOMAIN-le-ssl.conf" ] || certbot --apache -d "$DOMAIN" --non-interactive --redirect --agree-tos --register-unsafely-without-email
  echo "Listo: https://$DOMAIN"
else
  echo "AVISO: $DOMAIN aún no apunta a $VPS_IP. Crea el registro A y vuelve a lanzar desplegar.sh para el certificado."
fi

echo "El token está en $DIR/.env (desplegar.sh lo copia al portapapeles del Mac)."
rm -rf "$SRC"
