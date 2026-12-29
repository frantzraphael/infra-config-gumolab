#!/bin/bash
# Faz o tráfego entre contêineres da MESMA rede Docker passar pelo iptables (br_netfilter),
# para as regras de mão única das redes elo (elos-mao-unica.py) valerem. 29/12/2026.
#   sudo bash filtro-bridge.sh            liga, testa e desliga sozinho se algo essencial quebrar
#   sudo bash filtro-bridge.sh rollback   desliga
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
MOD=/etc/modules-load.d/br_netfilter.conf
SYS=/etc/sysctl.d/99-docker-bridge-filtro.conf

desligar() {
  sysctl -qw net.bridge.bridge-nf-call-iptables=0 2>/dev/null
  rm -f "$MOD" "$SYS"
  echo "Filtro de bridge desligado (o tráfego interno de cada rede volta a não passar pelo iptables)."
}
[ "${1:-}" = rollback ] && { desligar; exit 0; }

modprobe br_netfilter
sysctl -qw net.bridge.bridge-nf-call-iptables=1
echo br_netfilter > "$MOD"
printf '# Tráfego entre contêineres da mesma rede passa pelo iptables (redes elo de mão única).\nnet.bridge.bridge-nf-call-iptables = 1\n' > "$SYS"
sleep 2

tcp() { docker exec "$1" bash -c "timeout 3 bash -c '</dev/tcp/$2/$3'" >/dev/null 2>&1; }
falhou=0
echo "== precisam funcionar"
for p in "radarr transmission 9091" "bazarr jellyfin 8096" "bazarr radarr 7878" "radarr prowlarr 9696" "prowlarr radarr 7878"; do
  set -- $p; if tcp "$1" "$2" "$3"; then echo "  ok   $1 -> $2"; else echo "  FALHA $1 -> $2"; falhou=1; fi
done
for c in radarr prowlarr jellyfin transmission bazarr; do
  docker exec "$c" curl -s -m8 -o /dev/null https://example.com && echo "  ok   $c -> internet" || { echo "  FALHA $c -> internet"; falhou=1; }
done
for u in http://127.0.0.1:8097/health http://127.0.0.1:7878/ping http://127.0.0.1:6767/ http://127.0.0.1:9696/ping; do
  c=$(curl -s -m5 -o /dev/null -w "%{http_code}" "$u"); [ "$c" = 200 ] && echo "  ok   servidor -> $u" || { echo "  FALHA servidor -> $u ($c)"; falhou=1; }
done
c=$(curl -s -m5 -o /dev/null -w "%{http_code}" http://127.0.0.1:9091/transmission/rpc); [ "$c" = 401 ] && echo "  ok   servidor -> transmission" || { echo "  FALHA servidor -> transmission ($c)"; falhou=1; }
if [ "$falhou" = 1 ]; then echo; echo "Algo essencial quebrou: desligando."; desligar; exit 1; fi

echo "== devem estar fechados agora"
for p in "transmission radarr 7878" "jellyfin bazarr 6767"; do
  set -- $p; tcp "$1" "$2" "$3" && echo "  AINDA ABERTO $1 -> $2" || echo "  fechado $1 -> $2"
done
echo "Filtro de bridge ligado e persistente."
