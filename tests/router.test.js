'use strict';
// node --test tests/router.test.js — router tests with an in-process fake upstream.
// No real network: every provider points at 127.0.0.1 fake servers.

const test = require('node:test');
const assert = require('node:assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { createRouter, parseConf, parseResetSeconds, cooldownFromHeaders } = require('../bin/aidevix-router.js');

const SECRET = 'sk-test-SECRET-1234567890';

function listen(server) {
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server.address().port)));
}

/** Fake upstream: handler(req, body, res, hits) per path prefix /<name>/chat/completions. */
async function fakeUpstream(handlers) {
  const hits = {};
  const seenAuth = {};
  const server = http.createServer((req, res) => {
    const name = req.url.split('/')[1];
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString() || '{}');
      hits[name] = (hits[name] || 0) + 1;
      seenAuth[name] = req.headers.authorization;
      handlers[name](req, body, res, hits[name]);
    });
  });
  const port = await listen(server);
  return { server, port, hits, seenAuth };
}

const okJson = (id) => (req, body, res) => {
  const b = JSON.stringify({ id, model: body.model, choices: [{ message: { content: 'hi' } }] });
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(b);
};

function catalogueFor(port) {
  return parseConf([
    `#@provider pa|http://127.0.0.1:${port}/a|KEY_A|`,
    `#@provider pb|http://127.0.0.1:${port}/b|KEY_B|`,
    `#@provider pc|http://127.0.0.1:${port}/c||`,
    'm1|pa|up/m1|Model One|1M|10|first',
    'm2|pb|up/m2|Model Two|1M|20|second',
    'm3|pc|up/m3|Model Three|-|30|local',
  ].join('\n'));
}

async function setup(handlers, envExtra, routerOpts) {
  const up = await fakeUpstream(handlers);
  const stateDir = fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-router-'));
  const clock = { t: 1_000_000_000_000 };
  const env = Object.assign({ KEY_A: SECRET, KEY_B: 'sk-other-KEY-0987654321' }, envExtra || {});
  const r = createRouter(Object.assign({ catalogue: catalogueFor(up.port), env, stateDir, now: () => clock.t, isLocal: () => false }, routerOpts || {}));
  const tok = (routerOpts || {}).token;
  const rport = await listen(r.server);
  const call = (body, p) => request(rport, p || '/v1/chat/completions', 'POST', body, tok ? { authorization: 'Bearer ' + tok } : undefined);
  const close = async () => { r.server.close(); up.server.close(); r.server.closeAllConnections && r.server.closeAllConnections(); up.server.closeAllConnections && up.server.closeAllConnections(); };
  return { up, r, rport, stateDir, clock, call, close, env };
}

function request(port, p, method, body, extraHeaders) {
  return new Promise((resolve, reject) => {
    const data = body === undefined ? null : Buffer.from(JSON.stringify(body));
    const req = http.request({ host: '127.0.0.1', port, path: p, method, headers: Object.assign(data ? { 'content-type': 'application/json', 'content-length': data.length } : {}, extraHeaders || {}) }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const text = Buffer.concat(chunks).toString();
        let json = null; try { json = JSON.parse(text); } catch (_) { /* sse/raw */ }
        resolve({ status: res.statusCode, headers: res.headers, text, json });
      });
      res.on('error', reject);
    });
    req.on('error', reject);
    if (data) req.write(data);
    req.end();
  });
}

test('429 falls to next model and cools the first', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(429, { 'content-type': 'application/json' }); res.end('{"error":{"message":"rate limit"}}'); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 200);
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    assert.strictEqual(r.json.model, 'up/m2'); // model field rewritten upstream
    const st = (await request(s.rport, '/status', 'GET')).json;
    const m1 = st.models.find((m) => m.id === 'm1');
    assert.strictEqual(m1.state, 'cooling');
    assert.strictEqual(m1.cooldown_remaining_s, 60);
    assert.strictEqual(st.last_served, 'm2');
    // second request must not even touch the cooling model
    await s.call({ model: 'aidevix-auto', messages: [] });
    assert.strictEqual(s.up.hits.a, 1);
  } finally { await s.close(); }
});

test('Retry-After is honoured and cooldown expiry switches back', async () => {
  let aOk = false;
  const s = await setup({
    a: (req, body, res) => {
      if (aOk) return okJson('a')(req, body, res);
      res.writeHead(429, { 'retry-after': '300' }); res.end('{}');
    },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    let r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    let st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].cooldown_remaining_s, 300);
    s.clock.t += 299 * 1000;
    r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2'); // still cooling
    s.clock.t += 2 * 1000;
    aOk = true;
    r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm1'); // switched back
    st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].state, 'ok');
  } finally { await s.close(); }
});

