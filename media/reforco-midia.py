#!/usr/bin/env python3
"""Reforços dos apps de mídia do gumolab-srv (29/12/2026).

  sudo python3 reforco-midia.py              simula: mostra o que muda, não grava
  sudo python3 reforco-midia.py --apply      aplica
  sudo python3 reforco-midia.py --rollback   desfaz (composes, pastas, donos, firewall)

1. Transmission sai da rede do servidor: rede própria (midia-transmission), pares na 41414
   abertos para a internet, painel só em 127.0.0.1 (o túnel entra por ali) e ligação com o
   Radarr pela rede interna elo-radarr-transmission (Radarr fixo em 172.16.15.34).
2. Um usuário por app, nenhum é o altair (uid 1000): midia-transmission 2001, midia-radarr
   2002, midia-bazarr 2003, midia-jellyfin 2004, midia-prowlarr 2005 (grupo media),
   ferramenta-pdf 2006 (grupo próprio).
3. Montagens mínimas. Downloads e biblioteca do SSD vão para /DATA/midia (mesmo disco: só
   rename) e /DATA/Downloads, /DATA/Media viram links para lá (scripts do servidor seguem).
   Radarr monta /DATA/midia em /DATA (por dentro os caminhos não mudam, e some o AppData);
   Bazarr só a biblioteca; Jellyfin a biblioteca só leitura e salva metadados no /config.
4. no-new-privileges e cap_drop ALL + CHOWN, DAC_OVERRIDE, FOWNER, SETGID, SETUID. Se um
   app não subir assim, ele volta só com no-new-privileges e, se ainda falhar, sem travas.

Depois do --apply, o cliente de download do Radarr precisa apontar para `transmission:9091`
(a sessão do Claude faz isso pela API).
"""
import os
import re
import shutil
import subprocess
import sys
import time

import yaml

MODE = "apply" if "--apply" in sys.argv else "rollback" if "--rollback" in sys.argv else "dry"
STAMP = "20261229"
MEDIA_GID = 1002
USERS = {  # nome: (uid, gid do grupo principal)
    "midia-transmission": (2001, MEDIA_GID), "midia-radarr": (2002, MEDIA_GID),
    "midia-bazarr": (2003, MEDIA_GID), "midia-jellyfin": (2004, MEDIA_GID),
    "midia-prowlarr": (2005, MEDIA_GID), "ferramenta-pdf": (2006, 2006),
}
CONFIGS = {  # pasta de config: (uid, gid)
    "/DATA/AppData/transmission/config": (2001, MEDIA_GID), "/DATA/AppData/radarr": (2002, MEDIA_GID),
    "/DATA/AppData/bazarr": (2003, MEDIA_GID), "/DATA/AppData/jellyfin/config": (2004, MEDIA_GID),
    "/DATA/AppData/prowlarr/config": (2005, MEDIA_GID), "/DATA/AppData/big-bear-stirling-pdf/configs": (2006, 2006),
}
MIDIA = "/DATA/midia"
MOVES = [("/DATA/Downloads", f"{MIDIA}/Downloads"), ("/DATA/Media", f"{MIDIA}/Media")]
CAPS = ["CHOWN", "DAC_OVERRIDE", "FOWNER", "SETGID", "SETUID"]
ELO_RT = ("elo-radarr-transmission", "172.16.15.32/28", "br-elo-rad-tra")
RADARR_ELO_IP = "172.16.15.34"
TR_SUBNET, TR_GW, TR_BRIDGE = "172.16.9.0/24", "172.16.9.1", "br-transmission"
WHITELIST = f"127.0.0.1,{TR_GW},{RADARR_ELO_IP}"
ARR = "/home/altair/arr/compose.yaml"
CASA = "/var/lib/casaos/apps/{}/docker-compose.yml"
JF_OPTS = "/DATA/AppData/jellyfin/config/data/root/default"
AFTER = "/etc/ufw/after.rules"
MARK = "# reforço: Transmission na própria rede (reforco-midia.py)"
CONTAINERS = ["radarr", "bazarr", "jellyfin", "transmission", "prowlarr", "StirlingPDF"]
HEALTH = {  # contêiner: (url, códigos aceitos)
    "radarr": ("http://127.0.0.1:7878/ping", {"200"}), "bazarr": ("http://127.0.0.1:6767/", {"200"}),
    "jellyfin": ("http://127.0.0.1:8097/health", {"200"}), "prowlarr": ("http://127.0.0.1:9696/ping", {"200"}),
    "transmission": ("http://127.0.0.1:9091/transmission/rpc", {"401", "409"}),
    "StirlingPDF": ("http://127.0.0.1:9092/", {"200", "302"}),
}


