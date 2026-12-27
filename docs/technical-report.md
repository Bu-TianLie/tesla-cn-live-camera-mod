# 车机「手机远程查看实时摄像头」进度报告

更新时间：2026-12-26
目标：在车机 UI 打开「Mobile App Dashcam Viewer and Live Camera Access」（Sentry Mode Live Camera），并让 Tesla App 能远程查看实时画面。

---

## 1. 背景：涉及的开关与数据值

- UI 设置项（Controls → Safety）：`Mobile App Dashcam Viewer and Live Camera Access`
  - 控件：`WebCamSettings` / `WebcamSwitch`（`usr/tesla/UI/lib/libQtCarGUI.so.1.0.0`）
  - 底层开关：DataValue `GUI_mobileCameraAccessEnabled`（bool）
  - 读取：`lv GUI_mobileCameraAccessEnabled`；写入：`sdv GUI_mobileCameraAccessEnabled true`
- 实际推流侧：`hermes-livestream`（`/opt/hermes/hermes_livestream`）+ `dashcam-server`
  - 哨兵文件：`/tmp/dashcam/remote_dashcam_enabled`

---

## 2. 问题一：`sdv` 写入后约 1ms 被重置回 false

### 现象
```
/var/log/qtcar/current
05:50:56.093 GUI_mobileCameraAccessEnabled now 'true' (was 'false')
05:50:56.094 GUI_mobileCameraAccessEnabled now 'false' (was 'true')
05:50:56.094 /tmp/dashcam/remote_dashcam_enabled already removed
```

### 根因（反汇编 libQtCarGUI.so）
`DashCamManager::remoteFeaturesChanged()` 只有在
`VehicleUtils::mobileDashcamViewerEnabled()` 为真时才写 `remote_dashcam_enabled`，否则把 DV 重置并删哨兵。

判定链：
```
mobileDashcamViewerEnabled()
  = hasMobileDashcamViewer() && hasPremiumConnectivity()
    && GUI_mobileAccessEnabled && GUI_mobileCameraAccessEnabled

hasMobileDashcamViewer()
  = hasDashCam() && (VAPI_countryCode != "CN" /*0x434E*/)      // 对 CN 直接 return false

hasPremiumConnectivity()
  // VAPI_connectivityPackage: Base(0)=false, Premium(1)=true
  // 本车 = "Base" => false
```
此外 `WebcamSwitch::updateSwitch()` 在 `hasPremiumConnectivity()` 为 false 时也会禁用开关并把 DV 清零。

结论：本车是 **中国区(CN) + 非 Premium(Base)**，两处硬门控叠加。

### 解决（非持久化内存补丁，未改只读 rootfs）
对 `/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0` 打 3 个 2 字节补丁（文件偏移 == 虚拟地址）：

| 偏移 | 原字节 | 新字节 | 含义 |
|---|---|---|---|
| `0x38291a8` (dec 58888616) | `75 1e` | `eb 1e` | hasMobileDashcamViewer: jne→jmp，跳过 CN 排除 |
| `0x3829237` (dec 58888759) | `74 d7` | `90 90` | mobileDashcamViewerEnabled: 跳过 premium 判断 |
| `0x230d17f` (dec 36753791) | `74 b1` | `90 90` | WebcamSwitch::updateSwitch: 跳过无 premium 时清零 |

然后：
```bash
cp /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0 /tmp/libQtCarGUI.patched
chmod 0755 /tmp/libQtCarGUI.patched
printf '\xeb\x1e' | dd of=/tmp/libQtCarGUI.patched bs=1 seek=58888616 conv=notrunc
printf '\x90\x90' | dd of=/tmp/libQtCarGUI.patched bs=1 seek=58888759 conv=notrunc
printf '\x90\x90' | dd of=/tmp/libQtCarGUI.patched bs=1 seek=36753791 conv=notrunc
mount --bind /tmp/libQtCarGUI.patched /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0
/sbin/sv restart qtcar
```
- 原版 md5：`d9ad2569ca554a0fb3befd9e6766e7bc`
- 补丁后 md5：`f34e65828128943ba8048f55c1dc6417`

