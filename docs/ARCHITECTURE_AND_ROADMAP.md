# DroidDeck · 原生模拟器窗口架构与路线图

**当前状态**　v1.0 管理器已实现。以下为拟议设计。开发任务、验收条件与回退步骤见[开发计划](DEVELOPMENT_PLAN.md)。

## 目标与范围

DroidDeck 负责 macOS 窗口、交互和多实例管理。Android Emulator 继续负责虚拟化、Android 启动和设备模拟。首个支持组合为 Apple Silicon、macOS 14+、Android Emulator 37.3.10、Android 7.1.1 API 25 ARM64。其他组合保留现有启动方式，逐项验证后再标为支持。

首版要让用户在同一台运行中的 Android 实例上反复关闭和打开画面。播放窗口关闭后，管理器释放画面流、输入与剪贴板订阅。管理器退出后，已启动的模拟器仍可独立运行。

## 模块与数据流

```mermaid
flowchart TD
    Entry["主窗口、菜单栏、独立启动图标"] --> VM["ManagerViewModel"]
    VM --> Controller["EmulatorController 启动与停止"]
    Monitor["ProcessMonitor 进程与 ADB 观测"] --> VM
    VM --> Registry["PlayerWindowRegistry 窗口登记与排版"]
    VM --> Sessions["SessionRegistry 实例会话"]
    Registry --> Player["PlayerWindow 与 Canvas"]
    Player -->|有序输入| Sessions
    Sessions -->|最新可显示帧| Player
    Sessions --> Transport["EmulatorTransport 鉴权与 RPC"]
    Transport <-->|本机 gRPC| Engine["Android Emulator"]
    Engine -->|可选 MMAP| Pool["帧缓冲池"]
    Pool --> Sessions
    Controller --> Engine
```

| 层 | 职责与约束 |
| --- | --- |
| `DroidDeckCore/Models` | 持久化用户偏好。进程、连接能力、窗口可见性分开建模。端口、令牌、帧文件和订阅只在运行时保存。 |
| `DroidDeckCore/Services` | 复用 AVD、启动、进程检测、ADB 和宫格计算。一个 AVD 的启动、停止、重连串行处理。 |
| `DroidDeckCore/GRPC`（新增） | 用 `EmulatorTransport` 隔离协议实现。每一代进程使用独立会话，负责鉴权、抓帧、事件顺序、取消与超时。测试使用替身。 |
| `DroidDeck/Views` 与 `ViewModels` | 主线程负责窗口和界面状态。图像解码与复制在后台执行，画布直接接收最新帧，避免每帧刷新整个实例列表。 |

## 实例身份与窗口状态

`avdId` 用于查找用户配置。运行会话再绑定实际 PID、进程启动时间和控制台端口。每次重连分配新的订阅标识，丢弃上一代回调。发现同名多进程或端口归属不明时，停止自动接管，提示用户选择。

| 观测到的状态 | 主操作 | 行为 |
| --- | --- | --- |
| 已停止 | 启动 / 后台启动 | 按偏好启动引擎，分别记录是否要自动开窗 |
| 原生模式，正在建立连接 | 查看进度 | 等待鉴权与首帧，关窗取消显示意图，保留进程 |
| 原生模式，画面已打开 | 前置 / 后台挂机 | 聚焦已有窗口，或释放输入和画面流并关窗 |
| 原生模式，画面已关闭 | 打开画面 | 验证进程后重新订阅，保持原 PID |
| 引擎存活，连接失败 | 重试 / 查看日志 | 禁用输入，保留进程。用户明确选择重启后才切换引擎模式 |
| 外部无窗口进程，无可用控制端点 | 查看详情 | 保留原进程，明确提示切到 Qt 需要重启 |
| Qt 窗口进程 | 前置官方窗口 | 沿用现有控制路径，单独处理辅助功能权限 |

`ps` 的 `-no-window` 只描述引擎。统计、按钮文案与排版要结合窗口登记表。关窗仅影响显示，只有显式停止或重启才进入 `EmulatorController.stop`。

## 关键技术决策

1. **传输**　保持主工程无第三方 Swift 包及 Command Line Tools 构建目标。先以隔离探针建立互操作基准，再实现所需 RPC。若自研客户端未通过协议测试，保留 Qt 默认模式，记录失败用例与成熟库的依赖、构建成本后再决定是否调整约束。
2. **端点**　控制台 `5554` 对应 ADB `5555`。另选 gRPC 端口，`控制台端口 + 3000` 只作候选。启动时显式启用鉴权，校验回环监听、端点归属和拒绝未授权调用。详见 [Android Emulator 端口说明](https://developer.android.com/studio/run/emulator-commandline#advanced)。
3. **画面**　先用低分辨率 inline RGBA 验证方向和像素，再测 MMAP。共享映射允许生产者覆盖前一帧。默认复制到自有缓冲，限制在途帧数。复制能稳定交给 UI 的内存，复制期间仍可能撕裂。按测试结果选择默认传输。
4. **输入**　优先验证有序的 `streamInputEvent`。按键与触点按实例管理，失焦和关窗前释放。中文提交优先验证用户触发的粘贴，跨实例剪贴板同步默认关闭。
5. **分发**　先交付复用本机 SDK 的 App。运行时组件逐项核验授权、依赖和签名后再决定打包范围。

## 协议核对依据

本机参考文件为 `$ANDROID_HOME/emulator/lib/emulator_controller.proto`（37.3.10）。行号只适用于该版本。升级时按消息和方法名称重新核对，并重跑联调。

| 定义 | 对设计的影响 |
| --- | --- |
| `streamClipboard`，90–111 行 | 建立订阅会收到初始内容。首次事件不得直接覆盖 Mac 剪贴板。 |
| `sendKey`、`sendTouch`、`streamInputEvent`，161–271、310–350 行 | 前两个方法标为弃用。输入提交成功只代表已调度。触点共享槽位，断流不会自动释放。触摸坐标使用未旋转的设备像素。 |
| `KeyboardEvent`，1390–1436 行 | `text` 只处理可打印 ASCII、换行和制表符。主页使用 `GoHome`。`keyCode <= 0` 会被忽略，Mac 的 A 键需单独覆盖。 |
| `getScreenshot`、`streamScreenshot`，412–453 行 | 可能尚无有效帧，熄屏可返回零尺寸。MMAP 下 `image` 字段为空。 |
| `ImageTransport`、`ImageFormat`、`Image`，1601–1712 行 | 客户端拥有映射，协议明确提示撕裂风险。依照返回尺寸、旋转和行方向绘制，`seq` 允许跳号。 |

`emulator -help-grpc`、`-help-grpc-use-token`、`-help-grpc-use-jwt` 用于核对安装版本支持的鉴权和发现机制。`-grpc` 显式指定端口时需配置鉴权，端口占用可能导致服务未启动。主机到设备的隔离效果须由集成测试验证。

## 后续路线

- **阶段 0–1**　验证协议、完成原生窗口、多实例隔离和可靠性测试。
- **阶段 2**　在稳定的实例会话上扩展同步操作、键鼠映射、定位和代理。
- **阶段 3**　提供运行时检查和便携安装方案。许可清单与依赖调查可提前进行。
