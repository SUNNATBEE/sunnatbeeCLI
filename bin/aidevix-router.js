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
const crypto = require('crypto');
const { URL } = require('url');

const VERSION = '1.0.0';
const BASE_COOLDOWN_S = 60;
const SOFT_COOLDOWN_S = 30;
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
function parseResetSeconds(value, nowMs, guessMs) {
  if (value === undefined || value === null) return null;
  const s = String(value).trim();
  if (!s) return null;
  if (/^\d+(\.\d+)?$/.test(s)) {
    const n = parseFloat(s);
    if (n > 1e12) return Math.max(0, (n - nowMs) / 1000); // epoch ms
    if (n > 1e9) return Math.max(0, n - nowMs / 1000);    // epoch s
    // Ambiguous plain numbers: above 3600 they are read as MILLISECONDS (nobody asks a free
    // tier for >1h in seconds; a too-short cooldown self-corrects, a too-long one blocks a model).
    if (guessMs && n > 3600) return n / 1000;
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

/**
 * Seconds to cool down according to response headers, or null.
 * Retry-After wins when > 0 (a 0 never shadows a real reset). Among several
 * x-ratelimit-reset-* headers prefer those whose matching x-ratelimit-remaining-*
 * is 0 (the binding limit), otherwise take the largest.
 */
function cooldownFromHeaders(headers, nowMs) {
  const ra = parseResetSeconds(headers['retry-after'], nowMs, false); // always seconds per HTTP
  if (ra !== null && ra > 0) return ra;
  const all = []; const zero = [];
  for (const k of Object.keys(headers)) {
    if (!k.startsWith('x-ratelimit-reset')) continue;
    const v = parseResetSeconds(headers[k], nowMs, true); // vendor-specific: s or ms
    if (v === null || !(v > 0)) continue;
    all.push(v);
    const rem = headers['x-ratelimit-remaining' + k.slice('x-ratelimit-reset'.length)];
    if (rem !== undefined && Number(rem) === 0) zero.push(v);
  }
  const pool = zero.length ? zero : all;
  return pool.length ? Math.max.apply(null, pool) : null;
}

// A 400 is a client error (context_length_exceeded, invalid_request...) and is passed
// straight back. Only an explicit rate-limit / quota CODE on a 400 triggers fallback.
const LIMIT_CODE_RE = /rate.?limit|quota|insufficient_quota|too_many_requests|resource_exhausted/i;

/** Pull a short, safe error code (never the upstream message text) out of an error body. */
function errorCode(text) {
  try {
    const j = JSON.parse(text);
    const e = j && j.error;
    const raw = e && typeof e === 'object' ? (e.code !== undefined && e.code !== null ? e.code : e.type) : e;
    return String(raw === undefined || raw === null ? '' : raw).replace(/[^\w.:-]/g, '').slice(0, 40);
  } catch (_) { return ''; }
}

/** Inspect the head of an SSE body: 'wait' | 'ok' | { error: <code> }. */
function inspectStreamHead(buf, final) {
  const text = buf.toString('utf8');
  const lines = text.split('\n');
  if (!final) lines.pop(); // last piece may be incomplete
  for (const raw of lines) {
    const line = raw.trim();
    if (!line || line.startsWith(':') || /^(event|id|retry):/.test(line)) continue;
    if (line.startsWith('data:')) {
      const payload = line.slice(5).trim();
      if (payload === '[DONE]') return 'ok';
      try {
        const o = JSON.parse(payload);
        if (o && typeof o === 'object' && o.error) return { error: errorCode(payload) || 'error' };
      } catch (_) { /* not JSON: a normal chunk */ }
      return 'ok';
    }
    // Not SSE at all: maybe a plain JSON error body.
    try {
      const o = JSON.parse(text.trim());
      if (o && typeof o === 'object' && o.error) return { error: errorCode(text.trim()) || 'error' };
      return 'ok';
    } catch (_) { if (!final) return 'wait'; return 'ok'; }
  }
  return 'wait';
}

// ------------------------------------------------------------------- router

function createRouter(opts) {
  opts = opts || {};
  const env = opts.env || process.env;
  const cat = opts.catalogue || loadCatalogue(env);
  const providers = cat.providers;
  const models = cat.models.slice().sort((a, b) => a.priority - b.priority);
  const stateDir = opts.stateDir || defaultStateDir(env);
  const now = opts.now || (() => Date.now());
  const token = opts.token || '';
  const timeoutS = parseFloat(env.AIDEVIX_ROUTER_TIMEOUT) > 0 ? parseFloat(env.AIDEVIX_ROUTER_TIMEOUT) : 90;
  const plainMs = opts.plainMs || Math.round(timeoutS * 1000);
  const streamFirstMs = opts.firstByteMs || Math.min(30000, plainMs);
  const idleMs = opts.idleMs || 120000;
  const localS = parseFloat(env.AIDEVIX_ROUTER_LOCAL_TIMEOUT) > 0 ? parseFloat(env.AIDEVIX_ROUTER_LOCAL_TIMEOUT) : 300;
  const localMs = opts.localMs || Math.round(localS * 1000);
  const statePath = path.join(stateDir, 'router-state.json');
  const logPath = path.join(stateDir, 'router.log');
  const startedAt = now();
  const lastResortBusy = new Set(); // models with a last-resort attempt in flight (one at a time)

  const st = {};
  for (const m of models) {
    st[m.id] = { until: 0, failures: 0, lastError: '', total: 0, ok: 0, failed: 0, timedOut: false };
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
  // Local providers (Ollama, anything on loopback) prefill huge prompts slowly: they get a
  // long first-byte limit (AIDEVIX_ROUTER_LOCAL_TIMEOUT, default 300 s) and never escalate.
  // "Local" means the provider base URL host is localhost, 127.0.0.1 or ::1 - so a localhost
  // proxy in front of cloud models also gets the local (long, soft) timeouts.
  function isLocal(m) {
    if (opts.isLocal) return !!opts.isLocal(m); // test hook
    const p = providers[m.provider];
    if (!p) return false;
    try { const h = new URL(p.base).hostname.replace(/^\[|\]$/g, ''); return h === 'localhost' || h === '127.0.0.1' || h === '::1'; } catch (_) { return false; }
  }

  function redact(text) {
    let s = String(text || '');
    for (const p of Object.keys(providers)) {
      const k = providers[p].keyVar && env[providers[p].keyVar];
      if (k && k.length >= 6) s = s.split(k).join('***');
    }
    if (token) s = s.split(token).join('***');
    return s;
  }

  // ---- persistence (sanitised on load: a corrupt file must not block or crash anything)
  try {
    const saved = JSON.parse(fs.readFileSync(statePath, 'utf8'));
    const t0 = now();
    for (const id of Object.keys(saved.models || {})) {
      if (!st[id]) continue;
      const v = saved.models[id];
      let until = Number(v.until);
      if (!Number.isFinite(until) || until < 0) until = 0;
      until = Math.min(until, t0 + MAX_HONOURED_S * 1000);
      let fl = Number(v.failures);
      if (!Number.isFinite(fl) || fl < 0) fl = 0;
      st[id].until = until;
      st[id].failures = Math.min(Math.floor(fl), 20);
      st[id].lastError = String(v.lastError || '').slice(0, 200);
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

  function markFail(m, reason, headers, soft, timedOut) {
    const s = st[m.id];
    s.failed += 1;
    s.timedOut = !!timedOut;
    // A burst of concurrent failures must not compound: if the model is already
    // cooling, the first failure set the cooldown - keep it.
    if (s.until > now()) return;
    if (soft) {
      // Merely slow/silent: skip it briefly, no exponential escalation.
      s.until = now() + SOFT_COOLDOWN_S * 1000;
      s.lastError = redact(reason).slice(0, 200);
      persist();
      return;
    }
    s.failures += 1;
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
    s.timedOut = false;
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
   * Resolves one of
   *   { kind:'ok', status, headers, buffered }            whole body in memory (non-stream)
   *   { kind:'ok', status, headers, res, req, head }      stream committed after its first event
   *   { kind:'fail', reason, headers }                    try the next model
   *   { kind:'pass', status, headers, body }              client error, hand back untouched
   */
  function attempt(m, body, wantStream, onReq) {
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
      let cap = null;
      let gotHeaders = false;
      const loc = isLocal(m);
      const firstMs = loc ? localMs : streamFirstMs;
      const wholeMs = loc ? localMs : plainMs;
      const idleLim = loc ? Math.max(idleMs, localMs) : idleMs;
      const finish = (v) => { if (done) return; done = true; if (timer) clearTimeout(timer); if (cap) clearTimeout(cap); resolve(v); };
      // Liveness timer: ANY received byte (including SSE ":" keep-alives) re-arms it, so a
      // slow-but-alive model is never cut. Only a model that ANSWERED (headers) and then went
      // silent gets the SOFT cooldown; one that never answers at all is a normal failure
      // (growing cooldown), otherwise every request would keep waiting on a dead model.
      const arm = (ms, why) => {
        if (timer) clearTimeout(timer);
        timer = setTimeout(() => { finish({ kind: 'fail', soft: gotHeaders || loc, timedOut: gotHeaders || loc, reason: why }); req.destroy(); }, ms);
      };
      const req = lib.request({
        protocol: u.protocol, hostname: u.hostname.replace(/^\[|\]$/g, ''), port: u.port || undefined,
        path: u.pathname + u.search, method: 'POST', headers,
      }, (res) => {
        const status = res.statusCode || 0;
        gotHeaders = true;
        const ct = String(res.headers['content-type'] || '');
        // Headers arrived: the first-byte wait is over. From here only silence between
        // chunks counts (never a total time limit on a healthy answer).
        const streamMode = wantStream && !/json/i.test(ct);
        arm(streamMode ? firstMs : idleLim, streamMode ? 'timeout waiting for first event' : 'idle timeout');
        res.on('data', () => { if (!done) arm(streamMode ? firstMs : idleLim, streamMode ? 'timeout waiting for first event' : 'idle timeout'); });
        if (status >= 200 && status < 300) {
          if (!wantStream || /json/i.test(ct)) {
            // Buffer the whole body: a 200 may still carry {"error":...} (OpenRouter does this).
            const chunks = []; let size = 0;
            res.on('data', (c) => { size += c.length; if (size <= MAX_BODY) chunks.push(c); });
            res.on('end', () => {
              const buf = Buffer.concat(chunks);
              try {
                const o = JSON.parse(buf.toString('utf8'));
                if (o && typeof o === 'object' && !Array.isArray(o) && o.error && !o.choices) {
                  return finish({ kind: 'fail', headers: res.headers, reason: 'upstream error ' + (errorCode(buf.toString('utf8')) || 'unknown') });
                }
              } catch (_) { /* not JSON: pass through */ }
              finish({ kind: 'ok', status, headers: res.headers, buffered: buf });
            });
            res.on('error', () => finish({ kind: 'fail', reason: 'upstream read error' }));
            res.on('aborted', () => finish({ kind: 'fail', reason: 'upstream aborted' }));
            return;
          }
          // Stream: hold the bytes until the first real event proves this model works.
          let pending = Buffer.alloc(0);
          const verdict = (final) => {
            const v = inspectStreamHead(pending, final);
            if (v === 'wait' && pending.length > 1024 * 1024) return 'ok';
            return v;
          };
          const onData = (c) => {
            pending = Buffer.concat([pending, c]);
            const v = verdict(false);
            if (v === 'wait') return;
            res.removeListener('data', onData);
            res.removeListener('end', onEnd);
            if (v === 'ok') { res.pause(); return finish({ kind: 'ok', status, headers: res.headers, res, req, head: pending }); }
            res.destroy();
            finish({ kind: 'fail', reason: 'upstream error ' + v.error, headers: res.headers });
          };
          const onEnd = () => {
            const v = verdict(true);
            if (v !== 'ok' && v !== 'wait') return finish({ kind: 'fail', reason: 'upstream error ' + v.error, headers: res.headers });
            finish({ kind: 'ok', status, headers: res.headers, res, req, head: pending, ended: true });
          };
          res.on('data', onData);
          res.once('end', onEnd);
          res.once('error', () => finish({ kind: 'fail', reason: 'upstream stream error' }));
          return;
        }
        const chunks = []; let size = 0;
        res.on('data', (c) => { if (size < 65536) { chunks.push(c); size += c.length; } });
        res.on('end', () => {
          const raw = Buffer.concat(chunks);
          const text = raw.toString('utf8');
          const code = errorCode(text);
          let retry = status === 429 || status === 402 || status === 401 || status === 403 || status === 404 || status >= 500;
          if (!retry && status === 400 && LIMIT_CODE_RE.test(code)) retry = true;
          if (retry) return finish({ kind: 'fail', status, headers: res.headers, reason: 'HTTP ' + status + (code ? ' ' + code : '') });
          finish({ kind: 'pass', status, headers: res.headers, body: raw });
        });
        res.on('error', () => finish({ kind: 'fail', reason: 'HTTP ' + status + ' read error', headers: res.headers }));
      });
      req.on('error', (e) => finish({ kind: 'fail', reason: 'connection error: ' + (e.code || 'unknown') }));
      arm(wantStream ? firstMs : wholeMs, 'timeout before first byte');
      // Overall cap for a stream that only ever sends keep-alive comments.
      if (wantStream) cap = setTimeout(() => { finish({ kind: 'fail', soft: gotHeaders || loc, timedOut: gotHeaders || loc, reason: 'timeout before first event' }); req.destroy(); }, wholeMs);
      if (onReq) onReq(() => { if (!done) { done = true; clearTimeout(timer); if (cap) clearTimeout(cap); } req.destroy(); });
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

  function outHeaders(h, extra) {
    const out = {};
    for (const k of Object.keys(h)) {
      if (['connection', 'transfer-encoding', 'keep-alive', 'content-length'].includes(k)) continue;
      out[k] = h[k];
    }
    return Object.assign(out, extra || {});
  }

  async function chat(req, res) {
    let body;
    try { body = JSON.parse((await readBody(req)).toString('utf8') || '{}'); } catch (e) {
      return sendJson(res, 400, { error: { message: 'invalid JSON body', type: 'invalid_request_error' } });
    }
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return sendJson(res, 400, { error: { message: 'request body must be a JSON object', type: 'invalid_request_error' } });
    }
    const wantStream = body.stream === true;
    const requested = body.model;
    const t0 = now();
    const trail = [];
    let aborted = false;
    let abortFn = null;
    res.on('close', () => { if (!res.writableEnded) { aborted = true; if (abortFn) abortFn(); } });

    const tried = new Set();
    // One attempt on model m. 'done' = a response was sent (or the client left), 'next' = failed.
    const tryModel = async (m) => {
      tried.add(m.id);
      st[m.id].total += 1;
      const r = await attempt(m, body, wantStream, (fn) => { abortFn = fn; });
      abortFn = null;
      if (aborted) { if (r.res) r.res.destroy(); if (r.req) r.req.destroy(); return 'done'; }
      if (r.kind === 'ok') {
        markOk(m);
        log('model=' + (requested || 'auto') + ' served=' + m.id + ' status=' + r.status +
          (trail.length ? ' fallback=' + trail.join(',') : '') + ' stream=' + (wantStream ? 1 : 0) + ' ms=' + (now() - t0));
        if (r.buffered) {
          res.writeHead(r.status, outHeaders(r.headers, { 'content-length': r.buffered.length, 'x-aidevix-model': m.id }));
          res.end(r.buffered);
          return 'done';
        }
        res.writeHead(r.status, outHeaders(r.headers, { 'x-aidevix-model': m.id }));
        if (r.head && r.head.length) res.write(r.head);
        if (r.ended) { res.end(); return 'done'; }
        // Committed stream: tear everything down together, never leak the upstream socket.
        const kill = () => { r.res.destroy(); r.req.destroy(); };
        res.on('close', kill);
        r.res.on('error', () => res.destroy());
        r.res.on('close', () => { if (!res.writableEnded) res.destroy(); });
        r.res.setTimeout(isLocal(m) ? Math.max(idleMs, localMs) : idleMs, () => { log('served=' + m.id + ' idle timeout'); kill(); });
        r.res.pipe(res);
        r.res.resume();
        return 'done';
      }
      if (r.kind === 'pass') {
        // Client error (e.g. 400 context_length_exceeded): hand it back, no cooldown.
        log('model=' + (requested || 'auto') + ' served=' + m.id + ' status=' + r.status + ' passthrough' +
          (trail.length ? ' fallback=' + trail.join(',') : ''));
        res.writeHead(r.status, { 'content-type': r.headers['content-type'] || 'application/json', 'content-length': r.body.length, 'x-aidevix-model': m.id });
        res.end(r.body);
        return 'done';
      }
      markFail(m, r.reason || 'failed', r.headers, r.soft, r.timedOut);
      trail.push(m.id + ':' + redact(r.reason || 'failed').replace(/[\s,]+/g, '_').slice(0, 60));
      return 'next';
    };

    for (const m of chainFor(requested)) {
      if (aborted) return;
      if (!hasProvider(m)) continue;
      if (needsKey(m) && !keyOf(m)) continue;
      if (isCooling(m.id)) continue;
      if ((await tryModel(m)) === 'done') return;
    }

    // Last resort: everything is cooling or failed. A model that failed ONLY by timeout
    // (slow, not broken) deserves one more try - the one whose cooldown ends soonest and
    // that this request has not already tried. 404/401/429/5xx are never retried this way.
    if (!aborted) {
      const cands = models.filter((m) => hasProvider(m) && !(needsKey(m) && !keyOf(m)) &&
        isCooling(m.id) && st[m.id].timedOut && !tried.has(m.id) && !lastResortBusy.has(m.id)).sort((x, y) => st[x.id].until - st[y.id].until);
      if (cands.length) {
        const lr = cands[0];
        lastResortBusy.add(lr.id);
        let outcome;
        try { outcome = await tryModel(lr); } finally { lastResortBusy.delete(lr.id); }
        if (outcome === 'done') return;
      }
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
    const provs = Object.keys(providers).filter((n) => providers[n].keyVar)
      .map((n) => ({ name: n, key_var: providers[n].keyVar, has_key: !!(env[providers[n].keyVar] || '').trim() }));
    return {
      version: VERSION, uptime_s: Math.floor((t - startedAt) / 1000),
      active: active ? active.id : null,
      last_served: lastServed, last_served_at: lastServedAt ? new Date(lastServedAt).toISOString() : null,
      providers: provs,
      models: list,
    };
  }

  function loopbackHost(h) {
    const host = String(h || '').replace(/:\d+$/, '').replace(/^\[|\]$/g, '').toLowerCase();
    return host === '127.0.0.1' || host === 'localhost' || host === '::1';
  }

  function authorised(req) {
    if (!token) return true;
    const m = /^Bearer (.+)$/.exec(String(req.headers.authorization || ''));
    if (!m) return false;
    const a = Buffer.from(m[1]); const b = Buffer.from(token);
    return a.length === b.length && crypto.timingSafeEqual(a, b);
  }

  function handle(req, res) {
    // DNS-rebinding / CSRF guard: only loopback Host names, and never a browser Origin.
    if (!loopbackHost(req.headers.host) || req.headers.origin !== undefined) {
      return sendJson(res, 403, { error: { message: 'forbidden', type: 'forbidden' } });
    }
    const url = (req.url || '/').split('?')[0];
    if (req.method === 'GET' && url === '/health') {
      const a = req.socket.server && req.socket.server.address && req.socket.server.address();
      return sendJson(res, 200, { ok: true, service: 'aidevix-router', version: VERSION, pid: process.pid, port: a && a.port ? a.port : null });
    }
    if (!authorised(req)) return sendJson(res, 401, { error: { message: 'missing or invalid router token', type: 'unauthorized' } });
    if (req.method === 'GET' && url === '/status') return sendJson(res, 200, statusObject());
    if (req.method === 'POST' && url === '/shutdown' && token) {
      sendJson(res, 200, { ok: true });
      if (opts.onShutdown) setTimeout(opts.onShutdown, 20);
      return undefined;
    }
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

function readToken(stateDir) {
  try { return fs.readFileSync(path.join(stateDir, 'router.token'), 'utf8').trim(); } catch (_) { return ''; }
}

/** Minimal loopback HTTP call for the CLI subcommands. */
function call(port, method, urlPath, token, cb) {
  const headers = {};
  if (token) headers.authorization = 'Bearer ' + token;
  const req = http.request({ host: '127.0.0.1', port, path: urlPath, method, headers, timeout: 3000 }, (res) => {
    let b = '';
    res.on('data', (c) => { b += c; });
    res.on('end', () => cb(null, res.statusCode, b));
  });
  req.on('error', (e) => cb(e));
  req.on('timeout', () => req.destroy(new Error('timeout')));
  req.end();
}

function cmdStatus(port) {
  const sd = defaultStateDir();
  call(port, 'GET', '/status', readToken(sd), (err, code, b) => {
    if (err) { console.error('router is not running on 127.0.0.1:' + port); process.exit(1); }
    let j;
    try { j = JSON.parse(b); } catch (_) { console.error('router: bad /status response (HTTP ' + code + ')'); process.exit(1); }
    if (code !== 200) { console.error('router: HTTP ' + code + ' (token mismatch? try: aidevix --router restart)'); process.exit(1); }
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
    // Keys are read from the environment when the router STARTS: flag any drift.
    const drift = (j.providers || []).filter((p) => p.has_key !== !!(process.env[p.key_var] || '').trim());
    if (drift.length) {
      console.log('');
      for (const p of drift) {
        console.log('note: ' + p.key_var + ' is ' + (p.has_key ? 'set in the router but not in this shell' : 'set in this shell but NOT in the running router'));
      }
      console.log('run: aidevix --router restart');
    }
  });
}

function cmdPing(port) {
  call(port, 'GET', '/health', '', (err, code, b) => {
    if (err || code !== 200) process.exit(1);
    process.stdout.write(b + '\n');
  });
}

function cmdShutdown(port) {
  call(port, 'POST', '/shutdown', readToken(defaultStateDir()), (err, code) => {
    if (err || code !== 200) process.exit(1);
  });
}

function main() {
  const port = parseInt(process.env.AIDEVIX_ROUTER_PORT || '4141', 10) || 4141;
  const cmd = process.argv[2] || 'serve';
  if (cmd === '--version') { console.log(VERSION); return; }
  if (cmd === 'status') return cmdStatus(port);
  if (cmd === 'ping') return cmdPing(port);
  if (cmd === 'shutdown') return cmdShutdown(port);
  if (cmd !== 'serve') { console.error('usage: aidevix-router.js [serve|status|ping|shutdown]'); process.exit(2); }

  const stateDir = defaultStateDir();
  const pidFile = path.join(stateDir, 'router.pid');
  const tokenFile = path.join(stateDir, 'router.token');
  // Reuse an existing token (read-only here) so agents that are already open keep
  // working across a restart; generate one only when none exists.
  const existing = readToken(stateDir);
  const token = /^[0-9a-f]{32,}$/.test(existing) ? existing : crypto.randomBytes(24).toString('hex');
  const cleanup = () => {
    try { if (fs.readFileSync(pidFile, 'utf8').trim().split(/\s+/)[0] === String(process.pid)) fs.unlinkSync(pidFile); } catch (_) { /* ignore */ }
  };
  const bye = () => { cleanup(); process.exit(0); };
  const r = createRouter({ token, onShutdown: bye });
  // On the error path (e.g. EADDRINUSE because another router runs) NOTHING on disk is touched.
  r.server.on('error', (e) => {
    console.error('router: cannot listen on 127.0.0.1:' + port + ' (' + e.code + ')');
    process.exit(1);
  });
  const writeAtomic = (file, data, mode) => {
    const tmp = file + '.' + process.pid + '.tmp';
    fs.writeFileSync(tmp, data, { mode });
    try { fs.chmodSync(tmp, mode); } catch (_) { /* windows */ }
    fs.renameSync(tmp, file);
  };
  // Token + pidfile are written only once we really own the port. The callback is
  // synchronous, so /health can never answer before the token is readable.
  r.server.listen(port, '127.0.0.1', () => {
    try {
      fs.mkdirSync(stateDir, { recursive: true });
      if (readToken(stateDir) !== token) writeAtomic(tokenFile, token, 0o600);
      writeAtomic(pidFile, process.pid + ' ' + port, 0o644);
    } catch (e) { console.error('router: cannot write state: ' + e.message); process.exit(1); }
    console.log('aidevix router listening on http://127.0.0.1:' + port + '/v1');
  });
  process.on('SIGINT', bye);
  process.on('SIGTERM', bye);
}

module.exports = { createRouter, parseConf, loadCatalogue, parseResetSeconds, cooldownFromHeaders, inspectStreamHead, VERSION };

if (require.main === module) main();
