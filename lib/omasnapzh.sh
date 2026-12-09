#!/usr/bin/env bash
# horizon.setup — Omasnap 界面汉化：源码打补丁 + 重新编译 + 装到位。
#
# 为什么不是普通映射表组：Omasnap 上游**没有任何 i18n 设施**（0 处 tr()、
# 无 .ts/.qm），UI 文案是硬编码的 C++ 字符串字面量。所以「汉化」= 改源码 +
# 重新编译。这比改 QML 文案重得多，故与 zhcn.sh 的映射表组分开成一层：
#
#   * 词表：lib/omasnap-zh.json（383 条字符串 + 1 条带上下文的片段替换）
#   * 应用器：lib/apply-omasnap-zh.py（按词法位置替换，未命中即整体拒绝）
#   * 构建：下载固定 tag 的源码 → 打词表 → cmake 编译 → 装到 ~/.local
#
# 检测即真相：状态不看任何状态文件，直接比对「当前生效的 omasnap 二进制」
# 与「上游原版二进制的 sha256」。汉化版与上游原版都放在 ~/.local/libexec/
# omasnap/ 下的固定位置，~/.local/bin/omasnap 是启动器，按标记文件切换。
#
# 关键取舍：不改动上游二进制的内容，也不要求 root。缺的系统库
# （layer-shell-qt 的 libLayerShellQtInterface.so.6）由启动器注入路径。
#
# 状态（omasnapzh_state）：
#   missing   没装 omasnap
#   stock     装的是上游原版
#   zh        装的是汉化版
#   stale     汉化版存在，但对应的上游版本已不是当前 pin（需重建）

OMASNAP_ZH_ROOT="${OMASNAP_ZH_ROOT:-$HOME/.local/share/omasnap-zh}"
OMASNAP_ZH_TABLE="${OMASNAP_ZH_TABLE:-$HERE/lib/omasnap-zh.json}"
OMASNAP_ZH_APPLY="${OMASNAP_ZH_APPLY:-$HERE/lib/apply-omasnap-zh.py}"
OMASNAP_BIN_DIR="${OMASNAP_BIN_DIR:-$HOME/.local/libexec/omasnap}"
OMASNAP_ZH_MARK="${OMASNAP_ZH_MARK:-$OMASNAP_BIN_DIR/.zh-version}"

# 汉化基于哪个上游版本：**跟随系统装的 omasnap 包**，不写死。
#
# 写死过 1.25.0，代价是系统包早已 1.27.0、汉化版却停在 1.25.0，而状态检测
# 只比「标记 vs pin」——两边都是 1.25.0 就报 zh（绿），落后一整个 minor 都
# 看不出来。跟系统包走之后，`omarchy update` 升了 omasnap，汉化版自动转
# stale，面板一眼可见。
#
# 读法：pacman 的版本是 `1.27.0-1`（含 pkgrel），源码 tag 是 `v1.27.0`，
# 故只取第一段。非 Arch 或没装包时退回 OMASNAP_ZH_FALLBACK_PIN。
OMASNAP_ZH_FALLBACK_PIN="${OMASNAP_ZH_FALLBACK_PIN:-1.27.0}"

omasnapzh_pkg_version() {
  pacman -Q omasnap 2>/dev/null | awk '{print $2}' | cut -d- -f1
}

omasnapzh_pin() {
  local v
  if [ -n "${OMASNAP_ZH_PIN:-}" ]; then
    printf '%s\n' "$OMASNAP_ZH_PIN"   # 显式覆盖优先（测试与手动 pin 用）
    return
  fi
  v=$(omasnapzh_pkg_version)
  printf '%s\n' "${v:-$OMASNAP_ZH_FALLBACK_PIN}"
}

# 源码来源：先试 gh-proxy 镜像（实测比直连稳），失败再直连 GitHub。
omasnapzh_source_urls() {
  local ver="$1"
  printf '%s\n' \
    "https://gh-proxy.org/https://github.com/omacom/omasnap/archive/refs/tags/v${ver}.tar.gz" \
    "https://github.com/omacom/omasnap/archive/refs/tags/v${ver}.tar.gz"
}

