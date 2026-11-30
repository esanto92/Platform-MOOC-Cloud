# Recursos existentes: los creo deploy/gcp/cloudrun.sh en la Entrega 4.
# Terraform los ADOPTA en el primer apply (bloques import, Terraform >= 1.5) en
# vez de recrearlos, asi que se conservan las URLs, los mensajes pendientes y
# los valores de los secretos. Despues del primer apply estos bloques no hacen
# nada; se dejan para que un despliegue sobre un estado vacio vuelva a
# adoptarlos.
#
# En un proyecto NUEVO, donde estos recursos no existen, hay que borrar este
# archivo antes de 'terraform plan' (ver README): Terraform los creara.

# ------------------------------------------------------- cuentas de servicio

import {
  for_each = toset(["api", "worker", "web", "push"])
  to       = google_service_account.sa[each.key]
  id       = "projects/${var.project_id}/serviceAccounts/${local.cuentas[each.key].id}@${var.project_id}.iam.gserviceaccount.com"
}

# ---------------------------------------------------------------- secretos

import {
  for_each = local.secretos
  to       = google_secret_manager_secret.s[each.key]
  id       = "projects/${var.project_id}/secrets/${each.key}"
}

# ----------------------------------------------------------------- Pub/Sub

import {
  to = google_pubsub_topic.tareas
  id = "projects/${var.project_id}/topics/${var.topic_tareas}"
}

import {
  to = google_pubsub_subscription.tareas_push
  id = "projects/${var.project_id}/subscriptions/${var.suscripcion_tareas}"
}

# --------------------------------------------------------------- Cloud Run

import {
  for_each = local.servicios
  to       = google_cloud_run_v2_service.servicio[each.key]
  id       = "projects/${var.project_id}/locations/${var.region}/services/${each.value.nombre}"
}
