# DroidDeck 执行优化计划（v1.x → v2.0）

> 创建日期：2026-12-30 · 基线提交：`eef7218` · 目标平台：macOS 14+（Apple Silicon）

本计划基于当前项目实测现状、源码级性能诊断以及对同类产品（MuMuPlayer Pro、BlueStacks Air、Genymotion Desktop、Android Studio AVD、scrcpy）的横向对比制定。

核心策略：**守住“零依赖原生、纯净免费、多版本自由、轻量多开工作站”的差异化优势**，优先消除多开渲染与后台轮询的性能天花板，打通高版本 Android 与 Google APIs 生态，再补齐高频刚需功能与基准验收数据。

## 执行状态（2026-12-30）

OPT-01 至 OPT-12 的代码路径、界面入口和常规回归已完成。`swift test` 通过 84 项测试（14 个套件），发布审计通过。API 25、31、34、35 的 Swift 真机探针均已通过鉴权、帧流、输入、旋转、MMAP 清理、重连和 APK/split APK 安装。

性能基准脚本已可并行采集探针期间的宿主进程 CPU/RSS，并对缺少动态负载的指标明确标记“待采样”。Metal 路径已经接入并保留 CoreGraphics 回退，但当前帧对象仍会为编辑器预览构造 `CGImage`，因此不能把它表述为完全零拷贝。代理出口隔离、真实音频播放、GPS 客体读数和 30 分钟长测仍需要在具备对应外部环境时补充实测。

---

## 1. 基线数据与核心目标

### 当前基线（`eef7218`）
- **代码体量**：12,489 行纯 Swift（0 第三方 Swift 依赖），原生主程序 4.5 MB，内置精简 Runtime 601 MB，成品包 607 MB。
- **测试覆盖**：13 套件 / 73 项单元测试（0.828s 全过）+ 2 项真机单/双开联调 + 7 项发布审计通过。
- **已验证组合**：仅 Apple Silicon + Android 7.1.1（API 25 ARM64 `default`），720×1280 静态画面 3 秒采样 60.4–64.0 FPS、P95 帧间隔 16.6–18.7 ms、跳号 0。
- **核心短板**：
  1. 帧渲染走 MMAP 全帧 `Data` 拷贝 + 主线程 CoreGraphics CPU 绘制，高分多开带宽与 CPU 瓶颈明显。
  2. 多开平铺时非焦点窗口未降帧，且存在每秒 `dumpsys` 与每 2 秒全量 `getprop` 的冗余子进程轮询。
  3. API 28–35 未实机验证，且镜像中心未开放 `google_apis` / Play Services，缺少跨会话断点续传。
  4. 缺少 10 分钟动态帧率、冷启动分位数、多开 CPU/RSS 内存与长时内存泄漏基准数据。

### 优化总目标
| 指标 | 当前基线 | 目标值 |
| --- | --- | --- |
| 4 开 1080p 平铺主进程 CPU 占用 | 未压测（估算偏高，像素拷贝 ~1.9 GiB/s） | 较 CoreGraphics 基线下降 **≥ 50%** |
| 多开空闲期（已开机无操作）后台子进程唤醒 | 4 开约 6–10 次/秒（`dumpsys` + `ps` + `adb`） | 降至 **≤ 1 次/2 秒**（无映射/已开机场景） |
| 10 分钟动态场景单实例帧率 | 未实测 | 平均显示 **≥ 28 FPS**（动态源 ≥ 30 FPS），无内存泄漏 |
| 30 次连续关窗重开首帧延迟 | 未实测（仅测 10 轮通过） | **P95 ≤ 1.0 s**，失败率 0%，映射文件残余 0 |
| 支持并真机验证的 Android 版本 | 仅 API 25（`default`） | **API 25 + API 31 (Android 12) + API 34/35 (Android 14/15)**，支持 `default` 与 `google_apis` |

---

