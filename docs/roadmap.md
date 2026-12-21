# Roadmap: Renovate + ansible-pull

Zurück zur [Übersicht](../README.md). Nur Skizze, **nicht implementiert**.

Heute: rollende Tags + wöchentlicher `homelab-update.timer` (Rolle `docker`). Ziel: gepinnte Versionen, Updates per
Pull Request nachvollziehbar, Deployment zieht der Server selbst.

1. **Tags pinnen** in `host_vars/<dienst>.yml`, z.B. `paperless-ngx:2.x.y`, `tika:3.x.y.z`, `gotenberg:8.x.y`,
   `valkey:9.x-alpine`, `postgres:18.x`, `pocket-id:v3.x.y` (optional mit `@sha256:`-Digest). Die `# renovate:`-Kommentare
   über jeder Image-Variable sind schon vorhanden.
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
3. **ansible-pull auf dem Host:** systemd-Timer (z.B. täglich 04:00) mit
   `ansible-pull -U <git-url> -C main -i localhost, -c local site.yml --vault-password-file /root/.config/homelab/vault-pass`
   und einem Read-only-Deploy-Key. Die Playbooks bekämen dafür eine lokale Variante (`hosts: localhost`, Host-Variablen per
   `-e @host_vars/<host>.yml`). Abwägung: Das Vault-Passwort liegt dann auf dem Host (bei `paperless` LUKS-verschlüsselt).
4. **Backup-Pflicht beibehalten:** Vor `docker_compose_v2` in der Dienst-Rolle `homelab-backup.sh` ausführen, wenn sich
   `compose.yml` geändert hat (register + `when: changed`). `pull: missing` reicht dann, weil sich der Tag ändert.
   Der wöchentliche `homelab-update.timer` entfällt (`docker_update_enabled: false`).
5. Fehler im `ansible-pull`-Service laufen über dasselbe `OnFailure=homelab-notify-failure@%n.service`.
