package bootstrap

import (
	laravel "go.laravel.com"
	"go.laravel.com/config"
	"go.laravel.com/db"
	"go.laravel.com/db/mysql"
	"go.laravel.com/routing"
	"go.laravel.com/web"

	"chirper/database/migrations"
	"chirper/handlers/chirps"
)

func Options() laravel.Options {
	return laravel.Options{
		Routes: laravel.Routes{
			Health: "/up",
			Web: func(route *routing.Router, _ *config.Config) {
				route.Get("/foo", func(*web.Request) *web.Response { return web.Text("") })
			},
			API: func(route *routing.Router, _ *config.Config) {
				route.Get("/v1/chirps", chirps.Index)
				route.Get("/v1/chirps/{chirp}", chirps.Show)
			},
		},
		Drivers:    []db.Driver{mysql.Driver},
		Migrations: migrations.All,
	}
}