## 2. 总体实施路线图

```mermaid
flowchart LR
    A["阶段 A · 减负降耗<br/>OPT-01 消除冗余轮询<br/>OPT-02 非焦点动态降帧<br/>OPT-03 HTTP/2 缓冲优化"]
    B["阶段 B · Metal 渲染与基准<br/>OPT-04 Metal 零拷贝渲染<br/>OPT-05 自动化基准测试套件"]
    C["阶段 C · 多版本与镜像生态<br/>OPT-06 多版本配置自适应 + GMS<br/>OPT-07 镜像下载断点续传<br/>OPT-08 多版本探针回归"]
    D["阶段 D · 多开高频刚需<br/>OPT-09 同步器增强(键盘/导航)<br/>OPT-10 独立代理 + 虚拟定位<br/>OPT-11 音频与侧栏静音<br/>OPT-12 XAPK/文件拖放传输"]
    E["阶段 E · 进阶生态<br/>主控台低频缩略图<br/>手柄与宏 / 预设分享"]

    A --> B --> C --> D --> E
```

### 任务总览表
| 编号 | 阶段 | 优先级 | 优化项 | 对标竞品 | 预期工作量 |
| --- | :---: | :---: | --- | --- | :---: |
| OPT-01 | A | **P0** | 消除每秒 `dumpsys` 与重复 `getprop` 轮询 | 原生系统工具 | 1–2 天 |
| OPT-02 | A | **P0** | 非焦点窗口动态降帧（10–15 FPS 节流） | MuMuPlayer Pro | 1 天 |
| OPT-03 | A | **P0** | HTTP/2 接收缓冲游标化（消除 `removeFirst` 搬移） | 高性能 gRPC 客户端 | 0.5 天 |
| OPT-04 | B | **P0** | `CAMetalLayer` / Metal 纹理渲染替换 CoreGraphics | MuMu Pro / BlueStacks Air | 3–4 天 |
| OPT-05 | B | **P0** | 补齐动态负载、冷启动与多开资源基准测试套件 | 商业发布验收标准 | 2 天 |
| OPT-06 | C | **P0** | Android 12–15 配置自适应 + `google_apis` 镜像支持 | MuMu Pro / Genymotion / AVD | 2–3 天 |
| OPT-07 | C | **P1** | 系统镜像下载跨会话断点续传 + 代理友好 | 商业下载器 | 2 天 |
| OPT-08 | C | **P0** | 探针多版本化并在 API 31 & API 34/35 完成真机回归 | Genymotion / AVD | 1–2 天 |
| OPT-09 | D | **P1** | 多开同步器补齐键盘、导航键、滚轮与随机微延迟 | 雷电 / MuMu 同步器 | 2 天 |
| OPT-10 | D | **P1** | 单机独立 HTTP 代理 + gRPC 虚拟 GPS 定位 | Genymotion / 开发者工具 | 2–3 天 |
| OPT-11 | D | **P1** | 实例音频开关与播放窗侧栏快捷静音 | 全线商业模拟器 | 1 天 |
| OPT-12 | D | **P1** | `.xapk`/`.apks` 直接拖入安装 + 媒体文件拖放推送 | scrcpy / MuMu 共享目录 | 2 天 |

---

## 3. 分阶段详细执行清单

### 阶段 A：低成本减负降耗（改动小、收益立现）

#### OPT-01 · 消除冗余子进程轮询
- **问题定位**：
  - `Sources/DroidDeckCore/Services/NativePlayerWindow.swift`（`startMappingWatch` / `refreshMappingPackage`）：每个已打开窗口每秒执行一次 `KeyMappingStore.foreground`（含 `matchesGuest` + `adb shell dumpsys window windows`），即使未配置任何按应用键位映射。
  - `Sources/DroidDeckCore/Services/ProcessMonitor.swift`（`poll`）：每 2 秒对所有在线设备并发调用 `adb shell getprop sys.boot_completed`，未缓存已开机状态。
