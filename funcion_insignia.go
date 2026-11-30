// Package moocplatform solo existe para la Cloud Function de la Entrega 5.
//
// El buildpack de Go de Cloud Run functions exige que el paquete de la
// funcion este en la RAIZ del codigo que se sube (junto a go.mod). Por eso
// este archivo vive aqui y se limita a registrar el punto de entrada; la
// logica esta en internal/funcion. La API y el worker no importan este
// paquete.
//
// Terraform empaqueta el modulo (sin frontend, docs ni despliegue) y lo
// despliega con entry_point = "EmitirInsignia". Ver deploy/terraform/funcion.tf.
package moocplatform

import (
	"github.com/GoogleCloudPlatform/functions-framework-go/functions"

	"mooc-platform.local/internal/funcion"
)

func init() {
	functions.CloudEvent("EmitirInsignia", funcion.EmitirInsignia)
}
