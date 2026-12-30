# DroidDeck 内置引擎运行时（Runtime）

此目录用于存放随 `DroidDeck.app` 一起打包的只读模拟器引擎二进制（当前采用精简版 Google Android Emulator arm64-headless + ADB，后续可平滑替换为自研安卓引擎）。

> 二进制文件不纳入 Git 仓库（已在 `.gitignore` 中忽略），本地构建前运行一次准备脚本即可：

```zsh
./scripts/prepare-runtime.sh
./scripts/build-app.sh
```

### 裁剪说明
- 移除 `emulator/lib64/qt`（省约 455 MB，DroidDeck 使用原生自绘播放窗口，不需要 Qt）
- 移除 `qemu-system-armel*` 与带 Qt 的 `qemu-system-aarch64`（省约 162 MB）
- 完整保留 `qemu-system-aarch64-headless`、`lib64/vulkan`、`lib64/gles_angle`、`adb` 以及 Google LLC 原生签名和 `com.apple.security.hypervisor` 权限。
