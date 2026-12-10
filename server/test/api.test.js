'use strict';

// 端對端測試：在暫存資料夾啟動伺服器，跑一遍主要流程。
// 執行：npm test

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');

process.env.DATA_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'ibookstore-test-'));
process.env.ADMIN_USER = 'mom';
process.env.ADMIN_PASSWORD = 'password123';

const { createApp, loadCatalog, bumpVersion, decryptCatalog } = require('../server');

const PNG = Buffer.from('89504e470d0a1a0a0000000d4948445200000001000000010806000000' +
  '1f15c4890000000d49444154789c6360000002000154a24f5d0000000049454e44ae426082', 'hex');
const PDF = Buffer.from('%PDF-1.4\n%test\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n');

/** 產生一個含大張高畫質圖片的 PDF（模擬掃描書） */
function makeImagePdf() {
  const w = 1600, h = 2200;
  const rgb = Buffer.alloc(w * h * 3);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const i = (y * w + x) * 3;
    rgb[i] = (x * 7 + y * 3) & 255; rgb[i + 1] = (x ^ y) & 255; rgb[i + 2] = ((x * y) >> 6) & 255;
  }
  const zlib = require('zlib');
  const img = zlib.deflateSync(rgb);
  const objs = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>',
  ];
  const content = 'q 595 0 0 842 0 0 cm /Im0 Do Q';
  const parts = [Buffer.from('%PDF-1.4\n')];
  const offsets = [];
  let len = parts[0].length;
  const push = (b) => { parts.push(b); len += b.length; };
  objs.forEach((o, i) => { offsets.push(len); push(Buffer.from(`${i + 1} 0 obj\n${o}\nendobj\n`)); });
  offsets.push(len);
  push(Buffer.from(`4 0 obj\n<< /Type /XObject /Subtype /Image /Width ${w} /Height ${h} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ${img.length} >>\nstream\n`));
  push(img); push(Buffer.from('\nendstream\nendobj\n'));
  offsets.push(len);
  push(Buffer.from(`5 0 obj\n<< /Length ${content.length} >>\nstream\n${content}\nendstream\nendobj\n`));
  const xref = len;
  push(Buffer.from(`xref\n0 6\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`));
  return Buffer.concat(parts);
}

