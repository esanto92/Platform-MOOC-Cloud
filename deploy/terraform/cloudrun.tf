# Servicios de Cloud Run (los de la Entrega 4, ahora gestionados por
# Terraform). Imagen, configuracion y escalamiento salen de variables.
#
#   mooc-web    publico, sin VPC (solo habla con la API por HTTPS)
#   mooc-api    publico (la autenticacion la hace la aplicacion), VPC privada
#   mooc-worker solo ingreso interno, lo invoca unicamente la suscripcion push

locals {
  env_api = merge(local.env_s3, {
    APP_ENV                = "prod"
    HTTP_ADDR              = ":8080"
    PUBLIC_BASE_URL        = local.url_api
    REDIS_ADDR             = "${var.infra_ip}:6379"
    SMTP_ADDR              = "${var.infra_ip}:1025"
    SMTP_FROM              = var.smtp_from
    S3_ACCESS_KEY          = var.s3_access_key_api
    SESSION_TTL_HOURS      = "24"
    AUTH_TOKEN_TTL_HOURS   = "24"
    UPLOAD_TTL_HOURS       = "24"
    SIGNED_URL_TTL_MINUTES = "15"
    RATE_LIMIT_PER_MIN     = var.rate_limit_por_minuto
    MAX_UPLOAD_MB          = "2048"
    ANTIMALWARE_MODE       = "stub"
    ADMIN_EMAIL            = var.admin_email
    OTEL_SAMPLE_RATIO      = "1.0"
    DB_MAX_OPEN_CONNS      = "20"
    DB_MAX_IDLE_CONNS      = "10"
    QUEUE_BACKEND          = "pubsub"
    PUBSUB_PROJECT         = var.project_id
    PUBSUB_TOPIC           = google_pubsub_topic.tareas.name
    # Entrega 5: las insignias se publican en su propio topic (la funcion).
    PUBSUB_BADGE_TOPIC = google_pubsub_topic.insignias.name
  })

  env_worker = merge(local.env_s3, {
    APP_ENV = "prod"
    # Antes apuntaba al balanceador de la Entrega 3 (ya apagado). Los enlaces
    # que arma el worker deben llevar a la API.
    PUBLIC_BASE_URL                 = local.url_api
    REDIS_ADDR                      = "${var.infra_ip}:6379"
    SMTP_ADDR                       = "${var.infra_ip}:1025"
    SMTP_FROM                       = var.smtp_from
    S3_ACCESS_KEY                   = var.s3_access_key_worker
    SIGNED_URL_TTL_MINUTES          = "15"
    WORKER_CONCURRENCY              = "2"
    MAX_RETRIES                     = "3"
    ANTIMALWARE_MODE                = "stub"
    OTEL_SAMPLE_RATIO               = "1.0"
    HTTP_ADDR                       = ":8080"
    WORKER_SHUTDOWN_TIMEOUT_SECONDS = "8"
    DB_MAX_OPEN_CONNS               = "5"
    DB_MAX_IDLE_CONNS               = "2"
    QUEUE_BACKEND                   = "pubsub"
    PUBSUB_PROJECT                  = var.project_id
    PUBSUB_TOPIC                    = google_pubsub_topic.tareas.name
    PUBSUB_PUSH_AUDIENCE            = local.url_worker
    PUBSUB_PUSH_SA                  = local.email.push
    # Con este topic definido el worker deja de emitir insignias: las que le
    # lleguen las reenvia a la funcion (tasks.ForwardBadge).
    PUBSUB_BADGE_TOPIC = google_pubsub_topic.insignias.name
  })

  env_web = {
    NODE_ENV            = "production"
    API_BASE_URL        = "${local.url_api}/api/v1"
    SESSION_COOKIE_NAME = "mooc_session"
  }

  servicios = {
    api = {
      nombre   = "mooc-api"
      imagen   = "${local.registro}/api:${var.version_api}"
      version  = var.version_api
      cuenta   = "api"
      puerto   = 8080
      recursos = var.api
      ingreso  = "INGRESS_TRAFFIC_ALL"
      vpc      = true
      env      = local.env_api
      secretos = {
        DATABASE_URL   = "mooc-run-database-url"
        REDIS_PASSWORD = "mooc-run-redis-password"
        S3_SECRET_KEY  = "mooc-run-s3-secret-api"
        ADMIN_PASSWORD = "mooc-run-admin-password"
      }
    }
    web = {
      nombre   = "mooc-web"
      imagen   = "${local.registro}/web:${var.version_web}"
      version  = var.version_web
      cuenta   = "web"
      puerto   = 3000
      recursos = var.web
      ingreso  = "INGRESS_TRAFFIC_ALL"
      vpc      = false
      env      = local.env_web
      secretos = {}
    }
    worker = {
      nombre   = "mooc-worker"
      imagen   = "${local.registro}/worker:${var.version_worker}"
      version  = var.version_worker
      cuenta   = "worker"
      puerto   = 8080
      recursos = var.worker
      ingreso  = "INGRESS_TRAFFIC_INTERNAL_ONLY"
      vpc      = true
      env      = local.env_worker
      secretos = {
        DATABASE_URL   = "mooc-run-database-url"
        REDIS_PASSWORD = "mooc-run-redis-password"
        S3_SECRET_KEY  = "mooc-run-s3-secret-worker"
      }
    }
  }
}

