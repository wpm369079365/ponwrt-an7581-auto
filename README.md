# PonWrt AN7581 Auto Build

自动拉取 [`wuziwei/ponwrt-AN7581`](https://github.com/wuziwei/ponwrt-AN7581) **最新 master** 源码，打上本仓库的定制补丁，构建两个 AN7581 光猫机型的固件并发布 Release。

## 构建机型

| 机型 | profile | 说明 |
|---|---|---|
| **FiberHome HG5585F-CT** | `fiberhome_hg5585f-ct` | 电信版，带 MT7916D WiFi，保留全套有线 PPE/NPU + 无线 WED/NPU 硬件加速 |
| **Nokia XG-140G-MD** | `nokia_xg-040g-md-ubi` | 无无线，剥离 WED/WiFi 内核补丁，保留有线 NPU 加速；DTS 显示名改为 XG-140G-MD |

## 插件白名单

只保留 4 类：

- **DDNS**（ddns-scripts + 各服务商脚本 + luci-app-ddns）
- **Honk**（eBPF 透明代理，**full 变体 + embedded UI**）
- **KMS**（vlmcsd + luci-app-vlmcsd）
- **OpenList**（openlist + luci-app-openlist）

**不含 IPTV**（br-iptv / rtp2httpd / msd_lite / udpxy / iptv.m3u 全部移除），不含 tailscale / maofan 主题 / hqos / ttyd 等非白名单插件。

## ⭐ Honk full 变体的 Web 面板修复（本仓库核心修复）

### 问题

上游 `wuziwei/ponwrt-AN7581` 的 honk 默认是 **native-api** 变体。有人直接把 `honk-install` 的 `DEFAULT_VARIANT` 改成 `full` 想用 full 内核，结果 **Web 面板（9527）打不开**。

### 根因

 honk 的 `native_api.ui` 配置决定面板资源从哪来：

| 变体 | core 内嵌 UI？ | honk-install 是否下载 doona-lite | 正确的 `ui` 配置 |
|---|---|---|---|
| **native-api** | ❌ 不含 | ✅ 下载到 `/etc/honk/data/doona-lite` | `ui: '/etc/honk/data/doona-lite'` |
| **full** | ✅ 内嵌 doona | ❌ 跳过下载 | `ui: 'embedded'` |

上游 `config.dae` 写的是外置路径 `ui: '/etc/honk/data/doona-lite'`。只改变体为 full 而不改这行 → full 的 install 脚本压根不下载 doona-lite → 那个目录不存在 → honk-core 启动时 native_api listener 找不到 UI 目录 → **面板打不开**。

### 修复（`scripts/patch-honk-full.sh`，两处必须配对）

1. `package/honk/files/honk-install`：`DEFAULT_VARIANT="native-api"` → `"full"`
2. `package/honk/files/config.dae`：`ui: '/etc/honk/data/doona-lite'` → `ui: 'embedded'`

官方依据：honk reference/experimental 的 `native_api.ui` —— `embedded`/`embedded-lite` 只有在构建含 `native-ui` feature（即 full 发布产物）时可用；构建里没有 `native-ui` 却启用内嵌托管会启动失败。**即 full 变体 ⇔ ui: embedded 必须成对出现。**

脚本幂等，且在 CI 里有硬校验：两处任一不到位直接 fail，避免产出打不开面板的固件。

## XG-140G-MD 无无线的补丁处理（`scripts/patch-strip-wed.sh`）

上游补丁栈里 991 与 992 是配套的：

- 991 删掉了 `airoha_ppe_flush_sram_entries` 里的局部 `int err` 声明，依赖 992 把外层声明补成 `int i, err;`
- 992 同时含 WED 适配（仅无线需要）

对无无线的 XG-140G-MD，直接删掉 992 会导致编译报错 `airoha_ppe.c:1647: 'err' undeclared`。脚本的做法：

1. 删除纯 WED/WiFi 补丁 990-01/990-02/993/994/996/997
2. **动态**从上游 992 提取 ppe.c 的 `int i, err;` 声明修复 hunk，另存为独立补丁保留（动态提取避免上游行号漂移）
3. 保留 991/995（有线 NPU 加速需要）

另外 `scripts/patch-xg140md-name.sh` 把 DTS model 与设备别名改成 XG-140G-MD（仅显示名，`compatible` 不变）。

## 触发方式

- **定时**：每天北京时间 03:30 检查上游；上游无新提交则跳过（对比最近 Release body 里记录的 upstream SHA）
- **手动**：Actions → Build PonWrt → Run workflow，可指定 `device`（all / hg5585f-ct / xg140md）和 `upstream_ref`
- **推送**：改本仓库 configs/scripts/files/workflow 会自动触发

CI 会 fetch 精确的 upstream SHA 再 checkout，避免构建期间上游又更新导致产物不一致。

## 刷机提示

- 两机型固件互不通用，**别混刷**（文件名带 `.hg5585f-ct.` / `.xg140md.` 标识）
- 升级用 `squashfs-sysupgrade.itb`；从官方固件首刷先用 `initramfs-recovery.itb` 救砖进系统
- Honk core 首次开机需联网在线下载（full 变体）；面板地址 `http://<路由器IP>:9527/`，首次访问创建管理员
- 固件未预置 root 密码，刷完请第一时间设置
