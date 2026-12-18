'use strict';

/* I我家書架 書單管理後台（不依賴任何框架） */

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

// 跟 App 的自動封面同一組顏色與挑色方式（BookPalette.swift）
const PALETTE = [
  { fill: '#d65c48', text: '#ffffff' },
  { fill: '#4682b4', text: '#ffffff' },
  { fill: '#f0b43c', text: '#402e14' },
  { fill: '#5aa06e', text: '#ffffff' },
  { fill: '#9664aa', text: '#ffffff' },
  { fill: '#e67896', text: '#ffffff' },
];
function swatch(id) {
  let seed = 5381;
  for (const ch of String(id)) seed = (Math.imul(seed, 33) + ch.codePointAt(0)) >>> 0;
  return PALETTE[seed % PALETTE.length];
}

const NONE = '__none__';
const SECRET = '__secret__';

let snap = null;          // { revision, catalog, ... }
let filter = 'all';
let query = '';
let maxBookMB = 500;
let pdfCompress = false;   // 伺服器能不能壓縮 PDF（有 Ghostscript）
let catalogKey = null;     // 書單加密金鑰（只放在設定連結的 #k= 裡）
let editing = null;       // { id, isNew, pendingFile, pendingCover, initial }

// ---------------------------------------------------------------- 工具

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function fmtSize(bytes) {
  if (!Number.isFinite(bytes)) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 ** 2) return `${(bytes / 1024).toFixed(0)} KB`;
  if (bytes < 1024 ** 3) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
}

function fileURL(u) {
  if (!u) return '';
  try { return new URL(u, `${location.origin}/books.json`).href; } catch { return u; }
}

function bumpVersion(v) {
  const parts = String(v || '1.0').split('.');
  const last = parts[parts.length - 1];
  if (/^\d+$/.test(last)) parts[parts.length - 1] = String(Number(last) + 1);
  else parts.push('1');
  return parts.join('.');
}

function toast(message, type = '') {
  const el = document.createElement('div');
  el.className = `toast ${type}`;
  el.textContent = message;
  $('#toasts').append(el);
  setTimeout(() => el.remove(), type === 'error' ? 6000 : 2800);
}

class ApiError extends Error {}

