# 參與 ZhuyinType 開發（給 AI 代理與貢獻者）

ZhuyinType 是開源的注音輸入法。

目錄依「會不會出貨」與語言分開，依賴只能單向：

```text
platforms/*  ──C 介面──▶  engine/  ◀──命令列行程──  ml/
platforms/*  ──讀取──▶  resources/assets.json  ◀──發布──  ml/
```

- `engine/` 是所有平台共用的輸入法引擎，以 Rust 寫成（`engine/crates/`）。App 經由 C 介面（`zhuyin-ffi`）使用它，評測工具經由 `zhuyin-cli`。原本的 Swift 引擎已移除（2026-10，第 5 階段），Rust 版和它的輸出逐位元相同（`engine/DESIGN.md`）。
- `platforms/` 是各作業系統的輸入法前端，macOS 使用原生介面，Linux／Windows 共用一個 GPUI 桌面程式（`platforms/desktop`）並各自接入 Fcitx5、IBus 與 TSF。前端只透過引擎的公開介面使用它。
- `ml/` 是研發：資料、訓練、評測，以及在 GPU 主機上執行這些工作。它不隨 App 出貨，只透過 `zhuyin-cli` 使用引擎。
- `resources/` 是兩邊之間的契約：資料與模型的版本、來源與授權、二進位格式。

請先讀這份文件，再讀你要修改的部分對應的文件。

## 目錄

| 路徑 | 內容 | 文件 |
|---|---|---|
| `engine/` | Rust workspace：`zhuyin-core`（引擎核心）、`zhuyin-models`（模型的判斷邏輯與 ONNX Runtime）、`zhuyin-ffi`（C 介面）、`zhuyin-cli`；`parity/` 是兩個建置之間的行為比對 | `engine/README.md`、`engine/DESIGN.md`、`docs/engine/ARCHITECTURE.md`、`docs/engine/MODEL.md` |
| `platforms/macos/` | InputMethodKit 輸入法、設定介面、Sparkle 更新、建置與發布腳本；`ZhuyinEngine` 是引擎的 Swift 包裝（Core ML 在這裡執行），`EngineBench` 是不含 App 的引擎路徑 | `docs/product/DESIGN.md` |
| `platforms/desktop/` | Linux／Windows 共用的 GPUI 程式 `zhuyintype`：設定、候選字視窗、設定嚮導與輸入法服務；Windows 的 TSF 文字服務（`crates/zt-tsf`）；建置腳本與 `.deb`／`.rpm`／Windows 安裝程式的打包。在雲端、CI 或 GPU 主機上建置（`platforms/desktop/scripts/remote.sh`） | `platforms/desktop/ARCHITECTURE.md`、`platforms/desktop/IPC.md`、`platforms/desktop/packaging/linux/README.md` |
| `platforms/linux/` | Fcitx5 與 IBus 的按鍵、焦點與文字送出介面 | `platforms/linux/README.md` 與驗證紀錄 |
| `ml/` | Python 專案（uv）：`src/zhuyintype_ml/` 底下是 `core`（共用核心）、`cli`（`zt` 指令）、`eval`（評測、ZhuyinBench）、`training`（每個模型一個流程）、`data`（資料版本、詞庫建置）、`remote`（GPU 主機） | `ml/README.md`、`ml/CONVENTIONS.md`、`docs/ml/EVALUATION.md` |
| `ml/eval-sets/` | 納入版本庫的評測集（善解 CC0、日常短句、延遲用句） | `ml/eval-sets/external/shanjie/README.md` |
| `resources/` | `assets.json`（資料與模型的固定版本）、`SOURCES.md`（來源與授權）、`formats/`（詞庫與語言模型的二進位格式） | `resources/SOURCES.md` |
| `tools/` | `zt` 啟動器、隱私檢查 | `tools/README.md` |
| `docs/` | `product/`（設計、文案）、`engine/`（架構、模型）、`ml/`（評測）、`research/`、`releases/`、`benchmarks/`、`ROADMAP.md` | `docs/README.md` |
| `data/` | 只在本機（gitignore）：`data/build/` 放下載或訓練產生的資料與模型 | |
| `references/` | 只在本機：供研究的其他輸入法。不得複製其中的程式碼（0c 為 AGPL-3.0） | `docs/research/README.md` |

## 指令（在版本庫根目錄執行）

所有工作都由 `tools/zt` 執行（`tools/zt help` 列出全部指令，說明見 [tools/README.md](tools/README.md)）。任何指令前加 `--remote`，就在 `.remote.env` 指定的 GPU 主機上執行同一個指令。

