#!/usr/bin/env bash
# ==============================================================================
# patch-strip-wed.sh — 为无无线的 XG-140G-MD 剥离 WED/WiFi 内核补丁
#
# 背景：
#   XG-140G-MD 无 WiFi 硬件，WED（Wireless Ethernet Dispatch）/MT7916 NPU 卸载
#   补丁对它无用，且会引入无线相关依赖。上游补丁栈存在依赖关系：
#     - 991 补丁删除了 airoha_ppe_flush_sram_entries 里的局部 `int err` 声明，
#       依赖 992 补丁把外层声明补成 `int i, err;`。若简单删 992，991 会编译失败。
#     - 992 / 996 同时干两件事：ppe.c/eth.c 的有线修复（保留）+ airoha_wed.c 的
#       WED 适配（丢弃）。故需提取有线段另存，而非整块删除。
#     - airoha_wed.c 由 990-02 新建，删 990-02 后该文件不存在，任何触及它的
#       补丁都必须剥离其 wed.c 段。
#
# 上游 2026-12-21 rebase 后的补丁名变化（本脚本已适配）：
#   旧 996-net-airoha-fix-ipv6-wed-and-bridge-smac.patch -> 新编号 998-14（纯 ppe.c，保留）
#   旧 997-net-airoha-wed-fix-ser-irq-and-wdma-restart.patch -> 新编号 998-16（纯 wed.c，删）
#   新 996-net-airoha-fix-an7581-wlan-rx-ppe-fastpath...patch（eth/ppe/wed 混合，提取有线段）
#   新 998-10/11/12 intra-bss offload（依赖 WED，整组删除）
#   旧 998-01 已被移除（其 IB2_FAST_PATH 有线修复并入新 996 的 ppe.c 段）
#
# 方案：
#   1. 整块删除纯 WED/WiFi 补丁：990-01, 990-02, 993, 994, 998-10/11/12, 998-16
#   2. 从 992 提取 ppe.c 的 err 声明修复 hunk，另存为独立补丁放回。
#   3. 从 996 提取非 wed.c 段（eth.c + ppe.c 有线修复），另存为独立补丁放回。
#   动态提取（而非硬编码）避免上游 airoha_ppe.c 行号漂移导致补丁失效。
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

# 从 git 读取原始补丁（CI 里源码是 clone 的，git show 可用）。
read_orig() {
  local name="$1"
  if git show "HEAD:$PATCH_DIR/$name" > /tmp/strip-orig.patch 2>/dev/null && [ -s /tmp/strip-orig.patch ]; then
    return 0
  fi
  if [ -f "$name" ]; then
    cp "$name" /tmp/strip-orig.patch
    return 0
  fi
  return 1
}

# 提取补丁里除 airoha_wed.c 之外的所有文件段，落到指定文件。
# 保留补丁头（commit message），逐文件段拷贝，跳过 wed.c 段。
extract_non_wed() {
  local src="$1" dst="$2"
  awk '
    /^--- a\// { skip = ($0 ~ /airoha_wed\.c$/) }
    !skip { print }
  ' "$src" > "$dst"
}

# --- 1. 整块删除纯 WED/WiFi 补丁 --------------------------------------------
WED_PATCHES=(
  "990-01-net-ethernet-share-mtk-wed-ops-and-private-header.patch"
  "990-02-net-airoha-add-AN7581-WED-support.patch"
  "993-net-airoha-npu-wlan-offload-compat.patch"
  "994-net-airoha-npu-mt7916-98k-rx-compat.patch"
  "998-10-net-airoha-add-direct-intra-bss-ppe-offload.patch"
  "998-11-net-airoha-extend-direct-intra-bss-offload-to-ipv6.patch"
  "998-12-net-airoha-extend-direct-intra-bss-offload-to-udp.patch"
  "998-16-net-airoha-wed-fix-ser-irq-and-wdma-restart.patch"
)

SRC_992="992-net-airoha-wed-fix-6.18.60-adaptations.patch"
for p in "${WED_PATCHES[@]}" "$SRC_992"; do
  if [ -f "$p" ]; then
    rm -v "$p"
  else
    echo "[strip-wed] 提示: $p 不存在（上游可能已改名/移除），跳过"
  fi
done

# --- 2. 从 992 提取 ppe.c 的 err 声明修复 hunk --------------------------------
if read_orig "$SRC_992"; then
  awk '
    /^--- a\/drivers\/net\/ethernet\/airoha\/airoha_ppe\.c$/ { found=1 }
    found && /^--- a\// && $0 !~ /airoha_ppe\.c$/ { exit }
    found { print }
  ' /tmp/strip-orig.patch > /tmp/strip-ppe.patch

  if grep -q "int i, err;" /tmp/strip-ppe.patch; then
    cp /tmp/strip-ppe.patch "992-net-airoha-ppe-flush-sram-decl-fix.patch"
    echo "[strip-wed] ✅ 已生成 err 声明修复补丁: 992-net-airoha-ppe-flush-sram-decl-fix.patch"
    grep -n "int i, err;" "992-net-airoha-ppe-flush-sram-decl-fix.patch"
  else
    echo "[strip-wed] 错误: 992 中未找到 int i, err;，991 将编译失败" >&2
    exit 1
  fi
else
  echo "[strip-wed] 警告: 未找到 992 补丁，无法提取 err 声明修复" >&2
fi

# --- 3. 处理 996 混合补丁（含 wed.c 段）-------------------------------------
SRC_996=""
for cand in 996-net-airoha-fix-an7581-wlan-rx-ppe-fastpath-and-qdma-cngst.patch 996-*.patch; do
  [ -e "$cand" ] || continue
  SRC_996="$cand"
  break
done

if [ -n "$SRC_996" ]; then
  # 提取非 wed.c 段（eth.c + ppe.c 有线 RX 修复）
  if read_orig "$SRC_996"; then
    extract_non_wed /tmp/strip-orig.patch /tmp/strip-996-nowed.patch
    if grep -q "airoha_eth.c\|airoha_ppe.c" /tmp/strip-996-nowed.patch; then
      cp /tmp/strip-996-nowed.patch "996-net-airoha-wlan-rx-ppe-fix-eth-only.patch"
      echo "[strip-wed] ✅ 996 已剥离 airoha_wed.c hunk，保留 eth.c/ppe.c 有线段"
    else
      echo "[strip-wed] 警告: 996 中未找到有线段" >&2
    fi
  fi
  rm -f "$SRC_996"
else
  echo "[strip-wed] 提示: 未找到 996 补丁，跳过"
fi

rm -f /tmp/strip-orig.patch /tmp/strip-ppe.patch /tmp/strip-996-nowed.patch

echo "[strip-wed] === 剥离后剩余 99x 补丁 ==="
ls | grep -E "^99" || echo "（无 990-999 补丁）"
echo "[strip-wed] 完成"
