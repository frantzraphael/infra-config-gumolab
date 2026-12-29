#!/bin/bash
# radarr.home em HTTPS no Caddy do gumolab-srv, com certificado mkcert do MacBook Pro (.123).
# Antes: scp radarr-home.pem radarr-home-key.pem para ~/ do servidor.
#   sudo bash ~/radarr-home-tls.sh
# Desfazer: sudo cp /etc/caddy/Caddyfile.bak-radarr-tls /etc/caddy/Caddyfile && sudo systemctl reload caddy
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
SRC=/home/altair
DST=/etc/caddy/lan
CF=/etc/caddy/Caddyfile

install -o "$(stat -c %U $DST/lan.pem)" -g "$(stat -c %G $DST/lan.pem)" -m "$(stat -c %a $DST/lan.pem)" \
  "$SRC/radarr-home.pem" "$DST/radarr-home.pem"
install -o "$(stat -c %U $DST/lan-key.pem)" -g "$(stat -c %G $DST/lan-key.pem)" -m "$(stat -c %a $DST/lan-key.pem)" \
  "$SRC/radarr-home-key.pem" "$DST/radarr-home-key.pem"
rm -f "$SRC/radarr-home.pem" "$SRC/radarr-home-key.pem"

cp -p "$CF" "$CF.bak-radarr-tls"
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
new = "radarr.home {\n\ttls /etc/caddy/lan/radarr-home.pem /etc/caddy/lan/radarr-home-key.pem\n\treverse_proxy 127.0.0.1:7878\n}\n"
t2, n = re.subn(r"http://radarr\.home \{\n.*?\n\}\n", new, t, flags=re.S)
if n == 0:
    t2 = t.rstrip("\n") + "\n\n# radarr.home (radarr-home-tls.sh, 20261229)\n" + new
open(p, "w", encoding="utf-8").write(t2)
PY

if ! caddy validate --config "$CF" --adapter caddyfile >/tmp/caddy-validate.txt 2>&1; then
  cp -p "$CF.bak-radarr-tls" "$CF"
  echo "caddy validate falhou; Caddyfile restaurado:"; tail -5 /tmp/caddy-validate.txt; exit 1
fi
systemctl reload caddy
sleep 2
curl -sk -o /dev/null -w "radarr.home via HTTPS no servidor: %{http_code}\n" --resolve radarr.home:443:127.0.0.1 https://radarr.home/
