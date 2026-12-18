'use strict';

/*
 * I我家書架 書單伺服器
 *
 * 公開：
 *   GET  /books.json            App 讀取的書單（預設加密，金鑰只在設定 QR Code 裡）
 *   GET  /files/books/<檔名>     書檔（檔名含版本號，可長期快取）
 *   GET  /files/covers/<檔名>    封面
 * 後台（需登入）：
 *   /admin/                     網頁後台
 *   /api/...                    後台 API
 *
 * 帳號管理（命令列）：
 *   node server.js user add <名稱>
 *   node server.js user passwd <名稱>
 *   node server.js user remove <名稱>
 *   node server.js user list
 */

const express = require('express');
const multer = require('multer');
const QRCode = require('qrcode');
const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const crypto = require('crypto');
const { execFile, spawnSync } = require('child_process');
const readline = require('readline');

// ---------------------------------------------------------------- 設定

const DATA_DIR = path.resolve(process.env.DATA_DIR || path.join(__dirname, 'data'));
const PORT = Number(process.env.PORT) || 8080;
const HOST = process.env.HOST || '0.0.0.0';
const MAX_BOOK_MB = Number(process.env.MAX_BOOK_MB) || 500;
const MAX_ZIP_MB = Number(process.env.MAX_ZIP_MB) || 500;
const MAX_COVER_MB = 15;
const HISTORY_KEEP = Number(process.env.HISTORY_KEEP) || 100;
const SESSION_DAYS = 30;
// PDF 壓縮（需要 Ghostscript）：off / screen(72dpi) / ebook(150dpi，預設) / printer(300dpi)
const PDF_COMPRESS = (process.env.PDF_COMPRESS || 'ebook').toLowerCase();

const CATALOG_FILE = path.join(DATA_DIR, 'books.json');
const USERS_FILE = path.join(DATA_DIR, 'users.json');
const SECRET_FILE = path.join(DATA_DIR, '.session-secret');
const CATALOG_KEY_FILE = path.join(DATA_DIR, '.catalog-key');
// 書單加密：預設開啟；CATALOG_ENCRYPT=0 可關閉（給還沒更新的舊版 App）
const ENCRYPT_CATALOG = !/^(0|false|no|off)$/i.test(process.env.CATALOG_ENCRYPT || '');
const FILES_DIR = path.join(DATA_DIR, 'files');
const BOOKS_DIR = path.join(FILES_DIR, 'books');
const ZIPS_DIR = path.join(FILES_DIR, 'zips');
const COVERS_DIR = path.join(FILES_DIR, 'covers');
const HISTORY_DIR = path.join(DATA_DIR, 'history');
const TMP_DIR = path.join(DATA_DIR, 'tmp');

const BOOK_EXTENSIONS = new Set([
  'pdf', 'epub', 'txt', 'md', 'rtf', 'html',
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'pages', 'numbers', 'key',
  'png', 'jpg', 'jpeg', 'heic', 'zip',
]);

for (const dir of [DATA_DIR, BOOKS_DIR, ZIPS_DIR, COVERS_DIR, HISTORY_DIR, TMP_DIR]) {
  fs.mkdirSync(dir, { recursive: true });
}

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

// ---------------------------------------------------------------- 帳號

function loadUsers() {
  try {
    return JSON.parse(fs.readFileSync(USERS_FILE, 'utf8')).users || {};
  } catch {
    return {};
  }
}

function saveUsers(users) {
  writeFileAtomicSync(USERS_FILE, JSON.stringify({ users }, null, 2));
}

function hashPassword(password, salt = crypto.randomBytes(16).toString('hex')) {
  const hash = crypto.scryptSync(password, salt, 64).toString('hex');
  return { salt, hash };
}

function verifyPassword(user, password) {
  if (!user) {
    // 帳號不存在時也做一次雜湊，避免用回應時間猜帳號
    crypto.scryptSync(password, 'x'.repeat(32), 64);
    return false;
  }
  const { hash } = hashPassword(password, user.salt);
  return crypto.timingSafeEqual(Buffer.from(hash, 'hex'), Buffer.from(user.hash, 'hex'));
}

function validUsername(name) {
  return typeof name === 'string' && /^[\p{L}\p{N}._-]{1,32}$/u.test(name);
}

// ---------------------------------------------------------------- 登入狀態（簽章 cookie）

function sessionSecret() {
  if (process.env.SESSION_SECRET) return process.env.SESSION_SECRET;
  try {
    return fs.readFileSync(SECRET_FILE, 'utf8').trim();
  } catch {
    const secret = crypto.randomBytes(32).toString('hex');
    fs.writeFileSync(SECRET_FILE, secret, { mode: 0o600 });
    return secret;
  }
}

// ---------------------------------------------------------------- 書單加密
//
// /books.json 用 AES-256-GCM 加密。金鑰只放在設定連結的 #k=… 裡（網址 # 後面的部分
// 瀏覽器和 App 都不會送給伺服器），所以直接打開書單網址只會看到一串亂碼。

function catalogKey() {
  try {
    const key = fs.readFileSync(CATALOG_KEY_FILE, 'utf8').trim();
    if (Buffer.from(key, 'base64url').length === 32) return key;
  } catch { /* 第一次啟動 */ }
  const key = crypto.randomBytes(32).toString('base64url');
  fs.writeFileSync(CATALOG_KEY_FILE, key, { mode: 0o600 });
  return key;
}

/** 回傳 { format, data }，data = base64(nonce 12 bytes ‖ 密文 ‖ tag 16 bytes) */
function encryptCatalog(text, key) {
  const nonce = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', Buffer.from(key, 'base64url'), nonce);
  const body = Buffer.concat([cipher.update(text, 'utf8'), cipher.final()]);
  return { format: 'ibookstore-encrypted-v1', data: Buffer.concat([nonce, body, cipher.getAuthTag()]).toString('base64') };
}

function decryptCatalog(envelope, key) {
  const raw = Buffer.from(envelope.data, 'base64');
  const decipher = crypto.createDecipheriv('aes-256-gcm', Buffer.from(key, 'base64url'), raw.subarray(0, 12));
  decipher.setAuthTag(raw.subarray(raw.length - 16));
  return Buffer.concat([decipher.update(raw.subarray(12, raw.length - 16)), decipher.final()]).toString('utf8');
}

