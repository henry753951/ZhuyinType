# tools

`tools/zt` 是 ZhuyinType 所有開發工具的進入點：資料、建置、檢查、評測、訓練與 GPU 主機。

## 發布

```sh
tools/release.sh 0.7.3             # 版本號、檢查、開 PR、等 PR 的 CI 跑完，然後停下來等確認
tools/release.sh 0.7.3 --publish   # 已完成的步驟略過；merge、等 main 的 CI、打標籤、等 Release 發布並驗證
```

在要發布的分支上執行，`docs/releases/v0.7.3.md` 要先提交。每個步驟會先看是否已經做過，所以任何一步失敗時，修正（或重跑失敗的 CI job）後再執行同一個指令即可。

同一份程式只建置一次：

- main 上合併 commit 的 CI（`desktop.yml`、`macos.yml`）建置並檢查 Windows 安裝程式、Linux 套件與 macOS App，保留成 artifacts。
- 標籤觸發的 Release（`release.yml`）等這些 run 跑完，直接拿它們的 artifacts 簽章、打包、發布，不再重建也不再重跑檢查（`tools/ci-run.sh` 找 run）。找不到 run 或 artifacts 已過期時（例如重建舊版本），才在 Release 裡建置。
- 發布後，Release 的最後一個 job 從公開的 release 下載每個檔案，比對 GitHub 的雜湊與 `SHA256SUMS-desktop.txt`、穩定檔名，以及更新清單和 appcast 的 Ed25519 簽章（`tools/verify-release.py`，本機也能執行；單獨在 GitHub 上檢查任何版本：`gh workflow run verify-release.yml -f tag=v0.7.3`）。`release.sh` 只在這個檢查通過時才回報完成。
- appcast 的 commit 帶 `[skip ci]`，不再觸發 CI。

外部下載不會讓建置失敗：ONNX Runtime、nfpm、Sparkle 的原始檔案放在本 repo 的 `toolchains-1` release，腳本先從那裡下載，失敗才找上游，並都以 SHA-256 檢查；CI 另外快取這些檔案，以及 cargo-xwin、cargo-deny。

`zt check app` 的自我測試在 App 的副本上執行，副本有自己的 bundle ID，所以設定從空白開始，和 CI 的全新 runner 相同，也不會讀寫這台 Mac 上安裝的 ZhuyinType 的設定。

GitHub Actions 的 **Rebuild releases** 可手動重新建置並發布既有版本。`version` 填版本標籤（例如 `v0.4.7`），或填 `all` 依序重建所有正式版本；也可執行 `gh workflow run rebuild-releases.yml -f version=all`。各版沿用自己的原始碼、資料與建置流程，成功後替換該版附件與發布說明，只有最新版更新自動更新清單。更新清單依系統需求保留最新可用版本，歷史安裝檔保留在發布頁面。

`tools/release_notes.py` 把 `docs/releases/` 整理成 App 內的更新內容（JSON）；`build-app.sh` 與 `zt-core` 的 `build.rs` 在建置時執行。發布說明改了要重新建置，所以 `macos.yml` 與 `desktop.yml` 也看 `docs/releases/`。

## 用途

同一個指令在 Mac、Linux 主機與 CI 上的寫法完全相同。`zt` 用 uv 在版本庫根目錄的 `.venv` 執行 `python -m zhuyintype_ml.cli`，可以從任何目錄呼叫，參數原樣傳下去。任何指令前加 `--remote` 就改在 GPU 主機上執行，主機設定只放在不進 git 的 `.remote.env`。

第一次使用：

```sh
curl -LsSf https://astral.sh/uv/install.sh | sh    # 或 brew install uv；uv 會自動準備 Python 3.12
tools/zt setup                                      # 檢查 cargo，Swift 與 Xcode（macOS）或 ONNX Runtime（Linux），建立 .venv
tools/zt data fetch                                 # 下載資料與模型到 data/build
```

`zt` 本身只用標準函式庫。需要第三方套件的步驟（PyTorch、ONNX、wordfreq、ruff、mypy）以 `pyproject.toml` 的相依群組執行，第一次用到時自動安裝，版本由 `uv.lock` 固定：

| 群組 | 內容 | 用在 |
|---|---|---|
| `dev` | ruff、mypy | `zt check lint`、`zt check types` |
| `data` | wordfreq | `zt data lexicon` |
| `export` | PyTorch、onnx、onnxruntime；macOS 另含 coremltools | `zt models export`、`zt models parity`、`zt models serve` |
| `train` | PyTorch、OpenCC、pyahocorasick、mwparserfromhell、datasketch、aiohttp | `zt train` |

PyTorch 在 Linux 上使用 CUDA 13.0 的版本（`download.pytorch.org/whl/cu130`），在 macOS 上使用 PyPI 的版本（CPU 與 MPS）。

