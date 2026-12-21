# Wardrowbe (CT `wardrowbe`)

Zurück zur [Übersicht](../../README.md). LXC von OpenTofu ([proxmox-tofu.md](../proxmox-tofu.md)). Playbook:
`playbooks/wardrowbe.yml`, Variablen: `host_vars/wardrowbe.yml`.

- URL: `https://wardrowbe.<tailnet>`. Stack unter `/srv/wardrowbe`: `postgres:15-alpine`, `redis:7-alpine`, `backend`/`worker`/`image-worker`
  (`ghcr.io/anyesh/wardrowbe:backend-latest`), `frontend` (`frontend-latest`) und **Caddy** (`caddy:2`, ersetzt das nginx von Upstream)
  auf `127.0.0.1:8080`, davor `tailscale serve` (443).
- Alembic-Migrationen führt die Rolle nach `up` aus, ebenso der Update-Hook `post-up` (`homelab-update`).
- KI: OpenAI-kompatible API über `wardrowbe_ai_base_url`, `_vision_model`, `_text_model` in `host_vars`, Key `vault_wardrowbe_ai_api_key`.
- Secrets (`vault_wardrowbe_*`, Erzeugen mit `openssl rand -hex 32`): `secret_key`, `nextauth_secret` (≥32 Zeichen), `db_password`,
  `hermes_api_key` (≥32), `ai_api_key`, `restic_password`.
  Nextcloud-Backup-User und App-Passwort sind homelab-weit.

## Erste Einrichtung

Nach dem Anlegen des CT zuerst [Pocket ID](pocket-id.md#erste-einrichtung) einrichten. Die öffentliche
Client-ID in `host_vars/wardrowbe.yml` als `wardrowbe_oidc_client_id` eintragen. Die Secrets im Vault ergänzen und den CT einrichten.
Nach der ersten Anmeldung die Zuordnung für Hermes prüfen.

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

### Hermes liest den Kleiderschrank

Hermes benötigt im Tailnet TCP 443 und den Wert von `vault_wardrowbe_hermes_api_key` als
`WARDROWBE_API_KEY`. Bei **jedem GET** den Header `X-Api-Key` setzen, auch beim Bildabruf.
Caddy leitet diese Routen zur internen `hermes-api`. Die Antworten kommen direkt aus dem aktuellen
Bestand. Browser und App verwenden weiterhin die normale Wardrowbe-API mit OIDC.

| GET | Antwort |
| --- | --- |
| `/api/v1/items` | `items` und `total` für alle fertigen, nicht archivierten Teile mit Merkmalen, Trage- und Waschstatus |
| `/api/v1/items/{id}/image` | Kleidungsfoto aus `image_url` |
| `/api/v1/items/{id}/thumbnail` | Vorschau aus `thumbnail_url` |
| `/api/v1/outfits` | `outfits` und `total`, inklusive Status, Anlass, Saison, Bewertungen und Tragedatum |
| `/api/v1/analytics?days=30` | Wardrowbe-Statistik zu Bestand, Farben, Typen, Tragehäufigkeit, Bewertungen und Annahmequote. Der Trend umfasst volle Wochen, maximal zwölf. |

Die Listen sind vollständig. Foto-URLs sind relativ zur HTTPS-Basis-URL. `item_ids` verbindet ein Outfit
mit den aktuell sichtbaren Kleidungsstücken in der Reihenfolge des Outfits. Outfit-Vorschläge erstellt
Hermes selbst und lässt dabei Stücke mit `needs_wash: true` aus. Notizen, Preise, Standortdaten,
Familienbewertungen und unbearbeitete Original-Uploads werden nicht ausgegeben.

Schreibzugriffe und andere API-Pfade mit diesem Schlüssel erhalten HTTP 403. Es gibt keinen
Tokenaustausch. Frühere Sitzungen des separaten Hermes-Kontos bleiben bis zu ihrem Ablauf auf
dieses Konto beschränkt.

`wardrowbe_hermes_owner_id` ist die feste Benutzer-ID des freigegebenen Wardrowbe-Kontos.
Sie steht nach der Anmeldung im Feld `id` der Antwort von `GET /api/v1/auth/session`.
Bei einer neuen Datenbank die UUID in `host_vars/wardrowbe.yml` aktualisieren und das Playbook erneut
ausführen. Der Leser prüft bei jedem Abruf das aktive OIDC-Konto und filtert auf diese ID.

Die Lese-API verwendet das Backend-Image mit eigenem Einstiegspunkt und ohne veröffentlichten Port.
Sie greift auf Uploads nur lesend zu. Das PostgreSQL-Konto `wardrowbe_hermes` hat SELECT-Rechte auf
die benötigten Tabellen bzw. Spalten. Die Anwendung begrenzt den Zugriff auf das gewählte Konto.
Das Datenbankkennwort wird lokal in `/srv/wardrowbe/hermes-db.env` erzeugt. Nach Migrationen richtet
`/usr/local/sbin/wardrowbe-hermes-db` die Rechte erneut ein. Die Statistik nutzt die installierte
Wardrowbe-Funktion `get_analytics`. Nach Image-Updates alle Routen prüfen.

### Funktion prüfen

- Browser mit aktiver Tailscale-Verbindung öffnen, auf `/login` SSO wählen und den Passkey bestätigen.
  Nach der Rückkehr muss der eigene Kleiderschrank erscheinen.
- In der App dieselbe HTTPS-Basis-URL eintragen, Pocket ID bestätigen und dasselbe Konto prüfen.
  Bei einer Proxy-Fehlermeldung muss `/api/v1/auth/config` für `forward_auth` den Wert `false` liefern.
- Auf dem Hermes-Host mit gesetztem `WARDROWBE_API_KEY` und der HTTPS-Basis-URL in `URL`
  die Anzahl und die Lesbarkeit eines Vorschaubilds prüfen. Der Schlüssel geht über stdin an curl.

```bash
wardrowbe_get() {
  printf 'X-Api-Key: %s\n' "$WARDROWBE_API_KEY" | curl -fsS -H @- "$URL$1"
}
wardrowbe_get /api/v1/items | jq .total
wardrowbe_get /api/v1/outfits | jq .total
wardrowbe_get /api/v1/analytics | jq .wardrobe
preview=$(wardrowbe_get /api/v1/items | jq -r '.items[0].thumbnail_url // empty')
if [[ $preview == /api/v1/items/*/thumbnail ]]; then
  wardrowbe_get "$preview" | file -
fi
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
/usr/local/sbin/wardrowbe-hermes-db
```
