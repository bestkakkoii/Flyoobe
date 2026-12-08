# 0.2.0 原始碼更新紀錄

日期：**2026-12-09，Asia/Taipei**。

| 項目 | 狀態 |
| --- | --- |
| 目前原始碼版本 | `0.2.0`，組件名稱 `flyoobe_upgrade.exe` |
| 已發布 fork 版本 | [`xeon-v0.1.1`](https://github.com/bestkakkoii/Flyoobe/releases/tag/xeon-v0.1.1)，仍保留舊 Xeon 型號限制 |
| 0.2.0 可下載執行檔 | **尚未發布** |
| 完整說明 | [使用、建置與還原方式](README.md) · [驗證紀錄](verification.md) |

## 修正更換硬體後遭拒絕的原因

舊程式明確限定 `Xeon E5-2680 v4`，因此會拒絕回報中的 i5-9400F。新版改為量測原生 amd64 架構、SSE4.2、POPCNT、實體／邏輯核心與記憶體，再由 Windows Setup 檢查實際相容性。Intel Core、Xeon、AMD 處理器共用能力判斷流程；指令不足、架構不符與偵測失敗都會提供可追查原因。

## 固定目標與安裝保護

目標為 **Windows 11 26H2 專業工作站版**（`ProfessionalWorkstation`、組建系列 `26300`）。目前已符合目標時，程式處理設定並回傳 `already_current`，不重新安裝。

系統預設 UI 語言由已安裝 Windows 的 DISM `/Online /Get-Intl` 量測，支援 `zh-CN`、`zh-TW`、`en-US`、`en-GB` 四種官方媒體對應。下載必須符合微軟官方 SHA256；映像檢查使用已驗證媒體自己的 DISM，並讀取實際離線 SOFTWARE 登錄 hive，確認版本、工作站版、架構及預設語言。Windows 10 的舊版映像引擎不再負責檢查新 Windows 11 映像。

先執行標準 Windows Setup 相容性掃描。只有 `0xC1900200` 系統需求限制才會啟用可還原的兼容檢查設定並重新掃描；只有 `0xC1900210` 才能開始保留應用程式的升級。應用程式、驅動、空間、語言與遷移阻擋仍會停止流程。

工作站版選擇金鑰只從已驗證官方 ISO 的 `product.ini` 讀取，用於選定安裝版本。程式不提供 Windows 授權、不繞過啟用，也不將選版成功當成授權成立。

## 錯誤可追查與可還原設定

新增一致的執行結果與階段記錄：保留原始例外、內層原因、PowerShell 原始位置與堆疊、HRESULT／原生退出碼、子程序輸出及 Setup 診斷。清理或診斷寫入失敗會保留為獨立問題；寫入主記錄失敗時保留原始原因並嘗試備援記錄。介面依結果檔及退出碼判定狀態，成功訊息不再取決於最後一行進度文字。

標準輸出與錯誤輸出以固定緩衝串流至磁碟。工作程序本身也持有執行鎖，直接呼叫腳本不能繞過並行保護。Windows 自動關機／重新啟動不會被介面關閉事件阻止。下載只對辨識為暫時性的網路或截斷回應失敗進行有界重試。

設定以原始使用者 SID 為目標，跨 UAC、其他管理員帳號及 SYSTEM 安裝 hook 仍指向原使用者。每筆登錄修改先保存原值與型別，再寫入及讀回；還原保留其他程式後來變更的值並回報衝突。Setup 完成與回復 hook 及手動 `-RestoreSettings` 共用此機制。

一般使用預設共八項：廣告識別碼、必要層級診斷資料、診斷資料個人化提示、Windows 提示、三項設定建議訂閱，以及僅低資源硬體套用的視窗縮放動畫調整。完整條件與登錄對應集中於 [README](README.md#default-preferences-and-hardware-adaptation)。此設定方案不改動既有電源、分頁檔、安全性、更新、服務與應用程式設定；本次沒有量測或宣稱效能提升。

## 上游與建置

2026-12-09 查核時，上游 main 為 `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`，已在 fork 起始提交 `df920bc5c73b9553c6f90df5d6354fb9d96bf1a8` 的祖先中。Fido master 仍為 `266084e3765ab8bf96767bd55c51b0ee70934551`，保留原始檔與授權。原始碼目錄沿用 `xeon_upgrade`。

執行環境維持既有 .NET Framework 4.8／WinForms 與 Windows PowerShell 5.1。建置端使用最新符合 `global.json` 條件的已安裝 SDK，允許較新預覽版；每次建置記錄實際解析版本與完整輸出。程式不要求自動安裝或升級大型 SDK/runtime。

## 本次實際驗證範圍

既有 Linux PowerShell 7.7、PSScriptAnalyzer 1.25 與 Roslyn 5.9 可執行的檢查已完成：官方 net48 參考組件的嚴格語意編譯為零警告／錯誤，並產生含資源的驗證 PE。硬體、工作程序、媒體解析、狀態／還原及介面結果協定的 fixture 檢查與實際計數集中於 [verification.md](verification.md)。微軟公開頁面的四語系 26H2 SHA256 查詢也已通過。

**本次未執行 Windows GUI／UAC、Windows PowerShell 5.1、完整 MSBuild、真實 ISO 下載／掛載／安裝器掃描、OS 升級、重新啟動或帳號保留實測。** 不使用 VM；歷史版本的 Windows 測試不當成本次證據。驗證 PE 不是已發布安裝檔。

Flyoobe 保留 MIT 授權；Fido 保留 GPL-3.0-or-later、完整原始碼及上游聲明。沒有重新散布 Windows ISO、私人產品金鑰或 Windows 授權。
