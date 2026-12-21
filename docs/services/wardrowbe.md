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

Nach dem Anlegen des CT zuerst [Pocket ID](pocket-id.md#erste-einrichtung) einrichten. Die öffentliche
Client-ID in `host_vars/wardrowbe.yml` als `wardrowbe_oidc_client_id` eintragen. Für Hermes einen eigenen
Login und eine eigene E-Mail reservieren. Dann die Secrets im Vault ergänzen und den CT einrichten.

```bash
# Nur bei der Erstinstallation über den Proxmox-Sprungserver
ansible-playbook site.yml --limit wardrowbe -e homelab_bootstrap=true
# Spätere Änderungen über das Tailnet
ansible-playbook playbooks/wardrowbe.yml
```

## Anmeldung

Tailscale Serve stellt HTTPS bereit. Wer sich anmelden darf, wird am Client in Pocket ID festgelegt.
Browser und App nutzen denselben öffentlichen Client mit PKCE und zwei registrierten Callback-URLs.
Pocket ID muss die ID-Tokens dieses Clients mit **RS256** signieren.
Die App erhält die Client-ID über `GET /api/v1/auth/config`. Der Browser startet den Login über NextAuth.

[Wardrowbe](https://github.com/Anyesh/wardrowbe#authentication) beschreibt als Standard einen vertraulichen
Web-Client. Falls der Tokenaustausch mit dem öffentlichen Client fehlschlägt, für den Web-Callback einen
eigenen vertraulichen Client anlegen. Dann die bisherige ID in `wardrowbe_oidc_mobile_client_id` setzen,
die neue Web-ID in `wardrowbe_oidc_client_id` und das Web-Secret über eine Vault-Variable in
`wardrowbe_oidc_client_secret` einbinden. Der App-Client bleibt öffentlich.

### Hermes

Wardrowbe zeigt bei aktiviertem [Forward-Auth](https://github.com/Anyesh/wardrowbe/blob/main/docs/forward-auth.md)
im Browser nur die Proxy-Anmeldung. Deshalb erhalten weder Frontend noch Haupt-Backend das Proxy-Secret.
Nur für `POST /api/v1/auth/sync` mit passendem `X-Api-Key` setzt Caddy die feste Hermes-Identität und
leitet an `hermes-auth` weiter. Dieser interne Dienst nutzt dasselbe Backend-Image, dieselbe Datenbank
und denselben JWT-Signaturschlüssel. Er veröffentlicht keinen eigenen Host-Port. Caddy entfernt vom
Client gelieferte Identitätsheader und reicht den API-Key nicht weiter.

Hermes braucht TCP 443 in der Tailnet-ACL. Der Schlüssel liegt in `vault_wardrowbe_hermes_api_key`.
Die E-Mail `wardrowbe_hermes_email` darf keinem persönlichen Pocket-ID-Konto gehören, da Wardrowbe
Identitäten mit derselben verifizierten Adresse zusammenführen kann.

### Funktion prüfen

- Browser mit aktiver Tailscale-Verbindung öffnen, auf `/login` SSO wählen und den Passkey bestätigen.
  Nach der Rückkehr muss der eigene Kleiderschrank erscheinen.
- In der App dieselbe HTTPS-Basis-URL eintragen, Pocket ID bestätigen und dasselbe Konto prüfen.
  Bei einer Proxy-Fehlermeldung muss `/api/v1/auth/config` für `forward_auth` den Wert `false` liefern.
- Auf dem Hermes-Host mit gesetztem `KEY` und der Basis-URL in `URL` eine Sitzung prüfen.
  Der erste Aufruf liefert das Token, weitere API-Aufrufe nutzen es als Bearer-Token.

```bash
TOKEN=$(curl -fsS -X POST "$URL/api/v1/auth/sync" -H "X-Api-Key: $KEY" | jq -er .access_token)
curl -fsS "$URL/api/v1/auth/session" -H "Authorization: Bearer $TOKEN" | jq -r .email
unset TOKEN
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
