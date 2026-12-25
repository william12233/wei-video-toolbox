# Wei Video Toolbox (WVT)

純 Windows 多功能影片工具箱。Flutter 桌面應用，與
[WMP](https://github.com/william12233/wei-modern-player) 同一套
UI 風格、國際化與覆蓋更新流程。

## 功能

| 工具 | 狀態 |
|---|---|
| 封裝無損轉換（mkv→mp4 等，裝不下的軌道先列出讓你選捨棄/轉換） | ✅ |
| MKV 軌道編輯（字幕封裝、增刪軌道、語言/標題/預設/強制旗標） | ✅ |
| 無損剪輯（LosslessCut 式） | ✅ |
| 重複影片檢查（指紋比對、生涯/當下兩種範圍、比對舊紀錄） | ✅ |
| 去黑邊轉直立（左右黑邊偵測、硬體編碼優先） | ✅ |

共用底座：ffprobe 探測、工作佇列（批次、進度、取消）、
暫存檔驗證後原子改名、永不覆蓋原始檔、拖放檔案/資料夾、
繁體中文＋英文介面。

## 引擎

- **FFmpeg 9.1**（gyan.dev essentials build，GPLv3，含 libx264）：
  封裝轉換、探測、抽幀、編碼。
- **MKVToolNix 104.0**（GPL-2.0）：mkvmerge 封裝、
  mkvpropedit 原地改標籤。
- **libmpv**（media_kit，第 2 期起）：預覽播放。

引擎版本與 SHA-256 固定在 `tool/engines.json`，CI 下載時
驗證雜湊（fail-closed），打包進程式目錄 `engines/`。

## 更新

雙通道：正式版（stable）與預覽版（preview，還沒確認的版本），
同一身分可互相覆蓋更新，設定裡選擇通道。應用內更新下載後
以 SHA-256 驗證，不過不安裝。安裝版與可攜版都提供；
可攜版資料放在程式旁邊。

## 開發

```bash
flutter pub get
flutter analyze
flutter test
python3 tool/check_l10n.py   # 硬編碼顯示文字檢查
python3 tool/gen_l10n.py     # ARB 改完重新產生字串表
```

模組地圖見 `docs/architecture.md`，發布流程見
`docs/release-and-update.md`。

## 授權

GPL-3.0-or-later，見 [LICENSE](LICENSE)。內含引擎授權見
應用內「設定 → 關於 → 授權」。