- **改造方案**：
  1. `KeyMappingStore` 增加轻量查询 `hasPerPackageMappings(avd:)`（仅检查目录内除 `global.json` 外的 `.json` 文件，支持事件触发刷新）。
  2. `NativePlayerWindowController` 仅在 **存在按包名映射且窗口处于 key/focused 状态** 时运行包名监控，轮询周期调整为 2 秒；失焦或打开编辑器时暂停监控。
  3. `ProcessMonitor` 维护 `(pid, startTime) -> bootCompleted` 状态缓存：一旦某代进程确认 `sys.boot_completed == 1` 且 ADB 仍为 `device`，后续轮询跳过 `getprop` 调用；进程退出或重启时自动失效。
  4. （可选增强）在 `ProcessMonitor` 中使用 Darwin `proc_pidinfo` 读取已知 QEMU PID 的 RSS/CPU，仅在需要发现新外部进程时低频执行 `ps`。
- **验收标准**：
  - [ ] 新增单元测试验证：无按包名映射时不触发 `dumpsys`；已开机进程第二次轮询不再触发 `getprop`；进程重启（PID 或启动时间变化）后重新检测 `boot_completed`。
  - [ ] 双开已开机空载状态下，`adb` 子进程创建频率下降 ≥ 80%。

#### OPT-02 · 非焦点窗口动态降帧
- **问题定位**：
  - `Sources/DroidDeckCore/Services/NativePlayerWindow.swift`（`display(_:input:)`）与 `Sources/DroidDeckCore/GRPC/EmulatorTransport.swift`（`streamFrames`）：窗口无论是否聚焦，收到每一帧都立即拷贝并刷新 UI。
- **改造方案**：
  1. 在 `GlobalSettings` 增加可配置项：`throttleBackgroundWindows: Bool = true` 与 `backgroundMaxFPS: Int = 12`（可选 5 / 10 / 15 / 关闭）。
  2. 在 `NativePlayerWindowController` 监听 `windowDidBecomeKey` / `windowDidResignKey` / `windowDidMiniaturize` / `windowDidDeminiaturize`，通过原子状态向帧消费闭包暴露目标最小帧间隔（聚焦时 `0`，失焦时 `1 / backgroundMaxFPS`，最小化时暂停绘制仅保活连接）。
  3. 在 `MMapFrameStore.read()` **之前** 先检查帧间隔节流标记——被节流丢弃的帧直接跳过内存拷贝和图像上传，而不是拷贝完再丢弃。
- **验收标准**：
  - [ ] 单元测试覆盖节流器时间片逻辑：聚焦 0 节流、失焦按目标 FPS 限速、最小化不触发渲染回调、切回聚焦首帧立即渲染。
  - [ ] 真机双开测试：副窗口失焦时实际渲染帧率稳定在 10–15 FPS，点击切回前台 100ms 内恢复满帧。

#### OPT-03 · HTTP/2 接收缓冲游标化
- **问题定位**：
  - `Sources/DroidDeckCore/GRPC/HTTP2Connection.swift`（`receive` 循环）：每次解析一个 HTTP/2 帧调用 `incoming.removeFirst(length + 9)`，在回退 inline RGBA 模式（单帧 3.5–8 MiB，约 220–500 个帧）时触发高频头部内存搬移。
- **改造方案**：
  - 引入 `incomingOffset: Int` 读游标，按偏移切片解析帧；当 `incomingOffset == incoming.count` 时 `removeAll(keepingCapacity: true)`，或当 `incomingOffset >= 65536` 且超过一半容量时执行一次紧凑搬移。
- **验收标准**：
  - [ ] 现有 `GRPCCodecTests` 全部通过，补充大 payload（≥ 4 MiB 分片帧）编解码与边界拆包测试。

---

### 阶段 B：Metal 渲染管线与基准测试体系

