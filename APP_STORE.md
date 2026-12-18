# 上架準備：I我家書架

## 0. 送審前檢查清單

- [ ] 已加入 Apple Developer Program（個人帳號每年 US$99）
- [ ] 用 **Xcode 27 正式版** Build（不能用 beta 版送審；2027 年 4 月起上傳必須使用 iOS 27 SDK）
- [ ] Xcode 27 注意事項（專案已處理）：@State 改成 macro（App 進入點已改用常數、Optional 的 @State 都明確給 `= nil`）；Launch Screen 必填（已由 `UILaunchScreen_Generation` 自動產生）
- [ ] Xcode 能順利 Build，模擬器和實機都測過一輪（見下方「送審前自測」）
- [ ] 在 Apple Developer 註冊 Bundle ID `com.znikang.ibookstore`（或改成你自己的，記得同步改 Xcode）
- [ ] App Store Connect 建立 App，確認名稱沒被用掉
- [ ] GitHub Pages 已開啟，支援網址與隱私權政策網址打得開
- [ ] 範例書單網址在審核期間保持可用（審核員會用它測試）
- [ ] 截圖：iPhone 6.9 吋、iPad 13 吋各至少 1 張（建議 4–5 張）
- [ ] 填好年齡分級問卷、App 隱私（Data Not Collected）
- [ ] 審核備註（App Review Notes）照第 5 節貼上
- [ ] Product → Archive → Distribute App → App Store Connect，上傳後選這個 Build 送審

專案裡已經處理好的：
- `PrivacyInfo.xcprivacy`（隱私清單：無追蹤、無收集資料、UserDefaults 用途 CA92.1）
- `ITSAppUsesNonExemptEncryption = NO`（只用 HTTPS 和雜湊，屬豁免，上傳時不會再問出口合規）
- App 圖示 1024×1024、無透明
- 支援頁 `docs/index.html`、隱私權政策 `docs/privacy.html`

## 1. 網址

開啟 GitHub Pages（repo → Settings → Pages → Branch: `main`、資料夾 `/docs`）後：

| 欄位 | 網址 |
|---|---|
| 支援網址 Support URL | https://znikang.github.io/ibookstore/ |
| 隱私權政策網址 Privacy Policy URL | https://znikang.github.io/ibookstore/privacy.html |
| 行銷網址（選填） | https://znikang.github.io/ibookstore/ |

## 2. App 資訊（繁體中文）

**名稱**（30 字以內，全 App Store 唯一）
- 首選：`I我家書架`
- 若被用掉：`I我家書架 - 家庭書櫃`、`我家書架 I`、`I我家書架 Shelf`

**副標題**（30 字以內）
`同步書單・按需下載・家長秘密書櫃`

**主要類別**：書籍（Books）　**次要類別**：工具程式（Utilities）

> 不要選「兒童」類別：兒童類 App 有額外規範，而且這個 App 的使用者是家長。

**宣傳文字**（170 字以內，可隨時改，不需送審）
```
把你的書放上自己的書架！填入書單網址，書就自動排好分類；想看哪本再下載。還有家長專用的秘密書櫃，平板借給小孩也不尷尬。
```

**描述**
```
I我家書架是一個屬於你自己的書架。

把書檔放在任何網址，寫一份簡單的書單，「I我家書架」就會幫你依分類排好，用起來就像真的書架一樣。

■ 同步你自己的書單
・在設定頁填入書單網址，下拉即可同步
・支援 PDF、純文字、圖片與常見 Office 文件
・書單可以指定每本書的封面，沒有封面也會自動產生好看的色塊封面

■ 分類書架
・每個分類一層書架，上下滑動就能瀏覽
・上方分類標籤一點就跳到該分類

■ 想看再下載
・書預設不佔空間，點一下才下載
・書單發新版時，封面右上角會出現更新圖示，點一下就更新

■ 家長的秘密書櫃
手機平板常常借給小孩用？把不適合小孩的書放進秘密書櫃：
・設定家長密碼後，在書上長按即可藏起來
・沒輸入密碼時，這些書完全不會出現
・點右上角齒輪輸入密碼即可查看；App 切到背景或閒置 5 分鐘會自動上鎖
・設定頁也需要密碼，小孩改不了書單也刪不了書

■ 重視隱私
・不需要帳號、沒有廣告、不追蹤、不收集任何資料
・密碼只以加密雜湊存在你的裝置上
```

**關鍵字**（100 字元以內，用半形逗號分隔，不用加空格）
```
書架,電子書,PDF,閱讀,書單,下載,家長,秘密,隱藏,兒童,家庭,書櫃,文件,閱讀器,收藏
```

**版權**：`2026 znikang`

**價格**：免費（或自訂）

## 3. 年齡分級問卷

App 本身沒有內建任何內容；書全部來自使用者自己填的書單網址，跟一般的 PDF 閱讀器一樣。建議這樣回答：

- 暴力、色情、粗話、恐怖、藥物、賭博等內容類問題：**無（None）**
- 不受限制的網路存取（Unrestricted Web Access）：**否**。App 不是瀏覽器，只下載書單中列出的檔案。
- 使用者產生內容 / 使用者之間互相溝通：**否**。沒有分享、留言或社群功能。
- 家長控制（Parental Controls）之類的 App 內控制項目：**是**。秘密書櫃就是讓家長藏內容的功能。
- 醫療 / 健康、廣告、AI 聊天機器人等能力類問題：**否**。

預期分級是 4+。實際題目以 App Store Connect 上的問卷為準。

## 4. App 隱私（App Privacy）

- 是否收集資料：**否，不收集任何資料（Data Not Collected）**
- 追蹤：**否**

