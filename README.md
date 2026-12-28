# Tesla CN Live Camera / Remote Dashcam Research

> ⚠️ **重要声明（请先阅读）**
> 本项目**不隶属于 Tesla, Inc.，与 Tesla 无任何关联**，也未获其认可或授权。"Tesla"、"Sentry Mode" 等名称/商标归 Tesla, Inc. 所有。
> 本仓库**仅供个人对自己名下车辆进行技术研究与学习**，**禁止任何形式的商业使用、牟利、代改收费、转售**等。
> 仓库**不包含**任何 Tesla 专有源代码、固件镜像、App 安装包或其修改产物；只包含补丁偏移/字节、脚本、说明文档与 md5 校验值。使用者需自行合法获取自己设备上的二进制与 App。
> 修改车机/App 可能影响质保、违反服务条款、带来安全隐患或触及当地法律法规（隐私、录像、道路法规等），请自行评估并承担全部风险。完整条款见 [LICENSE](LICENSE) 与 [docs/DISCLAIMER.md](docs/DISCLAIMER.md)。

> ✅ 已于 **2026-12-27** 在真实中国区车辆 + Android 手机上**实测成功**：Tesla App 可远程**实时查看摄像头**，同时**行车记录仪回放**正常。

## 本项目做什么

在**中国大陆区**的 Tesla 车机上，解锁：
1. Tesla App 的**远程实时摄像头 / Live Camera**（Sentry Mode Live Camera）
2. Tesla App 的**远程哨兵/行车记录仪录像回放**（Mobile App Dashcam Viewer）

做法：车机侧用内存 bind-mount 补丁（不改只读 rootfs，重启即失效），手机侧用 LSPosed 模块把 Tesla App 的 JS bundle 重定向到打过补丁的 bundle（不改 APK 签名、不重装）。

# 手机侧不改app的方式
## 那就是在手机上空调页面打开宠物模式，可以直接查看摄像头
## 已验证的软硬件环境

详细版本/校验值见 [docs/versions.md](docs/versions.md)，概要：

| 项目 | 值 |
|---|---|
| 车辆区域 | 中国区（`VAPI_countryCode=CN`，`is-china-car`） |
| 车机硬件/平台 | Intel **ICE**（x86-64，hostname `ice`，构建路径 `ice-mrb`） |
| 车机固件 | `feature-2026.14.13-4-d87d2e2c46` |
| 车机权限 | 已 root（反向 SSH 隧道，如 Tesla-USB-Root，端口 2200） |
| 手机平台 | **Android**（arm64-v8a，MediaTek；已 root：KernelSU + Zygisk + LSPosed） |
| Tesla App | `com.teslamotors.tesla` **4.63.5-4961**（Hermes bytecode v96） |
| LSPosed 模块 | `phone/LSPosedTeslaBundleHook`（包名 `com.example.teslabundle`） |
| 哨兵模式 | 必须开启（车机 控制 → 安全 → 哨兵模式） |

> 补丁偏移与二进制强相关：**仅匹配上述固件的这些二进制 md5**。其它固件/App 版本需按 [docs/technical-report.md](docs/technical-report.md) 的方法重新定位。

## 原理（简述）

**车端**（`QtCarServer` / `libQtCarGUI.so`，均内置 `VehicleUtils`）对 CN 区硬编码了多处 `return false`：
- `hasMobileDashcamViewer` / `hasWebcamLocale`：`countryCode=="CN"` → false
- `hasPremiumConnectivity`：`VAPI_connectivityPackage=="Base"` → false
- `VehicleManager`/`DashCamManager` 用这些结果写 `/tmp/dashcam/remote_dashcam_enabled` 并上报云端
- 本机因 `/sys/firmware/oem/eom=1` 被判 factory-gated，`is-factory-gated` 为真 → `hermes-livestream` 服务被 run 脚本关掉

**App 端**（Tesla App Hermes JS）：
- 实时摄像头入口是车辆菜单的一行（`VehicleCameraRow`），显示条件 `shouldShowVehicleCameraRow` 里含 `!getIsCNUser && canShowWebcam && isWebcamAvailable && phoneKeyAuthorized && (Sentry || DogMode)`
- `getIsCNUser(state) = state.auth.isCNUser === true`

**本仓库的改动**（详见 [docs/technical-report.md](docs/technical-report.md)）：
- 车机：`libQtCarGUI.so` 3 处字节补丁；`hermes-livestream` run 脚本去 factory 门控；`QtCarServer` 4 处字节补丁（含 `hasWebcamFeature→true`，让车端上报 `webcam_supported/webcam_available=true`）
- 手机：LSPosed 模块 hook `JSBundleLoader.createAssetLoader` 加载外部 `patched.bundle`；bundle 2 处字节补丁（绕 `isCNUser` 门控 + 强制显示摄像头行）

## 仓库结构

