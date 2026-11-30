#!/usr/bin/env bash
# =====================================================================
# Verificacion de la Entrega 5: una tarea real procesada desde Pub/Sub hasta
# la Cloud Function de insignias, y su resultado.
#
# Uso:
#   export PROJECT=dsc-uniandes-20262
#   ./deploy/gcp/verificar-e5.sh estado                 # funcion, disparador, topics (solo lectura)
#   ./deploy/gcp/verificar-e5.sh aprobar                # FLUJO REAL: un estudiante aprueba un curso,
#                                                       # la API publica la tarea y la funcion emite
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
# 'aprobar' crea datos de prueba en la plataforma (un profesor, un curso
# publicado y un estudiante, con correos *@mooc.local) usando la contrasena
# del administrador, que lee de Secret Manager sin mostrarla. Imprime el id
# de la inscripcion para usarlo despues con 'duplicar'.
#
# 'estado' y 'logs' solo leen; 'emitir' y 'duplicar' publican un mensaje en
# el topic de insignias. Requiere curl y jq.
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
    --format='table(metadata.name,spec.template.metadata.labels.version,status.latestReadyRevisionName,status.url)'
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

# json_post <url> <token> <cuerpo>: POST autenticado que devuelve el JSON.
json_post() {
  curl -sS -X POST "$1" -H "Authorization: Bearer $2" -H 'Content-Type: application/json' -d "$3"
}

login() {
  curl -sS -X POST "$API/auth/login" -H 'Content-Type: application/json' \
    -d "{\"email\":\"$1\",\"password\":\"$2\"}" | jq -r '.access_token // empty'
}

