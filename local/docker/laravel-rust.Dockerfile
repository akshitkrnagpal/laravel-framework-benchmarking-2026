# Mirrors Cloud's Rust buildpack: `cargo build --release --locked` (thin LTO, 1 CGU from Cargo.toml).
FROM rust:1.99.1-bookworm AS build
WORKDIR /src
COPY . .
RUN --mount=type=cache,target=/usr/local/cargo/registry cargo build --release --locked && cp target/release/chirper-laravel-rust /chirper-laravel-rust

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY . .
COPY --from=build /chirper-laravel-rust /usr/local/bin/chirper-laravel-rust
EXPOSE 8000
CMD ["chirper-laravel-rust", "serve"]