function sign(value, secret) {
  return crypto.createHmac('sha256', secret).update(value).digest('base64url');
}

function createSessionToken(username, secret) {
  const payload = Buffer.from(JSON.stringify({ u: username, exp: Date.now() + SESSION_DAYS * 864e5 })).toString('base64url');
  return `${payload}.${sign(payload, secret)}`;
}

function readSessionToken(token, secret) {
  if (typeof token !== 'string') return null;
  const [payload, signature] = token.split('.');
  if (!payload || !signature) return null;
  const expected = sign(payload, secret);
  if (expected.length !== signature.length ||
      !crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(signature))) return null;
  try {
    const data = JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
    return data.exp > Date.now() ? data.u : null;
  } catch {
    return null;
  }
}

function parseCookies(header = '') {
  const out = {};
  for (const part of header.split(';')) {
    const i = part.indexOf('=');
    if (i > 0) out[part.slice(0, i).trim()] = decodeURIComponent(part.slice(i + 1).trim());
  }
  return out;
}

// ---------------------------------------------------------------- 書單

const DEFAULT_CATALOG = {
  name: '我的書單',
  categories: [{ id: 'general', name: '一般' }],
  books: [],
};

function writeFileAtomicSync(file, content) {
  const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
  fs.writeFileSync(tmp, content);
  fs.renameSync(tmp, file);
}

async function writeFileAtomic(file, content) {
  const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
  await fsp.writeFile(tmp, content);
  await fsp.rename(tmp, file);
}

const ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z.\-]{0,31}$/;

function str(value, max, field, { required = false } = {}) {
  if (value === undefined || value === null || value === '') {
    if (required) throw new HttpError(400, `「${field}」必填`);
    return undefined;
  }
  if (typeof value !== 'string') throw new HttpError(400, `「${field}」格式錯誤`);
  const trimmed = value.trim();
  if (required && !trimmed) throw new HttpError(400, `「${field}」必填`);
  if (trimmed.length > max) throw new HttpError(400, `「${field}」太長（最多 ${max} 字）`);
  return trimmed || undefined;
}

/** 檢查並整理整份書單；回傳乾淨的新物件。 */
function normalizeCatalog(input) {
  if (!input || typeof input !== 'object' || !Array.isArray(input.books)) {
    throw new HttpError(400, '書單格式錯誤：缺少 books 陣列');
  }
  const categories = [];
  const catIDs = new Set();
  for (const c of input.categories || []) {
    const id = str(c.id, 64, '分類 ID', { required: true });
    if (!ID_RE.test(id)) throw new HttpError(400, `分類 ID「${id}」只能用英文、數字、._-`);
    if (catIDs.has(id)) throw new HttpError(400, `分類 ID「${id}」重複`);
    catIDs.add(id);
    categories.push({ id, name: str(c.name, 40, '分類名稱', { required: true }) });
  }
  const books = [];
  const bookIDs = new Set();
  for (const b of input.books) books.push(normalizeBook(b, catIDs, bookIDs));
  const out = { name: str(input.name, 80, '書單名稱') || DEFAULT_CATALOG.name };
  if (input.baseURL) out.baseURL = str(input.baseURL, 500, 'baseURL');
  out.categories = categories;
  out.books = books;
  out.tsv = 'tsv.zip';
  return out;
}

function normalizeBook(b, catIDs, bookIDs) {
  const id = String(b.id ?? '').trim();
  if (!ID_RE.test(id)) throw new HttpError(400, `書的 ID「${id}」只能用英文、數字、._-（最多 64 字）`);
  if (bookIDs.has(id)) throw new HttpError(400, `書的 ID「${id}」重複`);
  bookIDs.add(id);
  const version = String(b.version ?? '1.0').trim() || '1.0';
  if (!VERSION_RE.test(version)) throw new HttpError(400, `版本號「${version}」格式錯誤（例如 1.0、2.1.3）`);
  let category = str(b.category, 64, '分類');
  if (category && !catIDs.has(category)) category = undefined;
  const book = {
    id,
    title: str(b.title, 200, '書名', { required: true }),
    author: str(b.author, 100, '作者'),
    category,
    version,
    url: str(b.url, 1000, '書檔網址') || '',
    /** 用戶從後台上傳的 zip：server 不解開，原樣存放，App 同步後直接下載。 */
    zip: str(b.zip, 1000, 'zip 檔網址'),
    cover: str(b.cover, 1000, '封面網址'),
    format: str(b.format, 16, '格式'),
    size: Number.isFinite(b.size) && b.size >= 0 ? Math.round(b.size) : undefined,
    summary: str(b.summary, 2000, '簡介'),
    secret: b.secret === true ? true : undefined,
  };
  for (const key of Object.keys(book)) if (book[key] === undefined) delete book[key];
  return book;
}

/** "1.2" → "1.3"、"2" → "3"、"1.0.9" → "1.0.10"、"beta" → "beta.1" */
function bumpVersion(version) {
  const parts = String(version || '1.0').split('.');
  const last = parts[parts.length - 1];
  if (/^\d+$/.test(last)) parts[parts.length - 1] = String(Number(last) + 1);
  else parts.push('1');
  return parts.join('.');
}

function slugify(title) {
  const ascii = String(title || '')
    .normalize('NFKD')
    .replace(/[^\x00-\x7F]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40);
  return ascii.length >= 3 ? ascii : `book-${Date.now().toString(36)}${crypto.randomBytes(2).toString('hex')}`;
}

function safeName(value) {
  return String(value).replace(/[^A-Za-z0-9._-]/g, '_');
}

// 狀態與寫入佇列：所有修改排隊依序處理，避免多人同時編輯互相覆蓋
const state = { revision: 1, catalog: null, updatedAt: null, updatedBy: null };
let queue = Promise.resolve();

function loadCatalog() {
  try {
    state.catalog = normalizeCatalog(JSON.parse(fs.readFileSync(CATALOG_FILE, 'utf8')));
    state.updatedAt = fs.statSync(CATALOG_FILE).mtime.toISOString();
  } catch (err) {
    if (err.code !== 'ENOENT') {
      console.error(`無法讀取 ${CATALOG_FILE}：${err.message}`);
      process.exit(1);
    }
    state.catalog = structuredClone(DEFAULT_CATALOG);
    writeFileAtomicSync(CATALOG_FILE, JSON.stringify(state.catalog, null, 2) + '\n');
    state.updatedAt = new Date().toISOString();
  }
}

