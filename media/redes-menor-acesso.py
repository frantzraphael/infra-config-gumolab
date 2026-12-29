#!/usr/bin/env python3
"""Redes dos apps de mídia do gumolab-srv pelo menor acesso (29/12/2026).

  sudo python3 redes-menor-acesso.py           mostra o que muda, não grava
  sudo python3 redes-menor-acesso.py --apply   grava, recria os apps e aplica o firewall

Desenho (cada app na sua rede; ligação entre apps só por rede "elo" interna, de duas pontas):
  midia-arr        Radarr (172.16.10.10) e Bazarr      br-midia-arr     ~/arr/compose.yaml
  midia-prowlarr   Prowlarr                            br-prowlarr      + elo-prowlarr-radarr
  midia-jellyfin   Jellyfin                            br-jellyfin      + elo-bazarr-jellyfin
  ferramenta-pdf   Stirling PDF                        br-pdf
  admin-dockhand   Dockhand                            br-dockhand
  elo-prowlarr-radarr  172.16.15.0/28   interna        br-elo-prow-rad
  elo-bazarr-jellyfin  172.16.15.16/28  interna        br-elo-baz-jel

Firewall:
  ufw: contêineres de mídia (172.16.8.0/21) não abrem nada no servidor, exceto o Radarr
       (172.16.10.10) na 9091 do Transmission.
  DOCKER-USER: cada bridge de mídia só recebe da própria rede e da LAN (regras já existentes);
       nenhuma outra rede Docker (inclusive as da Gumo) chega a um app de mídia.
  Transmission: WHITELIST só com 127.0.0.1 (túnel), o Radarr e os dois Macs.
As redes da Gumo não mudam (o coordenador da virada confere elas).
Desfazer: composes com .bak-redes-20261229; /etc/ufw/after.rules.bak-redes-20261229;
          sudo ufw delete ... para as regras do ufw listadas na saída.
"""
import difflib
import os
import re
import subprocess
import sys

import yaml

APPLY = "--apply" in sys.argv
STAMP = "20261229"
RADARR_IP = "172.16.10.10"
MIDIA = "172.16.8.0/21"
# app do CasaOS: (rede, bridge, faixa, rede antiga, redes elo)
APPS = {
    "jellyfin": ("midia-jellyfin", "br-jellyfin", "172.16.11.0/24", "jellyfin_default", ["elo-bazarr-jellyfin"]),
    "prowlarr": ("midia-prowlarr", "br-prowlarr", "172.16.12.0/24", "prowlarr_default", ["elo-prowlarr-radarr"]),
    "stirling-pdf": ("ferramenta-pdf", "br-pdf", "172.16.13.0/24", "stirling-pdf_default", []),
    "big-bear-dockhand": ("admin-dockhand", "br-dockhand", "172.16.14.0/24", "big-bear-dockhand_default", []),
}
BRIDGES_MIDIA = ["br-midia-arr", "br-jellyfin", "br-prowlarr", "br-pdf", "br-dockhand"]
ORFAS = ["big-bear-stirling-pdf_default", "big-bear-n8n_default"]
WHITELIST = f"127.0.0.1,{RADARR_IP},192.168.1.123,192.168.1.98"
AFTER = "/etc/ufw/after.rules"
MARK_ISOL = "# gumolab-srv isolamento (servidor-wifi-e-saida.sh)"
MARK_REDES = "# redes de mídia: só a própria rede entra (redes-menor-acesso.py)"


def dump(d):
    return yaml.safe_dump(d, sort_keys=False, allow_unicode=True, width=4096)


def run(cmd, check=False):
    print("+", " ".join(cmd))
    if APPLY:
        return subprocess.run(cmd, check=check)


def set_env(svc, key, value):
    env = svc.setdefault("environment", {})
    if isinstance(env, dict):
        env[key] = value
    else:
        env[:] = [e for e in env if not str(e).startswith(key + "=")] + [f"{key}={value}"]


def composes():
    mudados = []
    for app in list(APPS) + ["transmission"]:
        path = f"/var/lib/casaos/apps/{app}/docker-compose.yml"
        before = open(path, encoding="utf-8").read()
        doc = yaml.safe_load(before)
        if app == "transmission":
            for svc in doc["services"].values():
                set_env(svc, "WHITELIST", WHITELIST)
        else:
            rede, bridge, faixa, antiga, elos = APPS[app]
            nets = doc.get("networks") or {}
            nets.pop(antiga, None)
            default = nets.get("default") or {}
            default.update({"name": rede, "driver_opts": {"com.docker.network.bridge.name": bridge},
                            "ipam": {"config": [{"subnet": faixa}]}})
            nets["default"] = default
            for e in elos:
                nets[e] = {"external": True}
            doc["networks"] = nets
            for svc in doc.get("services", {}).values():
                svc["networks"] = {"default": {}, **{e: {} for e in elos}}
        old_norm, new = dump(yaml.safe_load(before)), dump(doc)
        diff = list(difflib.unified_diff(old_norm.splitlines(), new.splitlines(), path, path + " (novo)", lineterm="", n=1))
        print(f"\n===== {app} =====")
        print("\n".join(diff) if diff else "(sem mudança)")
        fora = app in APPS and APPS[app][0] not in subprocess.run(
            ["sh", "-c", f"docker ps -q --filter label=com.docker.compose.project={app} | xargs -r docker inspect -f '{{{{range $k,$v := .NetworkSettings.Networks}}}}{{{{$k}}}} {{{{end}}}}'"],
            capture_output=True, text=True).stdout
        if fora and not diff:
            print(f"(compose já novo; contêiner ainda na rede antiga: será recriado)")
            if APPLY:
                mudados.append(app)
        if diff and APPLY:
            bak = f"{path}.bak-redes-{STAMP}"
            if not os.path.exists(bak):
                open(bak, "w", encoding="utf-8").write(before)
                os.chmod(bak, 0o600)
            open(path, "w", encoding="utf-8").write(new)
            mudados.append(app)
    return mudados