### 验证（已通过）
```
lv GUI_mobileCameraAccessEnabled -> "true"（5s 后仍 true）
/tmp/dashcam/remote_dashcam_enabled 已创建
qtcar 正常重启
```
车机上 UI 设置项已出现。

---

## 3. 问题二：车机显示了，但手机 App 仍无法查看

### 根因（本次新发现）
`hermes-livestream` 服务一直处于 **down** 状态（`sv status hermes-livestream` = `down ... normally up`）。

`/etc/sv/hermes-livestream/run` 中有门控：
```bash
if /usr/bin/is-factory-gated 2> /dev/null; then
    sv once hermes-livestream; exit 0;
fi
```
本机 `/sys/firmware/oem/eom = 1` → `is-fused=true` → `is-factory-gated` 返回真（本机是工厂模式/未烧 EOM fuse），于是 run 脚本直接退出，`hermes_livestream` 永远不启动。
（正常客户车 eom=0 且无 sentinel → 非 factory-gated → 服务会正常运行。）

`hermes-livestream` 负责接收云端推流指令，进程不在 → 手机端请求无法落地。

### 解决（同样非持久化）
1. 复制原 run 脚本并去掉上面那段 `if is-factory-gated ... fi`（只影响 hermes-livestream 这一个服务）。
   - 补丁后 md5：`e3adaa14225b3e5143840b1beb08ce45`
2. 绑定挂载并用 runit 启动：
```bash
mount --bind /tmp/hl_run.patched /etc/sv/hermes-livestream/run
/sbin/sv up hermes-livestream
```

### 验证（已通过）
- `sv status hermes-livestream` → `run`
- 进程：`minijail0 ... /opt/hermes/hermes_livestream`（用户 hermes-livestream）
- 日志 `/var/log/hermes-livestream/current`：
  - `PRODUCTION` / `CHINA`
  - `connected socket=/tmp/hermes.sock`
  - `socket_send_subscribe topic=live_can`
  - `whoami sender_id=vehicle_device.LRW3E7FJ1MC30****`
- `hermes-client` 正常连到 CN 云端（`api-prd.vn.cloud.tesla.cn`），并能 dispatch `live_can`。
- 当时尚未看到来自云端的推流命令日志（需要用户在 App 里重试触发）。

---

## 4. 车机当前状态（SSH 断开前的实际状态）

- 已挂载补丁库：`/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0` ← `/tmp/libQtCarGUI.patched`（md5 `f34e6582…`）
- 已挂载补丁 run 脚本：`/etc/sv/hermes-livestream/run` ← `/tmp/hl_run.patched`（md5 `e3adaa14…`）
- `hermes-livestream` = run（pid 1062 当时）
- `qtcar` = run（重启后正常）
- `GUI_mobileCameraAccessEnabled = "true"`，哨兵 `/tmp/dashcam/remote_dashcam_enabled` 存在
- 其它相关状态：`GUI_sentryModeState=Off`、`VAPI_connectivityPackage=Base`、`VAPI_countryCode=CN`、`GUI_mobileAccessEnabled=true`
- 都在 `/tmp`（tmpfs）上，**重启即失效**，rootfs 未改。

### SSH 断开前未完成的两步上传
- `/tmp/hl_run.orig`（原始 run 脚本）**尚未上传**
- `/tmp/enable_live_camera.sh`（一键脚本）**尚未上传**
- 本地已有：
  - 一键脚本：`~/Desktop/tesla/enable_live_camera.sh`
  - 原始 run 脚本：`~/Desktop/squashfs-root-a/etc/sv/hermes-livestream/run`

---

## 5. 重连后待办

1. 上传文件并验证：
```bash
cat ~/Desktop/squashfs-root-a/etc/sv/hermes-livestream/run \
  | ssh -i <key> -p 2200 root@127.0.0.1 'cat > /tmp/hl_run.orig'
cat ~/Desktop/tesla/enable_live_camera.sh \
  | ssh -i <key> -p 2200 root@127.0.0.1 'cat > /tmp/enable_live_camera.sh && chmod 0755 /tmp/enable_live_camera.sh'
/tmp/enable_live_camera.sh status
```
2. **在 Tesla App 里重试“查看实时摄像头”**，同时观察：
```bash
tail -f /var/log/hermes-livestream/current
tail -f /var/log/hermes-client/current
```
   - 若出现 `livestream_starting` / 收到 `live_can` 指令 / `livestream_command` 等，说明云端指令已到达，继续看后续错误。
   - 若完全没有指令到达 → 大概率是云端/App 侧（中国区策略、Premium Connectivity、账号/车辆能力上报）拦截。

