#!/usr/bin/env bash
# ==============================================================================
# patch-honk-full.sh
#
# 把上游 wuziwei/ponwrt-AN7581 的 honk 从 native-api 变体切换为 full 变体，
# 并修复 full 变体 Web 面板打不开的问题。
#
# 根因（务必理解，别只改一半）：
#   - 上游 honk-install 默认 DEFAULT_VARIANT="native-api"，下载的是精简 core，
#     不含内嵌 UI，靠 install_doona_lite() 把 doona-lite 下载到
#     /etc/honk/data/doona-lite，config.dae 里 ui 指向该外置目录。
#   - full 变体的 core 内嵌 doona UI，honk-install 明确跳过 install_doona_lite，
#     so /etc/honk/data/doona-lite 根本不存在。
#   - 若只把变体改成 full 而 config.dae 仍写 ui: '/etc/honk/data/doona-lite'，
#     honk-core 启动时找不到 UI 目录 -> native_api listener 起不来 -> 9527 面板打不开。
#
# 正确修复（本脚本同时做两件事）：
#   1. honk-install: DEFAULT_VARIANT -> "full"（下载带 native-ui feature 的 core）
#   2. config.dae:   ui: '<外置路径>' -> ui: 'embedded'（用 core 内嵌资源）
#
# 官方依据：daeuniverse honk reference/experimental#native_api.ui
#   ui: "" 关闭托管；本地目录需含 index.html；
#   'embedded' / 'embedded-lite' 只有在构建含 native-ui feature（即 full 发布产物）时可用，
#   构建里没有 native-ui 却启用内嵌托管 -> 启动失败。
#   即：full 变体 <=> ui: 'embedded'，两者必须配对。
#
# 用法：bash scripts/patch-honk-full.sh <源码根路径>
# 幂等：重复执行不会破坏已修改状态。
# ==============================================================================
set -euo pipefail

ROOT="${1:-.}"
cd "$ROOT"

HONK_INSTALL="package/honk/files/honk-install"
CONFIG_DAE="package/honk/files/config.dae"

echo "[honk-full] 源码根: $(pwd)"

# --- 前置检查 ---------------------------------------------------------------
[ -f "$HONK_INSTALL" ] || { echo "[honk-full] 缺少 $HONK_INSTALL" >&2; exit 1; }
[ -f "$CONFIG_DAE" ]   || { echo "[honk-full] 缺少 $CONFIG_DAE" >&2; exit 1; }

# --- 修复 1: 默认变体 -> full ------------------------------------------------
if grep -q '^DEFAULT_VARIANT="native-api"$' "$HONK_INSTALL"; then
    sed -i 's/^DEFAULT_VARIANT="native-api"$/DEFAULT_VARIANT="full"/' "$HONK_INSTALL"
    echo "[honk-full] DEFAULT_VARIANT: native-api -> full"
elif grep -q '^DEFAULT_VARIANT="full"$' "$HONK_INSTALL"; then
    echo "[honk-full] DEFAULT_VARIANT 已是 full，跳过"
else
    echo "[honk-full] 警告: 未识别的 DEFAULT_VARIANT 行，尝试强制匹配" >&2
    sed -i 's/^DEFAULT_VARIANT="[^"]*"$/DEFAULT_VARIANT="full"/' "$HONK_INSTALL"
fi

# --- 修复 2: UI 配置 -> embedded --------------------------------------------
# 只替换实际生效的 ui 行（非注释行），把外置 doona-lite 路径换成 embedded。
if grep -q "^[[:space:]]*ui:[[:space:]]*'/etc/honk/data/doona-lite'" "$CONFIG_DAE"; then
    sed -i "s|^[[:space:]]*ui:[[:space:]]*'/etc/honk/data/doona-lite'|        ui: 'embedded'|" "$CONFIG_DAE"
    echo "[honk-full] config.dae ui: /etc/honk/data/doona-lite -> embedded"
elif grep -q "^[[:space:]]*ui:[[:space:]]*'embedded'" "$CONFIG_DAE"; then
    echo "[honk-full] config.dae ui 已是 embedded，跳过"
else
    echo "[honk-full] 警告: 未找到外置 ui 路径行，检查上游 config.dae 是否变更" >&2
fi

# 把原来被注释掉的 embedded 示例行删掉，避免两行 ui: embedded 混淆（可选，保持整洁）
sed -i "s|^[[:space:]]*# ui: 'embedded'.*# only supported by full builds|        # ui: 'embedded' 已启用为上方实际配置|" "$CONFIG_DAE" 2>/dev/null || true

# --- 校验 -------------------------------------------------------------------
echo "[honk-full] === 校验结果 ==="
grep -n '^DEFAULT_VARIANT=' "$HONK_INSTALL"
grep -n "ui:" "$CONFIG_DAE" | grep -v '^\s*#' || true

# 硬校验：两处都必须到位，否则 fail 掉构建，避免产出打不开面板的固件
grep -q '^DEFAULT_VARIANT="full"$' "$HONK_INSTALL" || { echo "[honk-full] 校验失败: 变体非 full" >&2; exit 1; }
grep -q "^[[:space:]]*ui:[[:space:]]*'embedded'" "$CONFIG_DAE" || { echo "[honk-full] 校验失败: ui 非 embedded" >&2; exit 1; }
echo "[honk-full] ✅ full 变体 + embedded UI 配对完成"