def sh(cmd, check=False, quiet=False):
    if not quiet:
        print("+", cmd if isinstance(cmd, str) else " ".join(cmd))
    if MODE == "dry":
        return subprocess.CompletedProcess(cmd, 0, "", "")
    return subprocess.run(cmd, shell=isinstance(cmd, str), check=check, capture_output=quiet, text=True)


def dump(d):
    return yaml.safe_dump(d, sort_keys=False, allow_unicode=True, width=4096)


def save(path, text):
    bak = f"{path}.bak-reforco-{STAMP}"
    if not os.path.exists(bak):
        shutil.copy2(path, bak)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def set_env(svc, key, value):
    env = svc.setdefault("environment", {})
    if isinstance(env, dict):
        env[key] = str(value)
    else:
        env[:] = [e for e in env if not str(e).startswith(key + "=")] + [f"{key}={value}"]


def harden(svc, level):
    for k in ("security_opt", "cap_drop", "cap_add"):
        svc.pop(k, None)
    if level >= 1:
        svc["security_opt"] = ["no-new-privileges:true"]
    if level >= 2:
        svc["cap_drop"] = ["ALL"]
        svc["cap_add"] = list(CAPS)


def map_volumes(svc, mapping):
    """mapping: {fonte antiga: (fonte nova, só leitura)}"""
    out = []
    for v in svc.get("volumes") or []:
        if isinstance(v, dict):
            src = v.get("source")
            if src in mapping:
                v["source"], ro = mapping[src]
                if ro:
                    v["read_only"] = True
        else:
            parts = str(v).split(":")
            if parts[0] in mapping:
                new, ro = mapping[parts[0]]
                parts[0] = new
                if ro and "ro" not in parts[2:]:
                    parts = parts[:2] + ["ro"]
                v = ":".join(parts)
        out.append(v)
    svc["volumes"] = out


# --------------------------------------------------------------------------- composes
def arr_compose(level=2):
    return f"""name: arr

# Radarr busca e importa os filmes; Bazarr baixa e sincroniza as legendas.
# Cada app roda com usuário próprio (nenhum é o altair) e o grupo media.
# O Radarr monta só /DATA/midia em /DATA: downloads e biblioteca do SSD no mesmo
# ponto de montagem (importação por hardlink) e sem o AppData dos outros apps.
# Gerado por infra-config/media/reforco-midia.py ({STAMP}).
services:
  radarr:
    image: lscr.io/linuxserver/radarr:latest
    container_name: radarr
    restart: unless-stopped
    networks:
      default:
        ipv4_address: 172.16.10.10
      elo-prowlarr-radarr: {{}}
      elo-radarr-transmission:
        ipv4_address: {RADARR_ELO_IP} # o Transmission só aceita este IP
    ports:
      - "7878:7878"
    environment:
      - PUID=2002 # midia-radarr
      - PGID={MEDIA_GID} # media
      - UMASK=002
      - TZ=Europe/Lisbon
    volumes:
      - /DATA/AppData/radarr:/config
      - {MIDIA}:/DATA
      - /srv/storage/Media:/srv/storage/Media # acervo antigo no HD
{hardening_yaml(level)}
  bazarr:
    image: lscr.io/linuxserver/bazarr:latest
    container_name: bazarr
    restart: unless-stopped
    networks:
      default: {{}}
      elo-bazarr-jellyfin:
        ipv4_address: 172.16.15.18 # só o Bazarr inicia conversa com o Jellyfin
    ports:
      - "6767:6767"
    environment:
      - PUID=2003 # midia-bazarr
      - PGID={MEDIA_GID} # media
      - UMASK=002
      - TZ=Europe/Lisbon
    volumes:
      - /DATA/AppData/bazarr:/config
      - {MIDIA}/Media:/DATA/Media
      - /srv/storage/Media:/srv/storage/Media
{hardening_yaml(level)}
networks:
  default:
    name: midia-arr
    driver_opts:
      com.docker.network.bridge.name: br-midia-arr
    ipam:
      config:
        - subnet: 172.16.10.0/24
  # Redes internas (sem internet) de duas pontas, criadas fora do compose.
  elo-prowlarr-radarr:
    external: true
  elo-bazarr-jellyfin:
    external: true
  elo-radarr-transmission:
    external: true
"""