3. 其他可能要排查的点（若指令到了但失败）：
   - `GUI_sentryModeState` 当前 Off：确认 App/车端是否需要先开 Sentry Mode。
   - `/etc/sv/webcam` 有 `down` 文件且默认 down（`/etc/sv/webcam/run` 里 `sv down summon-webcam`），确认推流时是否按需拉起。
   - `webrtc-comms` 服务是否参与该会话（目前一直 run）。
   - Premium Connectivity：`VAPI_connectivityPackage=Base`，App 端可能要求 Premium 或 WiFi。

---

## 6. 回滚步骤（撤销全部改动）

```bash
umount /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0
umount /etc/sv/hermes-livestream/run
/sbin/sv down hermes-livestream
/sbin/sv restart qtcar
```
（直接重启车机也会自动恢复，因为补丁只在 tmpfs，rootfs 未改。）

---

## 7. 关键命令与路径速查

- SSH：`ssh -i ~/Desktop/tesla/<ssh-key> -p 2200 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1`
- 数据值：`/usr/local/bin/lv <DV>`、`/usr/local/bin/sdv <DV> <val>`、`/usr/local/bin/ldvs`
- 服务：`/sbin/sv status|restart|up|down <name>`；UI=`qtcar`
- 日志：`/var/log/qtcar/current`、`/var/log/hermes-livestream/current`、`/var/log/hermes-client/current`、`/var/log/webrtc-comms/current`、`/var/log/dashcam-server/current`
- 只读 rootfs；可写：`/tmp`、`/var/run`（tmpfs），`/var` 是 noexec ext4

---

## 8. 补充（对照 bzmaii/mcu-mods）：本机固件 QtCarServer 补丁（远程录像回放 + 上报字段）

mcu-mods 针对 MCU3/Ryzen 固件 `2026.26.200.11` patch 的是 `QtCarServer`（上报侧），我们固件是 ICE/Intel `2026.14.13`，偏移不同。按同样方法在本机 `usr/tesla/UI/bin/QtCarServer` 上重新定位：

- 原版 md5：`f9b6946ca73120381e7a1de4a9771d72`
- 补丁后 md5：`b7c8bcb6e880d845706c6cdfbc3d9f3f`

对应函数：
- `VehicleUtils::hasMobileDashcamViewer()`  @ `0xc4a250`（CN 判断在 `0xc4a282`，`jne` 在 `0xc4a288`）
- `VehicleUtils::mobileDashcamViewerEnabled()` @ `0xc4a370`（入口；CN 判断在 `0xc4a3a7`，`jne` 在 `0xc4a3ad`）

3 处字节补丁（文件偏移 == 虚拟地址，已验证）：

| # | 位置 | 偏移(hex) | 偏移(dec) | 原字节 | 新字节 | 含义 |
|---|---|---|---|---|---|---|
| ① | hasMobileDashcamViewer CN | `0xc4a288` | 12886664 | `75 1e` | `eb 1e` | jne→jmp，跳过 CN 排除 |
| ② | mobileDashcamViewerEnabled CN | `0xc4a3ad` | 12886957 | `75 21` | `eb 21` | jne→jmp，跳过 CN 排除 |
| ③ | mobileDashcamViewerEnabled 入口 | `0xc4a370` | 12886896 | `55 48 8d 35 a8 9b` | `b8 01 00 00 00 c3` | `mov eax,1; ret`，无条件 true |

> ③ 已一劳永逸返回 true，②在逻辑上冗余（mcu-mods 也一并保留）。①仍需要，因为它决定 `mobile_dashcam_viewer_version = 1`（支持标志）。

使用脚本：`~/Desktop/tesla/enable_remote_dashcam.sh`
步骤：可选关 xpin → cp 到 /tmp 并 dd 补丁 → 校验 md5 → `sv stop qtcar-carserver` → `mount --bind` → `sv start` → 建 `/tmp/dashcam/remote_dashcam_enabled` → `sdv FEATURE_CamViewerServiceEnabled true`（本机无 `GUI_CamViewerServiceEnabled` 字符串，尝试设置但忽略失败）。