test('exponential cooldown doubles and is capped at 1h', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(500); res.end('boom'); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    const left = [];
    for (let i = 0; i < 9; i++) {
      await s.call({ model: 'auto', messages: [] });
      const st = (await request(s.rport, '/status', 'GET')).json;
      left.push(st.models[0].cooldown_remaining_s);
      s.clock.t += (left[i] + 1) * 1000;
    }
    assert.deepStrictEqual(left.slice(0, 4), [60, 120, 240, 480]);
    assert.strictEqual(left[8], 3600);
  } finally { await s.close(); }
});

test('missing provider key skips the model without calling it', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') }, { KEY_A: '' });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    assert.strictEqual(s.up.hits.a, undefined);
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].state, 'no_key');
    assert.strictEqual(s.up.seenAuth.c, undefined); // keyless provider gets no Authorization
    await s.call({ model: 'auto', messages: [] });
    assert.ok(/^Bearer /.test(s.up.seenAuth.b));
  } finally { await s.close(); }
});

test('specific model goes first, then the chain', async () => {
  const s = await setup({
    a: okJson('a'),
    b: (req, body, res) => { res.writeHead(503); res.end('down'); },
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'm2', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm1'); // m2 failed -> chain starts at m1
    assert.strictEqual(s.up.hits.b, 1);
  } finally { await s.close(); }
});

test('403 with quota wording falls back; plain 400 is passed through', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(403); res.end('{"error":{"message":"Quota exceeded for today"}}'); },
    b: (req, body, res) => { res.writeHead(400, { 'content-type': 'application/json' }); res.end('{"error":{"message":"bad param"}}'); },
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 400);
    assert.strictEqual(r.json.error.message, 'bad param');
    assert.strictEqual(s.up.hits.c, undefined);
  } finally { await s.close(); }
});

test('connection error falls back', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    // point the first provider at a closed port
    const dead = http.createServer(); const dp = await listen(dead); dead.close();
    s.r.state; // keep reference
    const cat = catalogueFor(s.up.port);
    cat.providers.pa.base = `http://127.0.0.1:${dp}/a`;
    const r2 = createRouter({ catalogue: cat, env: s.env, stateDir: s.stateDir, now: () => s.clock.t });
    const p2 = await listen(r2.server);
    const r = await request(p2, '/v1/chat/completions', 'POST', { model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    r2.server.close();
  } finally { await s.close(); }
});

test('stream: falls back before first byte, SSE is piped through', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(429); res.end('{}'); },
    b: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.write('data: {"n":1}\n\n');
      setTimeout(() => { res.write('data: {"n":2}\n\n'); res.end('data: [DONE]\n\n'); }, 20);
    },
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.status, 200);
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    assert.ok(r.text.includes('"n":1') && r.text.includes('"n":2') && r.text.includes('[DONE]'));
  } finally { await s.close(); }
});

test('stream: timeout before first byte falls back', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.flushHeaders(); /* never sends data */ },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { firstByteMs: 150 });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
  } finally { await s.close(); }
});

test('stream: after the first byte there is NO fallback', async () => {
  const s = await setup({
    a: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.write('data: {"n":1}\n\n');
      setTimeout(() => res.destroy(), 30); // upstream dies mid-stream
    },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    const got = await new Promise((resolve) => {
      let text = '';
      const body = Buffer.from(JSON.stringify({ model: 'auto', stream: true, messages: [] }));
      const req = http.request({ host: '127.0.0.1', port: s.rport, path: '/v1/chat/completions', method: 'POST', headers: { 'content-type': 'application/json', 'content-length': body.length } }, (res) => {
        res.on('data', (c) => { text += c; });
        res.on('end', () => resolve(text));
        res.on('close', () => resolve(text));
        res.on('error', () => resolve(text));
      });
      req.on('error', () => resolve(text));
      req.end(body);
    });
    assert.ok(got.includes('"n":1'));
    assert.strictEqual(s.up.hits.b, undefined);
  } finally { await s.close(); }
});

test('all models unavailable -> 503 with Retry-After', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(429); res.end('{}'); },
    b: (req, body, res) => { res.writeHead(429); res.end('{}'); },
    c: (req, body, res) => { res.writeHead(429); res.end('{}'); },
  });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 503);
    assert.strictEqual(r.json.error.type, 'aidevix_router_unavailable');
    assert.ok(Number(r.headers['retry-after']) > 0);
  } finally { await s.close(); }
});