```
tesla-cn-live-camera-mod/
├─ README.md
├─ LICENSE                              # 个人非商业研究许可 (PNCRL-1.0)
├─ docs/
│   ├─ technical-report.md              # 完整技术报告（排查过程、偏移、日志证据）
│   ├─ versions.md                      # 所有软硬件版本、二进制 md5、偏移汇总
│   └─ DISCLAIMER.md                    # 完整免责声明（开源属性/非商用/与 Tesla 无关）
├─ car/                                  # 车机侧脚本（在车机 root shell 执行）
│   ├─ apply_all.sh                     # ★ 重启后一键恢复（libQtCarGUI + hermes-livestream + QtCarServer）
│   ├─ revert_all.sh                    # 一键撤销车机侧全部改动
│   ├─ enable_live_camera.sh            # 第一步：libQtCarGUI 补丁 + hermes-livestream
│   └─ enable_remote_dashcam.sh         # 第二步：QtCarServer 补丁 + dv + 哨兵文件
└─ phone/
    └─ LSPosedTeslaBundleHook/          # LSPosed 模块（Java/Gradle 工程）
        ├─ app/...                      # Hook.java: 重定向 JSBundleLoader.createAssetLoader
        ├─ patch_bundle.sh              # 从自有 App 的 index.android.bundle 生成 patched.bundle
        └─ README.md                    # 模块构建/部署细节
```

## 快速开始（在已验证环境上）

### 前置条件
- 车机已 root 且能拿到 root shell（本机用反向隧道：`ssh -i <你的key> -p 2200 root@127.0.0.1`）
- 手机已 root + LSPosed；已安装 Tesla App **4.63.5-4961**
- 车辆处于驻车（P 挡）状态

### 1) 车机侧
把本仓库 `car/` 目录传到车机（例如 `/tmp/car`），在车机 root shell 执行：

```sh
sh /tmp/car/apply_all.sh
```

脚本会：校验原版二进制 md5 → 在 `/tmp` 生成补丁副本 → `mount --bind` 覆盖 → 重启 `qtcar` / `qtcar-carserver` / 拉起 `hermes-livestream` → 设置数据值/哨兵文件。

然后在**车机上开启哨兵模式**：控制 → 安全 → 哨兵模式 → 开（`GUI_sentryModeState` 变为 `Idle` 等非 Off 状态）。

> 车机重启后 `/tmp` 清空、bind-mount 失效——**重启后重新执行一次 `sh car/apply_all.sh` 即可**。

### 2) 手机侧
1. 编译并安装 LSPosed 模块（Android Studio 打开 `phone/LSPosedTeslaBundleHook`，或见其 README）。
   在 LSPosed 管理器启用 **Tesla Bundle Hook**，作用域勾选 **Tesla (`com.teslamotors.tesla`)**。
2. 生成补丁 bundle（用自己的 App 原版 bundle）：
   ```bash
   cd phone/LSPosedTeslaBundleHook
   ./patch_bundle.sh <你的>/tesla_app_android_4635_arm64/assets/index.android.bundle patched.bundle
   # 期望 md5: a074622f031b1f8363f55eaa4da30e9f
   ```
3. 放到 App 外部私有目录（Android/data）：
   `/sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle`
   （或内部 `/data/data/com.teslamotors.tesla/files/patched.bundle`，需 root）
4. **强行停止 Tesla App** 再重新打开（作用域/bundle 改动后必须强停）。

### 3) 验证
- App → 车辆页的菜单/列表里应出现**摄像头（实时摄像头）**行；点开即可看到实时画面。
- 行车记录仪回放（行车记录仪查看器）也应正常。
- 可选：`adb logcat -s TeslaBundleHook` 应看到
  `redirect asset 'assets://index.android.bundle' -> .../patched.bundle (92825192 bytes)`

## 回滚

- 车机：`sh car/revert_all.sh`（或在车机重启，所有补丁位于 tmpfs 自动失效）
- 手机：LSPosed 停用模块 / 删除 `patched.bundle` / 卸载模块，强停 Tesla App

## 版本适配提示

固件或 App 升级后偏移会失效：
- 车机：用 `md5sum` 确认二进制 md5；不一致时用 Ghidra / `objdump` / 符号（`nm -C` / `objdump -T`）重新定位 `VehicleUtils::hasMobileDashcamViewer` / `mobileDashcamViewerEnabled` / `hasWebcamFeature` 等函数及 CN 比较（`cmpl $0x434E`）。
- App：用 `hermes-dec`（`hbc-disassembler`；`hbctool` 不支持 v96）反汇编 `index.android.bundle`，按函数名/字符串定位 `capableShowingWebcam` / `shouldShowVehicleCameraRow`；改完字节后要重算文件末尾 20 字节 SHA1。方法见 [docs/technical-report.md](docs/technical-report.md)。

## 参考与致谢
- [bzmaii/mcu-mods](https://github.com/bzmaii/mcu-mods)：CN 区远程哨兵回放的思路与 QtCarServer 定位方法（不同固件/机型，偏移不同）。
- [hermes-dec](https://github.com/P1sec/hermes-dec)、[androguard](https://github.com/androguard/androguard)、LSPosed。

## License & 声明
本项目以 **Personal Non-Commercial Research License 1.0 (PNCRL-1.0)** 开源：可自由阅读/修改/分享用于个人非商业研究，**严禁商用牟利**。详见 [LICENSE](LICENSE) 与 [docs/DISCLAIMER.md](docs/DISCLAIMER.md)。