回滚：
```sh
umount /usr/tesla/UI/bin/QtCarServer
rm -f /tmp/QtCarServer.patched
[ -e /sys/kernel/security/xpin/enforce ] && echo 1 > /sys/kernel/security/xpin/enforce
/sbin/sv stop qtcar-carserver; /sbin/sv start qtcar-carserver
/usr/local/bin/sdv FEATURE_CamViewerServiceEnabled false
```

注意：
- 重连后先核对车上 `/usr/tesla/UI/bin/QtCarServer` 的 md5 是否等于 `f9b6946c…`，不一致则说明固件不同，需重定位。
- 这套是给「远程哨兵录像回放 / App 行车记录仪查看器」用的（让 QtCarServer 向 Cloud 上报 `mobile_dashcam_viewer_version/enabled`）。
- **实时画面（Live Camera）另有 App 端门控**（mcu-mods 反编译结论）：`capableShowingWebcam = !getIsCNUser && canShowWebcam`，`getIsCNUser = auth.isCNUser===true`。只改车机无法让 CN App 显示实时画面，需改 App 绕过 `isCNUser` 或换非 CN 账号。

---

## 9. App 端静态分析（Android 4.63.5，Hermes v96）

- 产物：`~/Downloads/tesla_app_android_4635_arm64/assets/index.android.bundle`
  - 大小 92,825,192，md5 `6f2e330383e0e6cd34b982fa64d8b51d`
- 工具：`pip install hermes-dec`（`hbc-disassembler`，支持 v96；hbctool 不支持 v96）。反汇编输出 `/tmp/tesla.hasm`（814MB）。

### 定位结果
- `getIsCNUser`  Function #32936 @ bytecode `0x0324b3c6` (23B)：
  ```
  return state.auth.isCNUser === true
  ```
- `capableShowingWebcam` Function #101811 @ `0x03b8fbe4` (101B)：
  ```
  !getIsCNUser(state) && canShowWebcam(getSelectedVehicle(state))
  ```
  关键指令：
  ```
  0x27: Not  r0, r0        (bytes 0b 00 00)
  0x2a: JmpFalse r0 -> 0x63 (bytes 92 39 00)   ; 若 isCNUser 为 true 直接返回 false
  ```
- `canShowWebcam` Function #32282 @ `0x0322517b` (216B)：车辆状态/配置判断（SoftwareUpdate 非 INSTALLING 等），无 CN 判断。
- `canShowWebcamForSentryNotification` #101810 @ `0x03b8fba6`：无 CN 判断。
- `getIsCNUser` 还被 3 个 API 实例方法 `isCNUser()`（#52882/#64571/#66264）调用，用于 `getBaseURL/headers` 等 CN 区路由 —— **不要全局改 getIsCNUser**，否则可能把 API 切到非 CN 域名。

### 推荐的最小补丁（只绕过实时画面 UI 门控）
在 `capableShowingWebcam` 里把 `Not` 改成真值，保留 `state.auth.isCNUser` 与 `isCNUser()` API 逻辑不变：
- 文件偏移 `0x03b8fc0b`（= `0x03b8fbe4 + 0x27`）
- 原 3 字节：`0b 00 00`（`Not r0,r0`）
- 改 3 字节：`6e 00 01`（`LoadConstUInt8 r0,1`，恒真，后续 `JmpFalse` 不跳）
- 原地等长修改，所有偏移不变，无需 Hermes 重组；补丁后 bundle md5 预览 `79337b92abee8ece870e7167ab923884`
- 备选（不推荐）：直接改 `getIsCNUser` 返回 false —— 会连带影响 3 个 `isCNUser()` API 方法（CN 区 baseURL/headers 逻辑）。

### 尚未做的后续（非静态）
- 重打包 APK + 重签名 + 卸载原 App 重装（会掉登录）。
- 云端/信令是否放行仍是未知数：需在 `openLiveCameraScreen(#101815)` / livekit token 请求路径进一步确认 CN 后端是否提供并发 token。
- 车机侧仍需前面第 8 节 (QtCarServer) / 第 2、3 节 (libQtCarGUI + hermes-livestream) 的改动同时到位。

