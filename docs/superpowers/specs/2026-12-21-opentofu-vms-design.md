# Design: VMs per OpenTofu erstellen

Datum: 2026-12-21 · Status: umgesetzt (Provider bpg/proxmox 0.127.0, OpenTofu 1.13)

## Ziel

Neue VMs im Homelab werden deklarativ mit **OpenTofu** auf Proxmox erzeugt und landen automatisch im
Ansible-Inventory, sodass der bestehende Ablauf *VM → Playbook* ohne Handarbeit in Proxmox funktioniert.

## Entscheidungen

| Thema | Entscheidung |
|---|---|
| Werkzeug | OpenTofu ≥ 1.8 (nicht Terraform), Provider `bpg/proxmox` (Version gepinnt, `.terraform.lock.hcl` im Git) |
| Basis | **Full Clone von Template 8000** (`debian-13-template`). Tofu lädt kein Image und baut kein Template |
| Paperless | bleibt außerhalb von Tofu (manuell installiert, LUKS). Kein `tofu import` |
| Verschlüsselung im Gast | keine (kein LUKS) für Tofu-VMs |
| Netzwerk | `vmbr0`, VLAN-Tag **5** (wie Template und Paperless), DHCP. IP meldet der qemu-guest-agent |
| cloud-init | Vendor-Snippet `local:snippets/debian-13.yaml` des Templates wird weiterverwendet. User = `base_admin_user` (`lisa`) statt `root`, SSH-Keys aus Tofu-Variable |
| Proxmox-Zugriff | nur API-Token, **kein SSH** auf den Host (es wird nichts hochgeladen) |
| Secrets | `tofu/secrets.auto.tfvars` (gitignored) + `tofu/secrets.auto.tfvars.example` (committet). Nicht in `secrets.yml` |
| State | `tofu/terraform.tfstate` **verschlüsselt im Git** (OpenTofu State Encryption, `pbkdf2` + `aes_gcm`, enforced für State und Plan). Passphrase zusätzlich im Passwortmanager |
| Inventory | Tofu erzeugt `hosts.tofu.yml` im Repo-Root. `ansible.cfg` liest `hosts.yml,hosts.tofu.yml` |
| Commits | keine automatischen Commits |

## Proxmox-Fakten

| | Wert |
|---|---|
| API | `https://proxmox.tail807f9c.ts.net:8006/` (Tailscale-Zertifikat, `insecure = false`; per Variable abschaltbar) |
| Node | `proxmox` |
| Template | VMID `8000`: OVMF/q35, `virtio0` 8 GB auf `local-lvm`, cloud-init-Drive `scsi1`, `agent: 1`, `ipconfig0: ip=dhcp` |
| Disk-Storage | `local-lvm` |
| Snippets | `local` (`/var/lib/vz/snippets/debian-13.yaml`) |
| Bridge | `vmbr0` (VLAN-aware), Tag 5, `mtu=1` (MTU der Bridge übernehmen) |

## Dateien

```
homelab/
├── ansible.cfg                       # inventory = hosts.yml,hosts.tofu.yml
├── hosts.tofu.yml                    # GENERIERT von Tofu, committet, keine Secrets
├── .gitignore                        # + tofu/.terraform/, tofu/secrets.auto.tfvars, *.tfplan, tofu/*.backup
├── .githooks/pre-commit              # + Schutz für Tofu-Secrets und State
└── tofu/
    ├── versions.tf                   # required_version, required_providers, encryption-Block
    ├── providers.tf                  # provider "proxmox" { endpoint, api_token, insecure }
    ├── variables.tf                  # alle Variablen inkl. Typ/Validierung
    ├── vms.tf                        # proxmox_virtual_environment_vm, for_each = var.vms
    ├── inventory.tf                  # local_file → ../hosts.tofu.yml
    ├── outputs.tf                    # vm_ips (name → IPv4)
    ├── terraform.tfvars              # nicht geheim: Node, Storage, VLAN, User, Keys, vms = {}
    ├── secrets.auto.tfvars.example   # proxmox_api_token, state_passphrase (CHANGEME)
    ├── .terraform.lock.hcl           # committet
    └── terraform.tfstate             # verschlüsselt, committet
```

## Komponenten

### `versions.tf`