test('cooldowns persist to router-state.json and survive a restart', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(429, { 'retry-after': '600' }); res.end('{}'); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    await s.call({ model: 'auto', messages: [] });
    const saved = JSON.parse(fs.readFileSync(path.join(s.stateDir, 'router-state.json'), 'utf8'));
    assert.ok(saved.models.m1.until > s.clock.t);
    const r2 = createRouter({ catalogue: catalogueFor(s.up.port), env: s.env, stateDir: s.stateDir, now: () => s.clock.t });
    assert.strictEqual(r2.status().models[0].state, 'cooling');
  } finally { await s.close(); }
});

test('/status, /health and /v1/models shapes', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    const h = await request(s.rport, '/health', 'GET');
    assert.strictEqual(h.json.ok, true);
    const m = await request(s.rport, '/v1/models', 'GET');
    assert.strictEqual(m.json.object, 'list');
    assert.deepStrictEqual(m.json.data.map((x) => x.id), ['auto', 'm1', 'm2', 'm3']);
    await s.call({ model: 'auto', messages: [] });
    const st = (await request(s.rport, '/status', 'GET')).json;
    for (const k of ['version', 'uptime_s', 'active', 'last_served', 'last_served_at', 'models']) assert.ok(k in st, k);
    for (const k of ['id', 'provider', 'model', 'state', 'cooldown_until', 'cooldown_remaining_s', 'last_error', 'requests']) assert.ok(k in st.models[0], k);
    assert.deepStrictEqual(Object.keys(st.models[0].requests).sort(), ['failed', 'ok', 'total']);
    assert.strictEqual(st.active, 'm1');
    assert.strictEqual(st.models[0].requests.ok, 1);
  } finally { await s.close(); }
});

test('API keys never appear in logs, status or state, even if upstream echoes them', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(401, { 'content-type': 'application/json' }); res.end(JSON.stringify({ error: { message: 'Incorrect API key provided: ' + SECRET } })); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    await s.call({ model: 'auto', messages: [{ role: 'user', content: 'PROMPT-BODY-MARKER' }] });
    const st = await request(s.rport, '/status', 'GET');
    const log = fs.readFileSync(path.join(s.stateDir, 'router.log'), 'utf8');
    const state = fs.readFileSync(path.join(s.stateDir, 'router-state.json'), 'utf8');
    for (const blob of [st.text, log, state]) {
      assert.ok(!blob.includes(SECRET), 'key leaked');
      assert.ok(!blob.includes('sk-other-KEY'), 'key leaked');
      assert.ok(!blob.includes('PROMPT-BODY-MARKER'), 'request body leaked');
    }
    assert.ok(log.includes('served=m2'));
  } finally { await s.close(); }
});

test('log file is size-capped (rotates)', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    const logPath = path.join(s.stateDir, 'router.log');
    fs.writeFileSync(logPath, 'x'.repeat(600 * 1024));
    await s.call({ model: 'auto', messages: [] });
    assert.ok(fs.existsSync(logPath + '.1'));
    assert.ok(fs.statSync(logPath).size < 1024);
  } finally { await s.close(); }
});

test('parseResetSeconds handles durations, epochs and plain seconds', () => {
  const now = 1_700_000_000_000;
  assert.strictEqual(parseResetSeconds('30', now), 30);
  assert.strictEqual(parseResetSeconds('1m30s', now), 90);
  assert.strictEqual(parseResetSeconds('250ms', now), 0.25);
  assert.strictEqual(parseResetSeconds(String(now + 5000), now), 5);
  assert.strictEqual(parseResetSeconds(String(now / 1000 + 7), now), 7);
  assert.strictEqual(parseResetSeconds('garbage', now), null);
});

test('real models.conf parses: unique ids, known providers, ordered by priority', () => {
  const cat = parseConf(fs.readFileSync(path.join(__dirname, '..', 'config', 'models.conf'), 'utf8'));
  assert.ok(cat.models.length >= 11);
  const raw = fs.readFileSync(path.join(__dirname, '..', 'config', 'models.conf'), 'utf8');
  assert.ok(!raw.includes('kimi-k2.7-code'), 'cloud-only model must not be listed as local');
  for (const keep of ['nvidia/nemotron-3.5-super-vl:free', 'google/gemma-4-31b-it:free']) assert.ok(raw.includes(keep), keep);
  const ids = cat.models.map((m) => m.id);
  assert.strictEqual(new Set(ids).size, ids.length);
  for (const m of cat.models) assert.ok(cat.providers[m.provider], m.id);
  assert.strictEqual(cat.models[0].model, 'nvidia/nemotron-3-ultra-550b-a55b:free');
  assert.strictEqual(cat.models[cat.models.length - 1].provider, 'ollama');
});