/** 在佇列中套用一次修改：先備份、再寫入。fn 可以是 async，可以丟 HttpError。 */
function mutate(username, action, fn) {
  const run = queue.then(async () => {
    const draft = structuredClone(state.catalog);
    const result = await fn(draft);
    const next = normalizeCatalog(draft);
    await backupCurrent(username, action);
    await writeFileAtomic(CATALOG_FILE, JSON.stringify(next, null, 2) + '\n');
    state.catalog = next;
    state.revision += 1;
    state.updatedAt = new Date().toISOString();
    state.updatedBy = username;
    console.log(`[${state.updatedAt}] ${username}: ${action}`);
    return result;
  });
  queue = run.catch(() => {});
  return run;
}

async function backupCurrent(username, action) {
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const name = `${stamp}-${crypto.randomBytes(2).toString('hex')}__${safeName(username)}__${safeName(action).slice(0, 40)}.json`;
  try {
    await fsp.copyFile(CATALOG_FILE, path.join(HISTORY_DIR, name));
  } catch (err) {
    if (err.code !== 'ENOENT') throw err;
  }
  const files = (await fsp.readdir(HISTORY_DIR)).filter((f) => f.endsWith('.json')).sort();
  for (const old of files.slice(0, Math.max(0, files.length - HISTORY_KEEP))) {
    await fsp.unlink(path.join(HISTORY_DIR, old)).catch(() => {});
  }
}

/**
 * 產生 ZIP 檔案（store-only，不壓縮）。
 * 適合文字內容（如 TSV）；二進位大檔建議改用其他工具。
 * 每 entry: { name, data }，data 為 Buffer。
 */
function zipFile(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const e of entries) {
    const name = Buffer.from(e.name, 'utf8');
    const data = Buffer.isBuffer(e.data) ? e.data : Buffer.from(String(e.data), 'utf8');
    const crc = crc32(data);
    const size = data.length;

    // Local file header
    const local = Buffer.alloc(30 + name.length + size);
    local.writeUInt32LE(0x04034b50, 0);      // signature
    local.writeUInt16LE(20, 4);              // version needed
    local.writeUInt16LE(0, 6);               // flags
    local.writeUInt16LE(0, 8);               // compression (store)
    local.writeUInt16LE(0, 10);              // mod time
    local.writeUInt16LE(0x2d69, 12);         // mod date (1996-01-01)
    local.writeUInt32LE(crc, 14);            // crc-32
    local.writeUInt32LE(size, 18);           // compressed size
    local.writeUInt32LE(size, 22);           // uncompressed size
    local.writeUInt16LE(name.length, 26);    // filename length
    local.writeUInt16LE(0, 28);              // extra field length
    name.copy(local, 30);
    data.copy(local, 30 + name.length);

    localParts.push(local);

    // Central directory header
    const central = Buffer.alloc(46 + name.length);
    central.writeUInt32LE(0x02014b50, 0);    // signature
    central.writeUInt16LE(0, 4);             // version made by
    central.writeUInt16LE(20, 6);            // version needed
    central.writeUInt16LE(0, 8);             // flags
    central.writeUInt16LE(0, 10);            // compression
    central.writeUInt16LE(0, 12);            // mod time
    central.writeUInt16LE(0x2d69, 14);       // mod date
    central.writeUInt32LE(crc, 16);          // crc-32
    central.writeUInt32LE(size, 20);         // compressed size
    central.writeUInt32LE(size, 24);         // uncompressed size
    central.writeUInt16LE(name.length, 28);  // filename length
    central.writeUInt16LE(0, 30);            // extra field length
    central.writeUInt16LE(0, 32);            // comment length
    central.writeUInt16LE(0, 34);            // disk number
    central.writeUInt16LE(0, 36);            // internal attrs
    central.writeUInt32LE(0, 38);            // external attrs
    central.writeUInt32LE(offset, 42);       // relative offset
    name.copy(central, 46);

    centralParts.push(central);
    offset += local.length;
  }

  // End of central directory
  const centralSize = centralParts.reduce((s, b) => s + b.length, 0);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);         // signature
  eocd.writeUInt16LE(0, 4);                  // disk number
  eocd.writeUInt16LE(0, 6);                  // disk with central dir
  eocd.writeUInt16LE(entries.length, 8);     // entries on this disk
  eocd.writeUInt16LE(entries.length, 10);    // total entries
  eocd.writeUInt32LE(centralSize, 12);       // central dir size
  eocd.writeUInt32LE(offset, 16);            // central dir offset
  eocd.writeUInt16LE(0, 20);                 // comment length

  return Buffer.concat([...localParts, ...centralParts, eocd]);
}

// 書單 also 提供 TSV（tab 分隔書目）下載，包成 zip
function tsvForCatalog(catalog) {
  const lines = ['id\ttitle\tauthor\tcategory\tversion\turl\tformat\tsize'];
  for (const b of catalog.books) {
    lines.push([
      b.id, b.title, b.author || '', b.category || '',
      b.version, b.url, b.format || '', b.size || ''
    ].join('\t'));
  }
  return lines.join('\n') + '\n';
}

function findBook(catalog, id) {
  const book = catalog.books.find((b) => b.id === id);
  if (!book) throw new HttpError(404, '找不到這本書，可能已被其他人刪除');
  return book;
}

/** 書單中所有用到的檔案（相對 files/ 的路徑）。 */
function referencedFiles(catalog) {
  const used = new Set();
  for (const b of catalog.books) {
    for (const u of [b.url, b.zip, b.cover]) {
      if (u && u.startsWith('files/')) used.add(u.slice('files/'.length));
    }
  }
  return used;
}

async function listStoredFiles() {
  const out = [];
  for (const [sub, dir] of [['books', BOOKS_DIR], ['zips', ZIPS_DIR], ['covers', COVERS_DIR]]) {
    for (const name of await fsp.readdir(dir)) {
      const stat = await fsp.stat(path.join(dir, name));
      if (stat.isFile()) out.push({ path: `${sub}/${name}`, size: stat.size, modified: stat.mtime.toISOString() });
    }
  }
  return out;
}

