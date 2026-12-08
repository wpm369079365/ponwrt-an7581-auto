#!/usr/bin/env bash
# ==============================================================================
# patch-xg140md-name.sh — 让 XG-140G-MD 在 LuCI/系统信息里正确显示机型名
#
# 上游只有 nokia_xg-040g-md-ubi 设备定义（XG-040G-MD），与 XG-140G-MD
# 硬件兼容（同 AN7581 平台、同 UBI 布局），固件本身通用。
# 本脚本：
#   1. DTS model: "Nokia XG-040G-MD (UBI)" -> "Nokia XG-140G-MD (UBI)"
#      （仅改显示名，compatible 保持不变，不影响驱动匹配）
#   2. an7581.mk: 给 040g-md-ubi 设备加 DEVICE_ALT0_MODEL / SUPPORTED_DEVICES，
#      让从 XG-140G-MD 原厂/其他固件 sysupgrade 过来时校验通过
#
# 用法：bash scripts/patch-xg140md-name.sh <源码根路径>
# 幂等。
# ==============================================================================
set -euo pipefail

ROOT="${1:-.}"
cd "$ROOT"

DTS="target/linux/airoha/dts/an7581-nokia_xg-040g-md-ubi.dts"
MK="target/linux/airoha/image/an7581.mk"

echo "[xg140md-name] 源码根: $(pwd)"

# --- 1. DTS model 显示名 ------------------------------------------------------
if grep -q 'model = "Nokia XG-040G-MD (UBI)";' "$DTS"; then
    sed -i 's/model = "Nokia XG-040G-MD (UBI)";/model = "Nokia XG-140G-MD (UBI)";/' "$DTS"
    echo "[xg140md-name] DTS model -> Nokia XG-140G-MD (UBI)"
elif grep -q 'model = "Nokia XG-140G-MD (UBI)";' "$DTS"; then
    echo "[xg140md-name] DTS model 已是 XG-140G-MD，跳过"
else
    echo "[xg140md-name] 警告: 未识别的 DTS model 行" >&2
fi

# --- 2. an7581.mk 设备别名 ----------------------------------------------------
if ! grep -q "DEVICE_ALT0_MODEL := XG-140G-MD" "$MK"; then
    python3 - "$MK" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
anchor = "define Device/nokia_xg-040g-md-ubi\n"
addition = (
    "  DEVICE_ALT0_VENDOR := Nokia Bell\n"
    "  DEVICE_ALT0_MODEL := XG-140G-MD\n"
    "  SUPPORTED_DEVICES += nokia,xg-140g-md\n"
)
if anchor in s:
    s = s.replace(anchor, anchor + addition, 1)
    p.write_text(s, encoding="utf-8")
    print("[xg140md-name] an7581.mk: XG-140G-MD 别名已加入")
else:
    print("[xg140md-name] 警告: 未找到 Device/nokia_xg-040g-md-ubi 锚点", file=sys.stderr)
PY
else
    echo "[xg140md-name] an7581.mk 别名已存在，跳过"
fi

echo "[xg140md-name] === 校验 ==="
grep -n 'model = ' "$DTS" | head -1
grep -n "XG-140G-MD" "$MK" | head -3
echo "[xg140md-name] 完成"
