#!/usr/bin/env node
// dnsq.js — raw UDP A-record query helper
// Usage: node dnsq.js <host> [dns-server]
//   check_dns.sh passes the nameserver from resolv.conf; default is 127.0.0.1:53
//
// Note: do NOT use require('dns').Resolver({servers}) — on Termux (bionic) it may
// ignore the custom server and always ask netd, creating a false "it resolves" result.
const dgram = require('dgram');
const fs = require('fs');
const path = require('path');

function normalizeLang(v) {
  if (!v) return null;
  const s = String(v).trim().toLowerCase();
  if (s === 'en' || s.startsWith('en-') || s.startsWith('en_')) return 'en';
  if (s === 'zh' || s.startsWith('zh-') || s.startsWith('zh_')) return 'zh-CN';
  return null;
}
function readConfigLang() {
  try {
    const base = process.env.XDG_CONFIG_HOME || path.join(process.env.HOME || '', '.config');
    const text = fs.readFileSync(path.join(base, 'opencode-termux', 'config'), 'utf8');
    let found = '';
    for (const line of text.split(/\r?\n/)) {
      const m = line.match(/^\s*lang\s*=\s*(.+?)\s*$/);
      if (m) found = m[1];
    }
    return found;
  } catch (_) { return ''; }
}
function resolveLang() {
  for (const c of [process.env.OPENCODE_LANG, readConfigLang(), process.env.LC_ALL,
    process.env.LC_MESSAGES, process.env.LANG]) {
    const n = normalizeLang(c);
    if (n) return n;
  }
  return 'en';
}
const ZH = resolveLang() === 'zh-CN';
const T = ZH ? {
  usage: '用法: node dnsq.js <host> [server]',
  timeout: (h, s, ms) => `  ${h} @${s} → ★ 超时 (${ms}ms)`,
  mismatch: (h, s, ms) => `  ${h} @${s} → ★ 响应不匹配 (${ms}ms)`,
  error: (h, s, e, ms) => `  ${h} @${s} → ★ ${e} (${ms}ms)`,
  ok: (h, s, ips, ms) => `  ${h} @${s} → 正常 IPs=[${ips}] (${ms}ms)`,
  nxdomain: '域名不存在 (NXDOMAIN)',
  rcode: (r) => `rcode=${r}`,
  noA: '没有 A 记录',
} : {
  usage: 'usage: node dnsq.js <host> [server]',
  timeout: (h, s, ms) => `  ${h} @${s} → ★ TIMEOUT (${ms}ms)`,
  mismatch: (h, s, ms) => `  ${h} @${s} → ★ response mismatch (${ms}ms)`,
  error: (h, s, e, ms) => `  ${h} @${s} → ★ ${e} (${ms}ms)`,
  ok: (h, s, ips, ms) => `  ${h} @${s} → OK IPs=[${ips}] (${ms}ms)`,
  nxdomain: 'NXDOMAIN',
  rcode: (r) => `rcode=${r}`,
  noA: 'NO-A',
};

const host = process.argv[2];
const server = process.argv[3] || '127.0.0.1';
if (!host) {
  console.error(T.usage);
  process.exit(2);
}

const t0 = Date.now();
const id = (Math.random() * 65536) | 0;

function buildQuery() {
  const labels = host.split('.').filter(Boolean);
  const size = 12 + labels.reduce((n, l) => n + 1 + l.length, 0) + 5;
  const b = Buffer.alloc(size);
  b.writeUInt16BE(id, 0);
  b.writeUInt16BE(0x0100, 2); // RD
  b.writeUInt16BE(1, 4); // QDCOUNT
  let o = 12;
  for (const l of labels) {
    b[o++] = l.length;
    b.write(l, o, 'ascii');
    o += l.length;
  }
  b[o++] = 0;
  b.writeUInt16BE(1, o); // A
  b.writeUInt16BE(1, o + 2); // IN
  return b;
}

function skipName(buf, o) {
  while (o < buf.length) {
    const l = buf[o];
    if (l === 0) return o + 1;
    if ((l & 0xc0) === 0xc0) return o + 2;
    o += l + 1;
  }
  return o;
}

function done(line, code) {
  console.log(line);
  try { sock.close(); } catch (_) {}
  process.exit(code);
}

const sock = dgram.createSocket(server.includes(':') ? 'udp6' : 'udp4');
const timer = setTimeout(() => done(T.timeout(host, server, Date.now() - t0), 1), 3000);

sock.on('error', (e) => done(T.error(host, server, e.code || e.message, Date.now() - t0), 1));
sock.on('message', (resp) => {
  clearTimeout(timer);
  const ms = Date.now() - t0;
  if (resp.length < 12 || resp.readUInt16BE(0) !== id) {
    return done(T.mismatch(host, server, ms), 1);
  }
  const rcode = resp.readUInt16BE(2) & 0xf;
  const ancount = resp.readUInt16BE(6);
  const ips = [];
  try {
    let o = skipName(resp, 12) + 4; // 跳过问题 (name + type + class)
    for (let i = 0; i < ancount && o + 10 <= resp.length; i++) {
      o = skipName(resp, o);
      if (o + 10 > resp.length) break;
      const type = resp.readUInt16BE(o);
      const rdlen = resp.readUInt16BE(o + 8);
      o += 10;
      if (type === 1 && rdlen === 4) ips.push(`${resp[o]}.${resp[o + 1]}.${resp[o + 2]}.${resp[o + 3]}`);
      o += rdlen;
    }
  } catch (_) {}
  if (ips.length) return done(T.ok(host, server, ips.join(','), ms), 0);
  const why = rcode === 3 ? T.nxdomain : rcode !== 0 ? T.rcode(rcode) : T.noA;
  done(T.error(host, server, why, ms), 1);
});

const q = buildQuery();
sock.send(q, 0, q.length, 53, server, (err) => {
  if (err) done(T.error(host, server, err.code || err.message, Date.now() - t0), 1);
});