async function api(method, path, body) {
  const res = await fetch(path, {
    method,
    credentials: 'same-origin',
    headers: { 'X-Requested-With': 'ibookstore', ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401 && path !== '/api/login') { showLogin(); throw new ApiError('請重新登入'); }
  if (!res.ok) throw new ApiError(data.error || `錯誤 ${res.status}`);
  return data;
}

/** 用 XHR 上傳，才拿得到進度。 */
function uploadFile(path, file, fields, onProgress) {
  return new Promise((resolve, reject) => {
    const form = new FormData();
    for (const [k, v] of Object.entries(fields || {})) form.append(k, v);
    form.append('file', file);
    const xhr = new XMLHttpRequest();
    xhr.open('POST', path);
    xhr.setRequestHeader('X-Requested-With', 'ibookstore');
    xhr.upload.onprogress = (e) => { if (e.lengthComputable) onProgress?.(e.loaded / e.total); };
    xhr.onload = () => {
      let data = {};
      try { data = JSON.parse(xhr.responseText); } catch { /* 413 等可能不是 JSON */ }
      if (xhr.status === 401) { showLogin(); return reject(new ApiError('請重新登入')); }
      if (xhr.status === 413) return reject(new ApiError(`檔案太大（上限 ${maxBookMB} MB）`));
      if (xhr.status >= 200 && xhr.status < 300) resolve(data);
      else reject(new ApiError(data.error || `上傳失敗（${xhr.status}）`));
    };
    xhr.onerror = () => reject(new ApiError('網路錯誤，上傳失敗'));
    xhr.send(form);
  });
}

function setSnap(next) {
  snap = next;
  render();
}

// ---------------------------------------------------------------- 登入

function showLogin() {
  $('#app').hidden = true;
  $('#drawer').hidden = true;
  $('#login').hidden = false;
  $('#login-form [name=username]').focus();
}

$('#login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const form = e.currentTarget;
  $('#login-error').textContent = '';
  try {
    await api('POST', '/api/login', { username: form.username.value, password: form.password.value });
    form.password.value = '';
    await start();
  } catch (err) {
    $('#login-error').textContent = err.message;
  }
});

async function start() {
  try {
    const me = await api('GET', '/api/me');
    maxBookMB = me.maxBookMB || maxBookMB;
    catalogKey = me.catalogKey || null;
    pdfCompress = Boolean(me.pdfCompress);
    $('#user-name').textContent = `（${me.user}）`;
    setSnap(await api('GET', '/api/catalog'));
    $('#login').hidden = true;
    $('#app').hidden = false;
  } catch {
    showLogin();
  }
}

// ---------------------------------------------------------------- 畫面

function categoriesWithCounts() {
  const { categories, books } = snap.catalog;
  const counts = new Map();
  for (const b of books) counts.set(b.category || NONE, (counts.get(b.category || NONE) || 0) + 1);
  return { categories, counts, secretCount: books.filter((b) => b.secret).length };
}

function visibleBooks() {
  const q = query.trim().toLowerCase();
  return snap.catalog.books.filter((b) => {
    if (filter === SECRET && !b.secret) return false;
    if (filter === NONE && b.category) return false;
    if (filter !== 'all' && filter !== SECRET && filter !== NONE && b.category !== filter) return false;
    if (q && !`${b.title} ${b.author || ''} ${b.id}`.toLowerCase().includes(q)) return false;
    return true;
  });
}

function coverHTML(book, previewURL) {
  const src = previewURL || (book.cover ? fileURL(book.cover) : '');
  const s = swatch(book.id || book.title || '');
  if (src) {
    // 方形或小圖（例如 60×60 的圖示）載入後會改成「圖示放在色塊中間」，跟 App 一樣
    return `<div class="cover" style="--fill:${s.fill};--ink:${s.text}"><img src="${esc(src)}" alt="" loading="lazy">`
      + `<span class="icon-title">${esc(book.title || '')}</span></div>`;
  }
  return `<div class="cover"><div class="auto" style="background:${s.fill};color:${s.text}">
    <span>${esc(book.title || '新書')}</span>${book.author ? `<small>${esc(book.author)}</small>` : ''}</div></div>`;
}

/** 接近 2:3 的圖鋪滿封面，其他（方形、小圖）當成圖示顯示 */
function fitCover(img) {
  const r = img.naturalWidth / Math.max(img.naturalHeight, 1);
  const bookShaped = r > 0.55 && r < 0.8 && img.naturalWidth >= 120;
  img.closest('.cover')?.classList.toggle('icon', !bookShaped);
}
document.addEventListener('load', (e) => { if (e.target.matches?.('.cover img')) fitCover(e.target); }, true);

function render() {
  if (!snap) return;
  const { catalog } = snap;
  $('#catalog-name').textContent = catalog.name;
  document.title = `${catalog.name} – I我家書架 書單管理`;
  $('#feed-url').textContent = feedURL();

  // 分類標籤
  const { categories, counts, secretCount } = categoriesWithCounts();
  const validFilters = new Set(['all', ...categories.map((c) => c.id), counts.has(NONE) ? NONE : null, secretCount ? SECRET : null]);
  if (!validFilters.has(filter)) filter = 'all';
  const chips = [{ id: 'all', name: '全部', count: catalog.books.length }];
  for (const c of categories) chips.push({ id: c.id, name: c.name, count: counts.get(c.id) || 0 });
  if (counts.has(NONE)) chips.push({ id: NONE, name: '未分類', count: counts.get(NONE) });
  if (secretCount) chips.push({ id: SECRET, name: '🔒 秘密書', count: secretCount });
  $('#chips').innerHTML = chips.map((c) => `<button class="chip" role="tab" data-filter="${esc(c.id)}" aria-selected="${c.id === filter}">${esc(c.name)}<small>${c.count}</small></button>`).join('');

  // 書
  const books = visibleBooks();
  const canDrag = !query.trim();
  $('#order-hint').hidden = !canDrag || books.length < 2;
  $('#shelf').innerHTML = books.map((b) => {
    const badges = [
      b.secret ? '<span class="badge secret">🔒 秘密</span>' : '',
      !b.url ? '<span class="badge warn" title="上傳書檔後才會出現在 App">草稿：未上傳書檔</span>' : '',
    ].join('');
    const sub = [`v${esc(b.version)}`, b.format ? esc(b.format.toUpperCase()) : '', b.size ? fmtSize(b.size) : ''].filter(Boolean).join(' · ');
    return `<div class="book" tabindex="0" data-id="${esc(b.id)}" draggable="${canDrag}">
      <div class="badges">${badges}</div>
      ${coverHTML(b)}
      <div class="plank"></div>
      <div class="book-title">${esc(b.title)}</div>
      <div class="book-sub">${sub}</div>
    </div>`;
  }).join('');
  $('#empty').hidden = catalog.books.length > 0;
  if (catalog.books.length > 0 && books.length === 0) {
    $('#shelf').innerHTML = '<p class="hint">沒有符合的書。</p>';
  }
}

$('#chips').addEventListener('click', (e) => {
  const chip = e.target.closest('.chip');
  if (!chip) return;
  filter = chip.dataset.filter;
  render();
});
$('#search').addEventListener('input', (e) => { query = e.target.value; render(); });

$('#shelf').addEventListener('click', (e) => {
  const el = e.target.closest('.book');
  if (el) openBook(el.dataset.id);
});
$('#shelf').addEventListener('keydown', (e) => {
  const el = e.target.closest('.book');
  if (el && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); openBook(el.dataset.id); }
});

// ---------------------------------------------------------------- 拖曳排序

let dragID = null;
$('#shelf').addEventListener('dragstart', (e) => {
  const el = e.target.closest('.book');
  if (!el) return;
  dragID = el.dataset.id;
  el.classList.add('dragging');
  e.dataTransfer.effectAllowed = 'move';
  e.dataTransfer.setData('text/plain', dragID);
});
$('#shelf').addEventListener('dragend', () => {
  dragID = null;
  $$('.book').forEach((b) => b.classList.remove('dragging', 'drop-before', 'drop-after'));
});
$('#shelf').addEventListener('dragover', (e) => {
  const el = e.target.closest('.book');
  if (!dragID || !el || el.dataset.id === dragID) return;
  e.preventDefault();
  const rect = el.getBoundingClientRect();
  const after = e.clientX > rect.left + rect.width / 2;
  $$('.book').forEach((b) => b.classList.remove('drop-before', 'drop-after'));
  el.classList.add(after ? 'drop-after' : 'drop-before');
});
$('#shelf').addEventListener('drop', async (e) => {
  const el = e.target.closest('.book');
  if (!dragID || !el || el.dataset.id === dragID) return;
  e.preventDefault();
  const after = el.classList.contains('drop-after');
  const visible = visibleBooks().map((b) => b.id).filter((id) => id !== dragID);
  visible.splice(visible.indexOf(el.dataset.id) + (after ? 1 : 0), 0, dragID);
  // 把可見範圍的新順序放回整份清單中原本的位置
  const all = snap.catalog.books.map((b) => b.id);
  const visibleSet = new Set(visible);
  let i = 0;
  const ids = all.map((id) => (visibleSet.has(id) ? visible[i++] : id));
  const byID = new Map(snap.catalog.books.map((b) => [b.id, b]));
  snap.catalog.books = ids.map((id) => byID.get(id));
  render();
  try {
    setSnap(await api('PUT', '/api/books-order', { ids }));
  } catch (err) {
    toast(err.message, 'error');
    refresh(true);
  }
});

