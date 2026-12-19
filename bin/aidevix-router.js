#!/usr/bin/env node
'use strict';
/*
 * aidevix-router.js — OpenAI-compatible fallback router (zero dependencies).
 *
 * Listens on 127.0.0.1 and exposes:
 *   GET  /v1/models            catalogue (plus the virtual "auto" model)
 *   POST /v1/chat/completions  stream and non-stream, with automatic fallback
 *   GET  /health               liveness
 *   GET  /status              JSON: per-model state, cooldowns, counters
 *
 * Model name "auto" (or "aidevix-auto") walks the catalogue in priority order,
 * skipping models whose provider key is missing or that are cooling down.
 * A rate limit / quota / 5xx / connection error puts the model in cooldown
 * (Retry-After and x-ratelimit-reset* are honoured, else 60s doubling up to 1h)
 * and the next model is tried. When a cooldown expires the model is preferred
 * again automatically. Cooldowns persist in $STATE_DIR/router-state.json.
 *
 * Fallback only happens BEFORE the first byte is forwarded to the client.
 * API keys and request bodies are never logged.
 *
 * Usage: node aidevix-router.js [serve|status]
 */

const http = require('http');
const https = require('https');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { URL } = require('url');

const VERSION = '1.0.0';
const BASE_COOLDOWN_S = 60;
const MAX_COOLDOWN_S = 3600;
const MAX_HONOURED_S = 6 * 3600;
const MAX_BODY = 32 * 1024 * 1024;
const LOG_CAP = 512 * 1024;

// ---------------------------------------------------------------- catalogue

/** Parse models.conf text into { providers, models }. */
function parseConf(text, into) {
  const out = into || { providers: {}, models: [] };
  for (const raw of String(text).split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    if (line.startsWith('#@provider')) {
      const f = line.slice('#@provider'.length).trim().split('|').map((s) => s.trim());
      if (f[0] && f[1]) out.providers[f[0]] = { name: f[0], base: f[1].replace(/\/+$/, ''), keyVar: f[2] || '', signup: f[3] || '' };
      continue;
    }
    if (line.startsWith('#')) continue;
    const f = line.split('|').map((s) => s.trim());
    if (f.length < 7) continue;
    const pr = parseInt(f[5], 10);
    const m = { id: f[0], provider: f[1], model: f[2], label: f[3], context: f[4], priority: Number.isFinite(pr) ? pr : 999, desc: f.slice(6).join('|') };
    const i = out.models.findIndex((x) => x.id === m.id);
    if (i >= 0) out.models[i] = m; // later file (user) wins
    else out.models.push(m);
  }
  out.models.sort((a, b) => a.priority - b.priority);
  return out;
}

/** Load repo + user catalogue (same rules as the bash side). */
function loadCatalogue(env) {
  env = env || process.env;
  const out = { providers: {}, models: [] };
  const files = [];
  if (env.AIDEVIX_MODELS_CONF) {
    files.push(env.AIDEVIX_MODELS_CONF);
  } else {
    files.push(path.join(__dirname, '..', 'config', 'models.conf'));
    files.push(path.join(env.HOME || os.homedir(), '.config', 'ai-cli', 'models.conf'));
  }
  for (const f of files) {
    try { parseConf(fs.readFileSync(f, 'utf8'), out); } catch (_) { /* optional */ }
  }
  return out;
}

function defaultStateDir(env) {
  env = env || process.env;
  if (env.AIDEVIX_STATE_DIR) return env.AIDEVIX_STATE_DIR;
  const base = env.XDG_STATE_HOME || path.join(env.HOME || os.homedir(), '.local', 'state');
  return path.join(base, 'ai-cli');
}

// ------------------------------------------------------------- header utils

/** Parse "1s", "2m", "1m30s", "250ms", "12", epoch seconds/ms or HTTP date -> seconds from now. */
function parseResetSeconds(value, nowMs) {
  if (value === undefined || value === null) return null;
  const s = String(value).trim();
  if (!s) return null;
  if (/^\d+(\.\d+)?$/.test(s)) {
    const n = parseFloat(s);
    if (n > 1e12) return Math.max(0, (n - nowMs) / 1000); // epoch ms
    if (n > 1e9) return Math.max(0, n - nowMs / 1000);    // epoch s
    return n;                                              // delta seconds
  }
  const re = /(\d+(?:\.\d+)?)(ms|h|m|s)/g;
  let m; let total = 0; let any = false;
  while ((m = re.exec(s)) !== null) {
    any = true;
    const n = parseFloat(m[1]);
    total += m[2] === 'ms' ? n / 1000 : m[2] === 'h' ? n * 3600 : m[2] === 'm' ? n * 60 : n;
  }
  if (any) return total;
  const d = Date.parse(s);
  if (!Number.isNaN(d)) return Math.max(0, (d - nowMs) / 1000);
  return null;
}

