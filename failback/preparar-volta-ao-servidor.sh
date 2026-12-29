#!/bin/bash
# Prepara o gumolab-srv (MacBook Pro 2011) para voltar a ser o primary do Gumo Hub,
# ANTES de rodar o voltar-para-mac.command do projeto da virada (guomolab-node02).
# Roda neste MacBook M1 (192.168.1.123). Pede a senha de sudo do servidor uma vez.
#
#   bash preparar-volta-ao-servidor.sh --verificar   só mostra o que falta (padrão)
#   bash preparar-volta-ao-servidor.sh --montar      monta o pacote aqui e lista, sem enviar
#   bash preparar-volta-ao-servidor.sh --executar    devolve segredos e libera o LM Studio
#   bash preparar-volta-ao-servidor.sh --desfazer    tira de novo os segredos e a liberação
#
# O que devolve ao servidor (e só isso; o resto do backup fica no MacBook):
#   - ~/.config/gumo-lab/cutover.agekey: o coordenador da virada decifra o pacote com ela
#   - /etc/cloudflared: credenciais dos túneis cloudflared, -apps e -chat. Vêm do Mini PC
#     (/etc/gumo-lab/cloudflared), que tem as versões em uso; o que não existir lá vem do backup
#   - .env do gumo-chatbot, oh-chat, mariana-sourcing-mcp (+ secrets/), deploy.env,
#     ~/.config/gumo-chatbot e ~/.cloudflared
#   - ~/gumo-hub-docs-mcp (compose, .env e o login de leitura do registro da Azure), com o
#     contêiner gumo-hub-docs-mcp recriado parado e a linha do cron: o coordenador da volta
#     exige que esse contêiner exista. Saiu do servidor em 29/12/2026.
# E libera: saída do servidor para o LM Studio (192.168.1.98:1234). No Mac Studio, rode lá
#   sudo bash instalar-no-mac-studio.sh hub-no-servidor
#
# Não mexe em: Wi-Fi e IPv6 desligados, bloqueio do Mini PC contra o servidor, pf dos Macs,
# DOCKER-USER. A volta passa os dados por este MacBook, sem conexão direta servidor <-> Mini.
# Se os segredos foram trocados (passo 4 do plano), confira os .env devolvidos antes de promover.
set -euo pipefail
MODE=${1:---verificar}
KEY="$HOME/.config/age/gumolab-srv-segredos.key"
BK="$HOME/Backups/gumolab-srv"
A1="$BK/segredos-gumo-20261229.tar.age"
A2="$BK/root-secrets-20261229.tar.age"
A3="$BK/gumo-hub-docs-mcp-20261229.tar.age"
DOCS_CRON='*/2 * * * * $HOME/gumo-hub-docs-mcp/update.sh 2>&1 | logger -t gumo-hub-docs-mcp'
SRV=gumolab
MINI=gumolab02
H=/home/altair
USER_FILES=(.config/gumo-lab/cutover.agekey .config/gumo-chatbot gumo-chatbot/.env oh-chat/.env
  mariana-sourcing-mcp/.env gumo-hub/ops/homelab/deploy.env .cloudflared)
ETC_FILES=(f44327e4-a8bf-4ecb-916d-4a3dd39f3b0c.json b1cb6aee-aa2b-43c4-8246-209e9d464462.json
  chat-gumosistemas.token 77b2cab2-005f-40ee-8332-61642cc52312.json cert.pem)
LM_RULE=(out on enp2s0f0 to 192.168.1.98 port 1234 proto tcp)

