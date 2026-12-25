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
#   1. 删掉纯 WED/WiFi 补丁：990-01, 990-02, 992, 994, 996, 997,
#      998-10/11/12（direct intra-bss offload，依赖 airoha_wed.c 与 airoha_intra_template）、
#      998-14（IPv6 WED/bridge SMAC，第 9 参数 is_bridge 与 WED 分支依赖前述补丁）、
#      998-16（WED SER IRQ/WDMA restart，仅改 airoha_wed.c）
#   2. 从上游 992 里动态提取 ppe.c 的 err 声明修复 hunk，另存为独立补丁放回。
#      动态提取（而非硬编码）避免上游 airoha_ppe.c 行号漂移导致补丁失效。
#
#   3. 998-01 同时改 airoha_ppe.c 与 airoha_wed.c：
#        - airoha_wed.c 由 990-02 新建（唯一创建者），本变体已删 990-02，
#          该文件不存在 → 整块补丁无法应用。
#        - 但它的 airoha_ppe.c 段（禁用 AN7581 LAN GDM 出口的 IB2_FAST_PATH）
#          是纯有线修复，XG-140G-MD 同样需要。
#      故与 992 同法：从 998-01 里提取 airoha_ppe.c 段，另存为独立补丁放回。
#
#   4. 996 的 airoha_eth.c 段包含 QDMA LAN/WAN SRAM 动态拥塞阈值，998-13 的
#      hunk #1 直接替换这段代码；整块删除 996 会导致 998-13 Hunk #1 FAILED。
#      故提取其 QDMA 拥塞阈值 hunk 另存为独立补丁放回（见步骤 2.5）。
#
#   5. 998-10 的 airoha_ppe.c 头部 hunk 插入了 <linux/jhash.h> 与
#      <linux/seq_file.h>，上游 999-03 的 hunk #1 以这两行为既有上下文；
#      整块删除 998-10 会导致 999-03 "Hunk #1 FAILED at 5"。
#      故只提取 998-10 的首个 include hunk 另存为独立补丁放回（见步骤 3.5），
#      不引入任何 WED/intra-bss 卸载逻辑。
#
#   6. 993 虽名为 npu-wlan-offload-compat，实际只修改头文件
#      include/linux/soc/airoha/airoha_offload.h：定义 AIROHA_PPE_RX_GEM_NONE、
#      airoha_ppe_dev.ops.check_skb_reason 成员与内联 helper（无任何 .c 逻辑）。
#      保留的纯有线补丁 998-04 会实现并赋值 ops.check_skb_reason、引用该宏；
#      删掉 993 会导致编译报 'AIROHA_PPE_RX_GEM_NONE' undeclared 与
#      'struct <anonymous>' has no member named 'check_skb_reason'。
#      故 993 必须保留（仅头文件声明，不引入 WED 逻辑）。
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
  "994-net-airoha-npu-mt7916-98k-rx-compat.patch"
  "996-net-airoha-fix-an7581-wlan-rx-ppe-fastpath-and-qdma-cngst.patch"
  "996-net-airoha-fix-ipv6-wed-and-bridge-smac.patch"
  "997-net-airoha-wed-fix-ser-irq-and-wdma-restart.patch"
  "998-10-net-airoha-add-direct-intra-bss-ppe-offload.patch"
  "998-11-net-airoha-extend-direct-intra-bss-offload-to-ipv6.patch"
  "998-12-net-airoha-extend-direct-intra-bss-offload-to-udp.patch"
  "998-14-net-airoha-fix-ipv6-wed-and-bridge-smac.patch"
  "998-16-net-airoha-wed-fix-ser-irq-and-wdma-restart.patch"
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

# --- 2.5 从 996 提取纯有线 QDMA SRAM 拥塞阈值 hunk ----------------------------
# 上游 996 同时改 airoha_eth.c（QDMA LAN/WAN SRAM 动态阈值，纯有线所需）、
# airoha_ppe.c 与 airoha_wed.c（WED/WiFi）。998-13 的 hunk #1 直接替换 996
# 引入的 `if (num_desc != 0x4000) { thresholds[0].max = (num_desc * 9) / 10; ... }`
# 代码块；若整块删除 996，998-13 必然 Hunk #1 FAILED。
# 故提取 996 的 airoha_eth.c 中 QDMA 拥塞阈值 hunk（跳过 593 行 FE PCE
# 组播拷贝改动），另存为独立补丁放回 996 位置，维持补丁顺序。
SRC_996=""
for cand in 996-*.patch; do
  [ -e "$cand" ] || continue
  SRC_996="$cand"
  break
done
ORIG_996="target/linux/airoha/patches-6.18/${SRC_996:-996-net-airoha-fix-an7581-wlan-rx-ppe-fastpath-and-qdma-cngst.patch}"
if git show "HEAD:$ORIG_996" > /tmp/996-orig.patch 2>/dev/null && [ -s /tmp/996-orig.patch ]; then
  awk '
    /^--- a\/drivers\/net\/ethernet\/airoha\/airoha_eth\.c$/ { found=1; print; next }
    found && /^--- a\// { exit }
    found && /^@@ -593,/ { skip=1; next }
    found && /^@@ / { skip=0 }
    found && !skip { print }
  ' /tmp/996-orig.patch > /tmp/996-qdma-hunk.patch
  if grep -q "thresholds\[0\].max = (num_desc \* 9) / 10" /tmp/996-qdma-hunk.patch; then
    cp /tmp/996-qdma-hunk.patch "996-net-airoha-qdma-sram-cngst.patch"
    echo "[strip-wed] ✅ 996 已剥离 WED 段，仅保留 QDMA SRAM 拥塞阈值修复"
  else
    echo "[strip-wed] 警告: 未从 996 提取到 QDMA 阈值 hunk，998-13 可能失败" >&2
  fi
  rm -f /tmp/996-orig.patch /tmp/996-qdma-hunk.patch
