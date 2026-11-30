# Entrega 5 - Funciones serverless e infraestructura como código

ISIS4426 - Desarrollo de Soluciones Cloud · Universidad de los Andes · 2026-20

Este documento analiza qué partes de la plataforma MOOC ya son serverless y
cuáles podrían serlo, describe la tarea migrada a una **Cloud Function de
segunda generación** (Cloud Run functions) activada por **Cloud Pub/Sub**, y
resume el despliegue automatizado con **Terraform**. Parte de la arquitectura
de la Entrega 4 ([`../entrega4/arquitectura.md`](../entrega4/arquitectura.md));
la arquitectura lógica sigue en
[`../entrega1/ARQUITECTURA.md`](../entrega1/ARQUITECTURA.md).

Las instrucciones reproducibles de despliegue están en
[`../../deploy/terraform/README.md`](../../deploy/terraform/README.md), las
evidencias en [`evidencias/`](evidencias/README.md) y el video de sustentación
en [MOOC Platform - Entrega 5](https://uniandes-my.sharepoint.com/:v:/g/personal/bi_herrera_uniandes_edu_co/IQCYxJIpmv0KRLPW1TNv82iJATlTACoXl-IEBr6N7N_m2Pc?e=SJyWF9).

## 1. Cambios frente a la Entrega 4

| Componente | Entrega 4 | Entrega 5 |
| --- | --- | --- |
| Emisión de insignias (`badge:issue`) | La ejecuta `mooc-worker` (2 vCPU, 4 GiB, imagen con ffmpeg) | La ejecuta la Cloud Function **`mooc-badge`** (256 MiB), activada por Eventarc desde el topic **`mooc-badges`** |
| Topics de Pub/Sub | Uno: `mooc-tasks` | Dos: `mooc-tasks` (scan, transcode, correo → worker) y `mooc-badges` (insignias → función) |
| Worker | Ejecuta las cuatro tareas | Ejecuta scan, transcode y correo. Si le llega una insignia vieja por `mooc-tasks`, la **reenvía** a `mooc-badges` sin ejecutarla |
| Reintentos de la suscripción del worker | Reentrega inmediata | Backoff exponencial de 10 s a 600 s; la suscripción ya no caduca por inactividad |
| Despliegue | Scripts `gcloud` (`deploy/gcp/cloudrun.sh`) | **Terraform** (`deploy/terraform/`): Cloud Run, Pub/Sub, función, cuentas de servicio, permisos y referencias a secretos |
| Estado del despliegue | No había (lo que existiera en GCP) | Estado de Terraform en un bucket privado con versionado (`backend gcs`) |

**Cambios en el código** (sin tocar las reglas de negocio):

- `internal/funcion/` y `funcion_insignia.go`: la función. Reutiliza el mismo
  handler que ejecutaba el worker (`tasks.HandleIssueBadge`), así que el
  resultado es idéntico.
- `internal/queue/pubsub.go`: el publicador envía `badge:issue` al topic de
  insignias cuando `PUBSUB_BADGE_TOPIC` está definido.
- `internal/tasks/badge.go`: la emisión ahora se **reanuda** si un intento
  anterior se cortó a mitad (sección 5) y el correo tiene su propia llave de
  idempotencia.
- `internal/tasks/tasks.go`: con `PUBSUB_BADGE_TOPIC` definido, el worker
  reemplaza la emisión por el reenvío (`ForwardBadge`).

En local (`QUEUE_BACKEND=asynq`) nada cambia: el worker sigue emitiendo las
insignias con el mismo handler.

## 2. Análisis de oportunidades serverless

### 2.1 Lo que ya es serverless

| Componente | Servicio | Por qué cuenta como serverless |
| --- | --- | --- |
| Frontend, API y worker | Cloud Run | Sin servidores que administrar, escala de 0 a 3 instancias por solicitudes, cobro por uso |
| Cola de tareas | Cloud Pub/Sub | Totalmente administrado, sin capacidad que reservar, entrega push a Cloud Run |
| Archivos de los cursos | Cloud Storage | Almacenamiento de objetos administrado; las subidas y descargas van directas con URLs prefirmadas |
| Secretos | Secret Manager | Administrado; Cloud Run y la función los leen por referencia |
| Imágenes | Artifact Registry (+ Cloud Build) | Administrado; Cloud Build construye las imágenes y la función sin máquinas propias |
| **Emisión de insignias** (nuevo) | **Cloud Run functions + Eventarc** | Ver sección 3 |

### 2.2 Lo que no es serverless

| Componente | Servicio actual | Por qué no |
| --- | --- | --- |
| Base de datos | Cloud SQL (PostgreSQL) | Administrado, pero es una instancia aprovisionada: se paga encendida y no escala a cero |
| Redis (sesiones, límite de tasa, `Idempotency-Key`) | VM `infra-server` | Máquina virtual propia, punto único de falla |
| Correo | Mailpit en `infra-server` | Servidor SMTP de pruebas en la misma VM |
| Mantenimiento periódico (reaper) | Solo en modo asynq | En Cloud Run no hay quién lo agende (deuda técnica de la Entrega 4) |

### 2.3 Oportunidades identificadas

Solo la primera fila se implementó; las demás quedan documentadas, como pide
el enunciado.

| # | Componente / tarea | Servicio propuesto | Beneficio | Limitaciones |
| --- | --- | --- | --- | --- |
| 1 | **Emisión de insignias** (`badge:issue`) | **Cloud Run functions (2.ª gen.) + Pub/Sub vía Eventarc** — **implementada** | Tarea corta (< 1 s) que hoy despierta un contenedor de 4 GiB con ffmpeg; la función usa 256 MiB, escala a cero y tiene permisos propios (solo `badges/` del bucket) | Arranque en frío de la función; Eventarc reintenta durante 24 h y después descarta el mensaje (no hay dead-letter) |
| 2 | Envío de correo (`email:send`) | Cloud Run functions + Pub/Sub, con un proveedor de correo por API (SendGrid, Mailgun) en vez de Mailpit | Saca el SMTP de `infra-server`; tarea muy corta, ideal para una función | La tarea no tiene idempotencia (un reintento reenvía el correo); exige un proveedor externo y su secreto; con Mailpit seguiría necesitando la VPC |
| 3 | Escaneo de archivos (`media:scan`) | Cloud Run functions activada por el evento `object.finalized` de Cloud Storage (Eventarc) | La API ya no tendría que publicar la tarea: el escaneo empieza cuando el objeto existe | Archivos de hasta 2 GiB: memoria y tiempo de la función (máximo 9 min para funciones por eventos); un ClamAV real no cabe cómodamente en una función |
| 4 | Transcodificación HLS (`media:transcode`) | Cloud Run jobs o la **Transcoder API** | Sin el límite de 600 s del ackDeadline; el job dura lo que dure el video; la Transcoder API elimina ffmpeg del código | Cloud Run jobs no se activa directamente desde Pub/Sub (requiere Workflows o una función que lo lance); la Transcoder API tiene costo por minuto de video |
| 5 | Mantenimiento periódico (reaper) | **Cloud Scheduler** → función o Cloud Run job | Cierra la deuda técnica de la Entrega 4 (cargas multipart vencidas, sesiones caducadas) | Un componente más que asegurar (identidad OIDC del scheduler) |
| 6 | Redis de sesiones y límite de tasa | Memorystore for Redis (administrado) o Firestore | Elimina el punto único de falla de `infra-server` | Memorystore no escala a cero y tiene costo fijo; Firestore obliga a reescribir el límite de tasa y la caché |
| 7 | Base de datos | Cloud SQL se mantiene (alternativa: AlloyDB / Firestore) | — | El modelo relacional (restricciones como `uniq_badge_alive`) es la garantía de varias reglas de negocio; un cambio de motor sería una reescritura |
| 8 | Archivos estáticos del frontend | Cloud Storage + Cloud CDN | Menos carga sobre `mooc-web` | El BFF de Next.js necesita un servidor para las rutas con sesión; solo aplica a los recursos estáticos |

## 3. Tarea migrada: emisión de insignias

### 3.1 Justificación de la elección

Se compararon las cuatro tareas del worker:

| Criterio | `badge:issue` | `email:send` | `media:scan` | `media:transcode` |
| --- | --- | --- | --- | --- |
| Duración | < 1 s | < 1 s | segundos a minutos | minutos a horas |
| Recursos | mínimos (SVG en memoria) | mínimos | archivo completo en memoria | 2 vCPU, ffmpeg, `/tmp` en memoria |
| Usa Cloud SQL y Cloud Storage (diagrama del enunciado) | **Sí, ambos** | No (solo SMTP) | Sí | Sí |
| Idempotencia existente | **Tres capas** (`processed_jobs`, índice único, estado de dominio) | Ninguna | `processed_jobs` + estado | Lease + estado |
| Cabe en una función | Sí | Sí | Con dificultad (2 GiB) | No (límite de 9 min) |

La **emisión de insignias** es la mejor candidata:

1. **Encaja en el modelo de función:** corta, sin binarios externos, sin
   archivos grandes. Hoy, para emitir una insignia, Cloud Run arranca una
   instancia del worker de 2 vCPU y 4 GiB (dimensionada para ffmpeg) con
   concurrencia 1. La función usa 256 MiB.
2. **Tráfico esporádico y en ráfagas:** las aprobaciones de curso llegan en
   picos (cierre de un curso) y pasan horas sin ninguna. Escalar a cero sin
   ocupar una de las 3 instancias del worker es el caso ideal.
3. **Corresponde al diagrama del enunciado:** lee y escribe Cloud SQL
   (`badges`, `processed_jobs`, `audit_log`) y escribe en Cloud Storage
   (`badges/<código>.svg`).
4. **Ya era idempotente**, que es lo que exige el criterio de "reintentos sin
   duplicados"; además se cerró un hueco que tenía (sección 5).
5. **Mínimo privilegio real:** el worker puede escribir y borrar en todo el
   bucket; la función solo puede escribir bajo `badges/` (condición de IAM).

### 3.2 Comportamiento conservado

La función llama al **mismo handler** que usaba el worker
(`tasks.HandleIssueBadge`), con las mismas consultas, el mismo SVG
(`internal/badge`), la misma auditoría (`badge.issued`) y el mismo correo. El
endpoint público de verificación (`GET /api/v1/public/badges/:code`) y la
vista del estudiante no cambian.

Una corrección de configuración: el enlace de verificación del correo se arma
con `PUBLIC_BASE_URL`. En el worker ese valor seguía apuntando al balanceador
de la Entrega 3 (`*.sslip.io`, ya apagado). La función y el worker ahora usan
la URL de `mooc-api`.

## 4. Arquitectura resultante

```mermaid
flowchart LR
    nav([Navegador]) -->|HTTPS| web[Cloud Run<br/>mooc-web]
    web -->|HTTPS| api[Cloud Run<br/>mooc-api]

    api -->|publica scan / transcode / email| t1[[Pub/Sub<br/>mooc-tasks]]
    api -->|publica badge:issue| t2[[Pub/Sub<br/>mooc-badges]]

    t1 -->|push OIDC<br/>mooc-tasks-push| worker[Cloud Run<br/>mooc-worker]
    t2 --> eva{{Eventarc<br/>trigger}}
    eva -->|CloudEvent<br/>identidad mooc-badge-trigger| fn[Cloud Function 2.ª gen.<br/>mooc-badge]

    fn -->|badges, processed_jobs, audit_log| sql[(Cloud SQL<br/>mooc-pg)]
    fn -->|badges/código.svg| gcs[(Cloud Storage)]
    fn -->|correo de felicitación| t1

    worker -. reenvía insignias viejas .-> t2
    worker --> sql
    worker --> gcs
    api --> sql

    tf[/Terraform/] -. gestiona .-> web & api & worker & t1 & t2 & fn
```

El diagrama fuente está en [`diagramas/arquitectura.mmd`](diagramas/arquitectura.mmd).

Flujo de una insignia:

1. Un estudiante aprueba un curso; la API publica `badge:issue` con
   `{"enrollment_id": ...}` en **`mooc-badges`** (atributos `task` y `jobKey`).
2. El disparador de Eventarc (creado por Terraform junto con la función) tiene
   su propia suscripción push sobre el topic y entrega el mensaje como un
   CloudEvent `google.cloud.pubsub.topic.v1.messagePublished`, firmado con la
   identidad `mooc-badge-trigger`, la única con `roles/run.invoker` sobre la
   función.
3. La función (`EmitirInsignia`) decodifica el mensaje y ejecuta el handler:
   fila en `badges`, SVG en el bucket, `image_key`, auditoría y correo
   publicado en `mooc-tasks` (lo envía el worker).
4. Devuelve `nil` (confirmación) o un error (Pub/Sub reentrega con backoff).

### 4.1 Cómo deja el worker de ejecutar la tarea

- La API publica las insignias en `mooc-badges`, así que el worker **no las
  recibe** por su suscripción.
- Los mensajes `badge:issue` que quedaron en `mooc-tasks` antes del cambio
  (o que publique una versión vieja de la API durante el despliegue) los
  recibe el worker y los **reenvía** a `mooc-badges` (`ForwardBadge`) sin
  tocar la base ni el bucket. No se pierde ninguno y no se ejecutan dos veces.
- La función nunca reenvía: ignora `PUBSUB_BADGE_TOPIC` y llama al handler
  directamente, sin pasar por el enrutamiento que usa el worker, para que no
  se forme un bucle.

## 5. Reintentos sin duplicados

La función se configura con `retry_policy = RETRY_POLICY_RETRY`: si devuelve
un error, Pub/Sub reentrega el mensaje con backoff exponencial (hasta 24 h).
Además, Pub/Sub garantiza entrega **al menos una vez**, así que un mismo
mensaje puede llegar dos veces aunque no haya fallos.

| Escenario | Qué pasa | Efecto |
| --- | --- | --- |
| El mismo mensaje llega dos veces | `processed_jobs` tiene `badge:<inscripción>` | La segunda entrega se confirma sin hacer nada |
| Dos entregas simultáneas en dos instancias | Ambas intentan el `INSERT`; el índice único `uniq_badge_alive` rechaza la segunda | Una sola insignia |
| Falla la subida del SVG después del `INSERT` | Error → reintento. El `INSERT` choca con el índice, se toma la insignia viva y, como `image_key` sigue vacío, se sube la imagen | **Antes de esta entrega la imagen nunca se escribía**: el reintento veía el choque y terminaba. Ahora se reanuda |
| Falla la publicación del correo | Error → reintento (antes el error se ignoraba y el correo se perdía) | La insignia y la imagen no se repiten; el correo se publica una vez (llave `badge-email:<inscripción>`) |
| La inscripción ya no está aprobada | Se registra `skipped` en `processed_jobs` | No se emite |
| Payload corrupto o inscripción inexistente | Error "no reintentar" → la función confirma | Sin reentrega en bucle |
| Cloud SQL no disponible al iniciar | La función no guarda dependencias rotas; devuelve error | Pub/Sub reintenta; la siguiente invocación vuelve a conectar |

Queda una ventana mínima de "al menos una vez" en el correo: si la instancia
muere justo entre publicar el correo y registrarlo en `processed_jobs`, el
reintento lo vuelve a publicar. Es el límite de cualquier efecto externo sin
transacción común con la base.

## 6. Infraestructura como código

Terraform (`deploy/terraform/`) gestiona todo lo que exige el enunciado:

| Exigencia | Recursos de Terraform |
| --- | --- |
| Servicios de Cloud Run, imágenes, configuración y escalamiento | `google_cloud_run_v2_service.servicio["web"\|"api"\|"worker"]`: imagen (`version_*`), variables, secretos por referencia, CPU, memoria, concurrencia, timeout, mínimo y máximo de instancias, Direct VPC egress, ingreso |
| Topics, suscripciones e integración con sus consumidores | `google_pubsub_topic.tareas` / `.insignias`, `google_pubsub_subscription.tareas_push` (push OIDC al worker), disparador de Eventarc de la función |
| La función, su código y el disparador | `data.archive_file.funcion` (zip del módulo Go), `google_storage_bucket_object.funcion` (nombre con el hash: un cambio de código redespliega), `google_cloudfunctions2_function.insignia` con `event_trigger` |
| Cuentas de servicio, permisos, secretos y dependencias | 7 cuentas de servicio, roles de proyecto, permisos sobre el bucket, los topics, los secretos y los servicios; contenedores de secretos y llave HMAC de la función; APIs del proyecto |

Detalles de configuración y acceso:

- **Parametrización:** proyecto, región, red, bucket, versiones de imagen,
  recursos y escalamiento de cada servicio y de la función son variables
  (`variables.tf`); los valores del entorno van en `terraform.tfvars`, que no
  se versiona.
- **Permisos mínimos:** una cuenta por componente. La función solo escribe
  bajo `badges/`, solo lee `mooc-run-database-url` y su propia llave HMAC, y
  solo publica en `mooc-tasks`. El disparador solo puede invocar la función.
  La cuenta de construcción solo lee el bucket de fuentes.
- **Secretos:** Terraform gestiona el contenedor de cada secreto y quién lo
  lee; los valores se cargan con `gcloud` y no pasan por el repositorio ni por
  el estado. La excepción es la llave HMAC de la función, que crea Terraform:
  su secreto queda en el estado, que por eso vive en un bucket privado con
  versionado y acceso uniforme.
- **Recursos existentes:** los servicios, el topic, la suscripción, las
  cuentas y los secretos de la Entrega 4 se **adoptan** con bloques `import`
  (`imports.tf`) en vez de recrearse: se conservan las URLs y los mensajes
  pendientes. La red, Cloud SQL, el bucket de medios, `infra-server` y el
  repositorio de Artifact Registry son de entregas anteriores y se usan como
  dependencias (no los gestiona este módulo).

## 7. Evidencias

Las evidencias del despliegue con Terraform y de una insignia procesada
desde Pub/Sub hasta la función están en [`evidencias/`](evidencias/), con
el índice y los problemas encontrados durante el despliegue en
[`evidencias/README.md`](evidencias/README.md).

Estado al 28-11-2026: Terraform gestiona 69 recursos; la función
`mooc-badge` está `ACTIVE`; `mooc-api` y `mooc-worker` corren la imagen
`b4e5714` desplegada con Terraform; el `plan` final no muestra diferencias.

## 8. Archivos fuente

| Archivo | Contenido |
| --- | --- |
| `funcion_insignia.go` | Registro del punto de entrada `EmitirInsignia` (el buildpack de Go exige el paquete en la raíz) |
| `internal/funcion/insignia.go` | La función: decodifica el CloudEvent, ejecuta el handler, decide confirmar o reintentar |
| `internal/tasks/badge.go` | Emisión de la insignia con reanudación; reenvío del worker (`ForwardBadge`) |
| `internal/queue/pubsub.go` | Publicador con topic propio para las insignias |
| `deploy/terraform/` | Terraform y [`README.md`](../../deploy/terraform/README.md) con el despliegue paso a paso |
| `deploy/gcp/verificar-e5.sh` | Publica una insignia real en `mooc-badges` y muestra el resultado en los logs de la función |
