# homelab

Ein Ansible-Projekt (plus OpenTofu für Proxmox-Hosts) für das ganze Homelab: gemeinsames Inventory,
gemeinsame Variablen und **eine** verschlüsselte Secrets-Datei. Ziel ist Reproduzierbarkeit: Nach einem
Totalausfall reichen **neue Disk → Proxmox → Host (Tofu/VM) → Playbook → restic-Restore**.

| Host | Typ | Dienst | Details |
|---|---|---|---|
| `paperless` | VM (manuell, LUKS) | Paperless-ngx + Paperless-AI | [services/paperless.md](docs/services/paperless.md) |
| `pocket-id` | LXC (Tofu) | Pocket ID (OIDC mit Passkeys) | [services/pocket-id.md](docs/services/pocket-id.md) |
| `wardrowbe` | LXC (Tofu) | Wardrowbe (Kleiderschrank-App) | [services/wardrowbe.md](docs/services/wardrowbe.md) |

Gemeinsame Konzepte für alle Hosts:

| Thema | Umsetzung |
|---|---|
| Zugriff | ausschließlich über **Tailscale**; Dienste per HTTPS über `tailscale serve`, SSH nur auf `tailscale0` |
| Backup | pro Dienst eigenes restic-Repo → rclone → Nextcloud (ein gemeinsamer Backup-User), täglich 02:30; wöchentlich `restic check` ([Backup & Restore](docs/backup-restore.md)) |
| Updates | Debian: nur Security-Updates, kein Auto-Reboot (Hinweis per Webhook). Container: wöchentlich So 03:30, **immer erst Backup** |
| Benachrichtigung | Home-Assistant-Webhook, ausgelöst von `OnFailure=` jeder Unit und vom Reboot-Check |
| Secrets | **eine** Datei `secrets.yml` (ansible-vault, Passwort wird lokal abgefragt); Variablen-Dateien verweisen nur darauf (`{{ vault_* }}`) |

```
homelab/
├── ansible.cfg              # inventory = hosts.yml,hosts.tofu.yml; Vault-Abfrage über scripts/vault-pass.sh
├── hosts.yml                # von Hand angelegte Hosts (paperless); Gruppen linux > vms, cts
├── hosts.tofu.yml           # GENERIERT von OpenTofu: tofu_vms (unter vms), tofu_cts (unter cts)
├── secrets.yml              # ALLE Secrets (verschlüsselt, Vorlage: secrets.yml.example)
├── site.yml                 # alles: importiert playbooks/*.yml
├── playbooks/               # base.yml (alle Hosts), paperless.yml, pocket-id.yml, wardrowbe.yml
├── group_vars/all.yml       # homelab-weit: Admin-User, SSH-Keys, Tailnet, Webhook, Nextcloud-URL
├── host_vars/<host>.yml     # pro Host: Dienst-Variablen, Backup-Repo/-Pfade, Update-Verzeichnis
├── roles/
│   ├── base/        # alle Hosts: User, SSH-Härtung, nftables, Upgrades, Reboot-Check, Tailscale (+serve), Notify
│   ├── vm/          # nur VMs: qemu-guest-agent, cryptsetup/LUKS/TRIM
│   ├── docker/      # Docker Engine + Compose, generisches Auto-Update (homelab-update)
│   ├── backup/      # restic, rclone, homelab-backup/-check/-restic, Hooks
│   └── paperless/ pocket_id/ wardrowbe/   # je Dienst
├── tofu/                    # OpenTofu: VMs (Klon von Template 8000) und LXC-Container
├── docs/                    # Detaildokumentation (siehe unten)
├── scripts/vault-pass.sh    # fragt das Vault-Passwort einmal pro Lauf ab
└── .githooks/pre-commit     # verhindert unverschlüsseltes secrets.yml, Tofu-Secrets und Klartext-State
```

Variablen-Vorrang: `host_vars/<host>.yml` vor `group_vars/all.yml`. `tofu/secrets.auto.tfvars` (Proxmox-Token,
Root-Passwort, State-Passphrase; gitignored) gilt nur für OpenTofu.

## Schnellstart

```bash
brew install ansible ansible-lint shellcheck opentofu    # oder: pip install ansible-core ansible-lint
ansible-galaxy collection install -r requirements.yml
git config core.hooksPath .githooks                      # Schutz vor unverschlüsseltem Vault/State
cp secrets.yml.example secrets.yml                       # Werte: openssl rand -hex 32
$EDITOR secrets.yml && ansible-vault encrypt secrets.yml
```

