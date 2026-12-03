# 版本沿革

OwnVoice Meet 每一版改了什麼，寫給使用者看。格式參考 [Keep a Changelog](https://keepachangelog.com/zh-TW/1.1.0/)，版本號採[語意化版本](https://semver.org/lang/zh-TW/)。下載在 [GitHub Releases](https://github.com/Zaious/ownvoice-meet/releases)。

## [Unreleased]

- Live Translate（「聽」和「翻」兩種用法）改用 Gemini 4 Live Translate（gemini-4-live-translate）：價格和 3.5 一樣，第一句譯文從 3 秒以上縮短到 2 秒以內；繁體中文目標語言改成 zh-Hant（Gemini 4 的語言表沒有 zh-TW）。

- 「翻」新增「Apple 翻譯（Mac 裝置上，免費）」：用 macOS 內建的翻譯（需要 macOS 26 以上），免費、不需要 key、文字不送出去，每句幾乎立刻出中文，目標是中文（台灣）。比較舊的 macOS 會直接說明要更新，不會只顯示「沒有回應」；萬一翻譯卡住，20 秒後會重新啟動，不會讓之後的句子都停住。要先在「系統設定 → 一般 → 語言與地區 → 翻譯語言」下載英文和中文語言包；設定裡有「檢查 Apple 翻譯」和直接打開那一頁的按鈕。它一句一句翻、不看前文和術語表；回覆和摘要自動改用你有 key 的模型（Haiku → Gemini Flash-Lite → OpenAI Luna → 本機 Gemma 4）。
- 「翻」新增 Gemma 4 E4B 和 Gemma 4 12B：Google 的開放模型，透過 Ollama 在你的電腦上翻譯，免費、文字不送出去、不需要 key。設定裡按「檢查 Ollama」看有沒有裝好，「下載模型」一鍵下載（E4B 約 7 GB）。用的是 `gemma4:e4b` 這個名稱：以前只執行過 `ollama pull gemma4` 的話也要按一次下載，檔案大多已經在電腦上，很快。設定裡的 Ollama 下載連結也點得開了。小模型的台灣用語不如雲端模型，請先用錄音試。
- 「翻」也可以選「Gemini 3.5 Live Translate（直接聽聲音翻譯）」：「聽」照樣用你選的辨識出原文，Live Translate 同時聽同一段聲音，把中文填到對應的句子下面。它只吃聲音，所以回覆視窗、即時摘要和 Windows 即時輔助字幕改用 Gemini 3.5 Flash-Lite（同一把 Gemini key）。連不上時字幕自動改用 Flash-Lite；連線中斷的期間也是，連回來再接著用 Live Translate。哪一句沒等到 Live Translate 的中文，也改由 Flash-Lite 翻，不會留空。
- 新的語音辨識選項「Gemini 3.5 Live Translate（同步口譯）」：Google 的口譯模型一邊聽一邊直接出原文和中文（譯成 zh-TW 臺灣繁體），字幕不再經過「翻」選的模型。預覽版，約每小時 2.2 美元。台灣用語靠指示和你的術語表引導，偶爾可能出現大陸用語；回覆視窗和即時摘要仍用「翻」選的模型。
- 新的語音辨識選項「Gemini 3.5 Transcribe」：一句講完才出字（沒有灰字），約每小時 0.30 美元，大約是 Gemini Live 的一半。用同一把 Gemini API key，聽得懂 85 種以上語言與中英夾雜。上傳的聲音和辨識結果不會留在 Google 那邊。

- 修正：字幕裡有「佣金、划算、拮据、發霉、夸克」或姓涂這類台灣也在用的字時，整句可能被當成簡體再轉一次，反而改錯。現在要有兩個以上只在簡體出現的字（短句一個）才會轉。

## [0.5.0] - 2026-11-25

- 本機翻譯：「翻」可以選在電腦上翻譯（Qwen3 1.7B），免費、文字不送出去、不需要 key；和本機辨識一起選，就完全不用網路、不花錢。品質不如雲端模型。第一次要下載約 1.1 GB 的模型。

- 本機辨識：「聽」可以選在電腦上辨識，免費、聲音不送出去、不需要 key。英文用 NVIDIA Parakeet，中文、日文、韓文用 SenseVoice，自動偵測時中英夾雜也聽得懂。第一次要下載約 910 MB 的模型；沒有灰字，每句講完約 0.5–1 秒出字。

- 標出講者：每句字幕前面標「講者 1、講者 2…」，點一下可以改成名字，逐字稿和摘要跟著改。在電腦上用聲紋分辨，不送出聲音、不花錢；第一次勾選會下載約 31 MB 的模型（設定 → 收音與存檔）。

## [0.4.0] - 2026-11-23

- 不用 API key 也能翻譯：設定的「翻」選「ChatGPT 方案（gpt-6-luna，不用 API key）」，按 Continue with ChatGPT 登入。字幕翻譯、回覆、即時摘要和講稿「補對照」改用你的 ChatGPT 方案額度（Go、Plus、Pro、Business），不另外計費。
- 完全不用 key 的組合：Windows 11 即時輔助字幕（聽）加 ChatGPT 方案（翻）。
- 這是 OpenAI 官方的 Sign in with ChatGPT，目前還在預覽；只能做文字，語音辨識不行。用量和 ChatGPT、Codex 共用方案額度，設定裡的「管理用量」可以查看或設上限。
- 實測每句翻好約 2.3 秒（中位數），比用 API key 慢約 1 秒。
- 「清除所有 key」也會登出 ChatGPT。

## [0.3.2] - 2026-11-23

- 不只英文：別人說日文、韓文、德文、法文、西班牙文、越南文、泰文、印尼文也聽得懂，字幕照樣翻成中文，即時摘要也照樣做（設定的「別人說的語言」）。
- 回覆視窗和講稿「補對照」可以改成你要說的語言（設定的「我說的語言」，預設英文）；術語表改成「中文 = 這個語言」。
- 兩個語言設定都是下拉選單；以前手動填的代碼會保留。

## [0.3.1] - 2026-11-22

- 設定改了就自動儲存，關掉視窗也不會掉；「儲存」按鈕固定在視窗底部。之前按鈕夾在設定頁中間，沒按就關掉會全部不見。

## [0.3.0] - 2026-11-22

- Mac 版（測試中）：Intel 和 Apple 晶片都能用，macOS 11 以上，有 Apple 簽章與公證；用麥克風收音，收不到電腦播放的聲音。
- 即時摘要：「摘要」視窗列出到目前為止的重點，每幾分鐘更新一次；開啟存檔時一併存成 `summary.md`。
- 字幕：Gemini 把好幾句接成一行時，句子之間會補回空格。

## [0.2.3] - 2026-11-22

- 啟動 20 秒後問 GitHub 一次有沒有新版，有就在設定按鈕上提醒（可以在設定關掉）。

## [0.2.2] - 2026-11-22

- 安靜 3 分鐘自動暫停辨識、20 分鐘自動結束，忘了關也不會一直扣錢；兩個時間都可以調。

## [0.2.1] - 2026-11-21

- 修正：字幕每一行只顯示一小截。

## [0.2.0] - 2026-11-21

- 研討會會場也能用：麥克風收音（可選麥克風、調增益、6 秒麥克風檢查）。
- 錄音與逐字稿存在電腦上（預設不存）；分段，名稱可以照議程；網路太差時可以只錄音、不辨識。

## [0.1.3] - 2026-10-17

- 中文翻譯一律是台灣繁體。
- 英文字幕不再黏字。
- 設定的「聽」「翻」可以收合。

## [0.1.2] - 2026-10-17

- 回覆視窗跟著 app 一起打開，不要的人可以關掉。
- 新增「清除」按鈕；API key 貼錯欄會提醒。

## [0.1.1] - 2026-10-17

- 第一個公開版本：字幕與中文翻譯、回覆提詞（打中文、唸英文）、中英對照講稿。

[Unreleased]: https://github.com/Zaious/ownvoice-meet/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.5.0
[0.4.0]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.4.0
[0.3.2]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.3.2
[0.3.1]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.3.1
[0.3.0]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.3.0
[0.2.3]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.2.3
[0.2.2]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.2.2
[0.2.1]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.2.1
[0.2.0]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.2.0
[0.1.3]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.1.3
[0.1.2]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.1.2
[0.1.1]: https://github.com/Zaious/ownvoice-meet/releases/tag/v0.1.1
