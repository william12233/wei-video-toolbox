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
   core/settings/   AppPaths（可攜/安裝資料位置）+ JSON 設定 + 備份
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

## 各期狀態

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
- **第3期 去重（已完成）**：`features/dedup/`
  （`dedup_logic` 指紋/取樣計畫、`dedup_match` 判定/分組/分桶、
  `dedup_history` 二進位紀錄、`dedup_scanner` ffmpeg 抽幀、
  `dedup_service` 掃描/比對流程、`dedup_page` 介面）。
  演算法行為同 WMP 版：128-bit dHash＋48-bit 顏色雜湊、
  弱證據畫面（太暗/太亮/全平）不參與、快速檔案雜湊抓完全
  相同、長含短標示短版檔名/起始偏移/多出長度、變速辨識、
  只共享片頭不判重複、忽略清單、無法完整檢查清單。
  **準確性不打折（Chou 明令）**：最終判定門檻與 WMP 版相同
  （短版可用畫面至少一半對上、跨度至少 45%、平均雜湊距離
  ≤18、對齊驗證門檻同 WMP）；稀疏第一遍（≤16 點，絕對時間
  網格）只找候選、門檻放寬，候選一律加密驗證；稀疏可用
  畫面太少自動升級加密，不直接判不重複。小批掃描（≤48 支）
  直接加密抽樣，避免長含短的偏移沒對上稀疏網格而漏抓；
  大批掃描稀疏找候選＋加密驗證，候選由 8×16-bit 雜湊分桶
  產生（不做 O(n²) 全配對）。抽幀走 ffmpeg input seek＋
  `-copyts` 記錄實際幀時間戳、原始 RGB 小圖直接算雜湊
  （不經 JPEG），平行 worker 預設依核心數 4–8（設定可調），
  路徑+大小+修改時間快取沿用指紋。
  **比對範圍（設定→重複檢查第一項）**：只做當下（只比這次
  選的、不讀不寫歷史、比對舊紀錄明講不可用）／生涯去重
  （預設，存完整指紋＋聯絡表預覽、每次跟全部歷史含已刪
  比對）；切換不刪歷史，清除全部歷史獨立按鈕需確認，
  去重頁頂部顯示目前模式。子選項：存預覽圖開關、worker 數、
  歷史上限（支數/容量，超過刪最舊、本次掃描不刪）。
  **紀錄格式**：`dedup_history.bin` 二進位（magic+版本+
  SHA-256 檢查碼，每取樣 27 bytes，90 點完整紀錄約 2.6 KB；
  預覽圖另存 `dedup_previews/` 每支 6 張代表幀），位置跟隨
  可攜/AppData 規則；損壞時備份 `.bak` 並明講，不默默當
  沒紀錄。WMP 舊指紋已由 Chou 裁決清掉，不做匯入。
  **比對舊紀錄**：獨立入口只跟歷史比（含已刪除舊檔），
  結果分確認/疑似/無重複，顯示舊檔名/原路徑/已刪或還在/
  大小/時長/解析度/首次與最後見到/偏移與多出長度，舊聯絡
  表與新檔代表幀並排；掃描後背景補齊完整加密指紋，未補齊
  標「稀疏紀錄」判定上限疑似；永不自動刪新檔。
  **刪除安全**：永不自動刪除；建議刪除只預選已確認且非
  建議保留者，短版畫質明顯較好不預選、疑似永不預選；
  確認對話框列檔名與總大小並明講永久刪除（不進資源回收
  筒，同 WMP 舊行為）；點檔案用內建 libmpv 預覽驗證。
  合成變體（重壓縮/改解析度/黑邊/長含短/變速/不同影片/
  只共享片頭）判定、歷史比對（刪舊檔後確認）、只做當下
  不寫紀錄都在 `test/dedup_crop_integration_test.dart`，
  Windows CI 以固定引擎跑。
- **第3期 去黑邊轉直立（已完成）**：`features/crop/`。
  WMP 原樣行為：13 時間點量測左右純黑邊、一致性/平衡/比例
  判斷自動勾選、需確認清單、預覽滑桿手動調左右邊界；
  輸出 H.264+AAC MP4「_直立」到來源旁「裁切結果」資料夾、
  衝突加序號、原始檔不動、不掃輸出資料夾；字幕軌不保留
  並明講。編碼 ffmpeg 硬體優先 NVENC→QSV→AMF→libx264，
  啟動失敗（進度 <5%）自動退回並顯示實際編碼器，走工作
  佇列逐支進度可取消，失敗標原因不留半成品。不擴充上下
  黑邊。
- **第4期 打磨（已完成，未發布）**：UI 截圖自檢進 CI
  （`test/ui_self_check_test.dart`，五工具＋設定＋授權＋
  更新彈窗＋佇列，斷言同心圓角/右緣對齊/「?」貼齊/無
  tooltip 無勾無膠囊/對比度/密度，截圖作 CI artifact）；
  設定備份匯出/匯入（白名單、壞檔不套用，
  `core/settings/settings_backup.dart`）；關於頁診斷摺疊；
  靜默 catch 全查＋`tool/check_silent_catch.py` 擋 CI；
  去重/去黑邊結果清單 sliver 虛擬化；授權頁補齊直接依賴、
  引擎授權檔隨包出貨；build.yml 與 ci.yml 測試清單一致、
  版本格式與通道驗證、installer 版本資訊與靜默更新重啟。
  CHANGELOG 0.1.0 條列已備。**尚未發布**：等 Chou 開口
  打包，真機驗收（五功能手感、覆蓋更新、安裝器）未做。