// ---------------------------------------------------------------- 檔案檢查

async function readHead(file, length = 16) {
  const handle = await fsp.open(file, 'r');
  try {
    const buffer = Buffer.alloc(length);
    const { bytesRead } = await handle.read(buffer, 0, length, 0);
    return buffer.subarray(0, bytesRead);
  } finally {
    await handle.close();
  }
}

function imageType(head) {
  if (head.length >= 8 && head.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'png';
  if (head.length >= 3 && head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff) return 'jpg';
  if (head.length >= 12 && head.toString('latin1', 0, 4) === 'RIFF' && head.toString('latin1', 8, 12) === 'WEBP') return 'webp';
  return null;
}

// ---------------------------------------------------------------- Apple CgBI PNG
//
// 從 iPhone App 套件拿出來的圖示（例如 AppIcon60x60@2x.png）是蘋果自己的「壓縮 PNG」：
// 多一個 CgBI 區塊、像素是 BGRA 且預乘透明度、壓縮資料沒有 zlib 標頭。
// iPhone 看得懂，但瀏覽器看不懂，所以上傳時轉成標準 PNG。

const zlib = require('zlib');

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const out = Buffer.alloc(12 + data.length);
  out.writeUInt32BE(data.length, 0);
  out.write(type, 4, 'latin1');
  data.copy(out, 8);
  out.writeUInt32BE(crc32(out.subarray(4, 8 + data.length)), 8 + data.length);
  return out;
}

/** 是 CgBI PNG 就轉成標準 PNG（RGBA），不是就回傳 null */
function normalizeAppleCgbiPng(buf) {
  const SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  if (buf.length < 16 || !buf.subarray(0, 8).equals(SIG) || buf.toString('latin1', 12, 16) !== 'CgBI') return null;

  let pos = 8, ihdr = null;
  const idat = [];
  const keep = [];
  while (pos + 12 <= buf.length) {
    const len = buf.readUInt32BE(pos);
    const type = buf.toString('latin1', pos + 4, pos + 8);
    const data = buf.subarray(pos + 8, pos + 8 + len);
    pos += 12 + len;
    if (type === 'CgBI') continue;
    if (type === 'IHDR') ihdr = Buffer.from(data);
    else if (type === 'IDAT') idat.push(data);
    else if (type === 'IEND') break;
    else if (['tEXt', 'iTXt', 'zTXt', 'gAMA', 'sRGB', 'pHYs'].includes(type)) keep.push(pngChunk(type, data));
  }
  if (!ihdr) throw new Error('PNG 缺少 IHDR');
  const width = ihdr.readUInt32BE(0), height = ihdr.readUInt32BE(4);
  const depth = ihdr[8], colorType = ihdr[9], interlace = ihdr[12];
  if (depth !== 8 || colorType !== 6 || interlace !== 0) throw new Error('不支援這種 iPhone 圖示格式');

  const raw = zlib.inflateRawSync(Buffer.concat(idat));
  const stride = width * 4;
  if (raw.length < (stride + 1) * height) throw new Error('PNG 資料不完整');
  const pixels = Buffer.alloc(stride * height);
  // 還原每一列的 PNG 過濾
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    const row = pixels.subarray(y * stride, (y + 1) * stride);
    const prev = y > 0 ? pixels.subarray((y - 1) * stride, y * stride) : null;
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? row[x - 4] : 0;
      const b = prev ? prev[x] : 0;
      const c = prev && x >= 4 ? prev[x - 4] : 0;
      let v = line[x];
      if (filter === 1) v += a;
      else if (filter === 2) v += b;
      else if (filter === 3) v += (a + b) >> 1;
      else if (filter === 4) {
        const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
        v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      }
      row[x] = v & 0xff;
    }
  }
  // BGRA（預乘）→ RGBA
  const out = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y++) {
    out[y * (stride + 1)] = 0;
    for (let x = 0; x < width; x++) {
      const i = y * stride + x * 4, o = y * (stride + 1) + 1 + x * 4;
      const B = pixels[i], G = pixels[i + 1], R = pixels[i + 2], A = pixels[i + 3];
      const un = (v) => (A === 0 ? 0 : Math.min(255, Math.round((v * 255) / A)));
      out[o] = un(R); out[o + 1] = un(G); out[o + 2] = un(B); out[o + 3] = A;
    }
  }
  return Buffer.concat([SIG, pngChunk('IHDR', ihdr), ...keep, pngChunk('IDAT', zlib.deflateSync(out)), pngChunk('IEND', Buffer.alloc(0))]);
}

async function sha1File(file) {
  const hash = crypto.createHash('sha1');
  for await (const chunk of fs.createReadStream(file)) hash.update(chunk);
  return hash.digest('hex');
}

// ---------------------------------------------------------------- PDF 壓縮
//
// 用 Ghostscript 重新輸出 PDF：圖片降到適合平板閱讀的解析度、合併重複的圖片與字型。
// 只有變小 10% 以上才採用，否則保留原檔。同一時間只壓一本，避免把主機 CPU 吃滿。

const GHOSTSCRIPT = (() => {
  if (!['screen', 'ebook', 'printer', 'prepress'].includes(PDF_COMPRESS)) return null;
  try {
    return spawnSync('gs', ['--version'], { timeout: 5000 }).status === 0 ? 'gs' : null;
  } catch {
    return null;
  }
})();

let compressQueue = Promise.resolve();

