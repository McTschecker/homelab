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
3. Unter *Administration → Clients* den Client „wardrowbe“ als **Public Client mit PKCE** anlegen.
   Beide Callback-URLs einzeln eintragen und `<tailnet>` durch den tatsächlichen DNS-Suffix ersetzen.
   - Browser `https://wardrowbe.<tailnet>/api/auth/callback/oidc`
   - App `https://wardrowbe.<tailnet>/api/v1/auth/mobile-callback`

   Unter *General → Advanced → Tokens* den [Signaturalgorithmus](https://pocket-id.org/docs/guides/clients#pick-a-signing-algorithm)
   für diesen Client auf **RS256** setzen. NextAuth erwartet RS256. Das Wardrowbe-Backend akzeptiert RS256 und ES256.
   Mit ML-DSA-65 scheitert die Anmeldung nach der Rückkehr von Pocket ID.

   Den Zugriff auf die gewünschten Benutzer bzw. Gruppen beschränken. Die Client-ID in
   `host_vars/wardrowbe.yml` als `wardrowbe_oidc_client_id` hinterlegen. Ein Public Client hat kein Secret.

## Backup

Bei bereits installiertem Pocket ID mit vorhandenem Export-Hook lässt sich das Backup separat einrichten.
Fehlt ein Snapshot für diesen Host und Dienst, startet das Playbook bei aktivierten Timern sofort die erste Sicherung.

```bash
ansible-playbook playbooks/pocket-id.yml --tags backup
# Auf dem CT als root
homelab-restic snapshots --host pocket-id --tag pocket-id --latest 1
systemctl is-active homelab-backup.timer homelab-backup-check.timer
```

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
