# 2026-12-13 中英混打第二輪檢查

「幫我 review 一下」的問題出在聲調鍵。打到 review 時畫面已正確，下一個音節的空白鍵卻讓組字器把 w 拆給「踢」。這次保留原始按鍵與多個分界，讓字典和讀音分數一起決定哪一段是中文。[設計與參考來源](mixed-input.md)說明唯音與華碩公開的操作方式，以及這裡採用的設計。沒有新增或訓練模型。

## 比較條件

前版為[第一輪](mixed-examples.md)的自動混打開啟版，並非關閉混打。前後版都在 GPU 主機以 ONNX Runtime 及 App 設定重播，使用各版在同一台 Mac 的英文字典查詢結果。前版獨立 CLI 在建立組字器時接上查詞回呼，這輪 CLI 使用新增的 `--english-words`。每行清空前文與學習，按鍵間不手動切換語言或選字，最後按一次 Enter。保留大小寫、空格和數字，比較整段送出的文字。用 `tools/zt eval stats` 的 raw 模式成對比較。所有例句都由開發者人工編寫，沒有收集使用者文字。

| 組別 | 前版全對 | 本輪全對 | 改對 | 改錯 |
|---|---:|---:|---:|---:|
| 原 32 句 | 26 | 32 | 6 | 0 |
| 擴充 32 句 | 15 | 32 | 17 | 0 |
| 中文緊接英文等 24 句 | 15 | 24 | 9 | 0 |

擴充組第一次將「等等」誤寫成兩個 ㄉㄣˇ，已訂正為兩個 ㄉㄥˇ 後重跑兩版。最後 24 句在初次檢查時為 21 句全對，3 個失敗例都和字典沒有完整命中的英文片段有關。後續以另一批合成詞測試通用的聲母和音節分界，並用這 24 句回查。以上 88 句皆視為開發案例。多數句型重複，不能用這組數字估計實際使用的準確率。

程式固定後另用 tracking.txt 的 16 句追蹤，前版 11/16，這版 16/16，改對 5 句，改錯 0 句。沒有用這組追蹤句調整分界。這是小型人工樣本，可能和開發句共用詞彙與句型。

## 純中文對照

口語、聊天與維基開發集每組 400 段（sample_runs，seed 7，每字一個讀音）。完整標調、一聲按空白。另取這些段落出現的 871 個不同讀音逐一測試。開啟與關閉混打時，1,200 段及 871 個單音節輸出完全相同，沒有多出英文字母。這項比較檢查既有輸出是否改變，沒有表示每個中文字都正確。

相對主線的快速比對共 12,572 行，12 行不同。與本輪之前的短輸入修正比對報告逐位元相同，均在善解使用者回報集，9 行是前 16 個候選、2 行是選字清單、1 行是插入空白。最後為相容 Rust 版本改寫一個 match 分支後，再跑 default 與 app，共 898 行無差異，並重播表中 104 句。一般 CLI 比對預設沒有開啟英文查詞。

## 逐鍵行為

- 大寫開頭的專名逐鍵保留原文。整段尚未送出時，↓ 可以選回英文、注音或可轉成的中文，游標移回句中也可以改。保留前後手選詞。
- 小寫且為合法單音節的按鍵仍優先解讀成注音。明確的後續讀音可改變判斷。「ai好用嗎」和單獨的 `ai` 因此可有不同結果。
- 英文與注音的分界以字典命中及既有詞庫分數排序。若拼字未收錄，須有明確聲調和含聲母的多鍵合法音節，才考慮較弱的分界。網址、電子郵件和路徑內的數字保留原文。這些結構後面如果直接接中文仍可能有歧義。
- 只有前一段未確認，鍵序不合單音節且被改寫，後面又有足夠長的完整英文詞，才回頭重新解讀空白，例如 `npm install`。不會回溯已送出的文字。
- 關閉自動辨識英文時不使用英文查詞或專名。實機聊天、組字延遲、誤觸及省略一聲的影響仍需分開測量。

## 重播方式

[例句目錄](../../ml/eval-sets/mixed-input/)每行放預期文字、直線與美式鍵盤按鍵。dev.txt 前後各 32 句，check.txt 24 句。Mac 只準備測試輸入與查詞結果。以 dev.txt 為例，在版本庫根目錄執行以下指令。

```sh
mkdir -p .cache
swiftc platforms/macos/Sources/ZhuyinEngine/EnglishWords.swift \
  platforms/macos/scripts/mixed-fixtures.swift -o .cache/mixed-fixtures
.cache/mixed-fixtures ml/eval-sets/mixed-input/dev.txt .cache/mixed-dev
```