/** 壓縮 input（PDF）。回傳 { before, after, out }；沒變小時 out 為 null。不支援時回傳 null。 */
function compressPdf(input) {
  if (!GHOSTSCRIPT) return Promise.resolve(null);
  const job = compressQueue.then(async () => {
    const before = (await fsp.stat(input)).size;
    const out = `${input}.gs.pdf`;
    try {
      await new Promise((resolve, reject) => {
        execFile(GHOSTSCRIPT, [
          '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER',
          '-sDEVICE=pdfwrite', '-dCompatibilityLevel=1.5',
          `-dPDFSETTINGS=/${PDF_COMPRESS}`,
          '-dDetectDuplicateImages=true', '-dCompressFonts=true',
          `-sOutputFile=${out}`, input,
        ], { timeout: 15 * 60 * 1000, maxBuffer: 1024 * 1024 }, (err) => (err ? reject(err) : resolve()));
      });
      const after = (await fsp.stat(out)).size;
      const valid = after > 0 && (await readHead(out, 5)).toString('latin1') === '%PDF-';
      if (valid && after < before * 0.9) return { before, after, out };
      await fsp.unlink(out).catch(() => {});
      return { before, after: before, out: null };
    } catch (err) {
      // 壓不動（損壞、加密的 PDF 等）就用原檔
      console.warn(`PDF 壓縮失敗，改用原檔：${err.message}`);
      await fsp.unlink(out).catch(() => {});
      return { before, after: before, out: null };
    }
  });
  compressQueue = job.catch(() => {});
  return job;
}

// ---------------------------------------------------------------- App

