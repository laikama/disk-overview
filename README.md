<div align="center">

<img src="Docs/github-social-preview-v2.png" width="100%" alt="Disk Overview — 以隐私安全的演示数据展示真实树状图界面">

<h1>Disk Overview</h1>

**一个原生 macOS 磁盘空间盘点工具。找出到底是谁占了你的硬盘。**

[简体中文](#这是什么) · [English](#english)

[![下载 Apple Silicon](https://img.shields.io/badge/Download-Apple%20Silicon-4D6BFE?logo=apple&logoColor=white)](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Apple-Silicon.zip)
[![下载 Intel](https://img.shields.io/badge/Download-Intel-0E9C8C?logo=apple&logoColor=white)](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Intel.zip)

[![License: MIT](https://img.shields.io/badge/License-MIT-5B57DE.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14%2B-lightgrey.svg)](#系统要求)
[![Swift](https://img.shields.io/badge/Swift-6-orange.svg)](https://swift.org)
[![Release](https://img.shields.io/github/v/release/laikama/disk-overview?color=4D6BFE)](https://github.com/laikama/disk-overview/releases/latest)

</div>

![扫描结果](Docs/screenshot-results.png)

## 这是什么

Disk Overview 扫描你选择的目录，按**实际占用的磁盘空间**把最大的文件和文件夹排出来，再把你想处理的项目准确定位到访达。

> [!NOTE]
> **隐私优先、完全只读。** App 不联网、不收集数据，也不会移动、删除或修改文件。本文截图全部来自虚构演示目录、容量和日期，不包含真实设备信息。

- **边扫边出结果**：不用等扫描结束，最大的项目会一边扫一边浮上来。
- **文件夹会累加**：不只是列出大文件，还会算出每个文件夹连同其内容一共占了多少。
- **列表 + 树状图 + 重复**：方块面积等于占用空间，可以逐层下钻；重复视图按内容哈希找出完全相同的副本，硬链接不虚报。
- **建议关注**：自动识别 Xcode 缓存、node_modules、旧安装包、iOS 备份这类常见空间大户并打上标签，解释删掉会怎样——只提示，绝不代删。
- **多选汇总**：⌘/⇧ 多选会自动折叠嵌套项目，显示不重复计算的合计占用。
- **只读分析**：App 不移动、不删除、不修改任何文件；快速查看后可一键在访达中定位，由你在系统界面完成处理。
- **中英双语**：默认跟随系统语言，也可以在设置（`⌘,`）里手动切换，立即生效，不用重启。
- **零依赖**：纯 Swift + SwiftUI，不用第三方库，不联网，不收集任何数据。

树状图：方块面积就是占用空间，双击文件夹逐层下钻。

![树状图](Docs/screenshot-treemap.png)

<img src="Docs/screenshot-launch.png" alt="启动界面">

## 安装

### 下载正式版本

从 [GitHub Releases](https://github.com/laikama/disk-overview/releases/latest) 下载与你的 Mac 对应的版本：

| 你的 Mac | 下载 |
| --- | --- |
| Apple Silicon（M1 / M2 / M3 / M4 / M5） | [Disk-Overview-1.1-Apple-Silicon.zip](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Apple-Silicon.zip) |
| Intel | [Disk-Overview-1.1-Intel.zip](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Intel.zip) |

不确定是哪一种？打开「终端」运行 `uname -m`：`arm64` 下载 Apple Silicon，`x86_64` 下载 Intel。每个 ZIP 旁边都有 `.sha256` 校验文件；下载到同一目录后可以运行：

```bash
shasum -a 256 -c Disk-Overview-1.1-Apple-Silicon.zip.sha256
```

> [!IMPORTANT]
> 发布包经过完整测试和临时签名，但尚未使用 Apple Developer ID 公证。首次打开时，macOS 可能要求你前往「系统设置 → 隐私与安全性」确认打开。你也可以按下面的方法从源码自行构建。

### 从源码构建

```bash
git clone https://github.com/laikama/disk-overview.git
cd disk-overview
./scripts/build-app.sh
open "dist/Disk Overview.app"
```

自己构建的 App 没有隔离标记，可以直接打开。如果你把构建产物发给别人（通过网络下载得到的副本会带上隔离标记），对方首次打开时需要在「系统设置 → 隐私与安全性」里点「仍要打开」。

### 系统要求

macOS 14 或更新版本，构建需要 Swift 6 / Xcode 16 或更新版本。

## 完全磁盘访问权限

扫描 `/`、主文件夹或 `~/Library` 时，如果没有授予「完全磁盘访问权限」，系统会对本 App 隐藏邮件、信息、各类容器目录，**统计结果会明显偏小**。

Disk Overview 会自己检测这种情况，在结果上方给出提示，并提供一个直接跳转到设置面板的按钮。授权后重新扫描即可，不需要重启 App。

## 键盘操作

| 快捷键 | 作用 |
| --- | --- |
| `⌘O` | 选择要扫描的文件夹 |
| `⇧⌘R` | 重新扫描当前位置 |
| `⌘.` | 停止扫描 |
| `⌘F` | 跳到搜索框 |
| `↑` `↓` | 在结果列表中移动选择 |
| `⇧↑` `⇧↓` | 扩展选择范围 |
| `⌘A` / `⇧⌘A` | 全选 / 取消选择 |
| `Page Up` / `Page Down` / `Home` / `End` | 快速跳转 |
| `⏎` 或 `⌘⏎` | 在访达中显示选中项 |
| `空格` 或 `⌘Y` | 快速查看选中项 |
| `⇧⌘C` | 拷贝完整路径 |
| `⌘1` / `⌘2` / `⌘3` | 切换列表 / 树状图 / 重复 |
| `⌥⌘I` | 显示 / 隐藏详情面板 |
| `⌘,` | 打开设置（语言切换） |
| `Esc` | 清除搜索框 |

列表行还支持：单击选中、⌘ 单击加选、⇧ 单击选一段、双击在访达中显示、右键菜单、悬停时出现的快捷按钮，以及**直接拖到访达或程序坞**。点击列头可以按该列排序，再点一次反转顺序。

树状图里：文件夹会一层层嵌套画出来，空间够大就一直往里画；单击选中，双击文件夹放大到它，双击文件放大到它所在的文件夹，`Esc` 或「返回上一层」回退，悬停显示名称和体积，右键菜单提供在访达中显示、快速查看和拷贝路径。扫描完成后，**任何文件夹都能一直点到最底层**。一个文件夹里超过 200 个文件时，最小的那些会合并成一个灰色的「N 个较小文件」方块 —— 它的大小就是这些文件的合计，所以方块面积始终**加起来等于**父文件夹的实际体积。

## 安全边界

Disk Overview 的发布版是只读工具，边界写在这里，也写在代码里：

- **只扫描你明确选择的位置** —— 侧边栏的快捷位置、启动页的卡片，或系统文件选择器选中的目录。除此之外不会碰任何地方。
- **绝不跟随符号链接**，避免扫描循环和越界读取；跳过的链接数量会显示出来。
- **硬链接只计一次。** 同一个文件的多个硬链接（pnpm 仓库、git 本地克隆很常见）只按第一次遇到的位置计入体积，总量不会被重复膨胀。
- **无权限的项目会被跳过并计数**，不会假装它们不存在。
- **完全只读。** App 没有永久删除、移到废纸篓、批量清理或撤销文件操作；界面只提供快速查看、拷贝路径和在访达中显示。
- **不把扫描结果当删除授权。** 文件可能在扫描后变化，因此重复检测和“建议关注”只提供判断依据，不会自动执行任何清理。
- **选中父文件夹和它里面的文件时，只统计父文件夹一次**，避免把同一片空间重复相加。
- **文件夹体积包含其内容**，所以列表里的数字会互相重叠，不能直接相加 —— 界面里也标注了这一点。

## 开发

```bash
swift build            # 构建
swift test             # 运行测试
swift run SpaceHog     # 直接运行
```

### 无头验证界面

改完界面不想手动截图对比，可以用仅在 **Debug 构建**中编译的快照开关：它会等扫描结束、渲染窗口到 PNG，然后退出。不需要录屏权限，也不需要人盯着。正式发布的 Release 二进制不包含扫描或截图命令行入口，避免其他本机进程借用 App 已获的文件访问权限。

```bash
swift run SpaceHog --scan ~/Downloads --snapshot /tmp/shot.png

# 也可以指定窗口尺寸，用来检查窄窗口下的响应式布局
swift run SpaceHog --window 900x600 --scan ~/Downloads --snapshot /tmp/narrow.png

# 以及强制深色 / 浅色外观（命令行传 -AppleInterfaceStyle 是不生效的）
swift run SpaceHog --appearance dark --scan ~/Downloads --snapshot /tmp/dark.png
```

### 重新生成图标

图标是用代码画的（`scripts/make-icon.swift`），不是二进制资源，所以改动可以直接在 diff 里看出来：

```bash
swift scripts/make-icon.swift    # 生成 .iconset、.icns 和 Docs/icon.png
```

### 添加一种语言

界面字符串以**简体中文原文作为 key**，所以源码保持可读，缺失的翻译会退回中文而不是退回 `sidebar.section.locations` 这种标识符。加一种语言只需要新增一个 `.lproj`：

```bash
mkdir -p Sources/SpaceHog/Resources/ja.lproj
cp Sources/SpaceHog/Resources/en.lproj/Localizable.strings Sources/SpaceHog/Resources/ja.lproj/
# 然后翻译等号右边，并把 ja 加进 Packaging/Info.plist 的 CFBundleLocalizations
```

`Sources/SpaceHogCore` 有自己的一份，因为它可以作为独立库被引用。

### 代码结构

| 目录 | 内容 |
| --- | --- |
| `Sources/SpaceHogCore` | 扫描器。不依赖 AppKit / SwiftUI，可以作为库单独引入。 |
| `Sources/SpaceHog` | SwiftUI 界面层。`Theme.swift` 和 `Components.swift` 是设计系统。 |
| `Tests/SpaceHogCoreTests` | 扫描器、堆、模型的单元测试。 |
| `Packaging` / `scripts` | Info.plist、图标生成、App 打包脚本。 |

`DESIGN.md` 记录了界面契约，`DECISIONS.md` 记录了每个非显然的技术决定及其原因 —— 包括几条**不要回退**的稳定性规则（比如为什么结果列表不能用 SwiftUI 的 `List`）。动手改之前值得先看一眼。

## 已知的不足

- 重复检测只比较扫描保留的大文件（默认前 5000 项、1 MB 以上），不做全盘哈希——那会把秒级分析变成小时级等待。「额外副本占用」按文件实际分配空间估算，因此不会把稀疏或压缩文件的逻辑长度当成占用；但两份互为 APFS 克隆的“重复”可能共享底层区块，系统没有公开 API 精确区分，所以它仍是上限。查重结果也可能随文件改写而过期；请先快速查看，再在访达中处理你确认过的文件。
- 正式版默认使用串行遍历，优先保证跨目录硬链接、文件夹合计和前 5000 项排名完全一致。仓库保留了实验性的并行扫描器和约 2× 的性能数据，但在跨子树硬链接的祖先合计与候选补位修正完整之前，App 不会启用它。
- 树状图在扫描完成后使用完整的目录层级，需要额外内存：每个文件夹和每个被单独保留的文件各占一个节点（实测扫描 55 万项约多 70 MB）。扫描进行中，树状图仍按当时保留的前 5000 项临时重建，层级是部分的，扫描结束后自动换成完整层级。

欢迎 issue 和 PR，先读一下 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## English

**Disk Overview** is a native, read-only macOS disk-space scanner. It walks a folder you choose, ranks the largest files and folders by the space they actually occupy on disk, and reveals anything you choose in Finder.

| Mac | Download |
| --- | --- |
| Apple Silicon (M1–M5) | [Disk-Overview-1.1-Apple-Silicon.zip](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Apple-Silicon.zip) |
| Intel | [Disk-Overview-1.1-Intel.zip](https://github.com/laikama/disk-overview/releases/latest/download/Disk-Overview-1.1-Intel.zip) |

Release builds are tested and ad-hoc signed, but not Apple-notarized; macOS may require confirmation in System Settings → Privacy & Security on first launch. Each ZIP has a matching SHA-256 checksum file.

- Results stream in while the scan runs — no waiting for a full pass.
- Folder totals are aggregated recursively, so you find the heavy directory, not just the heavy file.
- **List, treemap and duplicates views** (⌘1/⌘2/⌘3). Box area is space used; folders are nested as deep as the space allows, and once a scan finishes every folder can be opened all the way down; double-click a folder to zoom into it (a file zooms to its folder), right-click to act on a tile. Past 200 files in one folder, the smallest are folded into a grey "N smaller files" box, so the boxes always add up to the folder they describe. The duplicates view hashes the retained files on demand and groups byte-identical copies — hard links are never miscounted as duplicates.
- **Suggestions**: well-known space sinks (Xcode caches, node_modules, old installers, iOS backups…) get an advisory tag explaining what deleting them costs. It informs — it never deletes.
- **Quick Look** with Space or ⌘Y, exactly like the Finder — inspect a file without opening it.
- **Multi-select** with ⌘/⇧ and a nested-item-aware allocated-size total, plus one-click reveal in Finder.
- **Hardlinks are counted once**, so pnpm stores and local git clones don't inflate the totals.
- **Read-only by design:** the app never moves, deletes, or modifies files. Cleanup stays visible and user-controlled in Finder.
- Available in English and Simplified Chinese — follows the system language by default, switchable instantly in Settings (`⌘,`).
- No third-party dependencies, no network access, no telemetry.
- Detects missing Full Disk Access and offers to open the right settings pane, instead of silently under-reporting.

```bash
git clone https://github.com/laikama/disk-overview.git
cd disk-overview
./scripts/build-app.sh && open "dist/Disk Overview.app"
```

Requires macOS 14+ and Swift 6 to build.

Adding a language is one new `.lproj`: the translation keys are the Simplified Chinese source strings, so a missing translation falls back to readable Chinese rather than to an identifier. Copy `Sources/SpaceHog/Resources/en.lproj/Localizable.strings`, translate the right-hand side, and add the language to `CFBundleLocalizations` in `Packaging/Info.plist`.

See `DESIGN.md` for the UI contract and `DECISIONS.md` for the reasoning behind the non-obvious choices — including several hard-won stability rules that should not be regressed, and measured numbers showing where scan time actually goes.

Licensed under the [MIT License](LICENSE).
