#!/bin/bash
# Passo 1 do plano de isolamento: o gumolab-srv (MacBook Pro 2011) não abre
# conexão nenhuma no Mini PC (gumolab02). Só IPv4.
#   sudo bash bloquear-servidor.sh            aplica
#   sudo bash bloquear-servidor.sh rollback   desfaz
# Conexões que o Mini PC abre para o servidor continuam (respostas ESTABLISHED).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
SRV="192.168.1.102 192.168.1.10"
AFTER=/etc/ufw/after.rules
MARK="# gumolab-srv bloqueado (bloquear-servidor.sh)"

if [ "${1:-}" = rollback ]; then
  for ip in $SRV; do while ufw delete deny from "$ip" >/dev/null 2>&1; do :; done; done
  [ -f "$AFTER.bak-20261229" ] && cp -p "$AFTER.bak-20261229" "$AFTER"
  for ip in $SRV; do while iptables -D DOCKER-USER -s "$ip" -j DROP 2>/dev/null; do :; done; done
  ufw reload; iptables -S DOCKER-USER 2>/dev/null | head; echo "Desfeito."; exit 0
fi

echo "== antes"; ufw status numbered | head -30
for ip in $SRV; do
  ufw status | grep -qE "DENY IN +$ip( |$)" || ufw prepend deny from "$ip" comment 'gumolab-srv'
done

# Portas publicadas pelo Docker passam por fora do ufw: regra na DOCKER-USER.
# No gumolab02 a DOCKER-USER já salta para GUMO-LAB-INGRESS (gumo-lab-docker-ingress.service),
# que barra toda entrada da LAN nos contêineres. Declarar a cadeia aqui apagaria esse salto no
# próximo ufw reload; então só mexe na DOCKER-USER onde essa proteção não existe.
if iptables -S GUMO-LAB-INGRESS >/dev/null 2>&1; then
  echo "GUMO-LAB-INGRESS presente: DOCKER-USER fica com a proteção da Gumo."
elif iptables -S DOCKER-USER >/dev/null 2>&1 && ! grep -qF "$MARK" "$AFTER"; then
  cp -p "$AFTER" "$AFTER.bak-20261229"
  if grep -q '^:DOCKER-USER' "$AFTER"; then
    # Já existe um bloco DOCKER-USER: entra logo depois da declaração da cadeia.
    python3 - "$AFTER" "$MARK" <<'PY'
import sys
p, mark = sys.argv[1], sys.argv[2]
lines = open(p).read().split("\n")
i = next(n for n, l in enumerate(lines) if l.startswith(":DOCKER-USER"))
lines[i+1:i+1] = [mark, "-A DOCKER-USER -s 192.168.1.102 -j DROP", "-A DOCKER-USER -s 192.168.1.10 -j DROP"]
open(p, "w").write("\n".join(lines))
PY
  else
    printf '\n%s\n*filter\n:DOCKER-USER - [0:0]\n-A DOCKER-USER -s 192.168.1.102 -j DROP\n-A DOCKER-USER -s 192.168.1.10 -j DROP\n-A DOCKER-USER -j RETURN\nCOMMIT\n' "$MARK" >> "$AFTER"
  fi
fi
ufw reload
echo "== depois"; ufw status numbered | head -12; iptables -S DOCKER-USER 2>/dev/null | head -8
echo "== portas publicadas pelo Docker"; docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null | grep -E "0\.0\.0\.0|192\.168" || echo "(nenhuma)"