def hardening_yaml(level):
    lines = []
    if level >= 1:
        lines.append("    security_opt: [\"no-new-privileges:true\"]")
    if level >= 2:
        lines += ["    cap_drop: [ALL]", f"    cap_add: [{', '.join(CAPS)}]"]
    return "\n".join(lines)


def casa_edit(app, doc, level=2):
    svc = next(iter(doc["services"].values()))
    if app == "transmission":
        svc.pop("network_mode", None)
        svc["ports"] = ["41414:41414/tcp", "41414:41414/udp", "127.0.0.1:9091:9091/tcp"]
        svc["networks"] = {"default": {}, ELO_RT[0]: {}}
        doc["networks"] = {"default": {"name": "midia-transmission",
                                       "driver_opts": {"com.docker.network.bridge.name": TR_BRIDGE},
                                       "ipam": {"config": [{"subnet": TR_SUBNET}]}},
                           ELO_RT[0]: {"external": True}}
        set_env(svc, "PUID", 2001); set_env(svc, "PGID", MEDIA_GID); set_env(svc, "WHITELIST", WHITELIST)
        map_volumes(svc, {"/DATA/Downloads": (f"{MIDIA}/Downloads", False),
                          "/DATA/Downloads/watch": (f"{MIDIA}/Downloads/watch", False)})
    elif app == "jellyfin":
        set_env(svc, "PUID", 2004); set_env(svc, "PGID", MEDIA_GID)
        map_volumes(svc, {"/DATA/Media": (f"{MIDIA}/Media", True), "/srv/storage/Media": ("/srv/storage/Media", True)})
    elif app == "prowlarr":
        set_env(svc, "PUID", 2005); set_env(svc, "PGID", MEDIA_GID)
    elif app == "stirling-pdf":
        set_env(svc, "PUID", 2006); set_env(svc, "PGID", 2006)
    harden(svc, level)
    return doc


CASA_APPS = {"transmission": "transmission", "jellyfin": "jellyfin", "prowlarr": "prowlarr", "stirling-pdf": "StirlingPDF"}


def write_composes(level_of):
    for app, ctr in CASA_APPS.items():
        path = CASA.format(app)
        src = open(f"{path}.bak-reforco-{STAMP}" if os.path.exists(f"{path}.bak-reforco-{STAMP}") else path, encoding="utf-8").read()
        doc = casa_edit(app, yaml.safe_load(src), level_of(ctr))
        new = dump(doc)
        if MODE == "dry":
            import difflib
            old = dump(yaml.safe_load(src))
            print(f"\n===== {app} =====")
            print("\n".join(difflib.unified_diff(old.splitlines(), new.splitlines(), path, path + " (novo)", lineterm="", n=1)))
        else:
            save(path, new)
    lvl = min(level_of("radarr"), level_of("bazarr"))
    if MODE == "dry":
        print("\n===== ~/arr/compose.yaml (novo) =====\n" + arr_compose(lvl))
    else:
        save(ARR, arr_compose(lvl))
        os.chown(ARR, 1000, 1000)


