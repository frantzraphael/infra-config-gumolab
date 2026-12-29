#!/bin/bash
# Confere o gumolab-srv inteiro (mídia, isolamento, rede). Roda no MacBook M1, sem sudo, só lê.
#   bash verificar-servidor.sh
# Útil depois de um reboot: tudo deve sair "ok".
set -uo pipefail
falhas=0
ok()   { echo "  ok    $*"; }
erro() { echo "  FALHA $*"; falhas=$((falhas+1)); }
chk()  { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else erro "$d"; fi; }

echo "== servidor (no próprio servidor)"
ssh -o BatchMode=yes -o ConnectTimeout=10 gumolab 'bash -s' <<'REMOTE'
f=0; ok(){ echo "  ok    $*"; }; erro(){ echo "  FALHA $*"; f=$((f+1)); }
[ "$(sysctl -n net.ipv6.conf.all.disable_ipv6)" = 1 ] && ok "IPv6 desligado" || erro "IPv6 ligado"
[ "$(sysctl -n net.ipv6.conf.lo.disable_ipv6)" = 0 ] && ok "::1 ligado" || erro "::1 desligado"
[ "$(cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null)" = 1 ] && ok "filtro de bridge" || erro "filtro de bridge desligado"
ip -br addr show wlp3s0 2>/dev/null | grep -q "192.168" && erro "Wi-Fi com IP" || ok "Wi-Fi sem IP"
systemctl is-enabled gumo-wifi-watchdog.timer 2>/dev/null | grep -qv enabled && ok "watchdog do Wi-Fi desabilitado" || erro "watchdog do Wi-Fi habilitado"
[ "$(cat /run/gumo-hub/role 2>/dev/null)" = standby ] && ok "papel standby" || erro "papel não é standby"
systemctl is-active --quiet gumolab-media-tunnel && ok "túnel de mídia ativo" || erro "túnel de mídia parado"
systemctl is-active --quiet caddy && ok "caddy ativo" || erro "caddy parado"
for l in /DATA/Downloads /DATA/Media; do [ -L "$l" ] && [ -d "$l/" ] && ok "link $l" || erro "link $l"; done
for c in radarr bazarr prowlarr jellyfin transmission StirlingPDF big-bear-dockhand; do
  s=$(docker inspect -f '{{.State.Status}}' $c 2>/dev/null); [ "$s" = running ] && ok "contêiner $c" || erro "contêiner $c ($s)"
done
for c in radarr bazarr prowlarr jellyfin transmission; do
  pgrep -u "midia-$c" >/dev/null && ok "$c roda como midia-$c" || erro "$c não roda como midia-$c"
  [ "$(docker inspect -f '{{.HostConfig.SecurityOpt}}' $c)" = "[no-new-privileges:true]" ] && ok "$c com no-new-privileges" || erro "$c sem no-new-privileges"
