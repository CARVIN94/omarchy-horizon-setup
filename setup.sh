#!/usr/bin/env bash
# horizon.setup — Omarchy 配置面板的后端：检测与切换。
#
# 设计原则：检测即真相。不维护任何状态文件，状态全部从系统/配置实读；
# 配置用带标记的管理块（marker block）幂等管理，toggle 先删旧块再按
# 开关当前状态重建，reload 后复读校验。
#
# 分层：
#   lib/macos.sh    Mac 习惯：快捷键桥接、自然滚动、剪贴板
#   lib/hosts.sh    GitHub hosts 改写 + 每日定时（读免权限，装一次 sudo，运行走 systemctl）
#   lib/devtools.sh 开发环境：npm 换源、GitHub 代理（与 hosts 耦合）
#   lib/gtranslate.sh Google 翻译 hosts 改写 + 每日定时（同一套 root 安装模型）
#   lib/firewall.sh 防火墙：ufw 规则的读取与增删（读免权限，写走 pkexec）
#   lib/zhcn.sh     插件汉化：第三方插件显示文案的状态检测与重放
#   lib/omasnapzh.sh Omasnap 汉化：源码打词表 + 重编译（上游无 i18n，只能改源码）
#   lib/desktop.sh  桌面海洋：鲨鱼群开关与阵容（本插件自有配置文件，不碰 Omarchy 配置）
#
# 用法:
#   setup.sh status
#   setup.sh toggle keys|scroll|clip|npm|ghproxy|gtranslate|misemirror
#   setup.sh rules
#   setup.sh update-hosts              # 手动/定时刷新 hosts
#   setup.sh hosts-install-block       # 输出一次性安装块（配合 sudo 执行）
#   setup.sh update-gtranslate         # 手动/定时刷新 Google 翻译 hosts
#   setup.sh gtranslate-install-block  # 输出一次性安装块（配合 sudo 执行）
#   setup.sh zhcn                      # 汉化映射表状态（TAB 分隔行）
#   setup.sh zhcn-apply <id>           # 应用汉化
#   setup.sh zhcn-revert <id>          # 还原英文
#   setup.sh omasnap-zh                # Omasnap 汉化状态
#   setup.sh omasnap-zh-install        # 打词表并编译安装汉化版
#   setup.sh omasnap-zh-revert         # 装回上游原版
#   setup.sh fw-add <port> <proto> <src> <comment> [action]
#   setup.sh fw-del <port> <proto> <src> <comment> [action]
#   setup.sh desktop                   # 桌面海洋状态（TAB 分隔行）
#   setup.sh desktop-ocean <0|1>       # 桌面海洋开关
#   setup.sh desktop-sharks <csv>      # 鲨鱼阵容（逗号分隔，最多 6 条）
#   setup.sh desktop-ensure            # 幂等拉起桌面层（开机/手改配置后补一次）
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/macos.sh
source "$HERE/lib/macos.sh"
# shellcheck source=lib/hosts.sh
source "$HERE/lib/hosts.sh"
# shellcheck source=lib/devtools.sh
source "$HERE/lib/devtools.sh"
# shellcheck source=lib/gtranslate.sh
source "$HERE/lib/gtranslate.sh"
# shellcheck source=lib/firewall.sh
source "$HERE/lib/firewall.sh"
# shellcheck source=lib/zhcn.sh
source "$HERE/lib/zhcn.sh"
# shellcheck source=lib/omasnapzh.sh
source "$HERE/lib/omasnapzh.sh"
# shellcheck source=lib/desktop.sh
source "$HERE/lib/desktop.sh"

mac_ensure_hypr_env

b() { if "$1"; then echo 1; else echo 0; fi; }

status() {
  # 前五个字段的历史契约保持不变（面板与既有脚本依赖此顺序）。
  # 末尾追加 ghhosts/ghtimer/gtranslate：hosts 改写与两个每日定时的独立状态。
  # desktop/sharks 再加在最后：面板按名取值，位置不影响既有消费者。
  printf 'keys=%s scroll=%s clip=%s npm=%s ghproxy=%s ufw=%s rules=%s ghhosts=%s ghtimer=%s gtranslate=%s desktop=%s sharks=%s misemirror=%s\n' \
    "$(b mac_keys_on)" "$(b mac_scroll_on)" "$(b mac_clip_on)" \
    "$(b dev_npm_on)" "$(b dev_ghproxy_on)" \
    "$(b fw_enabled)" "$(fw_list_merged | wc -l)" \
    "$(b hst_on)" "$(b hst_sys_timer_on)" "$(b gt_on)" \
    "$(b desktop_ocean_on)" "$(desktop_sharks)" \
    "$(b dev_mise_on)"
}

# 规则列表：面板消费，每行一条（TAB 分隔）。
#   action proto dport src comment families iface
rules() { fw_rows; }

