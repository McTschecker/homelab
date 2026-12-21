# homelab

Ein Ansible-Projekt für das ganze Homelab: gemeinsames Inventory, gemeinsame Variablen und **eine**
verschlüsselte Secrets-Datei. Erster Dienst ist ein privater **Paperless-ngx**-Server in einer Proxmox-VM.
Ziel ist Reproduzierbarkeit: Nach einem Totalausfall reichen
**neue Disk → Proxmox → VM → Playbook → restic-Restore**.

| Komponente | Umsetzung |
|---|---|
| VM | Debian 13 (trixie), 40 GB Thin-Disk mit `discard=on`, **LUKS** (manuelles Entsperren über die Proxmox-Konsole) |
| Zugriff | ausschließlich über **Tailscale**; Paperless per HTTPS über `tailscale serve`, SSH nur auf `tailscale0` |
| Paperless | offizielle Compose-Variante *postgres + tika* (webserver, db, broker, tika, gotenberg) |
| Backup | restic → rclone → Nextcloud (Hetzner), täglich; wöchentlich `restic check --read-data-subset=5%` |
| Updates | Debian: nur Security-Updates, kein Auto-Reboot (Reboot-Hinweis per Webhook). Container: wöchentlich, **immer erst Backup** |
| Benachrichtigung | Home-Assistant-Webhook, ausgelöst von `OnFailure=` jeder Unit |
| Hosts | `hosts.yml` im Root |
| Secrets | **eine** Datei `secrets.yml` im Root (ansible-vault, Passwort wird lokal abgefragt) |

```
homelab/
├── ansible.cfg              # inventory = hosts.yml,hosts.tofu.yml, Vault-Abfrage über scripts/vault-pass.sh
├── hosts.yml                # ALLE von Hand angelegten Hosts (z.B. paperless)
├── hosts.tofu.yml           # GENERIERT von OpenTofu: VMs aus tofu/ (Gruppe tofu_vms unter vms)
├── secrets.yml              # ALLE Secrets (verschlüsselt, legst du aus secrets.yml.example an)
├── secrets.yml.example
├── site.yml                 # alles: importiert playbooks/*.yml
├── playbooks/
│   ├── base.yml             # Basis für alle VMs (Gruppe vms)
│   └── paperless.yml        # Docker + Paperless + Backup auf Host paperless
├── group_vars/all.yml       # homelab-weit: Admin-User, SSH-Keys, Tailnet, Webhook, Nextcloud-Backupziel
├── host_vars/paperless.yml  # Paperless: LAN-IP, Image-Tags, Backup-Repo, Import
├── roles/
│   ├── base/       # generisch: User, SSH-Härtung, nftables, unattended-upgrades, Reboot-Check, Tailscale, LUKS/TRIM, Notify
│   ├── docker/     # generisch: Docker Engine + Compose-Plugin aus dem offiziellen Repo
│   ├── paperless/  # /opt/paperless (compose.yml, .env), /srv/paperless/*, tailscale serve, Update-Timer
│   └── backup/     # restic, rclone, Backup/Check/Import-Skripte, systemd-Units
├── tofu/                    # OpenTofu: VMs als Klon von Template 8000 (siehe „Weitere VMs per OpenTofu“)
├── scripts/vault-pass.sh    # fragt das Vault-Passwort einmal pro Lauf ab
├── requirements.yml
└── .githooks/pre-commit     # verhindert unverschlüsselte secrets.yml, Tofu-Secrets und Klartext-State im Commit
```

Auf der VM installierte Skripte:

| Pfad | Zweck |
|---|---|
| `/usr/local/sbin/paperless-backup.sh` | `pg_dump` → `restic backup` → `restic forget --prune` |
| `/usr/local/sbin/paperless-backup-check.sh` | `restic check --read-data-subset=5%` |
| `/usr/local/sbin/paperless-update.sh` | Backup (Abbruch bei Fehler) → `docker compose pull` → `up -d --wait` → `image prune -f` |
| `/usr/local/sbin/import-from-nextcloud.sh` | Erstimport aus Nextcloud (copy + batchweise nach consume) |
| `/usr/local/sbin/paperless-restic` | restic mit fertiger Konfiguration (`sudo paperless-restic snapshots`) |
| `/usr/local/sbin/homelab-reboot-check.sh` | täglicher Check auf `/var/run/reboot-required` / neuen Kernel (alle VMs) |
| `/usr/local/bin/homelab-notify` | Nachricht an den HA-Webhook senden (alle VMs) |

Konfiguration auf dem Host liegt unter `/etc/homelab/` (Modus 0700, Secrets 0600).

| Timer | Zeitpunkt (Standard) |
|---|---|
| `paperless-backup.timer` | täglich 02:30 |
| `paperless-update.timer` | sonntags 03:30 (inkl. eigenem Backup vorab) |
| `paperless-backup-check.timer` | sonntags 05:30 |
| `homelab-reboot-check.timer` | täglich 08:00 |

Alle Timer laufen mit `Persistent=true`. Wird die VM erst später entsperrt, holt systemd verpasste Läufe nach.

---

## Projektaufbau: Hosts, Variablen, Secrets

