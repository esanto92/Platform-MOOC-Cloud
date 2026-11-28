# Mensajeria. Dos topics:
#
#   mooc-tasks  -> suscripcion push mooc-tasks-push -> mooc-worker
#                  (scan, transcode, email)
#   mooc-badges -> disparador de Eventarc            -> Cloud Function mooc-badge
#                  (emision de insignias, Entrega 5)
#
# La suscripcion de mooc-badges la crea y administra Eventarc al crear el
# disparador de la funcion (funcion.tf); no se declara aqui.

resource "google_pubsub_topic" "tareas" {
  name       = var.topic_tareas
  depends_on = [google_project_service.apis]
}

resource "google_pubsub_topic" "insignias" {
  name       = var.topic_insignias
  depends_on = [google_project_service.apis]
}

# ------------------------------------------------------------ publicadores
#   - API: publica el trabajo inicial en ambos topics.
#   - worker: publica derivados (scan -> transcode) y reenvia a mooc-badges las
#     insignias que aun lleguen por mooc-tasks (mensajes previos al cambio).
#   - funcion: publica el correo de felicitacion en mooc-tasks.

locals {
  publicadores = {
    "tareas/api"       = { topic = "tareas", cuenta = "api" }
    "tareas/worker"    = { topic = "tareas", cuenta = "worker" }
    "tareas/funcion"   = { topic = "tareas", cuenta = "funcion" }
    "insignias/api"    = { topic = "insignias", cuenta = "api" }
    "insignias/worker" = { topic = "insignias", cuenta = "worker" }
  }
  topics = {
    tareas    = google_pubsub_topic.tareas.name
    insignias = google_pubsub_topic.insignias.name
  }
}

resource "google_pubsub_topic_iam_member" "publicador" {
  for_each = local.publicadores

  topic  = local.topics[each.value.topic]
  role   = "roles/pubsub.publisher"
  member = "serviceAccount:${local.email[each.value.cuenta]}"
}

# ------------------------------------------------- suscripcion del worker

resource "google_pubsub_subscription" "tareas_push" {
  name  = var.suscripcion_tareas
  topic = google_pubsub_topic.tareas.id

  # Una tarea puede durar hasta el timeout del worker. Debe ser menor que el
  # lease de transcodificacion (20 min, internal/tasks/transcode.go).
  ack_deadline_seconds       = var.ack_deadline_segundos
  message_retention_duration = "604800s" # 7 dias

  push_config {
    push_endpoint = "${local.url_worker}/pubsub/push"
    oidc_token {
      service_account_email = local.email.push
      # Lo que el worker exige al validar el token (PUBSUB_PUSH_AUDIENCE).
      audience = local.url_worker
    }
  }

  # Antes la reentrega era inmediata. Con backoff, un fallo transitorio
  # (Cloud SQL ocupado) no se convierte en una rafaga de reintentos.
  retry_policy {
    minimum_backoff = "10s"
    maximum_backoff = "600s"
  }

  # Sin esto, Pub/Sub borra la suscripcion tras 31 dias sin actividad.
  expiration_policy {
    ttl = ""
  }

  depends_on = [google_cloud_run_v2_service_iam_member.push_invoca_worker]
}
