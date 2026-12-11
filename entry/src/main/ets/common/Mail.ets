/*
 * 手机端邮件：目前实现 SMTP 发信（465 / 隐式 TLS + AUTH LOGIN）。
 * IMAP 收信下一步再做。
 *
 * 配置存在 settings：
 *   mail_address / mail_auth / mail_smtp_host / mail_smtp_port / mail_imap_host / mail_imap_port
 * 常见值：
 *   QQ 邮箱   smtp.qq.com:465   imap.qq.com:993
 *   163       smtp.163.com:465  imap.163.com:993
 *   复旦      smtp.fudan.edu.cn:465 / imap.fudan.edu.cn:993（以邮件系统说明为准）
 */
import socket from '@ohos.net.socket';
import connection from '@ohos.net.connection';
import buffer from '@ohos.buffer';
import { BusinessError } from '@kit.BasicServicesKit';
import { Db } from './Db';

export class MailConfig {
  address: string = '';
  auth: string = '';
  smtpHost: string = '';
  smtpPort: number = 465;
  imapHost: string = '';
  imapPort: number = 993;

  ok(): boolean {
    return this.address.length > 0 && this.auth.length > 0 && this.smtpHost.length > 0;
  }
}

export async function loadMailConfig(): Promise<MailConfig> {
  const cfg = new MailConfig();
  cfg.address = await Db.getSetting('mail_address', '');
  cfg.auth = await Db.getSetting('mail_auth', '');
  cfg.smtpHost = await Db.getSetting('mail_smtp_host', 'smtp.qq.com');
  const sp = parseInt(await Db.getSetting('mail_smtp_port', '465'), 10);
  cfg.smtpPort = isNaN(sp) ? 465 : sp;
  cfg.imapHost = await Db.getSetting('mail_imap_host', 'imap.qq.com');
  const ip = parseInt(await Db.getSetting('mail_imap_port', '993'), 10);
  cfg.imapPort = isNaN(ip) ? 993 : ip;
  return cfg;
}

/** 把 BusinessError / 普通错误都转成人能看的字符串（ArkTS 里直接拼对象会变成 [object Object]） */
function errText(err: Object): string {
  const o = err as Record<string, Object>;
  const code = o['code'];
  const msg = o['message'];
  const parts: string[] = [];
  if (code !== undefined && `${code}`.length > 0) {
    parts.push(`code=${code}`);
  }
  if (msg !== undefined && `${msg}`.length > 0) {
    parts.push(`${msg}`);
  }
  return parts.length > 0 ? parts.join(' ') : `${err}`;
}

/** TLSSocket.connect 只认 IP，不认域名：先自己解析一次 */
async function resolveHost(host: string): Promise<string> {
  try {
    const list = await connection.getAddressesByName(host);
    if (list.length > 0) {
      console.info(`[mail] ${host} -> ${list[0].address}`);
      return list[0].address;
    }
  } catch (e) {
    console.info(`[mail] dns failed: ${errText(e as Object)}`);
  }
  return host;
}

/** 先用 TCPSocket 连上，再升级成 TLSSocket（官方推荐的升级路径） */
async function upgradeTls(host: string, port: number): Promise<socket.TLSSocket> {
  const tcp = socket.constructTCPSocketInstance();
  await tcp.connect({ address: { address: host, port: port }, timeout: 15000 });
  const tls = socket.constructTLSSocketInstance(tcp);
  return tls;
}

class SmtpClient {
  private tls: socket.TLSSocket | null = null;
  private buf: string = '';
  private waiter: ((text: string) => void) | null = null;
  lastError: string = '';

  async connect(host: string, port: number): Promise<void> {
    console.info(`[smtp] connect ${host}:${port}`);
    let tls: socket.TLSSocket;
    try {
      tls = await upgradeTls(host, port);
      console.info('[smtp] upgraded from TCP');
      // 升级后有些版本还需要再 connect 一次触发握手；失败了就当已经握好
      try {
        await tls.connect({
          address: { address: host, port: port },
          secureOptions: {
            protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
            useRemoteCipherPrefer: true,
          },
          timeout: 15000,
        });
        console.info('[smtp] handshake connect ok');
      } catch (e3) {
        console.info(`[smtp] post-upgrade connect: ${errText(e3 as Object)}`);
      }
    } catch (e) {
      console.info(`[smtp] upgrade failed: ${errText(e as Object)}, 走直连兜底`);
      tls = socket.constructTLSSocketInstance();
      await resolveHost(host);
      try {
        await tls.bind({ address: '0.0.0.0', port: 0, family: 1 });
      } catch (e2) {
        console.info(`[smtp] bind skipped: ${errText(e2 as Object)}`);
      }
      await tls.connect({
        address: { address: host, port: port },
        secureOptions: {
          protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
          useRemoteCipherPrefer: true,
        },
        timeout: 15000,
      });
    }
    tls.on('message', (info: socket.SocketMessageInfo) => {
      const size = info.message !== undefined ? info.message.byteLength : -1;
      console.info(`[smtp] recv ${size} bytes`);
      this.buf += buffer.from(info.message).toString('utf8');
      this.flush();
    });
    tls.on('error', (err: BusinessError) => {
      this.lastError = `${err.code}: ${err.message}`;
      console.error(`[smtp] socket error ${this.lastError}`);
      this.flush();
    });
    this.tls = tls;
  }

