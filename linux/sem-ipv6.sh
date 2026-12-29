#!/bin/bash
# Rede só IPv4 (29/12/2026). Para gumolab-srv e gumolab02.
#   sudo bash sem-ipv6.sh            desliga o IPv6 em todas as interfaces (menos o ::1 local)
#   sudo bash sem-ipv6.sh rollback   religa
# O roteador GR141IG não deixa desligar o IPv6 (MEO força), então é por aparelho.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
CONF=/etc/sysctl.d/99-sem-ipv6.conf
DJ=/etc/docker/daemon.json

if [ "${1:-}" = rollback ]; then
  rm -f "$CONF"
  sysctl -w net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 >/dev/null
  for i in /proc/sys/net/ipv6/conf/*/disable_ipv6; do echo 0 > "$i"; done
  [ -f "$DJ.bak-20261229" ] && cp -p "$DJ.bak-20261229" "$DJ"
  echo "IPv6 religado (o daemon.json do Docker vale no próximo restart do Docker)."; exit 0
fi

cat > "$CONF" <<'EOF'
# Rede só IPv4 (infra-config/linux/sem-ipv6.sh, 29/12/2026).
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
# ::1 continua: Redis e outros serviços locais escutam nele.
net.ipv6.conf.lo.disable_ipv6 = 0
EOF
sysctl -p "$CONF"
for i in /proc/sys/net/ipv6/conf/*/disable_ipv6; do
  case "$i" in */lo/*) ;; *) echo 1 > "$i";; esac
done
# O "all = 1" também desliga o lo; religa o ::1 explicitamente.
sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null

# Docker: não montar regras ip6tables nem redes IPv6 (vale no próximo restart do Docker).
if command -v docker >/dev/null; then
  [ -f "$DJ" ] && [ ! -f "$DJ.bak-20261229" ] && cp -p "$DJ" "$DJ.bak-20261229"
  python3 - "$DJ" <<'PY'
import json, os, sys
p = sys.argv[1]
d = json.load(open(p)) if os.path.exists(p) and os.path.getsize(p) else {}
d.update({"ipv6": False, "ip6tables": False})
os.makedirs(os.path.dirname(p), exist_ok=True)
json.dump(d, open(p, "w"), indent=2)
PY
  echo "== $DJ"; cat "$DJ"; echo
fi

echo "== endereços IPv6 que sobraram (só ::1 esperado)"; ip -6 addr | grep inet6 || true
