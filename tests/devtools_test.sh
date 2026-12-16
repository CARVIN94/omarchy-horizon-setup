#!/usr/bin/env bash
# horizon.setup — 开发环境开关测试。
#
# 核心闸门：**开关点击必须即时响应**，且 **hosts 写入绝非静默空转**。
#
# 历史教训（两个真 bug，都有对应闸门）：
#   ① 曾把「需要 root 的 hosts 写入」同步放进开关，polkit 认证不可靠 ⇒
#      面板 toggleProc 永远等不到输出，开关完全点不动。
#   ② 曾写成 `bash -c 'hst_write 1'`，新 shell 丢掉函数定义 ⇒
#      command not found 被 2>/dev/null 吞掉，pkexec/systemctl 从未被调用，
#      表现上像「权限框没弹出」。
# 两者都用桩件证明：成功路径必须真的触达提权动作；失败路径必须返回非 0
# 且给出可读原因，绝不允许「返回 0 却什么也没做」。
#
# 运行：bash tests/devtools_test.sh
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected=[$3] actual=[$2]"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export HST_FILE="$TMP/hosts"
export HST_SYS_UNIT="${HST_SYS_UNIT:-horizon-setup-hosts}"
export HST_SYS_BIN="$TMP/sys-bin/horizon-setup-hosts-refresh"
export HST_SYS_UNIT_DIR="$TMP/sys-unit"
mkdir -p "$HST_SYS_UNIT_DIR"
export PKEXEC_LOG="$TMP/pkexec.log"
export SYSTEMCTL_LOG="$TMP/systemctl.log"
: > "$PKEXEC_LOG"; : > "$SYSTEMCTL_LOG"

# 桩：记录调用。pkexec 再挂起（模拟权限框无人应答）。
mkdir -p "$TMP/bin"
cat > "$TMP/bin/pkexec" <<'STUB'
#!/usr/bin/env bash
echo called >> "$PKEXEC_LOG"
sleep 600
STUB
# 桩 systemctl：忠实模拟 root 侧 —— 收到 start <unit>@<inst>.service 就真跑
# 生成出来的刷新器（用 fixture 的 /etc/hosts 与 hosts 内容），这样断言「块是否
# 真的恢复」才是验真，而不是验一个只会 append 日志的空桩。
cat > "$TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$SYSTEMCTL_LOG"
if [ "${1:-}" = "start" ] && [[ "${2:-}" == *@*.service ]]; then
  inst="${2##*@}"; inst="${inst%.service}"
  HORIZON_HOSTS_PROBE=0 HORIZON_HOSTS_FILE="$HST_FILE" HORIZON_HOSTS_URL="file://$HST_FETCH" \
    /usr/bin/bash "$HST_REFRESH_SCRIPT" "$inst" >/dev/null 2>&1
fi
exit "${SYSTEMCTL_RC:-0}"
STUB
chmod +x "$TMP/bin/systemctl"
export PATH="$TMP/bin:$PATH"
export HST_FETCH="$TMP/hosts-src.txt"
export HST_REFRESH_SCRIPT="$TMP/refresh.sh"
# npm 层必须也指向临时文件：dev_write_npm_registry 会写 $HOME/.npmrc，
# 不隔离就会改到跑测试的人自己的 registry。
export DEV_NPMRC="$TMP/npmrc"
export DEV_REGION_ENV="$TMP/region-env.conf"

source "$ROOT/lib/hosts.sh"
source "$ROOT/lib/devtools.sh"
# 生成刷新器（与生产同一来源）
hst_refresh_script > "$HST_REFRESH_SCRIPT"
printf '20.205.243.166 github.com\n20.205.243.168 api.github.com\n' > "$HST_FETCH"

printf '\n=== 1. 开关即时响应（回归闸门：不被提权阻塞）===\n'
t0=$(date +%s)
dev_write_ghproxy 1 >/dev/null 2>&1
d=$(( $(date +%s) - t0 ))
[ "$d" -le 6 ] && ok "开启耗时 ${d}s（即时）" || bad "开启耗时 ${d}s —— 被提权阻塞"
dev_ghproxy_on && ok "开关状态为开（git 配置已写）" || bad "开关状态应为开"

printf '\n=== 2. hosts 未安装 ⇒ 失败要出声，且绝不回落 pkexec ===\n'
# 故意不装 root 侧
rm -rf "$TMP/sys-bin"
: > "$SYSTEMCTL_LOG"; : > "$PKEXEC_LOG"
err=$(dev_write_ghproxy 1 2>&1 >/dev/null)
if dev_ghproxy_on; then ok "hosts 失败不影响开关状态（git 已开）"; else bad "hosts 失败把开关带走了"; fi
echo "$err" | grep -q 'hosts-install-block' && ok "stderr 给出安装路径" || bad "stderr 缺安装指引" "$err"
eq "未安装时不调用 systemctl" "$(wc -l < "$SYSTEMCTL_LOG")" "0"
eq "未安装时不回落 pkexec" "$(wc -l < "$PKEXEC_LOG")" "0"

