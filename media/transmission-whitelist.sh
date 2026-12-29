#!/bin/bash
# RPC do Transmission só para localhost (túnel Cloudflare), rede do Radarr e os dois Macs.
# A imagem linuxserver reescreve rpc-whitelist a partir da variável WHITELIST do compose.
#   sudo bash transmission-whitelist.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
F=/var/lib/casaos/apps/transmission/docker-compose.yml
WL="127.0.0.1,::1,172.16.10.*,192.168.1.123,192.168.1.98"
cp -p "$F" "$F.bak-whitelist-20261229"
python3 - "$F" "$WL" <<'PY'
import sys, yaml
p, wl = sys.argv[1], sys.argv[2]
d = yaml.safe_load(open(p))
for svc in d["services"].values():
    env = svc.setdefault("environment", {})
    if isinstance(env, dict): env["WHITELIST"] = wl
    else: env[:] = [e for e in env if not str(e).startswith("WHITELIST=")] + ["WHITELIST=" + wl]
open(p, "w").write(yaml.safe_dump(d, sort_keys=False, allow_unicode=True, width=4096))
PY
docker compose -p transmission --project-directory /var/lib/casaos/apps/transmission -f "$F" up -d
sleep 15
grep -E '"rpc-whitelist' /DATA/AppData/transmission/config/settings.json
docker exec radarr curl -s -o /dev/null -w "radarr -> transmission rpc %{http_code} (401 = alcança)\n" http://192.168.1.102:9091/transmission/rpc