僅將產生的測試檔帶到 GPU 主機。在該處的評測工作目錄建置 CLI，重播並比對。不同 macOS 版本的系統字典可能有差異。測試不需要完整拷貝系統字典。

```sh
tools/zt build cli
engine/target/release/zhuyin-cli --models data/build \
  --english-words .cache/mixed-dev/words.txt --batch \
  < .cache/mixed-dev/keys.txt > .cache/mixed-dev/actual.txt
diff -u .cache/mixed-dev/expected.txt .cache/mixed-dev/actual.txt
```

## 第一組開發句

| 預期 | 按鍵 | 前版 | 本輪 |
|---|---|---|---|
| 我用Discord傳給你 | `ji3m/4Discordtj06eo3su3` | 我用Discord傳給你 | 我用Discord傳給你 |
| 你有看email嗎 | `su3u.3d04emaila87` | 你有看email嗎 | 你有看email嗎 |
| 今天要開meeting | `rup wu0 ul4d9 meeting` | 今天要開meeting | 今天要開meeting |
| 我在用ChatGPT | `ji3y94m/4ChatGPT` | 我在用ChatGPT | 我在用ChatGPT |
| 幫我review一下 | `1; ji3reviewu vu84` | 幫我revie踢下 | 幫我review一下 |
| 你有GitHub嗎 | `su3u.3GitHuba87` | 你有GitHub嗎 | 你有GitHub嗎 |
| 這個api你看過嗎 | `5k4ek7apisu3d04eji4a87` | 這個api你看過嗎 | 這個api你看過嗎 |
| AI好用嗎 | `AIcl3m/4a87` | AI好用嗎 | AI好用嗎 |
| ai好用嗎 | `aicl3m/4a87` | 摸好用嗎 | ai好用嗎 |
| 跟他說hello world | `ep w8 gji hello world` | 跟他說hello world | 跟他說hello world |
| 我用iPhone拍的 | `ji3m/4iPhoneq9 2k7` | 我用iPhone拍的 | 我用iPhone拍的 |
| 可以幫我debug嗎 | `dk3u31; ji3debuga87` | 可以幫我debug嗎 | 可以幫我debug嗎 |
| 我用Slack | `ji3m/4Slack` | 我用Slack | 我用Slack |
| 我用Notion | `ji3m/4Notion` | 我用Notion | 我用Notion |
| 我用Docker | `ji3m/4Docker` | 我用Docker | 我用Docker |
| 我用Kubernetes | `ji3m/4Kubernetes` | 我用K基斯ㄋ | 我用Kubernetes |
| 我用WiFi | `ji3m/4WiFi` | 我用WiFi | 我用WiFi |
| 我用TypeScript | `ji3m/4TypeScript` | 我用TypeScript | 我用TypeScript |
| 我用macOS | `ji3m/4macOS` | 我用macOS | 我用macOS |
| 我用Codex | `ji3m/4Codex` | 我用Codex | 我用Codex |
| 我用LINE | `ji3m/4LINE` | 我用LINE | 我用LINE |
| 我用Zoom | `ji3m/4Zoom` | 我用Zoom | 我用Zoom |
| 我用GPT4 | `ji3m/4GPT4` | 我用GPT | 我用GPT4 |
| 我用Python | `ji3m/4Python` | 我用Python | 我用Python |
| ok嗎 | `oka87` | ok嗎 | ok嗎 |
| hi你好 | `hisu3cl3` | hi你好 | hi你好 |
| go嗎 | `goa87` | 馬 | go嗎 |
| 幫我看PR | `1; ji3d04PR` | 幫我看PR | 幫我看PR |
| 幫我看bug | `1; ji3d04bug` | 幫我看bug | 幫我看bug |
| 幫我看log | `1; ji3d04log` | 幫我看ㄕㄟ | 幫我看log |
| 我想用open source | `ji3vu;3m/4open source` | 我想用open source | 我想用open source |
| 我想用dark mode | `ji3vu;3m/4dark mode` | 我想用dark mode | 我想用dark mode |

## 擴充開發句