## 5. 審核備註（App Review Notes，英文，直接貼上）

> 指南 2.3.1 規定不能有隱藏、休眠或沒有說明的功能，所有功能都要在審核備註裡具體寫出來。
> 秘密書櫃有一個「長按標題」的入口，所以一定要在這裡寫清楚，不然很容易因為「隱藏功能」被退件。

```
I我家書架 (I Bookshelf) is a personal bookshelf. Users enter the URL of a JSON book list (catalog); the app shows the books on category shelves and downloads a book only when tapped.

No login is required. A sample catalog is preloaded:
https://raw.githubusercontent.com/znikang/ibookstore/main/sample/books.json

HOW TO TEST
1. Launch the app. The sample catalog syncs automatically (pull down to re-sync).
2. Books that are not downloaded appear dimmed with a cloud icon. Tap one to download it, then tap again to open it in Quick Look.
3. Tap a category chip at the top to jump to that shelf.
4. Update badge: when a book's "version" in the catalog is higher than the downloaded version, an orange badge appears on the cover; tapping it downloads the new version.
5. Settings (gear icon, top right): the user can change the catalog URL, or tap "掃描 QR Code" (Scan QR code) to set it from a QR code. The camera is used only for this scanner.
6. QR setup link: the app registers the URL scheme ibookstore://setup?catalog=<URL>. Opening such a link (e.g. by scanning a QR code with the Camera app) asks the user to confirm before switching the catalog. Test link:
   ibookstore://setup?catalog=https%3A%2F%2Fraw.githubusercontent.com%2Fznikang%2Fibookstore%2Fmain%2Fsample%2Fbooks.json

PARENTAL "SECRET SHELF" (please read; this feature is fully documented in-app)
The app is often used on a parent's device that is lent to children. Parents can hide books that are not suitable for children:
a. Settings > "設定家長密碼" (Set parental password). Enter any password of 4 or more characters twice.
b. Long-press any book > "移到秘密書櫃" (Move to secret shelf). The book is hidden when the shelf is locked.
c. The sample catalog also has one book marked "secret": true ("家長的書（秘密書櫃範例）"), which is hidden until unlocked.
d. To unlock and see hidden books: tap the gear icon and enter the password. As a shortcut, the parent can also long-press the "I我家書架" title for 1 second. Both methods are explained in the Settings screen, in the password setup screen, and on our support page.
e. While unlocked, an orange "家長模式" banner is shown at the top; tap it to lock again. The app also locks automatically when it goes to the background or after 5 minutes of inactivity.
After a password is set, the Settings screen also requires the password, and opening a QR setup link asks for the password before the catalog can be changed, so children cannot change the catalog URL or delete books.

The app collects no data, has no accounts, ads, analytics, or third-party SDKs. All content comes from the catalog URL entered by the user.
```

## 6. 截圖

| 裝置 | 尺寸（直式） | 用哪個模擬器 |
|---|---|---|
| iPhone 6.9 吋（必填） | 1320 × 2868 | iPhone 17 Pro Max |
| iPad 13 吋（App 支援 iPad，所以必填） | 2064 × 2752 | iPad Pro 13-inch (M5) |

在模擬器按 ⌘S 存截圖，存出來的尺寸就是正確的。建議拍這 5 張：

1. 書架主畫面（有自訂封面和自動封面，有幾本已下載、幾本未下載）
2. 下載中的進度圈，以及有更新圖示的書
3. 打開一本書閱讀的畫面
4. 長按選單（下載、更新、移到秘密書櫃）
5. 家長模式（橘色提示條＋帶鎖頭的秘密書），或設定頁

截圖可以加一句標題文字，例如「你的書，你的書架」、「想看再下載」、「家長秘密書櫃」。
**不要**在截圖或描述中放有版權的書名或封面（例如市售書籍），用範例書單就好。

## 7. 送審前自測

- [ ] 首次安裝：範例書單自動同步，9 本書裡看得到 8 本（秘密範例書是藏起來的）
- [ ] 下載、開啟、刪除下載、全部刪除
- [ ] 把書單某本書的 `version` 改大，同步後出現更新圖示，點了能更新
- [ ] 設定頁改成無效網址：會出現錯誤提示，App 不會當掉
- [ ] 飛航模式：已下載的書和封面都還在、打得開
- [ ] 設定密碼 → 藏書 → 書消失 → 用齒輪或長按標題解鎖 → 書出現
- [ ] 解鎖後回主畫面再回來：已上鎖
- [ ] 連續輸錯 5 次：要等 30 秒
- [ ] iPad 直式和橫式、深色模式、動態字體放大
- [ ] 刪除 App 重新安裝：密碼和秘密清單都被清掉
- [ ] 用相機 App 掃後台「設定卡」的 QR Code：打開 I我家書架、跳出確認、換成新書單
- [ ] 設了家長密碼後再掃：要先輸入密碼
- [ ] 設定頁「掃描 QR Code」：第一次會問相機權限；掃 Wi-Fi QR Code 會提示改用相機 App

## 8. 常見退件原因與對策

| 指南 | 風險 | 我們的對策 |
|---|---|---|
| 2.3.1 隱藏功能 | 長按標題的入口可能被當成隱藏功能 | 審核備註寫清楚；齒輪也是入口；設定頁和密碼設定畫面都有說明 |
| 4.2 功能太少 | 被當成「只是個網頁」 | 描述強調原生功能：按需下載、版本更新、離線閱讀、家長鎖 |
| 2.1 無法測試 | 審核時範例書單打不開 | 審核期間不要動 repo 的 `sample/` |
| 5.1.1 隱私 | 隱私權政策網址打不開 | 送審前先確認 GitHub Pages 正常 |
