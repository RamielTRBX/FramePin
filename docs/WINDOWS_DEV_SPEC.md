# FramePin Windows 客户端开发与协议对接文档

本文档用于指导 Windows 端（x86_64）客户端开发，确保 **Windows 客户端与 macOS 版 FramePin 挂载同一个 NAS / SMB 共享目录时，实现 100% 互通与实时双向协作**。

---

## 一、推荐技术栈（性能优先）

| 层级 | 推荐方案 | 原因 |
| :--- | :--- | :--- |
| **桌面壳与界面** | **Tauri 2 (Rust + React/TypeScript)** 或 **C# WPF / WinUI 3** | 打包体积小、性能高、原生文件读写快 |
| **视频解码引擎（关键）** | **libmpv (`mpv`)** 或 **FFmpeg + D3D11VA** | 后期审片常含 `.mov` / ProRes / 10-bit 4:2:2 素材，Windows 浏览器自带 `<video>` 无法播放；`libmpv` 支持全格式硬解、精确逐帧步进（`frame-step` / `frame-back-step`）和真实显示矩形查询 |
| **时间轴渲染** | **HTML5 `<canvas>` / Skia / Direct2D** | 支持最高 `60x` 缩放与视口虚拟化绘制（只画可见区间刻度与标记） |
| **SMB 挂载注意** | 建议引导 Windows 用户用 `net use Z: \\IP\共享名 /user:账号 密码` 挂载为盘符，或直接选择 UNC 路径 `\\IP\共享名` | 避免 Windows 资源管理器 `smb://` 协议不兼容 |

---

## 二、NAS 目录结构与版本归组规则

### 1. 根目录与项目文件夹
- 用户选择一个共享根目录（例如 `Z:\团队审片`）。
- 根目录下的子文件夹即 **项目文件夹**（跳过 `.` 开头的隐藏目录及符号链接）。
- 支持扩展名的视频文件：`mov`, `mp4`, `m4v`, `mxf`, `mkv`, `avi`, `mts`, `m2ts`（大小写不敏感）。

### 2. 版本堆叠解析规则（必须与 Mac 端一致）
同文件夹内的视频按「去版本号后的主干名（小写）」归组排序（最新版本排最前）：
- 正则：`^(.*?)[\s._-]*[vV](\d{1,3})(?:[\s._-]+(?:final|cut|edit|fix|master|rev\d*))?$`（忽略大小写）
  - 示例：`斐乐_DIGIN_V3.mov` → `stem = "斐乐_DIGIN"`、`label = "V3"`、`versionNumber = 3`
  - 示例：`xxx-xxxv1.mp4` → `stem = "xxx-xxx"`、`label = "V1"`、`versionNumber = 1`
  - 未匹配到版本号时：`stem = 原文件名(去扩展名)`、`label = null`、`versionNumber = 0`
- `groupStemKey` 清洗规则：仅保留字母、数字、`-`、`_`，其余字符全部替换为 `_`，去掉首尾 `_`，最多截断至 80 字符；若为空则取 `"clip"`。

### 3. 审片隐藏数据目录结构
在视频所在的**同级目录**下创建 `.framepin-review`：

```text
项目目录/
  ├─ 片名_V1.mov
  ├─ 片名_V2.mov
  └─ .framepin-review/
       ├─ v_<sanitizeKey("片名_V2.mov")>/
       │    └─ events/
       │         ├─ 1733210001234-<UUID>.json   # 该版本视频的评论、回复、解决、会签事件
       │         └─ ...
       └─ g_<groupStemKey>/
            ├─ covers/                          # 该片各版本共用的 2~3 版封面图片
            │    ├─ 封面A.png
            │    └─ 封面B.jpg
            └─ events/
                 ├─ 1733210005678-<UUID>.json   # 封面标点与选用终版封面事件
                 └─ ...
```

---

## 三、NAS 零冲突事件日志协议（核心）

