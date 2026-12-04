terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.125.0, < 0.126.0"
    }
  }

  backend "s3" {
    bucket                       = "homelab-terraform-state"
    key                          = "terraform.tfstate"
    region                       = "garage"
    endpoint                     = "http://10.10.10.142:3900"
    force_path_style             = true
    skip_credentials_validation  = true
    skip_region_validation       = true
    skip_metadata_api_check      = true
    skip_requesting_account_id   = true
    profile                      = "garage"
  }
}

provider "proxmox" {
  endpoint  = "https://${local.host_ip}:8006/api2/json"
  api_token = var.proxmox_api_token
  insecure  = true
}

data "proxmox_virtual_environment_nodes" "available" {}

output "node_info" {
  value = data.proxmox_virtual_environment_nodes.available.names
}