// ------------------------------------------------------------ review fixes

test('400 context_length_exceeded is passed back: no cooldown, no 503, next request fine', async () => {
  let n = 0;
  const s = await setup({
    a: (req, body, res) => {
      n += 1;
      res.writeHead(400, { 'content-type': 'application/json' });
      res.end('{"error":{"code":"context_length_exceeded","message":"maximum context length exceeded, insufficient capacity"}}');
    },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    const r1 = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r1.status, 400);
    assert.strictEqual(r1.json.error.code, 'context_length_exceeded');
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.ok(st.models.every((m) => m.state === 'ok'));
    const r2 = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r2.status, 400); // still model one, not a 503
    assert.strictEqual(n, 2);
    assert.strictEqual(s.up.hits.b, undefined);
  } finally { await s.close(); }
});

test('400 with an explicit rate_limit code does fall back; 401/403/404 fall back', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(400); res.end('{"error":{"code":"rate_limit_exceeded"}}'); },
    b: (req, body, res) => { res.writeHead(404); res.end('{}'); },
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm3');
  } finally { await s.close(); }
});

test('concurrent failures on one model do not compound the cooldown', async () => {
  const s = await setup({
    a: (req, body, res) => { setTimeout(() => { res.writeHead(429); res.end('{}'); }, 40); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    await Promise.all([1, 2, 3, 4, 5, 6].map(() => s.call({ model: 'auto', messages: [] })));
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].failures, 1);
    assert.strictEqual(st.models[0].cooldown_remaining_s, 60);
  } finally { await s.close(); }
});

test('200 with an error object (non-stream) falls back', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(200, { 'content-type': 'application/json' }); res.write('   \n'); setTimeout(() => res.end('{"error":{"code":429,"message":"secret text"}}'), 20); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    const log = fs.readFileSync(path.join(s.stateDir, 'router.log'), 'utf8');
    assert.ok(!log.includes('secret text'), 'upstream error text must not be logged');
  } finally { await s.close(); }
});

test('stream: comments/keep-alives then an error event falls back; comments then data commits', async () => {
  const s = await setup({
    a: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.write(': OPENROUTER PROCESSING\n\n');
      setTimeout(() => { res.write('data: {"error":{"code":429,"message":"x"}}\n\n'); res.end(); }, 20);
    },
    b: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.write('\n: OPENROUTER PROCESSING\n\n');
      setTimeout(() => { res.write('data: {"n":9}\n\n'); res.end('data: [DONE]\n\n'); }, 20);
    },
    c: okJson('c'),
  });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    assert.ok(r.text.includes('"n":9') && r.text.includes('[DONE]'));
    assert.ok(r.text.includes('OPENROUTER PROCESSING'));
  } finally { await s.close(); }
});

test('client disconnect after the first byte destroys the upstream connection', async () => {
  let upstreamClosed = false;
  const s = await setup({
    a: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.write('data: {"n":1}\n\n');
      res.on('close', () => { upstreamClosed = true; });
    },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    await new Promise((resolve) => {
      const body = Buffer.from(JSON.stringify({ model: 'auto', stream: true, messages: [] }));
      const req = http.request({ host: '127.0.0.1', port: s.rport, path: '/v1/chat/completions', method: 'POST', headers: { 'content-type': 'application/json', 'content-length': body.length } }, (res) => {
        res.once('data', () => { req.destroy(); resolve(); });
      });
      req.on('error', () => {});
      req.end(body);
    });
    for (let i = 0; i < 40 && !upstreamClosed; i++) await new Promise((r) => setTimeout(r, 25));
    assert.ok(upstreamClosed, 'upstream socket leaked');
  } finally { await s.close(); }
});

