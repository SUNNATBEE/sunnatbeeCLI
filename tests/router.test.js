'use strict';
// node --test tests/router.test.js — router tests with an in-process fake upstream.
// No real network: every provider points at 127.0.0.1 fake servers.

const test = require('node:test');
const assert = require('node:assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createRouter, parseConf, parseResetSeconds } = require('../bin/aidevix-router.js');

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
  const r = createRouter(Object.assign({ catalogue: catalogueFor(up.port), env, stateDir, now: () => clock.t }, routerOpts || {}));
  const rport = await listen(r.server);
  const call = (body, p) => request(rport, p || '/v1/chat/completions', 'POST', body);
  const close = async () => { r.server.close(); up.server.close(); r.server.closeAllConnections && r.server.closeAllConnections(); up.server.closeAllConnections && up.server.closeAllConnections(); };
  return { up, r, rport, stateDir, clock, call, close, env };
}

function request(port, p, method, body) {
  return new Promise((resolve, reject) => {
    const data = body === undefined ? null : Buffer.from(JSON.stringify(body));
    const req = http.request({ host: '127.0.0.1', port, path: p, method, headers: data ? { 'content-type': 'application/json', 'content-length': data.length } : {} }, (res) => {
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
  assert.ok(cat.models.length >= 10);
  const ids = cat.models.map((m) => m.id);
  assert.strictEqual(new Set(ids).size, ids.length);
  for (const m of cat.models) assert.ok(cat.providers[m.provider], m.id);
  assert.strictEqual(cat.models[0].model, 'nvidia/nemotron-3-ultra-550b-a55b:free');
  assert.strictEqual(cat.models[cat.models.length - 1].provider, 'ollama');
});
