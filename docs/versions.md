# 已验证的软硬件版本与校验值

记录日期：2026-12-27（实测成功环境）

## 1. 车辆与车机

| 项目 | 值 / 说明 |
|---|---|
| 车辆 | Tesla，中国区（VIN `LRW3E7FJ1MC30****`，已脱敏） |
| 区域配置 | `VAPI_countryCode=CN`；`is-china-car`；`GUI_locale=zh_CN`；`GUI_vehicleCountryCode`/导航 CHN |
| 连通性配置 | `VAPI_connectivityPackage=Base`（非 Premium，枚举 0） |
| 驾驶辅助硬件 | `VAPI_driverAssist=TeslaAP3`（Autopilot HW3） |
| 车机平台 | **Intel ICE**（x86-64；hostname `ice`；构建路径 `/firmware/os/output/ice-mrb/...`；`whatami --cpu`=intel） |
| 车机固件 | `feature-2026.14.13-4-d87d2e2c46`（`product-release`，见 hermes 服务启动日志） |
| `hermes_fleet_streaming_version` | `1.2.0` |
| 工厂/交付状态 | `/sys/firmware/oem/eom = 1`（`is-fused=true` → `is-factory-gated` 为真）；`/var/etc/deliverystatus=1` |
| 安全模块 | 无 xpin LSM（旧 ICE 固件；不同于 MCU3/Ryzen 新固件的 xpin） |
| 根文件系统 | `/` squashfs（只读）；`/tmp` tmpfs（rw，可执行）；`/var/run` tmpfs；`/var` ext4（rw, **noexec**） |
| root 访问 | 反向 SSH 隧道 `ssh -i <key> -p 2200 root@127.0.0.1`（如 Tesla-USB-Root） |
| 哨兵模式 | 需开启，实测 `GUI_sentryModeState = Idle` 时可以工作 |

### 车机关键二进制 / 文件

| 文件 | 大小 | 原版 md5 | 补丁后 md5 |
|---|---|---|---|
| `/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0` | 76,298,064 | `d9ad2569ca554a0fb3befd9e6766e7bc` | `f34e65828128943ba8048f55c1dc6417` |
| `/usr/tesla/UI/bin/QtCarServer` | 24,376,872 | `f9b6946ca73120381e7a1de4a9771d72` | `73af1cc9eca7413e23550dc58079be25` |
| `/etc/sv/hermes-livestream/run` | — | `8a6b015e6bf1c9f6627519ef76f8c996` | `e3adaa14225b3e5143840b1beb08ce45` |

### 车机补丁偏移汇总（文件偏移 = 虚拟地址）

**libQtCarGUI.so.1.0.0**
| # | 函数/位置 | 偏移(hex) | 偏移(dec) | 原字节 | 新字节 |
|---|---|---|---|---|---|
| ① | `VehicleUtils::hasMobileDashcamViewer` CN 判断 | `0x38291a8` | 58888616 | `75 1e` | `eb 1e` |
| ② | `VehicleUtils::mobileDashcamViewerEnabled` 跳过 premium | `0x3829237` | 58888759 | `74 d7` | `90 90` |
| ③ | `WebcamSwitch::updateSwitch` 跳过 premium 清零 | `0x230d17f` | 36753791 | `74 b1` | `90 90` |

**QtCarServer**
| # | 函数/位置 | 偏移(hex) | 偏移(dec) | 原字节 | 新字节 |
|---|---|---|---|---|---|
| ① | `VehicleUtils::hasMobileDashcamViewer` CN 判断 | `0xc4a288` | 12886664 | `75 1e` | `eb 1e` |
| ② | `VehicleUtils::mobileDashcamViewerEnabled` CN 判断 | `0xc4a3ad` | 12886957 | `75 21` | `eb 21` |
| ③ | `VehicleUtils::mobileDashcamViewerEnabled` 入口 | `0xc4a370` | 12886896 | `55 48 8d 35 a8 9b` | `b8 01 00 00 00 c3` |
| ④ | `VehicleUtils::hasWebcamFeature` 入口 | `0xc56130` | 12935472 | `41 54 55 53 48 8d` | `b8 01 00 00 00 c3` |

**hermes-livestream run**：仅删除 `if /usr/bin/is-factory-gated 2> /dev/null; then / sv once hermes-livestream; exit 0; / fi` 块（及紧随空行），其余不变。

### 涉及的数据值 / 标志
- 持久配置：`FEATURE_CamViewerServiceEnabled=true`（`sdv` 写入）
- 运行时 DV：`GUI_mobileCameraAccessEnabled=true`、`GUI_mobileAccessEnabled=true`
- 哨兵标记文件：`/tmp/dashcam/remote_dashcam_enabled`
- 相关读取/上报字段：`CarServer.VehicleConfig.webcam_supported`、`CarServer.VehicleState.webcam_available`、`CarServer.ClosuresState.sentry_mode`

## 2. 手机与 App

| 项目 | 值 |
|---|---|
| 手机平台 | Android arm64-v8a（日志显示 MediaTek SoC） |
| Root / 框架 | 已 root（KernelSU + ZygiskNext + LSPosed；LSPosed 日志含 `zygisk_lsposed`/`zygisksu`） |
| LSPosed 模块 | `com.example.teslabundle`（本仓库 `phone/LSPosedTeslaBundleHook`），作用域 `com.teslamotors.tesla` |
| Tesla App 包名 | `com.teslamotors.tesla` |
| App 版本 | `4.63.5-4961`（versionName `4.63.5-4961`，versionCode `4961`；minSdk 28，targetSdk 36） |
| JS 引擎 | Hermes bytecode v96 |
| 原版 `assets/index.android.bundle` | 92,825,192 bytes，md5 `6f2e330383e0e6cd34b982fa64d8b51d` |
| 补丁后 `patched.bundle` | 92,825,192 bytes，md5 `a074622f031b1f8363f55eaa4da30e9f` |
| `patched.bundle` 放置路径 | `/sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle`（或 `/data/data/com.teslamotors.tesla/files/patched.bundle`） |

### App bundle 补丁偏移（Hermes v96）
| # | 函数/位置 | 偏移(hex) | 原字节 | 新字节 |
|---|---|---|---|---|
| ① | `getIsCNUser` 门控（在 `capableShowingWebcam` 内） | `0x03b8fc0b` | `0b 00 00`（`Not r0,r0`） | `6e 00 01`（`LoadConstUInt8 r0,1`） |
| ② | `shouldShowVehicleCameraRow`（函数 #115087，77 字节） | `0x03d7fa54` | `6c 03 01 37 42 f4 ...` | `78 00 5c 00`（`LoadConstTrue r0; Ret r0`）+ 73 字节 `00`(Unreachable) |

> 改完需重算 Hermes 文件末尾 20 字节：`sha1(file[:-20])`（`patch_bundle.sh` 已包含）。

## 3. 主机与工具链（本次分析使用）

| 项目 | 值 |
|---|---|
| 主机 | macOS（Darwin 21.6.0） |
| Python | 3.10.11 |
| Hermes 分析 | `hermes-dec` 0.1.8（`hbc-disassembler`；`hbctool` 不支持 v96） |
| DEX/Manifest 分析 | `androguard` 4.1.4 |
| 其它 | `objdump` / `nm`（GNU binutils 或系统自带）、Ghidra 12.2（可选）、`adb` 1.0.41 (37.0.1) |