done
docker exec -u abc jellyfin sh -c 'touch /Media/Movies/.x' 2>/dev/null && { erro "Jellyfin escreve na biblioteca"; docker exec -u abc jellyfin rm -f /Media/Movies/.x; } || ok "Jellyfin só lê a biblioteca"
docker exec radarr sh -c 'test -e /DATA/AppData' && erro "Radarr vê o AppData" || ok "Radarr não vê o AppData"
tcp(){ docker exec "$1" bash -c "timeout 3 bash -c '</dev/tcp/$2/$3'" >/dev/null 2>&1; }
for p in "radarr transmission 9091" "radarr prowlarr 9696" "prowlarr radarr 7878" "bazarr radarr 7878" "bazarr jellyfin 8096"; do set -- $p; tcp $1 $2 $3 && ok "$1 -> $2" || erro "$1 -> $2 (devia abrir)"; done
for p in "transmission radarr 7878" "jellyfin bazarr 6767" "radarr jellyfin 8096" "prowlarr jellyfin 8096" "jellyfin radarr 7878" "transmission 192.168.1.102 22" "transmission 172.17.0.1 3306" "radarr 192.168.1.102 22" "jellyfin 192.168.1.102 4210" "radarr 192.168.1.89 22" "StirlingPDF 192.168.1.102 7878"; do set -- $p; tcp $1 $2 $3 && erro "$1 -> $2:$3 (devia fechar)" || ok "$1 -> $2:$3 fechado"; done
timeout 3 bash -c '</dev/tcp/192.168.1.89/22' 2>/dev/null && erro "servidor -> Mini PC aberto" || ok "servidor -> Mini PC fechado"
timeout 3 bash -c '</dev/tcp/192.168.1.98/1234' 2>/dev/null && erro "servidor -> LM Studio aberto" || ok "servidor -> LM Studio fechado"
for c in radarr prowlarr transmission; do docker exec $c curl -s -m8 -o /dev/null https://example.com && ok "$c -> internet" || erro "$c -> internet"; done
RK=$(sed -n "s#.*<ApiKey>\(.*\)</ApiKey>.*#\1#p" /DATA/AppData/radarr/config.xml)
curl -s -m 30 -X POST -H "X-Api-Key: $RK" http://127.0.0.1:7878/api/v3/downloadclient/testall | grep -q '"isValid": *false' && erro "Radarr -> Transmission (app)" || ok "Radarr -> Transmission (app)"
curl -s -m 60 -X POST -H "X-Api-Key: $RK" http://127.0.0.1:7878/api/v3/indexer/testall | grep -q '"isValid": *false' && erro "Radarr -> Prowlarr (app)" || ok "Radarr -> Prowlarr (app)"
docker logs --since 1h bazarr 2>&1 | grep -q "SignalR client for Radarr is connected" && ok "Bazarr conectado ao Radarr" || erro "Bazarr sem conexão com o Radarr"
exit $f
REMOTE
rc=$?; [ "$rc" = 255 ] && { echo "  FALHA ssh no servidor"; rc=1; }
falhas=$((falhas+rc))

echo "== de fora (deste MacBook)"
for u in "http://192.168.1.102:8097/health 200" "http://192.168.1.102:7878/ping 200" "http://192.168.1.102:6767/ 200" "http://192.168.1.102:9696/ping 200" "https://radarr.home/ 302" "https://dockhand.home/ 307"; do
  set -- $u; c=$(curl -sk -m6 -o /dev/null -w "%{http_code}" "$1"); [ "$c" = "$2" ] && ok "$1 ($c)" || erro "$1 ($c, esperado $2)"
done
c=$(curl -s -m4 -o /dev/null -w "%{http_code}" http://192.168.1.102:9091/); [ "$c" = 000 ] && ok "painel do Transmission fechado na LAN" || erro "painel do Transmission aberto na LAN ($c)"
c=$(curl -s -m4 -o /dev/null -w "%{http_code}" http://192.168.1.102:30303/); [ "$c" = 000 ] && ok "Dockhand fechado na LAN" || erro "Dockhand aberto na LAN ($c)"
for h in "jellyfin 302" "transmission 401" "casaos 302" "pdf 302"; do
  set -- $h; c=$(curl -s -m8 -o /dev/null -w "%{http_code}" "https://$1.gumolab.com/"); [ "$c" = "$2" ] && ok "$1.gumolab.com ($c)" || erro "$1.gumolab.com ($c, esperado $2)"
done
c=$(ssh -o BatchMode=yes gumolab02 'curl -s -m5 -o /dev/null -w "%{http_code}" http://192.168.1.98:1234/v1/models' 2>/dev/null); [ "$c" = 401 ] && ok "Mini PC -> LM Studio ($c)" || erro "Mini PC -> LM Studio ($c)"

echo
[ "$falhas" = 0 ] && echo "TUDO OK" || echo "$falhas FALHA(S)"
echo "Cast para a TV: reabra o app Jellyfin na TV depois do reboot."