- `required_version = ">= 1.8.0"` (frühe Auswertung von Variablen im `terraform`-Block).
- `bpg/proxmox` mit pessimistischem Constraint auf die bei der Umsetzung aktuelle Minor-Version (`~> 0.x`),
  `hashicorp/local` für die Inventory-Datei. Die genaue Version legt `.terraform.lock.hcl` fest.
- `encryption`-Block: `key_provider "pbkdf2"` mit `passphrase = var.state_passphrase`,
  `method "aes_gcm"`, `state { method = …, enforced = true }`, `plan { method = …, enforced = true }`.

### `variables.tf`

| Variable | Typ | Default / Quelle |
|---|---|---|
| `proxmox_endpoint` | string | `terraform.tfvars` |
| `proxmox_insecure` | bool | `false` |
| `proxmox_api_token` | string, sensitive | `secrets.auto.tfvars` (Format `user@realm!tokenid=uuid`) |
| `state_passphrase` | string, sensitive | `secrets.auto.tfvars`, Validierung: ≥ 16 Zeichen |
| `proxmox_node` | string | `proxmox` |
| `template_vmid` | number | `8000` |
| `datastore_disk` | string | `local-lvm` |
| `vendor_data_file_id` | string | `local:snippets/debian-13.yaml` |
| `network_bridge` | string | `vmbr0` |
| `network_vlan` | number | `5` |
| `admin_user` | string | `lisa` (muss zu `base_admin_user` passen) |
| `admin_ssh_keys` | list(string) | Key `fabian-mbp` aus dem Template |
| `vms` | map(object) | `{}` |

`vms`-Objekt je VM (Schlüssel = Hostname = Ansible-Inventory-Name = Tailscale-Name):

```hcl
{
  vmid    = number                     # Pflicht, eindeutig
  cores   = optional(number, 1)
  memory  = optional(number, 1024)     # MiB, ohne Ballooning (wie Template)
  disk_gb = optional(number, 8)        # ≥ 8 (Template-Größe), wird nur vergrößert
  tags    = optional(list(string), [])
  started = optional(bool, true)
}
```

Validierungen: Hostname-Format (`^[a-z0-9-]+$`), `disk_gb >= 8`, eindeutige `vmid`s.

### `vms.tf`

Eine Ressource `proxmox_virtual_environment_vm.vm` mit `for_each = var.vms`:

- `node_name`, `vm_id`, `name = each.key`, `tags = concat(["tofu"], each.value.tags)`, `started`, `on_boot = true`.
- `clone { vm_id = var.template_vmid, full = true }`.
- `agent { enabled = true }`. Der Agent wird zum Auslesen der IP gebraucht (Timeout mit Standardwert).
- `cpu { cores, type = "host" }`, `memory { dedicated }`.
- `disk { interface = "virtio0", datastore_id = var.datastore_disk, size = disk_gb, discard = "on" }`.
- `network_device { bridge, vlan_id = var.network_vlan }`.
- `initialization { datastore_id = var.datastore_disk, interface = "scsi1", ip_config { ipv4 { address = "dhcp" } }, user_account { username = var.admin_user, keys = var.admin_ssh_keys }, vendor_data_file_id = var.vendor_data_file_id }`.

Die genauen Attributnamen und das Verhalten beim Klonen (cloud-init-Drive, EFI-Disk, Disk-Resize) werden bei der
Umsetzung gegen die aktuelle Provider-Doku geprüft.

### `inventory.tf`

`local_file` schreibt `${path.root}/../hosts.tofu.yml` (Modus 0644, Inhalt per `yamlencode`, daher quotierte Schlüssel). IPv4 je VM: erste Adresse aus
`ipv4_addresses`, die nicht `127.0.0.0/8` ist. Erzeugte Datei:

```yaml
# GENERIERT von OpenTofu (tofu/inventory.tf). Nicht von Hand bearbeiten.
all:
  children:
    vms:
      children:
        tofu_vms:
          hosts:
            beispiel:
              homelab_lan_ip: 192.168.10.123
```

Bei leerer `vms`-Map entsteht `tofu_vms: {hosts: {}}`, ein gültiges leeres Inventory. Weil die Gruppe `vms`
in beiden Dateien vorkommt, führt Ansible sie zusammen, und `playbooks/base.yml` (`hosts: vms`) erfasst Tofu-VMs automatisch.

### `ansible.cfg`

`inventory = hosts.yml,hosts.tofu.yml`

### Git-Schutz

