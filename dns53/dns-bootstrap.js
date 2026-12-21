#!/usr/bin/env node
// dns-bootstrap — DNS validator/repair without root
// Background: musl programs (codex/opencode) cannot read /etc/resolv.conf on Android
//       (the file does not exist), so they fall back to 127.0.0.1:53 where nothing
//       listens → every lookup times out. This script probes the current network →
//       tests public DNS servers → writes only "actually working" ones to resolv.conf.
// Language/source profile follows --lang > OPENCODE_LANG > config
// (~/.config/opencode-termux/config) > LC_ALL/LC_MESSAGES/LANG > English.
// Usage:
//   node dns-bootstrap.js            # validate once and rewrite resolv.conf (used by wrapper)
//   node dns-bootstrap.js --daemon   # daemon: re-test/rewrite every 60s
const dgram = require('dgram');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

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
  const args = process.argv.slice(2);
  let explicit = '';
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--lang' && i + 1 < args.length) { explicit = args[i + 1]; break; }
    if (args[i].startsWith('--lang=')) { explicit = args[i].slice(7); break; }
  }
  const candidates = [
    explicit,
    process.env.OPENCODE_LANG,
    readConfigLang(),
    process.env.LC_ALL,
    process.env.LC_MESSAGES,
    process.env.LANG,
  ];
  for (const c of candidates) {
    const n = normalizeLang(c);
    if (n) return n;
  }
  return 'en';
}

const LANG = resolveLang();
const CHINA = LANG === 'zh-CN';

// Region profile: Chinese profile uses domestic public DNS and probe domains;
// English/global profile uses global public DNS and globally reachable domains.
const PUBLIC_DNS = CHINA
  ? ['223.5.5.5', '119.29.29.29', '114.114.114.114', '2400:3200::1', '2402:4e00::']
  : ['1.1.1.1', '8.8.8.8', '9.9.9.9', '2606:4700:4700::1111', '2001:4860:4860::8888'];
// Probe domains only measure whether a resolver works; choose neutral domains,
// deliberately never any AI service domain.
const PROBE_DOMAINS = CHINA
  ? ['www.qq.com', 'www.taobao.com']
  : ['example.com', 'www.wikipedia.org'];
const FALLBACK_NS = CHINA
  ? ['223.5.5.5', '119.29.29.29', '2400:3200::1', '2402:4e00::']
  : ['1.1.1.1', '8.8.8.8', '9.9.9.9', '2606:4700:4700::1111'];

const T = CHINA ? {
  probeOk: (ip, ms, host) => `探测 ${ip}: 正常 ${ms}ms (通过 ${host})`,
  probeFail: (ip) => `探测 ${ip}: 失败`,
  phoneComment: (list) => `# 手机 DNS: ${list}`,
  autoComment: (iso) => `# 由 dns-bootstrap.js 自动写入 @ ${iso}`,
  updated: (list) => `resolv.conf 已更新: ${list || '无 (回退公共 DNS)'}`,
  allFailed: '所有上游 DNS 均失败 — 网络 DNS 可能被拦截或不可用',
  daemon: '守护进程已启动 (每 60s 重测)',
  error: (msg) => `错误: ${msg}`,
} : {
  probeOk: (ip, ms, host) => `probe ${ip}: OK ${ms}ms via ${host}`,
  probeFail: (ip) => `probe ${ip}: FAILED`,
  phoneComment: (list) => `# phone dns: ${list}`,
  autoComment: (iso) => `# auto-written by dns-bootstrap.js @ ${iso}`,
  updated: (list) => `resolv.conf updated: ${list || 'NONE (fallback public)'}`,
  allFailed: 'ALL upstreams failed — network DNS likely blocked or unavailable',
  daemon: 'daemon started (poll every 60s)',
  error: (msg) => `error: ${msg}`,
};

const TIMEOUT_MS = 2500;
const RESOLV = process.env.DNS_RESOLV_CONF ||
  `${process.env.PREFIX || '/data/data/com.termux/files/usr'}/etc/resolv.conf`;