/** Seconds to cool down according to response headers, or null. */
function cooldownFromHeaders(headers, nowMs) {
  const ra = parseResetSeconds(headers['retry-after'], nowMs);
  if (ra !== null) return ra;
  for (const k of Object.keys(headers)) {
    if (k.startsWith('x-ratelimit-reset')) {
      const v = parseResetSeconds(headers[k], nowMs);
      if (v !== null && v > 0) return v;
    }
  }
  return null;
}

const QUOTA_RE = /rate.?limit|quota|too many requests|exceeded|credit|billing|insufficient|limit reached|capacity|overloaded/i;

// ------------------------------------------------------------------- router

function createRouter(opts) {
  opts = opts || {};
  const env = opts.env || process.env;
  const cat = opts.catalogue || loadCatalogue(env);
  const providers = cat.providers;
  const models = cat.models.slice().sort((a, b) => a.priority - b.priority);
  const stateDir = opts.stateDir || defaultStateDir(env);
  const now = opts.now || (() => Date.now());
  const streamFirstByteMs = opts.firstByteMs || 30000;
  const plainFirstByteMs = opts.plainFirstByteMs || 180000;
  const statePath = path.join(stateDir, 'router-state.json');
  const logPath = path.join(stateDir, 'router.log');
  const startedAt = now();

  const st = {};
  for (const m of models) {
    st[m.id] = { until: 0, failures: 0, lastError: '', total: 0, ok: 0, failed: 0 };
  }
  let lastServed = null;
  let lastServedAt = 0;

  function keyOf(m) {
    const p = providers[m.provider];
    if (!p || !p.keyVar) return '';
    return (env[p.keyVar] || '').trim();
  }
  function needsKey(m) { const p = providers[m.provider]; return !!(p && p.keyVar); }
  function hasProvider(m) { return !!providers[m.provider]; }

  function redact(text) {
    let s = String(text || '');
    for (const p of Object.keys(providers)) {
      const k = providers[p].keyVar && env[providers[p].keyVar];
      if (k && k.length >= 6) s = s.split(k).join('***');
    }
    return s;
  }

  // ---- persistence
  try {
    const saved = JSON.parse(fs.readFileSync(statePath, 'utf8'));
    for (const id of Object.keys(saved.models || {})) {
      if (!st[id]) continue;
      const v = saved.models[id];
      st[id].until = Number(v.until) || 0;
      st[id].failures = Number(v.failures) || 0;
      st[id].lastError = String(v.lastError || '');
    }
  } catch (_) { /* first run */ }

  function persist() {
    try {
      fs.mkdirSync(stateDir, { recursive: true });
      const out = { version: 1, models: {} };
      for (const id of Object.keys(st)) {
        const s = st[id];
        if (s.until > now() || s.failures > 0) out.models[id] = { until: s.until, failures: s.failures, lastError: s.lastError };
      }
      const tmp = statePath + '.' + process.pid + '.tmp';
      fs.writeFileSync(tmp, JSON.stringify(out));
      fs.renameSync(tmp, statePath);
    } catch (_) { /* best effort */ }
  }

  function log(line) {
    try {
      fs.mkdirSync(stateDir, { recursive: true });
      try {
        if (fs.statSync(logPath).size > LOG_CAP) fs.renameSync(logPath, logPath + '.1');
      } catch (_) { /* no file yet */ }
      fs.appendFileSync(logPath, new Date(now()).toISOString() + ' ' + redact(line) + '\n');
    } catch (_) { /* best effort */ }
  }

  // ---- state helpers
  function isCooling(id) { return st[id].until > now(); }

  function markFail(m, reason, headers) {
    const s = st[m.id];
    s.failures += 1;
    s.failed += 1;
    let secs = BASE_COOLDOWN_S * Math.pow(2, Math.min(s.failures - 1, 10));
    secs = Math.min(secs, MAX_COOLDOWN_S);
    const hinted = headers ? cooldownFromHeaders(headers, now()) : null;
    if (hinted !== null && hinted > 0) secs = Math.min(Math.max(hinted, 1), MAX_HONOURED_S);
    s.until = now() + Math.ceil(secs * 1000);
    s.lastError = redact(reason).slice(0, 200);
    persist();
  }

  function markOk(m) {
    const s = st[m.id];
    s.ok += 1;
    s.failures = 0;
    s.until = 0;
    lastServed = m.id;
    lastServedAt = now();
    persist();
  }

  function chainFor(requested) {
    const r = String(requested || '');
    const auto = !r || r === 'auto' || r === 'aidevix-auto';
    if (auto) return models.slice();
    const first = models.find((m) => m.id === r) || models.find((m) => m.model === r);
    if (!first) return models.slice();
    return [first].concat(models.filter((m) => m !== first));
  }

  // ---- upstream attempt
  /**
   * Resolves { kind:'ok', res, firstChunk } | { kind:'fail', reason, headers, status, body } |
   * { kind:'pass', status, headers, body } (non-retryable error: return to client as is).
   */
  function attempt(m, body, wantStream, clientAbort) {
    return new Promise((resolve) => {
      const p = providers[m.provider];
      let u;
      try { u = new URL(p.base + '/chat/completions'); } catch (e) { return resolve({ kind: 'fail', reason: 'bad provider url' }); }
      const payload = Buffer.from(JSON.stringify(Object.assign({}, body, { model: m.model })));
      const headers = {
        'content-type': 'application/json',
        'content-length': payload.length,
        accept: wantStream ? 'text/event-stream' : 'application/json',
        'user-agent': 'aidevix-router/' + VERSION,
      };
      const key = keyOf(m);
      if (key) headers.authorization = 'Bearer ' + key;
      const lib = u.protocol === 'https:' ? https : http;
      let done = false;
      let timer = null;
      const finish = (v) => { if (done) return; done = true; if (timer) clearTimeout(timer); resolve(v); };
      const req = lib.request({
        protocol: u.protocol, hostname: u.hostname, port: u.port || undefined,
        path: u.pathname + u.search, method: 'POST', headers,
      }, (res) => {
        const status = res.statusCode || 0;
        if (status >= 200 && status < 300) {
          // Wait for the first body byte before committing to this model.
          const onData = (chunk) => {
            res.removeListener('end', onEnd);
            res.pause();
            finish({ kind: 'ok', res, firstChunk: chunk, status });
          };
          const onEnd = () => { finish({ kind: 'ok', res, firstChunk: null, status }); };
          res.once('data', onData);
          res.once('end', onEnd);
          res.once('error', () => finish({ kind: 'fail', reason: 'upstream stream error', headers: res.headers }));
          return;
        }
        const chunks = []; let size = 0;
        res.on('data', (c) => { if (size < 65536) { chunks.push(c); size += c.length; } });
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          const retry = status === 429 || status === 402 || status === 401 || status === 404 || status >= 500 ||
            (status >= 400 && QUOTA_RE.test(text));
          if (retry) {
            let msg = text;
            try { const j = JSON.parse(text); msg = (j.error && (j.error.message || j.error)) || j.message || text; } catch (_) { /* raw */ }
            return finish({ kind: 'fail', status, headers: res.headers, reason: 'HTTP ' + status + ': ' + String(typeof msg === 'string' ? msg : JSON.stringify(msg)).replace(/\s+/g, ' ').slice(0, 120) });
          }
          finish({ kind: 'pass', status, headers: res.headers, body: Buffer.concat(chunks) });
        });
        res.on('error', () => finish({ kind: 'fail', reason: 'HTTP ' + status + ' read error', headers: res.headers }));
      });
      req.on('error', (e) => finish({ kind: 'fail', reason: 'connection error: ' + (e.code || e.message) }));
      timer = setTimeout(() => {
        finish({ kind: 'fail', reason: 'timeout before first byte' });
        req.destroy();
      }, wantStream ? streamFirstByteMs : plainFirstByteMs);
      if (clientAbort) clientAbort(() => { if (!done) { done = true; clearTimeout(timer); req.destroy(); } });
      req.end(payload);
    });
  }

  // ---- request handling
  function sendJson(res, code, obj, extra) {
    const b = Buffer.from(JSON.stringify(obj));
    res.writeHead(code, Object.assign({ 'content-type': 'application/json', 'content-length': b.length }, extra || {}));
    res.end(b);
  }

  function readBody(req) {
    return new Promise((resolve, reject) => {
      const chunks = []; let size = 0;
      req.on('data', (c) => {
        size += c.length;
        if (size > MAX_BODY) { reject(new Error('body too large')); req.destroy(); return; }
        chunks.push(c);
      });
      req.on('end', () => resolve(Buffer.concat(chunks)));
      req.on('error', reject);
    });
  }

  async function chat(req, res) {
    let body;
    try { body = JSON.parse((await readBody(req)).toString('utf8') || '{}'); } catch (e) {
      return sendJson(res, 400, { error: { message: 'invalid JSON body', type: 'invalid_request_error' } });
    }
    if (!body || typeof body !== 'object') {
      return sendJson(res, 400, { error: { message: 'invalid request body', type: 'invalid_request_error' } });
    }
    const wantStream = body.stream === true;
    const requested = body.model;
    const t0 = now();
    const trail = [];
    let aborted = false;
    let abortFn = null;
    res.on('close', () => { if (!res.writableEnded) { aborted = true; if (abortFn) abortFn(); } });

    for (const m of chain(requested)) {
      if (aborted) return;
      if (!hasProvider(m)) continue;
      if (needsKey(m) && !keyOf(m)) continue;
      if (isCooling(m.id)) continue;
      st[m.id].total += 1;
      const r = await attempt(m, body, wantStream, (fn) => { abortFn = fn; });
      abortFn = null;
      if (aborted) { if (r.res) r.res.destroy(); return; }
      if (r.kind === 'ok') {
        markOk(m);
        const h = {};
        for (const k of Object.keys(r.res.headers)) {
          if (['connection', 'transfer-encoding', 'keep-alive', 'content-length'].includes(k)) continue;
          h[k] = r.res.headers[k];
        }
        h['x-aidevix-model'] = m.id;
        res.writeHead(r.status, h);
        log('model=' + (requested || 'auto') + ' served=' + m.id + ' status=' + r.status +
          (trail.length ? ' fallback=' + trail.join(',') : '') + ' stream=' + (wantStream ? 1 : 0) + ' ms=' + (now() - t0));
        if (!r.firstChunk) { res.end(); return; }
        res.write(r.firstChunk);
        r.res.on('error', () => res.destroy());
        r.res.pipe(res);
        r.res.resume();
        return;
      }
      if (r.kind === 'pass') {
        // Non-retryable client error (e.g. 400): hand it back untouched.
        st[m.id].failed += 1;
        log('model=' + (requested || 'auto') + ' served=' + m.id + ' status=' + r.status + ' passthrough' +
          (trail.length ? ' fallback=' + trail.join(',') : ''));
        const h = { 'content-type': r.headers['content-type'] || 'application/json', 'content-length': r.body.length, 'x-aidevix-model': m.id };
        res.writeHead(r.status, h);
        return res.end(r.body);
      }
      markFail(m, r.reason || 'failed', r.headers);
      trail.push(m.id + ':' + redact(r.reason || 'failed').replace(/[\s,]+/g, '_').slice(0, 60));
    }

    // Nobody could serve it.
    let soonest = Infinity;
    const details = [];
    for (const m of models) {
      if (!hasProvider(m)) continue;
      if (needsKey(m) && !keyOf(m)) { details.push({ id: m.id, state: 'no_key' }); continue; }
      if (isCooling(m.id)) {
        soonest = Math.min(soonest, st[m.id].until);
        details.push({ id: m.id, state: 'cooling', retry_after_s: Math.ceil((st[m.id].until - now()) / 1000), last_error: st[m.id].lastError });
      } else details.push({ id: m.id, state: 'ok' });
    }
    const extra = {};
    if (soonest !== Infinity) extra['retry-after'] = String(Math.max(1, Math.ceil((soonest - now()) / 1000)));
    log('model=' + (requested || 'auto') + ' served=none status=503' + (trail.length ? ' fallback=' + trail.join(',') : ''));
    sendJson(res, 503, {
      error: {
        message: 'aidevix-router: no free model is available right now (all cooling down, failed or missing a key). See /status.',
        type: 'aidevix_router_unavailable', models: details,
      },
    }, extra);
  }

  function chain(requested) { return chainFor(requested); }

  function statusObject() {
    const t = now();
    const list = models.map((m) => {
      const s = st[m.id];
      let state = 'ok';
      if (!hasProvider(m) || (needsKey(m) && !keyOf(m))) state = 'no_key';
      else if (s.until > t) state = 'cooling';
      return {
        id: m.id, label: m.label, provider: m.provider, model: m.model, priority: m.priority, state,
        cooldown_until: s.until > t ? new Date(s.until).toISOString() : null,
        cooldown_remaining_s: s.until > t ? Math.ceil((s.until - t) / 1000) : 0,
        failures: s.failures, last_error: s.lastError || null,
        requests: { total: s.total, ok: s.ok, failed: s.failed },
      };
    });
    const active = list.find((x) => x.state === 'ok');
    return {
      version: VERSION, uptime_s: Math.floor((t - startedAt) / 1000),
      active: active ? active.id : null,
      last_served: lastServed, last_served_at: lastServedAt ? new Date(lastServedAt).toISOString() : null,
      models: list,
    };
  }

  function handle(req, res) {
    const url = (req.url || '/').split('?')[0];
    if (req.method === 'GET' && url === '/health') return sendJson(res, 200, { ok: true, version: VERSION });
    if (req.method === 'GET' && url === '/status') return sendJson(res, 200, statusObject());
    if (req.method === 'GET' && (url === '/v1/models' || url === '/models')) {
      const data = [{ id: 'auto', object: 'model', created: 0, owned_by: 'aidevix' }];
      for (const m of models) data.push({ id: m.id, object: 'model', created: 0, owned_by: m.provider, name: m.label, context: m.context });
      return sendJson(res, 200, { object: 'list', data });
    }
    if (req.method === 'POST' && (url === '/v1/chat/completions' || url === '/chat/completions')) {
      chat(req, res).catch((e) => {
        log('internal error: ' + (e && e.message));
        if (!res.headersSent) sendJson(res, 500, { error: { message: 'router internal error', type: 'aidevix_router_error' } });
        else res.destroy();
      });
      return undefined;
    }
    return sendJson(res, 404, { error: { message: 'not found', type: 'not_found' } });
  }

  const server = http.createServer(handle);
  return { server, status: statusObject, state: st, handle, logPath, statePath };
}