// ---------------------------------------------------------------- 編輯抽屜

const form = $('#book-form');
const F = form.elements; // 用 elements 取欄位，避免 F.id / F.title 跟表單本身的屬性衝突

function formValues() {
  return {
    id: F.id.value.trim(),
    title: F.title.value.trim(),
    author: F.author.value.trim(),
    category: F.category.value || null,
    version: F.version.value.trim(),
    summary: F.summary.value.trim(),
    secret: F.secret.checked,
  };
}

function openBook(id) {
  const isNew = !id;
  const book = isNew
    ? { id: '', title: '', author: '', category: [NONE, SECRET, 'all'].includes(filter) ? '' : filter, version: '1.0', summary: '', secret: filter === SECRET }
    : snap.catalog.books.find((b) => b.id === id);
  if (!book) return;

  $('#drawer-title').textContent = isNew ? '新增書' : '編輯書';
  F.category.innerHTML = '<option value="">未分類</option>' +
    snap.catalog.categories.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join('');
  F.id.value = book.id;
  F.id.disabled = !isNew;
  F.title.value = book.title || '';
  F.author.value = book.author || '';
  F.category.value = book.category || '';
  F.version.value = book.version || '1.0';
  F.summary.value = book.summary || '';
  F.secret.checked = !!book.secret;
  $('#delete-book').hidden = isNew;
  $('#book-error').textContent = '';
  $('#new-version').hidden = true;
  form.querySelector('.advanced').open = false;

  editing = { id: book.id, isNew, pendingFile: null, pendingCover: null, pendingCoverURL: null };
  editing.initial = JSON.stringify(formValues());
  renderDrawerFiles();
  $('#drawer').hidden = false;
  setTimeout(() => F.title.focus(), 50);
}

function currentBook() {
  return editing && !editing.isNew ? snap.catalog.books.find((b) => b.id === editing.id) : null;
}

function renderDrawerFiles() {
  const book = currentBook() || { id: F.id.value || F.title.value, title: F.title.value, author: F.author.value };
  // zip 狀態
  const zipIcon = $('#zip-icon');
  const zipStatus = $('#zip-status');
  if (book.zip) {
    zipIcon.textContent = 'ZIP';
    zipIcon.classList.add('has-file');
    zipStatus.innerHTML = `<a href="${esc(fileURL(book.zip))}" target="_blank" rel="noopener">開啟 zip</a> · <button type="button" class="link" id="zip-remove">移除</button>`;
  } else {
    zipIcon.textContent = 'ZIP';
    zipIcon.classList.remove('has-file');
    zipStatus.textContent = '拖曳 zip 到這裡，或點一下選擇。Server 不解開，原樣存放。';
  }
  $('#cover-preview').innerHTML = coverHTML({ ...book, title: F.title.value || book.title, author: F.author.value }, editing.pendingCoverURL);
  $('#cover-remove').hidden = !(currentBook()?.cover);

  const icon = $('#file-icon');
  if (editing.pendingFile) {
    icon.textContent = (editing.pendingFile.name.split('.').pop() || '').toUpperCase().slice(0, 5);
    icon.classList.add('has-file');
    $('#file-status').textContent = `待上傳：${editing.pendingFile.name}（${fmtSize(editing.pendingFile.size)}），儲存時一起上傳`;
  } else if (book.url) {
    icon.textContent = (book.format || 'FILE').toUpperCase().slice(0, 5);
    icon.classList.add('has-file');
    const canCompress = pdfCompress && book.format === 'pdf' && !editing.isNew;
    $('#file-status').innerHTML = `v${esc(book.version)} · ${fmtSize(book.size)} · <a href="${esc(fileURL(book.url))}" target="_blank" rel="noopener">開啟</a>`
      + (canCompress ? ' · <button type="button" class="link" id="compress-pdf">壓縮這本 PDF</button>' : '')
      + '<br>拖曳新檔案到這裡可以發新版';
    $('#compress-pdf')?.addEventListener('click', (e) => { e.preventDefault(); e.stopPropagation(); compressCurrentPdf(); });
  } else {
    icon.textContent = '—';
    icon.classList.remove('has-file');
    $('#file-status').textContent = '還沒有書檔。拖曳到這裡，或點一下選擇';
  }
  $('#book-meta').textContent = book.url ? `書檔：${fileURL(book.url)}` : '';
  const pendingPdf = editing.pendingFile && /\.pdf$/i.test(editing.pendingFile.name);
  $('#compress-option').hidden = !(pdfCompress && pendingPdf);
}

function compressionText(c) {
  if (!c) return '';
  if (c.after < c.before) return `PDF 已壓縮：${fmtSize(c.before)} → ${fmtSize(c.after)}（省 ${Math.round((1 - c.after / c.before) * 100)}%）`;
  return 'PDF 已經很精簡，壓縮後沒有明顯變小，保留原檔';
}