printf '\n=== 3. 已安装 ⇒ 真的触达 systemctl（防「静默空转」）===\n'
mkdir -p "$TMP/sys-bin"; printf '#!/bin/sh\n' > "$HST_SYS_BIN"; chmod +x "$HST_SYS_BIN"
printf '[Service]\nExecStart=%s %%i\n' "$HST_SYS_BIN" > "$HST_SYS_UNIT_DIR/${HST_SYS_UNIT}@.service"
printf '127.0.0.1 localhost\n%s\n1.2.3.4 github.com\n%s\n' "$HST_START" "$HST_END" > "$HST_FILE"
: > "$SYSTEMCTL_LOG"
dev_write_ghproxy 1 >/dev/null 2>&1
scalls=$(grep -c "^start ${HST_SYS_UNIT}@" "$SYSTEMCTL_LOG" 2>/dev/null || echo 0)
if [ "${scalls:-0}" -ge 1 ]; then
  ok "systemctl 真被调用（hosts 写入非空转）：$(head -1 "$SYSTEMCTL_LOG")"
else
  bad "systemctl 从未被调用 —— hosts 写入静默空转"
fi
# 仍然秒回
t0=$(date +%s); dev_write_ghproxy 1 >/dev/null 2>&1; d=$(( $(date +%s) - t0 ))
[ "$d" -le 6 ] && ok "已安装时开启仍耗时 ${d}s" || bad "已安装时耗时 ${d}s"

printf '\n=== 4. git 部分：写入与清除 ===\n'
eq "insteadOf 已写入" "$(git config --global --get "$DEV_GHPROXY_KEY")" "https://github.com/"
dev_write_ghproxy 0 >/dev/null 2>&1
if dev_ghproxy_on; then bad "关闭后应为关"; else ok "关闭后状态为关"; fi
eq "insteadOf 已清除" "$(git config --global --get "$DEV_GHPROXY_KEY" 2>/dev/null || echo -)" "-"
dev_write_ghproxy 1 >/dev/null 2>&1

printf '\n=== 5. 开关状态只看 git（不因 hosts 缺失而假关）===\n'
if dev_ghproxy_on; then ok "开关状态为开" || true; else bad "开关误判为关"; fi
hst_on && ok "hosts 块存在" || bad "hosts 块应存在"


printf '\n=== 6. 回归闸门：关了必须能开回来（off → on 恢复 hosts 块）===\n'
# 真 bug：ON 分支曾用 hst_refresh 抄近路，而 hst_refresh 首行
# `hst_on || return 0` 会让它在「块已被 OFF 删掉」时直接空转 ⇒ 关了就开不回。
mkdir -p "$TMP/sys-bin"; printf '#!/bin/sh\n' > "$HST_SYS_BIN"; chmod +x "$HST_SYS_BIN"
printf '[Service]\nExecStart=%s %%i\n' "$HST_SYS_BIN" > "$HST_SYS_UNIT_DIR/${HST_SYS_UNIT}@.service"

# 刷新器必须非空（曾在 source 之前生成 ⇒ 空文件 ⇒ 桩空转，测试假绿）
[ -s "$HST_REFRESH_SCRIPT" ] && ok "刷新器已生成（非空）" || bad "刷新器为空文件"
# 从「确定无块」起，避免沿用上一段留下的状态造成假绿
printf '127.0.0.1 localhost\n' > "$HST_FILE"
if hst_on; then bad "前置条件错：块本不该存在"; else ok "起点无块"; fi

# 初次 ON：块必须真的出现
dev_write_ghproxy 1 >/dev/null 2>&1
if hst_on; then ok "初次 ON 后块已写入"; else bad "初次 ON 后块不存在"; fi

# OFF：块必须被删掉
: > "$SYSTEMCTL_LOG"
dev_write_ghproxy 0 >/dev/null 2>&1
if hst_on; then bad "OFF 后块仍存在（没删掉）"; else ok "OFF 后块已移除"; fi
eq "OFF 调的是 @off" "$(grep -c "@off.service" "$SYSTEMCTL_LOG" 2>/dev/null || echo 0)" "1"

# ON：块必须回来（这就是被 bug 卡死的那一步）
: > "$SYSTEMCTL_LOG"
dev_write_ghproxy 1 >/dev/null 2>&1
if hst_on; then
  ok "OFF 后再 ON，块已恢复"
