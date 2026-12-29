#!/usr/bin/env python3
"""Endurece os apps de mídia do gumolab-srv (MacBook Pro 2011).

Roda com sudo. Sem argumentos, só mostra o que mudaria (diff). Com --apply,
grava, recria os contêineres e acerta as pastas.

O que faz:
  1. Tira `privileged` de Jellyfin, Transmission, Prowlarr, Stirling PDF e Dockhand
     (compose do CasaOS em /var/lib/casaos/apps/<app>/docker-compose.yml).
  2. Jellyfin: deixa só /dev/dri (VAAPI) e tira os dispositivos e a pasta de
     Raspberry Pi (/dev/vcsm, /dev/vchiq, /dev/video10-12, /opt/vc/lib), que
     não existem neste MacBook e impediriam o contêiner de subir sem privileged.
     Acrescenta os grupos video (44) e render (993) do host.
  3. Jellyfin, Transmission e Prowlarr: PGID=1002 (grupo media) e UMASK=002.
  4. Dockhand: publica a porta 30303 só em 127.0.0.1 (o Caddy continua servindo
     https://dockhand.home).
  5. Pastas: biblioteca, downloads e configs dos apps de mídia com grupo media,
     setgid nas pastas e escrita para o grupo; tira o 777 de Downloads e configs.
  6. Com --cloudflared: empacota /etc/cloudflared e mariana-sourcing-mcp/secrets
     em /home/altair/root-secrets.tar (600, do altair) para o Mac buscar e cifrar,
     e apaga de /etc/cloudflared as credenciais (json, token, cert.pem).

Desfazer: cada compose fica com cópia .bak-20261229 ao lado; copie de volta e
rode `docker compose -p <app> up -d` na pasta do app.
"""
import difflib
import grp
import os
import subprocess
import sys
import tarfile

import yaml

APPLY = "--apply" in sys.argv
CLOUDFLARED = "--cloudflared" in sys.argv
STAMP = "20261229"
APPS = ["jellyfin", "transmission", "prowlarr", "stirling-pdf", "big-bear-dockhand"]
MEDIA_GID = grp.getgrnam("media").gr_gid  # 1002
MEDIA_APPS = {"jellyfin", "transmission", "prowlarr"}
RPI_DEVICES = ("/dev/vcsm", "/dev/vchiq", "/dev/video10", "/dev/video11", "/dev/video12")


def set_env(svc, key, value):
    env = svc.get("environment")
    if env is None:
        svc["environment"] = {key: value}
    elif isinstance(env, dict):
        env[key] = value
    else:
        env[:] = [e for e in env if not str(e).startswith(key + "=")] + [f"{key}={value}"]


def fix_service(app, svc):
    svc.pop("privileged", None)
    if app in MEDIA_APPS:
        set_env(svc, "PGID", str(MEDIA_GID))
        set_env(svc, "UMASK", "002")
    if app == "jellyfin":
        devs = svc.get("devices") or []
        devs = [d for d in devs if not str(d.get("source") if isinstance(d, dict) else d).startswith(RPI_DEVICES)]
        if not any("/dev/dri" in str(d) for d in devs):
            devs.append("/dev/dri:/dev/dri")
        svc["devices"] = devs
        vols = svc.get("volumes") or []
        svc["volumes"] = [v for v in vols if "/opt/vc" not in str(v.get("source") if isinstance(v, dict) else v)]
        svc["group_add"] = sorted(set(map(str, svc.get("group_add") or [])) | {"44", "993"})
    if app == "big-bear-dockhand":
        new = []
        for p in svc.get("ports") or []:
            if isinstance(p, dict) and str(p.get("published")) == "30303":
                p["host_ip"] = "127.0.0.1"
            elif isinstance(p, str) and p.split(":")[0] == "30303":
                p = "127.0.0.1:" + p
            new.append(p)
        svc["ports"] = new


def run(cmd, **kw):
    print("+", " ".join(cmd))
    if APPLY:
        subprocess.run(cmd, check=True, **kw)


def composes():
    changed = []
    for app in APPS:
        path = f"/var/lib/casaos/apps/{app}/docker-compose.yml"
        before = open(path, encoding="utf-8").read()
        doc = yaml.safe_load(before)
        for svc in doc.get("services", {}).values():
            fix_service(app, svc)
        after = yaml.safe_dump(doc, sort_keys=False, allow_unicode=True, width=4096)
        old_norm = yaml.safe_dump(yaml.safe_load(before), sort_keys=False, allow_unicode=True, width=4096)
        diff = list(difflib.unified_diff(old_norm.splitlines(), after.splitlines(), path, path + " (novo)", lineterm="", n=1))
        print(f"\n===== {app} =====")
        print("\n".join(diff) if diff else "(sem mudança)")
        if diff and APPLY:
            bak = f"{path}.bak-{STAMP}"
            if not os.path.exists(bak):
                open(bak, "w", encoding="utf-8").write(before)
                os.chmod(bak, 0o600)
            open(path, "w", encoding="utf-8").write(after)
            changed.append(app)
    return changed


