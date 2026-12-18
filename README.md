# I我家書架 (iBookstore)

一個自己的 iOS / iPadOS 書架 App（SwiftUI，iOS 17+）。

- **同步遠端書單**：書單是一個 JSON 檔，網址可以在設定頁自訂。
- **分類書架**：每個分類是一區，上下捲動瀏覽；上方的分類標籤可快速跳到該區，捲動時會自動高亮目前分類。
- **按需下載**：書預設不下載（封面變暗＋雲朵圖示），點一下才下載，有進度圈。
- **新版本更新**：遠端書單的 `version` 比本機新時，封面右上角出現橘色更新圖示，點圖示才更新。
- **秘密書櫃（家長鎖）**：把不適合小孩的書藏起來，沒輸入密碼完全看不到。

## 開啟與執行

1. 用 Xcode 16 以上開啟 `iBookstore.xcodeproj`。
2. 在 target 的 *Signing & Capabilities* 選你的 Team（如有衝突，改一下 Bundle Identifier）。
3. 選模擬器或實機執行。

預設書單是本 repo 的 `sample/books.json`（推到 GitHub `main` 分支後即可使用）。

## 用網頁管理書單

不想手寫 JSON 的話，`server/` 是一個可以自己架的書單管理後台：家人登入後就能在網頁上新增書、拖曳上傳 PDF 和封面、發新版。
架設方式見 [server/README.md](server/README.md)。

## App 新版本提示

上架後，App 打開或回到前景時會查 App Store 有沒有 I我家書架 的新版本（最多半天查一次）。有新版會跳出提示，可以選「前往更新」、「稍後提醒」（3 天後再問）或「略過這個版本」。
設定頁的「關於」可以看目前版本、手動檢查更新。用的是 Apple 公開的 iTunes Lookup API，App 還沒上架時查不到資料，就不會顯示。
發新版時記得把 Xcode 的 Version（`MARKETING_VERSION`）調大，例如 1.0 → 1.1。

## 用 QR Code 設定書單

書單網址可以用 QR Code 設定，不用手動輸入：

- QR Code 內容是 `ibookstore://setup?catalog=<書單網址，URL 編碼>`
- 用 iPhone / iPad 的**相機 App** 掃描，會直接打開 I我家書架，確認後就換成這份書單
- 也可以在 App 的「設定 → 掃描 QR Code」掃（也接受直接是 `https://…/books.json` 的 QR Code）
- 設了家長密碼的話，要先輸入密碼才能換書單，小孩不能自己換
- 書單後台（`server/`）的「設定卡 QR」可以產生這個 QR Code，還能加上 Wi-Fi 的 QR Code，一起印成一張設定卡

## 書單格式

```json
{
  "name": "我的書單",
  "categories": [
    { "id": "novel", "name": "小說" },
    { "id": "tech",  "name": "技術" }
  ],
  "books": [
    {
      "id": "swift-basics",
      "title": "Swift 入門",
      "author": "KK",
      "category": "tech",
      "version": "1.2",
      "url": "pdf/swift-basics.pdf",
      "cover": "covers/swift-basics.jpg",
      "format": "pdf",
      "size": 630091,
      "secret": false
    }
  ]
}
```

| 欄位 | 必填 | 說明 |
|---|---|---|
| `id` | ✓ | 唯一識別碼。**不要改**，本機的下載狀態和秘密標記都靠它對應。 |
| `title` | ✓ | 書名 |
| `url` | ✓ | 書檔網址。可寫絕對網址，或相對於書單 JSON 的路徑。 |
| `version` | ✓ | 版本號（字串或數字）。以數字比較，`1.10` > `1.9`。變大就會出現更新圖示。 |
| `author` | | 作者 |
| `category` | | 對應 `categories[].id`；沒填歸到「未分類」，沒定義的分類以 id 當名稱顯示。 |
| `cover` | | 封面圖網址（PNG / JPEG，建議 2:3，例如 600×900）。可用相對路徑。沒填或載入失敗時，自動產生跟 App 圖示同風格的色塊封面。 |
| `format` | | 副檔名（`pdf`、`txt`、`epub`…），沒填就從網址推斷。 |
| `size` | | 檔案大小（bytes），伺服器沒回傳長度時用來算進度。 |
| `secret` | | `true` 時這本書一同步就直接是秘密書，家長不用手動藏。 |

閱讀使用系統的 Quick Look，支援 PDF、TXT、圖片、Office 文件等。EPUB 需要另外接閱讀器（見「之後可以做」）。

