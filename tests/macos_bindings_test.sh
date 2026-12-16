#!/usr/bin/env bash
# horizon.setup — Mac 快捷键桥接块的生成与升级语义测试。
#
# 全部在临时目录 + 桩件里跑，不碰 ~/.config/hypr，不调用真实 hyprctl。
# 运行：bash tests/macos_bindings_test.sh
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected=[$3] actual=[$2]"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 桩：hyprctl 只需 version/getoption 可用，reload 无副作用。
# getoption 恒回 altwin:swap_alt_win：让 mac_keys_on 的 kb_options 一关恒真，
# 就绪判定只剩「三个标记块是否齐备」可观察（mac_bool_on 仍因非 bool 而为假）。
mkdir -p "$TMP/bin"
cat > "$TMP/bin/hyprctl" <<'STUB'
#!/bin/sh
case "${1:-}" in
  version)   echo "Hyprland, stub"; exit 0 ;;
  getoption) echo "str: altwin:swap_alt_win"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/hyprctl"

export PATH="$TMP/bin:$PATH"
export MAC_BIND="$TMP/bindings.lua"
export MAC_INPUT="$TMP/input.lua"

# shellcheck source=../lib/macos.sh
source "$ROOT/lib/macos.sh"

write() { printf '%s\n' "$@" > "$MAC_BIND"; }
count() { grep -c "$1" "$MAC_BIND" 2>/dev/null || true; }

printf '\n=== 1. 开启后写入的绑定内容 ===\n'
write 'o.bind("SUPER + RETURN", "Terminal", "foot")'
mac_write_textedit_bindings 1 >/dev/null 2>&1

eq "块标记成对出现" "$(count '^-- horizon.setup:textedit-key$')/$(count '^-- horizon.setup:textedit-key-end$')" "1/1"
# 回归闸门（曾误判）：Cmd+W 在 macOS 是「关标签页/文档」，应发 Ctrl+W 给应用。
# 一度被误改为「交还 Omarchy 原生 window.close()」，那会把关标签变成杀整个
# 应用，属语义错误。此处锁定为 Ctrl+W。
eq "Cmd+W 接管为发 Ctrl+W（关标签）" "$(count 'bridge_app("SUPER + W", "CTRL", "W")')" "1"
# 且 W 绝不能绑成 WM 关窗动作
eq "Cmd+W 不是 WM 关窗" "$(grep -c 'o.bind("SUPER + W"' "$MAC_BIND")" "0"
# Cmd+Q 不再由本插件绑：Omarchy 4.5.0 起 tiling.lua:4 原生提供 SUPER+Q 关窗。
# 再绑一条会让 hyprctl binds 里出现两条 Close window（实测踩过），故必须为 0。
eq "不再自绑 SUPER+Q（交还 Omarchy 原生）" "$(count 'SUPER + Q')" "0"
# 同理 Cmd+A：clipboard.lua:45 原生提供 SUPER+A 全选。
eq "不再自绑 SUPER+A（交还 Omarchy 原生）" "$(count 'SUPER + A')" "0"

printf '\n=== 2. 幂等：重复开启不累积 ===\n'
for _ in 1 2 3; do mac_write_textedit_bindings 1 >/dev/null 2>&1; done
eq "重复开启后块仍唯一" "$(count '^-- horizon.setup:textedit-key$')" "1"
eq "重复开启后 SUPER+Q 仍为 0 条" "$(count 'SUPER + Q')" "0"

printf '\n=== 3. 关闭：块消失且不动既有绑定 ===\n'
mac_write_textedit_bindings 0 >/dev/null 2>&1
eq "关闭后无块残留" "$(count 'horizon.setup:textedit-key')" "0"
eq "既有绑定保留" "$(count 'SUPER + RETURN')" "1"

printf '\n=== 4. 升级：旧块必须被新内容替换 ===\n'
# 这是关键路径——块由用户上次开启时写下，内容可能已过时。
# 若实现成「块存在就跳过」，老用户永远拿不到修复。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:textedit-key' \
      '-- 旧版本（rev 4）：自带 SUPER+Q 关窗与 SUPER+A 全选，与上游重复' \
      'o.bind("SUPER + Q", "Close window", hl.dsp.window.close())' \
      'bridge_app("SUPER + Q", "CTRL", "Q")' \
      '-- horizon.setup:textedit-key-end'