/** 壓縮已上傳的 PDF：伺服器產生新檔、版本號 +1 */
async function compressCurrentPdf() {
  const book = currentBook();
  if (!book) return;
  const button = $('#compress-pdf');
  if (button) { button.disabled = true; button.textContent = '壓縮中，大檔可能要一兩分鐘…'; }
  try {
    const r = await api('POST', `/api/books/${encodeURIComponent(book.id)}/compress`);
    setSnap(r);
    toast(compressionText(r.compression));
    // 版本號變了：關掉編輯面板，避免儲存時把版本改回去
    closeDrawer(true);
  } catch (err) {
    toast(err.message, 'error');
    if (button) { button.disabled = false; button.textContent = '壓縮這本 PDF'; }
  }
}

// 新書時，書名改變要同步更新預覽封面
F.title.addEventListener('input', () => { if (!editing?.pendingCoverURL && !currentBook()?.cover) renderDrawerFiles(); });
F.author.addEventListener('input', () => { if (!editing?.pendingCoverURL && !currentBook()?.cover) renderDrawerFiles(); });

function closeDrawer(force = false) {
  if (!editing) return;
  const dirty = JSON.stringify(formValues()) !== editing.initial || editing.pendingFile || editing.pendingCover;
  if (!force && dirty && !confirm('還沒儲存的修改會不見，確定要關閉嗎？')) return;
  if (editing.pendingCoverURL) URL.revokeObjectURL(editing.pendingCoverURL);
  editing = null;
  $('#drawer').hidden = true;
}

$$('#drawer [data-close]').forEach((el) => el.addEventListener('click', () => closeDrawer()));
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && !$('#drawer').hidden && !$('#modal').open) closeDrawer();
});

form.addEventListener('submit', async (e) => {
  e.preventDefault();
  const values = formValues();
  $('#book-error').textContent = '';
  if (!values.title) { $('#book-error').textContent = '請輸入書名'; F.title.focus(); return; }
  if (!/^[0-9A-Za-z][0-9A-Za-z.-]*$/.test(values.version)) { $('#book-error').textContent = '版本號格式錯誤（例如 1.0、2.1.3）'; F.version.focus(); return; }
  if (values.id && !/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(values.id)) { $('#book-error').textContent = 'ID 只能用英文、數字、._-'; return; }

  const button = $('#save-book');
  button.disabled = true;
  let compressMsg = '';
  try {
    let id = editing.id;
    if (editing.isNew) {
      const created = await api('POST', '/api/books', { ...values, id: values.id || undefined, position: 'start' });
      id = created.id;
      setSnap(created);
    } else {
      const { id: _ignored, ...changes } = values;
      setSnap(await api('PUT', `/api/books/${encodeURIComponent(id)}`, changes));
    }
    // 新書的待上傳檔案
    if (editing.pendingCover) {
      button.textContent = '上傳封面…';
      setSnap(await uploadFile(`/api/books/${encodeURIComponent(id)}/cover`, editing.pendingCover, {}, (p) => setProgress('#cover-drop', p)));
    }
    if (editing.pendingFile) {
      button.textContent = '上傳書檔…';
      const isPdf = /\.pdf$/i.test(editing.pendingFile.name);
      const compress = pdfCompress && isPdf && $('#compress-upload').checked;
      const r = await uploadFile(`/api/books/${encodeURIComponent(id)}/file`, editing.pendingFile,
        { version: values.version, compress: compress ? '1' : '0' },
        (p) => {
          setProgress('#file-drop', p);
          if (compress && p >= 1) button.textContent = '壓縮 PDF 中…';
        });
      setSnap(r);
      compressMsg = compress ? compressionText(r.compression) : '';
    }
    toast([editing.isNew ? `已新增「${values.title}」` : '已儲存', compressMsg].filter(Boolean).join('，'));
    closeDrawer(true);
  } catch (err) {
    $('#book-error').textContent = err.message;
    // 新書已建立但上傳失敗：改成編輯模式，避免重複建立
    if (editing?.isNew && snap.catalog.books.some((b) => b.title === values.title)) {
      const created = snap.catalog.books.find((b) => b.title === values.title && !b.url);
      if (created) { editing.isNew = false; editing.id = created.id; F.id.value = created.id; F.id.disabled = true; $('#delete-book').hidden = false; }
    }
  } finally {
    button.disabled = false;
    button.textContent = '儲存';
    setProgress('#cover-drop', null);
    setProgress('#file-drop', null);
  }
});

$('#delete-book').addEventListener('click', async () => {
  const book = currentBook();
  if (!book || !confirm(`確定要刪除「${book.title}」嗎？\n\n書單會先自動備份，可以從「備份與還原」救回來。`)) return;
  try {
    setSnap(await api('DELETE', `/api/books/${encodeURIComponent(book.id)}`));
    toast(`已刪除「${book.title}」`);
    closeDrawer(true);
  } catch (err) {
    $('#book-error').textContent = err.message;
  }
});

// ---------------------------------------------------------------- 上傳區

function setProgress(sel, value) {
  const bar = $(`${sel} .progress`);
  bar.hidden = value === null;
  bar.firstElementChild.style.width = `${Math.round((value || 0) * 100)}%`;
}

