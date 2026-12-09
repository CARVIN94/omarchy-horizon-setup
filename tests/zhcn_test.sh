#!/usr/bin/env bash
# horizon.setup 插件汉化层测试。映射表用临时 fixture，插件目录用假桩，
# 不触碰真实插件；应用器用插件自带的 lib/apply-zh.py（不依赖任何外部目录）。
#
# 核心闸门：
#   ① 幂等：apply 两次 == apply 一次；revert 后与原始字节逐位一致。
#   ② fail-closed：任何一条失配，apply/revert 整体拒绝且文件一字不动。
#   ③ 状态即真相：clean/applied/mismatch/missing 四态照实汇报，不猜。
#   ④ 脱钩：lib/、setup.sh、tests/ 里不得出现旧外部资产目录的名字。
#
# 运行：bash tests/zhcn_test.sh
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected=[$3] actual=[$2]"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ---- 桩件：假插件目录 + fixture 映射表 -------------------------------------
# 只覆盖 ZH_MAPS：映射表必须来自 TMP，测试不能被真实映射表污染。
# 应用器直接用插件自带的那份，不做拷贝。
export ZH_APPLY="$ROOT/lib/apply-zh.py"
export ZH_MAPS="$TMP/maps"
mkdir -p "$ZH_MAPS" "$TMP/plugin-a"

cat > "$TMP/plugin-a/View.qml" <<'EOF'
Item {
  text: "Hello"
  label: "World"
}
EOF
cp "$TMP/plugin-a/View.qml" "$TMP/plugin-a/View.qml.orig"

cat > "$ZH_MAPS/test.hello.json" <<EOF
{
  "id": "test.hello",
  "title": "问候",
  "root": "$TMP/plugin-a",
  "replacements": [
    { "file": "View.qml", "find": "text: \\"Hello\\"", "replace": "text: \\"你好\\"", "count": 1 },
    { "file": "View.qml", "find": "label: \\"World\\"", "replace": "label: \\"世界\\"", "count": 1 }
  ]
}
EOF

# 缺目录的映射表（missing 态）
cat > "$ZH_MAPS/test.ghost.json" <<EOF
{ "id": "test.ghost", "title": "幽灵", "root": "$TMP/nope", "replacements": [] }
EOF

# ---- 载入被测层 -------------------------------------------------------------
# shellcheck source=../lib/zhcn.sh
source "$ROOT/lib/zhcn.sh"

row() { zhcn_rows | awk -F'\t' -v id="$1" '$1 == id'; }
field() { row "$1" | cut -f"$2"; }

# ---- ① 状态四态 -------------------------------------------------------------
eq "clean 态如实汇报" "$(field test.hello 3)" "clean"
eq "missing 态如实汇报" "$(field test.ghost 3)" "missing"
eq "行契约 7 列" "$(row test.hello | awk -F'\t' '{print NF}')" "7"
eq "title 走映射表" "$(field test.hello 2)" "问候"

# ---- ② 应用 + 幂等 ----------------------------------------------------------
zhcn_apply test.hello >/dev/null
eq "apply 后转 applied" "$(field test.hello 3)" "applied"
eq "计数正确" "$(field test.hello 4):$(field test.hello 5)" "2:0"
grep -q '你好' "$TMP/plugin-a/View.qml" && ok "中文落入文件" || bad "中文落入文件"

cp "$TMP/plugin-a/View.qml" "$TMP/after-first"
zhcn_apply test.hello >/dev/null
eq "二次 apply 字节不变（幂等）" "$(cmp -s "$TMP/after-first" "$TMP/plugin-a/View.qml" && echo same)" "same"

# ---- ③ 还原与原始逐位一致 ---------------------------------------------------
zhcn_revert test.hello >/dev/null
eq "revert 后回 clean" "$(field test.hello 3)" "clean"
eq "revert 与原始逐位一致" "$(cmp -s "$TMP/plugin-a/View.qml.orig" "$TMP/plugin-a/View.qml" && echo same)" "same"