- `.gitignore`: `tofu/.terraform/`, `tofu/secrets.auto.tfvars`, `tofu/*.tfplan`, `tofu/*.tfstate.backup`.
- `.githooks/pre-commit` (erweitert):
  - Commit von `*secrets.auto.tfvars` (ohne `.example`) → Fehler.
  - `*.tfstate`: der gestagte Inhalt muss den Schlüssel `encrypted_data` enthalten, sonst Fehler.

## Ablauf: neue VM

0. Belegung des Thin Pools prüfen (README §1.1, nicht überbuchen).
1. Eintrag in `vms` in `tofu/terraform.tfvars`, z.B. `dns = { vmid = 110, cores = 2, memory = 2048, disk_gb = 16 }`.
2. `cd tofu && tofu plan && tofu apply`: Klonen, Starten, auf den Agent warten, `hosts.tofu.yml` schreiben.
3. Im Router eine DHCP-Reservierung für die MAC/IP anlegen (`tofu output vm_ips`).
4. Optional `host_vars/<vm>.yml` für dienstspezifische Variablen.
5. `ansible-playbook site.yml --limit <vm> -e homelab_bootstrap=true` (passwortloses sudo durch cloud-init). Danach
   tritt die VM über die Rolle `base` dem Tailnet bei, und alle weiteren Läufe gehen über den MagicDNS-Namen.
6. Committen: `tofu/terraform.tfvars`, `tofu/terraform.tfstate`, `hosts.tofu.yml`.

VM entfernen: Eintrag löschen → `tofu apply` (der Plan zeigt `destroy`) → Gerät in der Tailscale-Admin-Konsole entfernen.

## Einmalige Einrichtung (README-Abschnitt)

1. `brew install opentofu`, `cd tofu && tofu init`.
2. Proxmox-Benutzer und Token mit minimalen Rechten (`pveum`): Rolle `TofuProvisioner` mit
   `VM.Allocate, VM.Clone, VM.Config.*, VM.Audit, VM.PowerMgmt, VM.Monitor, Datastore.AllocateSpace, Datastore.Audit,
   SDN.Use, Sys.Audit`, Benutzer `tofu@pve`, Token `tofu@pve!homelab` mit `--privsep 0`.
   Die exakte Rechteliste wird gegen die Provider-Doku geprüft.
3. `secrets.auto.tfvars.example` → `secrets.auto.tfvars`, Token und Passphrase eintragen, Passphrase in den Passwortmanager.

Weitere README-Anpassungen:
- §4 (Disaster Recovery): Nach einem Totalausfall müssen Template 8000 und das Snippet `debian-13.yaml` zuerst von Hand
  neu angelegt werden (Befehle dokumentieren), erst danach funktioniert `tofu apply`.
- §5 (Passwortmanager): State-Passphrase und Proxmox-API-Token aufnehmen.
- Projektbaum/Tabelle oben: `tofu/`, `hosts.tofu.yml` ergänzen. Die nie umgesetzte LUKS-Prüfung (`base_luks_required`) wird entfernt.

## Fehlerfälle

| Fall | Verhalten |
|---|---|
| Agent meldet keine IP (VLAN/DHCP falsch) | `tofu apply` bricht nach dem Agent-Timeout ab. Die VM bleibt bestehen, Fehler beheben, erneut `apply` |
| Passphrase falsch/fehlt | Tofu kann den State nicht lesen und bricht ab (enforced, kein Rückfall auf Klartext) |
| Template 8000 fehlt | Klonen schlägt fehl, siehe Notfall-Abschnitt |
| IP ändert sich später | Nur der Bootstrap ist betroffen. `tofu apply -refresh-only` aktualisiert `hosts.tofu.yml` |

## Prüfung

- `tofu fmt -check -recursive` und `tofu validate` (lokal, ohne Token).
- `ansible-inventory --graph`: `tofu_vms` unter `vms`, Paperless unverändert.
- `ansible-lint` weiterhin grün.
- Ende-zu-Ende (durch den User, mit Token): eine Test-VM anlegen → Bootstrap-Playbook → `tofu destroy` der Test-VM.

## Nicht im Umfang

- Paperless oder Proxmox selbst mit Tofu verwalten.
- Template 8000 per Tofu nachbauen.
- Remote-State-Backend, CI.
- Secrets in `secrets.yml`/ansible-vault.