  /** 收到一段完整响应（最后一行是 "250 " 这种）就交给等待方 */
  private flush(): void {
    if (this.waiter === null) {
      return;
    }
    const lines = this.buf.split('\r\n').filter((s: string) => s.length > 0);
    if (lines.length === 0) {
      return;
    }
    const last = lines[lines.length - 1];
    if (!/^\d{3} /.test(last)) {
      return;
    }
    const text = this.buf;
    this.buf = '';
    const w = this.waiter;
    this.waiter = null;
    w(text);
  }

  waitResponse(): Promise<string> {
    return new Promise<string>((resolve: (text: string) => void) => {
      this.waiter = resolve;
      setTimeout(() => {
        if (this.waiter !== null) {
          const w = this.waiter;
          this.waiter = null;
          w('TIMEOUT');
        }
      }, 20000);
      this.flush();
    });
  }

  async raw(data: string): Promise<void> {
    if (this.tls === null) {
      throw new Error('SMTP 还没连接');
    }
    // 统一按 ArrayBuffer 发：字符串发送在真机上会被截断（DATA 正文尤其明显）
    await this.tls.send(buffer.from(data, 'utf8').buffer);
  }

  /** 发一段原样数据（DATA 正文），不额外补 CRLF；按 ArrayBuffer 发，避免字符串被截 */
  async sendData(data: string): Promise<string> {
    if (this.tls === null) {
      throw new Error('SMTP 还没连接');
    }
    const bytes = buffer.from(data, 'utf8');
    console.info(`[smtp] >> data ${data.length} chars / ${bytes.length} bytes`);
    await this.tls.send(bytes.buffer);
    const resp = await this.waitResponse();
    console.info(`[smtp] << ${resp.replace(/\r\n/g, ' | ').slice(0, 120)}`);
    return resp;
  }

  /** 发一条命令并等响应；返回响应文本 */
  async cmd(line: string): Promise<string> {
    await this.raw(`${line}\r\n`);
    const resp = await this.waitResponse();
    console.info(`[smtp] << ${resp.replace(/\r\n/g, ' | ').slice(0, 120)}`);
    return resp;
  }

  close(): void {
    try {
      this.tls?.close();
    } catch (e) {
      // 忽略
    }
    this.tls = null;
  }
}

function b64(text: string): string {
  return buffer.from(text, 'utf8').toString('base64');
}

/** Q 编码：先还原成字节数组再按 UTF-8 解（直接 String.fromCharCode 会变成 Latin-1 乱码） */
function qpDecode(data: string): string {
  const text = data.replace(/_/g, ' ');
  const bytes: number[] = [];
  let i = 0;
  while (i < text.length) {
    const c = text.charAt(i);
    if (c === '=' && i + 2 < text.length) {
      const code = parseInt(text.substring(i + 1, i + 3), 16);
      if (!isNaN(code)) {
        bytes.push(code);
        i += 3;
        continue;
      }
    }
    bytes.push(text.charCodeAt(i));
    i += 1;
  }
  return buffer.from(new Uint8Array(bytes)).toString('utf8');
}

/** 解 =?UTF-8?B?xxx?= / =?utf-8?Q?xxx?= 这种 MIME 编码（可能连续出现多个） */
function decodeMime(raw: string): string {
  const re = /=\?([^?]+)\?([BbQq])\?([^?]*)\?=/g;
  let out = '';
  let last = 0;
  let m = re.exec(raw);
  while (m !== null) {
    out += raw.substring(last, m.index);
    const enc = m[2].toUpperCase();
    const data = m[3];
    try {
      if (enc === 'B') {
        out += buffer.from(data, 'base64').toString('utf8');
      } else {
        out += qpDecode(data);
      }
    } catch (e) {
      out += m[0];
    }
    last = m.index + m[0].length;
    m = re.exec(raw);
  }
  out += raw.substring(last);
  return out.trim();
}

export class MailHeader {
  index: number = 0;
  messageId: string = '';
  from: string = '';
  to: string = '';
  subject: string = '';
  date: string = '';
  preview: string = '';
  hasAttachment: boolean = false;
}

class ImapClient {
  private tls: socket.TLSSocket | null = null;
  private buf: string = '';
  private tag: string = '';
  private seq: number = 0;
  private resolveFn: ((text: string) => void) | null = null;
  private pattern: RegExp = /^$/;

  async connect(host: string, port: number): Promise<void> {
    let tls: socket.TLSSocket;
    try {
      tls = await upgradeTls(host, port);
      console.info('[imap] upgraded from TCP');
      try {
        await tls.connect({
          address: { address: host, port: port },
          secureOptions: {
            protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
            useRemoteCipherPrefer: true,
          },
          timeout: 15000,
        });
        console.info('[imap] handshake connect ok');
      } catch (e3) {
        console.info(`[imap] post-upgrade connect: ${errText(e3 as Object)}`);
      }
    } catch (e) {
      console.info(`[imap] upgrade failed: ${errText(e as Object)}, 走直连兜底`);
      tls = socket.constructTLSSocketInstance();
      await resolveHost(host);
      await tls.bind({ address: '0.0.0.0', port: 0, family: 1 }).catch((e2: Object) => {
        console.info(`[imap] bind skipped: ${errText(e2)}`);
      });
      await tls.connect({
        address: { address: host, port: port },
        secureOptions: {
          protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
          useRemoteCipherPrefer: true,
        },
        timeout: 15000,
      });
    }
    tls.on('message', (info: socket.SocketMessageInfo) => {
      this.buf += buffer.from(info.message).toString('utf8');
      this.pump();
    });
    this.tls = tls;
  }