function setupDrop(sel, inputSel, onFile) {
  const zone = $(sel);
  const input = $(inputSel);
  zone.addEventListener('click', (e) => { if (!e.target.closest('a, button')) input.click(); });
  zone.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); input.click(); } });
  input.addEventListener('change', () => { if (input.files[0]) onFile(input.files[0]); input.value = ''; });
  zone.addEventListener('dragover', (e) => { e.preventDefault(); zone.classList.add('over'); });
  zone.addEventListener('dragleave', () => zone.classList.remove('over'));
  zone.addEventListener('drop', (e) => {
    e.preventDefault();
    zone.classList.remove('over');
    const file = e.dataTransfer.files[0];
    if (file) onFile(file);
  });
}

setupDrop('#cover-drop', '#cover-input', async (file) => {
  if (!/^image\/(png|jpeg|webp)$/.test(file.type)) { toast('封面只支援 PNG、JPEG、WebP', 'error'); return; }
  const book = currentBook();
  if (!book) {
    // 新書：先預覽，儲存時上傳
    if (editing.pendingCoverURL) URL.revokeObjectURL(editing.pendingCoverURL);
    editing.pendingCover = file;
    editing.pendingCoverURL = URL.createObjectURL(file);
    renderDrawerFiles();
    return;
  }
  const zone = $('#cover-drop');
  zone.classList.add('disabled');
  try {
    setSnap(await uploadFile(`/api/books/${encodeURIComponent(book.id)}/cover`, file, {}, (p) => setProgress('#cover-drop', p)));
    renderDrawerFiles();
    toast('封面已更新');
  } catch (err) {
    toast(err.message, 'error');
  } finally {
    zone.classList.remove('disabled');
    setProgress('#cover-drop', null);
  }
});

$('#cover-remove').addEventListener('click', async (e) => {
  e.stopPropagation();
  const book = currentBook();
  if (!book) return;
  try {
    setSnap(await api('DELETE', `/api/books/${encodeURIComponent(book.id)}/cover`));
    renderDrawerFiles();
    toast('已改用自動封面');
  } catch (err) {
    toast(err.message, 'error');
  }
});

// zip 移除：在 zip-status 內顯示「移除 zip」連結
$('#zip-status').addEventListener('click', async (e) => {
  if (e.target.id !== 'zip-remove') return;
  const book = currentBook();
  if (!book) return;
  try {
    setSnap(await api('DELETE', `/api/books/${encodeURIComponent(book.id)}/zip`));
    renderDrawerFiles();
    toast('已移除 zip');
  } catch (err) {
    toast(err.message, 'error');
  }
});

let stagedBookFile = null;
setupDrop('#zip-drop', '#zip-input', async (file) => {
  if (!/\.zip$/i.test(file.name)) { toast('請選擇 .zip 檔', 'error'); return; }
  const book = currentBook();
  if (!book) { toast('先儲存書本，再上傳 zip', 'error'); return; }
  const zone = $('#zip-drop');
  zone.classList.add('disabled');
  try {
    setSnap(await uploadFile(`/api/books/${encodeURIComponent(book.id)}/zip`, file, {}, (p) => setProgress('#zip-drop', p)));
    renderDrawerFiles();
    toast('已上傳 zip');
  } catch (err) {
    toast(err.message, 'error');
  } finally {
    zone.classList.remove('disabled');
    setProgress('#zip-drop', null);
  }
});

setupDrop('#file-drop', '#file-input', (file) => {
  if (file.size > maxBookMB * 1024 * 1024) { toast(`檔案太大（上限 ${maxBookMB} MB）`, 'error'); return; }
  const book = currentBook();
  if (!book) {
    editing.pendingFile = file;
    renderDrawerFiles();
    return;
  }
  // 既有的書：先確認這次的版本號
  stagedBookFile = file;
  $('#upload-version').value = book.url ? bumpVersion(book.version) : book.version;
  $('#new-version').hidden = false;
  $('#upload-version').focus();
  $('#upload-version').select();
});

$('#upload-cancel').addEventListener('click', () => { stagedBookFile = null; $('#new-version').hidden = true; });
$('#upload-version').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); $('#upload-confirm').click(); } });
$('#upload-confirm').addEventListener('click', async () => {
  const book = currentBook();
  const version = $('#upload-version').value.trim();
  if (!book || !stagedBookFile) return;
  if (!/^[0-9A-Za-z][0-9A-Za-z.-]*$/.test(version)) { toast('版本號格式錯誤（例如 1.0、2.1.3）', 'error'); return; }
  $('#new-version').hidden = true;
  const zone = $('#file-drop');
  zone.classList.add('disabled');
  try {
    setSnap(await uploadFile(`/api/books/${encodeURIComponent(book.id)}/file`, stagedBookFile, { version }, (p) => setProgress('#file-drop', p)));
    F.version.value = version;
    editing.initial = JSON.stringify({ ...JSON.parse(editing.initial), version });
    renderDrawerFiles();
    toast(`已上傳 v${version}`);
  } catch (err) {
    toast(err.message, 'error');
  } finally {
    stagedBookFile = null;
    zone.classList.remove('disabled');
    setProgress('#file-drop', null);
  }
});

// ---------------------------------------------------------------- 對話框

function openModal(title, bodyHTML, buttons) {
  const modal = $('#modal');
  $('#modal-title').textContent = title;
  $('#modal-body').innerHTML = bodyHTML;
  const foot = $('#modal-foot');
  foot.innerHTML = '<span class="spacer"></span>';
  for (const b of buttons) {
    const el = document.createElement('button');
    el.type = 'button';
    el.className = `btn ${b.className || ''}`;
    el.textContent = b.label;
    el.addEventListener('click', async () => {
      if (!b.onClick) return modal.close();
      el.disabled = true;
      try {
        if ((await b.onClick()) !== false) modal.close();
      } catch (err) {
        toast(err.message, 'error');
      } finally {
        el.disabled = false;
      }
    });
    if (b.left) foot.prepend(el); else foot.append(el);
  }
  modal.showModal();
  return $('#modal-body');
}

