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

### 主機上已經有 nginx / 寶塔面板

原本的 `docker-compose.yml` 附帶 Caddy，會佔用 80、443 埠，跟現有的 nginx 衝突。改用不含 Caddy 的版本：

```bash
cp .env.example .env      # 填 APP_PORT（例如 3080，選一個沒被佔用的）和第一個帳號
docker compose -f docker-compose.nginx.yml up -d
```

書單伺服器開在 `APP_BIND:APP_PORT`，預設 `0.0.0.0:3080`，區網裡的電腦可以直接用 `http://主機IP:3080/admin/` 連。如果只想透過 nginx 連（比較安全），在 `.env` 設 `APP_BIND=127.0.0.1`。開在 0.0.0.0 時記得用防火牆擋掉外網直接連這個 port（例如 Rocky Linux：`sudo firewall-cmd --list-ports` 確認沒有開 3080/tcp 給外網）。再在 nginx 新增一個站點（建議用獨立子網域，例如 `books.你的網域.com`），設好 SSL，反向代理過去：

```nginx
server {
    listen 443 ssl http2;
    server_name books.example.com;
    # ssl_certificate ...（寶塔申請 Let's Encrypt 後會自動填）

    client_max_body_size 1024m;

    location / {
        proxy_pass http://127.0.0.1:3080;     # 跟 APP_PORT 一樣
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_request_buffering off;
    }
}
```

這個站點不要套用 PHP / ThinkPHP 的偽靜態規則，所有請求都要交給書單伺服器。
（如果打開 `/admin/` 看到 ThinkPHP 的「app not exists:admin」錯誤，就是請求被送到 PHP 網站了。）

不用 Docker 的話，直接 `TRUST_PROXY=1 PORT=3080 node server.js`，nginx 設定一樣。

### 家人的帳號

（用 `docker-compose.cloudflare.yml` 時，指令裡的 `docker compose` 改成 `docker compose -f docker-compose.cloudflare.yml`）

```bash
# 用 docker-compose.nginx.yml 的話，每行 docker compose 後面加 -f docker-compose.nginx.yml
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

## Cloudflare Tunnel（推薦：不用開 port、不用固定 IP）

主機放家裡、沒有固定 IP，或不想動現有的 nginx，用 Cloudflare Tunnel 最簡單：主機主動連到 Cloudflare，Cloudflare 幫你處理 HTTPS。
需要：一個 Cloudflare 帳號，和一個已經加到 Cloudflare 的網域（DNS 由 Cloudflare 管理）。

1. **建立 Tunnel**：Cloudflare 後台 → Networking → Tunnels → Create Tunnel，取個名字（例如 `ibookshelf`）。
2. **複製 token**：畫面上的安裝指令裡，`eyJ` 開頭的那一長串就是 token。**不要執行那個指令**，把 token 貼到 `server/.env`：
   ```
   TUNNEL_TOKEN=eyJhIjoi...
   ADMIN_USER=admin
   ADMIN_PASSWORD=至少8個字的密碼
   MAX_BOOK_MB=95
   ```
3. **設定網址**：在這個 Tunnel 的 Routes → Add route → Published application：
   - Hostname：子網域填 `books`，網域選你的網域 → `books.你的網域.com`
   - Service：`http://app:8080`（`app` 是 docker 裡書單伺服器的名稱）
4. **啟動**：
   ```bash
   cd server
   docker compose -f docker-compose.cloudflare.yml up -d
   ```
5. 打開 `https://books.你的網域.com/admin/` 登入，App 的書單網址填 `https://books.你的網域.com/books.json`。

注意：
- Cloudflare 免費方案**單次上傳上限 100 MB**，超過會失敗（下載沒有限制）。所以 `.env` 的 `MAX_BOOK_MB` 請設 95 以下。書檔超過 100 MB 的話，改用「主機上已經有 nginx」的方式直接上傳，或先把 PDF 壓縮。
- token 等於這個 Tunnel 的鑰匙，拿到的人就能接管這個網址。不要 commit 進 git（`.env` 已經在 `.gitignore` 裡）。
- 不用 Docker 的話：裝好 `cloudflared`，Service 改填 `http://localhost:8080`（或你的 PORT），執行 `sudo cloudflared service install <TUNNEL_TOKEN>`。

**只想先試試看？** 不用帳號、不用網域，一個指令就能拿到一個臨時的 https 網址：

```bash
node server.js                                   # 先在本機跑起來（預設 8080）
cloudflared tunnel --url http://localhost:8080   # 會印出 https://xxxx.trycloudflare.com
```

這個網址每次重開都會變，只適合測試，不要拿來做正式的書單網址。

另一個選擇是 **Tailscale Funnel**，會給你一個 `https://xxx.ts.net` 網址。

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
| `PDF_COMPRESS` | `ebook` | 上傳 PDF 時壓縮：`ebook`（約 150 dpi，平板閱讀用）、`printer`（300 dpi，較清楚但較大）、`screen`（72 dpi，最小）、`off`（不壓縮）。需要 Ghostscript，Docker 版已內建 |
| `CATALOG_ENCRYPT` | 開 | 設 `0` 就不加密 `books.json`（給還沒更新的舊版 App 用） |

## 運作方式

- **檔名帶版本號**：書檔存成 `書ID-v1.2.pdf`，封面檔名含內容雜湊。換版本或換圖就換網址，所以可以放心長期快取，也可以在前面加 CDN。
- **書單短快取**：`books.json` 只快取 30 秒，App 下拉同步很快就拿得到新版。
- **PDF 壓縮**：上傳 PDF 時用 Ghostscript 重新輸出（圖片降到約 150 dpi、合併重複圖片與字型），掃描書通常能小好幾倍；變小不到 10% 就保留原檔。後台上傳時可以取消勾選；已經上傳的書在編輯面板按「壓縮這本 PDF」，會產生新版（版本號 +1），App 會看到更新。不用 Docker 的話要先安裝 Ghostscript（Rocky / RHEL：`sudo dnf install ghostscript`；Ubuntu：`sudo apt install ghostscript`；macOS：`brew install ghostscript`）。
- **草稿**：還沒上傳書檔的書不會出現在 App 的書單裡。
- **書單加密**：`books.json` 用 AES-256-GCM 加密，直接打開網址只看得到亂碼。金鑰在 `data/.catalog-key`，只放在後台「設定卡 QR」的連結裡（`books.json#k=…`，`#` 後面不會送到伺服器），所以 App 要用這張 QR Code 設定才讀得懂。舊的設定要重掃一次。想換金鑰：刪掉 `data/.catalog-key` 重新啟動，再重掃 QR Code。注意：書檔和封面本身沒有加密，只是沒有書單就不知道網址。
- **秘密書**：勾選「秘密書」後，App 上要輸入家長密碼才看得到。
- **多人同時編輯**：所有修改在伺服器上排隊依序處理，不會互相覆蓋。其他人的修改，切回分頁或每 30 秒會自動出現。
- **安全性**：密碼用 scrypt 加鹽雜湊；登入連錯 5 次鎖 15 分鐘；cookie 為 HttpOnly + SameSite；修改類 API 需要自訂標頭，可防 CSRF。

## 從舊書單搬過來

後台「更多 → 匯入 books.json」，選擇舊的 `books.json`，並填入舊書單的網址：相對路徑會轉成完整網址，書檔繼續從原處下載。之後再一本一本重新上傳到這台伺服器即可。

## 開發

```bash
npm install
npm test      # 端對端測試
```
