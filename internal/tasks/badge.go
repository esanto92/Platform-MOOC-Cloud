package tasks

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base32"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"

	"mooc-platform.local/internal/audit"
	"mooc-platform.local/internal/badge"
	"mooc-platform.local/internal/metrics"
	"mooc-platform.local/internal/queue"
)

// HandleIssueBadge emite la insignia de una inscripcion aprobada.
//
// Desde la Entrega 5 lo ejecuta la Cloud Function mooc-badge (internal/
// funcion), activada por Pub/Sub a traves de Eventarc. En local (asynq) lo
// sigue ejecutando el worker: el handler es el mismo.
//
// LA CONDICION MAS DELICADA DEL ENUNCIADO: "se crea una UNICA insignia".
// Aqui hay tres defensas superpuestas, y la tercera es la que de verdad
// garantiza el resultado:
//
//  1. asynq.TaskID("badge:<enrollment>") evita encolar dos veces (solo asynq).
//  2. processed_jobs registra que este trabajo ya se ejecuto.
//  3. El indice UNIQUE parcial uniq_badge_alive (course_id, user_id) WHERE
//     revoked_at IS NULL hace que la base de datos RECHACE la segunda
//     insercion, pase lo que pase con las otras dos capas.
//
// REANUDACION: el trabajo tiene varios efectos (fila, imagen, correo) y un
// reintento puede llegar despues de que solo algunos se completaron. Por eso
// un choque con el indice unico no termina el trabajo: se toma la insignia
// viva y se completan los pasos que falten. Cada paso se puede repetir sin
// duplicar su efecto:
//
//   - la imagen solo se escribe si image_key sigue vacio, y siempre en la
//     misma llave (badges/<codigo>.svg), asi que reescribirla no duplica;
//   - el correo se marca en processed_jobs con su propia llave
//     ("badge-email:<inscripcion>") y no se vuelve a publicar.
func (d *Deps) HandleIssueBadge(ctx context.Context, payload []byte) error {
	var p queue.BadgePayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return fmt.Errorf("payload invalido: %w: %w", err, errSkipRetry)
	}
	jobKey := "badge:" + p.EnrollmentID

	done, err := d.alreadyProcessed(ctx, jobKey)
	if err != nil {
		return err
	}
	if done {
		d.skipDuplicate(queue.TaskIssueBadge, jobKey)
		return nil
	}

	var (
		courseID, userID, state, courseTitle, fullName, email string
	)
	err = d.DB.QueryRowContext(ctx, `
		SELECT e.course_id, e.user_id, e.state::text, c.title, u.full_name, u.email
		FROM enrollments e
		JOIN courses c ON c.id = e.course_id
		JOIN users u ON u.id = e.user_id
		WHERE e.id = $1`, p.EnrollmentID).
		Scan(&courseID, &userID, &state, &courseTitle, &fullName, &email)
	if errors.Is(err, sql.ErrNoRows) {
		return fmt.Errorf("inscripcion %s no existe: %w", p.EnrollmentID, errSkipRetry)
	}
	if err != nil {
		return err
	}

	// Comprobacion de dominio: no se emite si la inscripcion ya no esta
	// aprobada (por ejemplo, si se publico una version con mas requisitos).
	if state != "approved" {
		d.markProcessed(ctx, jobKey, queue.TaskIssueBadge,
			map[string]any{"result": "skipped", "state": state})
		return nil
	}

	publicCode, err := newPublicCode()
	if err != nil {
		return err
	}

	var (
		badgeID, imageKey string
		issuedAt          time.Time
		result            = "issued"
	)
	err = d.DB.QueryRowContext(ctx, `
		INSERT INTO badges (enrollment_id, course_id, user_id, public_code)
		VALUES ($1, $2, $3, $4)
		RETURNING id, issued_at`,
		p.EnrollmentID, courseID, userID, publicCode).Scan(&badgeID, &issuedAt)

	switch {
	case err == nil:
		// Insignia nueva. La auditoria va pegada a la insercion: si el trabajo
		// se corta despues, la reanudacion ya no la repite.
		metrics.BadgesIssued.Inc()
		d.Audit.Log(ctx, "", audit.ActionBadgeIssued, "badge", badgeID, "",
			map[string]any{"course_id": courseID, "enrollment_id": p.EnrollmentID})
	case isUniqueViolation(err):
		// Ya existe una insignia viva: NO es un fallo. Puede ser otra entrega
		// del mismo mensaje que ya termino, o un intento anterior que se corto
		// a mitad. Se toma la insignia existente y se completa lo que falte.
		d.skipDuplicate(queue.TaskIssueBadge, jobKey)
		result = "already_issued"
		err = d.DB.QueryRowContext(ctx, `
			SELECT id, public_code, issued_at, image_key
			FROM badges
			WHERE course_id = $1 AND user_id = $2 AND revoked_at IS NULL`,
			courseID, userID).Scan(&badgeID, &publicCode, &issuedAt, &imageKey)
		if err != nil {
			return fmt.Errorf("leer la insignia viva: %w", err)
		}
	default:
		return err
	}

	// Imagen de la insignia, guardada en el almacenamiento de objetos.
	if imageKey == "" {
		imageKey = fmt.Sprintf("badges/%s.svg", publicCode)
		svg := badge.RenderSVG(courseTitle, fullName, publicCode, issuedAt)
		if err := d.Store.PutBytes(ctx, imageKey, svg, "image/svg+xml"); err != nil {
			return err
		}
		if _, err := d.DB.ExecContext(ctx,
			`UPDATE badges SET image_key = $1 WHERE id = $2`, imageKey, badgeID); err != nil {
			return err
		}
	}

	if err := d.notifyBadge(ctx, p.EnrollmentID, email, courseTitle, publicCode); err != nil {
		return err
	}

	d.markProcessed(ctx, jobKey, queue.TaskIssueBadge,
		map[string]any{"result": result, "badge_id": badgeID})
	// El codigo es publico (va en la URL de verificacion); sirve de evidencia.
	log.Printf("insignia: inscripcion=%s resultado=%s badge=%s codigo=%s imagen=%s",
		p.EnrollmentID, result, badgeID, publicCode, imageKey)
	return nil
}

