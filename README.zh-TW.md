# 一鍵升級

[English](README.md) · [繁體中文](README.zh-TW.md) · [简体中文](README.zh-CN.md)

**一個檔案、按一下，就從 Windows 10 升級到 Windows 11。** 檔案、程式和帳戶都會保留。Windows 直接從微軟下載，使用前會先核對。

**[下載 onestep_upgrade.exe](https://github.com/bestkakkoii/Flyoobe/releases/latest/download/onestep_upgrade.exe)** · 免費、開放原始碼

![一鍵升級的開始畫面](docs/images/start_zh-TW.png)

## 使用方法

1. 儲存工作，並備份重要檔案。
2. 接上電源，開啟 `onestep_upgrade.exe`。Windows 詢問時按**是**。
3. 選擇語言，按**升級到 Windows 11**。

程式會下載約 9 GB 並安裝 Windows 11，需要一到數小時，電腦會自動重新開機數次。登入後，程式會告訴您已經完成。之後 10 天內，都可以在**設定 > 系統 > 復原 > 返回**回到 Windows 10。

**Windows 出現藍色警告？** 這個檔案還沒有付費簽章，所以 Windows 不認得它。如果是從本頁下載的，請按**其他資訊**，再按**仍要執行**。智慧型應用程式控制可能會完全擋住它；請不要只為了本程式關閉這項保護。

## 需要什麼

- Windows 10 版本 2004 或更新版本（家用版、專業版或專業工作站版）。更舊的 Windows 10 請先安裝更新。
- 64 位元電腦、4 GB 記憶體、兩個處理器核心，C: 磁碟有 45 GB 可用空間。程式可以幫您清除 Windows 的暫存檔。
- 網路連線。

## 請先了解

- **啟用。** 程式安裝的是 *Windows 11 專業工作站版*。沒有這個版本的授權時，Windows 會顯示「尚未啟用」。您可以在**更多選項**中改為保留目前的版本。本程式不含任何授權，也不會繞過啟用。
- **較舊的電腦。** 如果電腦不符合微軟對 Windows 11 的要求，程式會在開始前告訴您。升級仍可能成功，但微軟不提供支援，也可能不提供更新。
- **語言。** 支援微軟為 Windows 11 提供的全部 38 種語言。與目前不同的語言會在升級後加入。
- **讓 Windows 11 更輕快。** 一個開關就能停止背景程式、Edge 預先載入和 Windows 內的廣告。每一項都會說明改了什麼、代價是什麼，按一下即可全部還原。在 Windows 11 上開啟本程式，也能只使用這部分。Defender、防火牆、更新和還原點都保持開啟。

## 如果停止了

視窗會用一句話說明發生什麼事，以及接下來該怎麼做。**技術細節**有完整紀錄，可以交給協助您的人；其中的連結、金鑰和密碼已經移除。

## 來源與授權

本專案是 [builtbybel/Flyoobe](https://github.com/builtbybel/Flyoobe) 的分支，不是它的官方版本。感謝原作者的成果（[上游說明](docs/upstream_readme.md)）。採用 [MIT 授權](LICENSE)，並依 [GPL](xeon_upgrade/vendor/fido_license.txt) 內含 [Fido](https://github.com/pbatard/Fido)。Windows 是微軟的商標；本程式並非由微軟提供。

開發者請看：[運作方式與建置](xeon_upgrade/README.md)（英文）。