  private pump(): void {
    if (this.resolveFn === null) {
      return;
    }
    if (this.pattern.test(this.buf)) {
      const text = this.buf;
      this.buf = '';
      const fn = this.resolveFn;
      this.resolveFn = null;
      fn(text);
    }
  }

  private waitFor(pattern: RegExp): Promise<string> {
    return new Promise<string>((resolve: (text: string) => void) => {
      this.pattern = pattern;
      this.resolveFn = resolve;
      setTimeout(() => {
        if (this.resolveFn !== null) {
          const fn = this.resolveFn;
          this.resolveFn = null;
          fn(this.buf);
        }
      }, 20000);
      this.pump();
    });
  }

  async greeting(): Promise<string> {
    return await this.waitFor(/^\* OK/);
  }

  async exec(command: string): Promise<string> {
    if (this.tls === null) {
      throw new Error('IMAP 还没连接');
    }
    this.seq += 1;
    this.tag = `a${this.seq}`;
    const pattern = new RegExp(`(?:^|\\r\\n)${this.tag} (OK|NO|BAD)[^\\r\\n]*\\r\\n`);
    const pending = this.waitFor(pattern);
    console.info(`[imap] >> ${this.tag} ${command.slice(0, 40)}`);
    await this.tls.send(buffer.from(`${this.tag} ${command}\r\n`, 'utf8').buffer);
    return await pending;
  }

  close(): void {
    try {
      this.tls?.close();
    } catch (e) {
      // 忽略
    }
    this.tls = null;
  }
}

/** 标准文件夹的属性标记（IMAP LIST 里 \Sent / \Drafts 这种），INBOX 永远直接返回 */
const FOLDER_ATTRS: Record<string, string> = {
  'SENT': '\\Sent',
  'DRAFTS': '\\Drafts',
  'TRASH': '\\Trash',
  'JUNK': '\\Junk',
};

/** 各文件夹常见的英文名（找不到属性标记时按名字猜） */
const FOLDER_NAMES: Record<string, string[]> = {
  'SENT': ['Sent', 'Sent Messages', 'Sent Items'],
  'DRAFTS': ['Drafts', 'Draft'],
  'TRASH': ['Trash', 'Deleted Items', 'Deleted Messages', 'Bin'],
  'JUNK': ['Junk', 'Junk Email', 'Spam', 'Bulk Mail'],
};

/** 根据逻辑文件夹名（INBOX/SENT/DRAFTS/TRASH/JUNK/OUTBOX）找到真实 IMAP 文件夹名 */
async function resolveFolder(client: ImapClient, kind: string): Promise<string> {
  if (kind === 'INBOX') {
    return 'INBOX';
  }
  if (kind === 'OUTBOX') {
    return await resolveFolder(client, 'SENT');
  }
  const attr = FOLDER_ATTRS[kind];
  const names = FOLDER_NAMES[kind];
  if (attr === undefined && names === undefined) {
    return 'INBOX';
  }
  try {
    const raw = await client.exec('LIST "" "*"');
    if (attr !== undefined) {
      for (const line of raw.split('\r\n')) {
        if (line.startsWith('* LIST') && line.indexOf(attr) >= 0) {
          const m = /"([^"]+)"\s*$/.exec(line);
          if (m !== null) {
            return m[1];
          }
        }
      }
    }
    if (names !== undefined) {
      for (const name of names) {
        if (raw.indexOf(`"${name}"`) >= 0) {
          return name;
        }
      }
    }
  } catch (e) {
    console.info(`[imap] LIST failed: ${errText(e as Object)}`);
  }
  // 找不到就退回 INBOX（或常见名兜底），避免把用户带到奇怪的地方
  if (names !== undefined && names.length > 0) {
    return names[0];
  }
  return 'INBOX';
}

/** 读某个文件夹最近 limit 封的信头；kind = 'INBOX' | 'SENT' */
export async function fetchMailList(kind: string, limit: number, sender: string = ''): Promise<MailHeader[]> {
  const cfg = await loadMailConfig();
  if (cfg.address.length === 0 || cfg.auth.length === 0 || cfg.imapHost.length === 0) {
    throw new Error('还没配置邮箱（我的 → 邮件：地址、授权码、IMAP 服务器）');
  }
  const n = limit < 1 ? 5 : (limit > 30 ? 30 : limit);
  const client = new ImapClient();
  try {
    await client.connect(cfg.imapHost, cfg.imapPort);
    const greet = await client.greeting();
    if (!greet.includes('* OK')) {
      throw new Error(`连接被拒：${greet.slice(0, 100)}`);
    }
    const login = await client.exec(`LOGIN "${cfg.address}" "${cfg.auth}"`);
    if (!login.includes(' OK')) {
      throw new Error(`登录失败：${login.slice(0, 120)}（QQ/163 用授权码，不是登录密码）`);
    }
    const folder = await resolveFolder(client, kind);
    const select = await client.exec(`SELECT "${folder}"`);
    if (!select.includes(' OK')) {
      throw new Error(`打不开文件夹 ${folder}`);
    }
    const existsMatch = /(\d+) EXISTS/.exec(select);
    const total = existsMatch !== null ? parseInt(existsMatch[1], 10) : 0;
    if (total === 0) {
      return [];
    }
    const from = Math.max(1, total - n + 1);
    if (sender.length) {
      if (!/^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$/i.test(sender)) throw new Error('请输入完整的发件人邮箱');
      const matches = parseSearchSeq(await client.exec(`SEARCH FROM "${sender}"`)).slice(-n);
      if (!matches.length) return [];
      const headers = await client.exec(`FETCH ${matches.join(',')} (BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE MESSAGE-ID)])`);
      return parseHeaders(headers, matches[0]);
    }
    const fetch = await client.exec(
      `FETCH ${from}:${total} (BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE)])`);
    return parseHeaders(fetch, from);
  } finally {
    client.close();
  }
}

