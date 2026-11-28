package funcion

import (
	"context"
	"errors"
	"testing"

	"github.com/cloudevents/sdk-go/v2/event"

	"mooc-platform.local/internal/queue"
)

// despachadorFalso registra lo que recibe y devuelve el error configurado.
type despachadorFalso struct {
	llamadas []string
	payload  []byte
	err      error
}

func (f *despachadorFalso) RunIssueBadge(_ context.Context, payload []byte) error {
	f.llamadas = append(f.llamadas, queue.TaskIssueBadge)
	f.payload = payload
	return f.err
}

// eventoPubSub arma el CloudEvent que Eventarc entrega por un mensaje de
// Pub/Sub. Data viaja en base64 dentro del JSON, como en produccion.
func eventoPubSub(t *testing.T, data string, attrs map[string]string) event.Event {
	t.Helper()
	var m MessagePublishedData
	m.Message.Data = []byte(data)
	m.Message.Attributes = attrs
	m.Message.MessageID = "msg-1"
	e := event.New()
	e.SetID("evt-1")
	e.SetType("google.cloud.pubsub.topic.v1.messagePublished")
	e.SetSource("//pubsub.googleapis.com/projects/p/topics/mooc-badges")
	if err := e.SetData(event.ApplicationJSON, m); err != nil {
		t.Fatal(err)
	}
	return e
}

func TestProcesarDespachaLaInsignia(t *testing.T) {
	f := &despachadorFalso{}
	payload := `{"enrollment_id":"e-1"}`
	e := eventoPubSub(t, payload, map[string]string{"task": queue.TaskIssueBadge, "jobKey": "badge:e-1"})

	if err := Procesar(context.Background(), f, e); err != nil {
		t.Fatalf("se esperaba ack, llego %v", err)
	}
	if len(f.llamadas) != 1 || f.llamadas[0] != queue.TaskIssueBadge {
		t.Fatalf("despacho inesperado: %v", f.llamadas)
	}
	if string(f.payload) != payload {
		t.Fatalf("payload alterado: %q", f.payload)
	}
}

func TestProcesarPideReintentoAnteFalloTransitorio(t *testing.T) {
	f := &despachadorFalso{err: errors.New("conexion rechazada")}
	e := eventoPubSub(t, `{"enrollment_id":"e-1"}`, map[string]string{"task": queue.TaskIssueBadge})

	if err := Procesar(context.Background(), f, e); err == nil {
		t.Fatal("un fallo transitorio debe devolver error para que Pub/Sub reintente")
	}
}

func TestProcesarIgnoraTareasAjenas(t *testing.T) {
	f := &despachadorFalso{}
	e := eventoPubSub(t, `{"asset_id":"a-1"}`, map[string]string{"task": queue.TaskScanAsset})

	if err := Procesar(context.Background(), f, e); err != nil {
		t.Fatalf("una tarea ajena se confirma sin reintento, llego %v", err)
	}
	if len(f.llamadas) != 0 {
		t.Fatalf("no debia despachar nada: %v", f.llamadas)
	}
}

func TestProcesarDescartaEventoIlegible(t *testing.T) {
	f := &despachadorFalso{}
	e := event.New()
	e.SetID("evt-roto")
	e.SetType("google.cloud.pubsub.topic.v1.messagePublished")
	e.SetSource("//pubsub.googleapis.com/projects/p/topics/mooc-badges")
	_ = e.SetData(event.ApplicationJSON, []byte(`no es json`))

	if err := Procesar(context.Background(), f, e); err != nil {
		t.Fatalf("un evento ilegible se confirma, llego %v", err)
	}
	if len(f.llamadas) != 0 {
		t.Fatalf("no debia despachar nada: %v", f.llamadas)
	}
}