else
  bad "OFF 后再 ON，块没有恢复 —— 开关开不回来"
fi
eq "ON 调的是 @on（不是 @refresh）" "$(grep -c "@on.service" "$SYSTEMCTL_LOG")" "1"
eq "ON 没有误用 @refresh" "$(grep -c "@refresh.service" "$SYSTEMCTL_LOG")" "0"
# 开关状态本身也必须是开
if dev_ghproxy_on; then ok "开关状态为开"; else bad "开关状态应为开"; fi

# 在隔离环境里问 mise 读到什么。**必须 cd 进 TMP**：mise 的配置发现会从 cwd
# 向上找，cwd 在 $HOME 下时会读到真实的 ~/.config/mise/config.toml —— 测试就会
# 拿用户的真实配置当断言对象（实测在插件目录里跑就假红：关闭后仍读到 github.com）。
mise_isolated() {
  ( cd "$TMP" && XDG_CONFIG_HOME="$TMP" mise settings url_replacements 2>&1 )
}
# 能否解析。TOML 坏了 mise 打的是 **WARN "Error loading settings file … TOML parse
# error"**，然后才回落成 "Setting … is not set"（也是 ERROR）。所以只查 ERROR 抓不到
# 解析失败 —— 必须查 "parse error" 与 "Error loading"。
mise_parses() { ! mise_isolated | grep -qE 'parse error|Error loading'; }

printf '\n=== 7. mise 换源：写入 / 幂等 / 清除 ===\n'
export DEV_MISE_CONF="$TMP/mise/config.toml"
mkdir -p "$TMP/mise"
printf '[tools]\nnode = "latest"\n\n[settings.upgrade]\n' > "$DEV_MISE_CONF"

if dev_mise_on; then bad "初始应为关"; else ok "初始为关"; fi
dev_write_mise 1
if dev_mise_on; then ok "开启后状态为开"; else bad "开启后应为开"; fi
grep -qF '"https://github.com/" = "https://ghfast.top/https://github.com/"' "$DEV_MISE_CONF" \
  && ok "映射已写入" || bad "映射未写入"
grep -qxF '[settings.url_replacements]' "$DEV_MISE_CONF" \
  && ok "已建表" || bad "未建表"
# 幂等：重复开启不产生第二份块
dev_write_mise 1
eq "重复开启不重复插入" "$(grep -c '^# horizon.setup:mise-mirror$' "$DEV_MISE_CONF")" "1"
# [tools] 必须活着
grep -q '^node = "latest"' "$DEV_MISE_CONF" && ok "[tools] 未被破坏" || bad "[tools] 被破坏"
dev_write_mise 0
if dev_mise_on; then bad "关闭后应为关"; else ok "关闭后状态为关"; fi
grep -q 'horizon.setup:mise-mirror' "$DEV_MISE_CONF" && bad "块未清除" || ok "块已清除"
grep -q '^node = "latest"' "$DEV_MISE_CONF" && ok "关闭后 [tools] 仍完好" || bad "关闭后 [tools] 被破坏"

printf '\n=== 8. 闸门：已有同名表时绝不追加第二个（会 TOML 崩掉整个配置）===\n'
# 真 bug 风险：天真实现会在文件末尾再写一个 [settings.url_replacements]，
# TOML 报 duplicate key ⇒ 整个 config.toml 失效，连 [tools] 一起丢。
cat > "$DEV_MISE_CONF" <<'EOT'
[tools]
node = "latest"

[settings.url_replacements]
"https://example.com/" = "https://other.example/"

[settings.upgrade]
EOT
dev_write_mise 1
eq "同名表仍只有一个" "$(grep -cxF '[settings.url_replacements]' "$DEV_MISE_CONF")" "1"
grep -qF '"https://example.com/" = "https://other.example/"' "$DEV_MISE_CONF" \
  && ok "用户已有条目未丢失" || bad "用户条目丢失"
# 用 mise 自己解析，证明文件没被写坏
mise_parses \
  && ok "mise 能解析（配置未失效）" || bad "mise 解析失败 —— 配置被写坏"
dev_write_mise 0
grep -qF '"https://example.com/" = "https://other.example/"' "$DEV_MISE_CONF" \
  && ok "关闭后用户条目仍在" || bad "关闭误删用户条目"
mise_isolated | grep -q 'github.com' \
  && bad "关闭后镜像仍在" || ok "关闭后镜像已移除"

printf '\n=== 9. 表在文件末尾（无后续段）===\n'
printf '[tools]\nnode = "latest"\n\n[settings.url_replacements]\n"https://example.com/" = "https://other.example/"\n' > "$DEV_MISE_CONF"
dev_write_mise 1
eq "仍只有一个同名表" "$(grep -cxF '[settings.url_replacements]' "$DEV_MISE_CONF")" "1"
mise_parses \
  && ok "mise 能解析（表在末尾）" || bad "表在末尾时写坏"