estado() {
  echo "== servidor"
  ssh -o BatchMode=yes "$SRV" bash -s <<'REMOTE'
for f in .config/gumo-lab/cutover.agekey gumo-chatbot/.env oh-chat/.env mariana-sourcing-mcp/.env; do [ -e "$HOME/$f" ] && echo "  tem   $f" || echo "  falta $f"; done
    ls /etc/cloudflared/*.json /etc/cloudflared/*.token >/dev/null 2>&1 && echo "  tem   credenciais em /etc/cloudflared" || echo "  falta credenciais em /etc/cloudflared"
    docker inspect -f "  tem   contêiner gumo-hub-docs-mcp ({{.State.Status}})" gumo-hub-docs-mcp 2>/dev/null || echo "  falta contêiner gumo-hub-docs-mcp"
    cat /run/gumo-hub/role 2>/dev/null | sed "s/^/  papel /"
REMOTE
  echo "== Mini PC (fonte das credenciais dos túneis)"
  ssh -o BatchMode=yes "$MINI" 'ls /etc/gumo-lab/cloudflared/ 2>&1 | sed "s/^/  /"; cat /run/gumo-hub/role 2>/dev/null | sed "s/^/  papel /"'
  echo "== backup no MacBook"; ls -la "$A1" "$A2" "$A3" "$KEY" 2>&1 | sed 's/^/  /'
}

if [ "$MODE" = --verificar ]; then estado; echo; echo "Nada foi alterado. Para aplicar: $0 --executar"; exit 0; fi

if [ "$MODE" = --desfazer ]; then
  ssh -t "$SRV" "sudo bash -c '
    set -e
    ufw delete allow ${LM_RULE[*]} 2>/dev/null || true
    cd /etc/cloudflared && rm -f ${ETC_FILES[*]}
    rm -rf /home/altair/mariana-sourcing-mcp/secrets
    cd $H && rm -rf ${USER_FILES[*]}
    echo desfeito'"
  ssh -o BatchMode=yes "$SRV" 'docker rm -f gumo-hub-docs-mcp >/dev/null 2>&1; docker image rm gumosistemaselmo.azurecr.io/gumo-hub-docs:main >/dev/null 2>&1
    docker network rm gumo-hub-docs_default >/dev/null 2>&1; rm -rf ~/gumo-hub-docs-mcp
    crontab -l | grep -v "gumo-hub-docs-mcp/update.sh" | crontab -; echo "docs MCP removido de novo"'
  exit 0
fi

[ "$MODE" = --executar ] || [ "$MODE" = --montar ] || { echo "Uso: $0 --verificar | --montar | --executar | --desfazer"; exit 1; }
for f in "$KEY" "$A1" "$A2" "$A3"; do [ -f "$f" ] || { echo "Falta $f"; exit 1; }; done

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; chmod 700 "$W"
mkdir -p "$W/mini"
# Credenciais atuais dos túneis, direto do Mini PC (artemis está no grupo gumo, que lê).
for f in "${ETC_FILES[@]}"; do
  ssh -o BatchMode=yes "$MINI" "cat /etc/gumo-lab/cloudflared/$f" > "$W/mini/$f" 2>/dev/null || rm -f "$W/mini/$f"
done
echo "Do Mini PC: $(ls "$W/mini" | tr '\n' ' ')"

# Monta um tar com caminhos absolutos e os donos/modos originais.
python3 - "$KEY" "$A1" "$A2" "$W" "${#USER_FILES[@]}" "${USER_FILES[@]}" "${ETC_FILES[@]}" <<'PY'
import io, os, subprocess, sys, tarfile
key, a1, a2, w, n = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
user_files, etc_files = sys.argv[6:6+n], sys.argv[6+n:]
def opened(a):
    return tarfile.open(fileobj=io.BytesIO(subprocess.run(["age", "-d", "-i", key, a], check=True, capture_output=True).stdout))
out = tarfile.open(os.path.join(w, "volta.tar"), "w")
def add(ti, f, name):
    ti.name = name; out.addfile(ti, f)
t1 = opened(a1)
for m in t1.getmembers():
    if any(m.name == u or m.name.startswith(u.rstrip("/") + "/") for u in user_files):
        add(m, t1.extractfile(m) if m.isfile() else None, "home/altair/" + m.name)
t2 = opened(a2)
for m in t2.getmembers():
    base = m.name.split("/", 1)
    if base[0] == "etc-cloudflared" and len(base) == 2 and base[1] in etc_files:
        local = os.path.join(w, "mini", base[1])
        if os.path.exists(local):            # versão do Mini PC, com o dono/modo do servidor
            data = open(local, "rb").read(); m.size = len(data); f = io.BytesIO(data); origem = "Mini PC"
        else:
            f = t2.extractfile(m); origem = "backup"
        add(m, f, "etc/cloudflared/" + base[1]); print(f"  /etc/cloudflared/{base[1]} <- {origem}")
    elif base[0] == "mariana-sourcing-mcp-secrets":
        add(m, t2.extractfile(m) if m.isfile() else None, "home/altair/mariana-sourcing-mcp/secrets" + ("/" + base[1] if len(base) == 2 else ""))
out.close()
print("  itens no pacote:", len(tarfile.open(os.path.join(w, "volta.tar")).getmembers()))
PY

if [ "$MODE" = --montar ]; then
  echo "== conteúdo do pacote (não enviado)"; python3 -c 'import sys,tarfile;[print(oct(m.mode)[-3:], str(m.uid)+":"+str(m.gid), m.name) for m in tarfile.open(sys.argv[1]).getmembers()]' "$W/volta.tar"; exit 0
fi
ssh -o BatchMode=yes "$SRV" 'umask 077; cat > ~/volta-segredos.tar' < "$W/volta.tar"
ssh -t "$SRV" "sudo bash -c '
  set -e
  install -d -o altair -g altair -m 700 $H/.config/gumo-lab
  tar -C / --same-owner -xpf $H/volta-segredos.tar
  rm -f $H/volta-segredos.tar
  ufw status | grep -q \"192.168.1.98 1234/tcp\" || ufw insert 1 allow ${LM_RULE[*]} comment \"LM Studio, Hub no servidor\"
  ls -la /etc/cloudflared $H/.config/gumo-lab
  ufw status numbered | head -6'"
# Docs MCP: pasta de volta como altair, contêiner recriado parado e cron.
age -d -i "$KEY" "$A3" | ssh -o BatchMode=yes "$SRV" 'tar -C ~ -xpf -'
ssh -o BatchMode=yes "$SRV" "cd ~/gumo-hub-docs-mcp && export DOCKER_CONFIG=\$PWD/.docker && docker compose pull --quiet && docker compose create && (crontab -l | grep -qF gumo-hub-docs-mcp/update.sh || (crontab -l; echo '$DOCS_CRON') | crontab -)"
echo; estado
echo
echo "Pronto do lado do servidor. Falta, no Mac Studio: sudo bash instalar-no-mac-studio.sh hub-no-servidor"
echo "Depois: voltar-para-mac.command --verificar e --executar (guomolab-node02)."