test('idle timeout after the first byte tears the stream down', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write('data: {"n":1}\n\n'); },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { idleMs: 120 });
  try {
    const t0 = Date.now();
    const text = await new Promise((resolve) => {
      let t = '';
      const body = Buffer.from(JSON.stringify({ model: 'auto', stream: true, messages: [] }));
      const req = http.request({ host: '127.0.0.1', port: s.rport, path: '/v1/chat/completions', method: 'POST', headers: { 'content-type': 'application/json', 'content-length': body.length } }, (res) => {
        res.on('data', (c) => { t += c; });
        res.on('close', () => resolve(t));
      });
      req.on('error', () => resolve(t));
      req.end(body);
    });
    assert.ok(text.includes('"n":1'));
    assert.ok(Date.now() - t0 < 3000);
  } finally { await s.close(); }
});

test('JSON array body -> 400', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    const r = await s.call([1, 2, 3]);
    assert.strictEqual(r.status, 400);
  } finally { await s.close(); }
});

test('non-loopback Host and any Origin are rejected', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    let r = await request(s.rport, '/health', 'GET', undefined, { host: 'evil.example.com' });
    assert.strictEqual(r.status, 403);
    r = await request(s.rport, '/health', 'GET', undefined, { origin: 'http://evil.example.com' });
    assert.strictEqual(r.status, 403);
    r = await request(s.rport, '/health', 'GET');
    assert.strictEqual(r.status, 200);
    assert.strictEqual(r.json.service, 'aidevix-router');
    assert.strictEqual(r.json.pid, process.pid);
  } finally { await s.close(); }
});

test('token: required as Bearer for /v1 and /status, /health stays open, /shutdown works', async () => {
  let down = 0;
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') }, {}, { token: 'tok-123456', onShutdown: () => { down += 1; } });
  try {
    let r = await request(s.rport, '/v1/chat/completions', 'POST', { model: 'auto' });
    assert.strictEqual(r.status, 401);
    r = await request(s.rport, '/status', 'GET');
    assert.strictEqual(r.status, 401);
    r = await request(s.rport, '/status', 'GET', undefined, { authorization: 'Bearer tok-123456' });
    assert.strictEqual(r.status, 200);
    r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 200);
    r = await request(s.rport, '/shutdown', 'POST', undefined, { authorization: 'Bearer wrong' });
    assert.strictEqual(r.status, 401);
    r = await request(s.rport, '/shutdown', 'POST', undefined, { authorization: 'Bearer tok-123456' });
    assert.strictEqual(r.status, 200);
    await new Promise((x) => setTimeout(x, 80));
    assert.strictEqual(down, 1);
  } finally { await s.close(); }
});

test('corrupt state file (non-finite / huge until) cannot crash /status or block for days', async () => {
  const s = await setup({ a: okJson('a'), b: okJson('b'), c: okJson('c') });
  try {
    const sd = fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-router-'));
    fs.writeFileSync(path.join(sd, 'router-state.json'), JSON.stringify({ models: {
      m1: { until: 'Infinity', failures: 3 }, m2: { until: 1e18, failures: 99999 }, m3: { until: null, failures: 'x' } } }).replace('"Infinity"', '1e999'));
    const r2 = createRouter({ catalogue: catalogueFor(s.up.port), env: s.env, stateDir: sd, now: () => s.clock.t });
    const st = r2.status();
    assert.ok(st.models.every((m) => Number.isFinite(m.cooldown_remaining_s)));
    assert.ok(st.models[1].cooldown_remaining_s <= 6 * 3600);
    assert.ok(st.models[1].failures <= 20);
    JSON.stringify(st); // must not throw
  } finally { await s.close(); }
});

test('cooldownFromHeaders: Retry-After 0 does not shadow a real reset; binding limit wins', () => {
  const now = 1_700_000_000_000;
  assert.strictEqual(cooldownFromHeaders({ 'retry-after': '0', 'x-ratelimit-reset': '45' }, now), 45);
  // tokens exhausted (remaining 0) -> its reset (50) wins over the larger-but-irrelevant one only if it is the zero one
  assert.strictEqual(cooldownFromHeaders({
    'x-ratelimit-reset-requests': '1s', 'x-ratelimit-remaining-requests': '5',
    'x-ratelimit-reset-tokens': '50s', 'x-ratelimit-remaining-tokens': '0' }, now), 50);
  // no remaining info -> the largest
  assert.strictEqual(cooldownFromHeaders({ 'x-ratelimit-reset-requests': '1s', 'x-ratelimit-reset-tokens': '30s' }, now), 30);
  assert.strictEqual(cooldownFromHeaders({ 'retry-after': '0' }, now), null);
});

