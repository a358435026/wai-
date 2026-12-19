import { createServer } from 'node:http';
import { randomBytes, timingSafeEqual, createHash } from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { WebSocketServer, WebSocket } from 'ws';
import { realtime, languages } from './realtime.mjs';
import { demo } from './demo.mjs';

const ticketMs = 30_000;
const hour = 3600_000;
const hash = value => createHash('sha256').update(value).digest();
const bearer = request => /^Bearer ([^\s]+)$/i.exec(request.headers.authorization ?? '')?.[1];
const cap = (env, key, fallback, max) => {
  const n = Number(env[key] ?? fallback);
  if (!Number.isSafeInteger(n) || n < 1 || n > max) throw Error('Invalid ' + key);
  return n;
};

function readOptions(body) {
  const { role, partner, locked, instructions } = JSON.parse(body);
  if (!['translator', 'assistant', 'custom', 'trade'].includes(role) ||
      !Object.hasOwn(languages, partner) || typeof locked !== 'boolean')
    throw Error('Invalid role, language or lock');
  if (role === 'custom' && (typeof instructions !== 'string' ||
      !instructions.trim() || instructions.length > 2000)) throw Error('Invalid instructions');
  return { role, partner, locked, instructions: role === 'custom' ? instructions.trim() : '' };
}

// Single deployment, single owner. Quotas are shared by all devices using this code.
export function createGateway(env = process.env, { openUpstream } = {}) {
  const token = env.VELA_ACCESS_TOKEN;
  if (!token || !/^[\x21-\x7e]{32,256}$/.test(token)) throw Error('Set VELA_ACCESS_TOKEN to a random code (32 to 256 ASCII characters).');
  const mode = env.VELA_MODE || 'demo';
  if (!['openai', 'demo'].includes(mode)) throw Error('Invalid VELA_MODE');
  const apiKey = env.OPENAI_API_KEY;
  if (mode === 'openai' && !apiKey?.trim()) throw Error('OPENAI_API_KEY required in openai mode');
  if (token === apiKey) throw Error('The device access code must be independent of the provider API key');
  const translatorPause = cap(env, 'VELA_TRANSLATION_PAUSE_MS', 220, 650);
  if (translatorPause < 180) throw Error('Invalid VELA_TRANSLATION_PAUSE_MS');
  const sessions = cap(env, 'VELA_SESSIONS_PER_HOUR', 10, 300);
  const active = cap(env, 'VELA_CONCURRENCY', 1, 8);
  const seconds = cap(env, 'VELA_SESSION_SECONDS', 300, 3600);
  const turns = cap(env, 'VELA_TURNS', 50, 1800);
  const waiting = new Map();
  const upgrades = [];
  const peers = new WebSocketServer({ noServer: true, perMessageDeflate: false, maxPayload: 32_000 });
  const server = createServer({ requestTimeout: 10_000, headersTimeout: 8_000 }, async (req, res) => {
    function reply(status, json) {
      res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify(json));
    }
    if (req.url === '/health' && req.method === 'GET') return reply(200, { ok: true, mode });
    if (req.url !== '/session' || req.method !== 'POST') return reply(404, { error: 'not_found' });
    if (req.headers.origin || !timingSafeEqual(hash(token), hash(bearer(req) ?? '')))
      return reply(401, { error: 'unauthorized' });
    let opts;
    try {
      let size = 0;
      const parts = [];
      for await (const chunk of req) {
        size += chunk.length;
        if (size > 12_288) return reply(413, { error: 'body_too_large' });
        parts.push(chunk);
      }
      opts = readOptions(Buffer.concat(parts).toString('utf8'));
    } catch {
      return reply(400, { error: 'invalid_session_options' });
    }
    if (waiting.size >= 16 || peers.clients.size >= active || usageExceeded())
      return reply(429, { error: 'limit' });
    const ticket = randomBytes(32).toString('base64url');
    waiting.set(ticket, { opts, until: Date.now() + ticketMs });
    setTimeout(() => waiting.delete(ticket), ticketMs).unref();
    reply(200, { ticket, expiresIn: ticketMs / 1000 });
  });

  function usageExceeded() {
    while (upgrades.length && upgrades[0] <= Date.now() - hour) upgrades.shift();
    return upgrades.length >= sessions;
  }

  server.on('upgrade', (req, socket, head) => {
    function deny(status) { socket.end('HTTP/1.1 ' + status + '\r\nConnection: close\r\nContent-Length: 0\r\n\r\n'); }
    socket.on('error', () => socket.destroy());
    const key = bearer(req);
    const ticket = waiting.get(key);
    if (req.url !== '/live' || req.headers.origin || !ticket || ticket.until <= Date.now())
      return deny('401 Unauthorized');
    waiting.delete(key);
    if (peers.clients.size >= active || usageExceeded()) return deny('429 Too Many Requests');
    peers.handleUpgrade(req, socket, head, client => {
      upgrades.push(Date.now());
      bridge(client, ticket.opts, { mode, seconds, turns, translatorPause, apiKey, openUpstream, userId: hash(token).toString('hex') });
    });
  });
  server.disconnectAll = () => {
    waiting.clear();
    for (const client of peers.clients) client.terminate();
  };
  return server;
}