else
  echo "[strip-wed] 提示: 无法读取原始 996 补丁（上游可能已移除）" >&2
fi

# --- 3. 处理 998-01（改 airoha_wed.c，该文件由已删除的 990-02 创建）-----------
# 998-01 有两个 hunk：
#   (a) airoha_ppe.c：禁用 AN7581 LAN GDM 出口的 AIROHA_FOE_IB2_FAST_PATH
#       —— 纯有线修复，消除 98K NPU 上行周期性突发丢包与 TCP 停顿，本变体必须保留。
#   (b) airoha_wed.c：WED v1 中断掩码改用 txfree_tbit —— 仅无线需要，丢弃。
# 处理方式：把 998-01 改写为只含 ppe.c 段的补丁（保留 998 编号前缀以维持补丁顺序）。
SRC_998_01=""
for cand in 998-01-*.patch; do
  [ -e "$cand" ] || continue
  SRC_998_01="$cand"
  break
done

if [ -n "$SRC_998_01" ]; then
  cp "$SRC_998_01" /tmp/998-01-orig.patch

  # 提取 airoha_ppe.c 段（从 --- a/.../airoha_ppe.c 到下一个 --- a/ 或文件末尾）
  awk '
    /^--- a\/drivers\/net\/ethernet\/airoha\/airoha_ppe\.c$/ { found=1; print; next }
    found && /^--- a\// { exit }
    found && /^diff --git/ && !/airoha_ppe\.c/ { exit }
    found { print }
  ' /tmp/998-01-orig.patch > /tmp/998-01-ppe-hunk.patch

  if grep -q "AIROHA_FOE_IB2_FAST_PATH" /tmp/998-01-ppe-hunk.patch; then
    # awk 已包含 --- a/ 与 +++ b/ 头，直接落盘，勿再补头
    cp /tmp/998-01-ppe-hunk.patch "$SRC_998_01"
    echo "[strip-wed] ✅ 998-01 已剥离 airoha_wed.c hunk（该文件随 990-02 一并删除）"
    grep -n "AIROHA_FOE_IB2_FAST_PATH" "$SRC_998_01"
  else
    echo "[strip-wed] 警告: 998-01 中未找到 IB2_FAST_PATH 修复，上游可能已改动" >&2
    echo "[strip-wed] 警告: 保留原 998-01 补丁，XG-140G-MD 构建可能因缺 airoha_wed.c 而失败" >&2
  fi
  rm -f /tmp/998-01-orig.patch /tmp/998-01-ppe-hunk.patch
else
  echo "[strip-wed] 提示: 未找到 998-01 补丁（上游已移除？），无需处理"
fi

# --- 3.5 保留 998-10 的 airoha_ppe.c 头部 include hunk -----------------------
# 上游 999-03-net-airoha-learn-dsfield-per-direction.patch 的 hunk #1 把
# 998-10 插入的 <linux/jhash.h> / <linux/seq_file.h> 当作既有上下文；
# 整块删除 998-10 会导致 "Hunk #1 FAILED at 5"。
# 这里仅提取 998-10 第一个 hunk（纯头文件依赖），按原 998-10 排序位置放回，
# 不引入 WED / direct intra-bss offload 逻辑。
SRC_998_10=""
for cand in 998-10-*.patch; do
  [ -e "$cand" ] || continue
  SRC_998_10="$cand"
  break
done

ORIG_998_10="target/linux/airoha/patches-6.18/${SRC_998_10:-998-10-net-airoha-add-direct-intra-bss-ppe-offload.patch}"
if git show "HEAD:$ORIG_998_10" > /tmp/998-10-orig.patch 2>/dev/null && [ -s /tmp/998-10-orig.patch ]; then
  awk '
    /^--- a\/drivers\/net\/ethernet\/airoha\/airoha_ppe\.c$/ { found=1; hdr=1 }
    found && hdr && /^\+\+\+ b\// { hdr=0; print; next }
    found && /^@@ / { hunks++; if (hunks > 1) exit }
    found { print }
  ' /tmp/998-10-orig.patch > /tmp/998-10-include-hunk.patch
  if grep -q "+#include <linux/jhash.h>" /tmp/998-10-include-hunk.patch \
     && grep -q "+#include <linux/seq_file.h>" /tmp/998-10-include-hunk.patch; then
    cp /tmp/998-10-include-hunk.patch "998-10-net-airoha-ppe-include-deps.patch"
    echo "[strip-wed] ✅ 已保留 998-10 的 ppe.c include hunk（供 999-03 上下文匹配）"
  else
    echo "[strip-wed] 警告: 未从 998-10 提取到 jhash/seq_file include hunk，999-03 可能失败" >&2
  fi
  rm -f /tmp/998-10-orig.patch /tmp/998-10-include-hunk.patch
else
  echo "[strip-wed] 提示: 无法读取原始 998-10 补丁（上游可能已移除）" >&2
fi

echo "[strip-wed] === 剥离后剩余 WED 相关补丁 ==="
ls | grep -E "^99[0-9]" || echo "（无 990-999 补丁）"
echo "[strip-wed] 完成"