#### OPT-04 · Metal GPU 渲染替换 CoreGraphics（核心架构升级）
- **问题定位**：
  - `MMapFrameStore.read()` 每帧 `Data(bytes: mapping, count: byteCount)` 执行整帧 CPU 拷贝；
  - `NativePlayerCanvas.present(_:)` 每帧分配 `CGDataProvider` + `CGImage`，在主线程 `draw(_:)` 中通过 CoreGraphics 缩放渲染。
- **改造方案**：
  1. 抽象帧渲染后端协议 `PlayerFrameRenderer`，保留现有 CoreGraphics 实现作为无 Metal 设备/测试环境的降级路径，默认启用 `MetalPlayerCanvas`（基于 `CAMetalLayer` + 轻量双缓冲 `MTLTexture`，保持零第三方依赖）。
  2. 为 `EmulatorTransport` 增加零拷贝回调通道（或直接将 `UnsafeRawBufferPointer` 暴露给渲染上传阶段）：在后台串行渲染队列直接调用 `texture.replace(region:mipmapLevel:withBytes:bytesPerRow:)` 从 MMAP 映射区拷贝至 GPU 纹理，省去中间 Swift `Data` 分配与 `CGImage` 构造。
  3. 仅在尺寸/旋转变化时重建 `MTLTexture` 与通知 `@MainActor` 更新 `PlayerGeometry` 和窗口纵横比，普通帧绘制完全绕开 `NSView.draw(_:)` 重绘。
  4. 工具栏「保存原图截图」改为按需从当前最新纹理（或一次 `getScreenshot`）生成 PNG，不再为每帧缓存 `CGImage`。
  5. **撕裂防护**：若在动态场景实测中发现直接从 mmap 上传导致撕裂，保留一个固定复用的预分配 `UnsafeMutableRawBufferPointer` 暂存区（避免每帧 `malloc`/`free`），依然消除 `Data` 和 `CGImage` 的重复分配开销。
- **风险与回退**：
  - 保留 `GlobalSettings` 或调试开关可一键回退到 CoreGraphics 渲染路径；窗口缩放、横竖屏旋转、黑边坐标换算（`PlayerGeometry`）、键盘 `NSTextInputClient` 与鼠标/触控板手势行为必须与旧画布 100% 一致。
- **验收标准**：
  - [ ] 坐标换算、旋转、黑边过滤、截图导出、窗口等比缩放全部通过自动化回归。
  - [ ] 在 720×1280 与 1080×1920 两种分辨率下，与旧 CoreGraphics 路径同场景对比 CPU 占用、内存分配速率与 P95 帧间隔，数据记入 `docs/compatibility.md`。

#### OPT-05 · 建立自动化性能基准测试套件
- **现状痛点**：当前仅有 3 秒静态页帧率样本，缺少长期稳定性与多开资源量化数据。
- **改造方案**：
  - 新增 `scripts/benchmark-emulator`（独立触发，不拖慢常规 `swift test`），采集并生成 Markdown 基准报告（输出至 `docs/benchmarks/`）：
    1. **冷启动 & 关窗重开**：记录进程启动到 `sys.boot_completed` 耗时、以及连续 30 次关窗→重开到首帧显示的 P50/P95 与失败数。
    2. **10 分钟动态负载**：在模拟器内运行稳定 ≥ 30 FPS 的动态动画/列表滚动脚本，统计平均显示 FPS、P95 帧间隔、`seq` 跳号数、DroidDeck 主进程 CPU%/RSS、QEMU 进程 CPU%/RSS。
    3. **多开扩展性（1 开 / 2 开 / 4 开）**：对比「全开窗聚焦 + 非焦点降帧」vs「关窗后台挂机」两组模式下的宿主机总 CPU% 与总 RSS。
    4. **30 分钟资源回收**：双开交替开关窗口 30 分钟，检查 MMAP 临时文件数、活跃 TCP 连接数与主进程 RSS 增长斜率。