def recreate(mudados):
    print("\n===== recriar apps e limpar redes antigas =====")
    for app in mudados:
        d = f"/var/lib/casaos/apps/{app}"
        run(["docker", "compose", "-p", app, "--project-directory", d, "-f", f"{d}/docker-compose.yml", "up", "-d"])
    for app in mudados:
        if app in APPS:
            run(["docker", "network", "rm", APPS[app][3]])
    for n in ORFAS:
        run(["docker", "network", "rm", n])


def ufw():
    print("\n===== ufw =====")
    status = subprocess.run(["ufw", "status"], capture_output=True, text=True).stdout
    if not re.search(rf"9091/tcp\s+ALLOW IN\s+{re.escape(RADARR_IP)}\b", status):
        run(["ufw", "insert", "1", "allow", "from", RADARR_IP, "to", "any", "port", "9091", "proto", "tcp",
             "comment", "Radarr -> Transmission"])
    if not re.search(rf"DENY IN\s+{re.escape(MIDIA)}\b", status):
        run(["ufw", "insert", "2", "deny", "from", MIDIA, "comment", "conteineres de midia nao abrem nada no servidor"])
    if "172.16.0.0/12" in status and "9091" in status:
        run(["ufw", "delete", "allow", "from", "172.16.0.0/12", "to", "any", "port", "9091", "proto", "tcp"])


MARK_SAIDA = "# redes de mídia: só saem para a própria rede, as elo e a internet (redes-menor-acesso.py)"
SAIDA = [MARK_SAIDA,
         "-A DOCKER-USER -i br-elo-prow-rad -o br-elo-prow-rad -j RETURN",
         "-A DOCKER-USER -s 172.16.15.18 -i br-elo-baz-jel -o br-elo-baz-jel -j RETURN",
         "-A DOCKER-USER -i br-elo-baz-jel -o br-elo-baz-jel -j DROP",
         f"-A DOCKER-USER -s {MIDIA} -o br+ -j DROP",
         f"-A DOCKER-USER -s {MIDIA} -o docker0 -j DROP"]


def docker_user():
    print("\n===== DOCKER-USER (after.rules) =====")
    text = open(AFTER, encoding="utf-8").read()
    if MARK_REDES in text:
        if MARK_SAIDA in text:
            print("(já aplicado)")
            return
        # Segunda leva: um contêiner de mídia não chega a outra rede Docker (ex.: portas publicadas
        # da Gumo, que o DNAT manda direto para a rede delas). Entra logo depois da primeira leva.
        last = f"-A DOCKER-USER -o {BRIDGES_MIDIA[-1]} -s 192.168.16.0/20 -j DROP\n"
        j = text.index(last, text.index(MARK_REDES)) + len(last)
        novo = text[:j] + "\n".join(SAIDA) + "\n" + text[j:]
        print("\n".join(SAIDA))
        if APPLY:
            open(AFTER, "w", encoding="utf-8").write(novo)
        return
    if MARK_ISOL not in text:
        sys.exit("O bloco DOCKER-USER do servidor-wifi-e-saida.sh não está em after.rules; rode aquele antes.")
    anchor = "-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN\n"
    i = text.index(MARK_ISOL)
    j = text.index(anchor, i) + len(anchor)
    lines = [MARK_REDES]
    for br in BRIDGES_MIDIA:
        lines += [f"-A DOCKER-USER -i {br} -o {br} -j RETURN",
                  f"-A DOCKER-USER -o {br} -s 172.16.0.0/12 -j DROP",
                  f"-A DOCKER-USER -o {br} -s 192.168.16.0/20 -j DROP"]
    lines += SAIDA
    novo = text[:j] + "\n".join(lines) + "\n" + text[j:]
    print("\n".join(lines))
    if APPLY:
        bak = f"{AFTER}.bak-redes-{STAMP}"
        if not os.path.exists(bak):
            open(bak, "w", encoding="utf-8").write(text)
        open(AFTER, "w", encoding="utf-8").write(novo)


def main():
    if os.geteuid() != 0:
        sys.exit("Rode com sudo.")
    for e in ["elo-prowlarr-radarr", "elo-bazarr-jellyfin"]:
        if subprocess.run(["docker", "network", "inspect", e], capture_output=True).returncode:
            sys.exit(f"Falta a rede {e} (criada junto com o ~/arr/compose.yaml).")
    mudados = composes()
    if APPLY:
        recreate(mudados)
    ufw()
    docker_user()
    if APPLY:
        run(["ufw", "reload"])
        subprocess.run(["sh", "-c", "sleep 25; echo; docker network ls --format '{{.Name}}' | sort | tr '\\n' ' '; echo; "
                        "ip -br link | grep -E '^br-' | awk '{print $1}' | tr '\\n' ' '; echo; "
                        "docker ps --format '{{.Names}}\\t{{.Status}}'; ufw status numbered | head -8; "
                        "iptables -S DOCKER-USER | head -24"])
    else:
        print("\nNada foi gravado. Para aplicar: sudo python3 ~/redes-menor-acesso.py --apply")


if __name__ == "__main__":
    main()