def up_all():
    sh(["docker", "compose", "-f", ARR, "--project-directory", "/home/altair/arr", "up", "-d"])
    for app in CASA_APPS:
        d = f"/var/lib/casaos/apps/{app}"
        sh(["docker", "compose", "-p", app, "--project-directory", d, "-f", f"{d}/docker-compose.yml", "up", "-d"])


def healthy(ctr):
    url, ok = HEALTH[ctr]
    r = subprocess.run(["curl", "-s", "-m", "5", "-o", "/dev/null", "-w", "%{http_code}", url], capture_output=True, text=True)
    return r.stdout in ok


# --------------------------------------------------------------------------- partes
def users():
    print("\n===== usuários =====")
    if subprocess.run(["getent", "group", "ferramenta-pdf"], capture_output=True).returncode:
        sh(["groupadd", "--system", "-g", "2006", "ferramenta-pdf"])
    for name, (uid, gid) in USERS.items():
        if subprocess.run(["getent", "passwd", name], capture_output=True).returncode:
            sh(["useradd", "--system", "-u", str(uid), "-g", str(gid), "-M", "-d", "/nonexistent",
                "-s", "/usr/sbin/nologin", "-c", "app de midia (reforco-midia.py)", name])


def elo():
    name, subnet, bridge = ELO_RT
    if subprocess.run(["docker", "network", "inspect", name], capture_output=True).returncode:
        sh(["docker", "network", "create", "--internal", "--subnet", subnet,
            "-o", f"com.docker.network.bridge.name={bridge}", "--label", "gumolab.papel=elo", name])


def move_dirs():
    print("\n===== pastas =====")
    if not os.path.isdir(MIDIA):
        sh(["install", "-d", "-o", "root", "-g", "media", "-m", "2775", MIDIA])
    for old, new in MOVES:
        if os.path.islink(old):
            continue
        sh(["mv", old, new])
        sh(["ln", "-s", os.path.relpath(new, "/DATA"), old])


def chown_configs():
    print("\n===== donos das configurações =====")
    for path, (uid, gid) in CONFIGS.items():
        sh(["chown", "-R", f"{uid}:{gid}", path])
    sh(["chown", "-R", "2001:media", f"{MIDIA}/Downloads/incomplete"])


def jellyfin_opts(enable_local):
    print("\n===== Jellyfin: metadados no /config =====")
    for lib in os.listdir(JF_OPTS):
        p = os.path.join(JF_OPTS, lib, "options.xml")
        if not os.path.isfile(p):
            continue
        t = open(p, encoding="utf-8").read()
        n = t
        for tag in ("SaveLocalMetadata", "SaveSubtitlesWithMedia", "SaveTrickplayWithMedia"):
            n = re.sub(rf"<{tag}>(true|false)</{tag}>", f"<{tag}>{'true' if enable_local else 'false'}</{tag}>", n)
        if n != t:
            print(f"  {lib}: SaveLocalMetadata/SaveSubtitlesWithMedia/SaveTrickplayWithMedia -> {'true' if enable_local else 'false'}")
            if MODE != "dry":
                save(p, n)