| Datei | Inhalt | Gilt für |
|---|---|---|
| `hosts.yml` | von Hand angelegte Hosts und Gruppen (`vms`, …) | alle Playbooks |
| `hosts.tofu.yml` | von OpenTofu erzeugt: Gruppe `tofu_vms` (unter `vms`) mit `homelab_lan_ip` | alle Playbooks |
| `group_vars/all.yml` | `base_*` (Admin, SSH-Keys, Tailnet, Webhook), `backup_nextcloud_*`, Aufbewahrung | alle Hosts |
| `host_vars/<host>.yml` | Host-spezifisches, z.B. `homelab_lan_ip`, `paperless_*` | ein Host, Vorrang vor `group_vars` |
| `secrets.yml` | **alle** Ansible-Secrets als `vault_*` | wird von jedem Playbook im ersten Pre-Task geladen (`include_vars`) |
| `tofu/secrets.auto.tfvars` | Proxmox-API-Token + State-Passphrase (gitignored) | nur OpenTofu |

Variablen-Dateien enthalten nie Klartext-Secrets, sondern verweisen darauf, z.B.
`base_tailscale_auth_key: "{{ vault_tailscale_auth_key }}"`.

**Ein Passwort:** `ansible.cfg` setzt `vault_identity_list = homelab@scripts/vault-pass.sh`. Das Skript
fragt das Passwort bei jedem Lauf einmal im Terminal ab (ohne Echo, nichts wird gespeichert).
Kein Bitwarden-Abo und keine Organisation nötig. Das Passwort steht zusätzlich im (kostenlosen) Passwortmanager, siehe Abschnitt 5.

**Neuer Dienst:**
1. VM per OpenTofu anlegen (Abschnitt „Weitere VMs per OpenTofu“, trägt sie automatisch in `hosts.tofu.yml` ein)
   **oder** von Hand: Host in `hosts.yml` (Gruppe `vms`) und `host_vars/<host>.yml` (mindestens `homelab_lan_ip`) eintragen.
2. Secrets des Dienstes als `vault_<dienst>_*` in `secrets.yml` ergänzen (`ansible-vault edit secrets.yml`).
3. Rolle unter `roles/<dienst>/`, Playbook `playbooks/<dienst>.yml` (mit dem `include_vars`-Pre-Task für `secrets.yml`, siehe `playbooks/paperless.yml`)
   und in `site.yml` importieren. `base` (und ggf. `docker`) bekommt der Host automatisch über `playbooks/base.yml`.

## 0. Vorbereitung außerhalb der VM

### Tailscale
1. Admin-Konsole → **DNS**: *MagicDNS* aktivieren, unter *HTTPS Certificates* „Enable HTTPS“.
   Den Tailnet-Namen (z.B. `tail1a2b3c.ts.net`) in `group_vars/all.yml` → `base_tailscale_tailnet` eintragen.
2. **Settings → Keys → Generate auth key**: *wiederverwendbar* (für alle Homelab-Server), nicht ephemeral,
   mit Tag (`tag:server`, dann `base_tailscale_extra_args: ["--advertise-tags=tag:server"]`). Der Key
   kommt nach `secrets.yml` (`vault_tailscale_auth_key`) und wird nur beim ersten Verbinden
   eines Hosts gebraucht. Ablaufdatum notieren und den Key rechtzeitig erneuern.
3. Nach dem ersten Lauf in der Admin-Konsole bei der Maschine **„Disable key expiry“** setzen
   (getaggte Geräte laufen ohnehin nicht ab), sonst verliert der Server nach 180 Tagen die Verbindung.
4. Empfohlen: in der ACL nur deinen eigenen Geräten Zugriff auf Port 22/443 des Servers erlauben.

### Nextcloud (Hetzner)
1. Als Admin einen **eigenen User nur für Backups** anlegen (homelab-weit), z.B. `homelab-backup`, mit Quota.
   Jeder Dienst bekommt darunter ein eigenes restic-Repo mit eigenem Passwort (`Backups/paperless`, …).
2. Als dieser User anmelden → *Persönliche Einstellungen → Sicherheit → App-Passwort erstellen*.
   Das Passwort kommt nach `secrets.yml` (`vault_nextcloud_backup_app_password`).
3. Der restic-Ordner `Backups/paperless` wird beim ersten Playbook-Lauf von `restic init` angelegt.
4. Hinweis Papierkorb: Daten, die `restic forget --prune` löscht, landen im Nextcloud-Papierkorb
   des Backup-Users und belegen weiter Quota. Ggf. `trashbin_retention_obligation` anpassen oder
   den Papierkorb des Backup-Users regelmäßig leeren.

Für den **Erstimport** (Abschnitt 3) zusätzlich ein App-Passwort für deinen **eigenen** User erstellen.
Nach dem Import widerrufst du es wieder.

### Home Assistant (Benachrichtigungen)
Automation mit Webhook-Trigger anlegen. Die Skripte senden per `POST` JSON mit `title`, `message` und `host`:

```yaml
alias: Paperless-Server Benachrichtigung
triggers:
  - trigger: webhook
    webhook_id: paperless-<langer-zufallswert>
    allowed_methods: [POST]
    # false, wenn HA nur über Tailscale (100.x) erreichbar ist; true reicht bei gleichem LAN
    local_only: true
actions:
  - action: notify.mobile_app_<dein_handy>
    data:
      title: "{{ trigger.json.title }}"
      message: "{{ trigger.json.message }}"
```