### 自訂封面
在書單的那本書加上 `cover`，例如 `"cover": "covers/moon-bakery.png"`（相對於書單 JSON 的位置）。
封面下載一次後會存在手機上，離線也看得到。因為是用網址判斷，**換封面圖時請換檔名**（或在網址後加 `?v=2`），
不然手機會繼續顯示舊的。範例見 `sample/covers/`。

### 發新版
把新檔案放上去，把該書的 `version` 改大（例如 `1.2` → `1.3`）。使用者下拉同步後就會看到更新圖示。
本機的檔名包含版本號，所以 `url` 不改也沒關係。

### 遠端移除
書從書單拿掉後：沒下載的會從書架消失；已下載的會繼續留在書架上，直到使用者刪除下載。

## 秘密書櫃（家長鎖）

使用情境：家長的手機或平板會借給小孩用，有些書不適合小孩看。

- **設定密碼**：設定頁 →「設定家長密碼」，或在書上長按 →「移到秘密書櫃」時會先要求設定。
- **藏書**：在書上長按 →「移到秘密書櫃」。也可以在書單中寫 `"secret": true`。
- **看秘密書**：點右上角齒輪輸入密碼，或在「I我家書架」標題上**長按 1 秒**。鎖住時畫面上不會出現任何秘密書相關的字樣。
  （這兩種方法都寫在 App 的設定頁、支援頁和審核備註裡，符合 App Store 指南 2.3.1「不得有隱藏功能」的要求。）
- **家長模式**：解鎖後頂端出現橘色提示條，秘密書帶有鎖頭標記。點提示條就會立刻上鎖。
- **自動上鎖**：App 切到背景、回主畫面、鎖螢幕，或閒置 5 分鐘，就會自動上鎖。上鎖時會關掉正在看的秘密書和設定頁。
- **設定頁也上鎖**：設了密碼後，要先輸入密碼才能進設定頁，小孩改不了書單網址，也刪不了書。
- **防亂猜**：連錯 5 次要等 30 秒（解鎖、改密碼、移除密碼都算）。
- **移除密碼**：設定頁 →「移除家長密碼」，要輸入目前的密碼。手動藏起來的書會變回一般書；書單標記 `secret` 的書仍會隱藏。
- **忘記密碼**：密碼只存在裝置上、無法找回。只能刪除 App 重裝（會清掉密碼、秘密清單和已下載的書）。

安全性說明：密碼只以加鹽雜湊存放在 Keychain（僅限本機），隱藏清單也放在 Keychain，不會出現在一般檔案裡。
書檔使用 iOS 的 Complete 檔案保護，也不會進 iCloud 備份。這是防小孩的家長鎖，不是防駭客的加密保險箱：
書單 JSON 本身是公開的，`secret: true` 的書在網路上仍然可以存取。

## 專案結構

```
iBookstore/
  App/iBookstoreApp.swift        進入點；切到背景時自動上鎖
  Models/Catalog.swift           書單資料結構、版本比較
  Services/LibraryStore.swift    同步、下載 / 更新、本機狀態保存、分類分組
  Services/Downloader.swift      有進度回報的下載器
  Services/SecretVault.swift     家長密碼、秘密清單、自動上鎖、防亂猜
  Services/Keychain.swift        Keychain 包裝
  Services/CoverCache.swift      封面圖片下載與本機快取
  Views/ShelfView.swift          主畫面：分類標籤 + 垂直捲動的書架
  Views/ShelfRow.swift           書架的一層（書本 + 木板 + 書名）
  Views/BookCell.swift           單本書：狀態、更新圖示、長按選單
  Views/BookCover.swift          封面（書單圖片或自動產生的色塊封面）
  Views/CategoryBar.swift        分類標籤列
  Views/SecretUnlockView.swift   密碼輸入 / 設定 / 變更
  Views/SettingsView.swift       設定頁
sample/                          範例書單、範例 PDF、範例封面
docs/                            支援頁與隱私權政策（GitHub Pages）
server/                          書單伺服器＋網頁後台（自架，上傳書檔與封面）
APP_STORE.md                     上架資料與檢查清單
```

## 之後可以做
- 用 Face ID 解鎖家長模式
- 內建 EPUB 閱讀器（例如 Readium）並記住閱讀進度
- 背景下載（`URLSessionConfiguration.background`）
- 書單加上 HTTP Basic / Token 驗證
