# Despliegue con Terraform (Entrega 5)

Terraform gestiona la arquitectura completa de la Entrega 5: los tres
servicios de Cloud Run, Pub/Sub, la Cloud Function de insignias y sus
cuentas de servicio, permisos y referencias a secretos. El análisis y la
arquitectura están en
[`docs/entrega5/arquitectura.md`](../../docs/entrega5/arquitectura.md).

Todo despliegue y toda actualización se hacen con `terraform init`,
`terraform plan` y `terraform apply`. No se configura a mano ningún recurso del
alcance.

## Qué gestiona y qué no

| Gestiona Terraform | Archivo |
| --- | --- |
| APIs del proyecto (Cloud Run, Functions, Eventarc, Build, Pub/Sub, Secret Manager, IAM, Artifact Registry) | `main.tf` |
| Cuentas de servicio `mooc-api`, `mooc-worker`, `mooc-web`, `mooc-pubsub-push`, `mooc-badge-fn`, `mooc-badge-trigger`, `mooc-fn-build` y sus permisos | `iam.tf` |
| Contenedores de los secretos `mooc-run-*`, quién puede leerlos, y la llave HMAC de la función | `secretos.tf`, `iam.tf` |
| Topics `mooc-tasks` y `mooc-badges`, suscripción push `mooc-tasks-push` | `pubsub.tf` |
| Servicios `mooc-web`, `mooc-api`, `mooc-worker`: imagen, variables, secretos, recursos, escalamiento, red, ingreso, invocadores | `cloudrun.tf` |
| Código de la función (zip del módulo Go), bucket de fuentes, función `mooc-badge` y su disparador de Eventarc | `funcion.tf` |
| Adopción de los recursos que ya creó la Entrega 4 | `imports.tf` |

**No gestiona** (son de entregas anteriores y se usan como dependencias): la
red `mooc-vpc` y la subred `mooc-run`, la instancia de Cloud SQL `mooc-pg`, el
bucket de medios, la VM `infra-server` (Redis y Mailpit), el repositorio de
Artifact Registry `mooc` y las reglas de firewall. Tampoco gestiona los
**valores** de los secretos (sí sus contenedores y permisos).

## Prerrequisitos

1. **Herramientas:** Terraform >= 1.6 y Google Cloud SDK (`gcloud`)
   autenticado con una cuenta con rol de propietario (o editor más
   administrador de IAM y de Secret Manager) en el proyecto:

   ```bash
   gcloud auth login
   gcloud auth application-default login   # credenciales que usa Terraform
   gcloud config set project dsc-uniandes-20262
   ```

2. **Infraestructura de entregas anteriores** (ver
   [`docs/entrega4/arquitectura.md`](../../docs/entrega4/arquitectura.md),
   sección 8): `mooc-vpc` con la subred `mooc-run` (`10.20.5.0/24`),
   Cloud SQL `mooc-pg` con IP privada, el bucket de medios, `infra-server`
   encendida, el repositorio de Artifact Registry `mooc` y las reglas de
   firewall (`./deploy/gcp/provision.sh`, `./deploy/gcp/cloudrun.sh red`).

   **`infra-server` debe estar encendida antes del `apply`**: la API no
   arranca sin Redis y la revisión nueva falla (el tráfico se queda en la
   anterior). Si se apagó para ahorrar costos:

   ```bash
   gcloud compute instances start infra-server --zone=us-central1-a
   ```

3. **Bucket para el estado de Terraform** (una sola vez). Privado, con acceso
   uniforme y versionado, porque el estado contiene la llave HMAC de la
   función:

   ```bash
   gcloud storage buckets create gs://dsc-uniandes-20262-tfstate \
     --location=us-central1 --uniform-bucket-level-access \
     --public-access-prevention
   gcloud storage buckets update gs://dsc-uniandes-20262-tfstate --versioning
   ```

4. **Valores de los secretos.** Si ya se desplegó la Entrega 4, existen. En
   un proyecto nuevo, después del primer `apply` (que crea los contenedores),
   se carga cada valor sin que pase por el repositorio:

   ```bash
   printf '%s' "$VALOR" | gcloud secrets versions add mooc-run-database-url --data-file=-
   # igual para mooc-run-redis-password, mooc-run-admin-password,
   # mooc-run-s3-secret-api y mooc-run-s3-secret-worker
   ```

