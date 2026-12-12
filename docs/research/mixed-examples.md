# 2026-12-13 中英混打逐鍵檢查

在 32 句手寫例句裡，開啟自動辨識後有 26 句完全符合預期（81.25%），關閉時有 3 句（9.38%）。23 句改對，沒有原本全對的句子被改錯。這組例句刻意涵蓋開發與聊天常用詞，其中多個詞已列在內建字典。結果只代表這 32 句，不能推估日常正確率。

另以口語、聊天、維基開發集各 400 段（sample_runs，seed 7，每字一個讀音）為純中文對照。逐音節打出聲調，一聲按空白。開關混打的 1,200 段輸出全部相同，開啟時沒有出現英文字母。這只檢查是否改變原有結果，未涵蓋省略聲調或打錯鍵。

## 如何重播

在 Mac 用 [EnglishWords.contains](../../platforms/macos/Sources/ZhuyinEngine/EnglishWords.swift) 查詢本表每段連續字母的所有子字串，以及全部兩鍵、三鍵英文字母組合。這台 Mac 有系統字典。只將查得到的子字串集合送到 GPU 主機。遠端在獨立建置的 CLI 建立 Composer 後，以 set_english_lookup 接上同一份查詢結果，比對有無回呼。一般版 CLI 沒有這個回呼。

採用 App 模型設定（ONNX Runtime），每行清空前文與學習，依序輸入標準鍵盤按鍵，空格為 Space，大寫字母為 Shift 加字母，最後按一次 Enter。比較送出的全文，保留大小寫、數字與空白。沒有按 Tab、切換語言或人工選字。這次沒有在 Discord 或 macOS 文字欄實機操作。

| 預期 | 按鍵 | 關閉 | 開啟 |
|---|---|---|---|
| 我用Discord傳給你 | `ji3m/4Discordtj06eo3su3` | 我用D波黑傳給你 | 我用Discord傳給你 |
| 你有看email嗎 | `su3u.3d04emaila87` | 你有看過貓嗎 | 你有看email嗎 |
| 今天要開meeting | `rup wu0 ul4d9 meeting` | 今天要開ㄕㄩㄛ | 今天要開meeting |
| 我在用ChatGPT | `ji3y94m/4ChatGPT` | 我在用C雌吃GPT | 我在用ChatGPT |
| 幫我review一下 | `1; ji3reviewu vu84` | 幫我脫下 | **幫我revie踢下** |
| 你有GitHub嗎 | `su3u.3GitHuba87` | 你有GㄔㄛH一嗎 | 你有GitHub嗎 |
| 這個api你看過嗎 | `5k4ek7apisu3d04eji4a87` | 這個摸你看過嗎 | 這個api你看過嗎 |
| AI好用嗎 | `AIcl3m/4a87` | AI好用嗎 | AI好用嗎 |
| ai好用嗎 | `aicl3m/4a87` | 摸好用嗎 | **摸好用嗎** |
| 跟他說hello world | `ep w8 gji hello world` | 跟他說雌假忒ㄎㄠ | 跟他說hello world |
| 我用iPhone拍的 | `ji3m/4iPhoneq9 2k7` | 我用喔P塞拍的 | 我用iPhone拍的 |
| 可以幫我debug嗎 | `dk3u31; ji3debuga87` | 可以幫我吸嗎 | 可以幫我debug嗎 |
| 我用Slack | `ji3m/4Slack` | 我用S貓ㄏㄜ | 我用Slack |
| 我用Notion | `ji3m/4Notion` | 我用N欸ㄙㄟ | 我用Notion |
| 我用Docker | `ji3m/4Docker` | 我用D黑ㄐㄜ | 我用Docker |
| 我用Kubernetes | `ji3m/4Kubernetes` | 我用K基斯ㄋ | **我用K基斯ㄋ** |
| 我用WiFi | `ji3m/4WiFi` | 我用W喔Fㄛ | 我用WiFi |
| 我用TypeScript | `ji3m/4TypeScript` | 我用T跟Sㄔㄣ | 我用TypeScript |
| 我用macOS | `ji3m/4macOS` | 我用曲OS | 我用macOS |
| 我用Codex | `ji3m/4Codex` | 我用Cㄌㄟ | 我用Codex |
| 我用LINE | `ji3m/4LINE` | 我用LINE | 我用LINE |
| 我用Zoom | `ji3m/4Zoom` | 我用Zㄩㄟ | 我用Zoom |
| 我用GPT4 | `ji3m/4GPT4` | 我用GPT | **我用GPT** |
| 我用Python | `ji3m/4Python` | 我用P吃ㄙㄟ | 我用Python |
| ok嗎 | `oka87` | 欸嗎 | ok嗎 |
| hi你好 | `hisu3cl3` | 你好 | hi你好 |
| go嗎 | `goa87` | 馬 | **馬** |
| 幫我看PR | `1; ji3d04PR` | 幫我看PR | 幫我看PR |
| 幫我看bug | `1; ji3d04bug` | 幫我看ㄕㄧ | 幫我看bug |
| 幫我看log | `1; ji3d04log` | 幫我看ㄕㄟ | **幫我看ㄕㄟ** |
| 我想用open source | `ji3vu;3m/4open source` | 我想用欸跟斯ㄍㄧㄟ | 我想用open source |
| 我想用dark mode | `ji3vu;3m/4dark mode` | 我想用麼ㄍㄩㄟ | 我想用dark mode |

## 逐鍵觀察與改進順序

1. 分界會吃掉英文尾字。打完 review 已顯示正確，但接著打「一」的 ㄧ 和一聲時，字典也認得 revie，組字器把 w 和 u 合成 ㄊㄧ。應保留兩條解讀，等後面的「下」一起判斷。直接禁止重新分界則會影響另一例，apis → apisㄧ → api你。
2. 顯示會跳動。Discord 前四鍵依次顯示 D、Dㄛ、Dㄋㄛ、Disc。應保留有可能延伸成英文的原始拼字，在候選列提供整段原文與注音解讀。現在對 api 按下方向鍵只看到 i，按退格得到 ap，按 Esc 則取消整段組字。
3. 短詞和未收錄的詞需要分開處理。ai 可以是 ㄇㄛ，應由上下文協助判斷。log 沒收進短詞表，Kubernetes 也查不到。GPT4 的 4 會被當成聲調。可加入使用者指定的英文專名，並另外評測含數字的詞。