Die Webhook-URL `https://<ha>/api/webhook/paperless-<…>` ist ein Secret und kommt nach `secrets.yml` (`vault_notify_webhook_url`).

---

## 1. VM-Anlage in Proxmox inkl. LUKS

> **Die VM existiert schon?** Dann prüfe in der VM mit `lsblk -o NAME,TYPE,MOUNTPOINT`, ob `/`
> auf einem Gerät mit `TYPE crypt` liegt. Neu installieren lässt sich die VM am einfachsten, solange noch keine Daten darauf sind.

### 1.1 Thin Pool prüfen (nicht überbuchen!)
Auf dem Proxmox-Host:

```bash
lvs -o lv_name,lv_size,data_percent,metadata_percent pve        # Pool-Größe und Füllstand
lvs --units g -o lv_name,lv_size,pool_lv pve | awk '$3=="data"'  # virtuelle Größen der Thin-Volumes
```

Die Summe der virtuellen Größen aller Thin-Volumes (inkl. der neuen 40 GB) muss **kleiner als die Pool-Größe** bleiben.

### 1.2 VM anlegen
Debian-13-netinst-ISO nach `local:iso/` laden, dann (VM-ID und Storage-Namen anpassen):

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
- 4 GB RAM sind für Tika und Gotenberg sinnvoll. Weniger geht, macht OCR und Office-Konvertierung aber langsam.
- Kein Port-Forwarding am Router. Die VM braucht nur ausgehenden Internetzugang.

### 1.3 Debian mit LUKS installieren
Im Installer (Konsole der VM):

1. Hostname `paperless` (= Hostname im Inventory), Domain leer lassen.
2. **Root-Passwort leer lassen.** Dann bekommt der erste User automatisch `sudo`.
   Benutzername `admin` (wie `base_admin_user` in `group_vars/all.yml`).
3. Partitionierung: **„Geführt – gesamte Platte verwenden mit verschlüsseltem LVM“**,
   „Alle Dateien auf eine Partition“.
4. Das Überschreiben der Platte mit Zufallsdaten **abbrechen** („Cancel“ bzw. „Abbrechen“). Sonst wird der
   Thin-Volume komplett belegt (40 GB echter Platz im Pool).
5. Eine starke LUKS-Passphrase wählen und **sofort im Passwortmanager speichern**.
6. Software-Auswahl: nur **SSH-Server** und **Standard-Systemwerkzeuge**.

Nach dem ersten Boot (Passphrase in der Proxmox-Konsole eingeben):

```bash
lsblk --discard                 # DISC-GRAN/DISC-MAX ≠ 0 → TRIM kommt an
cat /etc/crypttab               # Optionen enthalten "discard" (setzt das Playbook sonst selbst)
sudo fstrim -av
```

Das Playbook ergänzt `discard` in `/etc/crypttab`, wenn es fehlt (danach `update-initramfs`), und
aktiviert `fstrim.timer`.

### 1.4 SSH-Key hinterlegen (einmalig, noch per Passwort über das LAN)
```bash
ssh-copy-id admin@192.168.10.189
```
Der Public Key gehört zusätzlich in `group_vars/all.yml` → `base_admin_ssh_pubkeys`. Das Playbook setzt die
Keys **exklusiv** und schaltet danach die Passwort-Anmeldung ab.

---

## 2. Vault ausfüllen und Playbook ausführen

### 2.1 Lokale Voraussetzungen
```bash
pip install ansible-core ansible-lint     # oder: brew install ansible ansible-lint shellcheck
ansible-galaxy collection install -r requirements.yml
git config core.hooksPath .githooks       # Schutz vor unverschlüsseltem Vault/State
brew install opentofu                     # nur für neue VMs (tofu/)
```

### 2.2 Konfiguration
1. `CHANGEME`-Stellen anpassen:
   - `group_vars/all.yml`: SSH-Key, Tailnet, Nextcloud-URL (homelab-weit)
   - `host_vars/paperless.yml`: Importordner (LAN-IP ist auf `192.168.10.189` gesetzt)
2. Secrets anlegen. `ansible-vault` fragt das Passwort über `scripts/vault-pass.sh` ab:
   ```bash
   cp secrets.yml.example secrets.yml
   openssl rand -hex 32     # für Secret-Key, DB-, Admin- und restic-Passwort je einmal
   $EDITOR secrets.yml
   ansible-vault encrypt secrets.yml
   ```
   Später: `ansible-vault edit secrets.yml`. Werte dürfen kein `'` enthalten (wird geprüft).
   Passwort ändern: `ansible-vault rekey secrets.yml`.

### 2.3 Erster Lauf (Bootstrap über das LAN)
Tailscale ist noch nicht verbunden. `homelab_bootstrap=true` lässt das Inventory die LAN-IP
aus `host_vars/paperless.yml` (192.168.10.189) verwenden:

```bash
ansible-playbook site.yml -K --limit paperless -e homelab_bootstrap=true
```

Das Playbook verbindet Tailscale und aktiviert erst dann die Firewall. Die laufende SSH-Sitzung bleibt
bestehen. **Danach ist SSH nur noch über Tailscale möglich.** Notzugang bleibt die Proxmox-Konsole.