# ---- ④ fail-closed：失配时整体拒绝、文件不动 --------------------------------
# 上游改动把 find 改掉一条 → mismatch
cat > "$TMP/plugin-a/View.qml" <<'EOF'
Item {
  text: "Hello!"
  label: "World"
}
EOF
cp "$TMP/plugin-a/View.qml" "$TMP/before-mismatch"
eq "mismatch 态如实汇报" "$(field test.hello 3)" "mismatch"
if zhcn_apply test.hello >/dev/null 2>&1; then
  bad "失配时 apply 必须非 0 退出"
else
  ok "失配时 apply 非 0 退出"
fi
eq "失配时文件一字不动" "$(cmp -s "$TMP/before-mismatch" "$TMP/plugin-a/View.qml" && echo same)" "same"

# ---- ⑤ 未知 id 拒绝 ---------------------------------------------------------
if zhcn_apply no.such.id >/dev/null 2>&1; then
  bad "未知 id 必须非 0 退出"
else
  ok "未知 id 非 0 退出"
fi

# ---- ⑥ 分组聚合：多表一组聚成一行 ------------------------------------------
mkdir -p "$TMP/plugin-b"
cat > "$TMP/plugin-b/A.qml" <<'EOF'
Item { text: "Alpha" }
EOF
cat > "$TMP/plugin-b/B.qml" <<'EOF'
Item { text: "Beta" }
EOF
cat > "$ZH_MAPS/test.grp-x.json" <<EOF
{ "id": "test.grp-x", "group": "grp", "root": "$TMP/plugin-b",
  "replacements": [ { "file": "A.qml", "find": "text: \\"Alpha\\"", "replace": "text: \\"阿尔法\\"", "count": 1 } ] }
EOF
cat > "$ZH_MAPS/test.grp-y.json" <<EOF
{ "id": "test.grp-y", "group": "grp", "root": "$TMP/plugin-b",
  "replacements": [
    { "file": "B.qml", "find": "text: \\"Beta\\"", "replace": "text: \\"贝塔\\"", "count": 1 },
    { "file": "A.qml", "find": "text: \\"Alpha\\"", "replace": "text: \\"阿尔法\\"", "count": 1 }
  ] }
EOF
# keystroke-* 前缀强制归 keystroke 组（即使 group 字段缺席/异写）
cat > "$ZH_MAPS/keystroke-zz.json" <<EOF
{ "id": "keystroke-zz", "root": "$TMP/plugin-b",
  "replacements": [ { "file": "A.qml", "find": "text: \\"Alpha\\"", "replace": "text: \\"阿尔法\\"", "count": 1 } ] }
EOF

grprow() { zhcn_rows | awk -F'\t' -v id="$1" '$1 == id'; }
eq "同组多表聚成一行" "$(zhcn_rows | grep -c '^grp	')" "1"
eq "组合计 = 各表之和" "$(grprow grp | cut -f7)" "3"
eq "组全 clean 时聚合态=clean" "$(grprow grp | cut -f3)" "clean"
eq "keystroke-* 前缀强制归 keystroke 组" "$(zhcn_rows | grep -c '^keystroke-zz	')" "0"
eq "keystroke 组吸收前缀表计数" "$(grprow keystroke | cut -f7)" "1"

zhcn_apply grp >/dev/null
eq "组 apply 后聚合态=applied" "$(grprow grp | cut -f3)" "applied"
eq "组 apply 计数正确" "$(grprow grp | cut -f4)" "3"
zhcn_revert grp >/dev/null
eq "组 revert 后回 clean" "$(grprow grp | cut -f3)" "clean"