const scriptDir = (() => {
  try { return path.dirname(fs.realpathSync(process.argv[1] || __filename)); }
  catch (_) { return __dirname; }
})();
const DNS_DIR = process.env.DNS53_DIR || scriptDir;
const LOG = process.env.DNS_BOOTSTRAP_LOG || `${DNS_DIR}/logs/dns-bootstrap.log`;
const log = (m) => {
  try {
    fs.mkdirSync(path.dirname(LOG), { recursive: true });
    fs.appendFileSync(LOG, `${new Date().toISOString()} ${m}\n`);
  } catch (_) {}
};

// 探测手机当前网络 DNS (与 dns53 同一套逻辑, 无 root 也能跑 dumpsys)
function discoverPhoneDns() {
  const servers = [];
  // 首选 bionic/netd 的当前服务器: 无子进程、无阻塞 (getprop/dumpsys 会卡 3-5s)。
  try {
    for (const ip of require('dns').getServers()) {
      if (ip && !ip.includes(':')) servers.push(ip);
    }
  } catch (_) {}
  if (servers.length) {
    return [...new Set(servers)].filter((ip) => ip !== '127.0.0.1' && ip !== '0.0.0.0');
  }
  try {
    const props = execFileSync('/system/bin/getprop', [], { encoding: 'utf8', timeout: 3000 });
    for (const line of props.split('\n')) {
      const m = line.match(/^\[net\.\S+\.dns\d+\]:\s*\[([0-9.]+)\]/);
      if (m) servers.push(m[1]);
    }
  } catch (_) {}
  if (servers.length === 0) {
    try {
      const out = execFileSync('/system/bin/dumpsys', ['connectivity'], { encoding: 'utf8', timeout: 5000 });
      const blocks = out.split('NetworkAgentInfo{').slice(1);
      const scored = [];
      for (const b of blocks) {
        const dm = b.match(/DnsAddresses:\s*\[([^\]]*)\]/);
        if (!dm) continue;
        const ips = [];
        let hit;
        const re = /(\d{1,3}(?:\.\d{1,3}){3})/g;
        while ((hit = re.exec(dm[1]))) ips.push(hit[1]);
        if (!ips.length) continue;
        const score = (b.includes('TRANSPORT_PRIMARY') ? 0 : 1) + (b.includes('INTERNET') && b.includes('VALIDATED') ? 0 : 2);
        scored.push([score, ips]);
      }
      scored.sort((a, b) => a[0] - b[0]);
      for (const [, ips] of scored) servers.push(...ips);
    } catch (_) {}
  }
  return [...new Set(servers)].filter((ip) => ip !== '127.0.0.1' && ip !== '0.0.0.0');
}

// DNS 查询 (UDP 53, 非特权端口即可发起)
function queryDNS(server, host, timeout = TIMEOUT_MS) {
  return new Promise((resolve) => {
    const sock = dgram.createSocket(server.includes(':') ? 'udp6' : 'udp4');
    const id = crypto.randomBytes(2);
    const q = Buffer.alloc(12 + 2 + host.length + 4);
    id.copy(q, 0);
    q[2] = 0x01; // RD (flags 低字节)
    q[5] = 1;    // QDCOUNT
    let off = 12;
    for (const part of host.split('.')) { q[off++] = part.length; q.write(part, off); off += part.length; }
    q[off++] = 0; q[off++] = 0; q[off++] = 1; q[off++] = 0; q[off++] = 1; // A IN
    const t0 = Date.now();
    const timer = setTimeout(() => { try { sock.close(); } catch (_) {} resolve({ ok: false, reason: 'timeout', ms: Date.now() - t0 }); }, timeout);
    sock.on('message', (resp, rinfo) => {
      // 只接受来自目标服务器且 ID 匹配的应答 (防错包/伪造包); 不匹配则继续等
      if (resp.length < 2 || resp[0] !== id[0] || resp[1] !== id[1]) return;
      if (rinfo && rinfo.port !== 53) return;
      // IPv4 直接比地址; IPv6 的文本表示可能有多种写法, 只依赖 ID + 端口
      if (rinfo && !server.includes(':') && rinfo.address !== server) return;
      clearTimeout(timer);
      let bad = true;
      try { bad = badAnswer(resp); } catch (_) { bad = true; }
      resolve({ ok: !bad, ms: Date.now() - t0, raw: resp });
      try { sock.close(); } catch (_) {}
    });
    sock.on('error', () => { clearTimeout(timer); try { sock.close(); } catch (_) {} resolve({ ok: false, reason: 'error', ms: Date.now() - t0 }); });
    sock.send(q, 53, server);
  });
}