### 2.4 Alle weiteren Läufe
```bash
ansible-playbook site.yml -K                    # ganzes Homelab, über MagicDNS; fragt Vault- und sudo-Passwort
ansible-playbook site.yml -K --check            # Trockenlauf
ansible-playbook playbooks/paperless.yml -K     # nur Paperless (Docker, Paperless, Backup)
ansible-playbook site.yml -K --tags backup      # nur die Backup-Rolle
```

Paperless ist danach unter `https://paperless.<tailnet>.ts.net` erreichbar (`paperless_url`).

> `--check` auf einem **frischen** Host braucht vorab `sudo apt install python3-apt python3-debian`.
> Ein normaler Lauf installiert beides selbst. Im Check-Mode werden Schritte, die von noch nicht
> installierter Software abhängen (Docker, Tailscale, eigene Units), als „ignoring“ ausgewiesen.

---

## 3. Manuelle Schritte in Paperless

### 3.1 Admin absichern (2FA)
1. Mit `vault_paperless_admin_user` / `vault_paperless_admin_password` anmelden.
   (`PAPERLESS_ADMIN_PASSWORD` gilt nur beim allerersten Start. Spätere Änderungen im Vault ändern das Passwort nicht.)
2. Rechts oben Benutzermenü → **Mein Profil** → **Zwei-Faktor-Authentifizierung** → TOTP-App koppeln.
3. Die **Wiederherstellungscodes** im Passwortmanager speichern.
4. Empfohlen: für die tägliche Arbeit einen eigenen Nicht-Superuser anlegen, ebenfalls mit 2FA.

### 3.2 Inbox-Tag
*Tags → Erstellen*: z.B. „Posteingang“, Haken bei **Posteingangs-Tag** (Inbox tag).
Jedes neue Dokument bekommt ihn automatisch. Erledigte Dokumente entfernen ihn beim Prüfen.

### 3.3 Erstimport aus Nextcloud
1. In `host_vars/paperless.yml` `backup_import_nextcloud_user` (deine Nextcloud-User-ID, siehe *Dateien → Einstellungen → WebDAV*)
   und `backup_import_source_dir` setzen, in `secrets.yml` `vault_paperless_import_app_password`.
   Dann `ansible-playbook playbooks/paperless.yml --tags backup -K` ausführen. Dabei wird das rclone-Remote `nextcloud-import` angelegt.
2. Trockenlauf: `sudo import-from-nextcloud.sh --dry-run`
3. Klein anfangen, z.B. erst 20 Dateien:
   ```bash
   sudo systemd-run --unit=paperless-import /usr/local/sbin/import-from-nextcloud.sh --batch-size 20
   journalctl -fu paperless-import
   ```
   Das Skript macht `rclone copy` (**nicht move**) nach `/srv/paperless/staging`. Danach verschiebt es
   Batches nach `consume` und wartet jeweils, bis Paperless sie verarbeitet hat. Es prüft vorher, ob genug Platz frei ist.
   Ein erneuter Aufruf lädt nicht noch einmal herunter, sondern arbeitet `staging` weiter ab.
   Liegen Dateien länger in `consume` (Duplikate, defekte Dateien), meldet das Skript das und macht weiter.
4. **Die ersten Batches manuell zuordnen**: Korrespondent, Dokumenttyp, Tags. Das trainiert die Zuordnung.
5. Bei Korrespondenten, Dokumenttypen und Tags den **Zuweisungsalgorithmus auf „Auto“** stellen.
   Der Klassifikator wird stündlich neu trainiert. Danach den Rest mit der Standard-Batch-Größe 100 importieren:
   `sudo systemd-run --unit=paperless-import2 /usr/local/sbin/import-from-nextcloud.sh`
6. Danach das Import-App-Passwort in Nextcloud widerrufen, `vault_paperless_import_app_password` leeren und das Playbook laufen lassen.
   Das entfernt das Remote.

> **Nextcloud-Originale erst löschen, wenn** (a) die nächtlichen Backups nachweislich laufen
> (`sudo paperless-restic snapshots`) **und** (b) ein Restore erfolgreich getestet wurde (Abschnitt 5).

Filter: Übernommen werden `*.{pdf,PDF,docx,doc,odt,jpg,jpeg,png,tif}` ohne Groß-/Kleinschreibung zu
unterscheiden, Office-Lockdateien `~$*` werden ausgelassen. Umgesetzt ist das mit `--filter`-Regeln, weil rclone
die Reihenfolge von gemischten `--include`/`--exclude`-Angaben nicht garantiert. Konfigurierbar über
`backup_import_include` und `backup_import_exclude`.

---

## Paperless-AI (KI-Tagging, Chat mit dem Archiv)

