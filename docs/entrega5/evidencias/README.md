# Evidencias de la Entrega 5

**Video de sustentación:** [MOOC Platform - Entrega 5](https://uniandes-my.sharepoint.com/:v:/g/personal/bi_herrera_uniandes_edu_co/IQCYxJIpmv0KRLPW1TNv82iJATlTACoXl-IEBr6N7N_m2Pc?e=SJyWF9)
(explicación de la migración, despliegue y actualización con Terraform, y una
tarea real desde Pub/Sub hasta la función).

Salidas reales del despliegue del 28-11-2026 en el proyecto
`dsc-uniandes-20262`. Los identificadores de acceso HMAC se reemplazaron por
`GOOG1E…`; ningún archivo contiene valores de secretos (Terraform los marca
`(sensitive value)` y los servicios solo los referencian por nombre).

## Despliegue con Terraform (`terraform/`)

| Archivo | Qué muestra |
| --- | --- |
| `01-plan-inicial.txt` | Primer `plan` sobre la Entrega 4: **14 a importar, 53 a crear, 13 a cambiar, 0 a destruir** |
| `02-apply-inicial.txt` | Primer `apply`. Adoptó y actualizó los recursos existentes y creó los nuevos. Dos errores, documentados abajo |
| `03-apply-funcion-intento1.txt` | La construcción de la función falló por un permiso de la cuenta de construcción |
| `04-apply-funcion-intento2.txt` | Falló por la ruta del módulo Go (sin punto) |
| `05-plan-funcion.txt`, `06-apply-funcion.txt` | Con ambas correcciones: **la función queda desplegada** |
| `07-plan-actualizacion.txt`, `08-apply-actualizacion.txt` | **Actualización** con Terraform: nueva versión de imagen de `mooc-api` y `mooc-worker` (`0 to add, 2 to change, 0 to destroy`) |
| `09-terraform-output.txt` | URLs, función, topics y disparador de Eventarc |
| `10-terraform-state-list.txt` | Los 69 recursos que gestiona Terraform |
| `11-plan-sin-cambios.txt` | `plan` final: **sin diferencias** entre el código y la infraestructura real |
| `12-estado-gcp.txt` | `verificar-e5.sh estado`: función `ACTIVE` (Go 1.24, 256 MiB, ingreso interno, `RETRY_POLICY_RETRY`), disparador, topics, suscripciones y revisiones de Cloud Run |

### Problemas encontrados y cómo se resolvieron

| Problema | Causa | Solución (queda en el código) |
| --- | --- | --- |
| La revisión nueva de `mooc-api` no arrancó (`02-apply-inicial.txt`) | `infra-server` (Redis) estaba apagada; la API no arranca sin Redis | Se encendió la VM (prerrequisito documentado en el README de Terraform). El tráfico siguió en la revisión anterior: sin caída |
| `Caller does not have required permission to use project` al crear el disparador | Las APIs de Eventarc y Cloud Functions se habilitaron en el mismo `apply`, segundos antes | Propagación: el segundo intento ya no lo mostró |
| `Access to bucket gcf-v2-sources-… denied` | Cloud Functions copia el código a su propio bucket, que crea al desplegar la primera función | `roles/storage.objectViewer` de proyecto **con condición** limitada a los dos buckets de código (`funcion.tf`) |
| `the module path ... must contain a dot` | El buildpack de Go exige un punto en la ruta del módulo | Módulo renombrado a `mooc-platform.local` (solo cambian los imports) |
| `Failed to save state` en la actualización | Corte de red local al subir el estado | `terraform state push errored.tfstate`; el `plan` posterior confirma que no quedó deriva |

## Tarea procesada por la función (`funcion/`)

| Archivo | Qué muestra |
| --- | --- |
| `01-camino-pubsub-funcion-cloudsql.txt` | Un mensaje publicado en `mooc-badges` llega por Eventarc a la función (arranque en frío), que se conecta a Cloud SQL por la VPC, consulta la inscripción y, como no existe, **confirma sin reintentar** (respuesta `200`) |
| `02-flujo-real.txt` | Flujo completo: un estudiante aprueba un curso en la API desplegada, la API publica `badge:issue`, la función emite la insignia (fila, SVG en el bucket, correo) y la verificación pública la muestra. Se genera con `./deploy/gcp/verificar-e5.sh aprobar` |
| `03-reentrega-sin-duplicar.txt` | El mismo mensaje se publica de nuevo: la función lo detecta en `processed_jobs` y no crea otra insignia. Se genera con `./deploy/gcp/verificar-e5.sh duplicar <inscripcion>` |