mac_write_textedit_bindings 1 >/dev/null 2>&1
eq "旧块残留的 SUPER+Q 已清除" "$(count 'SUPER + Q')" "0"
# W 的正确语义（发 Ctrl+W）在升级后仍应存在
eq "升级后保留 Cmd+W 发 Ctrl+W" "$(count 'bridge_app("SUPER + W", "CTRL", "W")')" "1"
eq "升级后不再出现 window.close()" "$(count 'window.close()')" "0"
eq "升级后块仍唯一" "$(count '^-- horizon.setup:textedit-key$')" "1"
eq "升级未破坏既有绑定" "$(count 'SUPER + RETURN')" "1"

printf '\n=== 5. 生成的 Lua 可被解释器解析并注册正确绑定 ===\n'
if command -v lua >/dev/null 2>&1; then
  cat > "$TMP/sim.lua" <<'SIM'
local binds, unbinds = {}, {}
o = { bind = function(keys, desc, fn) binds[#binds+1] = { k = keys, d = desc, f = fn } end }
hl = {
  unbind = function(c) unbinds[#unbinds+1] = c end,
  dispatch = function(t) _G.sent = t end, timer = function() end,
  dsp = { send_key_state = function(t) return t end, window = { close = function() end } },
  get_active_window = function() return nil end,
}
dofile(os.getenv("SIM_BIND"))
local hasQ, hasW, wSendsCtrlW = false, false, false
local hasR, rSendsCtrlR = false, false
local tSendsCtrlShiftT = false
for _, b in ipairs(binds) do
  if b.k:find("SUPER %+ Q") and b.d:find("Close window") then hasQ = true end
  if b.k:find("SUPER %+ W") and b.d:find("macOS app action") then hasW = true end
  if b.k == "SUPER + R" and b.d:find("macOS app action") then hasR = true end
end
-- 触发 W，确认它发的是 Ctrl+W（关标签）而非 WM 关窗
for _, b in ipairs(binds) do
  if b.k == "SUPER + W" then
    _G.sent = nil
    b.f()
    local s = _G.sent
    if type(s) == "table" and s.mods == "CTRL" and s.key == "W" then wSendsCtrlW = true end
  end
end
-- 触发 R，确认它发的是 Ctrl+R（刷新），而非交给 WM 或别的键
for _, b in ipairs(binds) do
  if b.k == "SUPER + R" then
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL" and v.key == "R" then rSendsCtrlR = true end
  end
end
-- 触发 Shift+T，确认它发的是 Ctrl+Shift+T（恢复关闭的标签页）
for _, b in ipairs(binds) do
  if b.k == "SUPER + SHIFT + T" then
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL+SHIFT" and v.key == "T" then tSendsCtrlShiftT = true end
  end
end
-- 触发 Slash，确认它发的是 Ctrl+SLASH（注释/取消注释），且不再触发显示器缩放
local slashSendsCtrlSlash, slashIsScaling = false, false
for _, b in ipairs(binds) do
  if b.k == "SUPER + SLASH" then
    if b.d and (b.d:find("scaling") or b.d:find("scaling")) then slashIsScaling = true end
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL" and v.key == "SLASH" then slashSendsCtrlSlash = true end
  end
end
-- SUPER+Q 必须**没有**被本插件注册：Omarchy 4.5.0 起 tiling.lua:4 原生提供，
-- 再绑一条就是同键两条 Close window。
print(hasQ and "Q_STILL_BOUND" or "Q_ABSENT")
print(wSendsCtrlW and "W_SENDS_CTRL_W" or "W_WRONG")
print(hasR and "R_OK" or "R_MISSING")
print(rSendsCtrlR and "R_SENDS_CTRL_R" or "R_WRONG")
print(tSendsCtrlShiftT and "T_SENDS_CTRL_SHIFT_T" or "T_WRONG")
print(slashSendsCtrlSlash and "SLASH_SENDS_CTRL_SLASH" or "SLASH_WRONG")
print(slashIsScaling and "SLASH_STILL_SCALING" or "SLASH_NOT_SCALING")
-- Cmd+Delete 必须发 Ctrl+K（删到行尾）；与 Cmd+Backspace 的 Ctrl+U（删到行首）成对，
-- 两者若互换就是「删错方向」，故分别断言。
local delSendsCtrlK, bsSendsCtrlU = false, false
for _, b in ipairs(binds) do
  if b.k == "SUPER + DELETE" then
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL" and v.key == "K" then delSendsCtrlK = true end
  end
  if b.k == "SUPER + BACKSPACE" then
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL" and v.key == "U" then bsSendsCtrlU = true end
  end
end
print(delSendsCtrlK and "DELETE_SENDS_CTRL_K" or "DELETE_WRONG")
print(bsSendsCtrlU and "BACKSPACE_SENDS_CTRL_U" or "BACKSPACE_WRONG")
-- Cmd+Shift+V 必须发 Ctrl+Shift+V（纯文本粘贴）
local shiftVSendsCtrlShiftV = false
for _, b in ipairs(binds) do
  if b.k == "SUPER + SHIFT + V" then
    _G.sent = nil
    b.f()
    local v = _G.sent
    if type(v) == "table" and v.mods == "CTRL+SHIFT" and v.key == "V" then shiftVSendsCtrlShiftV = true end
  end
end
print(shiftVSendsCtrlShiftV and "SHIFT_V_SENDS_CTRL_SHIFT_V" or "SHIFT_V_WRONG")
print("BINDING_TOTAL=" .. #binds)
SIM
  out=$(SIM_BIND="$MAC_BIND" lua "$TMP/sim.lua" 2>&1)
  grep -q Q_ABSENT <<<"$out" && ok "Lua 解析通过且未自绑 SUPER+Q（交还上游）" || bad "Lua 模拟失败" "$out"
  grep -q W_SENDS_CTRL_W <<<"$out" && ok "Cmd+W 实际发送 Ctrl+W（关标签）" || bad "Cmd+W 语义错误" "$out"
  grep -q R_OK <<<"$out" && ok "SUPER+R 已注册为应用动作" || bad "SUPER+R 未注册" "$out"
  grep -q R_SENDS_CTRL_R <<<"$out" && ok "Cmd+R 实际发送 Ctrl+R（刷新）" || bad "Cmd+R 语义错误" "$out"
  grep -q T_SENDS_CTRL_SHIFT_T <<<"$out" && ok "Cmd+Shift+T 实际发送 Ctrl+Shift+T（恢复关闭的页面）" || bad "Cmd+Shift+T 语义错误" "$out"
  grep -q SLASH_SENDS_CTRL_SLASH <<<"$out" && ok "Cmd+/ 实际发送 Ctrl+SLASH（注释）" || bad "Cmd+/ 语义错误" "$out"
  grep -q SLASH_NOT_SCALING <<<"$out" && ok "Cmd+/ 不再落在显示器缩放上" || bad "Cmd+/ 仍是缩放动作" "$out"
  grep -q DELETE_SENDS_CTRL_K <<<"$out" && ok "Cmd+Delete 实际发送 Ctrl+K（删到行尾）" || bad "Cmd+Delete 语义错误" "$out"
  grep -q BACKSPACE_SENDS_CTRL_U <<<"$out" && ok "Cmd+Backspace 实际发送 Ctrl+U（删到行首）" || bad "Cmd+Backspace 语义错误" "$out"
  grep -q SHIFT_V_SENDS_CTRL_SHIFT_V <<<"$out" && ok "Cmd+Shift+V 实际发送 Ctrl+Shift+V（纯文本粘贴）" || bad "Cmd+Shift+V 语义错误" "$out"
  total=$(grep -oE 'BINDING_TOTAL=[0-9]+' <<<"$out" | cut -d= -f2)
  # 20 = 本插件 19（文本编辑 9：含 Cmd+Delete / Cmd+Slash；应用动作 10）
  #    + 文件里既有的 SUPER+RETURN 1 条（模拟用户自己的绑定，必须被保留）。
  # 原为 21：1.7.0 把 SUPER+Q（关窗）与 SUPER+A（全选）交还上游后减 2，
  # 其中 SUPER+A 在另一个块里，不在本文件统计范围，故只减 Q 这一条。
  eq "注册绑定总数（本插件 19 + 既有 1）" "${total:-0}" "20"
else
  ok "跳过 Lua 语义断言（无 lua 解释器）"
fi

printf '\n=== 6. input.lua 标记块（keys/scroll 共用）幂等 ===\n'
: > "$MAC_INPUT"
mac_write_input_block 1 1 >/dev/null 2>&1
mac_write_input_block 1 1 >/dev/null 2>&1
eq "input 块不累积" "$(grep -c '^-- horizon.setup:macos-keys$' "$MAC_INPUT")" "1"
eq "kb_options 只写一次" "$(grep -c 'kb_options' "$MAC_INPUT")" "1"
mac_write_input_block 0 1 >/dev/null 2>&1
eq "关 keys 后仍保留 natural_scroll" "$(grep -c 'natural_scroll' "$MAC_INPUT")" "2"
eq "关闭后 kb_options 已移除" "$(grep -c 'kb_options' "$MAC_INPUT")" "0"


printf '\n=== 7. Cmd+R：终端分流（焦点是终端时不该发 Ctrl+R）===\n'
# 终端里 Ctrl+R 是 bash 反查历史（reverse-i-search），macOS 同样是 Ctrl+R，
# 所以焦点在终端时**不桥接**、保留终端原生行为 —— 与 W/S 同一理由。
if command -v lua >/dev/null 2>&1; then
  cat > "$TMP/sim_term.lua" <<'SIM'
local binds = {}
o = { bind = function(keys, desc, fn) binds[#binds+1] = { k = keys, f = fn } end }
hl = {
  unbind = function() end,
  dispatch = function(t) _G.sent = t end, timer = function() end,
  dsp = { send_key_state = function(t) return t end, window = { close = function() end } },
  -- 焦点窗口带 terminal 标签 ⇒ active_is_terminal() 应为 true
  get_active_window = function() return { tags = { "terminal" } } end,
}
dofile(os.getenv("SIM_BIND"))
for _, b in ipairs(binds) do
  if b.k == "SUPER + R" then
    _G.sent = nil
    b.f()
    if _G.sent ~= nil then print("R_SENT_IN_TERMINAL") else print("R_SKIPPED_IN_TERMINAL") end
  end
end
SIM
  o2=$(SIM_BIND="$MAC_BIND" lua "$TMP/sim_term.lua" 2>&1)
  grep -q R_SKIPPED_IN_TERMINAL <<<"$o2" \
    && ok "终端焦点下 Cmd+R 不发键（保留 Ctrl+R 反查）" \
    || bad "终端焦点下仍发了键" "$o2"
else
  ok "跳过终端分流断言（无 lua 解释器）"
fi

printf '\n=== 8. 音量三键 Super+F10/F11/F12（Mac 顶排语义）===\n'
# 关键契约：F10=静音、F11=减、F12=增，且动作走 Omarchy 自带音量命令
# （与 XF86 媒体键同源，带 OSD），锁屏可用、减/增可长按连调。
mac_write_media_bindings 1 >/dev/null 2>&1
eq "媒体块成对出现" "$(count '^-- horizon.setup:media-key$')/$(count '^-- horizon.setup:media-key-end$')" "1/1"
eq "F10 = 静音（mute-toggle）" "$(count 'o.bind("SUPER + F10", "Mute", "omarchy-audio-output-volume mute-toggle"')" "1"
eq "F11 = 音量减（lower）" "$(count 'o.bind("SUPER + F11", "Volume down", "omarchy-audio-output-volume lower"')" "1"
eq "F12 = 音量增（raise）" "$(count 'o.bind("SUPER + F12", "Volume up", "omarchy-audio-output-volume raise"')" "1"
# 方向不能反（F11/F12 若互换会「按加变减」）：lower 必须只在 F11 行、raise 只在 F12 行
eq "lower 只出现在 F11 行" "$(grep -c 'F11", "Volume down", "omarchy-audio-output-volume lower' "$MAC_BIND")" "1"
eq "raise 只出现在 F12 行" "$(grep -c 'F12", "Volume up", "omarchy-audio-output-volume raise' "$MAC_BIND")" "1"
eq "三键均锁定锁屏可用" "$(grep -c 'locked = true' "$MAC_BIND")" "3"
eq "减/增支持长按连调" "$(grep -c 'repeating = true' "$MAC_BIND")" "2"

printf '\n=== 8b. 音量块幂等 / 关闭 / 升级 ===\n'
for _ in 1 2 3; do mac_write_media_bindings 1 >/dev/null 2>&1; done
eq "重复开启后块仍唯一" "$(count '^-- horizon.setup:media-key$')" "1"
eq "F10 仍只一条" "$(count 'SUPER + F10')" "1"
# 升级路径：块由上次开启写下，内容可能过时——必须整块重写而非跳过
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:media-key' \
      '-- 旧版本：F11/F12 方向写反' \
      'o.bind("SUPER + F11", "Volume up", "omarchy-audio-output-volume raise", { locked = true })' \
      'o.bind("SUPER + F12", "Volume down", "omarchy-audio-output-volume lower", { locked = true })' \
      '-- horizon.setup:media-key-end'
mac_write_media_bindings 1 >/dev/null 2>&1
eq "升级后旧的反向绑定已清除" "$(grep -c 'F11", "Volume up"' "$MAC_BIND")" "0"
eq "升级后 F11 为减" "$(count 'o.bind("SUPER + F11", "Volume down", "omarchy-audio-output-volume lower"')" "1"
eq "升级后块仍唯一" "$(count '^-- horizon.setup:media-key$')" "1"
mac_write_media_bindings 0 >/dev/null 2>&1
eq "关闭后媒体块消失" "$(count 'horizon.setup:media-key')" "0"
eq "关闭后既有绑定保留" "$(count 'SUPER + RETURN')" "1"

if command -v lua >/dev/null 2>&1; then
  mac_write_media_bindings 1 >/dev/null 2>&1
  cat > "$TMP/sim_media.lua" <<'SIM'
local binds = {}
o = { bind = function(keys, desc, cmd, opts) binds[#binds+1] = { k = keys, d = desc, c = cmd, o = opts } end }
hl = { unbind = function() end, dispatch = function() end, timer = function() end,
       dsp = { send_key_state = function(t) return t end, window = { close = function() end } },
       get_active_window = function() return nil end }
dofile(os.getenv("SIM_BIND"))
local seen, media = {}, 0
for _, b in ipairs(binds) do
  if b.k:match("^SUPER %+ F1[012]$") then media = media + 1 end
  if b.k == "SUPER + F10" then
    seen.mute = (b.d == "Mute" and b.c == "omarchy-audio-output-volume mute-toggle" and b.o and b.o.locked == true)
  elseif b.k == "SUPER + F11" then
    seen.down = (b.c == "omarchy-audio-output-volume lower" and b.o and b.o.repeating == true and b.o.locked == true)
  elseif b.k == "SUPER + F12" then
    seen.up = (b.c == "omarchy-audio-output-volume raise" and b.o and b.o.repeating == true and b.o.locked == true)
  end
end
print(seen.mute and "MUTE_OK" or "MUTE_BAD")
print(seen.down and "DOWN_OK" or "DOWN_BAD")
print(seen.up and "UP_OK" or "UP_BAD")
-- 只数 F10..F12：同文件里还有插件外的既有绑定（如 SUPER+RETURN），不该被媒体块吞掉
print("MEDIA_BINDS=" .. media)
print("OTHER_BINDS=" .. (#binds - media))
SIM
  o3=$(SIM_BIND="$MAC_BIND" lua "$TMP/sim_media.lua" 2>&1)
  grep -q MUTE_OK <<<"$o3" && ok "Lua：F10 注册为静音（locked）" || bad "Lua：F10 静音注册错误" "$o3"
  grep -q DOWN_OK <<<"$o3" && ok "Lua：F11 注册为减音（locked+repeating）" || bad "Lua：F11 注册错误" "$o3"
  grep -q UP_OK <<<"$o3" && ok "Lua：F12 注册为增音（locked+repeating）" || bad "Lua：F12 注册错误" "$o3"
  eq "恰好注册 F10/F11/F12 三条" "$(grep -oE 'MEDIA_BINDS=[0-9]+' <<<"$o3" | cut -d= -f2)" "3"
  eq "同文件既有绑定仍在（未被吞）" "$(grep -oE 'OTHER_BINDS=[0-9]+' <<<"$o3" | cut -d= -f2)" "1"
else
  ok "跳过 Lua 语义断言（无 lua 解释器）"
fi

printf '\n=== 9. keys 就绪判定要求「kb_options + 文本编辑 + 音量 + 截图」齐备 ===\n'
kstat() { if mac_keys_on; then echo 1; else echo 0; fi; }
kstat_of_screenshot() { if mac_screenshot_on; then echo 1; else echo 0; fi; }
write 'o.bind("SUPER + RETURN", "Terminal", "foot")'
eq "仅默认绑定 → 未就绪" "$(kstat)" "0"
mac_write_textedit_bindings 1 >/dev/null 2>&1
eq "缺音量块 → 未就绪（老用户需按一次开关重建）" "$(kstat)" "0"
mac_write_media_bindings 1 >/dev/null 2>&1
eq "缺截图块 → 未就绪" "$(kstat)" "0"
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "四件套齐备 → 就绪" "$(kstat)" "1"
mac_write_media_bindings 0 >/dev/null 2>&1
eq "拆掉音量块 → 未就绪" "$(kstat)" "0"

printf '\n=== 9b. 旧版文本编辑块（标记在、缺 Cmd+Shift+T）必须判未就绪 ===\n'
# 这是本轮的升级闸门：老用户手上有上一版写下的 textedit 块，标记齐全但内容过时。
# 若就绪判定只看标记，面板就显示「开」，用户永远拿不到新加的 Cmd+Shift+T。
# 旧块里带的是上一版最后一条绑定（Cmd+Shift+Z），故以此模拟。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:textedit-key' \
      '-- 旧版本：只有到 Cmd+Shift+Z 为止的桥接' \
      'bridge_app("SUPER + W", "CTRL", "W")' \
      'bridge_app("SUPER + SHIFT + Z", "CTRL+SHIFT", "Z")' \
      '-- horizon.setup:textedit-key-end'
mac_write_media_bindings 1 >/dev/null 2>&1
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "旧内容块 → 未就绪（面板显示「关」，按一次即重建）" "$(kstat)" "0"
mac_write_textedit_bindings 1 >/dev/null 2>&1
eq "重建后 → 就绪" "$(kstat)" "1"
eq "重建后旧块无残留（仍唯一）" "$(count '^-- horizon.setup:textedit-key$')" "1"
eq "重建后 Cmd+Shift+T 已写入" "$(count 'bridge_app("SUPER + SHIFT + T", "CTRL+SHIFT", "T")')" "1"

printf '\n=== 9c. 版本戳升级：rev 3 旧块必须判未就绪（新增 Cmd+Delete / Cmd+Shift+V）===\n'
# 与 9b 同一套闸门，但用真实版本号而非「缺内容」模拟：块内容看起来完整
# （含 rev 3 的全部桥接），只有版本号是旧的。若判定只看标记与旧版本号，
# 老用户永远拿不到本轮新增的两条绑定。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:textedit-key' \
      '-- horizon.setup:textedit-key-rev 3' \
      'bridge_app("SUPER + SHIFT + T", "CTRL+SHIFT", "T")' \
      '-- horizon.setup:textedit-key-end'
mac_write_media_bindings 1 >/dev/null 2>&1
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "rev 3 旧块 → 未就绪" "$(kstat)" "0"
mac_write_textedit_bindings 1 >/dev/null 2>&1
eq "重建后 → 就绪" "$(kstat)" "1"
eq "重建后版本戳为 5" "$(count '^-- horizon.setup:textedit-key-rev 5$')" "1"
eq "重建后 Cmd+Delete 已写入" "$(count 'bridge("SUPER + DELETE", "CTRL", "K")')" "1"
eq "重建后 Cmd+Shift+V 已写入" "$(count 'bridge_app("SUPER + SHIFT + V", "CTRL+SHIFT", "V")')" "1"

printf '\n=== 9d. rev 4 旧块（自带 SUPER+Q / SUPER+A）必须判未就绪 ===\n'
# 这是 1.7.0 的升级闸门：rev 4 的块内容看起来完整，但里面绑了 Omarchy 4.5.0
# 起原生就有的 SUPER+Q 与 SUPER+A。若判定只看标记，老用户会一直挂着同键两条，
# 且永远拿不到清理。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:textedit-key' \
      '-- horizon.setup:textedit-key-rev 4' \
      'o.bind("SUPER + Q", "Close window", hl.dsp.window.close())' \
      '-- horizon.setup:textedit-key-end'
mac_write_media_bindings 1 >/dev/null 2>&1
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "rev 4 旧块 → 未就绪" "$(kstat)" "0"
mac_write_textedit_bindings 1 >/dev/null 2>&1
eq "重建后 → 就绪" "$(kstat)" "1"
eq "重建后 SUPER+Q 已消失" "$(count 'SUPER + Q')" "0"

printf '\n=== 9e. 遗留块清理：只清全选块，剪贴板块必须留着 ===\n'
# 1.6.x 及更早版本写过的全选块：SUPER+A 上游已有，留着就是同键两条绑定，
# 且删了开关之后用户没有任何入口能关掉它 —— 只能由代码主动清。
#
# 剪贴板块**相反**：Super+Alt+C 是本插件自己的键位，上游的 Super+Ctrl+V 是
# 另一个组合，两者绑同一面板并不冲突。曾把它一并清掉，等于把用户自定的键位
# 拿走——这条断言就是防那个回归。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:clipboard-key' \
      'o.bind("SUPER + ALT + C", "Clipboard manager", "omarchy-shell shell toggle omarchy.clipboard")' \
      '-- horizon.setup:clipboard-key-end' \
      '-- horizon.setup:selectall-key' \
      'o.bind("SUPER + A", "Universal select all", function() end)' \
      '-- horizon.setup:selectall-key-end'
mac_drop_legacy_bindings >/dev/null 2>&1
eq "剪贴板块保留（用户自定键位）" "$(count 'horizon.setup:clipboard-key')" "2"
eq "SUPER+ALT+C 保留" "$(count 'SUPER + ALT + C')" "1"
eq "全选块已清除" "$(count 'horizon.setup:selectall-key')" "0"
# 精确到 bind 前缀：裸 'SUPER + A' 会把剪贴板块的 'SUPER + ALT + C' 也算进去
eq "SUPER+A 已消失" "$(count 'o.bind("SUPER + A"')" "0"
eq "既有绑定未被波及" "$(count 'SUPER + RETURN')" "1"

# 幂等：没有残留时必须不写文件（mtime 不变），否则面板每次打开都白改一次
# 用户的 bindings.lua 并触发一次 hyprctl reload。
before=$(stat -c %Y.%s "$MAC_BIND")
sleep 1.1
mac_drop_legacy_bindings >/dev/null 2>&1
after=$(stat -c %Y.%s "$MAC_BIND")
eq "无残留时不动文件" "$after" "$before"

printf '\n=== 9f. 只读入口不许改文件（status 曾被误挂清理）===\n'
# 真踩过：把 mac_drop_legacy_bindings 挂进 setup.sh 的 status 里，于是面板每次
# 打开、每次 toggle 后、以及任何跑 tests 的人，都会去改真实的
# ~/.config/hypr/bindings.lua ——「看一眼就动人家配置」。
# 闸门：status 前后文件内容与 mtime 都不许变。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")' \
      '-- horizon.setup:selectall-key' \
      'o.bind("SUPER + A", "Universal select all", function() end)' \
      '-- horizon.setup:selectall-key-end'
before=$(stat -c %Y.%s "$MAC_BIND")
sleep 1.1
MAC_BIND="$MAC_BIND" bash "$ROOT/setup.sh" status >/dev/null 2>&1
after=$(stat -c %Y.%s "$MAC_BIND")
eq "status 未改 bindings.lua" "$after" "$before"
eq "status 未摘掉遗留块" "$(count 'horizon.setup:selectall-key')" "2"
# 而显式入口必须真的清掉
MAC_BIND="$MAC_BIND" bash "$ROOT/setup.sh" cleanup-legacy >/dev/null 2>&1
eq "cleanup-legacy 摘掉遗留块" "$(count 'horizon.setup:selectall-key')" "0"

printf '\n=== 9g. 剪贴板快捷键：Super+Alt+C → omarchy.clipboard ===\n'
# 这是用户自定的键位，独立开关（不属于 keys）。上游另有 Super+Ctrl+V 绑同一
# 面板——不同键位不冲突，所以这里断言的是「本插件确实写了自己的那条」。
write 'o.bind("SUPER + RETURN", "Terminal", "foot")'
mac_write_clip_binding 1 >/dev/null 2>&1
eq "块标记成对出现" \
  "$(count '^-- horizon.setup:clipboard-key$')/$(count '^-- horizon.setup:clipboard-key-end$')" "1/1"
eq "绑到 SUPER+ALT+C" "$(count 'o.bind("SUPER + ALT + C", "Clipboard manager"')" "1"
# 用官方 { panel = ... } 形式：helpers.lua:115-116 会翻成 shell toggle，
# 同时让快捷键菜单显示可读描述。裸命令字符串在菜单里只是一条 exec。
eq "用官方 panel 形式而非裸命令" \
  "$(grep -c '{ panel = "omarchy.clipboard" }' "$MAC_BIND")" "1"
eq "没有残留的裸命令写法" \
  "$(grep -c 'shell toggle omarchy.clipboard' "$MAC_BIND")" "0"

# 幂等：重复开启不累积
for _ in 1 2 3; do mac_write_clip_binding 1 >/dev/null 2>&1; done
eq "重复开启后块仍唯一" "$(count '^-- horizon.setup:clipboard-key$')" "1"
eq "SUPER+ALT+C 仍只一条" "$(count 'SUPER + ALT + C')" "1"

# 检测
mac_clip_on && ok "开启后 mac_clip_on 为真" || bad "开启后 mac_clip_on 仍为假"

# 关闭：块消失，且不动既有绑定
mac_write_clip_binding 0 >/dev/null 2>&1
eq "关闭后无块残留" "$(count 'horizon.setup:clipboard-key')" "0"
eq "关闭后 SUPER+ALT+C 消失" "$(count 'SUPER + ALT + C')" "0"
eq "关闭不动既有绑定" "$(count 'SUPER + RETURN')" "1"
mac_clip_on && bad "关闭后 mac_clip_on 仍为真" || ok "关闭后 mac_clip_on 为假"

# 升级：旧版裸命令写法必须被替换成 panel 形式（而不是「块在就跳过」）
write '-- horizon.setup:clipboard-key' \
      'o.bind("SUPER + ALT + C", "Clipboard manager", "omarchy-shell shell toggle omarchy.clipboard")' \
      '-- horizon.setup:clipboard-key-end'
mac_write_clip_binding 1 >/dev/null 2>&1
eq "旧裸命令写法已升级为 panel 形式" \
  "$(grep -c '{ panel = "omarchy.clipboard" }' "$MAC_BIND")" "1"
eq "升级后仍只一条绑定" "$(count 'SUPER + ALT + C')" "1"

printf '\n=== 10. 截图块：Super+Shift+X → omasnap，带回落与解绑 ===\n'
write 'o.bind("SUPER + RETURN", "Terminal", "foot")'
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "块标记成对出现" "$(count '^-- horizon.setup:screenshot-key$')/$(count '^-- horizon.setup:screenshot-key-end$')" "1/1"
eq "版本戳已写入" "$(count '^-- horizon.setup:screenshot-key-rev 1$')" "1"
eq "先解绑被占用的 SUPER+SHIFT+X" "$(count 'hl.unbind("SUPER + SHIFT + X")')" "1"
eq "绑定到 omasnap 且带原生回落" \
  "$(grep -c 'o.bind("SUPER + SHIFT + X", "Screenshot", "if command -v omasnap' "$MAC_BIND")" "1"
eq "回落目标是 Omarchy 原生截图" "$(count 'exec omarchy-capture-screenshot')" "1"

for _ in 1 2 3; do mac_write_screenshot_binding 1 >/dev/null 2>&1; done
eq "重复开启不累积" "$(count '^-- horizon.setup:screenshot-key$')" "1"
eq "unbind 仍只一条" "$(count 'hl.unbind("SUPER + SHIFT + X")')" "1"

mac_write_screenshot_binding 0 >/dev/null 2>&1
eq "关闭后无块残留" "$(count 'horizon.setup:screenshot-key')" "0"
eq "关闭不动既有绑定" "$(count 'SUPER + RETURN')" "1"

# 升级闸门：旧块没有版本戳（或版本号不符）时判未就绪，按一次开关才重建。
write '-- horizon.setup:screenshot-key' \
      'o.bind("SUPER + SHIFT + X", "Screenshot", "omasnap")' \
      '-- horizon.setup:screenshot-key-end'
eq "无版本戳的旧块 → 未就绪" "$(kstat_of_screenshot)" "0"
mac_write_screenshot_binding 1 >/dev/null 2>&1
eq "重建后带版本戳 → 就绪" "$(kstat_of_screenshot)" "1"

if command -v lua >/dev/null 2>&1; then
  cat > "$TMP/sim_shot.lua" <<'SIM'
local binds, unbinds = {}, {}
o = { bind = function(keys, desc, cmd, opts) binds[#binds+1] = { k = keys, d = desc, c = cmd, o = opts } end }
hl = { unbind = function(c) unbinds[#unbinds+1] = c end, dispatch = function() end, timer = function() end,
       dsp = { send_key_state = function(t) return t end, window = { close = function() end } },
       get_active_window = function() return nil end }
dofile(os.getenv("SIM_BIND"))
local hit
for _, b in ipairs(binds) do if b.k == "SUPER + SHIFT + X" then hit = b end end
print(hit and "SHOT_OK" or "SHOT_MISSING")
print(hit and hit.c:find("omasnap") and "HAS_OMASNAP" or "NO_OMASNAP")
print(hit and hit.c:find("omarchy%-capture%-screenshot") and "HAS_FALLBACK" or "NO_FALLBACK")
local unbound = false
for _, u in ipairs(unbinds) do if u == "SUPER + SHIFT + X" then unbound = true end end
print(unbound and "UNBOUND" or "NOT_UNBOUND")
SIM
  o4=$(SIM_BIND="$MAC_BIND" lua "$TMP/sim_shot.lua" 2>&1)
  grep -q SHOT_OK <<<"$o4" && ok "Lua：SUPER+SHIFT+X 已注册截图绑定" || bad "Lua：截图绑定缺失" "$o4"
  grep -q HAS_OMASNAP <<<"$o4" && ok "Lua：动作调用 omasnap" || bad "Lua：未调用 omasnap" "$o4"
  grep -q HAS_FALLBACK <<<"$o4" && ok "Lua：带 Omarchy 原生回落" || bad "Lua：缺回落" "$o4"
  grep -q UNBOUND <<<"$o4" && ok "Lua：先解绑被占用的组合" || bad "Lua：未解绑" "$o4"
else
  ok "跳过 Lua 语义断言（无 lua 解释器）"
fi

printf '\n---------------------------------------\n'
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