[paperless-ai](https://github.com/clusterzx/paperless-ai) läuft als zusätzlicher Dienst im Paperless-Stack
(`paperless_ai_enabled` in `host_vars/paperless.yml`) und ist im Tailnet unter
`https://paperless.<tailnet>.ts.net:8443` erreichbar.

- **Konfiguration ausschließlich in der Weboberfläche** (KI-Anbieter, Modell, API-Token, OCR, RAG).
  Ansible setzt bewusst nur Zeitzone, Proxy und die eigene URL. Umgebungsvariablen würden die
  Web-Einstellungen überschreiben und sperren.
- Paperless-URL in der Weboberfläche: `http://webserver:8000`. Paperless erlaubt diesen Host dafür
  (`PAPERLESS_ALLOWED_HOSTS=webserver`). Token eines eigenen Paperless-Users mit Rechten zum Ansehen
  und Ändern von Dokumenten, Tags, Korrespondenten, Dokumenttypen und benutzerdefinierten Feldern.
- KI-Anbieter: Hetzner Inference API (OpenAI-kompatibel, `https://inference.hetzner.com/v1`). Das
  monatliche Ausgabenlimit pro Token (Standard 10 €) in der Hetzner Console beim Erstimport im Blick behalten.
- OCR (PaddleOCR) und Embeddings laufen lokal auf der VM. Für beides mindestens 6 GB RAM für die VM einplanen.
- Daten unter `/srv/paperless/ai` (Konten, 2FA, Einstellungen, Index) sind im nächtlichen Backup enthalten.
  paperless-ai wird dafür kurz angehalten. Die Modelle unter `ai/models` sind ausgenommen, sie werden neu geladen.
- Sofortige Verarbeitung neuer Dokumente: in Paperless einen Workflow „Dokument hinzugefügt“ mit
  Webhook auf `http://paperless-ai:3000/api/webhook/document` anlegen (Details in der paperless-ai-Doku).

## Weitere VMs per OpenTofu

Neue VMs (ohne LUKS) entstehen mit OpenTofu als **Full Clone von Template 8000** (`debian-13-template`,
cloud-init mit Vendor-Snippet `local:snippets/debian-13.yaml`, qemu-guest-agent, DHCP in VLAN 5).
Paperless ist **nicht** in Tofu, es bleibt die manuell installierte LUKS-VM aus Abschnitt 1.

| Datei | Zweck |
|---|---|
| `tofu/terraform.tfvars` | nicht geheim: Endpoint, Node, Admin-User, SSH-Keys und die Map `vms` |
| `tofu/secrets.auto.tfvars` | Proxmox-API-Token + State-Passphrase (gitignored, Vorlage: `.example`) |
| `tofu/terraform.tfstate` | **verschlüsselter** State (AES-GCM, Passphrase), wird committet |
| `tofu/vms.tf` | VM-Definition; alle Hardware-Werte des Templates sind ausdrücklich gesetzt, weil beim Klonen sonst Provider-Defaults gelten |
| `tofu/inventory.tf` | schreibt `hosts.tofu.yml` (Gruppe `tofu_vms` unter `vms`, `homelab_lan_ip` vom guest-agent) |

### Einmalige Einrichtung

1. Proxmox-Benutzer und API-Token mit eingeschränkten Rechten anlegen (auf dem Proxmox-Host, PVE 9):
   ```bash
   pveum role add TofuProvisioner -privs "VM.Allocate VM.Clone VM.Audit VM.PowerMgmt \
     VM.Config.CPU VM.Config.Memory VM.Config.Disk VM.Config.Network VM.Config.Cloudinit \
     VM.Config.Options VM.Config.HWType VM.Config.CDROM VM.GuestAgent.Audit \
     Datastore.AllocateSpace Datastore.Audit Sys.Audit SDN.Use SDN.Audit"
   pveum user add tofu@pve
   pveum aclmod / -user tofu@pve -role TofuProvisioner
   pveum user token add tofu@pve homelab --privsep 0     # Ausgabe: Token-Secret (nur einmal sichtbar!)
   ```
   Meldet Tofu „permission check failed“, fehlt ein Recht: `pveum role modify TofuProvisioner -append 1 -privs "<Recht>"`.
2. Secrets anlegen (Token und Passphrase zusätzlich in den Passwortmanager, Abschnitt 5):
   ```bash
   cd tofu
   cp secrets.auto.tfvars.example secrets.auto.tfvars
   openssl rand -base64 32          # State-Passphrase
   $EDITOR secrets.auto.tfvars
   tofu init                        # braucht schon die Passphrase (State-Verschlüsselung)
   ```
   Das Proxmox-Zertifikat auf `:8006` muss gültig sein (Tailscale-Name). Sonst `proxmox_insecure = true` in `terraform.tfvars`.

### Neue VM

1. Thin-Pool-Füllstand prüfen (Abschnitt 1.1, nicht überbuchen).
2. In `tofu/terraform.tfvars` eintragen, z.B.:
   ```hcl
   vms = {
     dns = { vmid = 110, cores = 2, memory = 2048, disk_gb = 16, tags = ["dns"] }
   }
   ```
   Der Schlüssel (`dns`) ist Hostname, Ansible-Name und Tailscale-Name. Defaults: 1 Kern, 1024 MiB, 8 GB.
3. Anlegen. Tofu klont, startet, wartet auf die IP vom guest-agent und schreibt `hosts.tofu.yml`:
   ```bash
   cd tofu && tofu plan -out=plan.tfplan && tofu apply plan.tfplan
   tofu output vm_ips
   ```
4. Im Router eine **DHCP-Reservierung** für die angezeigte IP anlegen (sonst stimmt die Bootstrap-IP später nicht mehr).
5. Optional `host_vars/<vm>.yml` für dienstspezifische Variablen, dann der erste Lauf über das LAN
   (cloud-init legt `lisa` mit passwortlosem sudo an):
   ```bash
   ansible-playbook site.yml --limit dns -e homelab_bootstrap=true
   ```
   Danach ist die VM im Tailnet, alle weiteren Läufe wie in Abschnitt 2.4.
6. Committen: `tofu/terraform.tfvars`, `tofu/terraform.tfstate`, `hosts.tofu.yml`.

**VM entfernen:** Eintrag aus `vms` löschen, `tofu apply` (der Plan zeigt `destroy`), Maschine in der
Tailscale-Admin-Konsole löschen, DHCP-Reservierung entfernen.
**IP geändert?** `tofu apply -refresh-only` aktualisiert `hosts.tofu.yml`.

## Betrieb

```bash
systemctl list-timers 'paperless-*'
journalctl -u paperless-backup -n 50
sudo systemctl start paperless-backup.service      # Backup jetzt
sudo systemctl start paperless-update.service      # Update jetzt (inkl. Backup)
sudo paperless-restic snapshots
cd /opt/paperless && sudo docker compose ps
sudo docker compose -f /opt/paperless/compose.yml logs -f webserver
```

**Reboot:** Der Reboot-Check meldet sich per Webhook. Neustart mit `sudo reboot`, danach in der
Proxmox-Konsole die LUKS-Passphrase eingeben. Container starten automatisch (`restart: unless-stopped`).

**Postgres-Major-Upgrade** (z.B. 18 → 19): Nicht einfach den Tag ändern. Das Datenverzeichnis ist
versionsgebunden. Ablauf: Backup → Stack stoppen → `pgdata` beiseite legen → Tag erhöhen →
nur `db` starten → `db-dump.sql` per `psql` einspielen (wie im DR-Runbook) → Stack starten.

---

## 4. Disaster-Recovery-Runbook (leere Disk → laufendes Paperless)

Benötigt: Zugang zum Git-Repo (das Repo muss **außerhalb** des Proxmox-Hosts liegen, z.B. Laptop +
privates Remote), Homelab-Vault-Passwort, LUKS-Passphrase (neu wählbar), Tailscale-Login, Nextcloud erreichbar.

1. **Hardware:** neue Disk einbauen, **Proxmox** installieren (Standard: LVM thin `local-lvm`).
2. **VM** gemäß Abschnitt 1.2–1.4 anlegen und Debian mit LUKS installieren (neue LUKS-Passphrase → Passwortmanager).
3. **Tailscale:** In der Admin-Konsole die **alte Maschine `paperless` löschen**, sonst heißt die neue
   `paperless-1` und `PAPERLESS_URL` bzw. das Zertifikat passen nicht. Ist der geteilte Auth-Key abgelaufen,
   einen neuen erzeugen und mit `ansible-vault edit secrets.yml` eintragen.
   Hat die neue VM eine andere LAN-IP, `host_vars/paperless.yml` anpassen.
4. **Playbook ohne Stack-Start und ohne Timer** (sonst würde ein Backup des leeren Systems laufen):
   ```bash
   ansible-playbook site.yml -K --limit paperless -e homelab_bootstrap=true \
     -e paperless_stack_started=false -e backup_timers_enabled=false -e paperless_update_enabled=false
   ```
   Das legt Verzeichnisse, Compose-Dateien und restic/rclone an. `restic init` wird übersprungen, weil das Repo existiert.
5. **Daten zurückholen** (auf der VM, als root):
   ```bash
   sudo -i
   paperless-restic snapshots --host paperless
   paperless-restic restore latest --host paperless --target /
   ls -la /srv/paperless/{media,data} /srv/paperless/db-dump.sql
   ```
   restic stellt Besitzer und Rechte wieder her. Der feste UID/GID 1100 von `paperless` passt dazu.
6. **Datenbank einspielen** (noch als root):
   ```bash
   cd /opt/paperless
   docker compose up -d --wait db
   docker compose exec -T db psql -v ON_ERROR_STOP=1 -U paperless -d paperless < /srv/paperless/db-dump.sql
   ```
7. **Normal deployen** (über Tailscale, ohne die Overrides). Das startet den Stack, aktiviert Timer und `tailscale serve`:
   ```bash
   ansible-playbook site.yml -K
   ```
   Paperless migriert beim Start automatisch, falls das Image neuer als die Sicherung ist.
8. **Prüfen:**
   ```bash
   cd /opt/paperless
   sudo docker compose exec webserver document_sanity_checker
   sudo docker compose exec webserver document_index reindex   # Suchindex neu aufbauen (optional)
   ```
   Anmelden (2FA gilt weiter, sie steckt in der DB), Dokumentanzahl und Stichproben prüfen.
9. **Backup sofort testen:** `sudo systemctl start paperless-backup.service` und `journalctl -u paperless-backup`.
10. In Tailscale „Disable key expiry“ setzen, den alten Auth-Key widerrufen.

### Restore-Test in einer Wegwerf-VM (mindestens 1× jährlich und vor dem Löschen der Nextcloud-Originale)

Thin Pool nicht überbuchen. Die Test-VM deshalb **auf einem anderen Rechner** betreiben (Laptop mit
UTM/VirtualBox, anderer Hypervisor). Das testet gleichzeitig die Unabhängigkeit vom Proxmox-Host.
Alternativ eine kleine Disk wählen, deren virtuelle Größe in den freien Pool passt, und sie sofort danach löschen.

1. Debian 13 installieren (LUKS optional), User `admin`, SSH-Key per `ssh-copy-id`.
2. `hosts.yml` und die Variablen bleiben unverändert. Die Verbindung wird per `-e ansible_host`
   auf die Test-VM umgebogen, Extra-Vars haben immer Vorrang.
3. Playbook mit Test-Overrides. **Wichtig:** Backup- und Update-Timer bleiben aus. Die Test-VM darf niemals
   selbst Backups ins Produktiv-Repo schreiben (gleicher Snapshot-Host `paperless`!):
   ```bash
   ansible-playbook site.yml -K --limit paperless \
     -e ansible_host=<IP-der-Test-VM> \
     -e base_hostname=paperless-restoretest \
     -e paperless_stack_started=false -e backup_timers_enabled=false -e paperless_update_enabled=false
   ```
   Vor dem Lauf prüfen, dass wirklich die Test-VM angesprochen wird: `ansible paperless -e ansible_host=<IP> -m ping`.
4. Schritte 5 und 6 des DR-Runbooks ausführen. Danach den Stack starten mit
   `cd /opt/paperless && sudo docker compose up -d --wait`. Das Playbook hier **nicht** ohne Overrides wiederholen.
5. Unter `https://paperless-restoretest.<tailnet>.ts.net` anmelden. Dokumentanzahl mit Produktion vergleichen
   (Dokumente-Ansicht), einige Originale und Archiv-PDFs öffnen, Volltextsuche testen, `document_sanity_checker` ausführen.
6. Ergebnis mit Datum notieren, VM löschen, Maschine aus dem Tailnet entfernen.

### Tofu-VMs nach einem Totalausfall

`tofu apply` braucht **Template 8000** und das Snippet `/var/lib/vz/snippets/debian-13.yaml`, und beide liegen
nur auf dem Proxmox-Host. Deshalb zuerst das Snippet zurückkopieren und das Template neu bauen. Beispiel, angelehnt an die aktuelle
Template-Konfiguration:

```bash
wget https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2
qm create 8000 --name debian-13-template --ostype l26 --machine q35 --bios ovmf \
  --cpu host --cores 1 --numa 1 --memory 1024 --balloon 0 --agent 1 \
  --scsihw virtio-scsi-pci --serial0 socket --vga serial0 \
  --net0 virtio,bridge=vmbr0,tag=5,mtu=1 --efidisk0 local-lvm:1,pre-enrolled-keys=0
qm set 8000 --virtio0 local-lvm:0,import-from=/root/debian-13-genericcloud-amd64.qcow2,discard=on
qm resize 8000 virtio0 8G
qm set 8000 --scsi1 local-lvm:cloudinit --boot order=virtio0 --ipconfig0 ip=dhcp,ip6=dhcp \
  --cicustom vendor=local:snippets/debian-13.yaml
qm template 8000
```

Danach neuen API-Token anlegen (siehe „Weitere VMs per OpenTofu“), in `tofu/secrets.auto.tfvars` eintragen und
`tofu apply` ausführen. Der State im Git kennt die alten VMs noch. Tofu stellt fest, dass sie fehlen, und legt sie neu an.
Danach wie unter „Neue VM“ ab Schritt 4 vorgehen. Die Daten kommen aus dem jeweiligen Backup des Dienstes.

---

## 5. Passwortmanager (zusätzlich zum Vault!)

Ohne diese Werte sind die Backups wertlos:

- **Homelab-Vault-Passwort**: entschlüsselt `secrets.yml` und damit alle Secrets des Homelabs. Kostenlos geht das z.B. mit KeePassXC (lokale, verschlüsselte Datenbank) oder Bitwarden Free (ohne Organisation).
- **restic-Passwort** zusätzlich separat: Damit kommst du auch ohne Repo/Vault an die Backups (`restic -r rclone:… restore`).
- LUKS-Passphrase der VM
- **OpenTofu-State-Passphrase** (ohne sie ist `tofu/terraform.tfstate` unlesbar) und Proxmox-API-Token `tofu@pve!homelab`
- Zugang Nextcloud-Backup-User (inkl. App-Passwort) und Tailscale-Account
- Paperless-Admin-Passwort und **2FA-Wiederherstellungscodes**
- Ort des Git-Repos `homelab` (Remote-URL)

---

## 6. Monitoring-Hinweise (Proxmox-Host)

**Thin-Pool-Füllstand:** Ein voller Thin Pool führt zu I/O-Fehlern und Datenverlust in **allen** VMs.

```bash
lvs -o lv_name,lv_size,data_percent,metadata_percent pve
```

`Data%` und `Meta%` regelmäßig ansehen, ab ~80 % handeln. Ein Cron-Job auf dem Host kann denselben Webhook nutzen:

```sh
#!/bin/sh
# /etc/cron.hourly/thinpool-check  (chmod 700, Dateiname ohne Punkt)
WEBHOOK="https://<ha>/api/webhook/<id>"
LIMIT=80
lvs --noheadings -o lv_name,data_percent,metadata_percent pve/data |
  while read -r name data meta; do
    if [ "${data%%.*}" -ge "$LIMIT" ] || [ "${meta%%.*}" -ge "$LIMIT" ]; then
      curl -fsS --max-time 20 -H 'Content-Type: application/json' \
        -d "{\"title\":\"Thin Pool $name fast voll\",\"message\":\"Data ${data}% / Meta ${meta}%\",\"host\":\"$(hostname)\"}" \
        "$WEBHOOK"
    fi
  done
```

Alternativ ein Alarm auf `data_percent` im vorhandenen Monitoring, z.B. über die Proxmox-Integration in Home Assistant.

TRIM-Kette prüfen: Wenn in Paperless gelöscht wurde, sollte `Data%` nach dem wöchentlichen `fstrim`
(`systemctl list-timers fstrim.timer` in der VM) sinken. Voraussetzung: `discard=on` an der VM-Disk,
`discard` in `/etc/crypttab`, `fstrim.timer` aktiv.

**SMART der Host-Disk** (es gibt nur eine!):

```bash
apt install smartmontools
smartctl -a /dev/nvme0n1          # bzw. /dev/sda: Reallocated/Pending Sectors, Media Errors, Percentage Used
```

Proxmox zeigt SMART unter *Node → Disks*. `smartd` mit Mailversand aktivieren (Proxmox-Benachrichtigungen
oder `/etc/smartd.conf`). Bei steigenden Fehlerzahlen sofort Backup prüfen und die Disk tauschen.

---

## 3-2-1-Status

Geplant war: Kopie 1 Paperless, Kopie 2 restic auf Nextcloud, Kopie 3 restic auf USB-Platte.
**Eine USB-Platte gibt es nicht.** Aktuell existieren daher nur **zwei Kopien** (lokal + offsite).
Außerdem kann der Nextcloud-Account die Backups löschen (WebDAV kennt kein Append-only).

Möglichkeiten für eine dritte Kopie (nicht umgesetzt):
- zweites restic-Repo bei einem anderen Anbieter (z.B. Hetzner Storage Box per SFTP/rclone) plus
  `restic copy` nach dem Backup,
- oder eine Kopie auf einem Rechner/NAS zu Hause, idealerweise mit `rest-server --append-only`.

Ein gelegentlicher `document_exporter` ist bewusst nicht als Standard eingerichtet (nur eine Disk, doppelter Platz).

---

## Ausblick: Renovate + ansible-pull (nur Skizze, nicht implementiert)

Heute: rollende Tags + wöchentlicher `paperless-update.timer`. Ziel: gepinnte Versionen, Updates per
Pull Request nachvollziehbar, Deployment zieht der Server selbst.

1. **Tags pinnen** in `host_vars/paperless.yml`, z.B. `paperless-ngx:2.x.y`, `tika:3.x.y.z`, `gotenberg:8.x.y`,
   `valkey:9.x-alpine`, `postgres:18.x` (optional mit `@sha256:`-Digest). Die `# renovate:`-Kommentare
   über jeder Variable sind schon vorhanden.
2. **Renovate** (GitHub-App oder self-hosted auf dem Git-Remote) mit Regex-Manager, `renovate.json`:
   ```json
   {
     "$schema": "https://docs.renovatebot.com/renovate-schema.json",
     "extends": ["config:recommended"],
     "customManagers": [{
       "customType": "regex",
       "managerFilePatterns": ["/^host_vars/.+\\.yml$/"],
       "matchStrings": [
         "# renovate: datasource=(?<datasource>\\S+) depName=(?<depName>\\S+)\\n\\S+: \"\\S+?:(?<currentValue>[^\"@]+)(@(?<currentDigest>sha256:[a-f0-9]+))?\""
       ]
     }],
     "packageRules": [
       { "matchDepNames": ["docker.io/library/postgres"], "matchUpdateTypes": ["major"], "enabled": false },
       { "matchUpdateTypes": ["patch", "digest"], "automerge": true }
     ]
   }
   ```
   Postgres-Majors bleiben gesperrt, weil sie eine Dump/Restore-Migration brauchen.
3. **ansible-pull auf der VM:** systemd-Timer (z.B. täglich 04:00) mit
   `ansible-pull -U <git-url> -C main -i localhost, -c local site.yml --vault-password-file /root/.config/homelab/vault-pass`
   und einem Read-only-Deploy-Key. Die Playbooks bekämen dafür eine lokale Variante (`hosts: localhost`, Host-Variablen per `-e @host_vars/<host>.yml`).
   Abwägung: Das Vault-Passwort liegt dann auf der (LUKS-verschlüsselten) VM.
4. **Backup-Pflicht beibehalten:** In der Rolle `paperless` vor `docker_compose_v2` das Backup-Skript ausführen,
   wenn sich `compose.yml` geändert hat (register + `when: changed`). `pull: missing` reicht dann, weil sich
   der Tag ändert. Der wöchentliche `paperless-update.timer` entfällt (`paperless_update_enabled: false`).
5. Fehler im `ansible-pull`-Service laufen über dasselbe `OnFailure=homelab-notify-failure@%n.service`.

---

## Abnahme / Entwicklung

```bash
ansible-lint                                            # Profil "production" (.ansible-lint)
shellcheck -x roles/*/files/*.sh roles/backup/files/paperless-restic .githooks/pre-commit
ansible-playbook site.yml --check -K
shellcheck scripts/vault-pass.sh
(cd tofu && tofu fmt -check -recursive && tofu validate)  # braucht secrets.auto.tfvars
ansible-inventory --graph                               # tofu_vms unter vms
```
