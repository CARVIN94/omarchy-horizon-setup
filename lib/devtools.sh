#!/usr/bin/env bash
# horizon.setup — 与 mac 习惯无关的开发环境开关：npm 换源、GitHub 代理。
#
# 被 setup.sh source，因此这里只定义函数，不执行动作。

DEV_NPMRC="${DEV_NPMRC:-$HOME/.npmrc}"
DEV_NPM_MIRROR="https://registry.npmmirror.com"

# Omarchy 中国版把 npm registry 写进 systemd 的用户环境变量，而不是 .npmrc。
# 该文件由 `omarchy region set cn` 落到 /etc/environment.d/（omarchy-region-set
# 的 `install -D ... /etc/environment.d/60-omarchy-region.conf`）。
DEV_REGION_ENV="${DEV_REGION_ENV:-/etc/environment.d/60-omarchy-region.conf}"

# GitHub 镜像前缀：git 的 insteadOf 会把 https://github.com/ 自动改写走代理。
# 只影响 https clone/fetch；push 仍走真实 origin（镜像是只读的，push 会失败）。
DEV_GHPROXY_KEY='url.https://gh-proxy.org/https://github.com/.insteadOf'

# ---- 检测 -----------------------------------------------------------------

# 本插件自己写的那一行是否在 ~/.npmrc 里。
dev_npm_npmrc_on() {
  [[ -f "$DEV_NPMRC" ]] && grep -q "^registry=${DEV_NPM_MIRROR}\$" "$DEV_NPMRC"
}

# 中国版是否已用环境变量接管 npm registry。
#
# 这决定 npm 开关还有没有意义。npm 的配置优先级是
#   命令行 > 环境变量 > 项目 .npmrc > 用户 .npmrc
# 实测（本机）：`NPM_CONFIG_REGISTRY=https://example.com/ npm config get registry`
# 输出 https://example.com/ —— 环境变量压过 ~/.npmrc。所以中国版机器上，
# 本开关读写 ~/.npmrc 改不动任何东西：面板读 .npmrc 会显示「开」，而把开关
# 关掉对 npm 毫无影响，是个假绿灯。
#
# 判据取「文件存在且含 NPM_CONFIG_REGISTRY」而不是「当前进程 env 里有」：
# environment.d 由用户级 systemd 在登录时读取，本会话未必已经加载（实测本机
# region 文件写于 14:18，而 user manager 起于 09:13，env 里至今没有）。
# 以文件为准才是持久事实——下次登录后它一定生效，开关到那时必然失效。
#
# 文件不可读（加固系统）时 grep 失败 ⇒ 判「未接管」，保守地保留开关可用。
dev_npm_region_env_on() {
  [[ -f "$DEV_REGION_ENV" ]] &&
    grep -qE '^[[:space:]]*NPM_CONFIG_REGISTRY=' "$DEV_REGION_ENV"
}

# npm 换源的**有效**状态：镜像到底在不在生效，不管是谁设的。
#
# 两处任一成立即为真——中国版接管时镜像确实在生效，面板若因为 ~/.npmrc 干净
# 就显示「关」，等于对着一个正在走镜像的机器说没换源。
dev_npm_on() {
  dev_npm_npmrc_on || dev_npm_region_env_on
}

# GitHub 加速。开关状态只看 git 配置——它是**免密且必成**的，面板点击必须
# 即时响应。hosts 改写需要 root，而 root 授权（pkexec/polkit）在本机并
# 不总是可用，若把它算进开关状态，授权一失败开关就「点不动」（真 bug）。
# hosts 部分的状态独立展示（ghhosts/ghtimer），开启时的写入失败
# 不阻塞开关。
dev_ghproxy_on() {
  [[ "$(git config --global --get "$DEV_GHPROXY_KEY" 2>/dev/null)" == "https://github.com/" ]]
}

# 每日定时状态（面板独立展示）。
dev_ghproxy_timer_on() { hst_sys_timer_on; }

# ---- 写入 -----------------------------------------------------------------

