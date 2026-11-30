package tasks

import (
	"context"
	"errors"
	"testing"

	"mooc-platform.local/internal/config"
	"mooc-platform.local/internal/queue"
)

// publicadorFalso cumple queue.Publisher y registra las insignias publicadas.
type publicadorFalso struct {
	insignias []string
	err       error
}

func (p *publicadorFalso) EnqueueEmail(string, string, string) error { return nil }
func (p *publicadorFalso) EnqueueScan(string, int) error             { return nil }
func (p *publicadorFalso) EnqueueTranscode(string, int) error        { return nil }
func (p *publicadorFalso) EnqueueBadge(id string, _ int) error {
	p.insignias = append(p.insignias, id)
	return p.err
}
func (p *publicadorFalso) Close() error { return nil }

var _ queue.Publisher = (*publicadorFalso)(nil)

func cfgPubSub(badgeTopic string) config.Config {
	return config.Config{QueueBackend: "pubsub", PubSubTopic: "mooc-tasks", PubSubBadgeTopic: badgeTopic}
}

// Con la insignia en la Cloud Function, el worker no la ejecuta: la reenvia.
// Deps sin DB ni Store: si el worker intentara emitirla, fallaria aqui.
func TestWorkerReenviaLaInsigniaALaFuncion(t *testing.T) {
	pub := &publicadorFalso{}
	d := &Deps{Cfg: cfgPubSub("mooc-badges"), Queue: pub}

	err := d.Dispatch(context.Background(), queue.TaskIssueBadge, []byte(`{"enrollment_id":"e-1"}`))
	if err != nil {
		t.Fatalf("reenvio fallido: %v", err)
	}
	if len(pub.insignias) != 1 || pub.insignias[0] != "e-1" {
		t.Fatalf("se esperaba reenviar e-1, se publico %v", pub.insignias)
	}
}

// Si el reenvio falla, el error llega al push y Pub/Sub reentrega al worker.
func TestReenvioFallidoPideReintento(t *testing.T) {
	d := &Deps{Cfg: cfgPubSub("mooc-badges"), Queue: &publicadorFalso{err: errors.New("pubsub caido")}}

	err := d.Dispatch(context.Background(), queue.TaskIssueBadge, []byte(`{"enrollment_id":"e-1"}`))
	if err == nil || IsSkipRetry(err) {
		t.Fatalf("se esperaba un error reintentable, llego %v", err)
	}
}

func TestBadgeEnFuncionSoloConTopicPropio(t *testing.T) {
	casos := []struct {
		nombre string
		cfg    config.Config
		quiere bool
	}{
		{"pubsub con topic propio", cfgPubSub("mooc-badges"), true},
		{"pubsub sin topic de insignias", cfgPubSub(""), false},
		{"mismo topic: evitaria un bucle", cfgPubSub("mooc-tasks"), false},
		{"asynq local", config.Config{QueueBackend: "asynq", PubSubBadgeTopic: "mooc-badges"}, false},
	}
	for _, c := range casos {
		if got := c.cfg.BadgeEnFuncion(); got != c.quiere {
			t.Errorf("%s: BadgeEnFuncion() = %v, se esperaba %v", c.nombre, got, c.quiere)
		}
	}
}
