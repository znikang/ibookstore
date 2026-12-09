# I我家書架 書單伺服器

放在你自己主機上的書單管理後台。家人可以各自登入，在網頁上：

- 新增、編輯、刪除書，拖曳上傳 PDF 等書檔和封面
- 上傳新檔案時填版本號，App 上就會出現更新圖示
- 管理分類、拖曳調整書的順序、設定秘密書
- 每次修改前自動備份，改壞了可以一鍵還原
- 清理舊版本留下、沒用到的檔案
- 產生「設定卡」：I我家書架 的書單設定 QR Code（相機一掃就設定好），可以加上 Wi-Fi QR Code 一起列印

伺服器同時提供 App 要讀的書單：

```
https://你的網域/books.json
```

把這個網址填到 App 的「設定 → 遠端書單網址」就完成了。

## 架設（Docker，推薦）

需要：一台有 Docker 的主機（VPS、NAS、家裡的電腦都可以）、一個網域。

1. 把網域（例如 `books.example.com`）的 DNS A 記錄指到這台主機的 IP，並開放 80、443 埠。
2. 把這個 `server/` 資料夾複製到主機上：
   ```bash
   cd server
   cp .env.example .env
   nano .env        # 填 DOMAIN、ADMIN_USER、ADMIN_PASSWORD
   docker compose up -d
   ```
3. 打開 `https://books.example.com/admin/`，用剛剛設定的帳號登入。

[Caddy](https://caddyserver.com/) 會自動申請並更新 HTTPS 憑證。iOS 只能從 `https://` 下載，所以一定要用 HTTPS。

### 家人的帳號

```bash
docker compose exec app node server.js user add 爸爸      # 新增（會要你輸入密碼）
docker compose exec app node server.js user passwd 爸爸   # 改密碼
docker compose exec app node server.js user remove 爸爸   # 刪除
docker compose exec app node server.js user list          # 列出
```

所有帳號權限都一樣，都可以編輯同一份書單。

### 更新伺服器

```bash
git pull
docker compose up -d --build
```

### 備份

所有資料都在 `server/data/`，備份這個資料夾就好：

```
data/
  books.json        目前的書單
  files/books/      書檔
  files/covers/     封面
  history/          每次修改前的書單備份
  users.json        帳號（只存密碼雜湊）
```

## 不用 Docker

需要 Node.js 20 以上：

```bash
cd server
npm install
node server.js user add 媽媽
node server.js            # 預設跑在 http://localhost:8080
```

前面要自己放一個有 HTTPS 的反向代理（Caddy、nginx 等），代理時記得設 `TRUST_PROXY=1`。

## 沒有網域或固定 IP？

主機放家裡、沒有固定 IP 的話，可以用這些方式取得 https 網址：

- **Cloudflare Tunnel**：免開埠、免固定 IP，Cloudflare 幫你處理 HTTPS（需要一個放在 Cloudflare 的網域）
- **Tailscale Funnel**：直接給你一個 `https://xxx.ts.net` 網址

用這兩種方式時不需要 Caddy，把 tunnel 指向 `http://localhost:8080` 即可（記得設 `TRUST_PROXY=1`）。

## 設定（環境變數）

| 變數 | 預設 | 說明 |
|---|---|---|
| `DOMAIN` | | 網域（Caddy 用） |
| `ADMIN_USER` / `ADMIN_PASSWORD` | | 沒有任何帳號時，啟動自動建立第一個帳號 |
| `MAX_BOOK_MB` | 500 | 單一書檔上限（MB）。超過 1GB 也要改 `Caddyfile` |
| `HISTORY_KEEP` | 100 | 保留幾份書單備份 |
| `PORT` | 8080 | |
| `DATA_DIR` | `./data` | 資料夾 |
| `TRUST_PROXY` | | 在反向代理後面時設 `1` |

## 運作方式

- **檔名帶版本號**：書檔存成 `書ID-v1.2.pdf`，封面檔名含內容雜湊。換版本或換圖就換網址，所以可以放心長期快取，也可以在前面加 CDN。
- **書單短快取**：`books.json` 只快取 30 秒，App 下拉同步很快就拿得到新版。
- **草稿**：還沒上傳書檔的書不會出現在 App 的書單裡。
- **秘密書**：勾選「秘密書」後，App 上要輸入家長密碼才看得到。注意 `books.json` 本身是公開的，這是防小孩的家長鎖，不是加密。
- **多人同時編輯**：所有修改在伺服器上排隊依序處理，不會互相覆蓋。其他人的修改，切回分頁或每 30 秒會自動出現。
- **安全性**：密碼用 scrypt 加鹽雜湊；登入連錯 5 次鎖 15 分鐘；cookie 為 HttpOnly + SameSite；修改類 API 需要自訂標頭，可防 CSRF。

## 從舊書單搬過來

後台「更多 → 匯入 books.json」，選擇舊的 `books.json`，並填入舊書單的網址：相對路徑會轉成完整網址，書檔繼續從原處下載。之後再一本一本重新上傳到這台伺服器即可。

## 開發

```bash
npm install
npm test      # 端對端測試
```