- **验收标准**：
  - [ ] 生成首份完整实测基准报告，回填至 `README.md` 与 `docs/PRODUCT_REVIEW.md`（消除原先「动态负载长测」未通过项）。

---

### 阶段 C：多版本 Android 与 GMS 生态打通

#### OPT-06 · 高版本 Android 配置自适应 + `google_apis` 镜像支持
- **问题定位**：
  - `Sources/DroidDeckCore/Services/SystemImageInstaller.swift` 仅筛选 `tag == "default"`，且未支持 `google_apis` / `google_apis_playstore`。
  - `Sources/DroidDeckCore/Services/AVDStore.swift` 的 `renderFreshConfigINI` 写死 `tag.id = default`、`tag.display = Default`、`vm.heapSize = 256`，且新建实例易将 API 25 的默认自定义 ramdisk 套用到高版本。
  - `Sources/DroidDeckCore/Services/KeyMapping.swift` 的 `focusedPackage` 强依赖 `mCurrentFocus=` 恰好 1 行，Android 11+ 多显示/悬浮窗场景存在解析失败风险。
- **改造方案**：
  1. `SystemImageInstaller` 支持解析 Google 官方 `google_apis`（含 `sys-img2-3.xml` 对应的 `google_apis/sys-img2-3.xml`）及 `google_apis_playstore` 仓库源，在镜像中心提供「纯 AOSP（轻量）」与「Google APIs（含 GMS）」标签切换。
  2. `AVDStore.renderFreshConfigINI` 从所选镜像路径动态解析 `tag.id` / `tag.display`，并按 API 版本给出推荐默认硬件档位：
     - API 25–29：RAM 2048 MB、CPU 2 核、`vm.heapSize = 256`
     - API 30–35：RAM 3072–4096 MB、CPU 4 核、`vm.heapSize = 384`（API 33+ 为 `512`），`disk.dataPartition.size` 默认 8 GB。
  3. 自定义 Root Ramdisk 增加版本匹配提示/隔离：默认仅对匹配 API 版本的实例启用，避免跨版本启动卡死。
  4. `KeyMappingStore.focusedPackage` 兼容 Android 11–15 `dumpsys window` 输出格式（优先取有效聚焦窗口行，过滤 `null` / `StatusBar` / `NotificationShade`）。
- **验收标准**：
  - [ ] 单元测试覆盖 `google_apis` XML 解析、`tag.id` 动态写入、按 API 级别生成默认硬件参数、Android 7/12/14/15 四种 `dumpsys window` 样本解析。

#### OPT-07 · 系统镜像下载跨会话断点续传与代理支持
- **问题定位**：`SystemImageInstaller.swift` 当前取消或 App 退出即删除下载临时文件，Android 14/15 镜像（1.2–1.8 GB）网络抖动成本高。
- **改造方案**：
  1. 在托管目录创建 `.downloads/<packageHash>.part` 与 `.meta.json`（记录 URL、期望 `sizeBytes`、`sha1Hex`、`ETag`、`Last-Modified`）。
  2. 重新发起同版本下载时检查本地 `.part` 大小并附加 `Range: bytes=<offset>-` 与 `If-Range` 请求头：
     - 服务端返回 `206 Partial Content`：以追加写入继续下载，进度从已有字节起算；
     - 服务端返回 `200 OK` 或元数据变更：自动归零重下。
  3. 下载完成仍强制校验实收长度 + 全文件 SHA-1 + 原生解压校验 + 同卷原子替换。
  4. 在「全局设置」中补充可选 HTTP/HTTPS 下载代理配置（默认遵循系统代理）。
- **验收标准**：
  - [ ] 使用本地可控测试 HTTP Server（支持 `206`、强制返回 `200`、中途断流、ETag 变更、坏校验）编写完整自动化恢复测试，填平 `PRODUCT_REVIEW.md` 另一项遗留缺口（验收自评 18/20 → 20/20）。

