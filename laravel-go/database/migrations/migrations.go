package migrations

import "go.laravel.com/db"

var All = []db.Migration{
	{Name: "2026_11_17_000000_create_chirper_tables", Run: createChirperTables},
	{Name: "2026_11_17_000001_seed_chirper_data", Run: seedChirperData},
}