resource "google_cloud_run_v2_service" "servicio" {
  for_each = local.servicios

  name                = each.value.nombre
  location            = var.region
  ingress             = each.value.ingreso
  deletion_protection = var.proteccion_borrado

  template {
    service_account                  = local.email[each.value.cuenta]
    execution_environment            = "EXECUTION_ENVIRONMENT_GEN2"
    timeout                          = each.value.recursos.timeout
    max_instance_request_concurrency = each.value.recursos.concurrencia

    # Las etiquetas por defecto del proveedor no llegan a la plantilla.
    labels = {
      app     = "mooc"
      rol     = each.key
      version = each.value.version
    }

    scaling {
      min_instance_count = each.value.recursos.min_instancias
      max_instance_count = var.max_instancias
    }

    # Direct VPC egress: solo el trafico a rangos privados (Cloud SQL, Redis,
    # Mailpit) entra a la VPC; el resto sale directo a Internet.
    dynamic "vpc_access" {
      for_each = each.value.vpc ? [1] : []
      content {
        egress = "PRIVATE_RANGES_ONLY"
        network_interfaces {
          network    = var.red
          subnetwork = var.subred
          tags       = [each.value.nombre]
        }
      }
    }

    containers {
      image = each.value.imagen

      ports {
        name           = "http1"
        container_port = each.value.puerto
      }

      resources {
        limits = {
          cpu    = each.value.recursos.cpu
          memory = each.value.recursos.memoria
        }
        # CPU solo durante las solicitudes: los tres servicios trabajan por
        # solicitud (el worker recibe cada tarea como un push HTTP).
        cpu_idle          = true
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = each.value.env
        content {
          name  = env.key
          value = env.value
        }
      }

      # Los secretos se inyectan por referencia: el valor nunca aparece en la
      # definicion del servicio ni en el estado de Terraform.
      dynamic "env" {
        for_each = each.value.secretos
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.s[env.value].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.lector,
    google_project_iam_member.rol,
  ]
}

# ------------------------------------------------------------- invocadores

# API y web son publicos a nivel de Cloud Run: la API autentica con su token
# Bearer y el BFF con su cookie de sesion.
resource "google_cloud_run_v2_service_iam_member" "publico" {
  for_each = toset(["api", "web"])

  name     = google_cloud_run_v2_service.servicio[each.key].name
  location = var.region
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# El worker solo lo invoca la identidad de la suscripcion push.
resource "google_cloud_run_v2_service_iam_member" "push_invoca_worker" {
  name     = google_cloud_run_v2_service.servicio["worker"].name
  location = var.region
  role     = "roles/run.invoker"
  member   = "serviceAccount:${local.email.push}"
}