#### OPT-08 · 探针多版本化与 API 31 / API 34–35 真机回归
- **问题定位**：`scripts/probe-emulator` 硬编码只允许 API 25。
- **改造方案**：
  1. 为 `scripts/probe-emulator` 增加 `--api <25|31|34|35>` 与 `--tag <default|google_apis>` 参数，动态生成对应 `config.ini`。
  2. 在本机实际拉取并跑通 **Android 12 (API 31)** 与 **Android 14/15 (API 34/35)** 的完整单开联调（鉴权、MMAP 帧流、点击/滑动/输入、中文剪贴板、旋转、关窗重连、APK 与 Split APK 安装、前台包名识别）。
  3. 将各版本实测结果与差异项正式写入 `docs/compatibility.md`。
- **验收标准**：
  - [ ] API 25、API 31、API 34/35 三个代表版本全部通过真机探针验收。

---

### 阶段 D：多开与日常高频刚需体验

#### OPT-09 · 多开同步器增强（键盘 + 导航键 + 滚轮 + 随机微延迟）
- **涉及文件**：`Sources/DroidDeckCore/Services/MultiInstanceSynchronizer.swift`、`Sources/DroidDeckCore/Services/NativePlayerWindow.swift`
- **改造方案**：
  1. 同步器新增 `broadcastKey(_:)`、`broadcastText(_:)`、`broadcastPaste(_:)`、`broadcastScroll(from:to:)` 方法，主控窗口开启同步时，除触控外还将键盘输入、返回/主页/最近任务键、粘贴与滚轮事件同步分发到所有勾选副窗口。
  2. 增加可选的「防风控拟人化模式」：对副窗口的同步触控施加可配置微小坐标抖动（±2–6 px）与随机发送延迟（0–80 ms），默认关闭。
- **验收标准**：
  - [ ] 单元测试覆盖键盘/导航键广播、部分目标离线隔离、暂停与取消勾选不泄漏残留按键。

#### OPT-10 · 单机独立代理 + 虚拟 GPS 定位
- **涉及文件**：`Sources/DroidDeckCore/Models/EmulatorModels.swift`、`Sources/DroidDeckCore/Services/EmulatorController.swift`、`Sources/DroidDeckCore/GRPC/EmulatorTransport.swift`、`Sources/DroidDeck/Views/Sheets.swift`
- **改造方案**：
  1. **单机独立代理**：在 `InstanceProfile` 增加 `proxyEnabled`、`proxyHost`、`proxyPort`、`proxyUsername`、`proxyPassword`（密码存 Keychain 或不落明文日志），启动时拼装 `-http-proxy` 参数；在 `validateNativeArguments` 做好冲突校验。
  2. **虚拟 GPS 定位**：在 `GRPCTransport` 补充 `setGps(latitude:longitude:altitude:)` RPC（对应 `emulator_controller.proto` 的 `GpsState`），在播放窗侧栏新增定位图标与常用坐标收藏面板。
- **验收标准**：
  - [ ] 双开实例分别配置不同 HTTP 代理，验证出口流量独立且无互相干扰；
  - [ ] 调用 `setGps` 后客体 `dumpsys location` 读数与设定经纬度一致。

#### OPT-11 · 音频开关与侧栏快捷静音
- **涉及文件**：`Sources/DroidDeckCore/Models/EmulatorModels.swift`、`Sources/DroidDeckCore/Services/NativePlayerWindow.swift`、`Sources/DroidDeckCore/GRPC/EmulatorTransport.swift`
- **改造方案**：
  1. 在新建/编辑实例设置页把「启用音频（默认关闭 `-no-audio`）」显性化。
  2. 调研并接入 Android Emulator gRPC 音频控制或 ADB 媒体音量静音切换，在右侧工具栏增加「静音/取消静音」开关，并在多开菜单提供「仅保留当前聚焦窗口声音」快捷动作。
