# DroidDeck 开发计划 · Android 7.1 原生播放窗口

**首个可交付版本**　用户从主窗口、菜单栏或新生成的独立图标打开同一台 Android，能看画面、点击、滑动和返回主页。关掉画面后 Android 继续运行。重新打开时，仍停留在刚才的应用和操作现场。

**开发顺序**　先完成 0A、0B 和 0C，再按 1A → 1B → 1C → 1D → 1E 交付。1C 可发布为自愿试用版。通过 1E 后才考虑默认启用。多开同步器、宏与内置系统镜像不进入首版。

[架构与状态模型](ARCHITECTURE_AND_ROADMAP.md) · [回到项目首页](../README.md)

## 交付清单

| 批次 | 可审查的交付物 | 通过条件 |
| --- | --- | --- |
| 0A | 旧配置测试、迁移保护 | 升级不丢配置，损坏文件保持原样 |
| 0B | 独立的 API 25 联调探针、兼容性记录 | 有鉴权的画面、输入和重连在临时实例上可复现 |
| 0C | Swift 传输适配器与协议测试 | 用 Swift 重跑 0B，能识别错误并取消长连接 |
| 1A | 启动、发现和会话管理 | 双实例不串台，管理器重启可重新接管 |
| 1B | 单窗口、基础输入、后台保活 | 关闭播放窗口不触发 QEMU 停止 |
| 1C | 全部入口接入、多窗口与排版 | 同一实例只开一扇窗，两个实例可独立操作 |
| 1D | 性能优化、中文粘贴、工具栏与手势 | 功能在目标镜像上实际生效，失败有明确反馈 |
| 1E | 稳定性报告与发布开关 | 满足下文验收表，能退回现有 Qt 模式 |

每批独立提交，提交说明附测试命令、结果和已知限制。0B 完成后根据实际协议与中文粘贴验证结果估算后续工期。代码行数、固定编译秒数和未经测量的帧率不作为完成条件。

## 阶段 0 · 先消除会导致返工的风险

### 0A　保住现有用户配置

涉及 [EmulatorModels.swift](../Sources/DroidDeckCore/Models/EmulatorModels.swift)、[AVDStore.swift](../Sources/DroidDeckCore/Services/AVDStore.swift) 和 [DroidDeckTests](../Tests/DroidDeckTests)。

**已复现**　使用当前模型读取本机旧版配置，能解出 2 个实例。仅给 `InstanceProfile` 加上 `var useNativeWindow: Bool = true` 后，同一数据报 `keyNotFound(useNativeWindow)`。现有加载逻辑在解码失败时返回空配置，随后扫描 AVD 可能写回默认值。

- [ ] 用合成的旧版 JSON 建测试，覆盖两个不同端口、Root 路径、备注、自启包、额外参数与全局设置。禁止将真实配置提交进仓库。
- [ ] 新偏好使用可选字段或显式 `decodeIfPresent`。旧实例缺省沿用现有启动方式，保留 `defaultHeadless` 的启动意图。设置页允许单实例开启原生窗口。
- [ ] 区分首次运行、旧目录迁移、配置损坏和不支持的版本。迁移前备份，原子写入，再读回比对。读取失败时禁止自动保存覆盖，提示恢复。
- [ ] 同时测试 `AndroidEmuManager/profiles.json` 迁到 `DroidDeck/profiles.json`、重复启动、损坏 JSON、只读目录和现有新目录优先。测试路径全部指向临时目录。

### 0B　隔离验证 Android Emulator

新增 `scripts/probe-emulator` 和 `docs/compatibility.md`。探针可使用独立的标准 gRPC 客户端作参考，记录版本与安装方法，不加入 App 或主工程的构建依赖。

1. 创建临时目录和独立 `ANDROID_AVD_HOME`，从本机 `android-25/default/arm64-v8a` 创建测试 AVD。基线为 720 × 1280、1 GB、默认 ramdisk。记录 macOS、芯片、内存、SDK 版本、GPU 模式与命令参数，敏感值脱敏。
2. 选择空闲控制台、ADB、gRPC 端口。用 `-no-window -no-snapshot -grpc <port> -grpc-use-token` 先验证本机支持情况。按 PID 读取发现文件并检查监听范围。无令牌、错令牌必须失败，正确令牌必须成功。若该组合不可用，验证显式 JWT 路径，禁止静默降级到无鉴权。
3. 先取 inline RGBA，再订阅 MMAP。用可辨别方向和颜色的测试页比较画面，验证切换页面后像素更新。记录首帧为空、熄屏、唤醒、横竖屏、映射过小和取消订阅的行为。MMAP 检查映射数据，不能以 `Image.image` 非空为条件。
4. 在测试页点击按钮、滑动列表、按 `GoHome`，用界面状态或 ADB 前台 Activity 验证结果。测试输入 `Aa 你好🙂`，分别记录 ASCII、剪贴板写入、实际粘贴三个结果。`grpc-status: 0` 仅证明调用成功。
5. 关闭订阅并重连，核对 PID、客体 `/proc/sys/kernel/random/boot_id` 和测试页计数器。模拟端口已占用与控制流断开。收尾只停止本次创建且身份匹配的进程，清理本次目录。失败、超时和中断也执行清理。

**决策**　基础鉴权、inline 画面、输入或重连失败时，先定位协议或镜像问题，暂停播放器集成。只有 MMAP 失败时沿用 inline。中文粘贴失败时记录不支持的镜像或控件，单独验证可选输入法方案。

### 0C　实现可替换的 Swift 传输层

新增 `Sources/DroidDeckCore/GRPC/`。先定义 `EmulatorTransport`，提供状态探测、截图流、输入、取消和关闭。业务层测试使用内存替身。剪贴板和传感器能力按 1D 再加。

- [ ] 只实现首批消息，使用 0B 的脱敏样本做双向兼容测试。覆盖未知字段、截断、非法长度、空消息和大小上限。
- [ ] 保持零第三方 Swift 包时，以 `NWConnection` 建立本机 HTTP/2 明文连接。覆盖 HPACK、HEADERS/CONTINUATION、连接与流两级流控、跨帧与多消息、仅尾部响应、RST_STREAM、GOAWAY、超时和任务取消。以 [RFC 9113](https://www.rfc-editor.org/rfc/rfc9113.html) 和 [gRPC HTTP/2 协议](https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-HTTP2.md) 为测试依据。
- [ ] 除一元调用和服务端流，还要支持 `streamInputEvent` 所需的客户端流。首版仅在已验证的版本上允许串行 `sendTouch` / `sendKey` 兼容路径。每个实例限制待发送队列，只合并连续移动事件，按下和抬起必须保序。
- [ ] 断线后仅恢复可重复的订阅，禁止重放点击、输入、粘贴、安装或电源操作。错误必须区分鉴权失败、端点不可达、方法不支持和无有效帧。

**通过条件**　Swift 客户端通过与 0B 相同的用例，并能在持续传帧时取消、重订阅和发送输入。若传输层无法稳定通过，保持实验开关关闭，先比较成熟客户端的 CLT 构建结果与依赖成本。