| 預期 | 按鍵 | 前版 | 本輪 |
|---|---|---|---|
| 我等等call你 | `ji32/32/3callsu3` | 我等等call你 | 我等等call你 |
| 你用browser嗎 | `su3m/4browsera87` | 你用browser嗎 | 你用browser嗎 |
| 我用Safari | `ji3m/4Safari` | 我用Safari | 我用Safari |
| 今天要push嗎 | `rup wu0 ul4pusha87` | 今天要push嗎 | 今天要push嗎 |
| 你用Rust嗎 | `su3m/4Rusta87` | 你用Rust嗎 | 你用Rust嗎 |
| 可以merge了 | `dk3u3mergexk7` | 可以merge了 | 可以merge了 |
| 我用AirPods | `ji3m/4AirPods` | 我用AirPods | 我用AirPods |
| 你看過YouTube嗎 | `su3d04eji4YouTubea87` | 你看過YouTube嗎 | 你看過YouTube嗎 |
| 幫我check一下 | `1; ji3checku vu84` | 幫我check一下 | 幫我check一下 |
| 我用Figma | `ji3m/4Figma` | 我用Fㄇㄩㄛ | 我用Figma |
| 我用Obsidian | `ji3m/4Obsidian` | 我用Obsidian | 我用Obsidian |
| 我用PostgreSQL | `ji3m/4PostgreSQL` | 我用Post詩歌SQL | 我用PostgreSQL |
| 我用Zotero | `ji3m/4Zotero` | 我用Z假ㄐㄟ | 我用Zotero |
| 我用Xcode | `ji3m/4Xcode` | 我用X黑ㄍ | 我用Xcode |
| 看一下README | `d04u vu84README` | 看一下README | 看一下README |
| 可以deploy嗎 | `dk3u3deploya87` | 可以deploy嗎 | 可以deploy嗎 |
| 我用GPT-4 | `ji3m/4GPT-4` | 我用GPT二 | 我用GPT-4 |
| 我用Python3 | `ji3m/4Python3` | 我用Python | 我用Python3 |
| 我用USB2 | `ji3m/4USB2` | 我用USBㄉ | 我用USB2 |
| 我用IPv6 | `ji3m/4IPv6` | 我用IPㄒˊ | 我用IPv6 |
| 我用MacBook Pro | `ji3m/4MacBook Pro` | 我用MacB阿Prㄟ | 我用MacBook Pro |
| 我用VS Code | `ji3m/4VS Code` | 我用VSCㄍㄟ | 我用VS Code |
| 我用npm install | `ji3m/4npm install` | 我用孫install | 我用npm install |
| 我用localhost:3000 | `ji3m/4localhost:3000` | 我用localㄔㄟ:ㄢ | 我用localhost:3000 |
| 我用user_name | `ji3m/4user_name` | 我用user_name | 我用user_name |
| 我用dev@example.com | `ji3m/4dev@example.com` | 我用dev@example歐ㄏㄩㄟ | 我用dev@example.com |
| 我用https://example.org | `ji3m/4https://example.org` | 我用https:鞥羹貓溝ㄕㄟ | 我用https://example.org |
| 我用src/main.rs | `ji3m/4src/main.rs` | 我用坰摸搜ㄋ | 我用src/main.rs |
| 我用test.json | `ji3m/4test.json` | 我用testㄙㄨㄟ | 我用test.json |
| 我用foo_bar42 | `ji3m/4foo_bar42` | 我用黑_日ㄉ | 我用foo_bar42 |
| 我用wifi嗎 | `ji3m/4wifia87` | 我用wifi嗎 | 我用wifi嗎 |
| 好ok嗎 | `cl3oka87` | 好ok嗎 | 好ok嗎 |

## 追加開發句

