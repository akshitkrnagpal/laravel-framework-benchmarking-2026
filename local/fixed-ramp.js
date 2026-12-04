import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';

// The two workloads used in the blog, run with k6 v2.3.0.
// Run from the repository root against your own seeded Chirper deployment:
// k6 run -e BASE_URL=https://your-app.example -e PROFILE=ramp --out json=ramp.json.gz k6/benchmark.js
// k6 run -e BASE_URL=https://your-app.example -e PROFILE=steady --out json=steady.json.gz k6/benchmark.js
//
// Use a fresh k6 config (no option overrides). The blog ran the generator on
// Laravel Cloud; generator placement, app sizing, and seeded data affect results.
// Count only phase=load. HTTP failures, response checks, and dropped iterations
// are separate metrics.

const base = __ENV.BASE_URL;
if (!base || !/^https?:\/\/[^/?#@]+$/.test(base)) {
  throw new Error('Set BASE_URL to an HTTP(S) origin without a path or trailing slash');
}

// Fixed-rate variant of the repo's script: same request mix, VU budget, timeouts,
// preflight and response checks, but a constant arrival rate for DURATION.
const rate = Number(__ENV.RATE);
const duration = __ENV.DURATION || '60s';
if (!Number.isFinite(rate) || rate <= 0) {
  throw new Error('Set RATE to the target requests per second');
}
const timeout = '5s';
// fixed-ramp: WARM seconds of ramping-arrival-rate (20% -> 100% of RATE), tagged phase=warm and
// excluded from every phase=load metric, then the same constant-rate load window.
const warm = Number(__ENV.WARM || 15);

function scenario(operation, share, fn) {
  return {
    executor: 'constant-arrival-rate',
    exec: fn,
    // Rates per 100 seconds preserve fractional shares (e.g. 0.5 RPS).
    timeUnit: '100s',
    rate: rate * share,
    duration,
    // Split the run's 200 preallocated and 1,500 maximum VUs by traffic share.
    preAllocatedVUs: (200 * share) / 100,
    maxVUs: (1500 * share) / 100,
    gracefulStop: timeout,
    startTime: `${warm}s`,
    tags: { phase: 'load', operation },
  };
}

function warmup(operation, share, fn) {
  return {
    executor: 'ramping-arrival-rate',
    exec: fn,
    timeUnit: '100s',
    startRate: rate * share * 0.2,
    stages: [{ target: rate * share, duration: `${warm}s` }],
    preAllocatedVUs: (200 * share) / 100,
    maxVUs: (1500 * share) / 100,
    gracefulStop: '2s',
    tags: { phase: 'warm', operation },
  };
}

export const options = {
  scenarios: {
    feed_latest: scenario('feed_latest', 50, 'latest'),
    feed_next: scenario('feed_next', 20, 'older'),
    feed_previous: scenario('feed_previous', 10, 'previous'),
    chirp_detail: scenario('chirp_detail', 20, 'detail'),
    ...(warm > 0 ? {
      warm_latest: warmup('feed_latest', 50, 'latest'),
      warm_next: warmup('feed_next', 20, 'older'),
      warm_previous: warmup('feed_previous', 10, 'previous'),
      warm_detail: warmup('chirp_detail', 20, 'detail'),
    } : {}),
  },
  maxRedirects: 0,
  systemTags: ['proto', 'status', 'method', 'name', 'group', 'scenario', 'check',
               'expected_response', 'error', 'error_code', 'tls_version'],
  setupTimeout: '30s',
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(50)', 'p(90)', 'p(95)', 'p(99)'],
  // Always-passing thresholds make k6 report these load-phase sub-metrics in the summary.
  thresholds: {
    'http_reqs{phase:load}': ['count>=0'],
    'http_req_failed{phase:load}': ['rate>=0'],
    'http_req_duration{phase:load}': ['max>=0'],
    'http_req_duration{phase:load,expected_response:true}': ['max>=0'],
    'checks{phase:load}': ['rate>=0'],
    'dropped_iterations{phase:load}': ['count>=0'],
  },
  // No failure thresholds or abort rules: overload is part of the measurement.
};

function header(headers, name) {
  const key = Object.keys(headers || {}).find((key) => key.toLowerCase() === name.toLowerCase());
  const value = key ? headers[key] : '';
  return Array.isArray(value) ? value.join(', ') : String(value);
}

function get(url, name, phase = 'load') {
  if (phase === 'load' && exec.scenario.name.startsWith('warm_')) phase = 'warm';
  const response = http.get(url, {
    headers: { Accept: 'application/json', 'Accept-Encoding': 'gzip' },
    timeout,
    redirects: 0,
    tags: phase === 'setup' ? { name, phase, operation: name } : { name, phase },
  });
  const responseGzip = header(response.headers, 'Content-Encoding').toLowerCase() === 'gzip';
  const varies = header(response.headers, 'Vary').toLowerCase().split(',').map((value) => value.trim()).includes('accept-encoding');
  // Cloudflare may compress small native responses without Vary when caching
  // is bypassed. Require Vary for other responses, and always require gzip.
  const bypassed = header(response.headers, 'CF-Cache-Status').toLowerCase() === 'bypass';
  const validEncoding = responseGzip && (varies || bypassed);
  check(response, {
    'gzip response encoding': () => validEncoding,
  }, { phase });
  if (phase === 'setup' && !validEncoding) {
    throw new Error('Preflight requires gzip and either Vary: Accept-Encoding or Cloudflare cache bypass');
  }
  // k6 transparently decompresses the response before json() validates it.
  return response;
}

function parsed(response) {
  if (response.status !== 200 ||
      !(response.headers['Content-Type'] || '').toLowerCase().startsWith('application/json')) {
    return null;
  }
  try { return response.json(); } catch (_) { return null; }
}

function validChirp(chirp) {
  return chirp && Number.isSafeInteger(chirp.id) && chirp.id > 0 &&
    typeof chirp.text === 'string' && chirp.author &&
    Number.isSafeInteger(chirp.author.id);
}

function pageData(body) {
  if (!body) return null;
  // Keep each framework's native envelope; normalize only in the load generator.
  if (Array.isArray(body.data) && Number.isSafeInteger(body.current_page)) {
    return { rows: body.data, page: body.current_page,
      next: body.next_page_url, previous: body.prev_page_url };
  }
  if (Array.isArray(body.results) && Number.isSafeInteger(body.count) && body.count >= 0) {
    return { rows: body.results, page: null, next: body.next, previous: body.previous };
  }
  return null;
}

function validPage(body, expectedPage = null) {
  const page = pageData(body);
  return page && page.rows.length === 50 && page.rows.every(validChirp) &&
    (expectedPage === null || page.page === null || page.page === expectedPage);
}

function pageUrl(value, page) {
  // DRF omits ?page=1 on its previous link to the first page.
  const paths = [`/api/v1/chirps?page=${page}`];
  if (page === 1) paths.push('/api/v1/chirps');
  for (const path of paths) {
    if (value === path || value === base + path) return base + path;
  }
  throw new Error('Expected a same-origin, server-issued numbered page link');
}

export function setup() {
  const first = parsed(get(`${base}/api/v1/chirps`, 'setup_feed', 'setup'));
  if (!validPage(first, 1)) throw new Error('Need a populated feed with at least 100 stable chirps');
  const next = pageUrl(pageData(first).next, 2);
  const second = parsed(get(next, 'setup_feed_next', 'setup'));
  if (!validPage(second, 2)) {
    throw new Error('Need a full second page');
  }
  return { next, previous: pageUrl(pageData(second).previous, 1),
           ids: pageData(first).rows.concat(pageData(second).rows).map((chirp) => chirp.id) };
}

function checkPage(response) {
  const body = parsed(response);
  check(response, { 'valid full feed page': () => !!validPage(body) }, { phase: exec.scenario.name.startsWith('warm_') ? 'warm' : 'load' });
}

export function latest() {
  checkPage(get(`${base}/api/v1/chirps`, 'GET /api/v1/chirps'));
}

export function older(fixture) {
  checkPage(get(fixture.next, 'GET /api/v1/chirps?page=next'));
}

export function previous(fixture) {
  checkPage(get(fixture.previous, 'GET /api/v1/chirps?page=prev'));
}

export function detail(fixture) {
  const iteration = exec.scenario.iterationInTest;
  // Four out of five reads use the first 20 IDs; the fifth cycles through all IDs.
  const group = Math.floor(iteration / 5);
  const poolSize = iteration % 5 < 4 ? 20 : fixture.ids.length;
  const id = fixture.ids[group % poolSize];
  const response = get(`${base}/api/v1/chirps/${id}`, 'GET /api/v1/chirps/{chirp}');
  const body = parsed(response);
  check(response, { 'correct chirp detail': () => !!(validChirp(body) && body.id === id) },
        { phase: exec.scenario.name.startsWith('warm_') ? 'warm' : 'load' });
}

export function handleSummary(data) {
  return { [`/out/${__ENV.NAME}.json`]: JSON.stringify(data) };
}