### 1. 写入原则（Append-Only）
- **绝对禁止**多人修改同一个 `comments.json`！
- 每次新增评论、回复、标记已解决、删除、会签通过、封面标点，都在对应的 `events/` 目录下**新建一个独立 JSON 文件**：
  - 文件名格式：`<毫秒时间戳>-<UUID大写>.json`（例如 `1733210001234-9A1B2C3D-....json`）
  - 写入方式：先写临时文件再原子重命名（Atomic Write）。
- **读取与增量同步（建议每 2 秒轮询一次目录文件名）**：
  - 只解析本地缓存里**尚未出现过的新文件名**；目录文件名集合未变化时不读文件内容，实现 0 额外磁盘开销。

### 2. 精确 JSON 结构（必须严格匹配 Mac 版 Swift `Codable` 格式）

时间格式统一为 **ISO-8601（UTC，例如 `"2026-12-04T07:30:00Z"`）**。

#### 枚举：`role`（必须使用以下中文原值）
- `"剪辑师"`（不可参与会签）
- `"剪辑组负责人"`（剪辑侧会签）
- `"编辑"`（编辑侧会签，支持多位编辑）
- `"编辑负责人"`（编辑侧负责人会签）

#### 外层事件信封 `ReviewEventEnvelope`
```json
{
  "id": "UUID字符串",
  "timestamp": "2026-12-04T07:30:00Z",
  "payload": { ... }
}
```

#### 9 种 `payload` 格式（Swift 自动生成的枚举 JSON 格式）

1. **新增视频批注 (`addComment`)**
```json
"payload": {
  "addComment": {
    "_0": {
      "id": "UUID",
      "sequenceNumber": 0,
      "timeSeconds": 12.48,
      "endTimeSeconds": 16.32,
      "annotationX": 0.482,
      "annotationY": 0.615,
      "body": "这里切换太快，建议延长 6 帧",
      "author": "张三",
      "role": "编辑",
      "createdAt": "2026-12-04T07:30:00Z",
      "isResolved": false,
      "replies": []
    }
  }
}
```
> 说明：`endTimeSeconds`、`annotationX`、`annotationY` 为可空字段（单帧无标点时可省略或为 `null`）；`annotationX / annotationY` 是相对于**实际视频画面区域（不含黑边）**的 `0.0 ~ 1.0` 归一化坐标。

2. **回复评论 (`addReply`)**
```json
"payload": {
  "addReply": {
    "commentID": "原评论UUID",
    "reply": {
      "id": "新回复UUID",
      "author": "李四",
      "role": "剪辑师",
      "body": "已按意见微调",
      "createdAt": "2026-12-04T07:31:00Z"
    }
  }
}
```

3. **标记已解决 / 重新打开 (`setResolved`)**
```json
"payload": {
  "setResolved": {
    "commentID": "评论UUID",
    "resolved": true
  }
}
```

4. **删除评论 (`deleteComment`)**
```json
"payload": {
  "deleteComment": {
    "commentID": "评论UUID"
  }
}
```

5. **会签通过 / 撤销通过 (`setApproval`)**
```json
"payload": {
  "setApproval": {
    "reviewerName": "王五",
    "role": "剪辑组负责人",
    "approved": true
  }
}
```

6. **新增封面标点 (`addCoverPin`)**
```json
"payload": {
  "addCoverPin": {
    "_0": {
      "id": "UUID",
      "sequenceNumber": 0,
      "coverFilename": "封面A.png",
      "x": 0.5,
      "y": 0.3,
      "body": "主标题字号再大一点",
      "author": "赵六",
      "role": "编辑负责人",
      "createdAt": "2026-12-04T07:35:00Z",
      "isResolved": false
    }
  }
}
```

7. **封面标点已解决 (`setCoverPinResolved`)**
```json
"payload": {
  "setCoverPinResolved": {
    "pinID": "标点UUID",
    "resolved": true
  }
}
```

8. **删除封面标点 (`deleteCoverPin`)**
```json
"payload": {
  "deleteCoverPin": {
    "pinID": "标点UUID"
  }
}
```

