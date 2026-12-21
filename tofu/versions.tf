terraform {
  # >= 1.8: Variablen im encryption-Block (frühe Auswertung)
  required_version = ">= 1.8.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.127.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
  }

  # State und Plan werden verschlüsselt (terraform.tfstate liegt im Git).
  # Passphrase: var.state_passphrase aus secrets.auto.tfvars, zusätzlich im Passwortmanager.
  # enforced = true: niemals unverschlüsselt schreiben, kein Rückfall auf Klartext.
  encryption {
    key_provider "pbkdf2" "homelab" {
      passphrase = var.state_passphrase
    }

    method "aes_gcm" "homelab" {
      keys = key_provider.pbkdf2.homelab
    }

    state {
      method   = method.aes_gcm.homelab
      enforced = true
    }

    plan {
      method   = method.aes_gcm.homelab
      enforced = true
    }
  }
}
