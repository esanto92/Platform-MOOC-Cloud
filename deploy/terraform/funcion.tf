# Entrega 5: Cloud Function (Cloud Run functions, 2a generacion) que emite las
# insignias. Reemplaza la ejecucion de badge:issue en el worker.
#
#   mooc-api --publica--> topic mooc-badges --Eventarc--> funcion mooc-badge
#                                                        |-> Cloud SQL (badges, processed_jobs, audit_log)
#                                                        |-> Cloud Storage (badges/<codigo>.svg)
#                                                        '-> topic mooc-tasks (correo, lo envia el worker)

# ------------------------------------------------------ codigo desplegable
# Se empaqueta el modulo Go del repositorio: go.mod, go.sum, el paquete raiz
# (funcion_insignia.go, que registra el punto de entrada) e internal/. Lo
# demas no hace falta para compilar la funcion y se excluye.

data "archive_file" "funcion" {
  type        = "zip"
  source_dir  = "${path.module}/../.."
  output_path = "${path.module}/.build/funcion-insignia.zip"

  excludes = [
    ".git/**",
    ".github/**",
    ".postman/**",
    "capacity-planning/**",
    "cmd/**",
    "db/**",
    "deploy/**",
    "docs/**",
    "frontend/**",
    "postman/**",
    "**/*_test.go",
    "*.md",
    "Dockerfile.*",
    "Makefile",
    "docker-compose.yml",
    "sonar-project.properties",
    "coverage.out",
    ".gitignore",
    ".gitattributes",
    ".gcloudignore",
    ".dockerignore",
    "**/.DS_Store",
  ]
}

resource "google_storage_bucket" "fuentes" {
  name     = "${var.project_id}-mooc-funciones"
  location = var.region

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  # Cada version del codigo es un objeto nuevo; los viejos solo sirven para
  # volver atras y se borran solos.
  lifecycle_rule {
    condition {
      age = 30
    }
    action {
      type = "Delete"
    }
  }

  depends_on = [google_project_service.apis]
}

# El nombre lleva el hash del zip: si el codigo cambia, cambia el objeto y
# Terraform vuelve a desplegar la funcion; si no cambia, no hay diferencia.
resource "google_storage_bucket_object" "funcion" {
  name   = "insignia-${data.archive_file.funcion.output_md5}.zip"
  bucket = google_storage_bucket.fuentes.name
  source = data.archive_file.funcion.output_path
}

# La cuenta de construccion solo lee el codigo de la funcion. Cloud Functions
# copia el zip de este bucket a su propio bucket (gcf-v2-sources-<numero>-
# <region>), que crea al desplegar la primera funcion: no existe antes y no se
# le puede dar permiso directamente. Por eso el permiso es de proyecto pero
# RESTRINGIDO por condicion a esos dos buckets.
resource "google_project_iam_member" "build_lee_fuentes" {
  project = var.project_id
  role    = "roles/storage.objectViewer"
  member  = "serviceAccount:${local.email.build_fun}"

  condition {
    title       = "solo-fuentes-de-funciones"
    description = "Lectura del codigo de la funcion (bucket propio y el de Cloud Functions)"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.fuentes.name}\") || resource.name.startsWith(\"projects/_/buckets/gcf-v2-sources-${local.numero_proyecto}-${var.region}\")"
  }
}

# ------------------------------------------------------------- la funcion

resource "google_cloudfunctions2_function" "insignia" {
  name        = "mooc-badge"
  location    = var.region
  description = "Emite la insignia de una inscripcion aprobada (tarea badge:issue migrada desde el worker)."

  build_config {
    runtime         = var.funcion.runtime
    entry_point     = "EmitirInsignia"
    service_account = google_service_account.sa["build_fun"].id
    source {
      storage_source {
        bucket = google_storage_bucket.fuentes.name
        object = google_storage_bucket_object.funcion.name
      }
    }
  }

  service_config {
    service_account_email = local.email.funcion
    available_memory      = var.funcion.memoria
    timeout_seconds       = var.funcion.timeout
    min_instance_count    = var.funcion.min_instancias
    max_instance_count    = var.max_instancias
    # Una insignia por instancia a la vez, igual que el worker: el pool de
    # Postgres de cada instancia es pequeno (2 conexiones).
    max_instance_request_concurrency = 1

    # Solo trafico interno: los eventos de Eventarc/Pub/Sub del proyecto.
    ingress_settings               = "ALLOW_INTERNAL_ONLY"
    all_traffic_on_latest_revision = true

    # Cloud SQL solo tiene IP privada: misma subred que Cloud Run.
    direct_vpc_egress = "VPC_EGRESS_PRIVATE_RANGES_ONLY"
    direct_vpc_network_interface {
      network    = var.red
      subnetwork = var.subred
      tags       = ["mooc-badge"]
    }

    environment_variables = merge(local.env_s3, {
      APP_ENV           = "prod"
      PUBLIC_BASE_URL   = local.url_api # enlace de verificacion del correo
      S3_ACCESS_KEY     = google_storage_hmac_key.funcion.access_id
      DB_MAX_OPEN_CONNS = "2"
      DB_MAX_IDLE_CONNS = "1"
      QUEUE_BACKEND     = "pubsub"
      PUBSUB_PROJECT    = var.project_id
      # Solo para publicar el correo. La funcion NO recibe PUBSUB_BADGE_TOPIC:
      # ella es el destino de las insignias.
      PUBSUB_TOPIC = google_pubsub_topic.tareas.name
    })

    secret_environment_variables {
      key        = "DATABASE_URL"
      project_id = var.project_id
      secret     = google_secret_manager_secret.s["mooc-run-database-url"].secret_id
      version    = "latest"
    }

    secret_environment_variables {
      key        = "S3_SECRET_KEY"
      project_id = var.project_id
      secret     = google_secret_manager_secret.s3_funcion.secret_id
      version    = "latest"
    }
  }

  event_trigger {
    trigger_region        = var.region
    event_type            = "google.cloud.pubsub.topic.v1.messagePublished"
    pubsub_topic          = google_pubsub_topic.insignias.id
    service_account_email = local.email.disparo
    # Un error de la funcion hace que Pub/Sub reentregue con backoff. Las
    # reentregas no duplican efectos (internal/tasks/badge.go).
    retry_policy = "RETRY_POLICY_RETRY"
  }

  depends_on = [
    google_project_service.apis,
    google_project_iam_member.rol,
    google_project_iam_member.build_lee_fuentes,
    google_secret_manager_secret_iam_member.lector,
    google_secret_manager_secret_iam_member.s3_funcion,
    google_secret_manager_secret_version.s3_funcion,
    google_service_account_iam_member.pubsub_firma_disparo,
  ]
}

# El disparador invoca el servicio de Cloud Run que hay debajo de la funcion
# con su propia identidad; solo ella puede hacerlo.
resource "google_cloud_run_v2_service_iam_member" "disparo_invoca_funcion" {
  name     = google_cloudfunctions2_function.insignia.service_config[0].service
  location = var.region
  role     = "roles/run.invoker"
  member   = "serviceAccount:${local.email.disparo}"
}
