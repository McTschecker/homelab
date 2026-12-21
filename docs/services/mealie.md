# Mealie

Mealie läuft als unprivilegierter Debian-13-CT (ID 122, 2 Kerne, 2 GiB RAM,
16 GiB Disk). OpenTofu erzeugt den Host im Ansible-Inventory.
Version 3.33.0 ist gepinnt. Das bereitgestellte ZIP wird separat aufbewahrt.

## Einrichtung

1. In `tofu/` mit den vorhandenen Proxmox-Zugangsdaten `tofu init` und
   `tofu plan` ausführen. ID 122 im Plan auf Verfügbarkeit prüfen, dann `tofu apply`.
2. In Pocket ID einen vertraulichen OIDC-Client „Mealie“ erstellen.
   Redirect-URIs sind `https://mealie.tail807f9c.ts.net/login` und
   `https://mealie.tail807f9c.ts.net/login?direct=1`. Scopes `openid profile email`.
   Zugriff auf die gewünschten Benutzer beschränken. Die Instanz vertraut Pocket ID auch bei unbestätigten E-Mail-Adressen.
3. Client-ID, Client-Secret und ein eigenes restic-Passwort in `secrets.yml`
   als `vault_mealie_oidc_client_id`, `vault_mealie_oidc_client_secret` und
   `vault_mealie_restic_password` ergänzen (`ansible-vault edit secrets.yml`).
4. `ansible-playbook site.yml -K --limit mealie -e homelab_bootstrap=true`
   ausführen. Weitere Läufe erfolgen ohne Bootstrap-Override.
5. Unter `https://mealie.tail807f9c.ts.net` anmelden. Den initialen lokalen
   Admin-Zugang gemäß Mealie-Ersteinrichtung absichern. Pocket-ID-Anmeldung testen.
   Bestehende Konten werden anhand der E-Mail-Adresse verknüpft. Neue Konten werden
   beim OIDC-Login automatisch angelegt. Die Pocket-ID-Gruppe `admin` gibt
   Mealie-Adminrechte (`OIDC_ADMIN_GROUP=admin`).
6. Als Gruppenmanager einen Mealie-API-Token erstellen und als
   `vault_mealie_api_token` im Vault eintragen. Das Mealie-Playbook erneut ausführen.
   Dies richtet den Anbieter „Hetzner“ als Standard für die Gruppe des Tokens ein.
   Verwendet wird `vault_wardrowbe_ai_api_key`. Modell und Basis-URL sind über
   `mealie_ai_model` und `mealie_ai_base_url` überschreibbar. Bild- und Audioanbieter
   bleiben in den bestehenden Gruppeneinstellungen konfigurierbar.

## Betrieb und Prüfung

`homelab-backup.timer` sichert `/srv/mealie/data` nach
`rclone:nextcloud:Backups/mealie`. Mealie wird während des Backups gestoppt,
anschließend über den Post-Hook auch bei Backup-Fehlern wieder gestartet.
`homelab-update.timer` verwendet den gemeinsamen Ablauf Backup, Pull und Start.
Bei gepinnter Version erfolgt ein Versionswechsel durch Änderung des Image-Tags.

Nach Deployment prüfen: HTTPS, Anmeldung über Pocket ID, Rezeptimport und
KI-Verarbeitung. Mit `sudo systemctl start homelab-backup.service` ein Backup
anstoßen und mit `sudo homelab-restic snapshots` prüfen. Für einen Restore-Test
in einem separaten CT Backup- und Update-Timer deaktivieren, den Stack stoppen,
den Datenpfad wiederherstellen und danach Mealie starten.

Referenzen sind die versionsgebundene Backend-Konfiguration unter
https://github.com/mealie-recipes/mealie/blob/v3.33.0/docs/docs/documentation/getting-started/installation/backend-config.md
und die KI-API unter
https://github.com/mealie-recipes/mealie/blob/v3.33.0/mealie/routes/groups/controller_group_ai_providers.py.

Der lokale Notfall-Admin heißt `changeme@example.com`. Sein zufällig erzeugtes
Passwort liegt als `vault_mealie_admin_password` im verschlüsselten Vault.
Der API-Token für Ansible liegt als `vault_mealie_api_token` daneben.

Nach einer Wiederherstellung über die Mealie-Oberfläche den Dienst neu starten:
`sudo docker compose --project-directory /srv/mealie restart mealie`.
Danach erneut über Pocket ID anmelden, damit Mealie die wiederhergestellten
Sitzungseinstellungen in allen Prozessen verwendet. Lokale Passwörter und
API-Tokens stammen nach einer Wiederherstellung aus dem importierten Backup.
