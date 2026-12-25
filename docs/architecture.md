# 模組地圖（持續開發用）

Wei Video Toolbox（WVT），純 Windows Flutter 桌面應用。
原則：**依賴只往下、不循環**。葉模組（core）不 import 功能頁；
功能模組彼此不互相 import，只透過 core 與工具註冊表溝通。

## 層次（上層可 import 下層，反之不行）

```
main.dart                  入口，只接線（設定載入、語言、佇列、MaterialApp）
└─ app/home_shell          左側工具導航、中央工作區、常駐工作佇列、拖放路由、
                           滑鼠側鍵切工具、啟動靜默檢查更新
   ├─ app/tool_registry    工具註冊表（外殼依此產生導航）
   ├─ app/settings_page    設定（抽屜列/開關）、引擎版本、關於
   ├─ app/update_dialog    更新彈窗（下載/驗證在 core/update）
   ├─ app/licenses_page    授權頁（引擎版本與來源）
   ├─ features/remux/      功能1 封裝無損轉換
   ├─ features/mkv_tracks/ 功能2 MKV 軌道編輯
   ├─ features/lossless_cut/ 功能3 無損剪輯
   └─ preview/             libmpv 預覽（剪輯 scrub/逐幀，去重/裁切共用）
葉模組（誰都能 import，它們不 import 頁面）：
   app/design_tokens, app/theme, app/shared_widgets, app/file_intake,
   core/l10n, core/crash_log,
   core/settings/   AppPaths（可攜/安裝資料位置）+ JSON 設定
   core/engine/     引擎定位、程序執行（進度/取消殺程序樹/錯誤分類）
   core/probe/      ffprobe 探測模型、關鍵幀時間清單（packet flags 串流讀取）
   core/fs/         檔名規則、衝突加序號、資料夾展開、磁碟空間
   core/jobs/       工作佇列（複製類並行2、編碼類1）、暫存檔驗證後原子改名
   core/update/     GitHub Release 雙通道更新、SHA-256 驗證
```

## 各模組放什麼

| 模組 | 內容 | 新增功能放哪 |
|---|---|---|
| `lib/main.dart` | 啟動順序、WvtApp | 只接線；新功能不要放這 |
| `lib/app/` | 外殼、主題、設計常數、共用控件、設定/授權/更新彈窗 | 全域 UI 基礎 |
| `lib/core/` | 底座：探測、引擎、工作佇列、檔案安全、設定、更新、l10n | 無 UI 的共用邏輯；保持不 import 頁面 |
| `lib/features/<tool>/` | 每個工具一個模組：頁面 + 純邏輯（`*_logic.dart`） | 新工具新增模組 + `tool_registry` 一行註冊 |
| `lib/preview/` | libmpv 簡易預覽（media_kit） | 剪輯 scrub、去重驗證、裁切預覽共用 |

## 規則

1. **工具註冊制**：每個功能在 `app/tool_registry.dart` 註冊
   （id、圖標、名稱 l10n key、是否可用、頁面 builder）。
   未實作的工具 `available: false`，導航誠實標示「尚未推出」且不可點，
   不做假 UI。
2. **純邏輯抽葉模組**：相容性判斷、命令組裝、版本比較等可單元測試的
   邏輯放 `*_logic.dart` / core，測試直接 import，不經 UI。
3. **顯示文字全走 l10n**：新增字串加 `lib/l10n/app_zh.arb` +
   `app_en.arb`，跑 `tool/gen_l10n.py`；CI 的 `tool/check_l10n.py`
   擋硬編碼與未登錄的 tr() 來源字串。
4. **檔案安全**：輸出先寫暫存檔、ffprobe/mkvmerge 驗證通過才原子改名；
   永不覆蓋原始檔，衝突加序號；唯一例外是 MKV 只改標籤的
   mkvpropedit 原地修改（預設備份、改後重探測確認）。
5. **引擎**：ffmpeg/ffprobe + mkvmerge/mkvpropedit 打包在程式目錄
   `engines/`，版本與 SHA-256 固定在 `tool/engines.json`，
   CI 下載驗證 fail-closed；開發時 fallback 到 PATH，
   `WVT_ENGINE_DIR` 可覆寫。升級引擎是主動決定，不自動追最新。
6. **檔案大小**：單檔超過約 800 行就拆模組，不要長回巨型檔案。
7. **UI 形狀語言**（同 WMP）：圓角矩形不膠囊、同心圓角
   （內圓角 = 外圓角 − 間隔，見 `app/design_tokens.dart`）、
   小巧按鈕與字、有圖標不用文字按鈕、不加 tooltip、抽屜列不用
   下拉選單、開關用 switch、「?」貼齊文字且只在需要解釋時出現、
   右緣對齊、點擊回饋跟圓角、選中不打勾、資訊不重複講人話。

## 身分與覆蓋更新（永不更改）

- Inno Setup AppId：`{60056F73-47FF-41B2-8135-0F94991F46CC}`
- exe 名：`WVT.exe`；安裝目錄名：`Wei Video Toolbox`
- 資料位置：可攜版（程式旁 `portable.txt`）→ 程式旁 `data/`；
  安裝版 → `%APPDATA%/Wei Video Toolbox`
