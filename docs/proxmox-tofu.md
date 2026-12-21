# Proxmox & OpenTofu

Zurück zur [Übersicht](../README.md). VMs und LXC-Container entstehen mit OpenTofu (`tofu/`). Ausnahme: die
`paperless`-VM mit LUKS wird von Hand installiert ([paperless.md](services/paperless.md#vm-anlegen-luks)).

## Proxmox-Voraussetzungen

### Thin Pool prüfen (nicht überbuchen!)
Vor jeder neuen VM/jedem neuen CT auf dem Proxmox-Host:

```bash
lvs -o lv_name,lv_size,data_percent,metadata_percent pve        # Pool-Größe und Füllstand
lvs --units g -o lv_name,lv_size,pool_lv pve | awk '$3=="data"'  # virtuelle Größen der Thin-Volumes
```

Die Summe der virtuellen Größen aller Thin-Volumes (inkl. der neuen) muss **kleiner als die Pool-Größe** bleiben.
Ein voller Thin Pool führt zu I/O-Fehlern und Datenverlust in **allen** VMs/CTs.

### Monitoring auf dem Host
`Data%` und `Meta%` regelmäßig ansehen, ab ~80 % handeln. Ein Cron-Job auf dem Host kann den Homelab-Webhook nutzen:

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

Alternativ ein Alarm auf `data_percent` im vorhandenen Monitoring (z.B. Proxmox-Integration in Home Assistant).

**TRIM-Kette:** Nach dem Löschen großer Datenmengen sollte `Data%` nach dem wöchentlichen `fstrim` sinken
(`systemctl list-timers fstrim.timer` in der VM). Voraussetzung: `discard=on` an der VM-Disk, bei LUKS `discard` in `/etc/crypttab`.

**SMART der Host-Disk** (es gibt nur eine!):

```bash
apt install smartmontools
smartctl -a /dev/nvme0n1          # bzw. /dev/sda: Reallocated/Pending Sectors, Media Errors, Percentage Used
```

Proxmox zeigt SMART unter *Node → Disks*. `smartd` mit Mailversand aktivieren (Proxmox-Benachrichtigungen oder
`/etc/smartd.conf`). Bei steigenden Fehlerzahlen sofort Backup prüfen und die Disk tauschen.

## Dateien

| Datei | Zweck |
|---|---|
| `tofu/terraform.tfvars` | nicht geheim: Endpoint, Node, Admin-User, SSH-Keys, Maps `vms` und `containers` |
| `tofu/secrets.auto.tfvars` | Proxmox-API-Token, `proxmox_root_password`, State-Passphrase (gitignored, Vorlage `.example`) |
| `tofu/terraform.tfstate` | **verschlüsselter** State (AES-GCM, Passphrase), wird committet |
| `tofu/vms.tf` | VM = Full Clone von Template 8000 (`debian-13-template`, cloud-init-Snippet `local:snippets/debian-13.yaml`, guest-agent, DHCP, VLAN 5). Alle Hardware-Werte des Templates sind ausdrücklich gesetzt, weil beim Klonen sonst Provider-Defaults gelten |
| `tofu/containers.tf` | Debian-13-LXC (Template `debian-13-standard_13.6-1_amd64.tar.zst`, wird von Tofu nach `local` geladen), unprivilegiert mit `nesting`+`keyctl` und `/dev/net/tun` |
| `tofu/inventory.tf` | schreibt `hosts.tofu.yml`: `tofu_vms` (unter `vms`) und `tofu_cts` (unter `cts`) mit `homelab_lan_ip`; CTs zusätzlich `homelab_bootstrap_user: root` |

## Einmalige Einrichtung

1. **API-Token** mit eingeschränkten Rechten (auf dem Proxmox-Host, PVE 9):
   ```bash
   pveum role add TofuProvisioner -privs "VM.Allocate VM.Clone VM.Audit VM.PowerMgmt \
     VM.Config.CPU VM.Config.Memory VM.Config.Disk VM.Config.Network VM.Config.Cloudinit \
     VM.Config.Options VM.Config.HWType VM.Config.CDROM VM.GuestAgent.Audit \
     Datastore.AllocateSpace Datastore.Audit Sys.Audit SDN.Use SDN.Audit"
   pveum user add tofu@pve
   pveum aclmod / -user tofu@pve -role TofuProvisioner
   pveum user token add tofu@pve homelab --privsep 0     # Token-Secret nur einmal sichtbar!
   ```
   Meldet Tofu „permission check failed“, fehlt ein Recht: `pveum role modify TofuProvisioner -append 1 -privs "<Recht>"`.
2. **`proxmox_root_password`** (Passwort von `root@pam`) in `tofu/secrets.auto.tfvars`. Grund: Die LXC-Optionen
   `nesting`/`keyctl` und das `/dev/net/tun`-Mapping darf Proxmox **nur `root@pam` per Passwort** setzen, API-Tokens
   (auch die von root) reichen nicht. Deshalb gibt es in `providers.tf` einen zweiten Provider (Alias `proxmox.root`),
   den nur `containers.tf` nutzt. VMs laufen weiter mit dem eingeschränkten Token.
   **root@pam hat 2FA (TOTP):** Vor `tofu plan/apply` (jeder Plan liest auch die Container) einmal `scripts/proxmox-root-ticket.sh` ausführen. Es fragt den
   TOTP-Code ab und schreibt ein 2 Stunden gültiges Ticket nach `tofu/root-ticket.auto.tfvars` (gitignored). Abgelaufen
   (Fehler 401 beim Plan) → Skript erneut ausführen.
3. **Secrets und Init:**
   ```bash
   cd tofu
   cp secrets.auto.tfvars.example secrets.auto.tfvars
   openssl rand -base64 32          # State-Passphrase
   $EDITOR secrets.auto.tfvars      # Token, proxmox_root_password, Passphrase
   tofu init                        # braucht schon die Passphrase (State-Verschlüsselung)
   ```
   Token, Root-Passwort und Passphrase zusätzlich in den Passwortmanager ([Liste](backup-restore.md#passwortmanager)).
   Das Proxmox-Zertifikat auf `:8006` muss gültig sein (Tailscale-Name), sonst `proxmox_insecure = true` in `terraform.tfvars`.

## Neue VM

1. Thin Pool prüfen (oben). Eintrag in `tofu/terraform.tfvars`:
   ```hcl
   vms = {
     dns = { vmid = 110, cores = 2, memory = 2048, disk_gb = 16, tags = ["dns"] }
   }
   ```
   Der Schlüssel (`dns`) ist Hostname, Ansible-Name und Tailscale-Name. Defaults: 1 Kern, 1024 MiB, 8 GB.
2. ```bash
   cd tofu && tofu plan -out=plan.tfplan && tofu apply plan.tfplan
   tofu output vm_ips
   ```
   Tofu klont, startet, wartet auf die IP vom guest-agent und schreibt `hosts.tofu.yml`.
3. **DHCP-Reservierung** im Router für die IP anlegen (sonst stimmt die Bootstrap-IP später nicht mehr).
4. `host_vars/<vm>.yml`, dann Bootstrap über das LAN (cloud-init legt `lisa` mit passwortlosem sudo an):
   `ansible-playbook site.yml --limit dns -e homelab_bootstrap=true`. Danach normale Läufe (siehe [README](../README.md#neuen-hostdienst-anlegen)).
5. Committen: `tofu/terraform.tfvars`, `tofu/terraform.tfstate`, `hosts.tofu.yml`.

## Neuer Container (LXC)

Wie bei VMs, aber in der Map `containers` (Ausgabe: `tofu output ct_ips`):

```hcl
containers = {
  wardrowbe = { vmid = 121, cores = 2, memory = 3072, disk_gb = 20, tags = ["wardrowbe"] }
}
```

Aktuell: `pocket-id` (vmid 120, 1 Kern, 512 MB, 4 GB) und `wardrowbe` (vmid 121, 2 Kerne, 3072 MB, 20 GB).
Der Bootstrap verbindet sich als `root` (`homelab_bootstrap_user`), `base` legt Admin-User und Keys an, wechselt dann auf Tailscale.

**Entfernen:** Eintrag aus `vms`/`containers` löschen, `tofu apply` (Plan zeigt `destroy`), Maschine in der
Tailscale-Admin-Konsole löschen, DHCP-Reservierung entfernen.
**IP geändert?** `tofu apply -refresh-only` aktualisiert `hosts.tofu.yml`.

## State-Verschlüsselung

Der State im Git ist AES-GCM-verschlüsselt, die Passphrase liegt nur in `secrets.auto.tfvars` und im Passwortmanager.
Ohne Passphrase ist `terraform.tfstate` unlesbar. Der Pre-Commit-Hook blockiert Klartext-State und die Secrets-Datei.

## Totalausfall: Tofu-Hosts neu aufbauen

`tofu apply` braucht **Template 8000** und das Snippet `/var/lib/vz/snippets/debian-13.yaml`, beide liegen nur auf dem
Proxmox-Host. Zuerst das Snippet zurückkopieren und das Template neu bauen (angelehnt an die aktuelle Konfiguration):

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

Danach neuen API-Token anlegen (Einrichtung oben, `proxmox_root_password` neu eintragen) und `tofu apply`. Der State im Git kennt
die alten Hosts noch, Tofu stellt fest, dass sie fehlen, und legt sie neu an (das LXC-Template lädt Tofu selbst). Dann ab
Schritt 3 von „Neue VM“ weiter. Die Daten kommen aus dem Backup des Dienstes ([Backup & Restore](backup-restore.md)).

## Risiko: Docker in unprivilegierten LXC

Docker in einem unprivilegierten Container hängt von Kernel, AppArmor und LXC des **Proxmox-Hosts** ab. Ein Proxmox-Update kann
Docker in den CTs brechen (Beispiel: runc 1.3.3 Ende 2025). Ansible kann das von innen nicht reparieren. Deshalb Proxmox-Updates
bewusst einspielen, danach `docker compose ps` in den CTs prüfen, und vor Updates ein frisches Backup haben. Notfalls hilft ein
Rollback des Pakets auf dem Host oder der Umzug des Dienstes in eine VM.