| 預期 | 按鍵 | 前版 | 本輪 |
|---|---|---|---|
| 我用Blender做的 | `ji3m/4Blenderyji42k7` | 我用Blender做的 | 我用Blender做的 |
| 你有用Signal嗎 | `su3u.3m/4Signala87` | 你有用Signal嗎 | 你有用Signal嗎 |
| 今天要開Zoom嗎 | `rup wu0 ul4d9 Zooma87` | 今天要開Zoom嗎 | 今天要開Zoom嗎 |
| 這個issue你看過嗎 | `5k4ek7issuesu3d04eji4a87` | 這個issue你看過嗎 | 這個issue你看過嗎 |
| 幫我看一下config | `1; ji3d04u vu84config` | 幫我看一下黑絲ㄕㄛ | 幫我看一下config |
| 我用GitLab傳給你 | `ji3m/4GitLabtj06eo3su3` | 我用GitLab傳給你 | 我用GitLab傳給你 |
| 我要用Claude | `ji3ul4m/4Claude` | 我要用Claude | 我要用Claude |
| 我用Notion寫的 | `ji3m/4Notionvu,32k7` | 我用Notion寫的 | 我用Notion寫的 |
| 你有用LINE嗎 | `su3u.3m/4LINEa87` | 你有用LINEa啊 | 你有用LINE嗎 |
| 可以幫我download嗎 | `dk3u31; ji3downloada87` | 可以幫我download嗎 | 可以幫我download嗎 |
| 我想用Gemini | `ji3vu;3m/4Gemini` | 我想用Gemini | 我想用Gemini |
| 我用JavaScript寫的 | `ji3m/4JavaScriptvu,32k7` | 我用JavaScript寫的 | 我用JavaScript寫的 |
| 你看完PDF了嗎 | `su3d04j06PDFxk7a87` | 你看完PDF了嗎 | 你看完PDF了嗎 |
| 可以幫我upload嗎 | `dk3u31; ji3uploada87` | 可以幫我upload嗎 | 可以幫我upload嗎 |
| 你用Teams嗎 | `su3m/4Teamsa87` | 你用Team嗎 | 你用Teams嗎 |
| 我用Dropbox傳給你 | `ji3m/4Dropboxtj06eo3su3` | 我用Drop勒傳給你 | 我用Dropbox傳給你 |
| 我用iPad看 | `ji3m/4iPadd04` | 我用iPad看 | 我用iPad看 |
| 是bug嗎 | `g4buga87` | 是bug嗎 | 是bug嗎 |
| 我用google docs | `ji3m/4google docs` | 我用google docㄋ | 我用google docs |
| 幫我看pull request | `1; ji3d04pull request` | 幫我看pull request | 幫我看pull request |
| 我用Python3寫的 | `ji3m/4Python3vu,32k7` | 我用Python寫的 | 我用Python3寫的 |
| 我用foo_bar測試 | `ji3m/4foo_barhk4g4` | 我用黑_測試 | 我用foo_bar測試 |
| 我用GitHub Actions | `ji3m/4GitHub Actions` | 我用GitHub Actionㄋ | 我用GitHub Actions |
| 這個repo可以嗎 | `5k4ek7repodk3u3a87` | 這個跟可以嗎 | 這個repo可以嗎 |

## 獨立追蹤句

| 預期 | 按鍵 | 前版 | 本輪 |
|---|---|---|---|
| 我在用Firefox | `ji3y94m/4Firefox` | 我在用Fireㄌㄟ | 我在用Firefox |
| 你用Chrome嗎 | `su3m/4Chromea87` | 你用Chrome嗎 | 你用Chrome嗎 |
| 你有看過Netflix嗎 | `su3u.3d04eji4Netflixa87` | 你有看過N吃了嗎 | 你有看過Netflix嗎 |
| 幫我看一下server | `1; ji3d04u vu84server` | 幫我看一下server | 幫我看一下server |
| 這個project你看過嗎 | `5k4ek7projectsu3d04eji4a87` | 這個project你看過嗎 | 這個project你看過嗎 |
| 我用Telegram傳給你 | `ji3m/4Telegramtj06eo3su3` | 我用Telegram傳給你 | 我用Telegram傳給你 |
| 我用Apple Watch | `ji3m/4Apple Watch` | 我用Apple Watch | 我用Apple Watch |
| 你有用過Linux嗎 | `su3u.3m/4eji4Linuxa87` | 你有用過Linux嗎 | 你有用過Linux嗎 |
| 幫我改一下code | `1; ji3e93u vu84code` | 幫我改一下code | 幫我改一下code |
| 這個file可以嗎 | `5k4ek7filedk3u3a87` | 這個file可以嗎 | 這個file可以嗎 |
| 我用Node.js | `ji3m/4Node.js` | 我用Nodeㄋㄨㄡ | 我用Node.js |
| 你有用過Excel嗎 | `su3u.3m/4eji4Excela87` | 你有用過Excel嗎 | 你有用過Excel嗎 |
| 我想用Android | `ji3vu;3m/4Android` | 我想用Android | 我想用Android |
| 我用USB-C | `ji3m/4USB-C` | 我用USBㄦC | 我用USB-C |
| 幫我看一下build log | `1; ji3d04u vu84build log` | 幫我看一下build 凹ㄕㄟ | 幫我看一下build log |
| 我用Google Drive | `ji3m/4Google Drive` | 我用Google Drive | 我用Google Drive |
