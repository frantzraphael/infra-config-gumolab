#!/bin/bash
# Passos 5 e 7 do plano de isolamento, no gumolab-srv (MacBook Pro 2011). Só IPv4.
#   sudo bash servidor-wifi-e-saida.sh            aplica
#   sudo bash servidor-wifi-e-saida.sh rollback   desfaz (Wi-Fi volta só com a senha da rede)
#
# Passo 5: desliga o Wi-Fi (watchdog, perfil com a senha e rádio).
# Passo 7: o servidor e os contêineres não abrem conexão na LAN (só o roteador),
#          e as portas publicadas pelo Docker só atendem MacBook (.123),
#          Mac Studio (.98) e, no Jellyfin, a TV (.187).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
AFTER=/etc/ufw/after.rules
MARK="# gumolab-srv isolamento (servidor-wifi-e-saida.sh)"
WIFI=MEO-DF1AD0

if [ "${1:-}" = rollback ]; then
  [ -f "$AFTER.bak-20261229" ] && cp -p "$AFTER.bak-20261229" "$AFTER"
  iptables -F DOCKER-USER 2>/dev/null || true
  while ufw delete deny out on enp2s0f0 to 192.168.1.0/24 >/dev/null 2>&1; do :; done
  while ufw delete allow out on enp2s0f0 to 192.168.1.254 >/dev/null 2>&1; do :; done
  ufw reload
  nmcli radio wifi on; systemctl enable --now gumo-wifi-watchdog.timer
  echo "Desfeito. Para o Wi-Fi: sudo nmcli device wifi connect $WIFI password '<senha>'"; exit 0
fi

echo "== estado atual do ufw"; ufw status verbose | head -40
echo "== DOCKER-USER atual"; iptables -S DOCKER-USER

# --- Passo 5: Wi-Fi --------------------------------------------------------
systemctl disable --now gumo-wifi-watchdog.timer gumo-wifi-watchdog.service 2>/dev/null || true
nmcli connection delete "$WIFI" 2>/dev/null || echo "(perfil $WIFI já não existe)"
nmcli radio wifi off
ls /etc/netplan/

# --- Passo 7: saída do host -------------------------------------------------
ufw status | grep -q "192.168.1.254.*ALLOW OUT" || ufw allow out on enp2s0f0 to 192.168.1.254 comment 'roteador'
ufw status | grep -q "192.168.1.0/24.*DENY OUT" || ufw deny out on enp2s0f0 to 192.168.1.0/24 comment 'servidor nao abre conexao na LAN'

# --- Passo 7: contêineres (DOCKER-USER) -------------------------------------
if ! grep -qF "$MARK" "$AFTER"; then
  cp -p "$AFTER" "$AFTER.bak-20261229"
  if grep -q '^:DOCKER-USER' "$AFTER"; then
    echo "after.rules já tem um bloco DOCKER-USER; não mexo sozinho. Conteúdo:"; grep -n "DOCKER-USER" "$AFTER"; exit 1
  fi
  cat >> "$AFTER" <<EOF

$MARK
*filter
:DOCKER-USER - [0:0]
-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
-A DOCKER-USER -s 172.16.0.0/12 -d 192.168.1.0/24 -j DROP
-A DOCKER-USER -s 192.168.16.0/20 -d 192.168.1.0/24 -j DROP
-A DOCKER-USER -i enp2s0f0 -s 192.168.1.123 -j RETURN
-A DOCKER-USER -i enp2s0f0 -s 192.168.1.98 -j RETURN
-A DOCKER-USER -i enp2s0f0 -s 192.168.1.187 -p tcp -m conntrack --ctorigdstport 8097 --ctdir ORIGINAL -j RETURN
-A DOCKER-USER -i enp2s0f0 -j DROP
-A DOCKER-USER -j RETURN
COMMIT
EOF
fi
ufw reload

echo; echo "== depois"
ip -br addr show wlp3s0
ufw status numbered | head -30
iptables -S DOCKER-USER
echo "== testes do próprio servidor"
for t in 192.168.1.187:7678 192.168.1.89:22 192.168.1.254:80; do
  timeout 3 bash -c "</dev/tcp/${t%:*}/${t#*:}" 2>/dev/null && echo "  $t ABERTA" || echo "  $t bloqueada"
done
curl -s -m 8 -o /dev/null -w "  internet (example.com) %{http_code}\n" https://example.com
docker exec radarr curl -s -m 5 -o /dev/null -w "  radarr -> TV %{http_code}\n" http://192.168.1.187:7678/ || echo "  radarr -> TV bloqueado"
docker exec radarr curl -s -m 8 -o /dev/null -w "  radarr -> internet %{http_code}\n" https://example.com || true