paso_aprobar() {
  local stamp admin_pass admin prof_email prof est_email est curso slug version modulo unidad
  local quiz inscripcion outline texto quiz_est intento q o resultado
  API="$(url_api)/api/v1"
  stamp="$(date +%s)"

  say "1. Login del administrador ($API)"
  admin_pass="$(gcloud secrets versions access latest --secret=mooc-run-admin-password --project="$PROJECT")"
  admin="$(login "${ADMIN_EMAIL:-admin@mooc.local}" "$admin_pass")"
  unset admin_pass
  [ -n "$admin" ] || { echo "No se pudo iniciar sesion como administrador" >&2; exit 1; }

  say "2. El administrador crea un profesor y un estudiante (quedan verificados)"
  prof_email="profe-e5-$stamp@mooc.local"; est_email="estudiante-e5-$stamp@mooc.local"
  json_post "$API/admin/users" "$admin" \
    "{\"email\":\"$prof_email\",\"full_name\":\"Profesora Entrega 5\",\"password\":\"Profesor2026\",\"role\":\"teacher\"}" | jq -c '{id,email,role}'
  json_post "$API/admin/users" "$admin" \
    "{\"email\":\"$est_email\",\"full_name\":\"Estudiante Entrega 5\",\"password\":\"Estudiante2026\",\"role\":\"student\"}" | jq -c '{id,email,role}'
  prof="$(login "$prof_email" Profesor2026)"; est="$(login "$est_email" Estudiante2026)"

  say "3. El profesor arma y publica un curso con un quiz"
  curso="$(json_post "$API/courses" "$prof" \
    "{\"title\":\"Serverless $stamp\",\"summary\":\"Curso de la Entrega 5\",\"category\":\"cloud\",\"level\":\"beginner\"}")"
  slug="$(echo "$curso" | jq -r .slug)"; version="$(echo "$curso" | jq -r .draft_version.id)"
  modulo="$(json_post "$API/versions/$version/modules" "$prof" '{"title":"Modulo 1"}' | jq -r .id)"
  unidad="$(json_post "$API/modules/$modulo/units" "$prof" '{"title":"Unidad 1"}' | jq -r .id)"
  json_post "$API/units/$unidad/resources" "$prof" \
    '{"type":"rich_text","title":"Lectura","content_md":"# Funciones\n\nContenido.","required":true}' >/dev/null
  quiz="$(json_post "$API/units/$unidad/resources" "$prof" '{"type":"quiz","title":"Quiz","required":true}' | jq -r .quiz_id)"
  json_post "$API/quizzes/$quiz/questions" "$prof" \
    '{"prompt":"Que activa la funcion de insignias?","options":[{"text":"Un mensaje de Pub/Sub","is_correct":true},{"text":"Un cron","is_correct":false}]}' >/dev/null
  json_post "$API/versions/$version/publish" "$prof" '{}' | jq -c '{message,version_id}'
  echo "curso: $slug"

  say "4. El estudiante se inscribe, completa la lectura y aprueba el quiz"
  inscripcion="$(json_post "$API/enrollments" "$est" "{\"slug\":\"$slug\"}" | jq -r .id)"
  outline="$(curl -sS "$API/enrollments/$inscripcion/outline" -H "Authorization: Bearer $est")"
  texto="$(echo "$outline" | jq -r '.modules[0].units[0].resources[] | select(.type=="rich_text") | .stable_id')"
  quiz_est="$(echo "$outline" | jq -r '.modules[0].units[0].resources[] | select(.type=="quiz") | .quiz_id')"
  # Una lectura exige 15 s de permanencia (progress.MinDwellSeconds): el
  # latido con delta_secs acredita ese tiempo antes del 'complete'.
  for ev in open heartbeat complete; do
    json_post "$API/progress/events" "$est" \
      "{\"enrollment_id\":\"$inscripcion\",\"resource_stable_id\":\"$texto\",\"event_type\":\"$ev\",\"delta_secs\":30}" >/dev/null
  done
  intento="$(json_post "$API/quizzes/$quiz_est/attempts" "$est" '{}')"
  q="$(echo "$intento" | jq -r '.questions[0].stable_id')"
  o="$(echo "$intento" | jq -r '.questions[0].options[] | select(.text=="Un mensaje de Pub/Sub") | .stable_id')"
  resultado="$(curl -sS -X POST "$API/attempts/$(echo "$intento" | jq -r .id)/submit" \
    -H "Authorization: Bearer $est" -H 'Content-Type: application/json' -H "Idempotency-Key: e5-$stamp" \
    -d "{\"answers\":{\"$q\":[\"$o\"]}}")"
  echo "$resultado" | jq -c '{score,passed,progress}'
  # Sin aprobacion la API no publica badge:issue: no tiene sentido esperar a la funcion.
  if [ "$(echo "$resultado" | jq -r '.progress.state')" != "approved" ]; then
    echo "La inscripcion $inscripcion no quedo aprobada; la API no publico badge:issue." >&2
    exit 1
  fi
  echo "inscripcion aprobada: $inscripcion"
  echo "(la API publico badge:issue en $TOPIC; la ejecuta la Cloud Function)"

  say "5. Esperando ${ESPERA}s a que la funcion emita la insignia"
  sleep "$ESPERA"
  logs 10m 20 | grep -- "$inscripcion" || echo "(aun sin lineas: '$0 logs')"

  say "6. Resultado visto por el estudiante y verificacion publica"
  curl -sS "$API/badges" -H "Authorization: Bearer $est" | jq -c '.data'
  local codigo
  codigo="$(curl -sS "$API/badges" -H "Authorization: Bearer $est" | jq -r '.data[0].public_code // empty')"
  [ -n "$codigo" ] && curl -sS "$API/public/badges/$codigo" | jq -c .
  echo
  echo "Para probar una reentrega: $0 duplicar $inscripcion"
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

[ "$#" -gt 0 ] || { sed -n '2,29p' "$0"; exit 1; }
case "$1" in
  estado) paso_estado ;;
  aprobar) paso_aprobar ;;
  emitir) paso_emitir "${2:-}" ;;
  duplicar) paso_duplicar "${2:-}" ;;
  logs) logs 30m 30 ;;
  *) echo "Paso desconocido: $1" >&2; sed -n '2,29p' "$0"; exit 1 ;;
esac