## Preparación de imágenes y código

- **Imágenes de Cloud Run.** Terraform no construye las imágenes: despliega
  la etiqueta indicada en `version_api`, `version_web` y `version_worker`. Se
  construyen y publican con el script de la Entrega 3, que etiqueta con el sha
  del commit y exige un árbol limpio:

  ```bash
  export PROJECT=dsc-uniandes-20262
  CLOUD_BUILD=1 ./deploy/gcp/build.sh api worker web   # sin Docker local
  git rev-parse --short=7 HEAD                         # etiqueta a usar
  ```

- **Código de la función.** No requiere preparación: en cada `plan`,
  `archive_file` empaqueta el módulo Go (`go.mod`, `go.sum`,
  `funcion_insignia.go` e `internal/`) en `.build/funcion-insignia.zip`. El
  objeto se sube con el hash del zip en el nombre, así que solo un cambio real
  del código redespliega la función. Cloud Build la compila con el runtime
  `go124` y la cuenta `mooc-fn-build`.

## Despliegue

```bash
cd deploy/terraform
cp backend.hcl.example backend.hcl            # bucket y prefijo del estado
cp terraform.tfvars.example terraform.tfvars  # valores del entorno
# editar terraform.tfvars: versiones de imagen, IP de infra-server, ids HMAC

terraform init -backend-config=backend.hcl
terraform plan -out=tfplan
terraform apply tfplan
```

Las salidas muestran las URLs, la función y los topics:

```bash
terraform output
```

### Recursos existentes (primer apply sobre la Entrega 4)

Los recursos que creó `deploy/gcp/cloudrun.sh` (servicios de Cloud Run,
`mooc-tasks`, `mooc-tasks-push`, cuentas de servicio y secretos `mooc-run-*`)
se **adoptan** con los bloques `import` de `imports.tf`: el primer `plan` los
muestra como `will be imported` y los actualiza en el sitio, sin recrearlos.
Se conservan las URLs de los servicios, los mensajes pendientes de la
suscripción y los valores de los secretos.

- En el primer apply los servicios de Cloud Run despliegan una revisión nueva
  (nuevas variables, etiquetas y el `PUBLIC_BASE_URL` corregido del worker).
- La audiencia OIDC del push pasa a la URL determinística del worker
  (`https://mooc-worker-<número>.us-central1.run.app`); la suscripción y el
  worker cambian en el mismo apply. Un push que llegue entre ambos cambios
  recibe 401 y Pub/Sub lo reintenta.
- **En un proyecto nuevo** donde nada de eso existe, borrar `imports.tf` antes
  del primer `plan`: Terraform creará los recursos.
- Los secretos tienen `prevent_destroy`: `terraform destroy` no borra sus
  valores. Los servicios de Cloud Run tienen `deletion_protection`
  (`proteccion_borrado = false` para permitir destruirlos).

## Actualizaciones

| Cambio | Qué hacer |
| --- | --- |
| Código de la API, el worker o el frontend | Commit, `build.sh` del componente, nueva etiqueta en `terraform.tfvars`, `plan` y `apply` |
| Código de la función (`internal/`, `funcion_insignia.go`, `go.mod`) | `plan` y `apply`: el hash del zip cambia y la función se redespliega |
| Escalamiento o recursos | Variables `api`, `web`, `worker`, `funcion`, `max_instancias` |
| Valor de un secreto | `gcloud secrets versions add ...`; los servicios leen `latest` en la siguiente revisión |

## Verificación

```bash
export PROJECT=dsc-uniandes-20262
./deploy/gcp/verificar-e5.sh estado                  # función, disparador, topics
./deploy/gcp/verificar-e5.sh emitir <inscripcion>    # tarea real: Pub/Sub -> función -> resultado
./deploy/gcp/verificar-e5.sh duplicar <inscripcion>  # la reentrega no duplica la insignia
```

## Seguridad del repositorio

`.gitignore` excluye el estado (`*.tfstate`), los planes, `.terraform/`,
`terraform.tfvars`, `backend.hcl` y el zip de la función. Se versionan las
plantillas `*.example` y `.terraform.lock.hcl`, que fija las versiones de los
proveedores.
