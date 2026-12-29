# DroidDeck

原生 macOS（Apple Silicon）安卓多开管理器。下一步将为 Android Emulator 增加原生播放窗口，优先支持 Android 7.1.1（API 25）ARM64 实例。

当前管理器使用 **Swift、SwiftUI 和 AppKit**，无第三方 Swift 包。可使用 Command Line Tools 编译，运行模拟器需要本机 Android SDK。

---

## 当前已实现功能（v1.0 多开管理版）

- **原生独立窗口 + 顶部菜单栏常驻**：关闭主窗口后自动驻留菜单栏，随时一键唤起；退出多开器默认保留运行中的模拟器进程。
- **自动接管本地 AVD**：无缝扫描 `~/.android/avd/`，自动识别端口、Root Ramdisk、键位转发与自启 App 配置。
- **全生命周期控制**：启动、无窗口启动（`-no-window`）、优雅/强制停止、重启、窗口置顶。当前切换有窗口与无窗口模式会重启实例。
- **新建与 APFS 秒级克隆**：不依赖 `avdmanager`，直接创建标准 AVD；利用 macOS APFS 写时复制（`cp -c`）秒级克隆现有模拟器，几乎不额外占用硬盘，自动剔除锁文件与运行期文件。
- **完整参数编辑器**：修改名称、备注、固定偶数端口、CPU 核数、内存、分辨率/DPI、GPU 渲染模式、自定义 Root Ramdisk、启动后自启包名、键位转发、额外 CLI 参数等。
- **批量操作与窗口排版**：勾选批量启动（带防卡顿启动间隔）、批量无窗口启动、批量停止、一键宫格排列窗口。
- **实用工具箱**：拖拽 `.apk` 到窗口或单行即可并发安装、一键打开 ADB 终端、实时日志查看器、一键生成支持 Headless 检测切换的独立 `.app` 图标、残留锁文件清理。

---

## 开发路线

开发从[分步开发计划与验收清单](docs/DEVELOPMENT_PLAN.md)开始。模块边界、状态模型和协议依据见[架构与路线图](docs/ARCHITECTURE_AND_ROADMAP.md)。

1. **验证核心链路**。用隔离的 API 25 实例验证鉴权、画面、输入和重新连接。
2. **交付原生播放窗口**。先实现关窗保活、重新打开和基本操作，再完成多窗口排版、中文粘贴、工具栏与性能验证。
3. **扩展与分发**。多开同步、键鼠映射、定位和代理单独迭代。优先复用本机 SDK，内置运行时需先核验各组件的分发许可。

---

## 目录结构

```text
DroidDeck/
├── Package.swift                             # SwiftPM 工程定义（macOS 14+）
├── Makefile                                  # 常用快捷命令（test / build / install）
├── scripts/
│   └── build-app.sh                          # Release 编译、图标生成、签名与安装脚本
├── docs/
│   ├── ARCHITECTURE_AND_ROADMAP.md           # 架构决策、状态模型与协议依据
│   └── DEVELOPMENT_PLAN.md                  # 开发顺序、验收标准与回退方案
├── Sources/
│   ├── DroidDeckCore/                        # 核心业务库（无 UI 依赖，可独立单测）
│   │   ├── Models/
│   │   │   └── EmulatorModels.swift          # AVD 配置、Profile、运行态与全局设置
│   │   └── Services/
│   │       ├── AVDStore.swift                # AVD 扫描、新建、APFS 克隆、INI 读写
│   │       ├── ProcessMonitor.swift          # ps + adb 异步轮询监控
│   │       ├── EmulatorController.swift      # 启动/停止/Headless 切换/置顶控制
│   │       ├── WindowArranger.swift          # 宫格窗口坐标计算与排版
│   │       ├── ToolboxService.swift          # APK 安装、ADB 终端、日志、独立图标生成
│   │       └── ShellRunner.swift             # 异步子进程与会话脱离启动器
│   └── DroidDeck/                            # macOS SwiftUI 应用层
│       ├── DroidDeckApp.swift                # App 入口（主窗口 + MenuBarExtra）
│       ├── ViewModels/
│       │   └── ManagerViewModel.swift        # 全局状态协调器
│       └── Views/
│           ├── MainWindowView.swift          # 多开管理主界面与拖拽安装
│           ├── Sheets.swift                  # 新建/克隆/设置/日志/全局配置弹窗
│           └── MenuBarView.swift             # 顶部菜单栏快捷面板
└── Tests/
    └── DroidDeckTests/
        └── DroidDeckCoreTests.swift          # Swift Testing 核心单元测试
```

---

## 环境要求

- macOS 14.0+（Apple Silicon 推荐）
- Apple Command Line Tools（Swift 5.10 / 6.x，**无需安装 Xcode**）
- 本机 Android SDK（默认路径 `~/Library/Android/sdk`，需包含 `emulator`、`platform-tools/adb` 与至少一个系统镜像如 `system-images/android-25/default/arm64-v8a`）

---

## 快速开始

```zsh
# 运行单元测试
make test

# Debug 编译
make build

# Release 编译、生成图标、本地签名并安装到 /Applications/DroidDeck.app
make install

# 打开应用
make run
```