### 9.1 完整性校验 & LSPosed 可行性排查（Android 4.63.5-4961）

- 包名 `com.teslamotors.tesla`，主类 `com.tesla.TeslaV4.MainApplication`；12 个 dex + 41 个 arm64 so。
- **RN bundle 加载方式**：默认从 APK assets 加载。
  - `com.facebook.react.n0`(ReactNativeHost).`getJSBundleFile()` 返回 null、`getBundleAssetName()` 返回 `"index.android.bundle"`。
  - `MainApplication$g` extends `com.facebook.react.defaults.d`(DefaultReactNativeHost)，未覆写上述两方法。
  - 新架构 `defaults.d.toReactHost` / 旧架构 `n0.getBaseReactInstanceManagerBuilder` / Expo `ExpoReactHostFactory$ExpoReactHostDelegate.getJsBundleLoader` 都会调用 `getJSBundleFile()/getBundleAssetName()`。
  - `com.facebook.react.bridge.JSBundleLoader` 静态方法：`createAssetLoader(Context,String,boolean)`、`createFileLoader(String)`、`createFileLoader(String,String,boolean)`。
  - **LSPosed hook 候选**：① hook `com.facebook.react.n0.getJSBundleFile()` 返回外部补丁 bundle 路径（触发 file loader）；② hook `JSBundleLoader.createAssetLoader` 返回 `createFileLoader(patchedPath)`。不用改签名/卸载。
- **Play Integrity**：`com.tesla.oapi.auth.TeslaRemoteAuthDataSource.getIntegrityHeaders(String)`（被 `com.tesla.oapi.auth.Auth.initialize/getToken` 走）：
  - 成功 → 附加请求头 `X-Play-Integrity`
  - Failure → 日志 "Play Integrity failed ... proceeding without attestation"，返回 null，**继续发请求**
  - AttestationDisabled → "Attestation disabled, proceeding without attestation"，返回 null
  - 限流：60s 内最多 3 次。`IntegrityProviderImpl` 有 enable/disableAttestation。
  - 第三方也有 Play Integrity：Persona SDK、Stripe FinancialConnections。
- **root/xposed/反篡改归属**（均为第三方 SDK，不是 Tesla 自研全局检测）：
  - `com.baidu.mshield` + `libtiny_magic.so`（百度 SDK）
  - `com.fourthline.core.internal.security.NativeSecurityChecker` + `libfourthline-security.so`（Fourthline KYC，含 frida/edxposed 字符串）
  - `libentryexpro.so` = 银联 UnionPay（`GET_SIGNATURES` 来自它）
  - `libpsoservice.so` = Unreal；`libnoise.so` = Paramsem
- 未发现 Tesla 自身的 APK 签名自检 / Hermes bundle 哈希自检（dex/native 字符串层面）；generic 的 `verifySignature` 等未归到 `com.tesla`。
- 结论：重签名主要风险在登录/鉴权路径的 Play Integrity 与上述第三方 SDK；走 LSPosed 换 bundle 方案可保留原签名，风险更低（但需 root）。

---

## 10. 重连后测试结果（2026-12-26 19:08~19:11）

车机未重启，之前挂载与状态都还在。补传了 `/tmp/hl_run.orig`、`/tmp/enable_live_camera.sh`、`/tmp/enable_remote_dashcam.sh`，并运行了 `enable_remote_dashcam.sh`（QtCarServer 补丁）：
- QtCarServer md5 = `b7c8bcb6e880d845706c6cdfbc3d9f3f`（已 bind-mount，`qtcar-carserver` 运行）
- `FEATURE_CamViewerServiceEnabled=true`；本机无 `GUI_CamViewerServiceEnabled`
- `hermes-livestream` run，`GUI_mobileCameraAccessEnabled=true`，`/tmp/dashcam/remote_dashcam_enabled` 存在