async function main() {
  assert.strictEqual(bumpVersion('1.2'), '1.3');
  assert.strictEqual(bumpVersion('1.0.9'), '1.0.10');
  assert.strictEqual(bumpVersion('2'), '3');
  assert.strictEqual(bumpVersion('beta'), 'beta.1');

  loadCatalog();
  // bootstrapAdmin 只在直接執行時跑，這裡手動建立帳號
  require('child_process').execFileSync(process.execPath, [path.join(__dirname, '..', 'server.js'), 'user', 'add', 'mom', 'password123'], { env: process.env });

  const server = createApp().listen(0);
  const base = `http://127.0.0.1:${server.address().port}`;
  let cookie = '';
  const H = { 'X-Requested-With': 'ibookstore' };

  async function call(method, url, body, { raw = false, headers = {} } = {}) {
    const res = await fetch(base + url, {
      method,
      headers: { ...H, Cookie: cookie, ...(body && !(body instanceof FormData) ? { 'Content-Type': 'application/json' } : {}), ...headers },
      body: body instanceof FormData ? body : body ? JSON.stringify(body) : undefined,
      redirect: 'manual',
    });
    const set = res.headers.get('set-cookie');
    if (set) cookie = set.split(';')[0];
    return raw ? res : { status: res.status, data: await res.json().catch(() => null), res };
  }
  // 公開書單是加密的：用伺服器產生的金鑰解開
  const catalogKey = fs.readFileSync(path.join(process.env.DATA_DIR, '.catalog-key'), 'utf8').trim();
  async function feed() {
    const r = await call('GET', '/books.json' + '');
    assert.strictEqual(r.data.format, 'ibookstore-encrypted-v1', '書單沒有加密');
    assert.ok(!('books' in r.data));
    return { ...r, data: JSON.parse(decryptCatalog(r.data, catalogKey)) };
  }
  const ok = (r, status = 200) => { assert.strictEqual(r.status, status, JSON.stringify(r.data)); return r.data; };

  try {
    // 公開書單
    let r = await feed();
    assert.strictEqual(r.status, 200);
    assert.deepStrictEqual(r.data.books, []);
    assert.match(r.res.headers.get('cache-control'), /max-age=30/);

    // 未登入
    ok(await call('GET', '/api/catalog'), 401);
    // 金鑰錯就解不開
    const enc = (await call('GET', '/books.json' + '')).data;
    assert.throws(() => decryptCatalog(enc, Buffer.alloc(32).toString('base64url')));
    // 沒有自訂標頭 → 擋下（CSRF）
    r = await call('POST', '/api/login', { username: 'mom', password: 'password123' }, { headers: { 'X-Requested-With': '' } });
    assert.strictEqual(r.status, 403);
    // 錯誤密碼
    ok(await call('POST', '/api/login', { username: 'mom', password: 'nope' }), 401);
    // 登入
    ok(await call('POST', '/api/login', { username: 'mom', password: 'password123' }));
    assert.ok(cookie.startsWith('sid='));
    const me = ok(await call('GET', '/api/me'));
    assert.strictEqual(me.user, 'mom');
    assert.strictEqual(me.catalogKey, catalogKey, '後台拿得到金鑰來做 QR Code');

    // 分類
    let snap = ok(await call('PUT', '/api/categories', { categories: [{ id: 'kids', name: '兒童' }, { id: 'novel', name: '小說' }] }));
    assert.strictEqual(snap.catalog.categories.length, 2);
    ok(await call('PUT', '/api/categories', { categories: [{ id: 'bad id', name: 'x' }] }), 400);

    // 新增書
    snap = ok(await call('POST', '/api/books', { title: '恐龍圖畫書', author: '繪本小組', category: 'kids' }), 201);
    const id = snap.id;
    assert.match(id, /^book-/);
    snap = ok(await call('POST', '/api/books', { id: 'moon', title: 'Moon Bakery', category: 'novel', secret: true }), 201);
    ok(await call('POST', '/api/books', { id: 'moon', title: 'dup' }), 409);
    ok(await call('POST', '/api/books', { title: '' }), 400);

    // 還沒上傳書檔的書不出現在公開書單
    assert.strictEqual((await feed()).data.books.length, 0);

    // 上傳書檔：第一次沿用版本 1.0，第二次自動 +1
    let fd = new FormData();
    fd.append('file', new Blob([PDF]), 'dino.pdf');
    snap = ok(await call('POST', `/api/books/${id}/file`, fd));
    let book = snap.catalog.books.find((b) => b.id === id);
    assert.strictEqual(book.version, '1.0');
    assert.strictEqual(book.url, `files/books/${id}-v1.0.pdf`);
    assert.strictEqual(book.size, PDF.length);
    assert.strictEqual(book.format, 'pdf');

    fd = new FormData();
    fd.append('file', new Blob([PDF]), 'dino.pdf');
    snap = ok(await call('POST', `/api/books/${id}/file`, fd));
    book = snap.catalog.books.find((b) => b.id === id);
    assert.strictEqual(book.version, '1.1');

    fd = new FormData();
    fd.append('version', '2.0');
    fd.append('file', new Blob([PDF]), 'dino.pdf');
    book = ok(await call('POST', `/api/books/${id}/file`, fd)).catalog.books.find((b) => b.id === id);
    assert.strictEqual(book.version, '2.0');
    assert.strictEqual(book.url, `files/books/${id}-v2.0.pdf`);

    // 假 PDF、不支援的格式
    fd = new FormData();
    fd.append('file', new Blob(['hello']), 'fake.pdf');
    ok(await call('POST', `/api/books/${id}/file`, fd), 400);
    fd = new FormData();
    fd.append('file', new Blob(['x']), 'virus.exe');
    ok(await call('POST', `/api/books/${id}/file`, fd), 400);

    // 封面
    fd = new FormData();
    fd.append('file', new Blob([PNG]), 'cover.png');
    book = ok(await call('POST', `/api/books/${id}/cover`, fd)).catalog.books.find((b) => b.id === id);
    assert.match(book.cover, new RegExp(`^files/covers/${id}-[0-9a-f]{10}\\.png$`));
    fd = new FormData();
    fd.append('file', new Blob(['not an image']), 'x.png');
    ok(await call('POST', `/api/books/${id}/cover`, fd), 400);

    // 公開檔案可下載，且有長快取
    let res = await call('GET', `/${book.url}`, null, { raw: true });
    assert.strictEqual(res.status, 200);
    assert.match(res.headers.get('cache-control'), /immutable/);
    assert.deepStrictEqual(Buffer.from(await res.arrayBuffer()), PDF);
    res = await call('GET', '/files/../books.json', null, { raw: true });
    assert.notStrictEqual(res.status, 500);
    res = await call('GET', '/files/books/nope.pdf', null, { raw: true });
    assert.strictEqual(res.status, 404);

    // 修改、排序
    snap = ok(await call('PUT', `/api/books/${id}`, { title: '恐龍圖畫書（新版）', secret: false, version: '2.1' }));
    book = snap.catalog.books.find((b) => b.id === id);
    assert.strictEqual(book.title, '恐龍圖畫書（新版）');
    assert.strictEqual(book.version, '2.1');
    ok(await call('PUT', `/api/books/${id}`, { version: 'bad version!' }), 400);
    snap = ok(await call('PUT', '/api/books-order', { ids: ['moon', id] }));
    assert.deepStrictEqual(snap.catalog.books.map((b) => b.id), ['moon', id]);

    // 刪除分類 → 書變未分類
    snap = ok(await call('PUT', '/api/categories', { categories: [{ id: 'novel', name: '小說' }] }));
    assert.strictEqual(snap.catalog.books.find((b) => b.id === id).category, undefined);

    // 公開 books.json 反映變更；App 用相對路徑解析
    r = await feed();
    assert.deepStrictEqual(r.data.books.map((b) => b.id), [id], 'moon 沒有書檔，不公開');
    assert.strictEqual(new URL(r.data.books[0].url, `${base}/books.json`).href, `${base}/files/books/${id}-v2.0.pdf`);
    assert.strictEqual(new URL(r.data.books[0].cover, `${base}/books.json`).href, `${base}/${book.cover}`);
    fd = new FormData();
    fd.append('file', new Blob([PDF]), 'moon.pdf');
    ok(await call('POST', '/api/books/moon/file', fd));
    r = await feed();
    assert.strictEqual(r.data.books.find((b) => b.id === 'moon').secret, true);

    // 備份與還原
    const { entries } = ok(await call('GET', '/api/history'));
    assert.ok(entries.length >= 8);
    const beforeDelete = entries[0].name;
    snap = ok(await call('DELETE', '/api/books/moon'));
    assert.strictEqual(snap.catalog.books.length, 1);
    const after = ok(await call('GET', '/api/history')).entries[0];
    snap = ok(await call('POST', `/api/history/${encodeURIComponent(after.name)}/restore`));
    assert.strictEqual(snap.catalog.books.length, 2, '還原刪除前的書單');
    ok(await call('POST', '/api/history/..%2F..%2Fetc%2Fpasswd/restore'), 400);
    assert.ok(beforeDelete);

    // 清理：舊版 v1.0、v1.1 沒人用了
    const unused = ok(await call('GET', '/api/unused-files')).files.map((f) => f.path).sort();
    assert.deepStrictEqual(unused, [`books/${id}-v1.0.pdf`, `books/${id}-v1.1.pdf`]);
    const removed = ok(await call('POST', '/api/unused-files/cleanup')).removed;
    assert.strictEqual(removed.length, 2);
    assert.strictEqual(ok(await call('GET', '/api/unused-files')).files.length, 0);

    // 匯入
    snap = ok(await call('POST', '/api/import', { catalog: { name: '匯入', categories: [], books: [{ id: 'a', title: 'A', version: 1, url: 'https://cdn.example.com/a.pdf' }] } }));
    assert.strictEqual(snap.catalog.books[0].version, '1');
    ok(await call('POST', '/api/import', { catalog: { books: 'nope' } }), 400);

    // 同時多個修改：不應遺失
    await Promise.all(Array.from({ length: 10 }, (_, i) => call('POST', '/api/books', { id: `c${i}`, title: `C${i}` })));
    assert.strictEqual(ok(await call('GET', '/api/catalog')).catalog.books.length, 11);
    const disk = JSON.parse(fs.readFileSync(path.join(process.env.DATA_DIR, 'books.json'), 'utf8'));
    assert.strictEqual(disk.books.length, 11);

    // QR Code
    const qr = ok(await call('POST', '/api/qr', { text: `ibookstore://setup?catalog=${encodeURIComponent(base + '/books.json')}` }));
    assert.match(qr.svg, /^<svg/);
    ok(await call('POST', '/api/qr', { text: 'WIFI:T:WPA;S:home;P:pass\\;word;;' }));
    ok(await call('POST', '/api/qr', { text: 'https://evil.example.com' }), 400);

    // ---- PDF 壓縮（有 Ghostscript 才測）
    if (ok(await call('GET', '/api/me')).pdfCompress) {
      const bigPdf = makeImagePdf();
      ok(await call('POST', '/api/books', { id: 'scan', title: '掃描書' }), 201);
      // 上傳時壓縮
      fd = new FormData();
      fd.append('file', new Blob([bigPdf]), 'scan.pdf');
      let rr = ok(await call('POST', '/api/books/scan/file', fd));
      assert.ok(rr.compression && rr.compression.after < rr.compression.before * 0.9, JSON.stringify(rr.compression));
      let sb = rr.catalog.books.find((b) => b.id === 'scan');
      assert.strictEqual(sb.size, rr.compression.after);
      const onDisk = fs.statSync(path.join(process.env.DATA_DIR, sb.url)).size;
      assert.strictEqual(onDisk, sb.size);
      assert.strictEqual(fs.readFileSync(path.join(process.env.DATA_DIR, sb.url)).subarray(0, 5).toString(), '%PDF-');
      // 不壓縮上傳 → 原始大小
      fd = new FormData();
      fd.append('compress', '0');
      fd.append('file', new Blob([bigPdf]), 'scan.pdf');
      rr = ok(await call('POST', '/api/books/scan/file', fd));
      sb = rr.catalog.books.find((b) => b.id === 'scan');
      assert.strictEqual(sb.size, bigPdf.length);
      const before = sb.version;
      // 壓縮已上傳的書 → 新版本、變小
      rr = ok(await call('POST', '/api/books/scan/compress'));
      sb = rr.catalog.books.find((b) => b.id === 'scan');
      assert.notStrictEqual(sb.version, before);
      assert.ok(sb.size < bigPdf.length * 0.9);
      // 再壓一次：已經很精簡，不會變壞
      ok(await call('POST', '/api/books/scan/compress'));
      console.log('  PDF 壓縮：', bigPdf.length, '→', sb.size);
    } else {
      console.log('  （沒有 Ghostscript，略過 PDF 壓縮測試）');
    }

    // 登出
    ok(await call('POST', '/api/logout'));
    cookie = '';
    ok(await call('GET', '/api/catalog'), 401);

    console.log('✅ 全部測試通過');
  } finally {
    server.close();
    fs.rmSync(process.env.DATA_DIR, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error('❌', err);
  process.exit(1);
});
