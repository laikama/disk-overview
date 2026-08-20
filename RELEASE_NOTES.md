# Disk Overview v1.1

Disk Overview 是一款快速、隐私优先的原生 macOS 磁盘空间分析工具。

## 下载

| 你的 Mac | 发布文件 |
| --- | --- |
| Apple Silicon（M1 / M2 / M3 / M4 / M5） | `Disk-Overview-1.1-Apple-Silicon.zip` |
| Intel | `Disk-Overview-1.1-Intel.zip` |

每个 ZIP 都附带同名 `.sha256` 文件。把两者下载到同一目录后运行：

```bash
shasum -a 256 -c Disk-Overview-1.1-Apple-Silicon.zip.sha256
```

## 本次发布

- 扫描结果实时出现，并按实际磁盘占用排序
- 列表、树状图和重复文件三种视图
- 常见空间大户提示，只解释风险，绝不自动删除
- 多选汇总与一键在访达中定位
- 中英文界面，可在设置中立即切换
- Apple Silicon 与 Intel 独立构建包，并附 SHA-256 校验文件

## 安全与隐私

应用不联网、不收集数据，只扫描你明确选择的位置。v1.1 为完全只读版本：不会移动、删除或修改任何文件，清理操作由你在访达中完成。

> [!IMPORTANT]
> 发布包经过测试和临时签名，但尚未经过 Apple Developer ID 公证。首次打开时，macOS 可能阻止直接打开；请前往“系统设置 → 隐私与安全性”，确认打开 Disk Overview。也可以直接从源码自行构建。

---

Disk Overview is a fast, private, read-only native macOS disk-space analyzer with list, treemap, duplicate detection, Finder handoff, and English/Chinese localization.

Download `Disk-Overview-1.1-Apple-Silicon.zip` for M-series Macs or `Disk-Overview-1.1-Intel.zip` for Intel Macs. Each archive has a separate matching `.sha256` checksum asset.

Release binaries are tested and ad-hoc signed, but not Apple-notarized. macOS may require confirmation in System Settings → Privacy & Security on first launch. The source is fully available under the MIT License.
