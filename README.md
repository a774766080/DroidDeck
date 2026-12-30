# DroidDeck

原生 macOS（Apple Silicon）安卓模拟器，集成了**多开管理控制台、自绘原生播放窗口、多开手势同步、可视化键鼠映射、内置精简模拟器引擎**与 **Google 官方系统镜像在线下载中心**，优先支持 Android 7.1.1（API 25）ARM64，并可按需扩展多版本 ARM64 镜像。

全程基于 **Swift、SwiftUI 与 AppKit**（零第三方 Swift 依赖，仅需 Apple Command Line Tools 即可编译，无需安装 Xcode）。

---

[同类项目对比、论坛需求与优化验收报告](docs/PRODUCT_REVIEW.md) · [兼容性与探针](docs/compatibility.md) · [本地打包审计](docs/release-audit.md)

## 核心特性

### 1. 商业级「开箱即用」运行时架构
- **内置精简引擎 + ADB**：通过 `scripts/prepare-runtime.sh` 与 `scripts/build-app.sh` 将精简版 Google Android Emulator（arm64 headless，移除 Qt 与无关架构体积减半至 ~598 MB）及 `adb` 直接打包进 `DroidDeck.app/Contents/Resources/Runtime/`，完整保留 Google 官方签名与 `com.apple.security.hypervisor` 硬件加速权限。
- **引擎抽象层**：`EngineRuntimeResolver` 优先使用内置引擎、无内置时自动回退外部 Android SDK，并为后续替换为**自研安卓引擎**预留清晰边界。
- **本地优先 + Google 官方镜像中心**：自动复用本机已有系统镜像（`~/Library/Android/sdk/system-images/` 或 `~/Library/Application Support/DroidDeck/SDK/system-images/`）；缺失时在应用内打开 **「系统镜像管理」** 一键从 Google 官方仓库拉取（支持 Android 7.1.1 推荐镜像 294 MB 及 Android 9/11/13/14），内置进度条、长度与 SHA-1 校验、原生解压和同卷目录交换。内置引擎把新下载写入 DroidDeck 托管目录，原有外部镜像仍可复用。

### 2. 自绘原生播放窗口与右侧工具栏
- 零第三方依赖自研 Swift HTTP/2（`h2c`）+ HPACK + Protobuf 客户端直连本机鉴权 gRPC 端点，支持 MMAP 共享内存零拷贝帧传输。
- 深炭黑沉浸式播放窗口 + 仿 MuMu / 雷电风格右侧垂直工具栏（键鼠映射、手势同步、屏幕旋转、原图截图、剪贴板粘贴/复制、音量调节、返回/主页/最近任务/电源）。
- **关窗保活、随时秒开**：关闭播放窗口仅释放画面与输入流，模拟器实例在后台无中断继续运行，点击「打开画面」瞬间恢复。

### 3. 多开管理、手势同步与键鼠映射
- **现代化工作站界面**：左侧分类导航 + 右侧列表/卡片网格双视图，支持深色 / 浅色 / 跟随系统外观切换，顶部菜单栏常驻控制，底部实时显示宿主机资源占用。
- **新建与 APFS 秒级克隆**：不依赖 `avdmanager`，直接创建标准 AVD；利用 macOS APFS 写时复制（`cp -c`）秒级克隆现有设备，自动剔除锁文件与运行期缓存。
- **多开手势同步**：勾选至少两台已连接的原生播放窗口并选定主控，主控窗口的左键点击与拖动按分辨率比例实时广播到所有勾选副窗口，修改勾选或失焦自动安全释放触点。
- **可视化键鼠映射编辑器**：按模拟器与前台 Android 应用隔离保存配置，预览画布支持实时拖拽发光键位标点、WASD 虚拟摇杆半径圈与 0–15 Hz 连点速率设置。
- **实用工具箱**：单个 `.apk` 可拖放安装，基础包和分包可在「安装 APK」文件选择器中一并选取，支持多台并发安装、一键宫格排列、打开 ADB 终端、实时日志查看器、生成独立桌面/应用启动图标（`droiddeck://` URL Scheme）。

---

## 目录结构