export async function fetchInboxList(limit: number): Promise<MailHeader[]> {
  return await fetchMailList('INBOX', limit);
}

/** 解析 SEARCH 返回的 `* SEARCH 2 5 8` 序号列表 */
function parseSearchSeq(raw: string): number[] {
  const out: number[] = [];
  for (const line of raw.split('\r\n')) {
    if (line.startsWith('* SEARCH')) {
      const nums = line.substring('* SEARCH'.length).trim().split(/\s+/);
      for (const n of nums) {
        const v = parseInt(n, 10);
        if (!isNaN(v)) {
          out.push(v);
        }
      }
    }
  }
  return out;
}

/** 把正文预览收拾成两行摘要：去 HTML、解实体、合并空白 */
function cleanPreview(data: string): string {
  let s = data;
  s = s.replace(/<style[\s\S]*?<\/style>/gi, ' ');
  s = s.replace(/<script[\s\S]*?<\/script>/gi, ' ');
  s = s.replace(/<br\s*\/?>/gi, ' ');
  s = s.replace(/<[^>]+>/g, ' ');
  s = s.replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#\d+;/g, ' ');
  // 简单的 quoted-printable 解码（=XX 十六进制），普通 UTF-8 不含这种序列，基本无害
  s = s.replace(/=([0-9A-Fa-f]{2})/g, (_m: string, hex: string) => {
    const code = parseInt(hex, 16);
    return isNaN(code) ? _m : String.fromCharCode(code);
  });
  s = s.replace(/\s+/g, ' ').trim();
  return s.slice(0, 120);
}

/** 在已连好的连接上取正文预览（两行摘要），按序号返回；失败返回空 Map */
async function fetchPreviews(client: ImapClient, seqSet: string, firstIndex: number): Promise<Map<number, string>> {
  const map = new Map<number, string>();
  try {
    const raw = await client.exec(`FETCH ${seqSet} (BODY.PEEK[TEXT]<0.160>)`);
    const marker = 'BODY[TEXT]<0>';
    let pos = 0;
    while (true) {
      const at = raw.indexOf(marker, pos);
      if (at < 0) {
        break;
      }
      // 从 at 往前找最近的 "* N FETCH (" 得到本封序号
      let seq = firstIndex;
      const prefix = raw.substring(0, at);
      const seqRe = /(\d+)\s+FETCH\s*\(/g;
      let m2 = seqRe.exec(prefix);
      while (m2 !== null) {
        seq = parseInt(m2[1], 10);
        m2 = seqRe.exec(prefix);
      }
      const after = at + marker.length;
      const tail = raw.substring(after);
      const lit = /\s*\{(\d+)\}\r\n/.exec(tail);
      if (lit !== null) {
        const size = parseInt(lit[1], 10);
        const start = after + lit.index + lit[0].length;
        if (start + size <= raw.length) {
          const content = cleanPreview(raw.substr(start, size));
          if (content.length > 0) {
            map.set(seq, content);
          }
          pos = start + size;
          continue;
        }
      }
      // NIL / "" / 纯文本直接内联，没有字面量：跳过这封
      pos = after;
    }
  } catch (e) {
    console.info(`[imap] preview fetch failed: ${errText(e as Object)}`);
  }
  return map;
}

/** 在已连好的连接上取「哪些信带附件」：FETCH BODYSTRUCTURE，块里有 "attachment" 处置即算 */
async function fetchHasAttachments(client: ImapClient, seqSet: string): Promise<Set<number>> {
  const set = new Set<number>();
  try {
    const raw = await client.exec(`FETCH ${seqSet} BODYSTRUCTURE`);
    let curSeq = -1;
    let curBlock = '';
    const lines = raw.split('\r\n');
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const m = /^\*\s+(\d+)\s+FETCH/.exec(line);
      if (m !== null) {
        if (curSeq >= 0 && curBlock.toLowerCase().indexOf('"attachment"') >= 0) {
          set.add(curSeq);
        }
        curSeq = parseInt(m[1], 10);
        curBlock = line;
      } else if (curSeq >= 0) {
        curBlock += line;
      }
    }
    if (curSeq >= 0 && curBlock.toLowerCase().indexOf('"attachment"') >= 0) {
      set.add(curSeq);
    }
  } catch (e) {
    console.info(`[imap] bodystructure fetch failed: ${errText(e as Object)}`);
  }
  return set;
}

/**
 * 连一次取信头 + 正文预览（两行摘要）。
 * kind 支持：INBOX / SENT / DRAFTS / TRASH / JUNK / OUTBOX（真实文件夹）与
 * UNREAD / STARRED（在 INBOX 里按 UNSEEN / FLAGGED 搜索的虚拟文件夹）。
 */