function createApp() {
  const app = express();
  const secret = sessionSecret();
  const encKey = ENCRYPT_CATALOG ? catalogKey() : null;
  const loginFailures = new Map(); // key → { count, until }

  if (process.env.TRUST_PROXY) app.set('trust proxy', true);
  app.disable('x-powered-by');
  app.use((req, res, next) => {
    res.set('X-Content-Type-Options', 'nosniff');
    res.set('Referrer-Policy', 'same-origin');
    next();
  });

  // ---- 公開
  app.get('/healthz', (req, res) => res.json({ ok: true }));

  app.get('/books.json', (req, res) => {
    // 短快取：App 同步時能很快拿到新版書單
    res.set('Cache-Control', 'public, max-age=30, must-revalidate');
    res.set('Access-Control-Allow-Origin', '*');
    // 還沒上傳書檔的書是草稿，不給 App 看（空的 url 會被 App 解析成書單本身）
    const published = { ...state.catalog, books: state.catalog.books.filter((b) => b.url) };
    const text = JSON.stringify(published, null, 2);
    res.type('application/json').send(encKey ? JSON.stringify(encryptCatalog(text, encKey)) : text);
  });

  app.get('/tsv.zip', (req, res) => {
    const published = { ...state.catalog, books: state.catalog.books.filter((b) => b.url) };
    const tsv = tsvForCatalog(published);
    const zip = zipFile([{ name: 'books.tsv', data: tsv }]);
    res.set('Content-Type', 'application/zip');
    res.set('Content-Disposition', 'attachment; filename="books.tsv.zip"');
    res.set('Cache-Control', 'public, max-age=30, must-revalidate');
    res.send(zip);
  });

  app.use('/files', express.static(FILES_DIR, {
    index: false,
    dotfiles: 'deny',
    // 檔名含版本號或內容雜湊，內容永遠不變
    maxAge: '365d',
    immutable: true,
    fallthrough: false,
  }));

  app.get('/', (req, res) => res.redirect('/admin/'));
  app.use('/admin', express.static(path.join(__dirname, 'public'), {
    setHeaders: (res) => res.set('Cache-Control', 'no-cache'),
  }));

  // ---- API 共用
  app.use('/api', express.json({ limit: '2mb' }));
  app.use('/api', (req, res, next) => {
    res.set('Cache-Control', 'no-store');
    // 防 CSRF：跨站表單無法加自訂標頭
    if (req.method !== 'GET' && req.get('X-Requested-With') !== 'ibookstore') {
      return next(new HttpError(403, '請從後台網頁操作'));
    }
    next();
  });

  function currentUser(req) {
    const name = readSessionToken(parseCookies(req.headers.cookie).sid, secret);
    return name && loadUsers()[name] ? name : null;
  }

  function setSession(req, res, username) {
    const parts = [`sid=${username ? createSessionToken(username, secret) : ''}`,
      'Path=/', 'HttpOnly', 'SameSite=Lax', `Max-Age=${username ? SESSION_DAYS * 86400 : 0}`];
    if (req.secure) parts.push('Secure');
    res.set('Set-Cookie', parts.join('; '));
  }

  app.post('/api/login', (req, res) => {
    const username = String(req.body?.username || '').trim();
    const password = String(req.body?.password || '');
    const key = `${req.ip}|${username}`;
    const fail = loginFailures.get(key);
    if (fail && fail.until > Date.now()) {
      throw new HttpError(429, `錯誤次數太多，請 ${Math.ceil((fail.until - Date.now()) / 60000)} 分鐘後再試`);
    }
    const users = loadUsers();
    if (!validUsername(username) || !verifyPassword(users[username], password)) {
      const count = (fail && fail.until > Date.now() - 15 * 60000 ? fail.count : 0) + 1;
      loginFailures.set(key, { count, until: count >= 5 ? Date.now() + 15 * 60000 : 0 });
      throw new HttpError(401, '帳號或密碼錯誤');
    }
    loginFailures.delete(key);
    setSession(req, res, username);
    res.json({ user: username });
  });

  app.post('/api/logout', (req, res) => {
    setSession(req, res, null);
    res.json({ ok: true });
  });

  // 以下都要登入
  app.use('/api', (req, res, next) => {
    const user = currentUser(req);
    if (!user) return next(new HttpError(401, '請先登入'));
    req.user = user;
    next();
  });

  const snapshot = () => ({
    revision: state.revision,
    updatedAt: state.updatedAt,
    updatedBy: state.updatedBy,
    catalog: state.catalog,
  });

  app.get('/api/me', (req, res) => res.json({ user: req.user, maxBookMB: MAX_BOOK_MB, catalogKey: encKey, pdfCompress: Boolean(GHOSTSCRIPT) }));
  app.get('/api/catalog', (req, res) => res.json(snapshot()));

  // 產生 QR Code（SVG）：I我家書架 設定連結、Wi-Fi 連線資訊
  app.post('/api/qr', async (req, res) => {
    const text = req.body?.text;
    if (typeof text !== 'string' || !text || text.length > 1000) throw new HttpError(400, 'QR Code 內容錯誤');
    if (!/^(ibookstore:\/\/setup\?|WIFI:)/.test(text)) throw new HttpError(400, '只能產生書單設定或 Wi-Fi 的 QR Code');
    const svg = await QRCode.toString(text, { type: 'svg', margin: 1, errorCorrectionLevel: 'M', color: { dark: '#2b2520', light: '#ffffff' } });
    res.json({ svg });
  });

  app.put('/api/catalog', async (req, res) => {
    await mutate(req.user, '修改書單名稱', (c) => {
      c.name = str(req.body?.name, 80, '書單名稱', { required: true });
    });
    res.json(snapshot());
  });

  app.put('/api/categories', async (req, res) => {
    const list = req.body?.categories;
    if (!Array.isArray(list)) throw new HttpError(400, '分類格式錯誤');
    await mutate(req.user, '修改分類', (c) => {
      c.categories = list.map((x) => ({ id: x.id, name: x.name }));
      const ids = new Set(c.categories.map((x) => x.id));
      for (const b of c.books) if (b.category && !ids.has(b.category)) delete b.category;
    });
    res.json(snapshot());
  });

  app.post('/api/books', async (req, res) => {
    const body = req.body || {};
    const book = await mutate(req.user, '新增書', (c) => {
      let id = String(body.id || '').trim() || slugify(body.title);
      if (!ID_RE.test(id)) throw new HttpError(400, 'ID 只能用英文、數字、._-');
      if (c.books.some((b) => b.id === id)) {
        if (body.id) throw new HttpError(409, `ID「${id}」已經有書在用了`);
        id = `${id}-${crypto.randomBytes(2).toString('hex')}`;
      }
      const created = {
        id,
        title: body.title,
        author: body.author,
        category: body.category,
        version: body.version || '1.0',
        url: '',
        summary: body.summary,
        secret: body.secret === true,
      };
      if (body.position === 'start') c.books.unshift(created);
      else c.books.push(created);
      return id;
    });
    res.status(201).json({ ...snapshot(), id: book });
  });

  app.put('/api/books/:id', async (req, res) => {
    const body = req.body || {};
    await mutate(req.user, `修改 ${req.params.id}`, (c) => {
      const book = findBook(c, req.params.id);
      for (const key of ['title', 'author', 'category', 'version', 'summary']) {
        if (key in body) book[key] = body[key] === null ? undefined : body[key];
      }
      if ('secret' in body) book.secret = body.secret === true;
    });
    res.json(snapshot());
  });

  app.delete('/api/books/:id', async (req, res) => {
    await mutate(req.user, `刪除 ${req.params.id}`, (c) => {
      findBook(c, req.params.id);
      c.books = c.books.filter((b) => b.id !== req.params.id);
    });
    res.json(snapshot());
  });

  app.put('/api/books-order', async (req, res) => {
    const ids = req.body?.ids;
    if (!Array.isArray(ids)) throw new HttpError(400, '排序格式錯誤');
    await mutate(req.user, '調整順序', (c) => {
      const byID = new Map(c.books.map((b) => [b.id, b]));
      const ordered = [];
      for (const id of ids) {
        const b = byID.get(id);
        if (b) { ordered.push(b); byID.delete(id); }
      }
      c.books = [...ordered, ...byID.values()]; // 排序期間別人新增的書放最後
    });
    res.json(snapshot());
  });

  // ---- 上傳
  const upload = (maxMB) => multer({ dest: TMP_DIR, limits: { fileSize: maxMB * 1024 * 1024, files: 1 } }).single('file');

  async function withUploadedFile(req, fn) {
    if (!req.file) throw new HttpError(400, '沒有收到檔案');
    try {
      return await fn(req.file);
    } finally {
      await fsp.unlink(req.file.path).catch(() => {});
    }
  }

  app.post('/api/books/:id/file', upload(MAX_BOOK_MB), async (req, res) => {
    let compression = null;
    await withUploadedFile(req, async (file) => {
      const ext = path.extname(Buffer.from(file.originalname, 'latin1').toString('utf8')).slice(1).toLowerCase();
      if (!BOOK_EXTENSIONS.has(ext)) {
        throw new HttpError(400, `不支援 .${ext || '（無副檔名）'} 檔案。支援：${[...BOOK_EXTENSIONS].join('、')}`);
      }
      if (ext === 'pdf' && (await readHead(file.path, 5)).toString('latin1') !== '%PDF-') {
        throw new HttpError(400, '這不是有效的 PDF 檔');
      }
      const requested = String(req.body?.version || '').trim();
      if (requested && !VERSION_RE.test(requested)) throw new HttpError(400, '版本號格式錯誤（例如 1.0、2.1.3）');
      findBook(state.catalog, req.params.id);

      // PDF 先壓縮（較慢，不佔住書單的修改鎖）
      if (ext === 'pdf' && req.body?.compress !== '0') {
        compression = await compressPdf(file.path);
        if (compression?.out) await fsp.rename(compression.out, file.path);
      }
      const size = (await fsp.stat(file.path)).size;

      await mutate(req.user, `上傳書檔 ${req.params.id}`, async (c) => {
        const book = findBook(c, req.params.id);
        const version = requested || (book.url ? bumpVersion(book.version) : book.version);
        let name = `${safeName(book.id)}-v${safeName(version)}.${ext}`;
        if (fs.existsSync(path.join(BOOKS_DIR, name))) {
          name = `${safeName(book.id)}-v${safeName(version)}-${crypto.randomBytes(3).toString('hex')}.${ext}`;
        }
        await fsp.rename(file.path, path.join(BOOKS_DIR, name));
        book.version = version;
        book.url = `files/books/${name}`;
        book.format = ext;
        book.size = size;
      });
    });
    res.json({ ...snapshot(), compression });
  });

  // 壓縮已經上傳的 PDF：產生新檔（版本號 +1），App 會看到有新版
  app.post('/api/books/:id/compress', async (req, res) => {
    if (!GHOSTSCRIPT) throw new HttpError(400, '伺服器沒有安裝 Ghostscript，無法壓縮 PDF');
    const book = findBook(state.catalog, req.params.id);
    if (!book.url || book.format !== 'pdf') throw new HttpError(400, '這本書不是 PDF');
    const src = path.join(DATA_DIR, book.url);
    if (!src.startsWith(BOOKS_DIR + path.sep) || !fs.existsSync(src)) throw new HttpError(404, '找不到書檔');

    const tmp = path.join(TMP_DIR, `compress-${crypto.randomBytes(6).toString('hex')}.pdf`);
    await fsp.copyFile(src, tmp);
    try {
      const compression = await compressPdf(tmp);
      if (!compression?.out) {
        return res.json({ ...snapshot(), compression: compression || { before: book.size, after: book.size } });
      }
      const size = compression.after;
      await mutate(req.user, `壓縮 PDF ${req.params.id}`, async (c) => {
        const b = findBook(c, req.params.id);
        if (b.url !== book.url) throw new HttpError(409, '書檔剛被其他人換掉了，請重新整理再試');
        const version = bumpVersion(b.version);
        let name = `${safeName(b.id)}-v${safeName(version)}.pdf`;
        if (fs.existsSync(path.join(BOOKS_DIR, name))) {
          name = `${safeName(b.id)}-v${safeName(version)}-${crypto.randomBytes(3).toString('hex')}.pdf`;
        }
        await fsp.rename(compression.out, path.join(BOOKS_DIR, name));
        b.version = version;
        b.url = `files/books/${name}`;
        b.size = size;
      });
      res.json({ ...snapshot(), compression });
    } finally {
      await fsp.unlink(tmp).catch(() => {});
      await fsp.unlink(`${tmp}.gs.pdf`).catch(() => {});
    }
  });

  // ---- zip：用戶從後台上傳，server 不解開，原樣存到 files/zips/
  app.post('/api/books/:id/zip', upload(MAX_ZIP_MB), async (req, res) => {
    let compression = null;
    await withUploadedFile(req, async (file) => {
      const ext = path.extname(Buffer.from(file.originalname, 'latin1').toString('utf8')).slice(1).toLowerCase();
      if (ext !== 'zip') throw new HttpError(400, '只接受 .zip 檔');
      if ((await readHead(file.path, 4)).toString('latin1') !== 'PK\x03\x04') {
        throw new HttpError(400, '這不是有效的 ZIP 檔');
      }
      const requested = String(req.body?.version || '').trim();
      if (requested && !VERSION_RE.test(requested)) throw new HttpError(400, '版本號格式錯誤（例如 1.0、2.1.3）');
      findBook(state.catalog, req.params.id);
      const size = (await fsp.stat(file.path)).size;
      await mutate(req.user, `上傳 zip ${req.params.id}`, async (c) => {
        const book = findBook(c, req.params.id);
        const version = requested || book.version;
        let name = `${safeName(book.id)}-v${safeName(version)}.zip`;
        if (fs.existsSync(path.join(ZIPS_DIR, name))) {
          name = `${safeName(book.id)}-v${safeName(version)}-${crypto.randomBytes(3).toString('hex')}.zip`;
        }
        await fsp.rename(file.path, path.join(ZIPS_DIR, name));
        book.zip = `files/zips/${name}`;
        book.version = version;
        book.size = size;
      });
    });
    res.json({ ...snapshot(), compression });
  });

  app.delete('/api/books/:id/zip', async (req, res) => {
    await mutate(req.user, `移除 zip ${req.params.id}`, (c) => {
      const book = findBook(c, req.params.id);
      if (book.zip?.startsWith('files/zips/')) {
        fs.unlinkSync(path.join(DATA_DIR, book.zip));
      }
      delete book.zip;
    });
    res.json(snapshot());
  });

  app.post('/api/books/:id/cover', upload(MAX_COVER_MB), async (req, res) => {
    await withUploadedFile(req, async (file) => {
      const type = imageType(await readHead(file.path, 16));
      if (!type) throw new HttpError(400, '封面只支援 PNG、JPEG、WebP 圖片');
      if (type === 'png' && (await readHead(file.path, 16)).toString('latin1', 12, 16) === 'CgBI') {
        let fixed;
        try {
          fixed = normalizeAppleCgbiPng(await fsp.readFile(file.path));
        } catch (err) {
          throw new HttpError(400, `這張 iPhone 圖示轉換失敗：${err.message}。請先用「預覽程式」另存成 PNG 再上傳`);
        }
        if (fixed) await fsp.writeFile(file.path, fixed);
      }
      const digest = (await sha1File(file.path)).slice(0, 10);
      await mutate(req.user, `上傳封面 ${req.params.id}`, async (c) => {
        const book = findBook(c, req.params.id);
        // 檔名含內容雜湊：換圖就換網址，App 與 CDN 不會拿到舊圖
        const name = `${safeName(book.id)}-${digest}.${type}`;
        const dest = path.join(COVERS_DIR, name);
        if (fs.existsSync(dest)) await fsp.unlink(file.path);
        else await fsp.rename(file.path, dest);
        book.cover = `files/covers/${name}`;
      });
    });
    res.json(snapshot());
  });

  app.delete('/api/books/:id/cover', async (req, res) => {
    await mutate(req.user, `移除封面 ${req.params.id}`, (c) => {
      delete findBook(c, req.params.id).cover;
    });
    res.json(snapshot());
  });

  // ---- 備份紀錄
  app.get('/api/history', async (req, res) => {
    const files = (await fsp.readdir(HISTORY_DIR)).filter((f) => f.endsWith('.json')).sort().reverse();
    res.json({
      entries: files.map((name) => {
        const [stamp, user = '', action = ''] = name.replace(/\.json$/, '').split('__');
        const iso = stamp.replace(/T(\d\d)-(\d\d)-(\d\d)-(\d+)Z.*$/, 'T$1:$2:$3.$4Z');
        return { name, time: iso, user, action: action.replace(/_/g, ' ') };
      }),
    });
  });

  app.post('/api/history/:name/restore', async (req, res) => {
    const name = req.params.name;
    if (!/^[A-Za-z0-9._-]+\.json$/.test(name)) throw new HttpError(400, '檔名錯誤');
    let data;
    try {
      data = JSON.parse(await fsp.readFile(path.join(HISTORY_DIR, name), 'utf8'));
    } catch {
      throw new HttpError(404, '找不到這個備份');
    }
    await mutate(req.user, '還原備份', (c) => {
      const restored = normalizeCatalog(data);
      c.name = restored.name;
      c.categories = restored.categories;
      c.books = restored.books;
    });
    res.json(snapshot());
  });

  // ---- 匯入整份書單（例如從舊的 books.json 搬過來）
  app.post('/api/import', async (req, res) => {
    const incoming = normalizeCatalog(req.body?.catalog);
    await mutate(req.user, '匯入書單', (c) => {
      c.name = incoming.name;
      c.categories = incoming.categories;
      c.books = incoming.books;
    });
    res.json(snapshot());
  });

  // ---- 清理沒用到的檔案
  app.get('/api/unused-files', async (req, res) => {
    const used = referencedFiles(state.catalog);
    res.json({ files: (await listStoredFiles()).filter((f) => !used.has(f.path)) });
  });

  app.post('/api/unused-files/cleanup', async (req, res) => {
    // 在佇列中執行，避免與上傳同時進行
    const removed = await new Promise((resolve, reject) => {
      queue = queue.then(async () => {
        const used = referencedFiles(state.catalog);
        const out = [];
        for (const f of await listStoredFiles()) {
          if (!used.has(f.path)) {
            await fsp.unlink(path.join(FILES_DIR, f.path));
            out.push(f);
          }
        }
        console.log(`[${new Date().toISOString()}] ${req.user}: 清理 ${out.length} 個檔案`);
        resolve(out);
      }).catch(reject);
    });
    res.json({ removed });
  });

  // ---- 錯誤處理
  app.use('/api', (req, res, next) => next(new HttpError(404, '找不到這個 API')));
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    // 客戶端中途中斷（例如取消上傳）：不算錯誤，安靜結束
    if (err.code === 'ECONNABORTED' || /aborted/i.test(err.message || '')) {
      if (!res.headersSent) res.status(499).end();
      return;
    }
    if (err instanceof multer.MulterError) {
      err = new HttpError(err.code === 'LIMIT_FILE_SIZE' ? 413 : 400,
        err.code === 'LIMIT_FILE_SIZE' ? '檔案太大' : `上傳失敗：${err.message}`);
    }
    if (err.type === 'entity.parse.failed') err = new HttpError(400, 'JSON 格式錯誤');
    if (err.status === 404 && !req.path.startsWith('/api')) return res.status(404).send('Not found');
    const status = err.status || 500;
    if (status >= 500) console.error(err);
    res.status(status).json({ error: status >= 500 ? '伺服器錯誤' : err.message });
  });

  return app;
}