function bridge(client, opts, config) {
  const start = Date.now();
  let ready = false, closed = false, finishing = false, provider;
  let inputBytes = 0, turnCount = 0, silenceTime = 0;
  const total = setTimeout(() => fail('本次会话已达到时长上限。'), config.seconds * 1000);
  const idle = setTimeout(() => fail('连接长时间无数据，请重新开始。'), 30_000);
  function shutdown(code) {
    if (closed) return;
    closed = true;
    clearTimeout(idle);
    clearTimeout(total);
    provider?.stop();
    if (client.readyState === WebSocket.OPEN) client.close(code);
  }
  function fail(message) {
    if (closed) return;
    if (client.readyState === WebSocket.OPEN && client.bufferedAmount < 2_000_000)
      client.send(JSON.stringify({ type: 'error', message }));
    shutdown(1011);
  }
  function send(event) {
    if (closed || client.readyState !== WebSocket.OPEN) return;
    if (client.bufferedAmount > 2_000_000) return fail('下行网络拥堵，已停止会话。');
    if (event.type === 'source' && ++turnCount > config.turns) return fail('已达到本次会话轮数上限。');
    if (event.type === 'ready') ready = true;
    client.send(JSON.stringify(event));
    if (event.type === 'finished') shutdown(1000);
  }
  client.on('error', () => shutdown(1011));
  client.on('close', () => shutdown(1000));
  client.on('message', (buf, binary) => {
    if (closed || finishing) return;
    if (!ready) return fail('语音服务尚未就绪。');
    idle.refresh();
    try {
      if (binary) {
        if (!buf.length || buf.length % 2) return fail('输入必须为 16 kHz 单声道 PCM16。');
        inputBytes += buf.length;
        if (inputBytes > (Date.now() - start + 3000) * 32) return fail('输入音频超过实时速率。');
        // Count sustained near-silence separately from socket traffic.
        silenceTime += buf.length / 32;
        for (let n = 0; n < buf.length; n += 2) {
          if (Math.abs(buf.readInt16LE(n)) > 128) { silenceTime = 0; break; }
        }
        if (silenceTime > 60_000) return fail('长时间未检测到声音，已停止会话。');
        provider.audio(buf);
      } else {
        const event = JSON.parse(buf.toString('utf8'));
        if (event?.type === 'finish') {
          finishing = true;
          provider.finish();
        } else if (event?.type === 'text' && typeof event.text === 'string' &&
                   event.text.trim() && event.text.length <= 1500) {
          silenceTime = 0;
          provider.text(event.text.trim());
        } else fail('无法识别输入，请检查文字长度。');
      }
    } catch { fail('无效的语音会话数据。'); }
  });
  try {
    provider = config.mode === 'demo' ? demo(opts, send, fail) : realtime(opts, config, send, fail);
  } catch { fail('未能连接语音服务。'); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const server = createGateway();
  const port = cap(process.env, 'PORT', 8787, 65535);
  server.listen(port, '127.0.0.1', () => console.log('Vela gateway listening on 127.0.0.1:' + port + ' [' + (process.env.VELA_MODE || 'demo') + ']'));
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
    server.disconnectAll();
    server.close();
  });
}