export async function fetchMailListWithPreview(kind: string, limit: number): Promise<MailHeader[]> {
  const cfg = await loadMailConfig();
  if (cfg.address.length === 0 || cfg.auth.length === 0 || cfg.imapHost.length === 0) {
    throw new Error('还没配置邮箱（我的 → 邮件：地址、授权码、IMAP 服务器）');
  }
  const n = limit < 1 ? 5 : (limit > 30 ? 30 : limit);
  const client = new ImapClient();
  try {
    await client.connect(cfg.imapHost, cfg.imapPort);
    const greet = await client.greeting();
    if (!greet.includes('* OK')) {
      throw new Error(`连接被拒：${greet.slice(0, 100)}`);
    }
    const login = await client.exec(`LOGIN "${cfg.address}" "${cfg.auth}"`);
    if (!login.includes(' OK')) {
      throw new Error(`登录失败：${login.slice(0, 120)}（QQ/163 用授权码，不是登录密码）`);
    }

    let seqs: number[] = [];
    let firstIndex = 1;
    if (kind === 'UNREAD' || kind === 'STARRED') {
      const select = await client.exec('SELECT "INBOX"');
      if (!select.includes(' OK')) {
        throw new Error('打不开收件箱');
      }
      const flag = kind === 'UNREAD' ? 'UNSEEN' : 'FLAGGED';
      const search = await client.exec(`SEARCH ${flag}`);
      seqs = parseSearchSeq(search);
      if (seqs.length === 0) {
        return [];
      }
      seqs = seqs.slice(Math.max(0, seqs.length - n));
      firstIndex = seqs[0];
    } else {
      const folder = await resolveFolder(client, kind);
      const select = await client.exec(`SELECT "${folder}"`);
      if (!select.includes(' OK')) {
        throw new Error(`打不开文件夹 ${folder}`);
      }
      const existsMatch = /(\d+) EXISTS/.exec(select);
      const total = existsMatch !== null ? parseInt(existsMatch[1], 10) : 0;
      if (total === 0) {
        return [];
      }
      const from = Math.max(1, total - n + 1);
      for (let i = from; i <= total; i++) {
        seqs.push(i);
      }
      firstIndex = from;
    }

    const seqSet = seqs.join(',');
    const headersRaw = await client.exec(`FETCH ${seqSet} (BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE)])`);
    const headers = parseHeaders(headersRaw, firstIndex);
    const previews = await fetchPreviews(client, seqSet, firstIndex);
    const withAttach = await fetchHasAttachments(client, seqSet);
    for (const h of headers) {
      const p = previews.get(h.index);
      if (p !== undefined) {
        h.preview = p;
      }
      if (withAttach.has(h.index)) {
        h.hasAttachment = true;
      }
    }
    return headers;
  } finally {
    client.close();
  }
}

/** 读最近 limit 封邮件的信头，拼成给人看的字符串（AI 工具用） */
export async function fetchInbox(limit: number): Promise<string> {
  try {
    const headers = await fetchInboxList(limit);
    if (headers.length === 0) {
      return '收件箱是空的（或还没收到邮件）';
    }
    const lines: string[] = [];
    for (const h of headers) {
      lines.push(`#${h.index} ${h.date} | ${decodeMime(h.from)} | ${decodeMime(h.subject)}`);
    }
    return lines.join('\n');
  } catch (err) {
    return `收信出错：${err instanceof Error ? err.message : err}`;
  }
}

/** 取第 seq 封的正文（multipart 取 text/plain 优先、否则 text/html；附件不塞进正文） */
export async function fetchMailBody(seq: number, kind: string = 'INBOX'): Promise<string> {
  const cfg = await loadMailConfig();
  if (cfg.address.length === 0 || cfg.auth.length === 0) {
    throw new Error('还没配置邮箱');
  }
  const client = new ImapClient();
  try {
    await client.connect(cfg.imapHost, cfg.imapPort);
    await client.greeting();
    const login = await client.exec(`LOGIN "${cfg.address}" "${cfg.auth}"`);
    if (!login.includes(' OK')) {
      throw new Error('IMAP 登录失败（授权码）');
    }
    const folder = await resolveFolder(client, kind);
    await client.exec(`SELECT "${folder}"`);
    const raw = await client.exec(`FETCH ${seq} BODY.PEEK[]`);
    const message = extractLiteral(raw);
    return parseMailMessage(message).body;
  } finally {
    client.close();
  }
}

/** IMAP 的 {123}\r\n<123 字节> 字面量 */
function extractLiteral(raw: string): string {
  const m = /\{(\d+)\}\r\n/.exec(raw);
  if (m === null) {
    return '';
  }
  const start = m.index + m[0].length;
  const size = parseInt(m[1], 10);
  return raw.substr(start, size);
}

export interface MailAttachment {
  name: string;
  size: number;
  part: string;
  encoding: string;
}

export interface MailParseResult {
  body: string;
  attachments: MailAttachment[];
}

function unfold(head: string): string {
  const lines = head.split('\r\n');
  const out: string[] = [];
  for (const line of lines) {
    if ((line.startsWith(' ') || line.startsWith('\t')) && out.length > 0) {
      out[out.length - 1] += line.trim();
    } else {
      out.push(line);
    }
  }
  return out.join('\r\n');
}

function getHeader(head: string, name: string): string {
  const re = new RegExp(`^${name}:\\s*(.*)$`, 'mi');
  const m = re.exec(head);
  return m === null ? '' : m[1].trim();
}

