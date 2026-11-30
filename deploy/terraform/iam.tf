# Identidades y permisos. Una cuenta de servicio por componente, cada una con
# lo minimo que necesita. Los permisos sobre un recurso concreto (topic,
# secreto, servicio) se declaran junto a ese recurso; aqui van las cuentas y
# los permisos de proyecto y del bucket.
#
# Se usan recursos *_iam_member (no autoritativos): agregan un miembro sin
# borrar los que ya existen y que este modulo no gestiona.

# ------------------------------------------------------------ cuentas

locals {
  cuentas = {
    api    = { id = "mooc-api", nombre = "Servicio mooc-api (Cloud Run)" }
    worker = { id = "mooc-worker", nombre = "Servicio mooc-worker (Cloud Run)" }
    web    = { id = "mooc-web", nombre = "Servicio mooc-web (Cloud Run)" }
    # Firma el token OIDC con el que Pub/Sub invoca al worker.
    push = { id = "mooc-pubsub-push", nombre = "Identidad de la suscripcion push de Pub/Sub" }
    # Entrega 5.
    funcion   = { id = "mooc-badge-fn", nombre = "Cloud Function de insignias" }
    disparo   = { id = "mooc-badge-trigger", nombre = "Disparador de Eventarc de la funcion de insignias" }
    build_fun = { id = "mooc-fn-build", nombre = "Construccion de la funcion de insignias (Cloud Build)" }
  }
}

resource "google_service_account" "sa" {
  for_each = local.cuentas

  account_id   = each.value.id
  display_name = each.value.nombre

  depends_on = [google_project_service.apis]
}

locals {
  email = { for k, v in google_service_account.sa : k => v.email }
}

# --------------------------------------------------- permisos de proyecto

locals {
  roles_proyecto = {
    # Logs y metricas de los servicios y de la funcion.
    "api-logs"        = { cuenta = "api", rol = "roles/logging.logWriter" }
    "api-metricas"    = { cuenta = "api", rol = "roles/monitoring.metricWriter" }
    "worker-logs"     = { cuenta = "worker", rol = "roles/logging.logWriter" }
    "worker-metricas" = { cuenta = "worker", rol = "roles/monitoring.metricWriter" }
    "web-logs"        = { cuenta = "web", rol = "roles/logging.logWriter" }
    "web-metricas"    = { cuenta = "web", rol = "roles/monitoring.metricWriter" }
    "funcion-logs"    = { cuenta = "funcion", rol = "roles/logging.logWriter" }

    # Cuenta de construccion de la funcion: escribe los logs de Cloud Build y
    # sube la imagen resultante a Artifact Registry (repositorio gcf-artifacts
    # que crea Cloud Functions). Lee el codigo del bucket de fuentes (permiso
    # en funcion.tf, solo sobre ese bucket).
    "build-logs"     = { cuenta = "build_fun", rol = "roles/logging.logWriter" }
    "build-imagenes" = { cuenta = "build_fun", rol = "roles/artifactregistry.writer" }
  }
}

resource "google_project_iam_member" "rol" {
  for_each = local.roles_proyecto

  project = var.project_id
  role    = each.value.rol
  member  = "serviceAccount:${local.email[each.value.cuenta]}"
}

# ------------------------------------------------------ bucket de medios
# El bucket es de la Entrega 2/3 y no lo gestiona este modulo; si los permisos
# de cada identidad sobre el.

locals {
  roles_bucket = {
    # API: firma URLs de subida/descarga y crea objetos; NO puede borrar.
    "api-lector-bucket" = { cuenta = "api", rol = "roles/storage.legacyBucketReader" }
    "api-crear"         = { cuenta = "api", rol = "roles/storage.objectCreator" }
    "api-leer"          = { cuenta = "api", rol = "roles/storage.objectViewer" }
    # Worker: escribe derivados (HLS) y borra archivos infectados.
    "worker-objetos" = { cuenta = "worker", rol = "roles/storage.objectUser" }
  }
}

resource "google_storage_bucket_iam_member" "medios" {
  for_each = local.roles_bucket

  bucket = var.bucket_medios
  role   = each.value.rol
  member = "serviceAccount:${local.email[each.value.cuenta]}"
}

# La funcion solo escribe la imagen de la insignia: objectUser (crear y
# sobrescribir, que en Cloud Storage exige permiso de borrado) RESTRINGIDO por
# condicion al prefijo badges/. No puede tocar los archivos de los cursos.
resource "google_storage_bucket_iam_member" "funcion_insignias" {
  bucket = var.bucket_medios
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${local.email.funcion}"

  condition {
    title       = "solo-insignias"
    description = "La funcion de insignias solo escribe bajo badges/"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${var.bucket_medios}/objects/badges/\")"
  }
}

# Llave HMAC propia de la funcion: el codigo usa la API S3 de Cloud Storage.
# Cada identidad tiene su llave (API, worker y funcion); no se comparten.
# El secreto de la llave queda en el estado de Terraform, que por eso vive en
# un bucket privado con versionado (ver README).
resource "google_storage_hmac_key" "funcion" {
  service_account_email = local.email.funcion
}

# ------------------------------------------- identidades de Pub/Sub y Eventarc

# Pub/Sub acuna tokens OIDC como la cuenta de la suscripcion push del worker...
resource "google_service_account_iam_member" "pubsub_firma_push" {
  service_account_id = google_service_account.sa["push"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.agente_pubsub
}

# ...y como la cuenta del disparador de Eventarc de la funcion.
resource "google_service_account_iam_member" "pubsub_firma_disparo" {
  service_account_id = google_service_account.sa["disparo"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.agente_pubsub
}
