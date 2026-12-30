# Android Emulator 兼容性记录

## 2026-12-30 内置引擎复测

本机 Apple M1 Pro、16 GiB、macOS 27.3、Swift 6.4.4。无需安装完整的外部 SDK 或创建持久 AVD。项目中需有准备好的 Runtime 和可读的 API 25 默认 ARM64 镜像，双开探针还需 JDK 的 keytool 和 jarsigner。本轮使用 JDK 17。

```zsh
swift test
make probe-static
make package
scripts/release-audit --app dist/DroidDeck.app
export DROIDDECK_RUNTIME="$PWD/dist/DroidDeck.app/Contents/Resources/Runtime"
scripts/probe-emulator --bundled --live --swift
scripts/probe-emulator --bundled --live --dual
```

不指定 `DROIDDECK_RUNTIME` 时，内置模式使用仓库的 Runtime。默认镜像根目录为 `~/Library/Application Support/DroidDeck/SDK`，可用 `DROIDDECK_IMAGE_SDK` 指向其他包含 `system-images` 的 SDK 根目录。探针临时复制 API 25 镜像，创建独立配置和用户数据，结束后清理本轮实例和临时目录。

末轮 84 项常规测试（14 个测试套件）通过。API 25 的 Swift 真机探针通过鉴权、前台包名、截图方向、滑动点击、剪贴板、旋转、MMAP 清理、断线重连和资源回收。双开在 5556 和 5558 端口通过单包与分包目标隔离、窗口排版、输入、十轮关窗再开、重新发现及停止验证。样本不足以报告长期资源占用、启动时间分位数或游戏表现。详见[优化验收报告](PRODUCT_REVIEW.md)。

## 外部 SDK 复现方式

```zsh
make probe-static
scripts/probe-emulator --live --avd example_avd
scripts/probe-emulator --live --avd example_avd --auth token
# 高版本模板（需本机已安装对应 ARM64 镜像）
scripts/probe-emulator --live --avd api31_template --api 31 --tag google_apis
scripts/probe-emulator --live --avd api34_template --api 34 --tag default
```

静态检查只需本机 Android SDK。联调需要 Python 3 和 uv，首次执行由 uv 准备 grpcio 和 grpcio-tools 1.78.0，使用本机 SDK 的 proto 临时生成客户端。Swift 工程无新增包依赖。

选择已停止的 API 25 ARM64 默认镜像作为模板。脚本只复制指定的硬件与镜像配置到临时 `ANDROID_AVD_HOME`。模拟器从 SDK 初始化测试数据，使用默认 ramdisk。脚本检查本次 PID、AVD 目录、名称、控制台和 gRPC 端口，退出时清理本次子进程与工作目录。默认启用 `-grpc-use-token`，仅显式指定 `--auth none` 时才关闭鉴权，不能将该模式的通过作为鉴权验收。

探针现在接受 `--api 25|31|34|35` 与 `--tag default|google_apis`，会校验模板的
`image.sysdir.1`、ABI 和目标 API 完全匹配。API 35 的 ARM64 官方包没有传统的
`userdata.img`，脚本会让模拟器在隔离 AVD 中创建用户数据盘。

本机已下载 Google 官方 ARM64 默认镜像并完成 Swift 真机探针。API 31、34、35
均通过鉴权、截图行方向、帧流、输入、旋转、MMAP 清理、被动断流、重连和 APK/
split APK 安装。API 31 约 59 FPS，API 34 约 62 FPS，API 35 约 4 FPS。API 35
的低帧率是本次 host 模拟器样本，不能代表所有硬件和动态场景的性能。

## 本机结果

2026-12-29，Apple Silicon M1 Pro、macOS 27.3、Emulator 37.3.10（16970787）、API 25 ARM64、720 × 1280、host GPU。使用 `-no-window -no-snapshot -no-audio -no-boot-anim -no-metrics`。两种内存配置各验证了一次以下流程，样本量仅适合功能验证。

| 验证项 | 实测结果 |
| --- | --- |
| 凭据与端点 | 1 GB 和 2 GB 均通过。检查本次 PID 的 gRPC 监听只在回环地址。无令牌、错误令牌都返回 UNAUTHENTICATED。完整 Bearer 令牌可以请求状态、截图、输入和重连。 |
| 启动 | 以 ADB 的 sys.boot_completed 和客体 AVD 名称识别就绪。开机早期曾遇到 getScreenshot 返回 FAILED_PRECONDITION，允许有期限的重试。 |
| 画面 | inline RGBA 为 3,686,400 字节。MMAP 返回空 image 字段，文件映射内能读到非零像素，从设置回到桌面后像素发生变化。主动取消截图流。 |
| 输入 | GoHome 后前台切换至桌面。滑动后设置列表内容变化，点击搜索后出现输入框。sendKey 输入 Aa 成功。 |
| 中文 | Swift gRPC `setClipboard` / `getClipboard` 回读一致，设置搜索框中通过粘贴验证 ASCII 前缀，中文和 emoji 通过 RPC 回读验证。原生窗口提供手动粘贴和复制，不启用后台双向同步。 |
| 重连 | 关闭连接再新建通道，核对进程、客体 boot ID 和搜索框内容，重新取得截图。 |
| 旋转 | 90° 返回 1280 × 720、方向 1。恢复 0° 后返回 720 × 1280、方向 0。 |
| 熄屏 | dumpsys power 确认 OFF 时，截图仍返回 720 × 1280。唤醒到 ON 后能再次取得有效截图。不能仅靠帧尺寸判断亮屏。 |
| 小文件 | 2 GB 实例上，getScreenshot 将 4096 字节的文件扩至 3,686,400 字节。客户端仍需校验本地映射长度，不能直接按新尺寸读取旧映射。 |
| 端口冲突 | 双实例并发启动实际分配 5554/5556，并分别使用 8554/8556 gRPC 端口。gRPC 端口也参与预留和监听核对。 |
| 帧流样本 | Swift MMAP 流连续 3 秒功能探针记录约 61.7 FPS，P95 帧间隔约 16.6 ms，序列丢帧 0。该样本来自静态设置页面，只用于确认传输和调度能力，动态场景仍需单独压测。 |

## 迁移到 Swift 时的注意事项

- 本机发现文件为 `pid_<pid>.ini`，同时兼容 `pid_<pid>_info.ini`。键值只按第一个等号分隔。此前探针误删了令牌末尾的填充字符，导致误报鉴权失败。令牌不进入命令行和日志，RPC 异常只打印状态码。
- Swift 已建立真实鉴权通道。已验证被动重连、取消后的资源释放、颜色与行方向、旋转、剪贴板、双实例、目标隔离和 MMAP 文件创建、复制、取消清理。Metal 绘制仍是可选性能优化，不影响当前功能链路。
- 启动前会检查 SDK 根目录、emulator、adb、实例系统镜像和自定义 Root Ramdisk。外部完整 SDK 可关闭原生播放使用 Qt。内置精简版没有 Qt，前台启动需要启用原生播放。
