# Backup & Restore

Zurück zur [Übersicht](../README.md).

## Konzept

- **Pro Dienst ein eigenes restic-Repo** `Backups/<dienst>` mit **eigenem restic-Passwort**, alle unter **einem**
  homelab-weiten Nextcloud-User (`backup_nextcloud_user` in `group_vars/all.yml`, ein App-Passwort, Quota).
- Transport: restic → rclone (Remote `nextcloud`, WebDAV) → Nextcloud (Hetzner). Fester Snapshot-Host (`backup_restic_host`,
  z.B. `paperless`), damit `latest` auch nach einem Neuaufbau greift. Tag der Snapshots = `backup_service`.
- Die Rolle `backup` ist generisch. Pro Host in `host_vars`: `backup_service`, `backup_paths`, `backup_excludes`,
  `backup_restic_repository`/`_password`, `backup_nextcloud_user`/`_app_password`.
- **Hooks** (Rolle des Dienstes legt sie ab): `/usr/local/lib/homelab/backup-hooks/pre` läuft vor dem Backup (z.B. `pg_dump`,
  Pocket-ID-Export; Fehler bricht das Backup ab), `post` läuft **immer** danach (z.B. angehaltenen Container starten).
- Skripte: `homelab-backup.sh` (Pre-Hook → `restic backup` → Post-Hook → `forget --prune`), `homelab-backup-check.sh`
  (`restic check --read-data-subset=5%`), `homelab-restic` (restic mit fertiger Konfiguration, nur root).
  Aufbewahrung: 7 täglich, 4 wöchentlich, 12 monatlich (`backup_keep_*`).
- Fehler jeder Unit melden sich per `OnFailure=` am Home-Assistant-Webhook.

| Timer | Standard | Variable |
|---|---|---|
| `homelab-backup.timer` | täglich 02:30 | `backup_schedule` |
| `homelab-update.timer` (Backup vorab, bei Fehler Abbruch) | sonntags 03:30 | `docker_update_schedule` |
| `homelab-backup-check.timer` | sonntags 05:30 | `backup_check_schedule` |

### Nextcloud-Vorbereitung
1. Als Admin **einen** Backup-User anlegen (mit Quota). Als dieser User *Persönliche Einstellungen → Sicherheit →
   App-Passwort erstellen* und nach `secrets.yml` (`vault_nextcloud_backup_app_password`). Gilt für alle Dienste.
2. Der Ordner `Backups/<dienst>` wird beim ersten Playbook-Lauf von `restic init` angelegt.
3. **Papierkorb:** Was `restic forget --prune` löscht, landet im Nextcloud-Papierkorb des Backup-Users und belegt weiter Quota.
   Ggf. `trashbin_retention_obligation` anpassen oder den Papierkorb regelmäßig leeren.

### Wichtige Eigenheiten
- Das Backup-Skript **sichert keinen leeren Stand**: Nach einem Totalausfall immer erst mit `backup_timers_enabled=false`
  deployen und die Daten zurückholen, sonst läuft ein Backup des leeren Systems.
- Migration: Alte Units/Skripte `paperless-backup*` entfernt `roles/backup/tasks/migrate.yml` beim nächsten Lauf automatisch.

## 3-2-1-Status

Geplant war: Kopie 1 Live-Daten, Kopie 2 restic auf Nextcloud, Kopie 3 restic auf USB-Platte. **Eine USB-Platte gibt es nicht.**
Aktuell existieren nur **zwei Kopien** (lokal + offsite). Außerdem kann der Nextcloud-Account die Backups löschen
(WebDAV kennt kein Append-only).

Möglichkeiten für eine dritte Kopie (nicht umgesetzt):
- zweites restic-Repo bei einem anderen Anbieter (z.B. Hetzner Storage Box per SFTP/rclone) plus `restic copy` nach dem Backup,
- oder eine Kopie auf einem Rechner/NAS zu Hause, idealerweise mit `rest-server --append-only`.

Ein gelegentlicher Paperless-`document_exporter` ist bewusst nicht eingerichtet (nur eine Disk, doppelter Platz).

## Passwortmanager

Zusätzlich zum Vault! Ohne diese Werte sind die Backups wertlos. Kostenlos geht das z.B. mit KeePassXC (lokale
verschlüsselte Datenbank) oder Bitwarden Free (ohne Organisation).

- **Homelab-Vault-Passwort**: entschlüsselt `secrets.yml` und damit alle Secrets des Homelabs.
- **restic-Passwörter je Dienst** (paperless, pocket-id, wardrowbe) separat: Damit kommst du auch ohne Repo/Vault an die
  Backups (`restic -r rclone:… restore`).
- **Pocket-ID-`ENCRYPTION_KEY`** (`vault_pocket_id_encryption_key`): steckt **nicht** im Export und darf nie geändert werden,
  sonst sind Daten (auch im Backup) unbrauchbar.
