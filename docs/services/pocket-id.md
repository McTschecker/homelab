# Pocket ID (CT `pocket-id`)

Zurück zur [Übersicht](../../README.md). OIDC-Provider mit Passkeys für das Homelab, LXC von OpenTofu
([proxmox-tofu.md](../proxmox-tofu.md)). Playbook: `playbooks/pocket-id.yml`, Variablen: `host_vars/pocket-id.yml`.

- URL: `https://pocket-id.<tailnet>`. Image `ghcr.io/pocket-id/pocket-id:v3` (rollend innerhalb v3; **Major-Upgrades manuell**
  nach [pocket-id.org/docs/setup/upgrading](https://pocket-id.org/docs/setup/upgrading), vorher Export/Backup).
- Lauscht nur auf `127.0.0.1:1411`, `tailscale serve` veröffentlicht 443. Stack unter `/srv/pocket-id`.
- Secrets: `vault_pocket_id_encryption_key`, `vault_pocket_id_restic_password`
  (Erzeugen: `openssl rand -hex 32`). Nextcloud-Backup-User und App-Passwort sind homelab-weit.

## Erste Einrichtung

Reihenfolge: `tofu apply` → Playbook `pocket-id` → Admin und OIDC-Client einrichten → Wardrowbe konfigurieren
([wardrowbe.md](wardrowbe.md#erste-einrichtung)).

1. **URL sofort nach dem ersten Start öffnen!** Solange kein Admin existiert, kann jeder im Tailnet, der den Dienst erreicht,
   den Admin anlegen. Admin und Passkey erstellen.
2. **Zugang verloren?** Einmal-Token erzeugen:
   ```bash
   cd /srv/pocket-id && docker compose exec pocket-id /app/pocket-id one-time-access-token <user>
   ```
3. **OIDC-Client für Wardrowbe:** *Administration → OIDC Clients* → neuer Client „wardrowbe“, **Public Client** und **PKCE** aktivieren,
   Callback-URL `https://wardrowbe.<tailnet>/api/v1/auth/mobile-callback`. Die Client-ID nach `host_vars/wardrowbe.yml`
   (`wardrowbe_oidc_client_id`). Es gibt kein Client-Secret.

## Backup

Der Pre-Hook erzeugt mit dem offiziellen, konsistenten Export (`docker compose run --rm -T pocket-id /app/pocket-id export --path -`)
`/srv/pocket-id/backup/pocket-id-export.zip`. Nur dieses Verzeichnis liegt im restic-Repo, nicht die laufende SQLite-DB.
Der **`ENCRYPTION_KEY` ist nicht im Export**: im Passwortmanager aufbewahren und nie ändern.

## Restore

Allgemeiner Ablauf: [Backup & Restore](../backup-restore.md#disaster-recovery-leere-disk--laufende-dienste).

```bash
# Host neu, Playbook ohne Stack und ohne Timer:
ansible-playbook site.yml -K --limit pocket-id -e homelab_bootstrap=true \
  -e pocket_id_stack_started=false -e backup_timers_enabled=false -e docker_update_enabled=false
# auf dem CT als root:
homelab-restic restore latest --host pocket-id --tag pocket-id --target /
cd /srv/pocket-id
docker compose run --rm -T pocket-id /app/pocket-id import --yes --path - < backup/pocket-id-export.zip
docker compose up -d
```

Danach `ansible-playbook site.yml -K` ohne Overrides (aktiviert Timer), Backup testen.