# ---- ⑦ 脱钩：资产随插件分发，不再指向任何外部共享目录 ----------------------
# 旧目录名只允许出现在两处：迁移脚本（它的职责就是点名并清理它）与本文件
# （这条断言本身）。其余一律零命中。
legacy_files=$(grep -rl "omarchy-zh-cn" "$ROOT/lib" "$ROOT/setup.sh" "$ROOT/tests" \
  --exclude=zhcn_test.sh | sed "s#^$ROOT/##" | sort || true)
unexpected=$(printf '%s\n' "$legacy_files" | grep -v '^lib/migrate-' || true)
eq "旧目录只在迁移脚本里出现" "${unexpected:-<none>}" "<none>"
# -w：避免误伤 OMASNAP_ZH_ROOT 这类同缀但无关的变量名。
var_hits=$(grep -rnw "ZH_ROOT" "$ROOT/lib" "$ROOT/setup.sh" "$ROOT/tests" \
  --exclude=zhcn_test.sh || true)
eq "无遗留 ZH_ROOT 变量" "${var_hits:-<none>}" "<none>"
eq "应用器用插件自带副本" "$ZH_APPLY" "$ROOT/lib/apply-zh.py"
# 自带的每张映射表都必须能被应用器直接吃下（id/root/replacements 齐全、
# root 用 ~ 前缀而非写死的主目录）；不锁张数，免得日后增删表就误报。
bad_maps=$(for m in "$ROOT"/lib/zh-maps/*.json; do
  jq -e '(.id | type == "string") and (.root | type == "string")
         and (.replacements | type == "array" and length > 0)' "$m" >/dev/null 2>&1 \
    || basename "$m"
done)
eq "自带映射表结构完整" "${bad_maps:-<none>}" "<none>"
eq "映射表无写死的用户主目录" \
  "$(grep -l '/home/' "$ROOT"/lib/zh-maps/*.json | wc -l | tr -d ' ')" "0"

# keystroke 的菜单行取自 omarchy-menu.jsonc 英文原文，本地化必须靠读
# default/i18n/<code>/menu.json 按 id 覆盖。上游 stock 菜单有
# MenuModel.applyTranslations，但 keystroke vendored 的 MenuModel.js 是
# 4.0.2 逐字节副本、没有它（头注释 Do not edit），所以汉化层自己实现了
# 一份 —— 这条断言守住它别在改词表时被弄丢（真发生过：重建条目时误删，
# 菜单整片退回英文，而状态仍报 applied）。
menu_entry=$(jq -r '.replacements[] | select(.file == "providers/OmarchyMenu.qml")
                        | select(.replace | contains("applyMenuTranslations"))
                        | .file' "$ROOT/lib/zh-maps/keystroke-ui.json" | head -1)
eq "keystroke 菜单翻译入口在词表里" "$menu_entry" "providers/OmarchyMenu.qml"
# find 必须是**上游原文**（不能已经含译文注释），否则条目只能在「已汉化」
# 的目录上命中，从干净仓库应用时静默跳过。
bad_find=$(jq -r '.replacements[] | select(.file == "providers/OmarchyMenu.qml")
                          | select(.replace | contains("applyMenuTranslations"))
                          | select(.find | contains("applyMenuTranslations"))
                          | .file' "$ROOT/lib/zh-maps/keystroke-ui.json")
eq "菜单翻译条目的 find 是上游原文" "${bad_find:-<none>}" "<none>"
# 译文行必须保留英文原文供搜索：label 换成中文后，"sysshut" 这类跨词缩写
# 只能靠 searchTerms 拼出的英文路径命中。
search_terms=$(jq -r '.replacements[] | select(.replace | contains("applyMenuTranslations"))
                           | select(.replace | contains("searchTerms"))
                           | .file' "$ROOT/lib/zh-maps/keystroke-ui.json" | head -1)
eq "菜单翻译保留英文搜索词" "$search_terms" "providers/OmarchyMenu.qml"

echo
echo "zhcn_test: $PASS ok, $FAIL failed"
[ "$FAIL" -eq 0 ]