dev_write_npm_registry() {
  # 中国版接管时直接拒绝：写 ~/.npmrc 不会改变 npm 的实际行为，让开关「看起来
  # 能点」比报错更糟——用户会以为改回去了。关掉要走 `omarchy region set global`。
  if dev_npm_region_env_on; then
    printf 'horizon.setup: npm registry 由中国版接管（%s 里的 NPM_CONFIG_REGISTRY），本开关无效。要改回官方源请运行: omarchy region set global\n' \
      "$DEV_REGION_ENV" >&2
    return 1
  fi

  if [[ "$1" == 1 ]]; then
    touch "$DEV_NPMRC"
    if grep -q '^registry=' "$DEV_NPMRC"; then
      sed -i.bak "s|^registry=.*|registry=${DEV_NPM_MIRROR}|" "$DEV_NPMRC" && rm -f "$DEV_NPMRC.bak"
    else
      echo "registry=${DEV_NPM_MIRROR}" >> "$DEV_NPMRC"
    fi
  else
    # 关闭 = 移除本插件写入的镜像行（不留默认值，让 npm 回落官方源）。
    # sed 表达式用 | 分隔符（镜像 URL 含 /）。
    sed -i.bak "\|^registry=${DEV_NPM_MIRROR}\$|d" "$DEV_NPMRC" && rm -f "$DEV_NPMRC.bak"
    [ -s "$DEV_NPMRC" ] || rm -f "$DEV_NPMRC"
  fi
}

# 开/关 GitHub 加速。
#   git 部分：免密、即时、必成 —— 开关的成败只由它决定。
#   hosts 部分：需要 root。已装系统级 timer 时这里只是一次
#     `systemctl start @on|@off`，实测约 5s（刷新器要抓上游 + 并行探活）。
#     失败只降级不阻塞，hosts 是否就绪看 ghhosts/ghtimer 两个状态位。

dev_write_ghproxy() {
  if [[ "$1" == 1 ]]; then
    git config --global "$DEV_GHPROXY_KEY" "https://github.com/"
    # 一律走 hst_write 1（强制 @on 写入）。**不能用 hst_refresh 抄近路**：
    # hst_refresh 首行是 `hst_on || return 0`（只在「已开启」时刷新，给每日
    # 定时用）。而开关刚被关掉后块已不存在 ⇒ 它会直接 return 0 什么都不做，
    # 结果是「关了就再也开不回来」（真 bug，由 off-then-on 闸门锁住）。
    # 必须在**当前 shell** 调用：bash -c 起新 shell，看不到已 source 的函数，
    # 会静默 command not found（真 bug，由另一闸门锁住）。
    if ! hst_write 1; then
      hst_err "git 镜像已开启；hosts 改写未完成（需 root 授权或超时）。可执行: setup.sh hosts-install-block | bash"
    fi
  else
    git config --global --unset "$DEV_GHPROXY_KEY" 2>/dev/null || true
    if ! hst_write 0; then
      hst_err "git 镜像已关闭；hosts 块未移除（需 root 授权或超时）。"
    fi
  fi
}

# ---- mise 换源 -------------------------------------------------------------

# mise 直连 GitHub Releases 实测 15–600 KB/s，且常在 http_download_timeout
# （默认 1800s）内下不完 200 MB 的包。镜像实测 2.5–5 MB/s。
#
# 只重写 https://github.com/：GitHub 会把下载 302 到 release-assets.githubusercontent.com，
# 慢的正是那个重定向目标；镜像对同一路径直接回 200，不重定向，所以一条规则就够。
# api.github.com 与 github.com 不重叠，保持直连，mise 仍能校验版本元数据与 attestation。
DEV_MISE_CONF="${DEV_MISE_CONF:-$HOME/.config/mise/config.toml}"
DEV_MISE_MIRROR="${DEV_MISE_MIRROR:-https://ghfast.top/}"
DEV_MISE_TABLE='[settings.url_replacements]'
DEV_MISE_KEY='"https://github.com/"'
DEV_MISE_START='# horizon.setup:mise-mirror'
DEV_MISE_END='# horizon.setup:mise-mirror-end'
# 「收编」标记：值恰好等于镜像、但那一行是用户自己写的。关闭时只摘标记不删行。
DEV_MISE_ADOPT_START='# horizon.setup:mise-mirror-adopted'
DEV_MISE_ADOPT_END='# horizon.setup:mise-mirror-adopted-end'

