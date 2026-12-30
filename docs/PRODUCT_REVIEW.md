# DroidDeck 同类项目对比与优化验收报告

2026-12-30 · 基线 `8519665` · Apple Silicon 上的本地 Android 多开管理

**本轮验收从 12/20 提高到 18/20，折合 6.0 → 9.0 分。** 分数上涨来自六项新增能力，分别是镜像失败保护、磁盘预检、重启前检查、APK 故障解释、分包安装、内置引擎的可复现验收。两项仍缺证据，分别是跨会话断点续传和动态负载长测。

对日常使用影响最大的是**保住现有工作**。重启前发现配置错误可以继续使用当前实例。镜像替换失败不会先删掉原目录。APK 安装失败会显示原因、修复方向和可复制的原始输出，无需猜测是否应该卸载应用。

## 1. 调研口径与项目定位

对比对象覆盖底层引擎、Mac 游戏模拟器、开发测试工具和开源控制台。通过中英文检索，按“首次安装 → 启动 → 多开操作 → 安装应用 → 出错恢复”查看官方文档、GitHub 项目及公开提问。下表中的同类能力来自公开资料，本机仅对 DroidDeck 做实测。没有把搜索排序当作发生率，也没有用文档缺失推断其他产品不支持某项功能。

| 对照项目 | 有公开资料支持的能力 | 对 DroidDeck 的启发 |
| --- | --- | --- |
| Android Emulator / AVD | 官方说明启动前要求至少 5 GB 可用空间，并提供快照和冷启动选项。[故障排查](https://developer.android.com/studio/run/emulator-troubleshooting) · [启动参数](https://developer.android.com/studio/run/emulator-commandline) | DroidDeck 已默认禁用快照。优先让用户在启动失败前了解磁盘与配置问题。 |
| MuMuPlayer for Mac | 支持多开、实时缩略图、设备调参及后台动态降帧。[Mac 多开说明](https://www.mumuplayer.com/help/mac/multi-instance.html) | 保留现有多开同步和关窗保活。若引入实时预览，先测多开后台资源开销。 |
| BlueStacks Air | 提供多实例管理、键位编辑、手柄及部分游戏预设。[Air 功能介绍](https://www.bluestacks.com/blog/bluestacks-exclusives/bluestacks-air-top-features-en.html) · [Mac 上手指南](https://support.bluestacks.com/hc/en-us/articles/32272892398093-How-to-install-and-play-games-with-BlueStacks-Air-on-Mac) | DroidDeck 已有按应用区分的键位编辑。手柄、现成预设和具体游戏兼容性仍需逐项验证。 |
| Genymotion Desktop | M 系列 Mac 可运行 ARM64 Android 镜像，官方将应用架构列为安装兼容性的关键条件。[架构说明](https://support.genymotion.com/hc/en-us/articles/360010029677-How-to-run-applications-and-games-for-arm-arm64) | 内置引擎的镜像列表应过滤不支持的架构，安装错误应点出当前实例 ABI。 |
| BootBar | 原生 SwiftUI 菜单栏管理 AVD，支持冷启动、状态跟踪及外部 SDK 检测。[项目说明](https://github.com/dipendra-sharma/BootBar) | DroidDeck 有独立播放窗口和内置引擎，必须覆盖没有外部 SDK 的使用场景。 |
| scrcpy | 支持向设备窗口拖放单个 APK。[控制文档](https://github.com/Genymobile/scrcpy/blob/master/doc/control.md) | 可借鉴直接操作。多实例环境还需要保留目标身份核验，分包由明确的文件选择动作触发。 |

## 2. 从用户提问到验收条件

六条讨论是定性样本。优先级依据失败后果、项目代码中的对应缺口和可验证性确定。论坛里的具体报错可能由其他因素导致。

| 用户遇到的事 | 本项目对应问题 | 本轮处理与验证依据 |
| --- | --- | --- |
| M 系列 Mac 用户希望少配置、能直接装 APK。[V2EX 讨论](https://global.v2ex.com/t/1013738) | 无外部 SDK 时已有内置引擎，旧探针却无法运行。内置引擎也可能列出不能启动的 x86 镜像。 | P0，添加内置引擎探针、过滤架构、检查可读非空镜像。 |
| 多开管理器打不开，用户经重装排查并面临数据损失风险。[Reddit 提问](https://www.reddit.com/r/BlueStacks/comments/1qlqnu1/) | DroidDeck 切换模式会先停实例，再发现环境不可用，且停止时取了外部 ADB 路径。 | P0，停止前先检查目标模式和环境，使用解析得到的 ADB。该改动只解决本项目已定位的原因。 |
| userdata 分区创建失败，用户难区分 Mac 磁盘和 Android 内部容量。[Stack Overflow](https://stackoverflow.com/questions/53931877/emulator-emulator-error-not-enough-space-to-create-userdata-partition) · [MuMu 支持](https://www.mumuplayer.com/help/mac/solve-insufficient-disk-space.html) | 预检缺少 AVD 所在卷空间，安装报错只回显 ADB。 | P0，Mac 端不足 5 GB 提示目录和剩余容量。Android 内部不足时引导到实例内清理。 |
| M4 Mac 下载 ARM64 镜像后解压报错。[Stack Overflow](https://stackoverflow.com/questions/79862176/google-apis-arm-64-v8a-system-image-not-in-gzip-format) | 旧流程容许空摘要，未核对文件实收长度，移动前先删除旧目录。 | P0，先检查目录清单、长度、摘要和文件，再同卷交换。失败和取消用临时 ZIP 复现。 |
| 安装旧 APK 时只知道设备不兼容。[Reddit 提问](https://www.reddit.com/r/BlueStacks/comments/1nfw49h/) | 单台失败只显示短暂消息，不区分架构、系统版本、签名等。 | P1，按 Android 错误码解释，原始输出可复制，未知错误不猜测。[Android 包管理器源码](https://android.googlesource.com/platform/frameworks/base/+/main/core/java/android/content/pm/PackageManager.java) |
| 分包更新失败，用户担心卸载后丢数据。[Stack Overflow](https://stackoverflow.com/questions/65391220/unable-to-reinstall-split-apks-with-adb) | 多文件拖入只取首个 APK，选择器不能组合基础包和分包。 | P1，文件选择器多选后按目标执行一次 `install-multiple -r`。多 APK 拖入给出明确提示。不会自动卸载或重试。[ADB 官方说明](https://developer.android.com/tools/adb) |

## 3. 评分与复算

五组等权，每组四项，每满足一项计 0.5 分。只评本项目在这些场景里的能力覆盖。基线依据该提交的实现、常规测试和仓库已有联调记录。末版依据修改后的代码和下文复测，新增测试数量不单独加分。**这是工程验收自评，不能据此推算用户满意度、市场排名或游戏性能。**

| 维度 | 基线已有且保留 | 本轮新增通过 | 尚未通过 | 基线 | 末版 |
| --- | --- | --- | --- | ---: | ---: |
| 安装与镜像 | 本地镜像复用、在线目录与下载 | 安装失败保留原镜像 | 跨会话断点续传 | 1.0 | 1.5 |
| 启动与恢复 | 环境核验、并发端口预留 | 实例所在卷容量检查、停机前预检 | — | 1.0 | 2.0 |
| 多开与交互 | 关窗保活、同步手势隔离、按应用键位配置 | — | 动态场景与双开长测 | 1.5 | 1.5 |
| 应用安装 | 单 APK 拖放、按实例隔离目标 | 可操作的错误解释、分包安装 | — | 1.0 | 2.0 |
| 验证与交付 | 常规自动测试、外部 SDK 联调工具、本地签名构建 | 无外部 SDK 的内置包联调与审计 | — | 1.5 | 2.0 |
| **合计** | **12 项** | **6 项** | **2 项** | **6.0** | **9.0** |

## 4. 迭代与回归结果

环境为 Apple M1 Pro、16 GiB、macOS 27.3、Swift 6.4.4、Android Emulator 37.3.10、API 25 ARM64，画面为 720 × 1280。下列分数按验收完成顺序累计，同一项不重复计分。

| 轮次 | 发现和处理 | 证据 | 累计 |
| --- | --- | --- | ---: |
| 基线 | `swift test` 发现 58 项，其中 56 项执行通过，2 项联调默认跳过。无外部 SDK 时静态探针失败，旧审计拒绝带 Runtime 的本地包。 | 原提交 `8519665` 和本机基线记录 | 6.0 |
| 1 | 精简引擎需要以无窗口模式查询版本。补充独立临时 SDK、AVD 和内置包的检查路径，保留外部 SDK 模式。 | [探针](../scripts/probe-emulator)先通过项目 Runtime 单开和双开，末轮再验证打包副本。[审计](../scripts/release-audit)仍拒绝含系统镜像、额外 SDK 或不完整 Runtime 的样本。 | 6.5 |
| 2 | 启动和停机前使用同一套检查，区分无窗口和 Qt，使用当前引擎的 ADB。容量未知时由引擎判定。外部引擎可查找托管镜像。 | [环境测试](../Tests/DroidDeckTests/SDKEnvironmentTests.swift)覆盖 4,999,999,999 字节拒绝、5,000,000,000 字节放行、无法读取容量、非法端口、错误架构、空文件和托管回退。低容量由测试注入。 | 7.5 |
| 3 | 内置版下载写入托管目录，同卷暂存后交换。取消后等待清理完成，以任务标识隔离过期进度。首次 HTTP 测试发现中间进度未显示，改为观察任务接收字节数。 | [镜像恢复测试](../Tests/DroidDeckTests/ImageRecoveryTests.swift)验证首次安装、重装、异常长度、错误摘要、残缺内容、解压中取消、目录交换失败和符号链接。另用本机 HTTP 服务传输含 4 MiB 随机数据的 ZIP，复测收到中间进度并安装成功。 | 8.0 |
| 4 | 修正单台失败只显示短提示的问题，已知错误解释保留可展开的 ADB 原文。未开机、无效目标和不合法文件列表会被拒绝。 | [APK 测试](../Tests/DroidDeckTests/APKInstallTests.swift)覆盖 12 种错误文本、未知错误、退出码、空列表、含空格路径和重复文件。 | 8.5 |
| 5 | 多选同一应用的一套 APK 后，按实例序列号合并安装。复用进程、端口及客体身份核验。 | [双开测试](../Tests/DroidDeckTests/DualPlayerProbe.swift)先安装单包，再用同一临时签名覆盖安装基础包和分包。第一台 `pm path` 返回两条路径，第二台始终未安装该包。 | 9.0 |

### 最终验证

- 常规测试由 56 项增至 **70 项通过**。Swift Testing 末轮登记 13 个套件、72 项，默认跳过的两个联调分别显式运行并通过。构建仍有本机 Command Line Tools 搜索目录缺失的链接器警告。
- 本地 Release 包生成成功，约 607 MiB，使用本地临时签名。[7 项打包审计](release-audit.md)全部通过。测试运行器使用包内引擎和 ADB，客户端为 Swift 测试目标。没有替换 `/Applications` 中的应用。
- 单开验证鉴权、截屏、滑动、搜索、剪贴板回读、旋转、MMAP、取消和重连。两次静态设置页面各采样 3 秒，项目 Runtime 为 60.4 FPS、P95 帧间隔 17.4 ms，打包副本为 64.0 FPS、18.7 ms，两次序列跳号均为 0。两次数据仅描述短时传输，不能推出渲染性能提高或特定游戏帧率。
- 双开验证不同端口、宫格窗口、独立输入、关窗重开 10 轮、boot ID 保持、安装隔离、拒绝错配目标和单独停止。末轮使用 5556 和 5558。单开和双开测试体分别耗时 22.266 秒和 21.373 秒，包含多项操作，不能当作开机时间。
- 实际获取并解析了 [Google 官方镜像清单](https://dl.google.com/android/repository/sys-img/android/sys-img2-3.xml)，筛选出 API 25、28、29、30、31、33、34、35。联调用的是本机已有的 API 25。没有重新下载整套官方镜像、运行其他 API、遍历新版界面或在另一台干净 Mac 上验证首次安装。
- 断点续传尚未实现。解压期间点取消会等 `ditto` 结束后再清理，取消生效前已经完成目录交换的安装不会回滚。运行中镜像保护依赖管理器已识别的实例，无法锁定其他工具发起的并发写入。分包由 Android 校验应用、版本和签名，未增加 XAPK、APKS 压缩包解析或自动拆包。

## 5. 下一轮先验证什么

| 顺序 | 需求 | 建议通过条件 |
| --- | --- | --- |
| 1 | 动态负载与多开资源回收 | 延用[项目验收目标](DEVELOPMENT_PLAN.md)。在稳定产生 ≥30 FPS 的动态场景跑 10 分钟，平均显示 ≥28 FPS。双开交替关窗 30 分钟，追踪内存、订阅及映射文件，记录 30 次重开首帧 P95 和失败数。 |
| 2 | 跨会话断点续传 | 镜像下载中断后退出重开，同一版本能从断点继续。服务器忽略范围请求或版本变化时重头下载，长度和摘要通过后再替换。 |
| 3 | 兼容性与上手验证 | 在干净 Mac 和较新 Android 镜像上执行创建、启动、安装、重连、卸载。分别记录 ABI、最低 API、是否依赖 Google 服务，避免把“安装成功”当作“应用可用”。 |
| 4 | 多开资源预算和键位预设 | 收集目标应用的实际负载和使用频率，再决定是否做后台限帧、轻量缩略图、手柄或预设。以首次可操作时间、后台资源占用和输入正确率评估。 |

复现命令见[兼容性记录](compatibility.md)。本次使用公开提问定位需求，未采集真实用户行为，尚不能估计故障率下降幅度。
