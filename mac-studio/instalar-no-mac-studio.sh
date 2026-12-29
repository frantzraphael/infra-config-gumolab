#!/bin/bash
# Rode no Mac Studio (192.168.1.98):
#   sudo bash instalar-no-mac-studio.sh                   regra normal (1234 só para o Mini PC)
#   sudo bash instalar-no-mac-studio.sh hub-no-servidor   volta ao MacBook Pro 2011: libera a 1234
#                                                          também para o servidor (192.168.1.102)
#   sudo bash instalar-no-mac-studio.sh rollback          tira a regra
# Gerado por build-instalador.sh a partir de setup-pf.sh + pf-mac-studio.anchor. Só IPv4.
TMP=$(mktemp -d)
cat > "$TMP/pf-mac-studio.anchor" <<'ANCHOR'
# /etc/pf.anchors/gumolab — Mac Studio (192.168.1.98), 29/12/2026
# Única porta aberta para a rede: 1234 (LM Studio), e só para o Mini PC.
# AirPlay (5000/7000) e os serviços da Apple ficam por conta do firewall do macOS.

mini = "{ 192.168.1.89, 192.168.1.210 }"   # gumolab02: cabo e Wi-Fi
srv  = "{ 192.168.1.102, 192.168.1.10 }"   # gumolab-srv (MacBook Pro 2011): cabo e Wi-Fi

# O Mac Studio pode abrir conexões no servidor; o servidor não abre nada no Mac Studio.
pass out quick inet to $srv flags any keep state
block in quick inet from $srv

# LM Studio: só o Mini PC; o próprio Mac continua usando 127.0.0.1.
pass in quick inet proto tcp from $mini to any port 1234 flags any keep state
block in quick on ! lo0 proto tcp to any port 1234

# Compartilhamento de arquivos (pasta Public): só o MacBook Pro M1 (.123), para arquivos grandes.
pass in quick inet proto tcp from 192.168.1.123 to any port 445 flags any keep state

# SSH, compartilhamento de arquivos (demais origens) e MySQL: fechados para a rede.
# Compartilhamento de Tela (5900) e Kerberos (88, usado na autenticação dele) ficam abertos, menos para o servidor.
block in quick on ! lo0 proto tcp to any port { 22, 445, 3306 }
ANCHOR
cat > "$TMP/setup-pf.sh" <<'SETUP'
#!/bin/bash
# Instala a regra pf "gumolab" no Mac Studio e liga o pf no boot.
#   sudo ./setup-pf.sh [arquivo.anchor]   instala e ativa (padrão: pf-gumolab.anchor, do MacBook Pro .123)
#   no Mac Studio (.98):  sudo ./setup-pf.sh pf-mac-studio.anchor
#   sudo ./setup-pf.sh rollback   desfaz
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Rode com sudo."; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
ANCHOR=/etc/pf.anchors/gumolab
PLIST=/Library/LaunchDaemons/com.gumolab.pf.plist
STAMP=20261229

if [ "${1:-}" = rollback ]; then
  launchctl bootout system "$PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$ANCHOR"
  [ -f /etc/pf.conf.bak-$STAMP ] && cp -p /etc/pf.conf.bak-$STAMP /etc/pf.conf
  pfctl -f /etc/pf.conf 2>/dev/null || true
  echo "Desfeito. (O pf continua ligado com as regras da Apple; 'sudo pfctl -d' desliga.)"
  exit 0
fi

SRC="$HERE/${1:-pf-gumolab.anchor}"
[ -f "$SRC" ] || { echo "Não achei $SRC"; exit 1; }
install -m 644 "$SRC" "$ANCHOR"
if ! grep -q 'anchor "gumolab"' /etc/pf.conf; then
  cp -p /etc/pf.conf /etc/pf.conf.bak-$STAMP
  printf '\n# Regras do Mac Studio (infra-config/mac-studio)\nanchor "gumolab"\nload anchor "gumolab" from "/etc/pf.anchors/gumolab"\n' >> /etc/pf.conf
fi
pfctl -nf /etc/pf.conf
pfctl -f /etc/pf.conf 2>/dev/null
pfctl -E 2>/dev/null || true

cat > "$PLIST" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.gumolab.pf</string>
  <key>ProgramArguments</key>
  <array><string>/sbin/pfctl</string><string>-E</string><string>-f</string><string>/etc/pf.conf</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
XML
chmod 644 "$PLIST"; chown root:wheel "$PLIST"
launchctl bootout system "$PLIST" 2>/dev/null || true
launchctl bootstrap system "$PLIST"

echo "== regras ativas"; pfctl -a gumolab -sr
SETUP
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
