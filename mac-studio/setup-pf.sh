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