- **验收标准**：
  - [ ] 开启音频的实例可正常发声，点击静音立即生效，关窗或切回默认静音模式无异常杂音。

#### OPT-12 · `.xapk` / `.apks` 直接安装与文件拖放传输
- **涉及文件**：`Sources/DroidDeckCore/Services/ToolboxService.swift`、`Sources/DroidDeckCore/Services/NativePlayerWindow.swift`
- **改造方案**：
  1. **复合包支持**：支持向窗口或主控台拖入/选择 `.xapk`、`.apks` 文件，校验压缩包无路径穿越后用 `ditto` 解压到临时目录，自动提取内部 `.apk` 走 `adb install-multiple -r`（`.xapk` 若含 `Android/obb/` 则提示并推送至 `/sdcard/Android/obb/`），安装后清理临时目录。
  2. **文件拖放推送**：向播放窗口拖入非安装包文件（图片、视频、文本等）时，自动校验实例身份并 `adb push` 到 `/sdcard/Download/`，完成后触发系统媒体扫描并弹出 Toast 提示路径。
- **验收标准**：
  - [ ] 单元测试覆盖合法/非法/含路径穿越的 `.xapk`/`.apks` 解析逻辑与安装参数构造；真机验证图片拖放后相册可见。

---

### 阶段 E：进阶生态与长期演进（P2）

- **主控台按需低频缩略图**：仅在主窗口可见且用户开启卡片预览时，每 5–10 秒对后台运行实例低成本抓取一张缩略图，兼顾“多开挂机巡检”与低功耗。
- **键鼠映射增强**：突破当前 `maxSkills = 7` 限制，增加滑动宏/组合键、JSON 预设导入导出，以及基于 Apple 原生 `GameController.framework` 的手柄接入。
- **机型模板与设备信息预设**：新建/克隆实例时提供 Pixel / 三星 / 小米等常见分辨率、DPI 与 `hw.*` 模板。
- **干净 Mac 分发闭环**：补齐 `docs/THIRD_PARTY_NOTICES.md` 的许可核对、Apple Developer 公证（Notarization）、Sparkle/内置版本检查与全新 Apple Silicon Mac 首次开箱实测。

---

## 4. 战略取舍（近期明确不做）

为了保证研发资源聚焦，以下方向**明确不纳入 v2.0 范围**：
1. **从零自研虚拟化内核 / 商业级 Vulkan 图形驱动（冲 120 FPS 重度 3D 游戏）**：投入产出比极低，继续通过 `EngineRuntime` 抽象层复用并跟进 Google 官方 Apple Silicon 引擎，把优化重点放在客户端 Metal 渲染与多开调度。
2. **ARM32 二进制指令转译**：Apple Silicon 硬件已无原生 32 位支持，现代 Android 生态已全面要求 64 位。
3. **内置应用商店 / 游戏分发页**：破坏纯净开源与轻量工具定位。

---

## 5. 执行节奏建议

| 周期 | 聚焦阶段 | 关键交付里程碑 |
| --- | --- | --- |
| **第 1 周** | 阶段 A（OPT-01 ~ 03） | 冗余轮询清理 + 非焦点动态降帧 + HTTP/2 缓冲优化上线，单测全部通过 |
| **第 2 周** | 阶段 B（OPT-04 ~ 05） | Metal 零拷贝渲染切换完成 + 首份动态/多开实测基准报告发布 |
| **第 3 周** | 阶段 C（OPT-06 ~ 08） | Android 12 & 14/15 真机回归通过 + Google APIs 镜像 + 跨会话断点续传上线 |
| **第 4–5 周** | 阶段 D（OPT-09 ~ 12） | 全功能同步器 + 独立代理/虚拟定位 + 音频静音 + XAPK/文件拖放闭环 |
