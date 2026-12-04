# Laravel Rust vs Laravel Go vs AdonisJS + Kysely

An independent rerun of [Laravel's 2026 framework benchmark](https://github.com/laravel/laravel-framework-benchmarking-2026)
(upstream README: [UPSTREAM-README.md](UPSTREAM-README.md)), prompted by a claim that **AdonisJS 7 + Kysely
reached 1,991 RPS vs Laravel Rust's 1,790** on the same k6 workload and 1 vCPU / 4 GiB.

We wanted to know two things:

1. Does that result reproduce?
2. If all three are pushed past the benchmark's 2,000 RPS cap, **which one struggles first**?

## TL;DR

- **The claim reproduces, but it doesn't rank the three apps.** In the published ramp (1 → 2,000 RPS), Laravel Rust, Laravel Go and
  AdonisJS + Kysely all serve ~1,990 RPS with zero errors. The gap in the claim is the test's 2,000 RPS cap plus noise,
  not a real capacity difference.
- **Past the cap, on a quiet 4-vCPU AMD EPYC box, AdonisJS + Kysely struggles first.** It shows small drops at 2,500 RPS and
  **collapses at 3,000 RPS in every run** (10 of 10), settling at ~2,450 RPS with a ~520 ms median.
- **The same ranking holds with Laravel's own apps and settings,** including the official Laravel Go app with its DB pool of 40.
- **Laravel Go is next.** It holds 3,000 RPS at 80–91% CPU and saturates at ~3,000 when 3,500 is offered.
- **Laravel Rust holds 3,000 RPS in every run at ~56% CPU.** Its ceiling is above what our load generator could drive on
  this box.
- **These results depend on the hardware.** On an Apple M4 laptop, Adonis got the furthest (~3,800 RPS) before it fell over.

## Setup and constraints

Everything below applies to all three apps equally.

| | |
|---|---|
| App | 1 vCPU (`--cpus 1` + pinned to its own core), 1 GiB, one process |
| Database | MySQL 8.4 in Docker on the same box, 1 vCPU, same seed (10 authors / 200 chirps), pool of 20 per app |
| Edge | nginx with gzip + keep-alive in front of each app (stand-in for Laravel Cloud's edge), own CPU budget |
| Load | k6 2.3.0, the repo's request mix (50% latest feed / 20% next / 10% previous / 20% detail), 200 preallocated / 1,500 max VUs, 5 s timeout |
| Responses | Byte-identical across apps (12,200 B feed page / 222 B detail), 3 queries per feed page, 2 per detail |
| Fairness fixes | Go uses `interpolateParams=true` (1 round trip per query, like the others), except in the upstream-settings rerun; every container gets `nofile=65536` |
| Hardware | instabox VM, 4 vCPU AMD EPYC (KVM), 8 GiB, no CPU steal observed. Cores: k6 0–1, MySQL + nginx 2, app 3 |

**Method:** a constant arrival rate for 1 minute per test, after a 20 s warm-up at 500 RPS. There's a 20 s cool-down
between tests, the app order rotates at every level, and each level is repeated 3 times. A test **holds** when it has
0 errors, 0 drops, at least 99% of the offered rate, and p99 < 250 ms.

The apps: [`laravel-rust/`](laravel-rust), [`laravel-php/`](laravel-php) and [`laravel-go/`](laravel-go) (Laravel Go v0.1.1)
come from upstream. We added [`adonis-kysely/`](adonis-kysely) (AdonisJS 7.7 API starter + Kysely + mysql2).
Upstream published its Laravel Go app after these runs, which used our own port. We checked that the official app returns
byte-identical responses with the same queries (3 per feed page, 2 per detail), then switched to it.

## Results (instabox, 1-minute fixed rate)

Successful RPS / p99 latency / app CPU. Errors were 0 everywhere unless noted.

| Offered | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 2,000 | holds 3/3 · p99 14–18 ms · 37–41% | holds 3/3 · p99 16–22 ms · 56% | holds 2/3 (59 drops once) · p99 22–35 ms · 31–35% |
| 2,500 | holds 3/3 · p99 17–32 ms · 46–49% | holds 2/3 (17 drops once) · p99 26–32 ms · 69% | 103–158 drops every run · p99 43–49 ms · 39% |
| 3,000 | **3,000 in 3/3** · p99 24–40 ms · 56–59% | 3,000 / 2,998 / 2,910 · 80–91% | **collapsed 3/3:** ~2,460–2,520 · p50 ~520 ms · 99–100% |
| 3,500 | not valid: k6 itself at its CPU limit | ~2,800–3,050, overloaded · 100% | ~2,450, overloaded · 99% |

**With a 15 s ramp into 3,000 RPS instead of a cold start** (2 runs): Rust 2,996 / 2,989 · Go 2,993 / 2,997 ·
Adonis **2,511 / 2,624 (collapsed)**.

**Final confirmation, cold start at 3,000 RPS with every fix applied:** Rust 2,997 (p99 54 ms, 57% CPU) · Go 2,982
(p99 164 ms, 90%) · Adonis **2,418** (p50 532 ms, 99%).

### Rerun with upstream's apps and settings

This run uses Laravel's own apps with their README settings, unchanged: Laravel Rust with a DB pool of 20, and Laravel Go
with a pool of 40 and a plain `DATABASE_URL`, so no `interpolateParams`. Only AdonisJS + Kysely is ours. Same box and
method as above: cold start, 1 minute per test, one run per level.

| Offered | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 2,500 | 2,500 · p99 47 ms · 61% CPU | 2,499 · p99 75 ms · 80% | 2,488 · p99 162 ms · 45% |
| 3,000 | **2,999** · p99 39 ms · 56% | **2,991** · p99 98 ms · 87% | **2,457 (collapsed)** · p50 524 ms · 99% |

The ranking is the same as above. With Laravel's settings, Go prepares every query (about 24,000 `PREPARE`s during
warm-up), which costs MySQL more CPU (41–45% vs 26–32%). Go still holds 3,000 RPS.

### Why AdonisJS + Kysely collapses

- It has spare CPU at 3,000 RPS. After a ramp, it ran 3,000 RPS at ~47% CPU with a 1 ms median for 10–30 seconds.
- **A single ~100 ms stall tips it over.** About 1,500 requests then pile up in flight. Node sits at 100% CPU, serves only
  ~2,450 RPS, and never recovers within the test. Rust never held more than ~110 connections.
- At 2,000–2,500 RPS the same stalls show up as a 40–50 ms pause every 6–8 seconds, a pattern that fits V8
  garbage collection. Those pauses are where the small drop counts come from.
- **Ruled out:**
  - New connections: it opens ~0 per second while stuck.
  - nginx's upstream keep-alive pool: 4,096 only delayed the collapse.
  - The DB pool: raising it from 20 to 100 made it collapse sooner.

  More requests in flight means more work per request. That points to heap and GC pressure, but we didn't confirm it.

## Things that skewed early runs (and how we fixed them)

| Problem | Effect | Fix |
|---|---|---|
| Benchmarking on a laptop in use (Docker VM sharing cores) | Random 0.2–0.6 s freezes hit whichever app was running | Moved to a dedicated instabox VM, pinned every container to cores |
| k6's per-scenario VU pools are small (20 VUs for "previous page") | One 80 ms stall turns into hundreds of "dropped" requests | Logged per-request app latency at nginx to separate stalls from k6 accounting |
| nginx at Docker's default 1,024 open files | 500s at ~3,000 RPS, blamed on the app under test | `--ulimit nofile=65536` on nginx |
| Laravel Rust doesn't raise its own soft fd limit (Go and Node do) | Rust stopped accepting connections at ~1,000 open | `nofile=65536` on every app container |
| Laravel Go's MySQL driver prepares every query | 3 round trips per query vs 1 for the others | `interpolateParams=true` |
| nginx reusing sockets Node had already closed (5 s keep-alive) | Occasional "connection reset" 502s | Upstream `keepalive_timeout 4s` |

## Earlier runs (Apple M4 laptop, for reference)

- **Published ramp, reproduced** (1 → 2,000 RPS, 20 min, best zero-failure 10 s window): Rust **1,990**, Adonis **1,990**,
  Go **1,991** (peak app CPU 54% / 74% / 86%), Laravel PHP (Octane) **146**.
- **Fixed-rate on pinned cores:** Go saturated ~2,500, Rust ~2,800 (one runtime thread at 100%), Adonis ~3,500–3,800.
  Up to 3,000 RPS, repeat runs on a quiet laptop showed Rust and Adonis tied (p99 3–6 ms).
- Results: [`local/results/`](local/results). The M4 runs are noisier, so prefer the instabox numbers.

## Limits

- One machine, 4 vCPUs. k6 tops out around 3,500 RPS on its 2 cores, so Rust's ceiling here is unknown.
- 1-minute tests with 3 repeats per level. That's enough to show the ordering, not exact capacity.
- A local nginx stands in for Laravel Cloud's edge, and MySQL runs on the same host. Absolute numbers will differ in the cloud.
- AdonisJS + Kysely is our own port of the Chirper app. Check it before you trust the comparison.

## Reproduce

```sh
# Build the images (Adonis needs its production build first)
(cd adonis-kysely && npm ci && node ace build)
docker build -t bench/adonis-kysely -f local/docker/adonis-kysely.Dockerfile adonis-kysely
docker build -t bench/laravel-go    -f local/docker/laravel-go.Dockerfile    laravel-go
docker build -t bench/laravel-rust  -f local/docker/laravel-rust.Dockerfile  laravel-rust

# Fixed-rate sweep: 1 min per test, 3 repeats, 4-vCPU core layout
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
| `local/sweep6.sh`, `local/sweep8.sh`, `local/sweep9.sh` | instabox 4-vCPU sweeps (`sweep9` = final: fd limits, optional ramp, connection sampler) |
| `local/sweep10.sh` | `sweep9` with Laravel's README settings for Laravel Go (pool 40, no `interpolateParams`) |
| `local/fixed.js`, `local/fixed-ramp.js` | k6 fixed-rate scripts (same mix and checks as `k6/benchmark.js`) |

For runs made with `fixed-ramp.js` (`sweep7`–`sweep10`, ramped or not), the drop column of the reports reads 0,
because k6 doesn't tag those drops by phase. Judge those runs by successful RPS.

Instabox results: [`local/results/instabox/`](local/results/instabox). `sweep-box2-*` is the 3-repeat sweep,
`sweep-ramp-*` the ramp runs, `sweep-final-*` the confirmation run, `sweep-upstream-*` the run with Laravel's settings
and `sweep-exp-*` the collapse diagnostics.
`sweep-box-*` is an early run invalidated by the nginx fd limit.
