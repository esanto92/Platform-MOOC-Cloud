// Package funcion contiene la Cloud Function de la Entrega 5: la emision de
// insignias, migrada desde el worker a Cloud Run functions (segunda
// generacion).
//
// Flujo: la API publica badge:issue en el topic mooc-badges; un disparador de
// Eventarc entrega cada mensaje a la funcion como un CloudEvent
// (google.cloud.pubsub.topic.v1.messagePublished). La funcion reutiliza el
// MISMO handler que ejecutaba el worker (tasks.HandleIssueBadge), asi que el
// comportamiento y el resultado (fila en badges, SVG en el bucket, correo,
// auditoria) no cambian: solo cambia quien lo ejecuta.
//
// Contrato de reintentos (retry_policy = RETRY_POLICY_RETRY en Terraform):
//   - devolver nil confirma el mensaje (ack);
//   - devolver un error hace que Eventarc/Pub/Sub lo reentregue con backoff.
//
// Un error "no reintentar" (payload corrupto, inscripcion inexistente) se
// confirma para no reentregar en bucle. Las reentregas no duplican efectos:
// ver las capas de idempotencia en internal/tasks/badge.go.
package funcion

import (
	"context"
	"database/sql"
	"fmt"
	"log"
	"sync"

	"github.com/cloudevents/sdk-go/v2/event"

	"mooc-platform.local/internal/audit"
	"mooc-platform.local/internal/config"
	"mooc-platform.local/internal/database"
	"mooc-platform.local/internal/queue"
	"mooc-platform.local/internal/storage"
	"mooc-platform.local/internal/tasks"
)

// MessagePublishedData es el cuerpo del CloudEvent que Eventarc entrega para
// un mensaje de Pub/Sub. Data llega en base64 y encoding/json lo decodifica a
// []byte automaticamente.
type MessagePublishedData struct {
	Message struct {
		Data       []byte            `json:"data"`
		Attributes map[string]string `json:"attributes"`
		MessageID  string            `json:"messageId"`
	} `json:"message"`
	Subscription string `json:"subscription"`
}

// Despachador es lo que la funcion necesita de tasks.Deps. Existe para poder
// probar EmitirInsignia sin base de datos.
type Despachador interface {
	RunIssueBadge(ctx context.Context, payload []byte) error
}

// Las dependencias se construyen una vez por instancia y se reutilizan entre
// invocaciones (el pool de Postgres sobrevive entre eventos). No se usa
// sync.Once: si la inicializacion falla (base no disponible), el siguiente
// evento debe volver a intentarlo en vez de quedar roto para siempre.
var (
	mu   sync.Mutex
	deps Despachador
)

func dependencias(ctx context.Context) (Despachador, error) {
	mu.Lock()
	defer mu.Unlock()
	if deps != nil {
		return deps, nil
	}
	d, err := construir(ctx)
	if err != nil {
		return nil, err
	}
	deps = d
	return deps, nil
}

// construir arma las mismas dependencias que cmd/worker, sin Redis ni SMTP:
// la insignia solo usa Postgres, el bucket y Pub/Sub (para el correo, que
// sigue enviando el worker).
func construir(ctx context.Context) (*tasks.Deps, error) {
	cfg := config.Load()
	// La funcion ES el destino de las insignias: nunca las reenvia. Con el
	// topic vacio, el publicador manda todo al topic de tareas (el correo).
	cfg.PubSubBadgeTopic = ""
	log.Printf("funcion insignia: %s", cfg.Describe())

	db, err := database.OpenPostgres(cfg.DatabaseURL, cfg.DBMaxOpenConns, cfg.DBMaxIdleConns)
	if err != nil {
		return nil, fmt.Errorf("postgres: %w", err)
	}
	store, err := storage.New(storage.Config{
		Endpoint:       cfg.S3Endpoint,
		PublicEndpoint: cfg.S3PublicEndpoint,
		AccessKey:      cfg.S3AccessKey,
		SecretKey:      cfg.S3SecretKey,
		Bucket:         cfg.S3Bucket,
		Region:         cfg.S3Region,
		UseSSL:         cfg.S3UseSSL,
	})
	if err != nil {
		cerrar(db)
		return nil, fmt.Errorf("almacenamiento: %w", err)
	}
	q, err := queue.NewPublisher(ctx, cfg)
	if err != nil {
		cerrar(db)
		return nil, fmt.Errorf("cola: %w", err)
	}
	return &tasks.Deps{
		Cfg:   cfg,
		DB:    db,
		Store: store,
		Queue: q,
		Audit: audit.New(db),
	}, nil
}

func cerrar(db *sql.DB) { _ = db.Close() }

// EmitirInsignia es el punto de entrada de la Cloud Function (se registra en
// funcion_insignia.go, en la raiz del modulo).
func EmitirInsignia(ctx context.Context, e event.Event) error {
	d, err := dependencias(ctx)
	if err != nil {
		// Transitorio: sin dependencias no se hizo nada. Se pide reintento.
		return fmt.Errorf("inicializar la funcion: %w", err)
	}
	return Procesar(ctx, d, e)
}

// Procesar decodifica el evento y ejecuta la tarea. Separado de
// EmitirInsignia para probarlo con un Despachador falso.
func Procesar(ctx context.Context, d Despachador, e event.Event) error {
	var m MessagePublishedData
	if err := e.DataAs(&m); err != nil {
		// Un evento ilegible no mejora reintentando: se confirma.
		log.Printf("funcion insignia: evento %s ilegible, se descarta: %v", e.ID(), err)
		return nil
	}

	// El topic es exclusivo de insignias, pero se comprueba el atributo por
	// si alguien publica otra cosa: una tarea ajena no se ejecuta aqui.
	if t := m.Message.Attributes["task"]; t != "" && t != queue.TaskIssueBadge {
		log.Printf("funcion insignia: mensaje %s con tarea %q, se ignora", m.Message.MessageID, t)
		return nil
	}

	err := d.RunIssueBadge(ctx, m.Message.Data)
	switch {
	case err == nil:
		log.Printf("funcion insignia: mensaje %s procesado (jobKey=%s)",
			m.Message.MessageID, m.Message.Attributes["jobKey"])
		return nil
	case tasks.IsSkipRetry(err):
		log.Printf("funcion insignia: mensaje %s no se reintenta: %v", m.Message.MessageID, err)
		return nil
	default:
		return fmt.Errorf("mensaje %s: %w", m.Message.MessageID, err)
	}
}
