# APIs del proyecto y valores derivados que comparten los demas archivos.

data "google_project" "this" {
  project_id = var.project_id
}

locals {
  apis = [
    "run.googleapis.com",
    "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com",
    "pubsub.googleapis.com",
    "iam.googleapis.com",
    # Entrega 5: la funcion se construye con Cloud Build y se dispara con Eventarc.
    "cloudfunctions.googleapis.com",
    "cloudbuild.googleapis.com",
    "eventarc.googleapis.com",
  ]

  numero_proyecto = data.google_project.this.number
  registro        = "${var.region}-docker.pkg.dev/${var.project_id}/${var.repositorio_imagenes}"

  # URL deterministica de un servicio de Cloud Run
  # (https://<servicio>-<numero de proyecto>.<region>.run.app). Se conoce antes
  # de crear el servicio, asi que rompe el ciclo "el servicio necesita su
  # propia URL en una variable de entorno".
  url_api    = "https://mooc-api-${local.numero_proyecto}.${var.region}.run.app"
  url_worker = "https://mooc-worker-${local.numero_proyecto}.${var.region}.run.app"

  # Agente de servicio de Pub/Sub: acuna los tokens OIDC de los push.
  agente_pubsub = "serviceAccount:service-${local.numero_proyecto}@gcp-sa-pubsub.iam.gserviceaccount.com"

  # Configuracion comun de almacenamiento (API S3 de Cloud Storage con HMAC).
  env_s3 = {
    S3_ENDPOINT        = "storage.googleapis.com"
    S3_PUBLIC_ENDPOINT = "storage.googleapis.com"
    S3_BUCKET          = var.bucket_medios
    S3_REGION          = "auto"
    S3_USE_SSL         = "true"
  }
}

resource "google_project_service" "apis" {
  for_each = toset(local.apis)

  service = each.value
  # Apagar una API al destruir romperia recursos que no gestiona este modulo.
  disable_on_destroy = false
}
