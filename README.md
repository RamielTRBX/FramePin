# FramePin

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)](#系统要求)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange)](#从源码构建)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

一个轻量的 macOS 原生局域网 NAS 团队审片工具，面向影视后期与内容制作团队，提供精确到帧的回看播放、画面坐标打标、段落批注、多角色双轨会签定稿以及封面方案对比。

> 无需搭建独立后台服务器，直接基于公司 NAS 或 macOS 文件共享（SMB）即可多人实时协作。

<img src="docs/app-icon.png" width="180" alt="FramePin icon">

## 功能

- **精确到帧的 NLE 审片工作台**：基于 GPU 硬件合成的 `AVPlayerLayer` 与单并发 Seek 合并锁，拖拽不堆积解码队列，支持 `← / →` 单帧步进与 `⇧← / ⇧→` 5 帧步进。
- **视口虚拟化双轨时间轴（最高 `60x` 缩放）**：面向长达 1.5 小时以上的超长视频设计，仅绘制当前可见视口刻度与标记，配合底部常驻全景微缩导航条（Minimap），拖拽与缩放恒定流畅且手柄不会拖出窗口外。
- **画面内容标点（0 像素偏移）**：直接读取 `AVPlayerLayer.videoRect` 真实显示区域，横屏、竖屏、宽银幕视频单击画面任意位置均可精准落点。
- **直观的段落批注**：激活段落模式后，时间轴选中区间高亮着色、其余部分自动置灰；既可直接拖动轨道上的 `‹ ›` 入/出点手柄微调，也可以直接点击「设为起点 / 设为终点」零门槛选段。
- **多用户无冲突实时同步**：每条批注、回复、已解决标记与签核均以独立小事件文件追加写入隐藏目录 `.framepin-review/`，多人同时在 NAS 上审片 100% 零写覆盖冲突，后台增量拉取不阻塞主线程。
- **双轨会签定稿**：支持 `剪辑师`、`剪辑组负责人`、`编辑`（支持多位编辑）与 `编辑负责人` 四种角色；剪辑组负责人与编辑侧同时通过即自动标记为「已定稿」，左侧项目文件夹自动以小红点 / 绿色「已通过」提示进度。
- **版本堆叠与切换**：同目录下带版本号的视频（如 `项目_V1.mov`、`项目v2.mp4`）自动归组，顶栏下拉即可保留当前时间码无缝切版。
- **封面方案对比**：支持拖入 2–3 版封面图或从当前视频帧一键截帧，支持在封面上直接标点批注、勾选最终选用封面，以及一键下载视频与封面到本地自选目录。
- **剪辑软件标记导出**：一键将批注导出为 **DaVinci Resolve CSV** 或 **FCPXML（Final Cut Pro / Premiere Pro）** 时间线标记。

## 系统要求

- macOS 14 Sonoma 或更高版本
- 局域网 NAS / SMB 共享目录（或任意本地文件夹 / 本机 macOS 文件共享）

## 安装

1. 从 [Releases](https://github.com/RamielTRBX/FramePin/releases) 下载最新的 `FramePin.dmg`。
2. 打开 DMG。
3. 将 `FramePin.app` 拖入“应用程序”文件夹。
4. 首次打开若系统提示无法验证开发者，在「系统设置 → 隐私与安全性」中点击“仍要打开”即可。

本地构建的应用使用 ad-hoc 签名，未经过 Apple 公证。

## 使用

### 1. 连接公司 NAS 审片目录
1. 在 Finder 按 `⌘K`（连接服务器），输入公司 NAS 地址（如 `smb://192.168.x.x`）挂载共享盘。
2. 打开 `FramePin.app`，点击「选择 NAS / 共享目录…」，团队全员选择 NAS 中的**同一个总审片文件夹**（需具备读与写权限）。
3. 点击左下角头像设定你的**用户名与审片角色**（`剪辑师 / 剪辑组负责人 / 编辑 / 编辑负责人`）。
4. 点击右上角「上传成片（`⌘U`）」上传视频，同事即可实时看到并开始帧级打标、段落批注与会签定稿。

> 建议在 macOS「系统设置 → 通用 → 登录项与扩展」中把已挂载的 NAS 磁盘加入登录项，开机自动连接。

### 2. 用自己的 Mac 当临时服务器试用
点击左下角 **「本机共享」**，即可一键查看本机局域网 `smb://` 地址并直达 macOS「文件共享」系统设置，同事挂载后即可直接体验多人实时协同。

## 快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `Space` | 播放 / 暂停 |
| `J` / `K` / `L` | 倒放 / 暂停 / 倍速播放 |
| `←` / `→` | 单帧后退 / 前进 |
| `⇧←` / `⇧→` | 步进 5 帧 |
| `⌘ / ⇧ + 滚轮` | 滚轮逐帧 / 5 帧微调（视频区、时间轴、底栏均生效） |
| `⌥ + 滚轮` / `=` / `-` | 放大 / 缩小时间轴（最高 `60x`） |
| `\` 或 `⇧Z` | 一键重置为完整全片视图 |
| `I` / `O` | 设段落起点 / 终点 |
| `⌥X` / `Esc` | 清除段落选区或画面标点 |
| `↑` / `↓` | 跳到上一条 / 下一条批注标记 |
| `⌘U` / `⌥⌘I` | 上传成片 / 显隐右侧批注栏 |
| `⌘,` | 打开偏好设置 |

## 数据存储与隐私

- **纯本地 / 局域网运行**：不连接任何第三方云服务，不上传视频或用户信息。
- **无冲突事件日志**：审片批注、会签记录与封面方案存储在对应视频同目录的隐藏文件夹 `.framepin-review/` 内，随项目文件夹迁移而保留。
- **个人偏好**：用户名、角色、NAS 根目录路径与同步间隔仅保存在本机 `UserDefaults`（`com.framepin.app`）。

## 从源码构建

要求安装 Xcode 或匹配版本的 macOS Command Line Tools。

```sh
./build-preview.sh
```

脚本会自动编译 Release 版本、通过原生 CoreGraphics 重新生成多分辨率 `AppIcon.icns`，并在 `dist/FramePin.app` 与桌面输出 `FramePin.dmg`。

## 项目结构

```text
Sources/DIGINFlowLite/
  ReviewModels.swift        角色、双轨会签、批注/封面事件归约与版本号解析
  FramePlayerEngine.swift   AVPlayerLayer 封装、单并发 Seek 锁、PR 快捷键与滚轮监听
  NASReviewStore.swift      后台 actor NAS 存储、追加式增量同步、流式上传下载与 Marker 导出
  ReviewStageView.swift     画面标点画布、视口虚拟化双轨时间轴、全景导航条与封面对比台
  ReviewWorkspaceApp.swift  原生三栏主窗口、侧栏目录树、右栏批注检查器、设置与关于面板
Packaging/
  Info.plist                应用 Bundle 配置
scripts/
  make_icon.swift           CoreGraphics 原生 macOS 图标生成脚本
build-preview.sh            一键编译、图标生成、签名与 DMG 打包脚本
```

## 许可证

[MIT](LICENSE)