# mise 换源：管理块在且值正确（镜像前缀可被 DEV_MISE_MIRROR 覆盖，便于换镜像）。
dev_mise_on() {
  [[ -f "$DEV_MISE_CONF" ]] || return 1
  # 自己的块与「收编」标记都算开：两种情况下镜像都在生效。
  local want="${DEV_MISE_MIRROR}https://github.com/"
  { grep -q "^${DEV_MISE_START}\$" "$DEV_MISE_CONF" ||
    grep -q "^${DEV_MISE_ADOPT_START}\$" "$DEV_MISE_CONF"; } &&
    grep -qF "${DEV_MISE_KEY} = \"$want\"" "$DEV_MISE_CONF"
}

# devtools.sh 可被单独 source（测试/调试），hst_err 未必在。
dev_mise_err() { printf 'horizon.setup: %s\n' "$*" >&2; }

# 该表里 `"https://github.com/"` 这一行（不带 marker）的值。没有则输出空。
dev_mise_existing_value() {
  [[ -f "$DEV_MISE_CONF" ]] || return 0
  # TOML 里含 / 的键必须加引号，单双引号都算；取第一个匹配。
  sed -n "s/^[[:space:]]*[\"']https:\/\/github\.com\/[\"'][[:space:]]*=[[:space:]]*[\"']\(.*\)[\"'][[:space:]]*\$/\1/p" \
    "$DEV_MISE_CONF" | head -1
}