// ---------------------------------------------------------------- 命令列：帳號管理

function ask(question, { hidden = false } = {}) {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    if (hidden) {
      rl._writeToOutput = (s) => { if (s.includes(question)) rl.output.write(s); };
    }
    rl.question(question, (answer) => {
      rl.close();
      if (hidden) process.stdout.write('\n');
      resolve(answer);
    });
  });
}

async function userCommand([sub, name, passwordArg]) {
  const users = loadUsers();
  switch (sub) {
    case 'list':
      console.log(Object.keys(users).join('\n') || '（沒有帳號）');
      return;
    case 'add':
    case 'passwd': {
      if (!validUsername(name)) throw new Error('帳號名稱只能用文字、數字、._-，最多 32 字');
      if (sub === 'add' && users[name]) throw new Error(`帳號 ${name} 已存在，要改密碼請用 passwd`);
      if (sub === 'passwd' && !users[name]) throw new Error(`沒有帳號 ${name}`);
      let password = passwordArg;
      if (!password) {
        password = await ask(`${name} 的密碼：`, { hidden: true });
        const again = await ask('再輸入一次：', { hidden: true });
        if (password !== again) throw new Error('兩次密碼不一樣');
      }
      if (password.length < 8) throw new Error('密碼至少 8 個字元');
      users[name] = { ...hashPassword(password), createdAt: users[name]?.createdAt || new Date().toISOString() };
      saveUsers(users);
      console.log(sub === 'add' ? `已新增帳號 ${name}` : `已更新 ${name} 的密碼`);
      return;
    }
    case 'remove':
      if (!users[name]) throw new Error(`沒有帳號 ${name}`);
      delete users[name];
      saveUsers(users);
      console.log(`已刪除帳號 ${name}`);
      return;
    default:
      console.log('用法：node server.js user add|passwd|remove|list <名稱>');
  }
}