- LUKS-Passphrase der `paperless`-VM
- **OpenTofu-State-Passphrase** (ohne sie ist `tofu/terraform.tfstate` unlesbar), Proxmox-API-Token `tofu@pve!homelab` und
  **`proxmox_root_password`** (`root@pam`, nötig für LXC-Container)
- Zugang des Nextcloud-Backup-Users (inkl. App-Passwort) und Tailscale-Account
- Paperless-Admin-Passwort und **2FA-Wiederherstellungscodes**
- Ort des Git-Repos `homelab` (Remote-URL)

## Disaster Recovery (leere Disk → laufende Dienste)

Benötigt: Git-Repo (muss **außerhalb** des Proxmox-Hosts liegen, z.B. Laptop + privates Remote), Vault-Passwort, Tailscale-Login,
Nextcloud erreichbar, ggf. neue LUKS-Passphrase.

1. **Hardware:** neue Disk einbauen, **Proxmox** installieren (Standard: LVM thin `local-lvm`).
2. **Hosts neu anlegen:** Tofu-Hosts gemäß [Totalausfall in proxmox-tofu.md](proxmox-tofu.md#totalausfall-tofu-hosts-neu-aufbauen);
   die `paperless`-VM von Hand ([paperless.md](services/paperless.md#vm-anlegen-luks)).
3. **Tailscale:** die **alte Maschine in der Admin-Konsole löschen**, sonst heißt die neue `<host>-1` und URL/Zertifikat passen nicht.
   Auth-Key abgelaufen? Neuen erzeugen und mit `ansible-vault edit secrets.yml` eintragen. Andere LAN-IP: `host_vars` bzw. `hosts.tofu.yml` anpassen.
4. **Playbook ohne Stack-Start und ohne Timer** (Variable des Dienstes: `paperless_stack_started`, `pocket_id_stack_started`, `wardrowbe_stack_started`):
   ```bash
   ansible-playbook site.yml -K --limit <host> -e homelab_bootstrap=true \
     -e <dienst>_stack_started=false -e backup_timers_enabled=false -e docker_update_enabled=false
   ```
   Legt Verzeichnisse, Compose-Dateien und restic/rclone an. `restic init` wird übersprungen, weil das Repo existiert.
5. **Daten zurückholen** (auf dem Host, als root):
   ```bash
   sudo -i
   homelab-restic snapshots --host <host>
   homelab-restic restore latest --host <host> --tag <dienst> --target /
   ```
   restic stellt Besitzer und Rechte wieder her.
6. **Datenbank/Export einspielen**, dienstspezifisch:
   [Paperless](services/paperless.md#disaster-recovery), [Pocket ID](services/pocket-id.md#restore),
   [Wardrowbe](services/wardrowbe.md#restore).
7. **Normal deployen** (über Tailscale, ohne Overrides): `ansible-playbook site.yml -K`. Das startet den Stack, aktiviert Timer und `tailscale serve`.
8. **Prüfen** (dienstspezifisch), danach **Backup sofort testen:** `sudo systemctl start homelab-backup.service`,
   `journalctl -u homelab-backup`.
9. In Tailscale „Disable key expiry“ setzen, den alten Auth-Key widerrufen.

## Restore-Test

Mindestens 1× jährlich und vor dem Löschen von Quelldaten (z.B. Nextcloud-Originale beim Paperless-Erstimport).
Thin Pool nicht überbuchen: Die Test-VM **auf einem anderen Rechner** betreiben (Laptop mit UTM/VirtualBox). Das testet
gleichzeitig die Unabhängigkeit vom Proxmox-Host. Alternativ eine kleine Disk wählen und sofort danach löschen.
Beispiel am Dienst `paperless`:

1. Debian 13 installieren (LUKS optional), Admin-User wie `base_admin_user`, SSH-Key per `ssh-copy-id`.
2. Inventory und Variablen bleiben unverändert, die Verbindung wird per `-e ansible_host` umgebogen (Extra-Vars haben Vorrang).
3. Playbook mit Test-Overrides. **Backup- und Update-Timer müssen aus bleiben.** Die Test-VM darf niemals selbst ins
   Produktiv-Repo schreiben (gleicher Snapshot-Host!):
   ```bash
   ansible-playbook site.yml -K --limit paperless \
     -e ansible_host=<IP-der-Test-VM> -e base_hostname=paperless-restoretest \
     -e paperless_stack_started=false -e backup_timers_enabled=false -e docker_update_enabled=false
   ```
   Vorher prüfen, dass wirklich die Test-VM angesprochen wird: `ansible paperless -e ansible_host=<IP> -m ping`.
4. Restore-Schritte 5 und 6 ausführen, dann den Stack starten (`cd /opt/paperless && sudo docker compose up -d --wait`).
   Das Playbook hier **nicht** ohne Overrides wiederholen.
5. Unter `https://paperless-restoretest.<tailnet>.ts.net` prüfen: Dokumentanzahl mit Produktion vergleichen, Originale und
   Archiv-PDFs öffnen, Volltextsuche, `document_sanity_checker`.
6. Ergebnis mit Datum notieren, VM löschen, Maschine aus dem Tailnet entfernen.