do_toggle() { # $1=target
  case "$1" in
    keys)
      local k s
      if mac_keys_on; then k=0; else k=1; fi
      s=$(b mac_scroll_on)
      mac_write_input_block "$k" "$s"
      mac_write_selectall_binding "$k"
      mac_write_textedit_bindings "$k"
      mac_write_media_bindings "$k"
      mac_write_screenshot_binding "$k"
      ;;
    scroll)
      local k s
      k=$(b mac_keys_on)
      if mac_scroll_on; then s=0; else s=1; fi
      mac_write_input_block "$k" "$s"
      ;;
    clip)
      local c
      if mac_clip_on; then c=0; else c=1; fi
      mac_write_clip_binding "$c"
      ;;
    npm)
      local n
      if dev_npm_on; then n=0; else n=1; fi
      dev_write_npm_registry "$n"
      ;;
    ghproxy)
      local g
      if dev_ghproxy_on; then g=0; else g=1; fi
      dev_write_ghproxy "$g"
      ;;
    misemirror)
      # 纯用户态写文件，免提权；写坏会被 dev_write_mise 当场回滚。
      local m
      if dev_mise_on; then m=0; else m=1; fi
      dev_write_mise "$m" || true
      ;;
    gtranslate)
      # 与 ghproxy 同构：先写再报状态；写失败只降级不中断，状态照实汇报。
      local t
      if gt_on; then t=0; else t=1; fi
      gt_write "$t" || true
      ;;
    *)
      echo "unknown toggle target: $1" >&2; exit 2
      ;;
  esac
}

usage() {
  cat >&2 <<'USAGE'
usage:
  setup.sh status
  setup.sh toggle keys|scroll|clip|npm|ghproxy|gtranslate|misemirror
  setup.sh rules
  setup.sh update-hosts
  setup.sh hosts-install-block
  setup.sh update-gtranslate
  setup.sh gtranslate-install-block
  setup.sh fw-add <port> <proto> <src> <comment> [allow|deny|reject|limit]
  setup.sh fw-del <port> <proto> <src> <comment> [allow|deny|reject|limit]
  setup.sh zhcn
  setup.sh zhcn-apply <id>
  setup.sh zhcn-revert <id>
  setup.sh omasnap-zh
  setup.sh omasnap-zh-install
  setup.sh omasnap-zh-revert
  setup.sh desktop
  setup.sh desktop-ocean <0|1>
  setup.sh desktop-sharks <classic,hammerhead,zebra,tiger,greathammer,mako,thresher,nurse>
  setup.sh desktop-ensure
USAGE
}

main() {
  case "${1:-}" in
    status)
      status
      ;;
    rules)
      rules
      ;;
    update-hosts)
      # 供 systemd 每日定时与手动调用；关闭状态下不做任何事。
      hst_refresh
      status
      ;;
    hosts-install-block)
      # 输出可粘贴的一次性安装块：装 root 刷新器 + 每日 timer + 立即写 hosts。
      # 内容即命令，用户 `bash <file>` 执行；不引用插件目录（红线）。
      hst_emit_install_block
      ;;
    update-gtranslate)
      # 供 systemd 每日定时与手动调用；关闭状态下不做任何事。
      gt_refresh
      status
      ;;
    gtranslate-install-block)
      # 同 hosts-install-block，但装的是 Google 翻译那套单元，互不干扰。
      gt_emit_install_block
      ;;
    toggle)
      # 写入可能失败（如 hosts 提权被拒），但状态必须照实汇报，
      # 故不让 set -e 在此中断。
      do_toggle "${2:-}" || true
      status
      ;;
    fw-add)
      [ $# -ge 5 ] || { usage; exit 2; }
      fw_add "$2" "$3" "$4" "$5" "${6:-allow}"
      status
      ;;
    fw-del)
      [ $# -ge 5 ] || { usage; exit 2; }
      fw_del "$2" "$3" "$4" "$5" "${6:-allow}"
      status
      ;;
    zhcn)
      # 汉化映射表状态：每行一张表（TAB 分隔），与 rules 同为只读清单。
      zhcn_rows
      ;;
    zhcn-apply)
      [ -n "${2:-}" ] || { usage; exit 2; }
      zhcn_apply "$2"
      zhcn_rows
      ;;
    zhcn-revert)
      [ -n "${2:-}" ] || { usage; exit 2; }
      zhcn_revert "$2"
      zhcn_rows
      ;;
    omasnap-zh)
      omasnapzh_row
      ;;
    omasnap-zh-install)
      omasnapzh_install || true
      omasnapzh_row
      ;;
    omasnap-zh-revert)
      omasnapzh_revert || true
      omasnapzh_row
      ;;
    desktop)
      # 与 rules/zhcn 同为只读清单（TAB 分隔行）。
      desktop_rows
      ;;
    desktop-ensure)
      desktop_ensure_running
      ;;
    desktop-ocean)
      [ -n "${2:-}" ] || { usage; exit 2; }
      desktop_write_ocean "$2"
      desktop_rows
      ;;
    desktop-sharks)
      [ -n "${2:-}" ] || { usage; exit 2; }
      desktop_write_sharks "$2"
      desktop_rows
      ;;
    *)
      usage
      exit 2
      ;;
  esac
}

main "$@"
