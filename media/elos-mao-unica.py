#!/usr/bin/env python3
"""Redes elo de mão única no gumolab-srv (29/12/2026).

  sudo python3 elos-mao-unica.py              mostra o que muda
  sudo python3 elos-mao-unica.py --apply      grava em /etc/ufw/after.rules e recarrega o ufw
  sudo python3 elos-mao-unica.py --rollback   volta o after.rules anterior

Numa rede elo, quem não precisa iniciar conversa só responde:
  elo-radarr-transmission  só o Radarr (172.16.15.34) abre conexão; o Transmission só responde
  elo-bazarr-jellyfin      só o Bazarr (172.16.15.18) abre conexão; o Jellyfin só responde
  elo-prowlarr-radarr      continua nos dois sentidos (Prowlarr sincroniza o Radarr, Radarr busca no Prowlarr)
As respostas passam pela regra RELATED,ESTABLISHED que abre a DOCKER-USER.
"""
import os
import shutil
import subprocess
import sys

AFTER = "/etc/ufw/after.rules"
BAK = AFTER + ".bak-maounica-20261229"
REGRAS = {
    "-A DOCKER-USER -i br-elo-rad-tra -o br-elo-rad-tra -j RETURN":
        ["-A DOCKER-USER -s 172.16.15.34 -i br-elo-rad-tra -o br-elo-rad-tra -j RETURN",
         "-A DOCKER-USER -i br-elo-rad-tra -o br-elo-rad-tra -j DROP"],
    "-A DOCKER-USER -i br-elo-baz-jel -o br-elo-baz-jel -j RETURN":
        ["-A DOCKER-USER -s 172.16.15.18 -i br-elo-baz-jel -o br-elo-baz-jel -j RETURN",
         "-A DOCKER-USER -i br-elo-baz-jel -o br-elo-baz-jel -j DROP"],
}


def main():
    if os.geteuid() != 0:
        sys.exit("Rode com sudo.")
    if "--rollback" in sys.argv:
        shutil.copy2(BAK, AFTER)
        subprocess.run(["ufw", "reload"], check=True)
        print("Desfeito.")
        return
    linhas = open(AFTER, encoding="utf-8").read().split("\n")
    novas, mudou = [], False
    for l in linhas:
        if l in REGRAS:
            print(f"- {l}")
            for n in REGRAS[l]:
                print(f"+ {n}")
            novas += REGRAS[l]
            mudou = True
        else:
            novas.append(l)
    if not mudou:
        print("(nada a mudar: já está de mão única ou as regras de origem não existem)")
        return
    if "--apply" not in sys.argv:
        print("\nNada foi gravado. Para aplicar: sudo python3 ~/elos-mao-unica.py --apply")
        return
    if not os.path.exists(BAK):
        shutil.copy2(AFTER, BAK)
    open(AFTER, "w", encoding="utf-8").write("\n".join(novas))
    subprocess.run(["ufw", "reload"], check=True)
    subprocess.run("iptables -S DOCKER-USER | grep -E 'elo-'", shell=True)


if __name__ == "__main__":
    main()