function parseParams(s: string): Record<string, string> {
  const out: Record<string, string> = {};
  const segs = s.split(';');
  for (let i = 0; i < segs.length; i++) {
    const part = segs[i].trim();
    if (part.length === 0) {
      continue;
    }
    const eq = part.indexOf('=');
    if (eq < 0) {
      continue;
    }
    const key = part.substring(0, eq).trim().toLowerCase();
    let val = part.substring(eq + 1).trim();
    if (val.length >= 2 && val.startsWith('"') && val.endsWith('"')) {
      val = val.substring(1, val.length - 1);
    }
    out[key] = val;
  }
  return out;
}

function mergeParams(src: Record<string, string>, dst: Record<string, string>): void {
  const keys = Object.keys(src);
  for (let i = 0; i < keys.length; i++) {
    dst[keys[i]] = src[keys[i]];
  }
}

function parseContentType(head: string): Record<string, string> {
  const raw = getHeader(head, 'Content-Type');
  const semi = raw.indexOf(';');
  const out: Record<string, string> = {};
  out['mime'] = (semi >= 0 ? raw.substring(0, semi) : raw).trim().toLowerCase();
  if (semi >= 0) {
    mergeParams(parseParams(raw.substring(semi + 1)), out);
  }
  return out;
}

function parseDisposition(head: string): Record<string, string> {
  const raw = getHeader(head, 'Content-Disposition');
  const out: Record<string, string> = {};
  out['value'] = raw.split(';')[0].trim().toLowerCase();
  const semi = raw.indexOf(';');
  if (semi >= 0) {
    mergeParams(parseParams(raw.substring(semi + 1)), out);
  }
  return out;
}