9. **选用最终封面 (`selectCover`)**
```json
"payload": {
  "selectCover": {
    "filename": "封面A.png",
    "reviewerName": "赵六",
    "role": "编辑负责人"
  }
}
```
> 说明：`filename` 为 `null` 时表示取消选用。

---

## 四、事件归约（Reducer）与业务逻辑

Windows 端读取 `v_<key>/events/*.json` + `g_<stem>/events/*.json` 后，按以下规则归约出当前视图状态，保证与 Mac 端显示编号和定稿状态 **100% 一致**：

1. **排序**：所有事件按 `timestamp` 升序排列（时间相同按 `id` 字符串升序）。
2. **重放**：依次应用上述 9 种事件（`addComment` 与 `addReply` 需按 `id` 去重）。
3. **紧凑重排编号**：全部事件重放完成后，对存活的 `comments` 与 `coverPins` 从 `1` 开始连续重新赋值 `sequenceNumber = index + 1`（这样删除前几条后，两端编号都会从 `1` 开始连续排列，不会跳号）。
4. **双轨会签定稿判断**：
   - 每个人以 `"\(role)::\(reviewerName)"` 为唯一键保存最新一条 `setApproval` 记录。
   - **剪辑组通过 (`isEditLeadApproved`)**：存在至少一条 `role == "剪辑组负责人"` 且 `approved == true`。
   - **编辑侧通过 (`isEditorialApproved`)**：至少有一位 `"编辑"` 或 `"编辑负责人"` 为 `approved == true`；**且**如果 `"编辑负责人"` 参与了签核（有记录），则至少有一位 `"编辑负责人"` 当前必须是 `approved == true`（若编辑负责人撤销，则整体编辑侧变为未通过）。
   - **最终定稿 (`isFinalApproved`)**：`isEditLeadApproved && isEditorialApproved`。
5. **左侧项目文件夹红点与状态**：
   - 若文件夹内任意视频最新版本的未解决批注数 `> 0` → 文件夹右侧显示 **红点**。
   - 若文件夹内所有视频的最新版本均满足 `isFinalApproved` → 文件夹右侧显示绿色 **「已通过」**。

---

## 五、播放器、时间码与交互规范

1. **帧对齐公式**：
   - `snappedSeconds = Math.round(seconds * fps) / fps`
   - 时间码显示：`MM:SS:FF`（超过 1 小时显示 `HH:MM:SS:FF`），使用等宽数字字体（`tabular-nums`）。
2. **画面标点坐标转换（防横竖屏偏移）**：
   - 必须先算出视频在黑边容器内的**真实渲染矩形 `videoRect`**（保持宽高比 `aspect-fit` 居中后的实际 `x, y, width, height`）。
   - 点击落点：`nx = (clickX - videoRect.x) / videoRect.width`，`ny = (clickY - videoRect.y) / videoRect.height`（仅当 `videoRect` 包含点击点时响应）。
   - 绘制标点：`drawX = videoRect.x + nx * videoRect.width`，`drawY = videoRect.y + ny * videoRect.height`。
3. **时间轴交互**：
   - 双轨绘制：上轨时间码标尺 + 下轨标记旗帜/段落色带 + 红色贯穿播放头 + 底部常驻全景微缩导航条（`1x ~ 60x` 缩放）。
   - 快捷键对齐：`Space` 播放/暂停、`J/K/L` 变速、`←/→` 单帧、`⇧←/→` 5 帧、`Alt+滚轮` 缩放、`I/O` 设段落、`↑/↓` 跳标记、`Esc` 取消锚点。
4. **Marker 导出格式**：
   - **DaVinci Resolve CSV**：表头 `Record In,Record Out,Color,Name,Notes`，时间码 `HH:MM:SS:FF`。
   - **FCPXML 1.9**：时间以 `<frame>/<fps>s` 分数格式写入 `<marker>`。
