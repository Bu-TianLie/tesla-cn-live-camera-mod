# LSPosedTeslaBundleHook

最小 LSPosed 模块：让 Tesla Android App 从外部补丁文件加载 React Native JS bundle，
从而绕过 App 端 `capableShowingWebcam` 里的 `isCNUser` 门控。**不改 APK、不重签名、不卸载原 App**。

- 目标包名：`com.teslamotors.tesla`（针对 4.63.5 / 4.63.5-4961 分析与测试）
- Hook 点：`com.facebook.react.bridge.JSBundleLoader.createAssetLoader(Context, String, boolean)`
  - 如果 App 私有目录存在 `patched.bundle`，改用 `JSBundleLoader.createFileLoader(path)` 加载；
  - 否则回退原 `createAssetLoader(...)`。
- 按 `README` 流程打包后，原版 bundle（md5 `6f2e330383e0e6cd34b982fa64d8b51d`）打 3 字节补丁得到 `patched.bundle`
  （md5 `79337b92abee8ece870e7167ab923884`）。

## 目录结构

```
settings.gradle / build.gradle / gradle.properties
app/build.gradle
app/src/main/AndroidManifest.xml          # xposedmodule / xposedscope 元数据
app/src/main/assets/xposed_init           # com.example.teslabundle.Hook
app/src/main/java/com/example/teslabundle/Hook.java
app/src/main/res/values/{strings,arrays}.xml
patch_bundle.sh                           # 生成 patched.bundle
```

## 环境要求

- 已 root + 安装 LSPosed 的 Android 手机（Android 10+ 均可，本 App minSdk 28）
- Android Studio（或 Android SDK + Gradle），JDK 17
- `adb`（本机已有）

## 1) 构建模块

用 Android Studio 打开本目录直接 Build APK；或命令行：

```bash
cd LSPosedTeslaBundleHook
./gradlew assembleDebug      # 需要本机有 Android SDK；产物 app/build/outputs/apk/debug/app-debug.apk
```

> 首次构建会自动下载 AGP 8.1.4 和 Xposed API（`https://api.xposed.info/`）。

## 2) 生成 patched.bundle

```bash
cd LSPosedTeslaBundleHook
chmod +x patch_bundle.sh
./patch_bundle.sh \
  ~/Downloads/tesla_app_android_4635_arm64/assets/index.android.bundle \
  patched.bundle
# 应输出 md5: 79337b92abee8ece870e7167ab923884
```

补丁内容（等长 3 字节，无偏移变化）：
- 偏移 `0x03b8fc0b`：`0b 00 00`（`Not r0,r0`）→ `6e 00 01`（`LoadConstUInt8 r0,1`）

## 3) 安装模块并部署补丁文件

```bash
# 安装模块
adb install -r app/build/outputs/apk/debug/app-debug.apk

# 方式 A：放到 App 外部私有目录（一般无需 root 拷贝）
adb shell mkdir -p /sdcard/Android/data/com.teslamotors.tesla/files
adb push patched.bundle /sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle

# 方式 B：放到 App 内部私有目录（若方式 A 被 Scoped Storage 拒绝）
adb push patched.bundle /data/local/tmp/patched.bundle
adb shell su -c 'D=/data/data/com.teslamotors.tesla/files; mkdir -p $D; cp /data/local/tmp/patched.bundle $D/patched.bundle; chown $(stat -c %u /data/data/com.teslamotors.tesla):$(stat -c %g /data/data/com.teslamotors.tesla) $D/patched.bundle; chmod 600 $D/patched.bundle'
```

模块会先查内部 `getFilesDir()/patched.bundle`，再查 `getExternalFilesDir(null)/patched.bundle`。

在 **LSPosed 管理器** 中：
1. 启用模块 `Tesla Bundle Hook`；
2. 作用域勾选 **Tesla** (`com.teslamotors.tesla`)；
3. 强行停止 Tesla App 后重新打开。

## 4) 验证

```bash
adb logcat -s TeslaBundleHook
```

应看到（进程为 com.teslamotors.tesla 时）：

```
TeslaBundleHook: loaded in com.teslamotors.tesla process=com.teslamotors.tesla
TeslaBundleHook: found com.facebook.react.bridge.JSBundleLoader
TeslaBundleHook: redirect asset 'index.android.bundle' -> /data/user/0/com.teslamotors.tesla/files/patched.bundle (92825192 bytes)
```

随后 App 的 `capableShowingWebcam` 不再受 `isCNUser` 影响。注意：真正能看到实时画面还需要车机侧改动到位（QtCarServer/QtCarGUI/hermes-livestream）以及云端/local 信令放行。

## 回滚

- 删除 `patched.bundle`（两种位置都删），或
- LSPosed 里停用本模块并强行停止 Tesla App，或
- 卸载模块。

## 排错

- 没看到 `TeslaBundleHook` 日志：检查 LSPosed 作用域是否勾选、是否重启过 App、模块是否启用；
- 有日志但仍走原逻辑：确认 `patched.bundle` 路径/权限（App uid 可读），并确认 App 版本仍是 4.63.5-4961；
- 若未来版本 RN 不再调用 `createAssetLoader`：可改为 hook `com.facebook.react.bridge.JSBundleLoader.createFileLoader` 或（混淆后的）
  `com.facebook.react.n0.getJSBundleFile()` 返回补丁路径；用 jadx/androguard 在本版本 dex 里重新确认类名与方法签名；
- 若 App 更新后 bundle 变化，补丁偏移需重新定位（见项目根文档 `live_camera_progress.md` 第 9 节）。