// ---------------------------------------------------------------------- CLI

function fmtSecs(s) {
  if (s >= 3600) return Math.floor(s / 3600) + 'h' + String(Math.floor((s % 3600) / 60)).padStart(2, '0') + 'm';
  if (s >= 60) return Math.floor(s / 60) + 'm' + String(s % 60).padStart(2, '0') + 's';
  return s + 's';
}

function cmdStatus(port) {
  http.get({ host: '127.0.0.1', port, path: '/status', timeout: 3000 }, (res) => {
    let b = '';
    res.on('data', (c) => { b += c; });
    res.on('end', () => {
      let j;
      try { j = JSON.parse(b); } catch (_) { console.error('router: bad /status response'); process.exit(1); }
      console.log('aidevix router ' + j.version + '  127.0.0.1:' + port + '  up ' + fmtSecs(j.uptime_s));
      console.log('active: ' + (j.active || '-') + '   last served: ' + (j.last_served || '-'));
      console.log('');
      const rows = [['ID', 'PROVIDER', 'STATE', 'LEFT', 'OK/TOTAL', 'LAST ERROR']];
      for (const m of j.models) {
        rows.push([m.id, m.provider, m.state === 'no_key' ? 'no key' : m.state, m.cooldown_remaining_s ? fmtSecs(m.cooldown_remaining_s) : '-',
          m.requests.ok + '/' + m.requests.total, m.last_error ? m.last_error.slice(0, 50) : '']);
      }
      const w = rows[0].map((_, i) => Math.max(...rows.map((r) => String(r[i]).length)));
      for (const r of rows) console.log(r.map((c, i) => String(c).padEnd(w[i])).join('  ').trimEnd());
    });
  }).on('error', () => { console.error('router is not running on 127.0.0.1:' + port); process.exit(1); });
}