$('#catalog-name').addEventListener('click', () => {
  const body = openModal('書單名稱', `<label>名稱<input id="m-name" maxlength="80" value="${esc(snap.catalog.name)}"></label>
    <p class="hint">App 設定頁會顯示這個名稱。</p>`, [
    { label: '取消' },
    { label: '儲存', className: 'primary', onClick: async () => {
      setSnap(await api('PUT', '/api/catalog', { name: $('#m-name', body).value }));
      toast('已更新書單名稱');
    } },
  ]);
  $('#m-name', body).select();
});

$('#copy-feed').addEventListener('click', async () => {
  const url = $('#feed-url').textContent;
  try {
    await navigator.clipboard.writeText(url);
    toast('已複製。貼到 App 的「設定 → 遠端書單網址」');
  } catch {
    getSelection().selectAllChildren($('#feed-url'));
    toast('請按 ⌘C / Ctrl+C 複製');
  }
});

// ---- 更多選單
$('.menu-items').addEventListener('click', (e) => {
  const action = e.target.closest('button')?.dataset.action;
  if (!action) return;
  $('.menu').open = false;
  ({ categories: manageCategories, history: showHistory, import: () => $('#import-input').click(), cleanup: showCleanup, logout })[action]();
});
document.addEventListener('click', (e) => { if (!e.target.closest('.menu')) $('.menu').open = false; });

async function logout() {
  await api('POST', '/api/logout').catch(() => {});
  snap = null;
  showLogin();
}

function manageCategories() {
  let rows = snap.catalog.categories.map((c) => ({ ...c, existing: true }));
  const counts = categoriesWithCounts().counts;
  const body = openModal('管理分類', '<div class="list" id="cat-list"></div><button type="button" class="btn small" id="cat-add">＋ 新增分類</button><p class="hint">刪除分類時，裡面的書會變成「未分類」。ID 是 App 用來對應分類的代號，建立後不能改。</p>', [
    { label: '取消' },
    { label: '儲存', className: 'primary', onClick: async () => {
      const categories = rows.map((r) => ({ id: r.id.trim(), name: r.name.trim() }));
      for (const c of categories) {
        if (!c.name) throw new Error('分類名稱不能空白');
        if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(c.id)) throw new Error(`分類「${c.name}」的 ID 只能用英文、數字、._-`);
      }
      if (new Set(categories.map((c) => c.id)).size !== categories.length) throw new Error('分類 ID 重複');
      setSnap(await api('PUT', '/api/categories', { categories }));
      toast('分類已更新');
    } },
  ]);
  const list = $('#cat-list', body);
  const draw = () => {
    list.innerHTML = rows.map((r, i) => `<div class="list-row" data-i="${i}">
      <input class="grow" data-f="name" value="${esc(r.name)}" placeholder="分類名稱" maxlength="40">
      <input class="cat-id" data-f="id" value="${esc(r.id)}" placeholder="英文 ID" maxlength="64" ${r.existing ? 'disabled title="建立後不能改"' : ''}>
      <small>${counts.get(r.id) || 0} 本</small>
      <button type="button" class="icon-btn" data-m="up" aria-label="上移" ${i === 0 ? 'disabled' : ''}>↑</button>
      <button type="button" class="icon-btn" data-m="down" aria-label="下移" ${i === rows.length - 1 ? 'disabled' : ''}>↓</button>
      <button type="button" class="icon-btn" data-m="del" aria-label="刪除">✕</button>
    </div>`).join('') || '<p class="hint">沒有分類。</p>';
  };
  list.addEventListener('input', (e) => {
    const row = e.target.closest('.list-row');
    if (row) rows[row.dataset.i][e.target.dataset.f] = e.target.value;
  });
  list.addEventListener('click', (e) => {
    const m = e.target.dataset.m;
    const i = Number(e.target.closest('.list-row')?.dataset.i);
    if (!m) return;
    if (m === 'up') [rows[i - 1], rows[i]] = [rows[i], rows[i - 1]];
    if (m === 'down') [rows[i + 1], rows[i]] = [rows[i], rows[i + 1]];
    if (m === 'del') {
      if (counts.get(rows[i].id) && !confirm(`「${rows[i].name}」裡有 ${counts.get(rows[i].id)} 本書，刪除後會變成未分類。確定嗎？`)) return;
      rows.splice(i, 1);
    }
    draw();
  });
  $('#cat-add', body).addEventListener('click', () => {
    rows.push({ id: `cat-${Date.now().toString(36)}`, name: '', existing: false });
    draw();
    list.lastElementChild.querySelector('input').focus();
  });
  draw();
}

async function showHistory() {
  const { entries } = await api('GET', '/api/history');
  const body = openModal('備份與還原', entries.length
    ? `<p class="hint">每次修改前都會自動備份（保留最近 100 份）。還原也會先備份目前的書單。</p><div class="list">${entries.map((e) => `
      <div class="list-row"><div class="grow">${esc(e.action || '修改')}<small>${esc(new Date(e.time).toLocaleString())} · ${esc(e.user)}</small></div>
      <button type="button" class="btn small" data-restore="${esc(e.name)}">還原到修改前</button></div>`).join('')}</div>`
    : '<p>還沒有備份紀錄。</p>', [{ label: '關閉' }]);
  body.addEventListener('click', async (e) => {
    const name = e.target.dataset.restore;
    if (!name || !confirm('確定要還原到這個時間點嗎？目前的書單會先備份。')) return;
    try {
      setSnap(await api('POST', `/api/history/${encodeURIComponent(name)}/restore`));
      $('#modal').close();
      toast('已還原');
    } catch (err) {
      toast(err.message, 'error');
    }
  });
}