// 应答校验: 返回 true = 应答有问题 (与 dns53 的 isBadResponse 同套标准)
// 坏应答: 报文过短 / SERVFAIL / rcode=0 无答案 / 查 A 却只回 CNAME 不附地址 (ISP 过滤)
// 截断或畸形的报文一律按坏应答处理, 不能抛异常 (曾因越界读 RangeError 让进程崩溃)
function badAnswer(resp) {
  if (resp.length < 12) return true;
  const rcode = resp.readUInt16BE(2) & 0x0f;
  if (rcode === 2) return true;
  if (rcode !== 0 && rcode !== 3) return true; // 只放行 NOERROR / NXDOMAIN
  const qd = resp.readUInt16BE(4);
  const an = resp.readUInt16BE(6);
  if (an === 0) return rcode === 0; // NOERROR 无答案 = 被过滤; NXDOMAIN 合法
  let off = 12;
  // 跳过域名; 越界或超跳数返回 false (视为坏应答)
  const skipName = (p) => {
    let hops = 0;
    while (off < p.length && p[off] !== 0) {
      if ((p[off] & 0xc0) === 0xc0) {
        if (off + 2 > p.length) return false;
        off += 2;
        return true;
      }
      off += p[off] + 1;
      if (++hops > 32) return false;
    }
    if (off >= p.length) return false;
    off++;
    return true;
  };
  for (let i = 0; i < qd; i++) {
    if (!skipName(resp) || off + 4 > resp.length) return true;
    off += 4;
  }
  for (let i = 0; i < an; i++) {
    if (!skipName(resp) || off + 10 > resp.length) return true;
    const type = resp.readUInt16BE(off);
    const len = resp.readUInt16BE(off + 8);
    off += 10 + len;
    if (off > resp.length) return true;
    if (type === 1 || type === 28) return false; // 有 A/AAAA 记录
  }
  return true; // 只有 CNAME/NS 等 → 过滤特征
}

// 对单个服务器实测: 主域名失败再试备域名, 任一通过即为可用
async function probe(server) {
  for (const host of PROBE_DOMAINS) {
    const r = await queryDNS(server, host);
    if (r.ok) return { ip: server, ms: r.ms, host, ok: true };
  }
  return { ip: server, ms: Infinity, ok: false };
}

async function runOnce() {
  const phone = discoverPhoneDns();
  const candidates = [...phone, ...PUBLIC_DNS];
  const uniq = [];
  for (const ip of candidates) if (!uniq.includes(ip)) uniq.push(ip);
  if (uniq.length === 0) uniq.push(...PUBLIC_DNS);

  const results = await Promise.all(uniq.map((ip) => probe(ip)));
  const good = results.filter((r) => r.ok).sort((a, b) => a.ms - b.ms);

  for (const r of results) {
    log(r.ok ? T.probeOk(r.ip, r.ms, r.host) : T.probeFail(r.ip));
  }

  const comment = [];
  if (phone.length) comment.push(T.phoneComment(phone.join(', ')));
  const top = good.slice(0, 3);
  const body = top.length
    ? top.map((r) => `nameserver ${r.ip}`).join('\n') + '\n'
    : FALLBACK_NS.map((ip) => `nameserver ${ip}`).join('\n') + '\n';

  fs.mkdirSync(path.dirname(RESOLV), { recursive: true });
  const content = `${comment.join('\n')}\n${T.autoComment(new Date().toISOString())}\n${body}`;
  // 原子替换: 避免写到一半被杀/并发读取时留下空或半截的 resolv.conf
  const tmp = `${RESOLV}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, content);
  fs.renameSync(tmp, RESOLV);
  log(T.updated(top.map((r) => r.ip).join(', ')));

  return good.length;
}

async function main() {
  const daemon = process.argv.includes('--daemon');
  const doOnce = async () => {
    try {
      const n = await runOnce();
      if (n === 0) log(T.allFailed);
    } catch (e) {
      log(T.error(e.message));
      process.exitCode = 1;
    }
  };
  if (daemon) {
    await doOnce();
    log(T.daemon);
    setInterval(() => { doOnce(); }, 60000);
  } else {
    await doOnce();
  }
}

main();