// ---------------------------------------------------------------- 啟動

function bootstrapAdmin() {
  const users = loadUsers();
  const name = process.env.ADMIN_USER;
  const password = process.env.ADMIN_PASSWORD;
  if (Object.keys(users).length === 0 && name && password) {
    if (!validUsername(name) || password.length < 8) {
      console.error('ADMIN_USER / ADMIN_PASSWORD 格式不符（密碼至少 8 字元）');
      process.exit(1);
    }
    users[name] = { ...hashPassword(password), createdAt: new Date().toISOString() };
    saveUsers(users);
    console.log(`已建立第一個帳號 ${name}`);
  }
  if (Object.keys(loadUsers()).length === 0) {
    console.warn('⚠️  還沒有任何帳號。請執行：node server.js user add <名稱>（Docker：docker compose exec app node server.js user add <名稱>）');
  }
}

if (require.main === module) {
  if (process.argv[2] === 'user') {
    userCommand(process.argv.slice(3)).catch((err) => {
      console.error(err.message);
      process.exit(1);
    });
  } else {
    loadCatalog();
    bootstrapAdmin();
    createApp().listen(PORT, HOST, () => {
      console.log(`I我家書架 書單伺服器 監聽 ${HOST}:${PORT}`);
      if (HOST === '0.0.0.0' || HOST === '::') {
        // 列出這台主機的區網位址，方便其他裝置連
        const ips = Object.values(require('os').networkInterfaces()).flat()
          .filter((i) => i && i.family === 'IPv4' && !i.internal).map((i) => i.address);
        for (const ip of ['localhost', ...ips]) console.log(`  後台：http://${ip}:${PORT}/admin/`);
      } else {
        console.log(`  後台：http://${HOST}:${PORT}/admin/`);
      }
      console.log(`資料夾：${DATA_DIR}`);
    });
  }
}

module.exports = { compressPdf, normalizeAppleCgbiPng, createApp, loadCatalog, bumpVersion, slugify, normalizeCatalog, encryptCatalog, decryptCatalog };