## 指令

每個指令都有 `--help`；`zt help` 列出全部。

### 環境

| 指令 | 說明 |
|---|---|
| `zt setup` | 檢查 uv、cargo、git，macOS 另查 Swift 與 Xcode、Linux 另查 ONNX Runtime，再 `uv sync`，並開啟 `tools/git-hooks`；缺少的工具會附上安裝方式 |
| `zt setup --group export --group dev` | 一併安裝相依群組 |
| `tools/check-changes.sh --staged`／`--push BASE`／`--all` | git hooks 執行的格式與 lint 檢查，也可以手動執行；`zt setup` 會把 `tools/git-hooks` 設為 `core.hooksPath`，commit 前檢查暫存檔案，push 前再跑 clippy、mypy 與測試 |
| `zt setup --install-onnxruntime` | Linux：把 ONNX Runtime 1.24.4 C SDK 下載到 `~/opt`（或 `ONNXRUNTIME_ROOT` 所在的目錄） |
| `zt setup --quiet` | 只印出缺少的項目（`zt --remote` 在主機上每次都先執行） |

### 資料（`ml/src/zhuyintype_ml/data/`）

| 指令 | 說明 |
|---|---|
| `zt data fetch` | 下載 App 需要的元件（lexicon、lm、lm_chat、reranker、v3），依 `resources/assets.json` 驗證雜湊 |
| `zt data fetch eval` | 評測需要的全部元件，含評測集與檢查點；`engine` 只含詞庫與語言模型，`all` 是全部 |
| `zt data status` | 每個元件是否存在、是否為固定的版本 |
| `zt data pack data-4 v3` | 把變更過的元件打包到 `dist/assets/`，並更新 `assets.json` |
| `zt data publish data-4` | 用 gh 把打包好的檔案上傳成 GitHub release |
| `zt data lexicon` | 沿用 `lexicon.tsv`；沒有時下載 CC-CEDICT 與 Unihan 再建置。`--rebuild` 重新建置 |
| `zt data compile` | 把詞庫與語言模型編成 mmap 二進位，放在 TSV 旁邊；來源與編譯程式沒變的略過，`--quiet` 只印出重編的；`zt data compile OUT` 輸出到 OUT |
| `zt data corrections LOG --summary` | App 的改字記錄：改字的種類、最常見的「刪掉的鍵 → 重打的鍵」與「畫面上的字 → 改成的字」；`--rows OUT` 寫成 `前文\|答案\|注音` 的列 |

### 建置

| 指令 | 說明 |
|---|---|
| `zt build cli` | Rust 引擎的 zhuyin-cli（release，`engine/target/release/`；Linux 上含 ONNX Runtime 的模型）；`--debug` |
| `zt build bench` | `EngineBench`：App 的引擎路徑（Core ML，macOS），`zt eval latency` 在 Mac 上量它 |
| `zt build app` | `dist/ZhuyinType.app`（macOS，需要 Xcode）；`--debug` |
| `zt build install` | 建置並安裝到 `~/Library/Input Methods` |
| `zt build pkg` | `dist/ZhuyinType-<版本>.pkg` |
| `zt build desktop` | Linux／Windows 版（`platforms/desktop`）：執行 `platforms/desktop/scripts/build.sh`，建置 `zhuyintype` 與 Fcitx 5 addon（debug）；`--release`；`--target windows\|all` |
| `zt build desktop --package` | `dist/desktop/zhuyintype_<版本>_amd64.deb` 與 `zhuyintype-<版本>.x86_64.rpm`，在 Debian 13 建置映像中編譯（docker 或 podman；`--native` 改在本機編譯）；`--target windows` 為 Windows 安裝程式 |

Linux／Windows 版只在 Linux 上建置（GPU 主機或 CI），在 Mac 上執行會停止並提示改用 `--remote`。從 Mac 建置套件並取回：`tools/zt --remote --pull dist/desktop build desktop --package`。套件內容與安裝方式見 [Linux 套件](../platforms/desktop/packaging/linux/README.md)。

### 檢查