### 远程哨兵录像回放（dashcam viewer）→ 已打通
App（uid `99875e2d…` / `9352b525…`）发起 WebRTC 会话并通过 hermes 下发指令，日志证据：
- `webrtc-comms`：`received offer` → `answer` → `peer connection state=2` → `adding data channel: "ordered"` → `data channel state=1` → `PCRelay::Start/DoRead`，数据通道发送 `tx=3.84KB/s`
- `dashcam-server`：
  - `Incoming Message: (11): list_events`
  - `metadata:SentryClips/2026-12-26_14-20-54,SavedClips/2026-12-24_13-12-08`
  - `play_event:SavedClips/2026-12-24_13-12-08:0:7895:front:700000` → 转码 `/mnt/usb/TeslaCam/.../2026-12-24_13-11-58-front.mp4` → `Took 4463ms ... 166 frames ... 638319 bytes (3845 bytes/frame)` → `At end of video event`
  - `play_event:...:left_repeater:700000` → 40 frames → `At end of video event`
- 结论：**回放链路（App 列表+播放+WebRTC 数据通道）已可用**。

### 实时摄像头（Live Camera）→ 尚未触发
- `WEBCAM_webcamSessionActive=false`，`webcam` 服务仍 down（默认带 down 文件，按需拉起），`WEBCAM_dataMeterBytes=40317`
- 上述 WebRTC 会话 SDP 只有 `m=application`（数据通道），是回放/控制用途，没有 `m=video`
- 原因：App 端 `capableShowingWebcam` 的 `isCNUser` 门控（见 §9），需装 LSPosed 模块（`~/Desktop/tesla/LSPosedTeslaBundleHook`，待构建安装）后再测试实时画面

### 已知无害噪声
- `webrtc-comms` 反复 `(network.cc:1075): Socket creation failed : [0x0000000D] Permission denied`（kafel 默认 `ERRNO_LOG(13)` 拒绝某些 socket；不影响已建立的 WebRTC 会话/回放）
- TURN `CreatePermission 403`（对端 loopback candidate 127.0.0.1 的请求被 TURN 拒，正常）
- `hermes-livestream` 的 `livestream_wrong_command_type error=0`：是 hermes-client 也标 `unsupported_message_received` 的 `mothership-pek.responses` 背景噪声，不是推流指令

## 11. 实时画面：车端还缺 webcam 能力上报（已补）

App 端 `isWebcamSupported(vehicleConfig) = vehicleConfig.getWebcamSupported()===true`、
`isWebcamAvailable(x) = x.getWebcamAvailable()===true`（JS 函数 #32277/#32281），
`canShowWebcam` 依赖这两个字段。

车端上报点（QtCarServer）：
- `CarAPIImpl::vehicle_config()` 调 `VehicleUtils::hasWebcamFeature()` → `VehicleConfig.webcam_supported`（以及 webcam_supports_selfie/interior_only）
- `CarAPIImpl::vehicle_state()` 调 `VehicleUtils::webcamEnabled()` → `VehicleState.webcam_available`
- `webcamEnabled() = GUI_mobileAccessEnabled && hasWebcamFeature() && GUI_mobileCameraAccessEnabled`
- 原 `hasWebcamFeature()` 在 CN/Premium 下为 false → App 看不到实时摄像头入口

新增第 4 个补丁（QtCarServer）：
| # | 位置 | 偏移 | 原字节 | 新字节 |
|---|---|---|---|---|
| ④ | `VehicleUtils::hasWebcamFeature()` 入口 | `0xc56130` (12935472) | `41 54 55 53 48 8d` | `b8 01 00 00 00 c3` (mov eax,1; ret) |

- 新补丁后 QtCarServer md5：`73af1cc9eca7413e23550dc58079be25`（已应用到车机）
- 需要 App 端 LSPosed bundle 补丁（绕过 isCNUser）+ 车端本补丁同时到位，App 才会显示实时摄像头入口
- 真正开流时 `WebcamManager::checkWebcamAllowed()` 还会检查档位/显示状态/Sentry/data limit 等（日志会打印 `Sending webcam <reason>`），按需再处理

## 12. 强制显示「摄像头」行（App 端第二个 bundle 补丁）

