# Laravel Rust vs Laravel Go vs AdonisJS + Kysely

## TL;DR

**On one vCPU, our AdonisJS + Kysely port breaks first, Laravel Go second, and Laravel Rust last.** On the
benchmark's published 1 → 2,000 RPS ramp all three tie (on an M4 laptop), so the viral "Adonis 1,991 vs Rust 1,790 RPS"
gap didn't reproduce there and isn't a ranking. The rest of the table comes from a 4-vCPU AMD EPYC VM.

| | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| Published ramp, 1 → 2,000 RPS (M4 laptop) | ~1,990, no errors | ~1,991, no errors | ~1,990, no errors |
| 3,000 RPS for 1 minute | **holds** in 10 of 10 runs, 55–59% CPU | **holds** in 7 of 9 runs, 80–90% CPU | **collapses** in 8 of 8 runs, to ~2,200–2,600 RPS |
| Highest rate it holds (vegeta) | **3,250** (3 of 3 vegeta runs; fails 3,500 in 2 of 2) | **~3,000** (fails 3,250; held 3,000 in 1 of 2 vegeta runs, 7 of 9 overall) | **~2,500** (held in 1 of 2 vegeta runs, 5 of 6 overall) |
| Past its limit | falls to ~2,500 RPS, 2,273 at 4,000 offered (p99 0.80 s) | levels off at ~2,850 RPS (p99 ~1.5 s) | falls to ~2,200–2,600 RPS |