| 指令 | 說明 |
|---|---|
| `zt check engine` | 引擎的測試（`cargo test --release`）：行為、golden 摘要與真實資料上的延遲目標；較慢或忙碌的機器設 `ZHUYIN_CHECKS_TIMING=warn` |
| `zt check app` | 已建置 App 的自我測試與封裝檢查；自我測試在另一個 bundle ID 的副本上執行，設定從空白開始（和 CI 相同） |
| `zt check desktop` | Linux／Windows 版：Linux debug 建置、`cargo test` 與 Fcitx 5 addon 的 CTest（Linux；從 Mac 用 `zt --remote check desktop`） |
| `zt check python` | `ml/src` 底下 `test_*.py` 的 unittest；`--group train` 帶 PyTorch 執行，`--start src/zhuyintype_ml/remote` 只跑一個目錄（相對於 `ml/` 或版本庫根目錄都可以） |
| `zt check lint` | ruff；`--fix` 自動修正，`--format` 一併檢查排版 |
| `zt check types` | mypy，範圍在 `pyproject.toml` 的 `[tool.mypy] files` |
| `zt check public` | 確認要發布的檔案裡沒有私人主機、金鑰或內部網路位址（`tools/check-public.sh`） |
| `zt check all` | python、lint、types、public 全部執行 |

### 評測與訓練

| 指令 | 說明 |
|---|---|
| `zt eval sets` | 評測集與是否存在 |
| `zt eval conversion --set colloquial-dev wiki-dev` | 整句轉換；其他評測見 `zt eval --help` 與 `docs/ml/EVALUATION.md` |
| `zt bench run v0.5.0` | ZhuyinBench（在 GPU 主機上；發布後由 CI 執行） |
| `zt systems setup` | 依固定的 commit 取得並建置靈犀注音與善解（GPU 主機；放在 `data/build/systems`） |
| `zt bench compare` | 和其他輸入法在每個集合、每個情境上的比較（GPU 主機）；`--render` 由紀錄產生 `docs/benchmarks/competition.md` |
| `zt train list` | 訓練流程與步驟；`zt train v3` 執行未完成的步驟 |

### 模型（`ml/src/zhuyintype_ml/remote/`）

| 指令 | 說明 |
|---|---|
| `zt models export` | 從檢查點匯出 ONNX；檢查點、匯出程式與選項的雜湊值沒變時略過。`--tree` 另外匯出 `RerankerTree.onnx` |
| `zt models export --reranker reranker_v2c --v3 v3_new` | 匯出資料目錄裡其他的模型目錄 |
| `zt models parity --coreml` | Mac：產生 Core ML 的參考輸出 |
| `zt models parity` | Linux：ONNX 對 PyTorch 與 Core ML 的一致性 |
| `zt models serve --device cuda -- eval conversion` | 啟動 PyTorch 模型伺服器，讓指令裡所有 zhuyin-cli 行程經由它在 GPU 上計算（`zt --remote eval` 預設就這樣執行）；`--workers N`、`--memory-gb G` |

### GPU 主機

| 指令 | 說明 |
|---|---|
| `zt --remote eval conversion --config engine -n 3 --set smoke` | 在主機上執行任何 zt 指令 |
| `zt --remote --export eval conversion --json out.json` | 先匯出 ONNX（`--config app` 需要），`out.json` 自動取回 |
| `zt --remote eval sweep ml/src/zhuyintype_ml/eval/matrices/validation.json` | `zt eval` 的模型呼叫預設由 GPU 上的 PyTorch 伺服器計算（開發用） |
| `zt --remote --backend cpu --export eval conversion --set dev` | 改用每個引擎行程裡的 ONNX Runtime，和 ZhuyinBench 相同（發布的數字用這個） |
| `zt --remote --push data/build/v3_new --detach train v3` | 先傳送本機檔案，並在背景執行 |
| `zt --remote --workdir onnx-eval-x --env ZT_BUILD_JOBS=16 ...` | 指定主機上的工作目錄；限制建置使用的核心數 |
| `zt --remote --nice 10 --detach eval sweep ...` | 降低優先順序執行。沒有人在等結果的長時間掃描用這個，把 CPU 讓給別人在等的工作 |
| `zt remote status` | 主機負載、執行中的工作與記錄的最後幾行 |
| `zt remote logs -f` | 持續顯示最近一次執行的記錄 |
| `zt remote wait [--timeout 540]` | 等到工作結束，以它的結束狀態返回；超過時限還在執行時回傳 124，再呼叫一次就繼續等。不要自己寫 ssh 加 sleep 的迴圈 |
| `zt remote pull [PATH ...]` | 取回 `data/build/remote_eval/` 與指定的路徑 |
| `zt remote stop` | 依記錄的 PID 停止背景執行的工作 |
| `zt remote shell` | 在主機的工作目錄開一個 shell |
| `zt remote sync` | 只同步原始碼 |
| `zt remote list` | 主機的負載，以及每個工作目錄的最後結束狀態、執行中的工作跑了多久與優先順序 |

`zt --remote` 的流程、選項與主機上的目錄見 [ml/src/zhuyintype_ml/remote/README.md](../ml/src/zhuyintype_ml/remote/README.md)。

## 環境變數