// notifyBadge publica el correo de felicitacion una sola vez por inscripcion.
// El correo lo envia el worker (tarea email:send en el topic de tareas).
//
// Queda una ventana minima de "al menos una vez": si el proceso muere entre
// publicar y registrar en processed_jobs, el reintento vuelve a publicarlo.
// Es el mismo compromiso de cualquier efecto externo sin transaccion comun.
func (d *Deps) notifyBadge(ctx context.Context, enrollmentID, email, courseTitle, publicCode string) error {
	emailKey := "badge-email:" + enrollmentID
	sent, err := d.alreadyProcessed(ctx, emailKey)
	if err != nil {
		return err
	}
	if sent {
		return nil
	}
	verifyURL := strings.TrimRight(d.Cfg.PublicBaseURL, "/") + "/api/v1/public/badges/" + publicCode
	if err := d.Queue.EnqueueEmail(email, "Aprobaste "+courseTitle,
		"Felicitaciones. Tu insignia esta disponible.\n\nVerificacion publica: "+verifyURL); err != nil {
		// Antes el error se ignoraba y el correo se perdia. Ahora se reintenta
		// el trabajo: la insignia y la imagen ya existen y no se repiten.
		return fmt.Errorf("publicar el correo de la insignia: %w", err)
	}
	d.markProcessed(ctx, emailKey, queue.TaskSendEmail, map[string]any{"result": "queued"})
	return nil
}

// ForwardBadge reemplaza a HandleIssueBadge en el worker cuando la insignia
// la emite la Cloud Function (Entrega 5, cfg.BadgeEnFuncion). El worker no
// toca la base ni el bucket: republica el mismo payload en el topic de la
// funcion. Solo recibe mensajes publicados en el topic de tareas antes del
// cambio; los nuevos ya llegan directo a la funcion.
//
// Si la publicacion falla, el error hace que Pub/Sub reentregue al worker y
// se reintente el reenvio. Un reenvio duplicado no duplica la insignia: la
// funcion aplica las mismas capas de idempotencia.
func (d *Deps) ForwardBadge(_ context.Context, payload []byte) error {
	var p queue.BadgePayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return fmt.Errorf("payload invalido: %w: %w", err, errSkipRetry)
	}
	if err := d.Queue.EnqueueBadge(p.EnrollmentID, d.Cfg.MaxRetries); err != nil {
		return fmt.Errorf("reenviar la insignia a la funcion: %w", err)
	}
	log.Printf("worker: insignia %s reenviada al topic de la Cloud Function", p.EnrollmentID)
	return nil
}

// newPublicCode genera el identificador que va en la URL publica.
// Es aleatorio a proposito: si fuera el id del usuario o un consecutivo,
// cualquiera podria enumerar las insignias de la plataforma.
func newPublicCode() (string, error) {
	b := make([]byte, 15)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(b)), nil
}

// isUniqueViolation reconoce el codigo 23505 de PostgreSQL sin acoplarnos al
// tipo concreto del driver.
func isUniqueViolation(err error) bool {
	return err != nil && strings.Contains(err.Error(), "23505")
}