# 当前生效的二进制（启动器是 shell 脚本，真正跑的是 omasnap.bin）。
omasnapzh_current_bin() { printf '%s/omasnap.bin' "$OMASNAP_BIN_DIR"; }

omasnapzh_state() {
  if ! command -v omasnap >/dev/null 2>&1 || [ ! -f "$(omasnapzh_current_bin)" ]; then
    echo missing; return
  fi
  if [ -f "$OMASNAP_ZH_MARK" ]; then
    # 标记里记的是「汉化时基于哪个上游版本」，与当前 pin 不符即过期。
    # pin 跟系统包走，所以系统升级后这里自然转 stale。
    if [ "$(cat "$OMASNAP_ZH_MARK" 2>/dev/null)" = "$(omasnapzh_pin)" ]; then
      echo zh
    else
      echo stale
    fi
  else
    echo stock
  fi
}

# 编译工具齐不齐：缺一个就明确报出来，不留「点了没反应」。
omasnapzh_build_deps() {
  local missing=() tool
  for tool in cmake ninja g++ wayland-scanner; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  # LayerShellQt 的开发文件：系统的 layer-shell-qt 包提供，或用户态副本
  # （~/.local/lib/cmake/LayerShellQt，需用户自行放置；本插件不代装）。
  if [ ! -d /usr/lib/cmake/LayerShellQt ] && [ ! -d "$HOME/.local/lib/cmake/LayerShellQt" ]; then
    missing+=("layer-shell-qt")
  fi
  printf '%s\n' "${missing[@]}"
}

omasnapzh_fetch() { # $1=目标目录 $2=版本
  local dest="$1" ver="$2" url tmp
  tmp="$dest/src.tar.gz"
  while IFS= read -r url; do
    if curl -fsSL --retry 2 -o "$tmp" "$url" 2>/dev/null; then
      if tar tzf "$tmp" >/dev/null 2>&1; then
        return 0
      fi
    fi
  done < <(omasnapzh_source_urls "$ver")
  return 1
}

# 打词表并编译。任何一步失败都不留半成品：全部在临时目录完成，成功才装。
omasnapzh_install() {
  local deps pin
  pin=$(omasnapzh_pin)

  # 已编过这个版本就直接复用：revert 保留 omasnap.zh.bin 的本意就是
  # 「再开不必重编」，而重编要跑满 50 个编译单元。版本没变就没有理由重来。
  if [ -x "$OMASNAP_BIN_DIR/omasnap.zh.bin" ] \
     && [ "$(cat "$OMASNAP_BIN_DIR/.zh-built" 2>/dev/null)" = "$pin" ]; then
    printf '复用已编译的 %s 汉化版（不重编）\n' "$pin"
    omasnapzh_ensure_stock
    omasnapzh_ensure_launcher || return 1
    printf '%s\n' "$pin" > "$OMASNAP_ZH_MARK"
    omasnapzh_use zh
    return 0
  fi

  deps=$(omasnapzh_build_deps)
  if [ -n "$deps" ]; then
    echo "缺少编译依赖：$(echo "$deps" | tr '\n' ' ')" >&2
    echo "（Arch: sudo pacman -S base-devel cmake ninja qt6-base layer-shell-qt wayland-protocols）" >&2
    return 1
  fi

  mkdir -p "$OMASNAP_ZH_ROOT"
  local work
  work=$(mktemp -d "$OMASNAP_ZH_ROOT/build.XXXXXX") || return 1
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" RETURN

  omasnapzh_fetch "$work" "$pin" || { echo "无法下载 Omasnap v$pin 源码" >&2; return 1; }
  tar xzf "$work/src.tar.gz" -C "$work" || return 1
  local src
  src=$(find "$work" -maxdepth 1 -type d -name 'omasnap-*' | head -1)
  [ -n "$src" ] || { echo "源码包结构异常" >&2; return 1; }

  # 词表应用是 fail-closed：有任一键没命中就中止，绝不产出半汉化的二进制。
  python3 "$OMASNAP_ZH_APPLY" --table "$OMASNAP_ZH_TABLE" --root "$src" || {
    echo "词表未全部命中，已中止（上游文案可能已变）" >&2
    return 1
  }

  local prefix="$work/stage"
  # ~/.local 进 CMAKE_PREFIX_PATH：没有 root 时 LayerShellQt 的开发文件在那里。
  # -DOMASNAP_VERSION：release tarball 解出来的目录名是 omasnap-<ver>，但
  # mktemp 建的工作目录可能被改名，显式传版本号才保证 `omasnap --version` 对得上。
  cmake -S "$src" -B "$work/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DOMASNAP_VERSION="$pin" \
    -DCMAKE_PREFIX_PATH="$HOME/.local" \
    -DCMAKE_CXX_FLAGS="-I$HOME/.local/include" >/dev/null || return 1
  # 构建错误必须露出来：吞掉输出会让失败看起来像「什么都没发生」。
  cmake --build "$work/build" --parallel "$(nproc)" --target omasnap 2>&1 | tail -40
  [ -x "$work/build/omasnap" ] || { echo "编译失败" >&2; return 1; }

  local built="$work/build/omasnap"
  [ -x "$built" ] || { echo "编译产物缺失" >&2; return 1; }

  mkdir -p "$OMASNAP_BIN_DIR"
  install -m755 "$built" "$OMASNAP_BIN_DIR/omasnap.zh.bin" || return 1
  printf '%s\n' "$pin" > "$OMASNAP_BIN_DIR/.zh-built"
  omasnapzh_ensure_stock
  omasnapzh_ensure_launcher || return 1
  printf '%s\n' "$pin" > "$OMASNAP_ZH_MARK"
  omasnapzh_use zh
}

