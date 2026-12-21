# Paperless-ngx (VM `paperless`)

Zurück zur [Übersicht](../../README.md). Playbook: `playbooks/paperless.yml`, Variablen: `host_vars/paperless.yml`.
Offizielle Compose-Variante *postgres + tika* (webserver, db, broker, tika, gotenberg) unter `/opt/paperless`,
Daten unter `/srv/paperless`. Erreichbar unter `https://paperless.<tailnet>.ts.net` (`paperless_url`, `tailscale serve`).
Die VM ist **nicht** in OpenTofu, sondern von Hand installiert (Debian 13, 40 GB Thin-Disk mit `discard=on`, **LUKS**,
manuelles Entsperren über die Proxmox-Konsole).

## VM anlegen (LUKS)

> **Die VM existiert schon?** In der VM mit `lsblk -o NAME,TYPE,MOUNTPOINT` prüfen, ob `/` auf einem Gerät mit `TYPE crypt` liegt.
> Neu installieren lässt sich am einfachsten, solange noch keine Daten darauf sind.

Vorher den Thin Pool prüfen ([proxmox-tofu.md](../proxmox-tofu.md#thin-pool-prüfen-nicht-überbuchen)). Debian-13-netinst-ISO
nach `local:iso/` laden, dann (VM-ID und Storage anpassen):

```bash
qm create 120 --name paperless --ostype l26 \
  --cores 2 --cpu host --memory 4096 \
  --scsihw virtio-scsi-single \
  --scsi0 local-lvm:40,discard=on,ssd=1,iothread=1 \
  --net0 virtio,bridge=vmbr0 \
  --ide2 local:iso/debian-13.<x>-amd64-netinst.iso,media=cdrom \
  --boot 'order=scsi0;ide2' \
  --agent enabled=1,fstrim_cloned_disks=1 \
  --onboot 1
```

- **Kein vTPM** und kein Clevis: Der vTPM-State läge unverschlüsselt auf dem Host. Entsperrt wird manuell.
- `discard=on` + `ssd=1` reichen TRIM aus der VM an den Thin Pool weiter.
- 4 GB RAM sind für Tika und Gotenberg sinnvoll; mit Paperless-AI (lokales OCR/Embeddings) mindestens 6 GB.
- Kein Port-Forwarding am Router. Die VM braucht nur ausgehenden Internetzugang.

Debian-Installer (Konsole der VM):

1. Hostname `paperless` (= Hostname im Inventory), Domain leer.
2. **Root-Passwort leer lassen**, dann bekommt der erste User automatisch `sudo`. Benutzername wie `base_admin_user` (`group_vars/all.yml`).
3. Partitionierung: **„Geführt – gesamte Platte verwenden mit verschlüsseltem LVM“**, „Alle Dateien auf eine Partition“.
4. Das Überschreiben der Platte mit Zufallsdaten **abbrechen**. Sonst wird der Thin-Volume komplett belegt (40 GB echter Platz).
5. Starke LUKS-Passphrase wählen und **sofort im Passwortmanager speichern**.
6. Software-Auswahl: nur **SSH-Server** und **Standard-Systemwerkzeuge**.

Nach dem ersten Boot (Passphrase in der Proxmox-Konsole):

```bash
lsblk --discard                 # DISC-GRAN/DISC-MAX ≠ 0 → TRIM kommt an
cat /etc/crypttab               # Optionen enthalten "discard" (setzt das Playbook sonst selbst)
sudo fstrim -av
```

Das Playbook ergänzt `discard` in `/etc/crypttab` (danach `update-initramfs`) und aktiviert `fstrim.timer`.

SSH-Key einmalig noch per Passwort über das LAN hinterlegen (IP = `homelab_lan_ip` in `host_vars/paperless.yml`):

```bash
ssh-copy-id <base_admin_user>@<homelab_lan_ip>
```

Der Public Key gehört zusätzlich in `group_vars/all.yml` → `base_admin_ssh_pubkeys`. Das Playbook setzt die Keys
**exklusiv** und schaltet danach die Passwort-Anmeldung ab.

## Erster Lauf

Konfiguration: `CHANGEME` in `group_vars/all.yml` und `host_vars/paperless.yml`, Secrets `vault_paperless_*` in `secrets.yml`
([Schnellstart](../../README.md#schnellstart)). Bootstrap über das LAN, danach nur noch Tailscale:

```bash
ansible-playbook site.yml -K --limit paperless -e homelab_bootstrap=true
ansible-playbook playbooks/paperless.yml -K       # weitere Läufe: nur Docker, Paperless, Backup
```

## Manuelle Schritte in Paperless

### Admin absichern (2FA)
1. Mit `vault_paperless_admin_user` / `vault_paperless_admin_password` anmelden. (`PAPERLESS_ADMIN_PASSWORD` gilt nur beim
   allerersten Start, spätere Änderungen im Vault ändern das Passwort nicht.)
2. Benutzermenü → **Mein Profil** → **Zwei-Faktor-Authentifizierung** → TOTP-App koppeln.
3. **Wiederherstellungscodes** im Passwortmanager speichern.
4. Empfohlen: für die tägliche Arbeit einen eigenen Nicht-Superuser mit 2FA anlegen.

### Inbox-Tag
*Tags → Erstellen*, z.B. „Posteingang“, Haken bei **Posteingangs-Tag**. Jedes neue Dokument bekommt ihn automatisch,
erledigte Dokumente entfernen ihn beim Prüfen.

## Erstimport aus Nextcloud

Die Rolle `paperless` besitzt den Import (`import-from-nextcloud.sh`, rclone-Remote `nextcloud-import` in `/etc/homelab/rclone-import.conf`).

1. In `host_vars/paperless.yml` `paperless_import_nextcloud_user` (deine Nextcloud-User-ID, siehe *Dateien → Einstellungen → WebDAV*)
   und `paperless_import_source_dir` setzen, in `secrets.yml` `vault_paperless_import_app_password` (App-Passwort deines **eigenen** Users).
   Dann `ansible-playbook playbooks/paperless.yml --tags paperless -K`. Das legt das Remote an.
2. Trockenlauf: `sudo import-from-nextcloud.sh --dry-run`
3. Klein anfangen, z.B. 20 Dateien:
   ```bash
   sudo systemd-run --unit=paperless-import /usr/local/sbin/import-from-nextcloud.sh --batch-size 20
   journalctl -fu paperless-import
   ```
   Das Skript macht `rclone copy` (**nicht move**) nach `/srv/paperless/staging`, verschiebt dann Batches nach `consume` und
   wartet jeweils, bis Paperless sie verarbeitet hat. Es prüft vorher den freien Platz (`paperless_import_min_free_gb`). Ein erneuter
   Aufruf lädt nicht neu herunter, sondern arbeitet `staging` weiter ab. Liegen Dateien länger in `consume` (Duplikate, defekt;
   `paperless_import_stall_minutes`), meldet das Skript das und macht weiter.
4. **Die ersten Batches manuell zuordnen** (Korrespondent, Dokumenttyp, Tags). Das trainiert die Zuordnung.
5. Bei Korrespondenten, Dokumenttypen und Tags den **Zuweisungsalgorithmus auf „Auto“** stellen (Klassifikator wird stündlich neu
   trainiert). Den Rest mit Standard-Batch-Größe (`paperless_import_batch_size`, 100) importieren:
   `sudo systemd-run --unit=paperless-import2 /usr/local/sbin/import-from-nextcloud.sh`
6. Danach das App-Passwort in Nextcloud widerrufen, `vault_paperless_import_app_password` leeren und das Playbook laufen lassen
   (entfernt das Remote).

> **Nextcloud-Originale erst löschen, wenn** (a) die nächtlichen Backups nachweislich laufen (`sudo homelab-restic snapshots`)
> **und** (b) ein Restore erfolgreich getestet wurde ([Restore-Test](../backup-restore.md#restore-test)).

Filter: Standard in `host_vars` ist `paperless_import_include: "*.{pdf,docx,doc,odt}"` (Rollen-Default zusätzlich Bilder),
Office-Lockdateien `~$*` fallen über `paperless_import_exclude` heraus. Groß-/Kleinschreibung ist egal. Umgesetzt mit
`--filter`-Regeln, weil rclone die Reihenfolge gemischter `--include`/`--exclude` nicht garantiert.

## Paperless-AI (KI-Tagging, Chat mit dem Archiv)

[paperless-ai](https://github.com/clusterzx/paperless-ai) läuft als zusätzlicher Dienst im Stack (`paperless_ai_enabled`) und ist
unter `https://paperless.<tailnet>.ts.net:8443` erreichbar.

- **Konfiguration ausschließlich in der Weboberfläche** (KI-Anbieter, Modell, API-Token, OCR, RAG). Ansible setzt bewusst nur
  Zeitzone, Proxy und die eigene URL, denn Umgebungsvariablen würden die Web-Einstellungen überschreiben und sperren.
- Paperless-URL dort: `http://webserver:8000` (erlaubt über `PAPERLESS_ALLOWED_HOSTS=webserver`). Token eines eigenen
  Paperless-Users mit Rechten zum Ansehen und Ändern von Dokumenten, Tags, Korrespondenten, Dokumenttypen und benutzerdefinierten Feldern.
- KI-Anbieter: Hetzner Inference API (OpenAI-kompatibel, `https://inference.hetzner.com/v1`). Das monatliche Ausgabenlimit pro Token
  (Standard 10 €) beim Erstimport in der Hetzner Console im Blick behalten.
- OCR (PaddleOCR) und Embeddings laufen lokal auf der VM: mindestens 6 GB RAM.
- `/srv/paperless/ai` (Konten, 2FA, Einstellungen, Index) ist im Backup, dafür wird paperless-ai kurz angehalten (Pre-/Post-Hook).
  `ai/models` ist ausgenommen und lädt sich neu.
- Sofortige Verarbeitung: in Paperless einen Workflow „Dokument hinzugefügt“ mit Webhook auf
  `http://paperless-ai:3000/api/webhook/document` anlegen (Details in der paperless-ai-Doku).

## Betrieb

Allgemeine Befehle siehe [README](../../README.md#betrieb). Paperless-spezifisch:

```bash
cd /opt/paperless && sudo docker compose ps
sudo docker compose -f /opt/paperless/compose.yml logs -f webserver
```

Gesichert werden `media`, `data`, `db-dump.sql` (Pre-Hook, `pg_dump --clean --if-exists`) und `ai`. Das Update
(`homelab-update`, So 03:30) sichert zuerst, dann `docker compose pull` → `up -d --wait` → `image prune -f`. Tika ist auf 3.x gepinnt
(Tika 4 entfernte die `/tika/form`-Endpoints).

**Postgres-Major-Upgrade** (z.B. 18 → 19): Nicht einfach den Tag ändern, das Datenverzeichnis ist versionsgebunden.
Ablauf: Backup → Stack stoppen → `pgdata` beiseite legen → Tag erhöhen → nur `db` starten → `db-dump.sql` per `psql` einspielen
(wie unten) → Stack starten.

## Disaster Recovery

Allgemeiner Ablauf: [Backup & Restore](../backup-restore.md#disaster-recovery-leere-disk--laufende-dienste), Variable
`paperless_stack_started=false`. Paperless-spezifisch:

**Schritt 5 (Daten):** danach prüfen: `ls -la /srv/paperless/{media,data} /srv/paperless/db-dump.sql` (fester UID/GID 1100 von `paperless` passt).

**Schritt 6 (Datenbank, als root):**
```bash
cd /opt/paperless
docker compose up -d --wait db
docker compose exec -T db psql -v ON_ERROR_STOP=1 -U paperless -d paperless < /srv/paperless/db-dump.sql
```

**Schritt 7:** `ansible-playbook site.yml -K` startet den Stack. Paperless migriert beim Start automatisch, falls das Image neuer als die Sicherung ist.

**Schritt 8 (Prüfen):**
```bash
cd /opt/paperless
sudo docker compose exec webserver document_sanity_checker
sudo docker compose exec webserver document_index reindex   # Suchindex neu aufbauen (optional)
```
Anmelden (2FA gilt weiter, sie steckt in der DB), Dokumentanzahl und Stichproben prüfen.