- 更新雙通道：stable tag `vX.Y.Z`（正式 release）、
  preview tag `vX.Y.Z-preview.N`（prerelease，還沒確認的版本），
  同一身分互相覆蓋更新，設定裡選通道。細節見
  `docs/release-and-update.md`。

## 後續期數預留

- **第2期 無損剪輯（已完成）**：`features/lossless_cut/` +
  `preview/` libmpv 預覽（media_kit 1.2.6 / media_kit_video
  2.0.1 / media_kit_libs_windows_video 1.0.11；scrub、逐幀、
  關鍵幀標示、縮圖條、入出點多段、每段一檔或合併一檔）。
  **切點誠實規則**：串流複製只能從關鍵幀開始，入點對齊到
  前一個關鍵幀、出點對齊到下一個關鍵幀，介面同時顯示選取
  範圍與實際剪出範圍及偏移秒數，不假裝幀精確。匯出不用
  單純 `-ss … -c copy`（實測會多含切點前一個 GOP 或丟掉
  切點 GOP），改用 seek 到實際入點前（最多 30 秒）＋
  segment muxer 在關鍵幀切分，framemd5 對照來源幀驗證
  幀級精確；MP4/MOV 再做一次 faststart 串流複製。
  合併走 concat demuxer，合併前驗證各段串流參數一致。
  預覽核心路徑：開檔重置全部狀態、操作序列化、失敗明講
  錯誤＋重試、離開工具自動暫停、dispose 等待原生釋放。
  智慧剪輯（重編碼切點邊緣）不做。
- **第3期 去重（WMP 搬移＋速度重做）**：`features/dedup/`。
  行為保留 WMP 版（dHash＋顏色雜湊、長版包含短版、變速辨識、
  疑似不預選、畫質守衛、永不自動刪除、忽略清單、指紋歷史匯入
  WMP 的 `wmp_fingerprints_v1.json`），但抽幀與速度重做
  （Chou 2026-12-25 回報 WMP 版超慢且不用資源）：
  ①兩階段取樣——第一遍稀疏（約 12–16 點）只找候選，
  只有候選配對才加密驗證，多數不重複的影片不抽滿 90 點；
  ②ffmpeg 抽幀（關鍵幀 seek 記錄實際時間戳，或循序解碼跳幀），
  原始灰階幀直接算雜湊，不經 JPEG；
  ③平行 worker 依 CPU 核心數（4–8）；
  ④路徑+大小+修改時間快取，沒變的檔案永不重掃；
  ⑤二進位緊湊紀錄、只存稀疏指紋（約 1 KB/支），
  比對用雜湊分桶避免 O(n²) 全配對。
  **準確性不打折（Chou 明令）**：速度只從少做白工來。
  稀疏第一遍門檻刻意放寬防漏抓；最終判定一律加密驗證、
  門檻同 WMP 版（可用畫面至少一半對上、跨度至少 45%、
  平均雜湊距離夠近、弱證據不參與、疑似不預選）；
  稀疏可用畫面太少（太暗/全平）自動升級加密抽樣，
  不直接判不重複；驗證階段用對齊時間點精確抽幀。
  驗收：同一組合成變體（重壓縮/改解析度/黑邊/長含短/變速/
  不同影片）判定與 WMP 版一致，且以合成＋真實資料夾
  實測數字證明數量級加速。
  **比對舊紀錄（Chou 2026-12-25 要求）**：新檔要能跟指紋歷史
  （含已刪除的舊影片）比對，舊檔不在也要能確認重複。做法：
  掃描當下把完整加密指紋＋小聯絡表預覽圖存進歷史紀錄
  （稀疏第一遍只是找候選，背景補齊加密指紋；未補齊的
  紀錄標示為稀疏紀錄、判定上限為疑似，不假裝確認）；
  比對舊紀錄時用存下的完整指紋跑相同判定門檻，
  結果分確認／疑似／無重複，顯示舊檔資訊（檔名、路徑、
  大小、解析度、掃描時間）與預覽圖對照，永不自動刪除。
  **比對範圍（去重最大選項，二選一）**：
  ①只做當下——只比這次選的檔案彼此，不讀也不寫指紋歷史，
  「比對舊紀錄」不可用；
  ②生涯去重（預設）——存完整指紋＋預覽，每次掃描跟全部
  歷史（含已刪除舊檔）比對。切換模式不刪歷史紀錄；
  去重頁顯示目前模式。設定鍵預留 `dedupScope`
  （`session` / `lifetime`，預設 `lifetime`），
  第 3 期實作時在去重頁與設定頁接線。
- **第3期 去黑邊轉直立（WMP 原樣搬）**：`features/crop/`，
  左右黑邊偵測與裁切輸出，編碼改 ffmpeg 硬體編碼優先
  （NVENC→QSV→AMF→libx264）。
- **第4期 打磨發布**：截圖自檢、文件、正式 0.1.0。
