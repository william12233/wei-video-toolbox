# 打包與應用內更新

## 通道（雙通道，同身分覆蓋更新）

| 通道 | Tag | GitHub Release | 誰會收到 |
|---|---|---|---|
| 正式版 stable | `vX.Y.Z` | formal release | 所有人 |
| 預覽版 preview | `vX.Y.Z-preview.N` | prerelease | 設定裡選「正式＋預覽」的人 |

預覽版是還沒確認的版本，可能有問題；使用者在
設定 → 更新 → 更新通道自己選要不要收。兩通道同一身分
（同一 AppId、同一 exe 名、同一資料目錄），可以互相覆蓋更新，
設定與資料保留。更新檢查以發布時間排序：同核心版本時，
後發布的（不論正式或預覽）比先發布的新；選了「正式＋預覽」
的人在正式版之後仍會收到同核心的新預覽版。

## 覆蓋更新的鐵則

1. **Inno Setup AppId 永不更改**：
   `{60056F73-47FF-41B2-8135-0F94991F46CC}`（與 WMP 不同）。
2. **exe 名 `WVT.exe`、安裝目錄名 `Wei Video Toolbox` 永不更改。**
3. **資料位置固定**：可攜版靠程式旁 `portable.txt` 標記分辨，
   資料放程式旁 `data/`；安裝版資料放
   `%APPDATA%/Wei Video Toolbox`。可攜版更新覆蓋程式檔案時
   保留 `data/` 與 `portable.txt`。
4. **版本單調遞增**：build number 用 CI run number。

## 打包產物

- 安裝版：`WVT-<version>-setup.exe`（Inno Setup，原地升級）。
- 可攜版：`WVT-<version>-windows-portable.zip`（含 `portable.txt`）。
- `SHA256SUMS.txt`：上述產物的雜湊，應用內更新下載後驗證，
  不過就不安裝。

引擎（ffmpeg/ffprobe、MKVToolNix）由 CI 依 `tool/engines.json`
下載固定版本並驗證 SHA-256（fail-closed），打包進程式目錄
`engines/`。引擎二進位不進 git。

## 發布流程（Chou 開口才打包）

1. 先在 `CHANGELOG.md` 最上面加該版段落，標題與版本完全一致
   （`## 0.1.0` / `## 0.1.0-preview.1`），下面條列改了什麼。
   CI 擷取該段當 Release 說明，缺段或沒條列就擋下打包。
2. 推 tag（或手動 dispatch Build & Release 選通道與版本）：

```bash
git tag v0.1.0-preview.1 && git push origin v0.1.0-preview.1
git tag v0.1.0 && git push origin v0.1.0
```

3. CI 跑 analyze + 全部單元測試 + UI 截圖自檢 + l10n/靜默
   catch 檢查 + 合成媒體整合測試（與 ci.yml 同清單），
   Windows 編譯、抓引擎、做安裝版與可攜版、上傳 Release。
   版本字串先驗證格式（`X.Y.Z` 或 `X.Y.Z-preview.N`），
   通道與版號不一致直接擋下。

## 更新檢查

- 開程式自動靜默檢查（工作進行中不打擾）：有新版才跳彈窗
  （版本 + 預覽標記 + 可滾動條列 + 下載進度），沒新版不吵。
- 手動檢查：設定 → 更新 → 檢查更新。
- 下載前一定要使用者確認，永不自動下載；SHA-256 驗證不過
  就取消安裝。安裝版以靜默模式原地升級，安裝程式會關閉
  執行中的 WVT（CloseApplications），裝完自動重新開啟；
  可攜版等程式關閉後覆蓋檔案並自動重啟（保留 `data/`
  與 `portable.txt`）。
- Windows 程式碼簽章憑證不買（同 WMP 決定），SmartScreen 會
  警告不明發行者，不影響覆蓋更新。
