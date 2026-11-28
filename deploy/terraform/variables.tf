# Parametros del entorno. Los valores concretos van en terraform.tfvars, que
# NO se versiona (ver terraform.tfvars.example). Ninguna variable lleva un
# secreto: los valores sensibles viven en Secret Manager y aqui solo se
# referencian por nombre.

# ---------------------------------------------------------------- proyecto

variable "project_id" {
  description = "Id del proyecto de Google Cloud."
  type        = string
}

variable "region" {
  description = "Region de Cloud Run, la funcion, Artifact Registry y la subred."
  type        = string
  default     = "us-central1"
}

# ------------------------------------------------- dependencias existentes
# Recursos de entregas anteriores que este modulo USA pero no crea (ver README,
# seccion "Recursos existentes").

variable "red" {
  description = "Red VPC donde viven Cloud SQL (IP privada) e infra-server."
  type        = string
  default     = "mooc-vpc"
}

variable "subred" {
  description = "Subred de Direct VPC egress para Cloud Run y la funcion."
  type        = string
  default     = "mooc-run"
}

variable "repositorio_imagenes" {
  description = "Repositorio de Artifact Registry (Docker) con las imagenes api, web y worker."
  type        = string
  default     = "mooc"
}

variable "bucket_medios" {
  description = "Bucket de Cloud Storage con los archivos de los cursos y las insignias."
  type        = string
}

# ------------------------------------------------------------- imagenes
# Etiqueta (sha corto del commit) de cada imagen ya publicada con
# deploy/gcp/build.sh. Cambiarla y aplicar despliega una revision nueva.

variable "version_api" {
  description = "Etiqueta de la imagen api en Artifact Registry."
  type        = string
}

variable "version_web" {
  description = "Etiqueta de la imagen web en Artifact Registry."
  type        = string
}

variable "version_worker" {
  description = "Etiqueta de la imagen worker en Artifact Registry."
  type        = string
}

# ---------------------------------------------------------- escalamiento

variable "max_instancias" {
  description = "Maximo de instancias por servicio y para la funcion (el enunciado de la Entrega 4 fija 3)."
  type        = number
  default     = 3

  validation {
    condition     = var.max_instancias >= 1 && var.max_instancias <= 3
    error_message = "El enunciado limita cada servicio a 3 instancias como maximo."
  }
}

variable "api" {
  description = "Recursos y escalamiento de mooc-api."
  type = object({
    min_instancias = number
    cpu            = string
    memoria        = string
    concurrencia   = number
    timeout        = string
  })
  default = {
    min_instancias = 0
    cpu            = "1"
    memoria        = "512Mi"
    concurrencia   = 80
    timeout        = "60s"
  }
}

variable "web" {
  description = "Recursos y escalamiento de mooc-web (BFF de Next.js)."
  type = object({
    min_instancias = number
    cpu            = string
    memoria        = string
    concurrencia   = number
    timeout        = string
  })
  default = {
    min_instancias = 0
    cpu            = "1"
    memoria        = "512Mi"
    concurrencia   = 80
    timeout        = "60s"
  }
}

variable "worker" {
  description = "Recursos y escalamiento de mooc-worker. Concurrencia 1: mas mensajes = mas instancias. El timeout iguala el ackDeadline de la suscripcion."
  type = object({
    min_instancias = number
    cpu            = string
    memoria        = string
    concurrencia   = number
    timeout        = string
  })
  default = {
    min_instancias = 0
    cpu            = "2"
    memoria        = "4Gi" # /tmp de ffmpeg vive en memoria
    concurrencia   = 1
    timeout        = "600s"
  }
}

variable "funcion" {
  description = "Runtime, recursos y escalamiento de la Cloud Function de insignias."
  type = object({
    runtime        = string
    memoria        = string
    timeout        = number
    min_instancias = number
  })
  default = {
    runtime        = "go124" # igual a la directiva go de go.mod
    memoria        = "256Mi"
    timeout        = 60
    min_instancias = 0
  }
}

# ------------------------------------------------------------ Pub/Sub

variable "topic_tareas" {
  description = "Topic de las tareas que ejecuta el worker (scan, transcode, email)."
  type        = string
  default     = "mooc-tasks"
}

variable "suscripcion_tareas" {
  description = "Suscripcion push que entrega el topic de tareas al worker."
  type        = string
  default     = "mooc-tasks-push"
}

variable "topic_insignias" {
  description = "Topic de la emision de insignias, que consume la Cloud Function."
  type        = string
  default     = "mooc-badges"
}

variable "ack_deadline_segundos" {
  description = "Plazo de confirmacion de la suscripcion push del worker (maximo de Pub/Sub: 600)."
  type        = number
  default     = 600
}

# ----------------------------------------------- configuracion no sensible
# Valores que antes se copiaban de los .env de la Entrega 3. No son secretos
# (las llaves secretas van por Secret Manager), pero dependen del entorno.

variable "infra_ip" {
  description = "IP privada de infra-server (Redis y Mailpit)."
  type        = string
}

variable "s3_access_key_api" {
  description = "Id de acceso (no el secreto) de la llave HMAC de mooc-api."
  type        = string
}

variable "s3_access_key_worker" {
  description = "Id de acceso (no el secreto) de la llave HMAC de mooc-worker."
  type        = string
}

variable "admin_email" {
  description = "Correo del administrador inicial que crea la API."
  type        = string
  default     = "admin@mooc.local"
}

variable "smtp_from" {
  description = "Remitente de los correos de la plataforma."
  type        = string
  default     = "no-reply@mooc.local"
}

variable "rate_limit_por_minuto" {
  description = "Limite de solicitudes por IP y minuto de la API. Todas las solicitudes llegan desde el BFF con la misma IP (deuda tecnica), por eso el valor es alto."
  type        = string
  default     = "10000000000"
}

# ------------------------------------------------------------- seguridad

variable "proteccion_borrado" {
  description = "Impide que terraform destroy borre los servicios de Cloud Run."
  type        = bool
  default     = true
}