| 變數 | 用途 | 預設 |
|---|---|---|
| `ZT_DATA` | 資料目錄 | `data/build` |
| `ZT_CLI` | zhuyin-cli 執行檔（Mac 上的 `zt eval latency` 是 `EngineBench`） | `engine/target/release/zhuyin-cli`，每次從目前的原始碼增量建置 |
| `ZT_CARGO`、`CARGO_TARGET_DIR` | cargo 執行檔、引擎的建置目錄 | PATH，其次 `~/.cargo/bin/cargo`；`engine/target` |
| `SWIFT_SCRATCH_PATH` | macOS App 的 SwiftPM 建置目錄 | `.build` |
| `ZT_BUILD_JOBS` | cargo 與 swift build 的平行數 | 全部核心 |
| `ZT_SWIFT` | swift 執行檔（macOS App） | PATH，其次 `~/opt/swift/usr/bin/swift` |
| `ONNXRUNTIME_ROOT` | Linux 的 ONNX Runtime C SDK（zhuyin-cli 的 `onnx` feature 連結它） | `~/opt/onnxruntime` |
| `ZT_UV` | uv 執行檔 | PATH，其次 `~/.local/bin/uv`、`~/.cargo/bin/uv` |
| `ZHUYIN_ASSET_CACHE` | 下載的資料壓縮檔快取 | `.cache/assets` |
| `ZHUYIN_REMOTE_HOST`、`ZHUYIN_REMOTE_KEY`、`ZHUYIN_REMOTE_BASE` | GPU 主機（見 `.remote.env.example`） | |

`~/opt` 底下的位置只是手動解壓縮工具鏈時的後備位置；PATH 上的工具一律優先。

## 檔案

| 檔案 | 說明 |
|---|---|
| `zt.ps1` | Windows PowerShell 啟動程式，使用相同 uv 專案與指令；例如 `./tools/zt.ps1 check python` |
| `zt` | 啟動程式（POSIX sh）：找到版本庫與 uv，執行 `uv run --project ml python -m zhuyintype_ml.cli` |
| `check-public.sh` | 發布前的隱私檢查 |
| `release.sh` | 一個指令完成發布（見「發布」） |
| `ci-run.sh` | main 上某個 commit 的 CI run：等它跑完，成功且 artifacts 還在時印出 run ID（`release.yml`、`release.sh` 使用） |
| `verify-release.py` | 檢查已發布的 release：雜湊、穩定檔名、更新清單與 appcast 的簽章 |
| `../ml/pyproject.toml`、`../ml/uv.lock`、`../ml/.python-version` | uv 專案、相依群組、ruff 與 mypy 設定、固定的版本 |
| `../ml/src/zhuyintype_ml/cli/` | 指令列：`main.py` 載入 `commands/` 底下每個模組 |

## 相關文件

- [ml/CONVENTIONS.md](../ml/CONVENTIONS.md)：Python 工具的結構與寫法
- [ml/src/zhuyintype_ml/remote/README.md](../ml/src/zhuyintype_ml/remote/README.md)：GPU 主機與 Linux 的模型執行環境
- [ml/src/zhuyintype_ml/data/README.md](../ml/src/zhuyintype_ml/data/README.md)：資料與模型的版本、詞庫
- [docs/ml/EVALUATION.md](../docs/ml/EVALUATION.md)：評測

## macOS 資源更新

程式版號仍由 `tools/release.sh` 管理。首次安裝的 pkg 與舊版的 `appcast.xml` 提供完整的離線資源，作為版本 0。完整備份就緒後，程式改用 `appcast-core.xml`。兩個更新包採用同一份建置的引擎和介面。`platforms/macos/scripts/core-update.sh` 從已建好的 App 製作小型更新包，保留基本詞庫和讀音表。用 `tools/zt build app` 建置的開發版仍含完整資源。

詞庫與模型可以單獨發布。先依既有流程更新 `resources/assets.json`，確認來源與署名齊全。在 main 手動執行「macOS model resources」，輸入遞增的正整數版本。此操作會對外發布。流程驗證 App，從執行期檔案製作 `models.ztpack`，使用 Sparkle 的簽章金鑰簽署清單，再用 App 的解碼器和公鑰驗簽、解包。檔案放在 `mac-models-N`，最後才替換 `mac-models-v1-feed` 的 `catalog.json`。兩者都標成預發行版，保留程式的最新版下載連結。中斷後以相同版號、相同內容重跑，已發布的資源包不得覆寫。

格式 1 的清單包含格式、版本和依序排列的相對路徑、位元組數及 SHA-256。外層 JSON 的 `payload` 和 `signature` 使用 Base64。資源包依清單順序串接檔案內容。必要檔案或二進位相容性改變時，另開格式版本、更新來源與本機目錄。開發時可用 `uv run --project ml --locked python platforms/macos/scripts/test_pack_resources.py` 離線測試發布流程。
