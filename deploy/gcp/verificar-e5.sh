#!/usr/bin/env bash
# =====================================================================
# Verificacion de la Entrega 5: una tarea real procesada desde Pub/Sub hasta
# la Cloud Function de insignias, y su resultado.
#
# Uso:
#   export PROJECT=dsc-uniandes-20262
#   ./deploy/gcp/verificar-e5.sh estado                 # funcion, disparador, topics (solo lectura)
#   ./deploy/gcp/verificar-e5.sh emitir <inscripcion>   # publica badge:issue y muestra el resultado
#   ./deploy/gcp/verificar-e5.sh duplicar <inscripcion> # republica el MISMO mensaje: no debe duplicar
#   ./deploy/gcp/verificar-e5.sh logs                   # ultimas lineas de la funcion
#
# <inscripcion> es el id de una inscripcion APROBADA. Para obtener una: un
# estudiante completa un curso en el frontend; o, con acceso a la base,
#   SELECT e.id FROM enrollments e LEFT JOIN badges b
#     ON b.enrollment_id = e.id AND b.revoked_at IS NULL
#   WHERE e.state = 'approved' AND b.id IS NULL;
# El flujo normal (aprobar desde la aplicacion) publica exactamente el mismo
# mensaje; este script solo lo hace a mano para la demostracion.
#
# Solo lee el estado de GCP, salvo 'emitir' y 'duplicar', que publican un
# mensaje en el topic de insignias.
# =====================================================================
set -euo pipefail

PROJECT="${PROJECT:?exporta PROJECT con el id del proyecto}"
REGION="${REGION:-us-central1}"
FUNCION="${FUNCION:-mooc-badge}"
TOPIC="${TOPIC:-mooc-badges}"
ESPERA="${ESPERA:-25}"

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

url_api() { gcloud run services describe mooc-api --project="$PROJECT" --region="$REGION" --format='value(status.url)'; }

logs() {
  # Los logs de una funcion de 2a generacion son los de su servicio de Cloud Run.
  gcloud logging read \
    "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"$FUNCION\" AND textPayload:\"insignia\"" \
    --project="$PROJECT" --freshness="${1:-15m}" --limit="${2:-20}" --order=desc \
    --format='value(timestamp,textPayload)'
}

publicar() {
  local inscripcion="$1"
  gcloud pubsub topics publish "$TOPIC" --project="$PROJECT" \
    --message="{\"enrollment_id\":\"$inscripcion\"}" \
    --attribute="task=badge:issue,jobKey=badge:$inscripcion" \
    --format='value(messageIds)'
}

paso_estado() {
  say "Cloud Function $FUNCION"
  gcloud functions describe "$FUNCION" --project="$PROJECT" --region="$REGION" --format="yaml(
    name, state, environment, updateTime,
    buildConfig.runtime, buildConfig.entryPoint,
    serviceConfig.availableMemory, serviceConfig.maxInstanceCount,
    serviceConfig.serviceAccountEmail, serviceConfig.ingressSettings,
    eventTrigger.eventType, eventTrigger.pubsubTopic, eventTrigger.retryPolicy,
    eventTrigger.serviceAccountEmail, eventTrigger.trigger)"
  say "Topics y suscripciones"
  gcloud pubsub topics list --project="$PROJECT" --format='value(name)'
  gcloud pubsub subscriptions list --project="$PROJECT" \
    --format='table(name.basename(),topic.basename(),pushConfig.pushEndpoint)'
  say "Recursos etiquetados por Terraform (Cloud Run)"
  gcloud run services list --project="$PROJECT" --region="$REGION" \
    --filter='metadata.labels.gestionado-por=terraform' \
    --format='table(metadata.name,metadata.labels.version,status.url)'
}

paso_emitir() {
  local inscripcion="${1:?falta el id de la inscripcion}" codigo api
  say "Publicando badge:issue en $TOPIC (inscripcion $inscripcion)"
  echo "messageId: $(publicar "$inscripcion")"
  say "Esperando ${ESPERA}s a que Eventarc entregue el evento a la funcion"
  sleep "$ESPERA"
  logs 10m 10 | grep -- "$inscripcion" || echo "(aun sin lineas: vuelve a mirar con '$0 logs')"

  codigo="$(logs 10m 20 | grep -- "inscripcion=$inscripcion" | sed -n 's/.*codigo=\([a-z0-9]*\).*/\1/p' | head -n1)"
  if [ -n "$codigo" ]; then
    api="$(url_api)"
    say "Resultado: verificacion publica de la insignia"
    echo "GET $api/api/v1/public/badges/$codigo"
    curl -fsS "$api/api/v1/public/badges/$codigo"; echo
  fi
}

paso_duplicar() {
  local inscripcion="${1:?falta el id de la inscripcion}"
  say "Republicando el MISMO mensaje (simula una reentrega de Pub/Sub)"
  echo "messageId: $(publicar "$inscripcion")"
  sleep "$ESPERA"
  logs 10m 10 | grep -- "$inscripcion" || true
  echo
  echo "Esperado: la segunda entrega no crea otra insignia ('ya fue procesado')."
  gcloud logging read \
    "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"$FUNCION\" AND textPayload:\"ya fue procesado\"" \
    --project="$PROJECT" --freshness=10m --limit=5 --format='value(timestamp,textPayload)'
}

[ "$#" -gt 0 ] || { sed -n '2,24p' "$0"; exit 1; }
case "$1" in
  estado) paso_estado ;;
  emitir) paso_emitir "${2:-}" ;;
  duplicar) paso_duplicar "${2:-}" ;;
  logs) logs 30m 30 ;;
  *) echo "Paso desconocido: $1" >&2; sed -n '2,24p' "$0"; exit 1 ;;
esac
