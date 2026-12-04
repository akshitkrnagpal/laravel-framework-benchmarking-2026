# Laravel Rust vs Laravel Go vs AdonisJS + Kysely

## TL;DR

**On one vCPU, AdonisJS + Kysely breaks first, Laravel Go second, and Laravel Rust has the most headroom.** Up to the
benchmark's 2,000 RPS cap all three tie, so the viral "Adonis 1,991 vs Rust 1,790 RPS" gap is noise, not a ranking.

| | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| Published ramp, 1 → 2,000 RPS | ~1,990, no errors | ~1,991, no errors | ~1,990, no errors |
| 3,000 RPS for 1 minute | **holds** at ~56% CPU | **holds** at 80–91% CPU | **collapses** to ~2,450 RPS (10 of 10 runs) |
| Where it breaks | above 3,000 (beyond our load generator) | ~3,000–3,500 | ~2,500–3,000 |

- **Adonis has spare CPU at 3,000 RPS but can't recover from a single ~100 ms stall.** It ends up at 100% CPU with
  ~1,500 requests queued. The likely cause is GC pressure ([details](#why-adonisjs--kysely-collapses)).
- **The ranking holds with Laravel's own apps and settings,** including the official Laravel Go app.
- **The result depends on the hardware.** On an Apple M4 laptop, Adonis got the furthest (~3,800 RPS) before it fell over.
  The numbers above come from a quiet 4-vCPU AMD EPYC VM.

## What we tested

This is an independent rerun of [Laravel's 2026 framework benchmark](https://github.com/laravel/laravel-framework-benchmarking-2026)
(upstream README: [UPSTREAM-README.md](UPSTREAM-README.md)). It was prompted by a claim that **AdonisJS 7 + Kysely
reached 1,991 RPS vs Laravel Rust's 1,790** on the same k6 workload with 1 vCPU / 4 GiB. We asked two questions:

1. Does that result reproduce?
2. If all three are pushed past the benchmark's 2,000 RPS cap, **which one struggles first**?

The apps are [`laravel-rust/`](laravel-rust) and [`laravel-go/`](laravel-go) (Laravel Go v0.1.1) from upstream, and
[`adonis-kysely/`](adonis-kysely) (AdonisJS 7.7 API starter + Kysely + mysql2), which we wrote. Upstream published its
Laravel Go app partway through. The earlier runs used our own port, which returns byte-identical responses with the same
queries.

## Setup and constraints

The same setup applies to all three apps.

| | |
|---|---|
| App | 1 vCPU (`--cpus 1`, pinned to its own core), 1 GiB, one process |
| Database | MySQL 8.4 in Docker on the same box, 1 vCPU, same seed (10 authors / 200 chirps), pool of 20 per app |
| Edge | nginx with gzip + keep-alive in front of each app (a stand-in for Laravel Cloud's edge), with its own CPU |
| Load | k6 2.3.0 with the repo's request mix (50% latest feed / 20% next / 10% previous / 20% detail), 200 preallocated / 1,500 max VUs, 5 s timeout |
| Responses | Byte-identical across apps (12,200 B feed page / 222 B detail), 3 queries per feed page, 2 per detail |
| Fairness fixes | Go uses `interpolateParams=true` (1 round trip per query, like the others), except in the Laravel-settings rerun; every container gets `nofile=65536` |
| Hardware | instabox VM, 4 vCPU AMD EPYC (KVM), 8 GiB, no CPU steal observed. Cores: k6 0–1, MySQL + nginx 2, app 3 |

**Method:** each test runs a constant arrival rate for 1 minute after a 20 s warm-up at 500 RPS. There's a 20 s
cool-down between tests, the app order rotates at every level, and each level is repeated 3 times. A test **holds** when
it has 0 errors, 0 drops, at least 99% of the offered rate, and a p99 under 250 ms.

## Results

Each cell shows successful RPS, p99 latency and app CPU. Errors were 0 everywhere.

| Offered | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 2,000 | holds 3/3 · p99 14–18 ms · 37–41% | holds 3/3 · p99 16–22 ms · 56% | holds 2/3 (59 drops once) · p99 22–35 ms · 31–35% |
| 2,500 | holds 3/3 · p99 17–32 ms · 46–49% | holds 2/3 (17 drops once) · p99 26–32 ms · 69% | 103–158 drops every run · p99 43–49 ms · 39% |
| 3,000 | **3,000 in 3/3** · p99 24–40 ms · 56–59% | 3,000 / 2,998 / 2,910 · 80–91% | **collapsed 3/3:** ~2,460–2,520 · p50 ~520 ms · 99–100% |
| 3,500 | not valid: k6 hit its own CPU limit | ~2,800–3,050, overloaded · 100% | ~2,450, overloaded · 99% |

**Other runs at 3,000 RPS** (successful RPS) all point the same way:

| Run | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 15 s ramp instead of a cold start (2 runs) | 2,996 / 2,989 | 2,993 / 2,997 | **2,511 / 2,624**, collapsed |
| Final confirmation, every fix applied | 2,997 · p99 54 ms | 2,982 · p99 164 ms | **2,418** · p50 532 ms |
| Laravel's own settings: Rust pool 20; Go pool 40 with a plain `DATABASE_URL` | 2,999 · p99 39 ms · 56% | 2,991 · p99 98 ms · 87% | **2,457** · p50 524 ms · 99% |

With Laravel's settings, Go prepares every query (~24,000 `PREPARE`s during warm-up). That raises MySQL CPU to 41–45%,
up from 26–32%, but Go still holds 3,000 RPS. At 2,500 RPS in that run, all three held (Adonis p99 162 ms).

### Why AdonisJS + Kysely collapses

- **It has spare CPU at 3,000 RPS.** After a ramp, it ran 3,000 RPS at ~47% CPU with a 1 ms median for 10–30 seconds.
- **A single ~100 ms stall tips it over.** About 1,500 requests then pile up in flight. Node sits at 100% CPU, serves only
  ~2,450 RPS, and doesn't recover within the test. Rust never held more than ~110 connections.
- **The same stalls appear at lower rates.** At 2,000–2,500 RPS there's a 40–50 ms pause every 6–8 seconds, a pattern
  that fits V8 garbage collection. Those pauses cause the small drop counts.
- **Ruled out:**
  - New connections: it opens ~0 per second while stuck.
  - nginx's upstream keep-alive pool: raising it to 4,096 only delayed the collapse.
  - The DB pool: raising it from 20 to 100 made it collapse sooner.

  More requests in flight means more work per request. That points to heap and GC pressure, but we didn't confirm it.

## Things that skewed early runs (and how we fixed them)

| Problem | Effect | Fix |
|---|---|---|
| Benchmarking on a laptop in use (Docker VM sharing cores) | Random 0.2–0.6 s freezes hit whichever app was running | Moved to a dedicated instabox VM and pinned every container to cores |
| k6's per-scenario VU pools are small (20 VUs for "previous page") | One 80 ms stall turns into hundreds of "dropped" requests | Logged per-request app latency at nginx to separate stalls from k6 accounting |
| nginx at Docker's default 1,024 open files | 500s at ~3,000 RPS, blamed on the app under test | `--ulimit nofile=65536` on nginx |
| Laravel Rust doesn't raise its own soft fd limit (Go and Node do) | Rust stopped accepting connections at ~1,000 open | `nofile=65536` on every app container |
| Laravel Go's MySQL driver prepares every query | 3 round trips per query vs 1 for the others | `interpolateParams=true` |
| nginx reusing sockets Node had already closed (5 s keep-alive) | Occasional "connection reset" 502s | Upstream `keepalive_timeout 4s` |

## Earlier runs (Apple M4 laptop, for reference)

- **Published ramp, reproduced** (1 → 2,000 RPS, 20 min, best zero-failure 10 s window): Rust **1,990**, Adonis **1,990**,
  Go **1,991** (peak app CPU 54% / 74% / 86%), Laravel PHP (Octane) **146**.
- **Fixed rate on pinned cores:** Go saturated at ~2,500 RPS, Rust at ~2,800 (one runtime thread at 100%), Adonis at ~3,500–3,800.
  Up to 3,000 RPS, repeat runs on a quiet laptop showed Rust and Adonis tied (p99 3–6 ms).
- Results are in [`local/results/`](local/results). The M4 runs are noisier, so prefer the instabox numbers.

## Limits

- One machine with 4 vCPUs. k6 tops out around 3,500 RPS on its 2 cores, so Rust's ceiling here is unknown.
- Tests run 1 minute with up to 3 repeats per level. That's enough to show the ranking, not exact capacity.
- A local nginx stands in for Laravel Cloud's edge, and MySQL runs on the same host, so absolute numbers will differ in the cloud.
- AdonisJS + Kysely is our own port of the Chirper app. Check it before you trust the comparison.

## Reproduce

```sh
# Build the images (Adonis needs its production build first)
(cd adonis-kysely && npm ci && node ace build)
docker build -t bench/adonis-kysely -f local/docker/adonis-kysely.Dockerfile adonis-kysely
docker build -t bench/laravel-go    -f local/docker/laravel-go.Dockerfile    laravel-go
docker build -t bench/laravel-rust  -f local/docker/laravel-rust.Dockerfile  laravel-rust

# Fixed-rate sweeps on the 4-vCPU core layout, 1 min per test
cd local
REPEATS=3 WARM=0  ./sweep9.sh "2000 2500 3000 3500" 60s   # cold start at each rate
REPEATS=2 WARM=15 ./sweep9.sh "3000 3500" 60s             # 15 s ramp, then 1 min measured
REPEATS=1 WARM=0  ./sweep10.sh "2500 3000" 60s            # Laravel's own settings (Go: pool 40, plain DATABASE_URL)
python3 stall_report.py results/<sweep-dir>                # per-request stalls from the nginx log
```

| Script | Used for |
|---|---|
| `local/run.sh`, `local/analyze.py` | Published 20-minute ramp, scored like upstream |
| `local/sweep3.sh`, `local/sweep4.sh` | M4 laptop fixed-rate sweeps (10 cores) |
| `local/sweep6.sh`, `local/sweep8.sh`, `local/sweep9.sh` | instabox 4-vCPU sweeps (`sweep9` is the final one: fd limits, optional ramp, connection sampler) |
| `local/sweep10.sh` | `sweep9` with Laravel's README settings for Laravel Go (pool 40, no `interpolateParams`) |
| `local/fixed.js`, `local/fixed-ramp.js` | k6 fixed-rate scripts (same mix and checks as `k6/benchmark.js`) |

For runs made with `fixed-ramp.js` (`sweep7`–`sweep10`, ramped or not), the drop column of the reports always reads 0,
because k6 doesn't tag those drops by phase. Judge those runs by successful RPS.

Instabox results are in [`local/results/instabox/`](local/results/instabox):

- `sweep-box2-*`: the 3-repeat sweep
- `sweep-ramp-*`: the ramp runs
- `sweep-final-*`: the confirmation run
- `sweep-upstream-*`: the run with Laravel's settings
- `sweep-exp-*`: the collapse diagnostics
- `sweep-box-*`: an early run, invalidated by the nginx fd limit
