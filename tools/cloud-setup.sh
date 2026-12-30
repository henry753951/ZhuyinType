#!/usr/bin/env bash
# Makes a Claude Code cloud session (Ubuntu 24.04) ready to build and test the engine and the Linux app.  The
# SessionStart hook in .claude/settings.json runs it in every session; anywhere else than in the cloud it does nothing.
#
#   tools/cloud-setup.sh           # what a new session needs; a second or two when it is there already
#
# Installs the libraries platforms/desktop/packaging/linux/Dockerfile names, from Ubuntu, so cargo builds, lints and tests
# platforms/desktop here, the pinned Rust toolchain, the ONNX Runtime SDK and the git hooks, and starts Docker.  The
# Fcitx 5 addon needs a newer Fcitx than Ubuntu 24.04's 5.1.7: the whole Linux build and its typing tests run in the
# Debian 13 image (`platforms/desktop/scripts/build.sh linux --release --test`, without --native), whose packages come
# from deb.debian.org, a host the environment's network settings must allow.  Engine data is not downloaded here:
# `tools/zt data fetch engine` when a task needs it (AGENTS.md 「雲端」).
set -euo pipefail
[[ ${CLAUDE_CODE_REMOTE:-} == true ]] || exit 0
cd "$(dirname "$0")/.."

# Every command of the session: no debug info and no incremental state, or the target directories fill the 30 GB disk.
if [[ -n ${CLAUDE_ENV_FILE:-} ]]; then
  {
    echo 'export CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0'
    echo 'export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"'
  } >> "$CLAUDE_ENV_FILE"
fi
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

packages=(
  build-essential pkg-config cmake ninja-build imagemagick
  libxkbcommon-dev libxkbcommon-x11-dev libxcb1-dev libwayland-dev libvulkan-dev libegl-dev libfontconfig-dev
  libfreetype-dev libfcitx5core-dev libfcitx5config-dev libfcitx5utils-dev fcitx5-modules-dev libibus-1.0-dev
  nlohmann-json3-dev libgtk-3-dev
  fcitx5 fcitx5-modules fcitx5-frontend-gtk3 ibus ibus-gtk3 xvfb xauth xdotool x11-utils dbus-x11 dbus-daemon
  mesa-vulkan-drivers libvulkan1 libegl1 fonts-noto-cjk procps
)
missing=()
for package in "${packages[@]}"; do
  [[ $(dpkg-query -W -f='${Status}' "$package" 2>/dev/null) == 'install ok installed' ]] || missing+=("$package")
done
if ((${#missing[@]})); then
  sudo=()
  if [[ $(id -u) != 0 ]]; then sudo=(sudo); fi
  log=$(mktemp)
  if ! { "${sudo[@]}" apt-get update -qq &&
    "${sudo[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${missing[@]}"; } \
    > "$log" 2>&1; then
    echo "cloud-setup.sh: apt failed; the engine still builds, the Linux app does not:"
    tail -5 "$log"
  fi
fi

for directory in engine platforms/desktop; do
  (cd "$directory" && { rustup show active-toolchain || rustup toolchain install; }) > /dev/null 2>&1 \
    || echo "cloud-setup.sh: rustup could not install the toolchain of $directory"
done
command -v uv > /dev/null || echo "cloud-setup.sh: uv is missing (tools/zt needs it)"
# The Python environment, the git hooks and the ONNX Runtime SDK zhuyin-cli links (~/opt, 23 MB).
if ! setup=$(tools/zt setup --install-onnxruntime 2>&1); then
  echo "cloud-setup.sh: tools/zt setup failed:"
  tail -5 <<< "$setup"
  git config core.hooksPath tools/git-hooks
fi

# Docker is installed but not running.  In a session of its own, so it outlives this hook.
if command -v dockerd > /dev/null && ! docker info > /dev/null 2>&1; then
  sudo=()
  if [[ $(id -u) != 0 ]]; then sudo=(sudo); fi
  "${sudo[@]}" setsid nohup dockerd > "${TMPDIR:-/tmp}/dockerd.log" 2>&1 < /dev/null &
  for _ in {1..20}; do docker info > /dev/null 2>&1 && break; sleep 0.5; done
  docker info > /dev/null 2>&1 || echo "cloud-setup.sh: dockerd did not start (${TMPDIR:-/tmp}/dockerd.log)"
fi

echo "ZhuyinType cloud session: the engine and the Linux app build and test here; macOS, Windows, packages and releases on GitHub Actions (AGENTS.md 「雲端」)."