async function showCleanup() {
  const { files } = await api('GET', '/api/unused-files');
  const total = files.reduce((s, f) => s + f.size, 0);
  openModal('清理沒用到的檔案', files.length
    ? `<p>以下 ${files.length} 個檔案（共 ${fmtSize(total)}）已經沒有任何書在用，通常是舊版本或被刪掉的書。</p>
       <div class="list">${files.map((f) => `<div class="list-row"><div class="grow">${esc(f.path)}<small>${fmtSize(f.size)} · ${esc(new Date(f.modified).toLocaleString())}</small></div></div>`).join('')}</div>
       <p class="hint">刪除後就不能從備份還原這些檔案了。還有人在下載舊版時請晚點再清。</p>`
    : '<p>沒有需要清理的檔案。</p>',
  files.length ? [
    { label: '取消' },
    { label: `刪除 ${files.length} 個檔案`, className: 'danger', onClick: async () => {
      const { removed } = await api('POST', '/api/unused-files/cleanup');
      toast(`已刪除 ${removed.length} 個檔案`);
    } },
  ] : [{ label: '關閉' }]);
}

// ---- 匯入
$('#import-input').addEventListener('change', async (e) => {
  const file = e.target.files[0];
  e.target.value = '';
  if (!file) return;
  let catalog;
  try {
    catalog = JSON.parse(await file.text());
    if (!Array.isArray(catalog.books)) throw new Error();
  } catch {
    toast('不是有效的 books.json', 'error');
    return;
  }
  const relative = catalog.books.filter((b) => (b.url && !/^https?:/i.test(b.url)) || (b.cover && !/^https?:/i.test(b.cover)));
  const body = openModal('匯入 books.json', `
    <p>匯入 <strong>${catalog.books.length}</strong> 本書、${(catalog.categories || []).length} 個分類，會<strong>取代</strong>目前整份書單（目前的書單會先備份）。</p>
    ${relative.length ? `<label>原本書單的網址（用來把 ${relative.length} 本書的相對路徑轉成完整網址）
      <input id="m-base" placeholder="https://raw.githubusercontent.com/…/books.json"></label>
      <p class="hint">例如原本的書檔寫 <code>pdf/a.pdf</code>，填了原網址就會變成完整網址，書檔仍從原處下載。不填則以這台伺服器為準。</p>` : ''}`, [
    { label: '取消' },
    { label: '匯入', className: 'primary', onClick: async () => {
      const base = $('#m-base', body)?.value.trim();
      if (base) {
        for (const b of catalog.books) {
          for (const key of ['url', 'cover']) {
            if (b[key] && !/^https?:/i.test(b[key])) b[key] = new URL(b[key], base).href;
          }
        }
      }
      setSnap(await api('POST', '/api/import', { catalog }));
      toast('匯入完成');
    } },
  ]);
});

// ---------------------------------------------------------------- 新增 / 重新整理

$('#add-book').addEventListener('click', () => openBook(null));
$('#add-book-empty').addEventListener('click', () => openBook(null));

async function refresh(force = false) {
  if (!snap || (!force && (!$('#drawer').hidden || $('#modal').open))) return;
  try {
    const next = await api('GET', '/api/catalog');
    if (force || next.revision !== snap.revision) setSnap(next);
  } catch { /* 忽略 */ }
}
// 其他家人改了書單時，切回這個分頁就會更新
window.addEventListener('focus', () => refresh());
setInterval(() => { if (document.visibilityState === 'visible') refresh(); }, 30000);

start();

// ---------------------------------------------------------------- 設定卡（QR Code）

/** App 用的書單網址；加密時 # 後面帶金鑰（不會送到伺服器） */
function feedURL() {
  return `${location.origin}/books.json${catalogKey ? `#k=${catalogKey}` : ''}`;
}

function setupLink() {
  return `ibookstore://setup?catalog=${encodeURIComponent(feedURL())}`;
}

