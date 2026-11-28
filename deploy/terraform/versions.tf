# Entrega 5: la arquitectura de la Entrega 4 (Cloud Run + Pub/Sub) mas la
# Cloud Function de insignias, gestionada por completo con Terraform.
#
# El estado vive en un bucket de Cloud Storage (backend gcs), nunca en el
# repositorio. El bucket y el prefijo se pasan al iniciar:
#   terraform init -backend-config=backend.hcl
# (backend.hcl no se versiona; ver backend.hcl.example y README.md).

terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.8"
    }
  }

  backend "gcs" {}
}

provider "google" {
  project = var.project_id
  region  = var.region

  # Etiqueta comun para encontrar en la consola todo lo que gestiona Terraform.
  default_labels = {
    app            = "mooc"
    gestionado-por = "terraform"
  }
}
