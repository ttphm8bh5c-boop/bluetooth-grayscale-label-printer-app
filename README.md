# 藍牙灰階標籤機應用

**繁體中文** | [English](README.en.md) | [🌐 專案介紹網頁（中／英）](https://ttphm8bh5c-boop.github.io/bluetooth-grayscale-label-printer-app/)

適用於支援 **300 dpi 與 16 階灰階（Protocol V4）** 之熱感相片／標籤印表機（目前驗證與支援機型：**NIIMBOT B1 Pro**、**NIIMBOT B21 Pro**）的純離線 iOS 照片列印 App。  
直接透過 Core Bluetooth 連線列印，無需登入帳號、無任何網路連線、不依賴官方雲端服務，所有照片裁切與抗摩爾紋運算皆在 iPhone 本機記憶體內完成。

---

## 免責聲明與商標說明（Disclaimer）

- 本專案為**獨立開源之非官方互通實作（Unofficial / Independent Interoperability Project）**，與精臣（NIIMBOT）官方無任何從屬、授權、贊助或合作關係。
- 文中提及之產品名稱與型號（如 NIIMBOT、B1 Pro、B21 Pro、T54 等）僅作為相容硬體識別之指示性描述（Nominative Fair Use），其商標權均歸原權利人所有。
- 本 App 不繞過原廠任何硬體加密或 DRM 保護，僅依公開社群協定文件透過標準藍牙 GATT 介面傳送使用者自行選取之影像點陣資料。
- 若用於翻拍螢幕影像（如一般臨床或教學紀錄留存），**本工具僅供影像整理與輔助列印，非醫療器材，不得作為臨床診斷依據**。

---

## 支援機型

| 機型 | Model ID | 解析度 | 狀態 |
| :--- | :--- | :--- | :--- |
| **NIIMBOT B1 Pro** | `4097` (`0x1001`) | 300 dpi（576 px） | 已實機驗證（含 `T54*80-100` 相片紙） |
| **NIIMBOT B21 Pro** | `785` (`0x0311`) | 300 dpi（576 px） | 依協定相容支援（共享 V4 + `0x8D` 16 灰階） |

> 一般 203 dpi 機型（如 B1 `4096`、B21 `768`）因通訊與畫質規格不同，連線時會明確提示並拒絕送印。

---

## 主要功能

- **純本機相簿挑選與構圖**：開啟即以 `PHPickerViewController` 單選一張，支援雙指縮放、單指拖曳裁切、90° 順時針旋轉，橫圖搭配直式相片紙會自動旋轉 90°。
- **自動消除螢幕摩爾紋（2D FFT Anti-Moiré）**：使用 Accelerate `vDSP_fft2d_zip` 方位角頻域陷波濾波，自動消除翻拍 CRT／LCD 螢幕產生的週期性掃描線與網格條紋，同時維持刻度與文字清晰。
- **原生 16 階灰階（`0x8D`）＆ 5 檔即時深淺調節**：預設採用 300 dpi 原生 16 階灰階列印，支援一鍵切換蛇行 Floyd-Steinberg 黑白抖色、反白，以及「最淺／較淺／標準／較深／最深」5 檔快速切換（搭配 2D FFT 亮度快取即時預覽）。
- **RFID 自動辨識紙張感應類型**：連線後自動讀取紙捲 RFID（`0x1A` → `0x1B`）並自動套用間隙紙（`1`）、黑標／相片定位紙（`2`）、連續紙（`3`）、穿孔紙（`4`）等設定，並內建 `T54*80-100` 相片紙上下留白對位補白。
- **macOS 桌面便條紙與照片模式（`MacApp/`）**：提供原生 SwiftUI 桌面版，支援「框線便條／橫線筆記／待辦清單／極簡純白」4 種 300 dpi 便條排版（含時間戳記與超出長度提醒），照片支援 Apple 相簿（`PhotosPicker`、`⇧⌘O`）、Finder 選圖、視窗拖放與剪貼簿貼圖（`⇧⌘V`）直印。
- **隱私保護**：零 `URLSession`、零追蹤分析 SDK、照片不落地儲存亦不寫入日誌；`UserDefaults` 僅記錄上次印表機 UUID 與紙張規格偏好。

---

## 自行編譯與安裝至 iPhone（Xcode）

1. 使用 Xcode 開啟 `B1ProPhotoPrinter.xcodeproj`。
2. 在 `Signing & Capabilities` 選擇你自己的 **Signing Team**，並將 Bundle Identifier 改為你專屬的識別碼（例如 `com.yourname.grayscalelabelprinter`）。
3. 連接你的 iPhone（開啟 **設定 > 隱私權與安全性 > 開發者模式**），選擇該裝置按下 **Run (`⌘R`)**。
4. 首次安裝若提示未受信任的開發者，請至 iPhone **設定 > 一般 > VPN 與裝置管理** 信任你的憑證。

### 命令列建置與單元測試

```bash
# iOS Simulator 執行單元測試（含協定封包、16 灰階 RLE 向量、2D FFT 去摩爾紋）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "B1ProPhotoPrinter.xcodeproj" \
  -scheme "B1ProPhotoPrinter" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  test

# 建置實機版（將 <YOUR_DEVICE_ID> 與 DEVELOPMENT_TEAM 改為你的裝置與 Team）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "B1ProPhotoPrinter.xcodeproj" \
  -scheme "B1ProPhotoPrinter" \
  -destination 'id=<YOUR_DEVICE_ID>' \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  -allowProvisioningUpdates \
  clean build

# 建置 macOS 桌面版（產出至 build/藍牙灰階照片標籤機.app）
bash MacApp/scripts/build_macos_app.sh
```

---

## 授權與開源致謝（MIT License）

本專案採用 [MIT License](LICENSE) 釋出。  
NIIMBOT Protocol V4 封包格式與 16 階灰階（`0x8D`）實作參考並致謝以下 MIT 授權開源專案：

- [`iscarelli/niimbot-web-bluetooth`](https://github.com/iscarelli/niimbot-web-bluetooth)（MIT License）
- [`MultiMote/niimbluelib`](https://github.com/MultiMote/niimbluelib)（MIT License）