App 的实时摄像头入口是车辆菜单里的一个行（`VehicleCameraRow`，由 `VehicleCTARow`/`renderVehicleMenuItem` 渲染），
显示条件由 `shouldShowVehicleCameraRow`(#115087) 决定：
`(interiorOnly? selfie支持:是) && canUseCamera && phoneKeyAuthorized && (SentryMode开启 || (支持SentryCamWithDogMode && DogMode))`
其中 `canUseCamera = !isCNUser && canShowWebcam(vehicle) && isWebcamAvailable(vehicleState)`。

为了不受 phoneKeyAuthorized / canShowWebcam / sentry 上报等条件影响，直接在 bundle 里把 `shouldShowVehicleCameraRow` 置真：
- `shouldShowVehicleCameraRow` (#115087) @ 文件偏移 `0x03d7fa54`（77 字节）
- 原开头字节 `6c 03 01 37 42 f4 ...` → 改为 `78 00 5c 00` (`LoadConstTrue r0; Ret r0`) + 73 字节 `00`(Unreachable)
- 该函数是 createSelector 结果函数，提前返回 true 即可。

组合补丁（isCNUser + shouldShowVehicleCameraRow）后 bundle md5：`a615617beaa5679ba16026fa507b8c7f`
（仅 isCNUser 补丁版 md5 `79337b92abee8ece870e7167ab923884`）。
`patch_bundle.sh` 已更新为包含两个补丁。
通过 Mac HTTP 服务（<LAN-IP>:8000/patched.bundle）供手机下载覆盖 `/sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle`。
- 注：Hermes 文件末尾 20 字节是 sha1(file[:-20])；改字节后需重算，否则 hermes-dec 等校验工具报错（运行时不一定校验，但已一并修正）。最终组合补丁 bundle md5：`a074622f031b1f8363f55eaa4da30e9f`。`patch_bundle.sh` 已包含该步骤。

---

## 13. ✅ 最终结果（2026-12-27 实测成功）

用户实测：**手机端可以看到实时摄像头了**（同时行车记录仪回放正常）。

整套改动汇总：
A. 车机 `libQtCarGUI.so.1.0.0`（bind-mount 补丁，md5 `f34e6582…`）
   - ① hasMobileDashcamViewer CN 检查 jne→jmp @0x38291a8
   - ② mobileDashcamViewerEnabled 跳过 premium @0x3829237
   - ③ WebcamSwitch::updateSwitch 跳过 premium @0x230d17f
B. 车机 `hermes-livestream` run 脚本去掉 `is-factory-gated` 分支（bind-mount `run` @ `/tmp/hl_run.patched`）并 `sv up`
C. 车机 `QtCarServer`（bind-mount 补丁，md5 `73af1cc9…`）
   - ① hasMobileDashcamViewer CN jne→jmp @0xc4a288
   - ② mobileDashcamViewerEnabled CN jne→jmp @0xc4a3ad
   - ③ mobileDashcamViewerEnabled 入口 mov eax,1;ret @0xc4a370
   - ④ hasWebcamFeature 入口 mov eax,1;ret @0xc56130（上报 webcam_supported/webcam_available=true）
D. 车机状态：`FEATURE_CamViewerServiceEnabled=true`（持久）；`GUI_mobileCameraAccessEnabled=true`；`/tmp/dashcam/remote_dashcam_enabled`；哨兵开启（GUI_sentryModeState=Idle）
E. 手机 App 端（Android 4.63.5-4961，LSPosed 模块 `com.example.teslabundle` 把 JSBundleLoader.createAssetLoader 重定向到 App 私有目录 `patched.bundle`）：
   - 补丁 ① `capableShowingWebcam` 的 isCNUser 门控：@0x03b8fc0b `0b 00 00`→`6e 00 01`
   - 补丁 ② `shouldShowVehicleCameraRow` 恒 true：@0x03d7fa54 77 字节 → `78 00 5c 00` + Unreachable 填充
   - 末尾 20 字节 Hermes SHA1 重算；最终 patched.bundle md5 `a074622f031b1f8363f55eaa4da30e9f`
   - `patched.bundle` 放在 `/sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle`
F. 注意：车端补丁都在 tmpfs，重启即失效（可用 `/tmp/enable_live_camera.sh` + `/tmp/enable_remote_dashcam.sh` 重新应用）；App 升级后 bundle 偏移需重定位。SSH 反向隧道（127.0.0.1:2200）在收尾时已断开。