def firewall():
    print("\n===== firewall =====")
    st = subprocess.run(["ufw", "status"], capture_output=True, text=True).stdout
    if re.search(r"9091/tcp\s+ALLOW IN\s+172\.16\.10\.10\b", st):
        sh(["ufw", "delete", "allow", "from", "172.16.10.10", "to", "any", "port", "9091", "proto", "tcp"])
    for proto in ("tcp", "udp"):
        if re.search(rf"41414/{proto}\s+ALLOW IN\s+Anywhere", st):
            sh(["ufw", "delete", "allow", f"41414/{proto}"])
    text = open(AFTER, encoding="utf-8").read()
    if MARK in text:
        print("(DOCKER-USER já tem o bloco do Transmission)")
        return
    bloco_midia = [MARK, f"-A DOCKER-USER -i {TR_BRIDGE} -o {TR_BRIDGE} -j RETURN",
                   f"-A DOCKER-USER -o {TR_BRIDGE} -s 172.16.0.0/12 -j DROP",
                   f"-A DOCKER-USER -o {TR_BRIDGE} -s 192.168.16.0/20 -j DROP",
                   f"-A DOCKER-USER -s {RADARR_ELO_IP} -i {ELO_RT[2]} -o {ELO_RT[2]} -j RETURN",
                   f"-A DOCKER-USER -i {ELO_RT[2]} -o {ELO_RT[2]} -j DROP"]
    pares = [f"-A DOCKER-USER -i enp2s0f0 -o {TR_BRIDGE} -p tcp --dport 41414 -j RETURN",
             f"-A DOCKER-USER -i enp2s0f0 -o {TR_BRIDGE} -p udp --dport 41414 -j RETURN"]
    # O bloco de mídia entra antes da regra que barra mídia -> outras redes; os pares, antes do DROP da LAN.
    anchor_saida = "-A DOCKER-USER -s 172.16.8.0/21 -o br+ -j DROP\n"
    anchor_drop = "-A DOCKER-USER -i enp2s0f0 -j DROP\n"
    if anchor_saida not in text or anchor_drop not in text:
        sys.exit("after.rules sem as regras esperadas (rodar redes-menor-acesso.py antes).")
    novo = text.replace(anchor_saida, "\n".join(bloco_midia) + "\n" + anchor_saida, 1)
    novo = novo.replace(anchor_drop, "\n".join(pares) + "\n" + anchor_drop, 1)
    print("\n".join(bloco_midia + pares))
    if MODE != "dry":
        save(AFTER, novo)
        sh(["ufw", "reload"])


def apply():
    users(); elo(); jellyfin_opts(False); firewall()
    level = {c: 2 for c in CONTAINERS}
    write_composes(lambda c: level[c])
    if MODE == "dry":
        move_dirs(); chown_configs()
        print("\nNada foi gravado. Para aplicar: sudo python3 ~/reforco-midia.py --apply")
        return
    sh(["docker", "stop", *CONTAINERS])
    move_dirs(); chown_configs()
    up_all()
    for rodada in range(3):
        time.sleep(60)
        ruins = [c for c in CONTAINERS if not healthy(c)]
        print(f"\n== checagem {rodada + 1}: {'todos ok' if not ruins else 'com problema: ' + ', '.join(ruins)}")
        if not ruins:
            break
        for c in ruins:
            level[c] = max(level[c] - 1, 0)
            print(f"   {c}: travas reduzidas para o nível {level[c]} (2 = nnp + caps, 1 = só nnp, 0 = nenhuma)")
        write_composes(lambda c: level[c])
        up_all()
    print("\n===== estado final =====")
    subprocess.run("docker ps --format '{{.Names}}\\t{{.Status}}' | grep -vE 'salespilot|sales-pilot'; "
                   "ls -la /DATA; ufw status numbered | head -8; iptables -S DOCKER-USER | grep -E 'transmission|rad-tra|41414'",
                   shell=True)
    print("níveis de trava:", level)


def rollback():
    sh(["docker", "stop", *CONTAINERS])
    for app in CASA_APPS:
        b = CASA.format(app) + f".bak-reforco-{STAMP}"
        if os.path.exists(b):
            sh(["cp", "-p", b, CASA.format(app)])
    for p in (ARR, AFTER):
        b = f"{p}.bak-reforco-{STAMP}"
        if os.path.exists(b):
            sh(["cp", "-p", b, p])
    jellyfin_opts(True)
    for old, new in MOVES:
        if os.path.islink(old):
            sh(["rm", old]); sh(["mv", new, old])
    for path in CONFIGS:
        sh(["chown", "-R", "1000:media", path])
    sh(["ufw", "allow", "from", "172.16.10.10", "to", "any", "port", "9091", "proto", "tcp"])
    sh(["ufw", "allow", "41414/tcp"]); sh(["ufw", "allow", "41414/udp"]); sh(["ufw", "reload"])
    up_all()
    print("Desfeito. Os usuários midia-* e a rede elo-radarr-transmission ficaram (não atrapalham).")


if __name__ == "__main__":
    if os.geteuid() != 0:
        sys.exit("Rode com sudo.")
    rollback() if MODE == "rollback" else apply()
