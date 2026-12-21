# Wardrowbe (CT `wardrowbe`)

Zurück zur [Übersicht](../../README.md). LXC von OpenTofu ([proxmox-tofu.md](../proxmox-tofu.md)). Playbook:
`playbooks/wardrowbe.yml`, Variablen: `host_vars/wardrowbe.yml`.

- URL: `https://wardrowbe.<tailnet>`. Stack unter `/srv/wardrowbe`: `postgres:15-alpine`, `redis:7-alpine`, `backend`/`worker`/`image-worker`
  (`ghcr.io/anyesh/wardrowbe:backend-latest`), `frontend` (`frontend-latest`) und **Caddy** (`caddy:2`, ersetzt das nginx von Upstream)
  auf `127.0.0.1:8080`, davor `tailscale serve` (443).
- Alembic-Migrationen führt die Rolle nach `up` aus, ebenso der Update-Hook `post-up` (`homelab-update`).
- KI: OpenAI-kompatible API über `wardrowbe_ai_base_url`, `_vision_model`, `_text_model` in `host_vars`, Key `vault_wardrowbe_ai_api_key`.
- Secrets (`vault_wardrowbe_*`, Erzeugen mit `openssl rand -hex 32`): `secret_key`, `nextauth_secret` (≥32 Zeichen), `db_password`,
  `forward_auth_secret` (≥32), `hermes_api_key` (≥32), `ai_api_key`, `restic_password`.
  Nextcloud-Backup-User und App-Passwort sind homelab-weit.

## Erste Einrichtung

Reihenfolge: `tofu apply` → [Pocket ID](pocket-id.md#erste-einrichtung) (Playbook, Admin, OIDC-Client) → in `host_vars/wardrowbe.yml`
`wardrowbe_oidc_client_id`, `wardrowbe_users` (E-Mail) und `wardrowbe_hermes_login` setzen → Playbook `wardrowbe`
mit `-e homelab_bootstrap=true`. Das Playbook bricht bei verbliebenem `CHANGEME` ab.

## Login-Modell

Upstream zeigt im Browser **nur** Forward-Auth, sobald `FORWARD_AUTH_SECRET` gesetzt ist. OIDC läuft daneben nur für die Mobile-App.

```mermaid
flowchart LR
  B[Browser im Tailnet] -->|Tailscale-User-Login| TS[tailscale serve]
  M[Mobile-App] -->|OIDC, PKCE| P[Pocket ID]
  M -->|/api/v1/, ohne Proxy-Header| C
  H[Hermes] -->|X-Api-Key| TS
  TS --> C[Caddy]
  C -->|Remote-User/-Email + X-Forward-Auth-Secret| W[wardrowbe]
```

- **Browser im Tailnet:** automatischer Login mit der Tailscale-Identität, aber nur für Logins aus `wardrowbe_users`
  (`host_vars/wardrowbe.yml`). `tailscale serve` setzt `Tailscale-User-Login` (und entfernt vom Client gesendete Kopien),
  Caddy ordnet ihn der dort eingetragenen E-Mail zu (`Remote-User`/`Remote-Email` + `X-Forward-Auth-Secret`).
  Nötig, weil Tailscale-Logins wie `name@github` keine E-Mail sind. Getaggte Geräte haben keine Identität.
- **Mobile-App:** OIDC über den Pocket-ID-Public-Client; `/api/v1/`-Requests bekommen keine Proxy-Header. App und Browser
  landen im selben Konto, wenn die **E-Mail in `wardrowbe_users` der Pocket-ID-E-Mail entspricht**.
- **Hermes:** Header `X-Api-Key: <vault_wardrowbe_hermes_api_key>` (hermes-agent-1 ist getaggt: Tailscale-ACL muss tcp:443
  auf den Server erlauben). Steht `wardrowbe_hermes_login` in `wardrowbe_users`, arbeitet Hermes in diesem Konto; ein
  anderer Name (z.B. `hermes`) ergibt ein eigenes Hermes-Konto mit `wardrowbe_hermes_email`. Wardrowbe erlaubt nur
  **eine** Proxy-Identität pro Konto, deshalb kann Hermes nicht als Zweitidentität in deinem Konto laufen.

Token für Hermes holen (7 Tage gültig), dann `Authorization: Bearer $TOKEN` auf `/api/v1/*`:

```bash
curl -sS -X POST https://wardrowbe.<tailnet>/api/v1/auth/sync -H "X-Api-Key: $KEY"   # -> access_token
```

## Backup

Pre-Hook: `pg_dump --clean --if-exists` nach `/srv/wardrowbe/backup/db-dump.sql`. In restic: `uploads` und `backup`. **Nicht** gesichert:
rohes Postgres, Redis, `rembg_models` (lädt sich neu). Update: `homelab-update` (So 03:30, Backup zuerst).

## Restore

Allgemeiner Ablauf: [Backup & Restore](../backup-restore.md#disaster-recovery-leere-disk--laufende-dienste).

```bash
# Playbook ohne Stack und ohne Timer
ansible-playbook site.yml -K --limit wardrowbe -e homelab_bootstrap=true \
  -e wardrowbe_stack_started=false -e backup_timers_enabled=false -e docker_update_enabled=false
# auf dem CT als root
homelab-restic restore latest --host wardrowbe --tag wardrowbe --target /
# Playbook normal laufen lassen (startet den Stack)
ansible-playbook site.yml -K --limit wardrowbe
# auf dem CT
cd /srv/wardrowbe
docker compose exec -T postgres psql -U wardrobe wardrobe < backup/db-dump.sql
docker compose exec backend alembic upgrade head
```
