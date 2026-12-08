#!/usr/bin/env bash
# ==============================================================================
# patch-strip-wed.sh — 为无无线的 XG-140G-MD 剥离 WED/WiFi 内核补丁
#
# 背景：
#   XG-140G-MD 无 WiFi 硬件，WED（Wireless Ethernet Dispatch）/MT7916 NPU 卸载
#   补丁对它无用，且会引入无线相关依赖。但上游补丁栈存在依赖关系：
#     - 991 补丁删除了 airoha_ppe_flush_sram_entries 里的局部 `int err` 声明，
#       依赖 992 补丁把外层声明补成 `int i, err;`。
#     - 992 同时干两件事：(a) ppe.c 的 err 声明修复（有线也需要）
#                        (b) airoha_wed.c 的 WED 适配（仅无线需要）
#   若简单删掉 992，991 会编译失败：`airoha_ppe.c:1647: 'err' undeclared`。
#
# 方案：
#   1. 删掉纯 WED/WiFi 补丁：990-01, 990-02, 992, 993, 994, 996, 997
#   2. 从上游 992 里动态提取 ppe.c 的 err 声明修复 hunk，另存为独立补丁放回。
#      动态提取（而非硬编码）避免上游 airoha_ppe.c 行号漂移导致补丁失效。
#
# 用法：bash scripts/patch-strip-wed.sh <源码根路径>
# ==============================================================================
set -euo pipefail

ROOT="${1:-.}"
cd "$ROOT"

PATCH_DIR="target/linux/airoha/patches-6.18"
[ -d "$PATCH_DIR" ] || { echo "[strip-wed] 缺少 $PATCH_DIR" >&2; exit 1; }

echo "[strip-wed] 源码根: $(pwd)"

cd "$PATCH_DIR"

# --- 1. 删除纯 WED/WiFi 补丁 --------------------------------------------------
WED_PATCHES=(
  "990-01-net-ethernet-share-mtk-wed-ops-and-private-header.patch"
  "990-02-net-airoha-add-AN7581-WED-support.patch"
  "992-net-airoha-wed-fix-6.18.60-adaptations.patch"
  "993-net-airoha-npu-wlan-offload-compat.patch"
  "994-net-airoha-npu-mt7916-98k-rx-compat.patch"
  "996-net-airoha-fix-ipv6-wed-and-bridge-smac.patch"
  "997-net-airoha-wed-fix-ser-irq-and-wdma-restart.patch"
)

SRC_992=""
for p in "${WED_PATCHES[@]}"; do
  if [ -f "$p" ]; then
    [ "$p" = "992-net-airoha-wed-fix-6.18.60-adaptations.patch" ] && SRC_992="$p"
    rm -v "$p"
  else
    echo "[strip-wed] 提示: $p 不存在（上游可能已改名/移除），跳过"
  fi
done

# --- 2. 从 992 提取 ppe.c 的 err 声明修复 hunk --------------------------------
if [ -n "$SRC_992" ]; then
  # 992 原文件已被 rm，需从 git 恢复读取（CI 里源码是 clone 的，git show 可用）
  if git show "HEAD:target/linux/airoha/patches-6.18/$SRC_992" > /tmp/992-orig.patch 2>/dev/null; then
    :
  elif [ -f "$SRC_992" ]; then
    cp "$SRC_992" /tmp/992-orig.patch
  else
    echo "[strip-wed] 警告: 无法读取原始 992 补丁内容，尝试通配匹配" >&2
    git show "HEAD:target/linux/airoha/patches-6.18/992-net-airoha-wed-fix-6.18.60-adaptations.patch" > /tmp/992-orig.patch 2>/dev/null || true
  fi

  if [ -s /tmp/992-orig.patch ]; then
    # 提取 airoha_ppe.c 段（从 --- a/.../airoha_ppe.c 到下一个 --- a/ 或文件末尾）
    awk '
      /^--- a\/drivers\/net\/ethernet\/airoha\/airoha_ppe\.c$/ { found=1; print; next }
      found && /^--- a\// { exit }
      found && /^diff --git/ && !/airoha_ppe\.c/ { exit }
      found { print }
    ' /tmp/992-orig.patch > /tmp/992-ppe-hunk.patch

    if grep -q "int i, err;" /tmp/992-ppe-hunk.patch; then
      # awk 已从 --- a/ 行开始提取，原文中的 --- a/ 和 +++ b/ 头均已包含，
      # 直接落盘即可，切勿再手动补 +++ b/（会造成重复头导致 patch 应用失败）。
      cp /tmp/992-ppe-hunk.patch "992-net-airoha-ppe-flush-sram-decl-fix.patch"
      echo "[strip-wed] ✅ 已生成 err 声明修复补丁: 992-net-airoha-ppe-flush-sram-decl-fix.patch"
      grep -n "int i, err;" "992-net-airoha-ppe-flush-sram-decl-fix.patch"
    else
      echo "[strip-wed] 警告: 992 中未找到 int i, err; 声明，上游可能已改动" >&2
    fi
    rm -f /tmp/992-orig.patch /tmp/992-ppe-hunk.patch
  fi
else
  echo "[strip-wed] 提示: 未找到 992 补丁（上游已移除？），无需提取声明修复"
fi

echo "[strip-wed] === 剥离后剩余 WED 相关补丁 ==="
ls | grep -E "^99[0-7]" || echo "（无 990-997 补丁）"
echo "[strip-wed] 完成"
