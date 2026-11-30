output "url_web" {
  description = "Frontend (BFF)."
  value       = google_cloud_run_v2_service.servicio["web"].uri
}

output "url_api" {
  description = "API publica (estado en /readyz)."
  value       = google_cloud_run_v2_service.servicio["api"].uri
}

output "url_worker" {
  description = "Worker (solo ingreso interno)."
  value       = google_cloud_run_v2_service.servicio["worker"].uri
}

output "funcion" {
  description = "Cloud Function de insignias y el servicio de Cloud Run que la ejecuta."
  value = {
    nombre   = google_cloudfunctions2_function.insignia.name
    servicio = google_cloudfunctions2_function.insignia.service_config[0].service
    estado   = google_cloudfunctions2_function.insignia.state
    codigo   = google_storage_bucket_object.funcion.name
  }
}

output "pubsub" {
  description = "Topics y suscripciones."
  value = {
    topic_tareas        = google_pubsub_topic.tareas.name
    suscripcion_worker  = google_pubsub_subscription.tareas_push.name
    topic_insignias     = google_pubsub_topic.insignias.name
    disparador_eventarc = google_cloudfunctions2_function.insignia.event_trigger[0].trigger
  }
}
