# Referencias a secretos. Terraform gestiona el CONTENEDOR de cada secreto y
# quien puede leerlo, pero NO su valor: los valores se cargan fuera de
# Terraform (gcloud secrets versions add, ver README) y nunca pasan por el
# repositorio ni por el estado.
#
# La unica excepcion es la llave HMAC de la funcion, que crea el propio
# Terraform (iam.tf): su secreto se publica aqui como una version.

locals {
  secretos = {
    "mooc-run-database-url"     = ["api", "worker", "funcion"]
    "mooc-run-redis-password"   = ["api", "worker"]
    "mooc-run-admin-password"   = ["api"]
    "mooc-run-s3-secret-api"    = ["api"]
    "mooc-run-s3-secret-worker" = ["worker"]
  }

  # Pares (secreto, cuenta) para dar acceso de lectura solo a quien lo usa.
  acceso_secretos = merge([
    for secreto, cuentas in local.secretos : {
      for c in cuentas : "${secreto}/${c}" => { secreto = secreto, cuenta = c }
    }
  ]...)
}

resource "google_secret_manager_secret" "s" {
  for_each = local.secretos

  secret_id = each.key
  replication {
    auto {}
  }

  # Borrar el contenedor borra tambien todas las versiones (el valor real).
  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_iam_member" "lector" {
  for_each = local.acceso_secretos

  secret_id = google_secret_manager_secret.s[each.value.secreto].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${local.email[each.value.cuenta]}"
}

# ------------------------------------------------ Entrega 5: HMAC de la funcion

resource "google_secret_manager_secret" "s3_funcion" {
  secret_id = "mooc-run-s3-secret-badge"
  replication {
    auto {}
  }
  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_version" "s3_funcion" {
  secret      = google_secret_manager_secret.s3_funcion.id
  secret_data = google_storage_hmac_key.funcion.secret
}

resource "google_secret_manager_secret_iam_member" "s3_funcion" {
  secret_id = google_secret_manager_secret.s3_funcion.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${local.email.funcion}"
}