printf '\n=== 10. 空文件 ===\n'
: > "$DEV_MISE_CONF"
dev_write_mise 1
if dev_mise_on; then ok "空文件也能开启"; else bad "空文件开启失败"; fi
mise_parses \
  && ok "空文件写入后可解析" || bad "空文件写入后解析失败"

printf '\n=== 11. 闸门：已有同值但无 marker ⇒ 收编，关闭时保留用户那行 ===\n'
# 真 bug 风险：用户可能自己写过同样的映射（换过源又换回来）。
# 天真实现会再加一行 ⇒ duplicate key；或关闭时把用户那行一起删掉。
cat > "$DEV_MISE_CONF" <<'EOT'
[tools]
node = "latest"

[settings.url_replacements]
"https://github.com/" = "https://ghfast.top/https://github.com/"
EOT
dev_write_mise 1
eq "收编后仍只有一行映射" "$(grep -c '^"https://github.com/"' "$DEV_MISE_CONF")" "1"
mise_parses \
  && ok "收编后可解析" || bad "收编后解析失败"
dev_write_mise 0
grep -qF '"https://github.com/" = "https://ghfast.top/https://github.com/"' "$DEV_MISE_CONF" \
  && ok "关闭后用户原有那行仍在" || bad "关闭误删用户原有的行"
grep -q 'horizon.setup:mise-mirror' "$DEV_MISE_CONF" \
  && bad "关闭后仍留有 marker" || ok "关闭后 marker 已摘"

printf '\n=== 12. 闸门：用户已配了别的镜像 ⇒ 拒绝覆盖，不制造重复键 ===\n'
cat > "$DEV_MISE_CONF" <<'EOT'
[tools]
node = "latest"

[settings.url_replacements]
"https://github.com/" = "https://user-own-mirror.example/"
EOT
if dev_write_mise 1 2>/dev/null; then bad "冲突时应拒绝"; else ok "冲突时拒绝写入"; fi
grep -qF 'https://user-own-mirror.example/' "$DEV_MISE_CONF" \
  && ok "用户配置未被覆盖" || bad "用户配置被覆盖了"
eq "未制造第二行" "$(grep -c '^"https://github.com/"' "$DEV_MISE_CONF")" "1"
mise_parses \
  && ok "冲突后配置仍可解析" || bad "冲突后配置失效"

printf '\n=== 13. npm 开关：中国版接管时必须判「已换源」且拒绝写入 ===\n'
# 中国版把 registry 写进 /etc/environment.d（systemd 用户环境变量），而 npm 的
# 配置优先级是 env > 用户 .npmrc。所以：
#   ① 状态必须显示「已换源」——镜像确实在生效，哪怕 ~/.npmrc 干净；
#   ② 写入必须被拒绝并说明——能点却毫无作用的开关比报错更糟。
rm -f "$DEV_NPMRC" "$DEV_REGION_ENV"
printf 'NPM_CONFIG_REGISTRY=https://registry.npmmirror.com/\n' > "$DEV_REGION_ENV"
dev_npm_on && ok "接管时状态为「已换源」" || bad "接管时状态误判为关"
dev_npm_region_env_on && ok "识别出中国版接管" || bad "未识别中国版接管"
if dev_write_npm_registry 0 2>/dev/null; then bad "接管时应拒绝写入"; else ok "接管时拒绝写入"; fi
eq "拒绝后未碰 ~/.npmrc" "$([ -f "$DEV_NPMRC" ] && echo 1 || echo 0)" "0"

# 关闭接管（全球版）后开关恢复可用
rm -f "$DEV_REGION_ENV"
dev_npm_on && bad "无接管时状态不应为开" || ok "无接管且 .npmrc 干净 → 关"
dev_write_npm_registry 1 >/dev/null 2>&1
dev_npm_on && ok "全球版下开关可正常开启" || bad "全球版下开关失效"
eq "确实写进 .npmrc" "$(grep -c '^registry=https://registry.npmmirror.com$' "$DEV_NPMRC")" "1"
dev_write_npm_registry 0 >/dev/null 2>&1
dev_npm_on && bad "关闭后仍判开" || ok "关闭后判关"

# 接管文件存在但不含该变量（如只配了别的镜像变量）→ 不算接管，开关可用
printf 'GOPROXY=https://goproxy.cn,direct\n' > "$DEV_REGION_ENV"
dev_npm_region_env_on && bad "误把无关变量当作接管" || ok "无关变量不算接管"

printf '\n---------------------------------------\n'
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