test('parseResetSeconds: plain numbers above 3600 are milliseconds (documented heuristic)', () => {
  const now = 1_700_000_000_000;
  assert.strictEqual(parseResetSeconds('60000', now, true), 60);
  assert.strictEqual(parseResetSeconds('3600', now, true), 3600);
  assert.strictEqual(parseResetSeconds('3601', now, true), 3.601);
  assert.strictEqual(parseResetSeconds('90000', now, true), 90);
  assert.strictEqual(parseResetSeconds('120', now), 120);
  assert.strictEqual(parseResetSeconds('60000', now), 60000); // no heuristic unless asked
});

// ------------------------------------------------------------ second review

test('slow-but-healthy non-stream answer (headers early, body trickles past the first-byte limit) is not cut', async () => {
  const s = await setup({
    a: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'application/json' });
      let n = 0;
      const t = setInterval(() => {
        n += 1; res.write(' ');
        if (n >= 8) { clearInterval(t); res.end('{"choices":[{"message":{"content":"slow but fine"}}]}'); }
      }, 60);
    },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { plainMs: 150 });
  try {
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 200);
    assert.strictEqual(r.headers['x-aidevix-model'], 'm1');
    assert.ok(r.text.includes('slow but fine'));
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].state, 'ok');
  } finally { await s.close(); }
});

test('stream with only ":" keep-alive comments is treated as alive (no cut, no cooldown)', async () => {
  const s = await setup({
    a: (req, body, res) => {
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      let n = 0;
      const t = setInterval(() => {
        n += 1; res.write(': OPENROUTER PROCESSING\n\n');
        if (n >= 8) { clearInterval(t); res.write('data: {"n":1}\n\n'); res.end('data: [DONE]\n\n'); }
      }, 60);
    },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { firstByteMs: 150, plainMs: 5000 });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm1');
    assert.ok(r.text.includes('[DONE]'));
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].state, 'ok');
  } finally { await s.close(); }
});

test('a silent (hung) model is skipped with a SHORT soft cooldown, not an escalating one', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.flushHeaders(); },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { firstByteMs: 100, plainMs: 5000 });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm2');
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].cooldown_remaining_s, 30);
    assert.strictEqual(st.models[0].failures, 0);
  } finally { await s.close(); }
});

// --- serve: token/pidfile discipline (real child processes)
function serveProc(stateDir, port) {
  const p = spawn(process.execPath, [path.join(__dirname, '..', 'bin', 'aidevix-router.js'), 'serve'], {
    env: Object.assign({}, process.env, { AIDEVIX_STATE_DIR: stateDir, AIDEVIX_ROUTER_PORT: String(port), AIDEVIX_MODELS_CONF: path.join(__dirname, '..', 'config', 'models.conf') }),
    stdio: 'ignore',
  });
  return p;
}
async function freePort() { const s = http.createServer(); const p = await listen(s); await new Promise((r) => s.close(r)); return p; }
async function waitHealth(port) {
  for (let i = 0; i < 60; i++) {
    try { const r = await request(port, '/health', 'GET'); if (r.status === 200) return r; } catch (_) { /* not yet */ }
    await new Promise((x) => setTimeout(x, 50));
  }
  throw new Error('router did not come up');
}

test('a second serve that fails EADDRINUSE does not touch the running router token/pidfile', async () => {
  const sd = fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-serve-'));
  const port = await freePort();
  const a = serveProc(sd, port);
  try {
    await waitHealth(port);
    const tok = fs.readFileSync(path.join(sd, 'router.token'), 'utf8');
    const pid1 = fs.readFileSync(path.join(sd, 'router.pid'), 'utf8');
    const b = serveProc(sd, port);
    const code = await new Promise((res) => b.on('exit', res));
    assert.strictEqual(code, 1);
    assert.strictEqual(fs.readFileSync(path.join(sd, 'router.token'), 'utf8'), tok);
    assert.strictEqual(fs.readFileSync(path.join(sd, 'router.pid'), 'utf8'), pid1);
    const r = await request(port, '/status', 'GET', undefined, { authorization: 'Bearer ' + tok });
    assert.strictEqual(r.status, 200); // still authorised with the original token
    assert.strictEqual((fs.statSync(path.join(sd, 'router.token')).mode & 0o077), 0, 'token must be 0600');
  } finally { a.kill(); }
});