A test **holds** when it has 0 errors, serves at least 99% of the offered rate, and keeps p99 under 250 ms
([method](#setup-and-constraints)). Go's 7 of 9 mixes our earlier Go port (6 runs) and the official Laravel Go app (3 runs).

- **Past their limits, the apps tend to collapse rather than slow down gradually.** In the vegeta overload runs, requests
  in flight climb toward the load generator's 1,500 cap, the app runs at ~100% CPU, serves *less* than it did before,
  and doesn't recover within the test ([details](#why-the-apps-collapse-past-their-limit)). In the Adonis runs we traced,
  the collapse followed a ~100 ms stall, even though it had spare CPU at 3,000 RPS. Not every failed run looks like
  this (Go's failed k6 run at 3,000 peaked at ~1,000 in flight and 91% CPU), and we didn't find the trigger for Rust or Go.
- **Rust has the highest ceiling; in the vegeta overload runs Go served more requests.** Go levelled off at ~2,850 RPS
  while Rust dropped below that, though Rust kept the lower p99 (0.80 s vs 1.53 s at 4,000 offered, one run each). With
  k6 at 3,500, Rust served more than Go in all three runs.
- **Adonis uses the least CPU per request** when healthy (31–35% CPU at 2,000 RPS, vs 37–41% for Rust and 55–57% for Go),
  but it is the first to tip over.
- **Laravel's own apps and settings give the same result at 3,000 RPS:** with the official Laravel Go app (pool 40,
  queries prepared), Rust and Go held 3,000 and Adonis collapsed. That rerun tested only 2,500 and 3,000 RPS.
- **The result depends on the setup.** On an Apple M4 laptop, Adonis held 3,500 RPS, Rust held 3,000 but not 3,500, and
  Go held 2,000 but not 2,500. The laptop and VM runs differ in more than hardware (load generator, core layout, our Go
  port), so treat the ranking as specific to this setup.

![Highest rate each app held for 1 minute: Rust 3,250 RPS, Go ~3,000, Adonis ~2,500](docs/images/benchmark-01-throughput-ceilings.png)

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
| Database | MySQL 8.4 in Docker on the same box, 1 vCPU, same seed (10 authors / 200 chirps), pool of 20 per app (except Go: 40 in the Laravel-settings rerun) |
| Edge | nginx with gzip + keep-alive in front of each app (a stand-in for Laravel Cloud's edge), with its own CPU |
| Load | k6 2.3.0 with the repo's request mix (50% latest feed / 20% next / 10% previous / 20% detail), 200 preallocated / 1,500 max VUs, 5 s timeout. For the ceiling runs above 3,000 RPS: vegeta 12.12.0 with the same mix, timeout and in-flight cap ([why](#where-each-app-breaks-vegeta)) |
| Responses | Byte-identical across apps (12,200 B feed page / 222 B detail), 3 queries per feed page, 2 per detail |
| Fairness fixes | Go uses `interpolateParams=true` (1 round trip per query, like the others), except in the Laravel-settings rerun; every container gets `nofile=65536` |
| Hardware | instabox VM, 4 vCPU AMD EPYC (KVM), 8 GiB, CPU steal ~1% on average, 15% at peak (logged in the last run). Cores: load generator 0–1, MySQL + nginx 2, app 3 |

**Method:** each test runs a constant arrival rate for 1 minute after a 20 s warm-up at 500 RPS. There's a 20 s
cool-down between tests, and with k6 the app order rotates at every level and each level is repeated 3 times. A test
**holds** when it has 0 errors, serves at least 99% of the offered rate, and keeps p99 under 250 ms.

k6 also reports *drops*: requests it couldn't start on time. We list them but don't fail a run on them. k6 splits its
VUs per scenario (20 for "previous page"), so one short stall turns into dozens of drops
([details](#things-that-skewed-early-runs-and-how-we-fixed-them)), and `fixed-ramp.js`, used in the later runs, doesn't
report them for the measured minute alone. vegeta has no equivalent. Earlier versions of this README listed "0 drops" in the rule but didn't apply it consistently.

## Results

Each cell shows the verdict over 3 runs, p99 latency, app CPU and any k6 drops. Errors were 0 everywhere except
where noted.

| Offered | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 2,000 | holds 3/3 · p99 14–18 ms · 37–41% | holds 3/3 · p99 16–22 ms · 55–57% | holds 3/3 · p99 22–35 ms · 31–35% · 59 drops once |
| 2,500 | holds 3/3 · p99 17–32 ms · 46–49% | holds 3/3 · p99 26–32 ms · 68–69% · 17 drops once | holds 3/3 · p99 43–49 ms · 39% · 103–158 drops every run |
| 3,000 | **holds 3/3** · p99 24–40 ms · 56–59% · 7 and 33 drops in two runs | holds 2/3 (3,000 / 2,998 / 2,910) · 80–91% · 13 and 117 drops in the two that held | **collapsed 3/3:** ~2,460–2,520 · p50 ~520 ms · 99–100% |
| 3,500 | holds 1/3 (3,499 RPS, p99 40 ms) while k6 was near its own CPU limit; 97 and 1,711 errors in the others | ~2,800–3,050, overloaded · 97–100% | ~2,450, overloaded · 98–100% |

**Other runs at 3,000 RPS** (successful RPS) all point the same way:

| Run | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 15 s ramp instead of a cold start (2 runs) | 2,996 / 2,989 | 2,993 / 2,997 | **2,511 / 2,624**, collapsed |
| Final confirmation, every fix applied | 2,997 · p99 54 ms | 2,982 · p99 164 ms | **2,418** · p50 532 ms |
| Laravel's own settings: Rust pool 20; Go pool 40 with a plain `DATABASE_URL` | 2,999 · p99 39 ms · 56% | 2,991 · p99 98 ms · 87% | **2,457** · p50 524 ms · 99% |

With Laravel's settings, Go prepares every query (~24,000 `PREPARE`s during warm-up). That raises MySQL CPU to 41–45%,
up from 26–32%, but Go still holds 3,000 RPS. At 2,500 RPS in that run, all three held (Adonis p99 162 ms).

Across every 1-minute run at 3,000 RPS (the 3 above, the 4 in this table, and the vegeta runs below; the early sweep
limited by nginx's 1,024 open files is excluded), **Rust held 10 of
10, Go held 7 of 9, and Adonis collapsed in 8 of 8** (2,204–2,624 RPS). Adonis also collapsed at 3,000 in three tuning
experiments that aren't counted here: nginx keep-alive 512 and 4,096, and a DB pool of 100 (2,117–2,791 RPS).

![3,000 RPS across repeat runs: Rust held 10 of 10, Go 7 of 9, Adonis collapsed in 8 of 8](docs/images/benchmark-02-3000-rps-repeat-runs.png)

### Where each app breaks (vegeta)

On this box, k6 tops out around 3,500 RPS on its 2 cores, so it can't find Rust's limit. For these runs, we switched the
load generator to [vegeta](https://github.com/tsenart/vegeta) 12.12.0. It replays the same request mix from a fixed
1,000-request list at a constant rate, with the same 5 s timeout and 1,500-request in-flight cap, and needs ~24% of
one core at 3,000 RPS. The stacks, pinning and edge are unchanged. Unlike k6, it doesn't check response bodies. Its
latencies are lower than k6's (Rust's p99 at 3,000 RPS is 3–8 ms here vs 24–40 ms), probably because k6 was close to
its own CPU limit.

Each cell shows successful RPS, p99 latency and app CPU (cold start, 1 minute per test). Errors were 0 everywhere.

| Offered | Laravel Rust | Laravel Go | AdonisJS + Kysely |
|---|---|---|---|
| 2,500 | | | holds 1/2 · p99 31 ms · 39%; once **collapsed** in the first second → 2,189 |
| 3,000 | holds 3/3 · p99 3–8 ms · 55–58% | holds 1/2 · p99 8 ms · 81%; once **collapsed** in the first second → 2,781 | **collapsed** → 2,204 · 99% |
| 3,250 | **holds 3/3** · p99 2–8 ms · 60–61% | **collapsed** → 2,852 · 100% | |
| 3,500 | **collapsed 2/2** → 2,533 / 2,516 · 100% | **collapsed** → 2,850 · 100% | |
| 4,000 | **collapsed** → 2,273 · 100% | **collapsed** → 2,834 · 100% | |

The jump is abrupt: Rust uses 60% CPU at 3,250 RPS, but at 3,500 it's at 100% within a second and serving only
~2,500. We also tried a warm step-up (3,000 → 3,250 → 3,500 → 3,750, 45 s per step with no cool-down), but Rust
collapsed 36 s into the first step (2,808 RPS over the step), so that run can't tell us whether warming up helps. It
isn't counted in the 1-minute tallies above.

Past their limits, Go serves more requests than Rust, but Rust's p99 stays lower: at 4,000 offered, Go served 2,834 RPS
with a p99 of 1.53 s, and Rust 2,273 RPS with 0.80 s. Each is a single run.

![At 4,000 RPS offered, Rust serves 2,273 RPS (p99 0.80 s) and Go 2,834 (p99 1.53 s)](docs/images/benchmark-03-overload-throughput.png)

### Why the apps collapse past their limit

All three collapse past their limit in a similar way. Adonis is the one we dug into.

- **Adonis has spare CPU at 3,000 RPS.** After a ramp, it ran 3,000 RPS at ~47% CPU with a 1 ms median for 10–30 seconds.
- **In the runs we traced, the collapse followed a single ~100 ms stall.** About 1,500 requests then pile up in flight. Node sits at 100% CPU, serves only
  ~2,450 RPS, and doesn't recover within the test. Rust never held more than ~110 connections while it was healthy.
- **The same stalls appear at lower rates.** At 2,000–2,500 RPS there's a 40–50 ms pause every 6–8 seconds, a pattern
  that fits V8 garbage collection. Those pauses cause the small drop counts.
- **Ruled out for Adonis:**
  - New connections: it opens ~0 per second while stuck.
  - nginx's upstream keep-alive pool: raising it to 4,096 only delayed the collapse.
  - The DB pool: raising it from 20 to 100 made it collapse sooner.

  More requests in flight means more work per request. That points to heap and GC pressure, but we didn't confirm it.
- **Rust and Go behave the same way, at higher rates.**
  - Go at 3,000 and Adonis at 2,500 each tipped over in the first second of a cold test, with 0% CPU steal at the time.
  - Rust's one failure at 3,000 came after its CPU crept from 56% to 83% over 25 seconds at a steady rate. We don't
    know the cause.
  - Once stuck, each app costs more CPU per request than when it was healthy. We didn't find out why for Rust or Go.

## Things that skewed early runs (and how we fixed them)

| Problem | Effect | Fix |
|---|---|---|
| Benchmarking on a laptop in use (Docker VM sharing cores) | Random 0.2–0.6 s freezes hit whichever app was running | Moved to a dedicated instabox VM and pinned every container to cores |
| k6's per-scenario VU pools are small (20 VUs for "previous page") | One 80 ms stall turns into hundreds of "dropped" requests | Logged per-request app latency at nginx to separate stalls from k6 accounting |
| nginx at Docker's default 1,024 open files | 500s at ~3,000 RPS, blamed on the app under test | `--ulimit nofile=65536` on nginx |
| Laravel Rust doesn't raise its own soft fd limit (Go and Node do) | Rust stopped accepting connections at ~1,000 open | `nofile=65536` on every app container |
| Laravel Go's MySQL driver prepares every query | 3 round trips per query vs 1 for the others | `interpolateParams=true` |
| nginx reusing sockets Node had already closed (5 s keep-alive) | Occasional "connection reset" 502s | Upstream `keepalive_timeout 4s` |
| k6 needs both of its cores to reach ~3,500 RPS | Rust's limit was out of reach, so we wrongly said it had lots of headroom | vegeta for the ceiling runs (~24% of a core at 3,000 RPS) |

## Earlier runs (Apple M4 laptop, for reference)

- **Published ramp, reproduced** (1 → 2,000 RPS, 20 min, best zero-failure 10 s window): Rust **1,990**, Adonis **1,990**,
  Go **1,991** (peak app CPU 54% / 74% / 86%), Laravel PHP (Octane) **146**.
- **Fixed rate on pinned cores:** Go held 2,000 but not 2,500 (it served ~2,300–2,550 RPS when offered more). Rust held 3,000 but at
  3,500 served only ~2,800 (one runtime thread at 100%). Adonis held 3,500 in two runs (p99 11 ms and 45 ms); at 4,000 offered it served 3,807 RPS but was already failing (11,587 drops, p99 593 ms).
  Up to 3,000 RPS, repeat runs on a quiet laptop showed Rust and Adonis tied (p99 3–6 ms).
- Results are in [`local/results/`](local/results). The M4 runs are noisier, so prefer the instabox numbers.

## Limits

- One machine with 4 vCPUs. Each ceiling level ran one to four times, which places each app's limit to within
  250–500 RPS, no closer.
- Near its limit, the same test can hold in one run and collapse in the next, so single runs there are unreliable.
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

# Ceiling runs with vegeta (put the linux_amd64 binary at local/bin/vegeta)
STOP_AFTER_FAIL=0 TESTS="rust:3000 go:3000 adonis:3000 rust:3250 go:3250 adonis:2500 rust:3500 go:3500 rust:4000 go:4000" ./sweep11.sh 60s
python3 timeline.py results/<sweep-dir> v3500-rust        # per-second throughput, app latency and CPU
```

| Script | Used for |
|---|---|
| `local/run.sh`, `local/analyze.py` | Published 20-minute ramp, scored like upstream |
| `local/sweep3.sh`, `local/sweep4.sh` | M4 laptop fixed-rate sweeps (10 cores) |
| `local/sweep6.sh`, `local/sweep8.sh`, `local/sweep9.sh` | instabox 4-vCPU sweeps (`sweep9` is the final one: fd limits, optional ramp, connection sampler) |
| `local/sweep10.sh` | `sweep9` with Laravel's README settings for Laravel Go (pool 40, no `interpolateParams`) |
| `local/sweep11.sh`, `local/ceiling_report.py` | Ceiling runs with vegeta (`COOLDOWN=0` for a warm step-up) |
| `local/timeline.py`, `local/tipping.py` | Per-second view of one test, and when each test tipped over vs CPU steal |
| `local/fixed.js`, `local/fixed-ramp.js` | k6 fixed-rate scripts (same mix and checks as `k6/benchmark.js`) |

For runs made with `fixed-ramp.js` (`sweep7`–`sweep10`, ramped or not), the drop column of the reports always reads 0,
because k6 doesn't tag those drops by phase. Judge those runs by successful RPS.

The images in [`docs/images/`](docs/images) were made by Codex's image generation from this README, with no design
direction. After a fact-check they were regenerated in the same style with corrected text, specified word for word;
the prompts are in [`docs/images/prompts.txt`](docs/images/prompts.txt).

Instabox results are in [`local/results/instabox/`](local/results/instabox):

- `sweep-box2-*`: the 3-repeat sweep
- `sweep-ramp-*`: the ramp runs
- `sweep-final-*`: the confirmation run
- `sweep-upstream-*`: the run with Laravel's settings
- `sweep-ceiling-*`, `sweep-ceiling2-*`: the vegeta ceiling runs
- `sweep-step-*`: the warm step-up
- `sweep-repeat-*`: the repeats, with a per-second CPU steal log (`vmstat.log`). Repeated test names overwrote each
  other's summaries in this run, so `progress.log` holds every result.
- `sweep-exp-*`: the collapse diagnostics
- `sweep-box-*`: an early run, invalidated by the nginx fd limit