```sh
tools/zt setup                              # 檢查並準備這台機器（uv、Rust，Swift 與 Xcode 或 ONNX Runtime）
tools/zt data fetch                         # 下載資料與模型到 data/build（版本由 resources/assets.json 固定）
tools/zt build cli | app | install | pkg    # zhuyin-cli、dist/ZhuyinType.app、安裝到 ~/Library/Input Methods、pkg
tools/zt --remote --pull dist/desktop build desktop --package   # Linux 的 .deb／.rpm（在 GPU 主機上建置）
tools/zt check engine | app | python | lint | types | public | all
tools/zt --remote check desktop             # Linux／Windows 版的 cargo test 與 Fcitx 5、IBus 的實際打字測試
tools/zt --remote eval conversion --set dev           # 在 GPU 主機上評測（--config app 和 App 的設定相同）
tools/zt eval stats BEFORE.json AFTER.json            # 成對比較
tools/zt --remote bench run vX.Y.Z          # ZhuyinBench（CI 會在每次發布後執行）
tools/zt --remote train v3                  # 訓練流程（tools/zt train list）
tools/zt remote wait --timeout 540          # 等背景工作結束（不要自己寫 ssh／sleep 迴圈）；list 看主機上誰在跑
platforms/macos/scripts/release.sh            # 發布流程執行的內容（pkg、Sparkle zip、差分更新、appcast）
```

`make cli`、`make checks`、`make app`、`make install` 也可以用，它們會呼叫 `tools/zt`。所有程式的設計、審查與改造依 [docs/CODE_STANDARDS.md](docs/CODE_STANDARDS.md)；`ml/` 的程式與文件寫法見 [ml/CONVENTIONS.md](ml/CONVENTIONS.md)。

建置需要 Rust（rustup；`engine/rust-toolchain.toml` 固定版本）與完整的 Xcode（SwiftUI macro）；`build-app.sh` 先以 cargo 建置引擎，並自動把 `DEVELOPER_DIR` 切到 Xcode。

## 規則

- **開發預設在 Claude Code 雲端進行，使用者的 Mac 不編譯任何東西**（硬碟寫入量）：
  - 雲端工作階段（Ubuntu 24.04，4 核、16 GB 記憶體、30 GB 硬碟）啟動時由 `tools/cloud-setup.sh` 準備好函式庫、工具鏈與 git hooks。
  - 在雲端建置與測試：引擎（`engine/` 的 `cargo` 指令；真實資料先 `tools/zt data fetch engine`）、Linux 版（`platforms/desktop/scripts/build.sh linux --release --test`，在 Debian 13 映像中建置並跑 Fcitx 5 與 IBus 的打字測試，和 CI 的 `linux-tests` 相同；只改 Rust 時在 `platforms/desktop` 直接用 `cargo`）。不要用 `--native`：Ubuntu 24.04 的 Fcitx 5.1.7 太舊，addon 無法編譯。
  - 映像的套件來自 `deb.debian.org`，雲端環境的網路設定要允許這個網域；沒有允許時，這個測試留給 `desktop.yml`。
  - 由 GitHub Actions 執行：macOS 版（`macos.yml`，Swift 只能在 macOS 上編譯）、Windows 版與安裝檔（`desktop.yml`）。開 PR 就會跑；每次都附上建好的 App 與安裝檔，要試用時從該次執行的頁面下載。看不到 CI 結果前，不要說這兩個平台已經建置過。
  - 雲端連不到 GPU 主機，也不能推送標籤：評測與訓練留給能連到主機的工作階段，發布見下方「從雲端發布」。
  - 在 Mac 的工作階段中同樣不要執行 `cargo build`、`swift build` 或 `tools/zt build app`，除非使用者要求在這台 Mac 上試；改完推送，由 CI 建置。
- **評測與訓練在 GPU 主機上執行，不在開發用的 Mac 上執行**。Linux／Windows 版（`platforms/desktop`、`platforms/linux`）也只在雲端、GPU 主機或 CI 上建置。Mac 只做以下幾件事：
  - 使用者要求時建置 macOS 版；
  - 匯出、編譯 Core ML；
  - 量測延遲與能耗（`tools/zt eval latency`）；
  - 確認遠端結果和 Mac 一致的一次性檢查。
- **GPU 主機是共用的**，同時常有好幾件工作在跑：
  - 多個變體合成一次執行（一個 `eval sweep` 矩陣或一個腳本），不要一個變體各自執行一次，每次都要重新同步、準備環境；
  - 互不相干的部分同時跑（例如比較中的各個輸入法），總處理程序數控制在核心數以內；
  - 沒有人在等結果的長時間工作加 `--nice 10`，讓別人在等的檢查先跑；
  - 用 `tools/zt remote wait` 等工作結束，不要自己寫 ssh／sleep 迴圈；等待時先做別的事；
  - 系統本來就不支援的功能，只跑少量樣本並標明「不支援」，不要整組跑完得到 0；
  - `tools/zt remote list` 看主機負載與誰在跑。