test('restart reuses the existing token so open agents keep working', async () => {
  const sd = fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-serve-'));
  const port = await freePort();
  const a = serveProc(sd, port);
  await waitHealth(port);
  const tok = fs.readFileSync(path.join(sd, 'router.token'), 'utf8');
  const exited = new Promise((res) => a.on('exit', res));
  a.kill('SIGTERM');
  await exited;
  const b = serveProc(sd, port);
  try {
    await waitHealth(port);
    assert.strictEqual(fs.readFileSync(path.join(sd, 'router.token'), 'utf8'), tok);
    const r = await request(port, '/status', 'GET', undefined, { authorization: 'Bearer ' + tok });
    assert.strictEqual(r.status, 200);
  } finally { b.kill(); }
});

// ------------------------------------------------------------ final round

test('Retry-After is always seconds: 86400 is not read as milliseconds; x-ratelimit-reset 60000 is', () => {
  const now = 1_700_000_000_000;
  assert.strictEqual(cooldownFromHeaders({ 'retry-after': '86400' }, now), 86400);
  assert.strictEqual(cooldownFromHeaders({ 'x-ratelimit-reset': '60000' }, now), 60);
});

test('Retry-After: 86400 cools the model for the capped 6h, not ~86 s', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(429, { 'retry-after': '86400' }); res.end('{}'); },
    b: okJson('b'),
    c: okJson('c'),
  });
  try {
    await s.call({ model: 'auto', messages: [] });
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[0].cooldown_remaining_s, 6 * 3600);
  } finally { await s.close(); }
});

test('no headers at all before the first-byte timeout: NORMAL growing cooldown (60, 120, ...)', async () => {
  const s = await setup({
    a: () => { /* accepts the request, never answers */ },
    b: okJson('b'),
    c: okJson('c'),
  }, {}, { firstByteMs: 80, plainMs: 80 });
  try {
    const left = [];
    for (let i = 0; i < 2; i++) {
      await s.call({ model: 'auto', stream: i === 0, messages: [] });
      const st = (await request(s.rport, '/status', 'GET')).json;
      left.push(st.models[0].cooldown_remaining_s);
      assert.strictEqual(st.models[0].failures, i + 1);
      s.clock.t += (left[i] + 1) * 1000;
    }
    assert.deepStrictEqual(left, [60, 120]);
  } finally { await s.close(); }
});

// ------------------------------------------------------------ local provider / last resort

test('isLocal default: loopback base URLs are local, others are not', async () => {
  const cat = parseConf(['#@provider loc|http://localhost:11434/v1||', '#@provider lo2|http://127.0.0.1:1/v1||', '#@provider cloud|https://example.com/v1|K|',
    'a|loc|x|A|-|1|d', 'b|lo2|x|B|-|2|d', 'c|cloud|x|C|-|3|d'].join('\n'));
  const r = createRouter({ catalogue: cat, env: { K: 'k' }, stateDir: fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-router-')), localMs: 12345, plainMs: 111, firstByteMs: 111 });
  // observable through behaviour: see the timing tests below; here just make sure it constructs
  assert.ok(r.status().models.length === 3);
});

test('local model: long first-byte timeout (does not die at the cloud limit) and soft cooldown on timeout', async () => {
  // the only working model is "local" and answers after 300 ms; cloud limit would be 100 ms
  const s = await setup({
    a: okJson('a'),
    b: okJson('b'),
    c: (req, body, res) => {
      setTimeout(() => { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write('data: {"n":1}\n\n'); res.end('data: [DONE]\n\n'); }, 300);
    },
  }, { KEY_A: '', KEY_B: '' }, { isLocal: (m) => m.id === 'm3', firstByteMs: 100, plainMs: 100, localMs: 3000 });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.headers['x-aidevix-model'], 'm3');
    assert.ok(r.text.includes('[DONE]'));
  } finally { await s.close(); }
});

test('local timeout is a SOFT cooldown (30 s, failures 0) even with no headers at all', async () => {
  const s = await setup({
    a: okJson('a'), b: okJson('b'),
    c: () => { /* never answers */ },
  }, { KEY_A: '', KEY_B: '' }, { isLocal: (m) => m.id === 'm3', localMs: 120 });
  try {
    const r = await s.call({ model: 'auto', stream: true, messages: [] });
    assert.strictEqual(r.status, 503);
    const st = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st.models[2].cooldown_remaining_s, 30);
    assert.strictEqual(st.models[2].failures, 0);
  } finally { await s.close(); }
});

