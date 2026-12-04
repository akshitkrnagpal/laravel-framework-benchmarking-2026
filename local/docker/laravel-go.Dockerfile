# Laravel Go v0.1.1 (upstream app), built with the repo README's Cloud build command.
# Go is cgroup-aware, so GOMAXPROCS follows the container's 1-vCPU limit (as it would on Cloud).
FROM golang:1.27 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags="-s -w" -o /out/app .

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /out/app /app/app
RUN mkdir -p storage/app storage/framework storage/logs
EXPOSE 8000
CMD ["/app/app"]
