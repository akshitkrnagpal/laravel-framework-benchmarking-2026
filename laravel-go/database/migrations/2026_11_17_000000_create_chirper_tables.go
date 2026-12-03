package migrations

import (
	"context"

	"go.laravel.com/schema"
)

func createChirperTables(ctx context.Context) error {
	if err := schema.Create(ctx, "authors", func(t *schema.Blueprint) {
		t.ID()
		t.String("username")
		t.Timestamps()
	}); err != nil {
		return err
	}
	return schema.Create(ctx, "chirps", func(t *schema.Blueprint) {
		t.ID()
		t.String("text")
		t.ForeignID("author_id").Constrained()
		t.Timestamps()
	})
}