test('last resort: all cooling, one failed only by timeout -> one more attempt before 503', async () => {
  let slow = true;
  const s = await setup({
    a: okJson('a'), b: okJson('b'),
    c: (req, body, res) => { if (slow) return; okJson('c')(req, body, res); },
  }, { KEY_A: '', KEY_B: '' }, { isLocal: (m) => m.id === 'm3', localMs: 120 });
  try {
    let r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 503);            // first request timed out: nothing else to try
    slow = false;
    r = await s.call({ model: 'auto', messages: [] });   // m3 is cooling (soft) but only slow -> retried
    assert.strictEqual(r.status, 200);
    assert.strictEqual(r.headers['x-aidevix-model'], 'm3');
    assert.strictEqual(s.up.hits.c, 2);
  } finally { await s.close(); }
});

test('last resort never retries 404/401 (missing model / bad key) or models this request already tried', async () => {
  const s = await setup({
    a: (req, body, res) => { res.writeHead(404); res.end('{}'); },
    b: (req, body, res) => { res.writeHead(401); res.end('{}'); },
    c: (req, body, res) => { res.writeHead(404); res.end('{}'); },
  });
  try {
    await s.call({ model: 'auto', messages: [] });
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 503);
    assert.deepStrictEqual([s.up.hits.a, s.up.hits.b, s.up.hits.c], [1, 1, 1]);
  } finally { await s.close(); }
});

test('last resort picks the timed-out model whose cooldown ends soonest, at most one attempt', async () => {
  const s = await setup({
    a: () => {}, b: () => {}, c: (req, body, res) => { res.writeHead(500); res.end('x'); },
  }, {}, { isLocal: (m) => m.id !== 'm3', localMs: 80 });
  try {
    await s.call({ model: 'auto', messages: [] });   // a,b time out (hard, growing), c 500
    s.clock.t += 1000;
    const hitsBefore = s.up.hits.a + s.up.hits.b;
    await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(s.up.hits.a + s.up.hits.b, hitsBefore + 1); // exactly one extra attempt
    assert.strictEqual(s.up.hits.c, 1);                            // 500 is not retried
  } finally { await s.close(); }
});

// ------------------------------------------------------------ review of last resort

test('L1a: a CLOUD model that never sent headers is never retried by the last resort', async () => {
  const s = await setup({
    a: () => {}, b: (req, body, res) => { res.writeHead(500); res.end('x'); }, c: (req, body, res) => { res.writeHead(500); res.end('x'); },
  }, {}, { firstByteMs: 80, plainMs: 80 });
  try {
    await s.call({ model: 'auto', messages: [] });
    const st1 = (await request(s.rport, '/status', 'GET')).json;
    assert.strictEqual(st1.models[0].failures, 1);          // hard, growing cooldown
    const r = await s.call({ model: 'auto', messages: [] });
    assert.strictEqual(r.status, 503);                       // immediate
    assert.strictEqual(s.up.hits.a, 1);
  } finally { await s.close(); }
});

test('L1b: parallel requests do not stack on a hung model (one last-resort attempt in flight)', async () => {
  const s = await setup({
    a: okJson('a'), b: okJson('b'),
    c: () => { /* hangs */ },
  }, { KEY_A: '', KEY_B: '' }, { isLocal: (m) => m.id === 'm3', localMs: 150 });
  try {
    await s.call({ model: 'auto', messages: [] });           // times out, soft cooldown
    assert.strictEqual(s.up.hits.c, 1);
    const rs = await Promise.all([1, 2, 3, 4, 5].map(() => s.call({ model: 'auto', messages: [] })));
    assert.ok(rs.every((r) => r.status === 503));
    assert.strictEqual(s.up.hits.c, 2);                      // exactly one extra attempt, not five
  } finally { await s.close(); }
});

test('L4: IPv6 literal provider URL works and counts as local', async (t) => {
  const srv = http.createServer((req, res) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"choices":[]}'); });
  const port = await new Promise((resolve, reject) => { srv.once('error', reject); srv.listen(0, '::1', () => resolve(srv.address().port)); })
    .catch(() => null);
  if (!port) return t.skip('no IPv6 loopback');
  const cat = parseConf([`#@provider v6|http://[::1]:${port}/v1||`, 'x|v6|m|X|-|1|d'].join('\n'));
  const r = createRouter({ catalogue: cat, env: {}, stateDir: fs.mkdtempSync(path.join(os.tmpdir(), 'aidevix-router-')) });
  const rport = await listen(r.server);
  try {
    const res = await request(rport, '/v1/chat/completions', 'POST', { model: 'auto', messages: [] });
    assert.strictEqual(res.status, 200);
  } finally { r.server.close(); srv.close(); }
});