/** Wi-Fi QR Code 格式：特殊字元 \ ; , : " 前面要加反斜線 */
function wifiPayload({ ssid, password, security, hidden }) {
  const e = (s) => String(s).replace(/([\;,:"])/g, '\\$1');
  let text = `WIFI:T:${security};S:${e(ssid)};`;
  if (security !== 'nopass') text += `P:${e(password)};`;
  if (hidden) text += 'H:true;';
  return `${text};`;
}

async function qrSVG(text) {
  return (await api('POST', '/api/qr', { text })).svg;
}

async function showSetupCard() {
  const appSVG = await qrSVG(setupLink());
  const insecure = location.protocol !== 'https:';
  let wifi = null; // { ssid, svg }

  const body = openModal('設定卡', `
    ${insecure ? `<p class="warn-box">⚠️ 目前是用 <code>${esc(location.origin)}</code> 開啟後台。iOS 只能從 https 下載書，請改用 https 網址開啟後台再產生 QR Code。</p>` : ''}
    <div class="qr-grid">
      <div class="qr-block">
        <h3>設定 I我家書架</h3>
        <div class="qr">${appSVG}</div>
        <p>用 iPhone / iPad 的<strong>相機 App</strong> 掃描，會打開 I我家書架 並設定好書單。也可以在 App 的「設定 → 掃描 QR Code」掃。</p>
        <code class="small-url">${esc(feedURL())}</code>
        ${catalogKey ? '<p class="small">書單已加密：直接打開網址只會看到亂碼，只有掃這張 QR Code 設定的 App 讀得懂。請不要把這張卡公開。</p>' : ''}
      </div>
      <div class="qr-block" id="wifi-block">
        <h3>連上 Wi-Fi（選填）</h3>
        <div class="qr" id="wifi-qr"><div class="qr-empty">填好下面的資料<br>就會產生 Wi-Fi QR Code</div></div>
        <label>網路名稱（SSID）<input id="w-ssid" autocomplete="off"></label>
        <label>密碼<input id="w-pass" type="password" autocomplete="new-password"></label>
        <div class="row">
          <label class="grow">加密方式<select id="w-sec">
            <option value="WPA">WPA / WPA2 / WPA3</option>
            <option value="WEP">WEP</option>
            <option value="nopass">沒有密碼</option>
          </select></label>
          <label class="check"><input type="checkbox" id="w-hidden"> 隱藏網路</label>
        </div>
        <p class="hint">Wi-Fi 密碼只用來產生 QR Code，不會儲存。iPhone、Android 的相機都能掃。</p>
      </div>
    </div>`, [
    { label: '列印設定卡', className: 'primary', onClick: () => { printSetupCard(appSVG, wifi); return false; } },
    { label: '關閉' },
  ]);

  let timer;
  const update = () => {
    clearTimeout(timer);
    timer = setTimeout(async () => {
      const ssid = $('#w-ssid', body).value.trim();
      const security = $('#w-sec', body).value;
      const password = $('#w-pass', body).value;
      $('#w-pass', body).disabled = security === 'nopass';
      if (!ssid || (security !== 'nopass' && !password)) {
        wifi = null;
        $('#wifi-qr', body).innerHTML = '<div class="qr-empty">填好下面的資料<br>就會產生 Wi-Fi QR Code</div>';
        return;
      }
      try {
        const svg = await qrSVG(wifiPayload({ ssid, password, security, hidden: $('#w-hidden', body).checked }));
        wifi = { ssid, svg };
        $('#wifi-qr', body).innerHTML = svg;
      } catch (err) {
        toast(err.message, 'error');
      }
    }, 250);
  };
  for (const id of ['#w-ssid', '#w-pass', '#w-sec', '#w-hidden']) $(id, body).addEventListener('input', update);
}

/** 在新視窗排版一張設定卡並列印 */
function printSetupCard(appSVG, wifi) {
  const win = window.open('', '_blank');
  if (!win) { toast('瀏覽器擋住了列印視窗，請允許彈出視窗', 'error'); return; }
  const step = (n, title, svg, lines) => `
    <section><div class="n">${n}</div><h2>${title}</h2><div class="qr">${svg}</div>${lines.map((l) => `<p>${l}</p>`).join('')}</section>`;
  const steps = [];
  if (wifi) steps.push(step(steps.length + 1, '連上 Wi-Fi', wifi.svg, [`網路：<strong>${esc(wifi.ssid)}</strong>`, '用相機掃描，點「加入」']));
  steps.push(step(steps.length + 1, '設定 I我家書架', appSVG, ['先從 App Store 安裝 I我家書架', '用相機掃描，點「在 I我家書架 中打開」']));
  win.document.write(`<!DOCTYPE html><html lang="zh-Hant"><head><meta charset="utf-8"><title>I我家書架 設定卡</title>
<style>
  @page { margin: 14mm; }
  body { font-family: -apple-system, "PingFang TC", "Noto Sans TC", "Microsoft JhengHei", sans-serif; color: #2b2520; margin: 0; }
  .card { max-width: 720px; margin: 0 auto; border: 2px solid #96643c; border-radius: 18px; padding: 24px 28px; }
  header { display: flex; align-items: center; gap: 14px; border-bottom: 6px solid #96643c; padding-bottom: 14px; margin-bottom: 20px; }
  header img { width: 56px; height: 56px; border-radius: 12px; }
  header h1 { margin: 0; font-size: 26px; }
  header p { margin: 2px 0 0; color: #7a6f63; }
  .steps { display: flex; gap: 24px; justify-content: center; }
  section { flex: 1; max-width: 320px; text-align: center; position: relative; }
  .n { width: 30px; height: 30px; border-radius: 50%; background: #a3612f; color: #fff; font-weight: 700; display: grid; place-items: center; margin: 0 auto 6px; }
  h2 { margin: 0 0 10px; font-size: 20px; }
  .qr svg { width: 100%; max-width: 240px; height: auto; }
  section p { margin: 4px 0; font-size: 15px; }
  footer { margin-top: 18px; text-align: center; color: #7a6f63; font-size: 13px; }
</style></head><body><div class="card">
  <header><img src="${location.origin}/admin/icon.png" alt=""><div><h1>${esc(snap.catalog.name)}</h1><p>掃一下就能看我們家的書</p></div></header>
  <div class="steps">${steps.join('')}</div>
  <footer>打開 iPhone / iPad 的相機 App，對準 QR Code，點畫面上出現的提示。</footer>
</div><script>window.onload = () => { window.print(); };<\/script></body></html>`);
  win.document.close();
}

$('#setup-card').addEventListener('click', () => showSetupCard().catch((err) => toast(err.message, 'error')));
