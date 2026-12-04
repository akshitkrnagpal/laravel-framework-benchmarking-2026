package bootstrap

import (
	laravel "go.laravel.com"
	"go.laravel.com/db"
	"go.laravel.com/db/mysql"

	"app/database/migrations"
	"app/routes"
)

// API-only, like the Laravel Rust benchmark app: no web routes, sessions, or Inertia.
func Options() laravel.Options {
	return laravel.Options{
		Routes: laravel.Routes{
			API:       routes.API,
			APIPrefix: "/api/v1",
			Health:    "/up",
		},
		Drivers:    []db.Driver{mysql.Driver},
		Migrations: migrations.All,
	}
}