/** filename*=UTF-8''%E6%96%87... （RFC 2231）→ UTF-8 文件名 */
function decodeRfc2231(v: string): string {
  const m = /^([^']*)'([^']*)'(.*)$/.exec(v);
  if (m === null) {
    return v;
  }
  try {
    return decodeURIComponent(m[3].replace(/\+/g, '%20'));
  } catch (e) {
    return m[3];
  }
}

function filenameOf(ct: Record<string, string>, disp: Record<string, string>): string {
  const dStar = disp['filename*'] ?? '';
  if (dStar.length > 0) {
    return decodeRfc2231(dStar);
  }
  const df = disp['filename'] ?? '';
  if (df.length > 0) {
    return decodeMime(df);
  }
  const nStar = ct['name*'] ?? '';
  if (nStar.length > 0) {
    return decodeRfc2231(nStar);
  }
  const nf = ct['name'] ?? '';
  if (nf.length > 0) {
    return decodeMime(nf);
  }
  return '';
}

/** quoted-printable → 字节数组（二进制附件用） */
function qpToBytes(text: string): Uint8Array {
  const joined = text.replace(/=\r\n/g, '').replace(/=\n/g, '');
  const bytes: number[] = [];
  let i = 0;
  while (i < joined.length) {
    const c = joined.charAt(i);
    if (c === '=' && i + 2 < joined.length) {
      const code = parseInt(joined.substring(i + 1, i + 3), 16);
      if (!isNaN(code)) {
        bytes.push(code);
        i += 3;
        continue;
      }
    }
    bytes.push(joined.charCodeAt(i) & 0xff);
    i += 1;
  }
  return new Uint8Array(bytes);
}

/** 把正文部分按 Content-Transfer-Encoding 解成 UTF-8 文本 */
function decodeText(body: string, encoding: string): string {
  try {
    if (encoding === 'base64') {
      return buffer.from(body.replace(/\s+/g, ''), 'base64').toString('utf8');
    }
    if (encoding === 'quoted-printable') {
      return buffer.from(qpToBytes(body)).toString('utf8');
    }
  } catch (e) {
    // 解码失败按原文
  }
  return body;
}

/** 估计附件解码后的大小（字节） */
function estimateSize(body: string, encoding: string): number {
  try {
    if (encoding === 'base64') {
      return Math.floor(body.replace(/\s+/g, '').length * 3 / 4);
    }
    if (encoding === 'quoted-printable') {
      return qpToBytes(body).length;
    }
  } catch (e) {
    // 忽略
  }
  return body.length;
}

function stripHtmlTags(html: string): string {
  let t = html.replace(/<style[\s\S]*?<\/style>/gi, ' ');
  t = t.replace(/<script[\s\S]*?<\/script>/gi, ' ');
  t = t.replace(/<br\s*\/?>/gi, '\n');
  t = t.replace(/<[^>]+>/g, ' ');
  t = t.replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>').replace(/&quot;/g, '"');
  return t.replace(/[ \t]+/g, ' ').replace(/\n{3,}/g, '\n\n').trim();
}

interface ParsedMail {
  plain: string;
  html: string;
  attachments: MailAttachment[];
}

/** 按 boundary 把一个 multipart 正文切成若干子 part（忽略导言/epilogue） */
function splitMultipart(body: string, boundary: string): string[] {
  const parts: string[] = [];
  const delim = `--${boundary}`;
  const endDelim = `${delim}--`;
  let started = false;
  let cur: string[] = [];
  const lines = body.split('\r\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const t = line.trim();
    if (t === delim) {
      if (started) {
        parts.push(cur.join('\r\n'));
      }
      started = true;
      cur = [];
      continue;
    }
    if (t === endDelim) {
      if (started && cur.length > 0) {
        parts.push(cur.join('\r\n'));
      }
      started = false;
      cur = [];
      break;
    }
    if (started) {
      cur.push(line);
    }
  }
  if (started && cur.length > 0) {
    parts.push(cur.join('\r\n'));
  }
  return parts;
}

/** 递归解析 MIME：返回纯文本 / HTML 正文与附件清单（part 是 IMAP 的 BODY[part] 路径） */
function parsePart(message: string, path: string): ParsedMail {
  const sp = message.indexOf('\r\n\r\n');
  const head = sp >= 0 ? message.substring(0, sp) : message;
  const body = sp >= 0 ? message.substring(sp + 4) : '';
  const unfolded = unfold(head);
  const ct = parseContentType(unfolded);
  const disp = parseDisposition(unfolded);
  const encoding = getHeader(unfolded, 'Content-Transfer-Encoding').toLowerCase();
  const mime = ct['mime'] ?? '';

  const result: ParsedMail = { plain: '', html: '', attachments: [] };

  if (mime.startsWith('multipart/')) {
    const boundary = ct['boundary'] ?? '';
    if (boundary.length === 0) {
      return result;
    }
    const parts = splitMultipart(body, boundary);
    for (let i = 0; i < parts.length; i++) {
      const childPath = path.length === 0 ? `${i + 1}` : `${path}.${i + 1}`;
      const child = parsePart(parts[i], childPath);
      if (child.plain.length > 0 && result.plain.length === 0) {
        result.plain = child.plain;
      }
      if (child.html.length > 0 && result.html.length === 0) {
        result.html = child.html;
      }
      for (const a of child.attachments) {
        result.attachments.push(a);
      }
    }
    return result;
  }

  const name = filenameOf(ct, disp);
  const isText = mime === 'text/plain' || mime === 'text/html';
  const isAttachment = disp['value'] === 'attachment'
    || (name.length > 0 && disp['value'] === '' && !isText);

  if (isAttachment) {
    result.attachments.push({
      name: name.length > 0 ? name : `附件${path}`,
      size: estimateSize(body, encoding),
      part: path.length === 0 ? '1' : path,
      encoding: encoding,
    });
    return result;
  }

  if (isText) {
    const text = decodeText(body, encoding);
    if (mime === 'text/plain') {
      result.plain = text;
    } else {
      result.html = text;
    }
  }
  return result;
}

/** 解析整封邮件原始正文 → 正文文本 + 附件清单 */
export function parseMailMessage(message: string): MailParseResult {
  if (message.length === 0) {
    return { body: '（这封邮件读不出正文）', attachments: [] };
  }
  const parsed = parsePart(message, '');
  let body = parsed.plain;
  if (body.length === 0 && parsed.html.length > 0) {
    body = stripHtmlTags(parsed.html);
  }
  if (body.length === 0 && parsed.attachments.length === 0) {
    return { body: '（这封邮件没有正文）', attachments: [] };
  }
  return { body: body.trim().slice(0, 6000), attachments: parsed.attachments };
}

/** 取第 seq 封的附件清单（只列名字/大小/part，不取内容） */
export async function fetchMailAttachments(seq: number, kind: string = 'INBOX'): Promise<MailAttachment[]> {
  const cfg = await loadMailConfig();
  if (cfg.address.length === 0 || cfg.auth.length === 0) {
    throw new Error('还没配置邮箱');
  }
  const client = new ImapClient();
  try {
    await client.connect(cfg.imapHost, cfg.imapPort);
    await client.greeting();
    const login = await client.exec(`LOGIN "${cfg.address}" "${cfg.auth}"`);
    if (!login.includes(' OK')) {
      throw new Error('IMAP 登录失败（授权码）');
    }
    const folder = await resolveFolder(client, kind);
    await client.exec(`SELECT "${folder}"`);
    const raw = await client.exec(`FETCH ${seq} BODY.PEEK[]`);
    return parseMailMessage(extractLiteral(raw)).attachments;
  } finally {
    client.close();
  }
}

/** 取第 seq 封第 part 个附件的解码后字节（ArrayBuffer；只对 base64 / quoted-printable 可靠） */
export async function fetchMailAttachmentContent(seq: number, kind: string, part: string, encoding: string): Promise<ArrayBuffer> {
  const cfg = await loadMailConfig();
  if (cfg.address.length === 0 || cfg.auth.length === 0) {
    throw new Error('还没配置邮箱');
  }
  const client = new ImapClient();
  try {
    await client.connect(cfg.imapHost, cfg.imapPort);
    await client.greeting();
    const login = await client.exec(`LOGIN "${cfg.address}" "${cfg.auth}"`);
    if (!login.includes(' OK')) {
      throw new Error('IMAP 登录失败（授权码）');
    }
    const folder = await resolveFolder(client, kind);
    await client.exec(`SELECT "${folder}"`);
    const raw = await client.exec(`FETCH ${seq} BODY[${part}]`);
    const content = extractLiteral(raw);
    if (encoding === 'base64') {
      return buffer.from(content.replace(/\s+/g, ''), 'base64').buffer;
    }
    if (encoding === 'quoted-printable') {
      return buffer.from(qpToBytes(content)).buffer;
    }
    return buffer.from(content, 'utf8').buffer;
  } finally {
    client.close();
  }
}

function parseHeaders(raw: string, firstIndex: number): MailHeader[] {
  const out: MailHeader[] = [];
  // 先把折行（以空格/制表符开头的续行）拼回去，否则长主题只拿到前一段 encoded-word
  const folded: string[] = [];
  for (const line of raw.split('\r\n')) {
    if ((line.startsWith(' ') || line.startsWith('\t')) && folded.length > 0) {
      folded[folded.length - 1] += line.trim();
    } else {
      folded.push(line);
    }
  }
  let index = firstIndex;
  let messageId = '';
  let from = '';
  let to = '';
  let subject = '';
  let date = '';
  for (const line of folded) {
    const fm = /^\*\s+(\d+)\s+FETCH/.exec(line);
    if (fm !== null) {
      if (from.length > 0 || subject.length > 0) {
        const h = new MailHeader();
        h.index = index;
        h.messageId = messageId;
        h.from = from;
        h.to = to;
        h.subject = subject;
        h.date = date;
        out.push(h);
      }
      from = '';
      to = '';
      subject = '';
      date = '';
      index = parseInt(fm[1], 10);
      messageId = '';
      continue;
    }
    if (/^message-id:/i.test(line)) {
      messageId = line.substring(11).trim();
    } else if (/^from:/i.test(line)) {
      from = decodeMime(line.substring(5).trim());
    } else if (line.startsWith('To:')) {
      to = decodeMime(line.substring(3).trim());
    } else if (line.startsWith('Subject:')) {
      subject = decodeMime(line.substring(8).trim());
    } else if (line.startsWith('Date:')) {
      date = line.substring(5).trim();
    }
  }
  if (from.length > 0 || subject.length > 0) {
    const h = new MailHeader();
    h.index = index;
    h.messageId = messageId;
    h.from = from;
    h.to = to;
    h.subject = subject;
    h.date = date;
    out.push(h);
  }
  return out;
}

function expectCode(resp: string, code: string): boolean {
  return resp.startsWith(code);
}

/** 把收件人字符串拆成地址数组（逗号 / 分号 / 中文顿号都认） */
function splitAddrs(text: string): string[] {
  return text.split(/[,;，；]/).map((s: string) => s.trim()).filter((s: string) => s.length > 0);
}

/** 发一封纯文本邮件；返回给人看的结果说明 */
export async function sendMail(to: string, cc: string, subject: string, body: string): Promise<string> {
  const cfg = await loadMailConfig();
  if (!cfg.ok()) {
    return '还没配置邮箱：我的 → 邮件里填地址、授权码、SMTP 服务器';
  }
  if (to.trim().length === 0) {
    return '收件人为空';
  }
  const toList = splitAddrs(to);
  const ccList = splitAddrs(cc);
  const allRcpts: string[] = toList.concat(ccList);
  const client = new SmtpClient();
  try {
    await client.connect(cfg.smtpHost, cfg.smtpPort);
    let resp = await client.waitResponse();
    if (!expectCode(resp, '220')) {
      return `连接被拒：${resp.slice(0, 120)}`;
    }
    resp = await client.cmd('EHLO danlume');
    if (!expectCode(resp, '250')) {
      return `EHLO 失败：${resp.slice(0, 120)}`;
    }
    resp = await client.cmd('AUTH LOGIN');
    if (!expectCode(resp, '334')) {
      return `服务器不支持 AUTH LOGIN：${resp.slice(0, 120)}`;
    }
    await client.cmd(b64(cfg.address));
    resp = await client.cmd(b64(cfg.auth));
    if (!expectCode(resp, '235')) {
      return `登录失败：${resp.slice(0, 120)}（QQ/163 要用「授权码」不是登录密码）`;
    }
    resp = await client.cmd(`MAIL FROM:<${cfg.address}>`);
    if (!expectCode(resp, '250')) {
      return `MAIL FROM 被拒：${resp.slice(0, 120)}`;
    }
    for (const rcpt of allRcpts) {
      resp = await client.cmd(`RCPT TO:<${rcpt}>`);
      if (!expectCode(resp, '250') && !expectCode(resp, '251')) {
        return `收件人 ${rcpt} 被拒：${resp.slice(0, 120)}`;
      }
    }
    resp = await client.cmd('DATA');
    if (!expectCode(resp, '354')) {
      return `DATA 被拒：${resp.slice(0, 120)}`;
    }
    const date = new Date().toUTCString();
    const safeBody = body.replace(/\r?\n/g, '\r\n');
    const stuffed = safeBody.split('\r\n').map((line: string) => line.startsWith('.') ? `.${line}` : line).join('\r\n');
    const headers: string[] = [
      `From: <${cfg.address}>`,
      `To: ${toList.map((a: string) => `<${a}>`).join(', ')}`,
    ];
    if (ccList.length > 0) {
      headers.push(`Cc: ${ccList.map((a: string) => `<${a}>`).join(', ')}`);
    }
    headers.push(`Subject: =?UTF-8?B?${b64(subject)}?=`);
    headers.push(`Date: ${date}`);
    headers.push('MIME-Version: 1.0');
    headers.push('Content-Type: text/plain; charset=UTF-8');
    headers.push('Content-Transfer-Encoding: base64');
    headers.push('');
    headers.push('');
    const payload = `${headers.join('\r\n')}${b64(stuffed)}\r\n.\r\n`;
    resp = await client.sendData(payload);
    if (!expectCode(resp, '250')) {
      return `发送失败：${resp.slice(0, 120)}`;
    }
    await client.cmd('QUIT');
    return `已发送给 ${to.trim()}`;
  } catch (err) {
    const extra = client.lastError.length > 0 ? ` / socket ${client.lastError}` : '';
    const text = err instanceof Error ? err.message : errText(err as Object);
    return `发信出错：${text}（${cfg.smtpHost}:${cfg.smtpPort}）${extra}`;
  } finally {
    client.close();
  }
}