```text
DroidDeck/
├── Package.swift                                 # SwiftPM 工程定义（macOS 14+）
├── Makefile                                      # 快捷命令（runtime / test / build / install）
├── Runtime/
│   └── README.md                                 # 内置精简引擎说明（二进制不入 Git）
├── scripts/
│   ├── prepare-runtime.sh                        # 裁剪并准备内置 Google Emulator + ADB Runtime
│   ├── build-app.sh                              # Release 编译、图标生成、嵌入 Runtime 与签名安装
│   ├── probe-emulator                            # 兼容性静态/真机探针
│   └── release-audit                             # 发布审计脚本
├── docs/
│   ├── ARCHITECTURE_AND_ROADMAP.md               # 架构决策、内置运行时分层与自研引擎路线
│   ├── DEVELOPMENT_PLAN.md                       # 分步开发计划与验收清单
│   ├── compatibility.md                          # 协议与环境兼容性说明
│   ├── THIRD_PARTY_NOTICES.md                    # 第三方组件与许可声明
│   └── release-audit.md                          # 发布审计记录
├── Sources/
│   ├── DroidDeckCore/                            # 核心业务库（无 UI 依赖，可独立单测）
│   │   ├── GRPC/                                 # 纯 Swift HTTP/2 + HPACK + Protobuf + gRPC 传输层
│   │   ├── Models/
│   │   │   └── EmulatorModels.swift              # AVD 配置、Profile、运行态与全局设置
│   │   └── Services/
│   │       ├── EngineRuntime.swift               # 引擎运行时抽象（内置优先 / 外部 SDK / 自研预留）
│   │       ├── SystemImageInstaller.swift        # Google 官方 sys-img2-3.xml 拉取、SHA-1 校验与解压
│   │       ├── SDKEnvironment.swift              # 运行环境与镜像完整性检查
│   │       ├── AVDStore.swift                    # AVD 扫描、新建、APFS 克隆与 INI 读写
│   │       ├── ProfileStore.swift                # 配置版本管理与安全迁移
│   │       ├── LaunchPorts.swift                 # 控制台 / ADB / gRPC 端口并发预留池
│   │       ├── ProcessMonitor.swift              # ps + adb 异步轮询与进程归属校验
│   │       ├── EmulatorController.swift          # 生命周期控制与参数校验
│   │       ├── NativePlayerWindow.swift          # 原生播放窗口、右侧工具栏与同步协调器
│   │       ├── PlayerInput.swift                 # 触控、捏合、滚轮与有序输入队列
│   │       ├── KeyMapping.swift                  # 键鼠映射路由、存储与可视化编辑器
│   │       ├── MultiInstanceSynchronizer.swift   # 多开手势同步器
│   │       ├── WindowArranger.swift              # 宫格排列坐标计算与窗口排版
│   │       ├── ToolboxService.swift              # APK 安装、ADB 终端、日志与独立启动器生成
│   │       └── ShellRunner.swift                 # 异步子进程与脱离会话启动器
│   └── DroidDeck/                                # macOS SwiftUI 应用层
│       ├── DroidDeckApp.swift                    # App 入口（主窗口、主题同步与 MenuBarExtra）
│       ├── ViewModels/
│       │   └── ManagerViewModel.swift            # 全局状态协调器与镜像下载状态管理
│       └── Views/
│           ├── DeckTheme.swift                   # 统一视觉设计系统与组件
│           ├── MainWindowView.swift              # 侧边栏 + 列表/网格双视图主窗口
│           ├── Sheets.swift                      # 新建/克隆、镜像中心、参数设置、日志等弹窗
│           └── MenuBarView.swift                 # 顶部菜单栏快捷面板
└── Tests/
    └── DroidDeckTests/                           # Swift Testing 常规测试与单开、双开联调探针
```

---

## 环境要求

- **运行成品 App（`/Applications/DroidDeck.app`）**：Apple Silicon Mac（M1/M2/M3/M4）+ macOS 14.0+。内置模拟器引擎与 ADB，首次打开按需下载系统镜像即可使用。
- **源码编译开发**：Apple Command Line Tools（Swift 5.10 / 6.x，**无需安装 Xcode**）；本地准备内置运行时需已有 Android SDK 中的 `emulator` 与 `platform-tools/adb`。

---

## 快速开始

```zsh
# 1. 从本机 Android SDK 裁剪准备内置引擎到 ./Runtime/（仅需一次）
make runtime

# 2. 运行常规测试（联调探针需要单独启用）
make test

# 3. Release 编译、生成应用图标、嵌入内置引擎并安装到 /Applications/DroidDeck.app
make install

# 4. 启动应用
make run
```


## 安装、启动与验证

- 启动和重启时检查实例所在磁盘，已知可用空间少于 5 GB 时给出提示。内置版只提供 ARM64 无窗口引擎，前台使用时需要在全局和实例设置中开启原生播放窗口。
- 「批量安装 APK」以勾选的运行中实例为目标，未勾选时以所有运行中实例为目标。只给一台安装时请使用该实例的菜单。多选文件用于同一应用、同一版本的基础包和所需分包。安装失败后可查看和复制原始输出。
- 使用 `make package` 在 `dist/` 本地打包。运行 `scripts/release-audit --app dist/DroidDeck.app` 检查本地包。两者均不会替换「应用程序」里的版本。
- 安装包会将 `.apk` 注册为 DroidDeck 的默认打开类型。Finder 双击 APK 或选择“打开方式 → DroidDeck”时，会安装到当前选中的运行中实例，未选中时安装到全部运行中实例。
- `make probe-static` 在未指定 SDK 且默认外部引擎不可用时回退到项目 Runtime。使用 `scripts/probe-emulator --bundled --live --swift` 和 `scripts/probe-emulator --bundled --live --dual` 分别启动临时实例，前提见[兼容性记录](docs/compatibility.md)。
