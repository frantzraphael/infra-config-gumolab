#!/bin/bash
# Gera instalar-no-mac-studio.sh (arquivo único para levar ao Mac Studio) a partir de
# pf-mac-studio.anchor + setup-pf.sh. Rode depois de mudar qualquer um dos dois.
set -euo pipefail
cd "$(dirname "$0")"
{
cat <<'HEAD'
#!/bin/bash
# Rode no Mac Studio (192.168.1.98):
#   sudo bash instalar-no-mac-studio.sh                   regra normal (1234 só para o Mini PC)
#   sudo bash instalar-no-mac-studio.sh hub-no-servidor   volta ao MacBook Pro 2011: libera a 1234
#                                                          também para o servidor (192.168.1.102)
#   sudo bash instalar-no-mac-studio.sh rollback          tira a regra
# Gerado por build-instalador.sh a partir de setup-pf.sh + pf-mac-studio.anchor. Só IPv4.
TMP=$(mktemp -d)
cat > "$TMP/pf-mac-studio.anchor" <<'ANCHOR'
HEAD
cat pf-mac-studio.anchor
echo 'ANCHOR'
echo "cat > \"\$TMP/setup-pf.sh\" <<'SETUP'"
cat setup-pf.sh
echo 'SETUP'
cat <<'TAIL'
case "${1:-}" in
  rollback) bash "$TMP/setup-pf.sh" rollback ;;
  hub-no-servidor)
    # O Hub voltou ao servidor: ele precisa do LM Studio. Entra antes do bloqueio do servidor.
    sed -i '' 's|^block in quick inet from \$srv$|pass in quick inet proto tcp from 192.168.1.102 to any port 1234 flags any keep state\
block in quick inet from $srv|' "$TMP/pf-mac-studio.anchor"
    bash "$TMP/setup-pf.sh" pf-mac-studio.anchor ;;
  "") bash "$TMP/setup-pf.sh" pf-mac-studio.anchor ;;
  *) echo "Opção desconhecida: $1"; rm -rf "$TMP"; exit 1 ;;
esac
rc=$?; rm -rf "$TMP"; exit $rc
TAIL
} > instalar-no-mac-studio.sh
chmod +x instalar-no-mac-studio.sh
bash -n instalar-no-mac-studio.sh
echo "instalar-no-mac-studio.sh gerado"