# 写入。必须处理干净，否则会写坏用户的 mise 配置：
#   ① 表不存在        → 新建 [settings.url_replacements] 段，块放段内
#   ② 表已存在        → 只往该段里插块；**绝不能追加第二个同名表**，
#                        TOML 会报 duplicate key 并让整个文件失效（连 [tools] 一起丢）
#   ③ 键已存在但无块  → 若值与我们相同，给那一行套上 marker（收编）；
#                        值不同则是冲突，拒绝写入并说明，绝不制造重复键
#   ④ 已是开态        → 幂等，不重复插
dev_write_mise() {
  local on="$1"
  [[ -f "$DEV_MISE_CONF" ]] || {
    mkdir -p "$(dirname "$DEV_MISE_CONF")"
    : > "$DEV_MISE_CONF"
  }

  if [[ "$on" != 1 ]]; then
    # 关闭 = 摘掉 ADOPT 标记（用户原有的行保留），再删自己的块。
    sed -i.bak "\|^${DEV_MISE_ADOPT_START}\$|d;\|^${DEV_MISE_ADOPT_END}\$|d" "$DEV_MISE_CONF" && rm -f "$DEV_MISE_CONF.bak"
    sed -i.bak "\|^${DEV_MISE_START}\$|,\|^${DEV_MISE_END}\$|d" "$DEV_MISE_CONF" && rm -f "$DEV_MISE_CONF.bak"
    dev_mise_drop_empty_table
    return 0
  fi

  dev_mise_on && return 0          # 已是开态，幂等
  # 先清掉自己的旧块（换镜像时会留下旧值）
  sed -i.bak "\|^${DEV_MISE_START}\$|,\|^${DEV_MISE_END}\$|d" "$DEV_MISE_CONF" && rm -f "$DEV_MISE_CONF.bak"

  local want="${DEV_MISE_MIRROR}https://github.com/"
  local have
  have=$(dev_mise_existing_value)

  if [[ -n "$have" && "$have" != "$want" ]]; then
    # ③ 冲突：用户自己写过别的 github.com 重写。再加一行就是重复键 ⇒ 整个文件失效。
    dev_mise_err "mise 配置里已有 github.com 的重写（-> $have），未覆盖。如要改用镜像，先手动删掉那一行：$DEV_MISE_CONF"
    return 1
  fi

  if [[ -n "$have" ]]; then
    # ③ 值相同但无 marker：这一行是用户自己写的，只是值恰好等于镜像。
    # 用 ADOPT 标记（不是自己的块），关闭时只摘标记、**保留那一行**——
    # 删掉别人的配置等于替用户做决定。
    awk -v start="$DEV_MISE_ADOPT_START" -v end="$DEV_MISE_ADOPT_END" '
      !done && $0 ~ /^[[:space:]]*["'"'"']https:\/\/github\.com\/["'"'"'][[:space:]]*=/ {
        print start; print; print end; done = 1; next
      }
      { print }
    ' "$DEV_MISE_CONF" > "$DEV_MISE_CONF.tmp" && mv "$DEV_MISE_CONF.tmp" "$DEV_MISE_CONF"
  else
    local block
    block=$(printf '%s\n%s = "%s"\n%s' "$DEV_MISE_START" "$DEV_MISE_KEY" "$want" "$DEV_MISE_END")
    if grep -qxF "$DEV_MISE_TABLE" "$DEV_MISE_CONF"; then
      # ② 表已存在：插到表头之后（第一次出现处），避免塞到文件末尾变成重复表。
      awk -v t="$DEV_MISE_TABLE" -v b="$block" '
        !done && $0 == t { print; print b; done = 1; next }
        { print }
      ' "$DEV_MISE_CONF" > "$DEV_MISE_CONF.tmp" && mv "$DEV_MISE_CONF.tmp" "$DEV_MISE_CONF"
    else
      # ① 表不存在：末尾新建段
      printf '\n%s\n%s\n' "$DEV_MISE_TABLE" "$block" >> "$DEV_MISE_CONF"
    fi
  fi

  # 写坏了必须当场报出来，而不是等用户下次 mise 报 TOML 错。
  # **必须用 MISE_GLOBAL_CONFIG_FILE 钉住刚写的那个文件**：裸跑
  # `mise settings url_replacements` 会按 cwd 向上发现配置，读到的可能是用户
  # 真实的 ~/.config/mise/config.toml（那里本来就有 github.com 重写）⇒ 永远返回
  # 成功，自检形同虚设（实测：往文件里塞坏 TOML 也不报错）。
  if ! MISE_GLOBAL_CONFIG_FILE="$DEV_MISE_CONF" mise settings url_replacements >/dev/null 2>&1; then
    dev_mise_err "mise 配置写入后无法解析，已回滚。检查 $DEV_MISE_CONF"
    dev_write_mise 0 >/dev/null 2>&1 || true
    return 1
  fi
}

# 关闭后若 [settings.url_replacements] 段已空（只剩表头与空行），删掉表头，
# 免得给用户留一张他从没写过的空表。
dev_mise_drop_empty_table() {
  [[ -f "$DEV_MISE_CONF" ]] || return 0
  awk -v t="$DEV_MISE_TABLE" '
    { lines[NR] = $0 }
    END {
      # 找表头行，判断到下一个表头/文件尾之间是否有非空非注释内容
      hdr = 0
      for (i = 1; i <= NR; i++) if (lines[i] == t) { hdr = i; break }
      if (!hdr) { for (i = 1; i <= NR; i++) print lines[i]; exit }
      body = 0
      for (i = hdr + 1; i <= NR; i++) {
        l = lines[i]
        if (l ~ /^\[/) break
        if (l ~ /^[[:space:]]*$/) continue
        body = 1; break
      }
      for (i = 1; i <= NR; i++) {
        if (!body && i == hdr) continue
        print lines[i]
      }
    }
  ' "$DEV_MISE_CONF" > "$DEV_MISE_CONF.tmp" && mv "$DEV_MISE_CONF.tmp" "$DEV_MISE_CONF"
}