def recreate(apps):
    for app in apps:
        d = f"/var/lib/casaos/apps/{app}"
        run(["docker", "compose", "-p", app, "--project-directory", d, "-f", f"{d}/docker-compose.yml", "up", "-d"])


def folders():
    print("\n===== pastas =====")
    trees = ["/DATA/Media", "/srv/storage/Media", "/DATA/Downloads/complete",
             "/DATA/Downloads/incomplete", "/DATA/Downloads/watch"]
    configs = ["/DATA/AppData/jellyfin/config", "/DATA/AppData/transmission/config",
               "/DATA/AppData/prowlarr/config", "/DATA/AppData/radarr", "/DATA/AppData/bazarr"]
    for t in trees:
        run(["chgrp", "-R", "media", t])
        run(["chmod", "-R", "g+rwX,o-w", t])
        run(["find", t, "-type", "d", "-exec", "chmod", "g+s", "{}", "+"])
    run(["chgrp", "media", "/DATA/Downloads"])
    run(["chmod", "2775", "/DATA/Downloads"])
    for c in configs:
        run(["chgrp", "-R", "media", c])
        run(["chmod", "2770", c])


def cloudflared():
    print("\n===== /etc/cloudflared =====")
    out = "/home/altair/root-secrets.tar"
    print(f"+ empacotar /etc/cloudflared e /home/altair/mariana-sourcing-mcp/secrets em {out}")
    secret_files = [f for f in os.listdir("/etc/cloudflared")
                    if f.endswith(".json") or f.endswith(".token") or f == "cert.pem"]
    print("+ apagar de /etc/cloudflared:", ", ".join(sorted(secret_files)))
    if not APPLY:
        return
    with tarfile.open(out, "w") as tar:
        tar.add("/etc/cloudflared", arcname="etc-cloudflared")
        s = "/home/altair/mariana-sourcing-mcp/secrets"
        if os.path.isdir(s):
            tar.add(s, arcname="mariana-sourcing-mcp-secrets")
    os.chown(out, 1000, 1000)
    os.chmod(out, 0o600)
    for f in secret_files:
        os.remove(os.path.join("/etc/cloudflared", f))
    s = "/home/altair/mariana-sourcing-mcp/secrets"
    if os.path.isdir(s):
        subprocess.run(["rm", "-rf", s], check=True)


def caddy_radarr():
    """Acrescenta radarr.home ao Caddy (fora do bloco do mac-lan-apps.py)."""
    print("\n===== Caddy: radarr.home =====")
    path = "/etc/caddy/Caddyfile"
    text = open(path, encoding="utf-8").read()
    if "radarr.home" in text:
        print("(já existe)")
        return
    san = subprocess.run(["openssl", "x509", "-in", "/etc/caddy/lan/lan.pem", "-noout", "-ext", "subjectAltName"],
                         capture_output=True, text=True).stdout
    if "radarr.home" in san or "*.home" in san:
        site = "radarr.home {\n\ttls /etc/caddy/lan/lan.pem /etc/caddy/lan/lan-key.pem\n\treverse_proxy 127.0.0.1:7878\n}\n"
    else:
        site = "http://radarr.home {\n\treverse_proxy 127.0.0.1:7878\n}\n"
    block = "\n# radarr.home (media-hardening.py, 20261229)\n" + site
    print(block)
    if not APPLY:
        return
    bak = f"{path}.bak-{STAMP}"
    if not os.path.exists(bak):
        open(bak, "w", encoding="utf-8").write(text)
    open(path, "w", encoding="utf-8").write(text.rstrip("\n") + "\n" + block)
    ok = subprocess.run(["caddy", "validate", "--config", path, "--adapter", "caddyfile"], capture_output=True, text=True)
    if ok.returncode:
        open(path, "w", encoding="utf-8").write(text)
        print("caddy validate falhou; Caddyfile restaurado:\n", ok.stderr[-600:])
        return
    subprocess.run(["systemctl", "reload", "caddy"], check=True)


def main():
    if os.geteuid() != 0:
        sys.exit("Rode com sudo.")
    changed = composes()
    if APPLY:
        recreate(changed)
    folders()
    caddy_radarr()
    if CLOUDFLARED:
        cloudflared()
    if APPLY:
        print("\n===== depois =====")
        subprocess.run(["sh", "-c", "docker ps --format '{{.Names}}\t{{.Status}}' && "
                        "docker inspect -f '{{.Name}} privileged={{.HostConfig.Privileged}}' $(docker ps -q)"])
    else:
        print("\nNada foi gravado. Para aplicar: sudo python3 ~/media-hardening.py --apply --cloudflared")


if __name__ == "__main__":
    main()
