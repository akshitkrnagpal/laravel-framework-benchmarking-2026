package main

import (
	laravel "go.laravel.com"

	"chirper/bootstrap"
)

func main() {
	laravel.Run(bootstrap.Options())
}