- `CHANGEME`-Stellen in `group_vars/all.yml` (SSH-Key, Tailnet, Nextcloud-URL) und `host_vars/` anpassen.
- Später: `ansible-vault edit secrets.yml`; Passwort ändern: `ansible-vault rekey secrets.yml`.
  Werte dürfen kein `'` enthalten. Das Vault-Passwort wird bei jedem Lauf einmal abgefragt (nichts wird gespeichert)
  und gehört zusätzlich in den Passwortmanager ([Liste](docs/backup-restore.md#passwortmanager)).
- Tailscale-Admin-Konsole: *MagicDNS* und *HTTPS Certificates* aktivieren, Tailnet-Namen in `base_tailscale_tailnet`
  eintragen. Wiederverwendbarer Auth-Key (nicht ephemeral, Tag `tag:server`, dann
  `base_tailscale_extra_args: ["--advertise-tags=tag:server"]`) nach `vault_tailscale_auth_key`; Ablaufdatum notieren.
  Nach dem ersten Lauf je Maschine **„Disable key expiry“** setzen. ACL: nur eigene Geräte auf Port 22/443.
- Nextcloud: **ein** Backup-User für das ganze Homelab mit App-Passwort, Details in [Backup & Restore](docs/backup-restore.md#nextcloud-vorbereitung).
- Home Assistant: Automation mit Webhook-Trigger, die Skripte senden per `POST` JSON mit `title`, `message`, `host`:

  ```yaml
  alias: Homelab Benachrichtigung
  triggers:
    - trigger: webhook
      webhook_id: homelab-<langer-zufallswert>
      allowed_methods: [POST]
      local_only: true     # false, wenn HA nur über Tailscale (100.x) erreichbar ist
  actions:
    - action: notify.mobile_app_<dein_handy>
      data:
        title: "{{ trigger.json.title }}"
        message: "{{ trigger.json.message }}"
  ```

  Die Webhook-URL (`https://<ha>/api/webhook/homelab-<…>`) ist ein Secret: `vault_notify_webhook_url`.

## Neuen Host/Dienst anlegen

1. **Host erzeugen:** Container oder VM in `tofu/terraform.tfvars` eintragen (`containers` bzw. `vms`),
   `scripts/proxmox-root-ticket.sh` (TOTP für root@pam; nötig, sobald Container existieren), dann
   `cd tofu && tofu plan -out=plan.tfplan && tofu apply plan.tfplan` ([Proxmox & OpenTofu](docs/proxmox-tofu.md)).
   Danach im Router eine DHCP-Reservierung für die IP aus `tofu output` anlegen. Handinstallierte Hosts (wie `paperless`)
   stattdessen in `hosts.yml` (Gruppe `vms`) mit `homelab_lan_ip` in `host_vars/<host>.yml` eintragen.
2. **Konfiguration:** `host_vars/<host>.yml` (Dienst, `backup_*`, `docker_update_compose_dir`, `base_tailscale_serve`)
   und Secrets `vault_<dienst>_*` in `secrets.yml`. Rolle `roles/<dienst>/`, Playbook `playbooks/<dienst>.yml`
   (Vorlage: `playbooks/wardrowbe.yml`) und in `site.yml` importieren.
3. **Bootstrap** über das LAN (Container: Verbindung als `root`, `base` legt den Admin-User an; danach Tailscale + Firewall):
   ```bash
   ansible-playbook site.yml -K --limit <host> -e homelab_bootstrap=true
   ```
   Bricht ein Container-Bootstrap **nach** der SSH-Härtung ab (root-Login ist dann aus), mit
   `-e homelab_bootstrap_user=<base_admin_user>` wiederholen.
4. **Danach** normale Läufe über MagicDNS ohne `homelab_bootstrap`. Ab hier ist SSH nur noch über Tailscale möglich,
   Notzugang bleibt die Proxmox-Konsole.

## Betrieb

```bash
ansible-playbook site.yml -K                         # ganzes Homelab (fragt Vault- und sudo-Passwort)
ansible-playbook playbooks/wardrowbe.yml -K          # nur ein Dienst
ansible-playbook site.yml -K --check                 # Trockenlauf
ansible-playbook site.yml -K --tags backup           # nur eine Rolle
```

Auf dem jeweiligen Host (Units für alle Dienste gleich):

```bash
systemctl list-timers 'homelab-*'
sudo systemctl start homelab-backup.service          # Backup jetzt
sudo systemctl start homelab-update.service          # Update jetzt (inkl. Backup vorab)
journalctl -u homelab-backup -n 50                   # Logs; ebenso homelab-update, homelab-backup-check
sudo homelab-restic snapshots                        # restic mit fertiger Konfiguration
cd <docker_update_compose_dir> && sudo docker compose ps
```

| Timer (Standard) | Zeitpunkt |
|---|---|
| `homelab-backup.timer` | täglich 02:30 |
| `homelab-update.timer` | sonntags 03:30 (eigenes Backup vorab) |
| `homelab-backup-check.timer` | sonntags 05:30 |
| `homelab-reboot-check.timer` | täglich 08:00 |

Alle Timer laufen mit `Persistent=true` (verpasste Läufe, z.B. bei gesperrter LUKS-VM, werden nachgeholt).
Konfiguration auf dem Host liegt unter `/etc/homelab/` (0700, Secrets 0600). `homelab-notify` sendet eine Nachricht an den Webhook.

> `--check` auf einem **frischen** Host braucht vorab `sudo apt install python3-apt python3-debian`. Im Check-Mode
> werden Schritte, die von noch nicht installierter Software abhängen, als „ignoring“ ausgewiesen.

**Reboot:** Der Reboot-Check meldet sich per Webhook. `sudo reboot`; bei `paperless` danach die LUKS-Passphrase in der
Proxmox-Konsole eingeben. Container starten automatisch.

## Abnahme / Entwicklung

```bash
ansible-lint                                            # Profil "production" (.ansible-lint)
shellcheck -x roles/*/files/*.sh roles/backup/files/homelab-restic roles/paperless/files/backup-hook-* scripts/*.sh \
  .githooks/pre-commit
ansible-playbook site.yml --check -K
(cd tofu && tofu fmt -check -recursive && tofu validate)  # braucht secrets.auto.tfvars
ansible-inventory --graph                               # tofu_vms unter vms, tofu_cts unter cts
```

## Dokumentation

- [Proxmox & OpenTofu](docs/proxmox-tofu.md): Voraussetzungen, Token, neue VM/CT, State, Totalausfall der Tofu-Hosts
- [Backup & Restore](docs/backup-restore.md): Konzept, Zeitpläne, 3-2-1, Passwortmanager, Disaster-Recovery, Restore-Test
- [Paperless](docs/services/paperless.md) · [Pocket ID](docs/services/pocket-id.md) · [Wardrowbe](docs/services/wardrowbe.md)
- [Roadmap](docs/roadmap.md): Renovate + ansible-pull (Skizze)