# 上游原版 = 系统装的 omasnap 包本身（软链，不复制）。
#
# 复制过一次就永远停在复制那一刻：系统包升到 1.27 了，stock.bin 还是 1.25，
# 于是「还原上游原版」把人退回一个更旧的版本。软链让 stock 永远跟着 pacman 走。
#
# 系统没装包时什么都不做——不凭空造一个指向不存在目标的软链，那会让
# omasnapzh_use stock 的「没有原版可还原」检查失效。
omasnapzh_ensure_stock() {
  local sys="${OMASNAP_STOCK_BIN:-/usr/bin/omasnap}"
  local target="$OMASNAP_BIN_DIR/omasnap.stock.bin"
  [ -x "$sys" ] || return 0
  ln -sfn "$sys" "$target"
}

# 启动器：~/.local/bin/omasnap → 本目录的 omasnap.bin（软链切换 zh/stock）。
#
# 没有它这层等于空转：omasnap.bin 只在 libexec 里，PATH 上能命中的仍是
# /usr/bin/omasnap（系统原版），汉化版永远跑不起来。插件历史上只写了这个
# 约定却没实现，装完要人手补，这里补上。
omasnapzh_ensure_launcher() {
  local launcher="$HOME/.local/bin/omasnap"
  local stale="$OMASNAP_BIN_DIR/omasnap"
  mkdir -p "${launcher%/*}" || return 1
  # 只接管「自己人」：不存在的、软链、或已含 omasnap.bin 的本插件产物。
  # 别的程序占着这个名字时拒绝，不覆盖。
  if [ -e "$launcher" ] && [ ! -L "$launcher" ] \
     && ! grep -q 'omasnap.bin' "$launcher" 2>/dev/null; then
    echo "已存在别的 $launcher，不覆盖（请手工确认后删除再装）" >&2
    return 1
  fi
  cat > "$launcher.new" <<'SH'
#!/bin/sh
# Omasnap 启动器（horizon.setup 生成）：把 PATH 上的 omasnap 指到
# ~/.local/libexec/omasnap/omasnap.bin，由同目录的 .zh-version 标记在
# 汉化版 / 上游原版之间切换。
#
# 只解析一层软链：本脚本自己可能被链到别处，但绝不能跟着 omasnap.bin
# 一路解析下去——stock 模式下那会直接落到 /usr/bin/omasnap。
self=$0
[ -L "$self" ] && self=$(readlink -- "$self")
here=${self%/*}
here=${here%/bin}/libexec/omasnap

# 只有系统缺 layer-shell-qt 时才注入用户态库副本。系统装了就让它走系统
# 路径——LD_LIBRARY_PATH 优先级高于系统，旧副本反而会赢。
if [ ! -e /usr/lib/libLayerShellQtInterface.so.6 ]; then
  LD_LIBRARY_PATH="${here%/libexec/omasnap}/lib/omasnap${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  export LD_LIBRARY_PATH
fi
exec "$here/omasnap.bin" "$@"
SH
  chmod 755 "$launcher.new" && mv -f "$launcher.new" "$launcher" || return 1
  # 旧设计把脚本本体放在 libexec/omasnap、bin/ 里放软链指过去。现在本体就是
  # bin/omasnap，那个残留脚本已无引用，删掉免得两套启动逻辑并存。
  if [ -f "$stale" ] && [ ! -L "$stale" ]; then rm -f -- "$stale"; fi
}

# 切换生效的二进制。启动器只认 omasnap.bin，这里用符号链接指向对应版本。
omasnapzh_use() { # $1=zh|stock
  local target="$OMASNAP_BIN_DIR/omasnap.zh.bin"
  if [ "$1" = stock ]; then
    # 只在真的能还原时才建 stock 软链：系统没装 omasnap 包时不该凭空造一个
    # 指向不存在的目标的链，那样「还原」会静默成功、实际跑不起来。
    omasnapzh_ensure_stock
    target="$OMASNAP_BIN_DIR/omasnap.stock.bin"
    [ -x "$target" ] || { echo "没有上游原版二进制可还原" >&2; return 1; }
    rm -f "$OMASNAP_ZH_MARK"
  fi
  ln -sfn "$(basename "$target")" "$OMASNAP_BIN_DIR/omasnap.bin.new"
  mv -f "$OMASNAP_BIN_DIR/omasnap.bin.new" "$OMASNAP_BIN_DIR/omasnap.bin"
}

omasnapzh_revert() {
  local state
  state=$(omasnapzh_state)
  [ "$state" = zh ] || [ "$state" = stale ] || { echo "当前不是汉化版" >&2; return 1; }
  omasnapzh_use stock
}

# 面板行：本层的对外行契约（面板 ZhcnTab.qml 与 CLI `setup.sh omasnap-zh` 消费）。
#
# TAB 分隔 7 列，顺序固定：
#   id  title  state  applied  clean  mismatch  total
#
#   id        omasnap-ui（面板按 id 路由到本层，改 id = 改契约）
#   title     展示名
#   state     四态，取自 omasnapzh_state：
#               missing  没装 omasnap
#               stock    装的是上游原版
#               zh       装的是汉化版
#               stale    汉化版存在，但对应上游版本已不是当前 pin（需重建）
#   applied   state=zh 时为 1，否则 0
#   clean     state=stock 时为 1，否则 0
#   mismatch  本层恒为 0（重编译型汉化不存在「部分失配」，词表未命中即整体中止）
#   total     已装 omasnap 时恒为 1（本层只有一条目标），未装为 0
#
# 列数必须恰好 7——面板 parseRows 见列数不符就整行丢弃，不猜列
# （同 RuleList 的教训）。
omasnapzh_row() {
  local state title applied clean total
  state=$(omasnapzh_state)
  title="Omasnap 界面（需编译）"
  case "$state" in
    zh)    applied=1; clean=0; total=1 ;;
    stock) applied=0; clean=1; total=1 ;;
    stale) applied=0; clean=0; total=1 ;;
    *)     applied=0; clean=0; total=0 ;;
  esac
  printf '%s\t%s\t%s\t%s\t%s\t0\t%s\n' \
    "omasnap-ui" "$title" "$state" "$applied" "$clean" "$total"
}