function main() {
  const port = parseInt(process.env.AIDEVIX_ROUTER_PORT || '4141', 10) || 4141;
  const cmd = process.argv[2] || 'serve';
  if (cmd === '--version') { console.log(VERSION); return; }
  if (cmd === 'status') return cmdStatus(port);
  if (cmd !== 'serve') { console.error('usage: aidevix-router.js [serve|status]'); process.exit(2); }

  const r = createRouter({});
  const stateDir = defaultStateDir();
  const pidFile = path.join(stateDir, 'router.pid');
  r.server.on('error', (e) => {
    console.error('router: cannot listen on 127.0.0.1:' + port + ' (' + e.code + ')');
    process.exit(1);
  });
  r.server.listen(port, '127.0.0.1', () => {
    try { fs.mkdirSync(stateDir, { recursive: true }); fs.writeFileSync(pidFile, String(process.pid)); } catch (_) { /* ignore */ }
    console.log('aidevix router listening on http://127.0.0.1:' + port + '/v1');
  });
  const bye = () => {
    try { if (fs.readFileSync(pidFile, 'utf8').trim() === String(process.pid)) fs.unlinkSync(pidFile); } catch (_) { /* ignore */ }
    process.exit(0);
  };
  process.on('SIGINT', bye);
  process.on('SIGTERM', bye);
}

module.exports = { createRouter, parseConf, loadCatalogue, parseResetSeconds, cooldownFromHeaders, VERSION };

if (require.main === module) main();
