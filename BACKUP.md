# Reloc 备份索引（BACKUP）

上游 `Reukix/Reloc` 已停止维护并清空了全部 Release 附件。本仓库保留了一份可用的备份，方便日后取用。

## 1. 可安装的官方未签名 IPA

- **Release**：`v1.0.7-backup` → 附件 `Reloc-1.0.7-unsigned.ipa`（4.53 MB）
- **包信息**：`dev.reloc.ios` · v1.0.7 (8) · arm64 · 最低 iOS 16.0 · 未签名
- **SHA-256**：`8282897c8a3053e326fb21c1cf577fd6463b49a71abd6b1bea8676b38f2aa775`
- **校验来源**：与 `taijiu/Reloc`、`archivhub/Reloc`、`jeffrylvlv/Reloc`、`powerjiayun/Reloc` 四个独立镜像的 v1.0.7 IPA 字节一致
- **内置凭据**：包内自带作者打包的 `MFi/certificate.p7b` 与 `MFi/identity.pk8`
- **安装**：Sideloadly / AltStore / SideStore 自签安装；免费 Apple ID 签名 7 天有效

## 2. 停更后继续维护的源码分支

以下分支仅作源码备份，各自仍归属原 fork 作者，许可证以各分支内文件为准。

| 分支 | 来源仓库 | 版本 | 说明 |
| :--- | :--- | :--- | :--- |
| `backup/binarrii-v1.2.2` | `binarrii/Reloc` | v1.2.2 (build 16) | 最活跃的续维护版，修复会话重连/锁状态同步，许可证改为 MITNC-1.0 |
| `backup/whitesoulss-v1.1.2` | `WhiteSoulss/Reloc` | v1.1.2 (16) | 修复 Live Activity 续期、会话恢复、快捷指令、路线持久化 |
| `backup/leoter-v1.0.15` | `Leoter/Reloc` | v1.0.15 (16) | NMEA 平滑微漂移 + 强防回弹移植、性能优化、启动自动定位真实位置 |
| `backup/1194042851-v1.0.8-sim` | `1194042851/Reloc` | v1.0.8 (9) | 软件模拟定位后端（`CLSimulationManager`，免 MFi），仅限 TrollStore 安装，iOS 16.4+ |

## 3. 镜像来源（官方原版 v1.0.7 IPA）

- `taijiu/Reloc` · `ovovdev/Reloc` · `hndsonc/Reloc` · `umonaca/Reloc` · `ggllqzy/Reloc` · `xiaoad/Reloc` · `VIP4001177/Reloc` · `andy0989/Reloc` · `archivhub/Reloc` · `JessyChen210/Reloc` · `fxjch/Reloc` · `gag0723/Reloc` · `563617356/Reloc` · `xjj13659797615-cloud/Reloc`
- 直接提交在仓库文件里：`jeffrylvlv/Reloc`、`powerjiayun/Reloc`、`pnumpy/Reloc`

## 4. 说明

- 原项目作者已声明**停止更新与维护，仅限开发调试用途**，请勿用于任何违规用途。
- 除 SHA-256 为 `8282897c…2aa775` 的包以外，其他大小/哈希不同的 v1.0.7 IPA（如 4.44 MB 版本）均为第三方重新编译或修改版，安装前请自行核实。
- 不要用 iOS Safari 下载 IPA（可能截断损坏），建议电脑或 Chrome 下载后核对 SHA-256。