- **用開發集做決定，測試集只用來追蹤**。採用任何改變前要有成對比較（`tools/zt eval stats`），並寫進 `docs/research/log.md`。試過但沒採用的想法也記在那裡，並寫進 `docs/engine/MODEL.md` §11。
- **文件與程式保持一致**。行為、預設值、檔案格式或數字改變時，在同一次修改中更新 `docs/`：
  - ARCHITECTURE 寫流程；
  - MODEL 寫方法與數字；
  - DESIGN 寫使用者看到的部分；
  - ROADMAP 寫進度。
- **發布**：
  1. 撰寫 `docs/releases/vX.Y.Z.md`，依 `docs/product/WRITING.md` 的「發布說明與對外文字」撰寫，並提交。
  2. 在要發布的分支上執行 `tools/release.sh X.Y.Z`：更新版本號（`Info.plist`、desktop workspace 與 `Cargo.lock`）、跑 Release 的檢查、開 PR、等 PR 的 CI 跑完。發布前要先給使用者確認時，就停在這裡。
  3. `tools/release.sh X.Y.Z --publish`：merge、等 main 的 CI、打標籤 `vX.Y.Z`。Release 使用 main 的 CI 建好的檔案簽章、發布、更新 `appcast.xml` 與 `desktop-update.json`、驗證發布的檔案，並啟動 ZhuyinBench。
  4. 不要手動打標籤或另外重建；任何一步失敗，修正或重跑失敗的 job 後，再執行同一個指令（`tools/README.md`「發布」）。
  5. **從雲端發布**（或沒有 checkout 時）：提交發布說明，執行 `tools/release.sh X.Y.Z --version` 提交版本號，推送並開 PR。PR 的 CI 通過、使用者同意後合併，再以 `publish.yml` 發布：`gh api repos/henry753951/ZhuyinType/actions/workflows/publish.yml/dispatches -f ref=main -f 'inputs[version]=X.Y.Z'`，或請使用者在 GitHub 的 Actions › Publish › Run workflow 輸入版本。它等 main 的 CI、打標籤並啟動 Release。
- **資料與模型不放進 git**。新版本用 `tools/zt data pack data-N` 與 `tools/zt data publish data-N` 打包、發布，再提交 `resources/assets.json`。
- **隱私**：
  - 追蹤的檔案中不放私人主機或金鑰（`.remote.env` 只在本機）；
  - 記錄中不出現使用者輸入的文字，App 的 bundle ID 只以 `.private` 記錄；
  - 安全輸入時暫停讀取前文與學習。
- **文字**：
  - 所有文件與介面文字都依照 `docs/product/WRITING.md`：台灣正體中文、語氣平實，不另外寫英文版本；
  - 發布說明與對外文字比照正式產品；
  - 提到其他輸入法時視為相關工作：說明對方的貢獻、註明出處、寫出比較的條件與限制，不寫成要打敗的對象。
- GPU 主機上的長時間工作用 `nohup`，記錄放在 `~/zhuyintype/logs/`。不要用模糊的名稱比對來終止程序。
- **提交與推送前的檢查不可略過**：`tools/zt setup` 會開啟 `tools/git-hooks`（`core.hooksPath`）。每次 commit 檢查暫存檔案的格式與 lint（`cargo fmt --check`、`ruff check`、`ruff format --check`、Swift 的 `swift-format lint` 規則、隱私檢查），每次 push 再加上 clippy（引擎與桌面版，有 `.remote.env` 時在 GPU 主機上編譯）、mypy 與 Python 測試，範圍是這次推送新增的變更（`tools/check-changes.sh`）。CI 擋下的格式或 lint 問題應該在本機就被擋下；hook 失敗時修正後再提交，不要用 `--no-verify` 跳過，除非使用者明確要求。新 checkout 或新 worktree 先跑一次 `tools/zt setup`。
- Python 用 uv、ruff 與 mypy，`tools/zt check all` 必須通過。Rust 在 `engine/` 執行 `cargo fmt --check`、`cargo clippy --all-targets -- -D warnings`、`cargo test`、`cargo deny check`，必須零警告。
- 引擎的改變用 `engine/parity/gate.sh` 和 main 的建置逐行比對（`engine/README.md`「比對」）：開發時每次修改跑快速比對（`--quick`，幾分鐘），合併前與合併 main 之後跑完整比對。不應改變行為的修改（重構、效能）必須 0 差異；有意改變行為的修改要說明差異的範圍，並附上評測。golden 摘要（`engine/parity/golden/digests.tsv`）記錄的是 Swift 引擎的結果，只在有意改變行為時重新記錄。比對在 GPU 主機上跑，優先於主機上其他工作，不加 `nice`；主機上另開一份 checkout 跑快速比對與 `cargo` 檢查，不和完整比對共用建置目錄。
- 提交訊息結尾附上工作階段要求的署名行；不要對 `main` 強制推送。
