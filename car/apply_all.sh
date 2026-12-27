#!/bin/sh
# 车机重启后「一键恢复」脚本：把本仓库全部车机侧改动一次性重新应用（tmpfs，重启即失效）
# 仅限个人研究，禁止商用；与 Tesla, Inc. 无关。详见仓库根目录 LICENSE / docs/DISCLAIMER.md
#
# 用法（在车机上以 root 运行）：
#   sh apply_all.sh
# 典型流程：
#   1) 通过你自有的 root 通道（例如 Tesla-USB-Root 反向隧道）把本目录传到车机 /tmp 或持久可写位置
#   2) sh /tmp/.../car/apply_all.sh
#   3) 在车机/App 打开哨兵模式（Sentry Mode），随后强停并重开 Tesla App
#
# 说明：脚本会校验原版二进制 md5，与已知固件 2026.14.13 (ICE) 不一致时会报错中止，避免打错偏移。

set -u
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: 需要以 root 在车机上运行" >&2; exit 1
fi

echo "==== [1/2] libQtCarGUI.so + hermes-livestream ===="
bash "$DIR/enable_live_camera.sh" apply

echo
echo "==== [2/2] QtCarServer (remote dashcam + webcam capability) ===="
sh "$DIR/enable_remote_dashcam.sh"

echo
echo "==== re-assert data values ===="
# 重启 carserver 后 Debug 服务可能尚未就绪，带重试
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    /usr/local/bin/sdv GUI_mobileCameraAccessEnabled true >/dev/null 2>&1 || true
    sleep 1
    [ "$(/usr/local/bin/lv GUI_mobileCameraAccessEnabled 2>/dev/null)" = '"true"' ] && break
done
/usr/local/bin/sdv FEATURE_CamViewerServiceEnabled true >/dev/null 2>&1 || true

echo
echo "==== status ===="
bash "$DIR/enable_live_camera.sh" status

echo
echo "== REMINDERS =="
echo "1) 必须开启哨兵模式 (车机: 控制 > 安全 > 哨兵模式)，否则 App 不显示实时摄像头入口"
echo "2) 手机端需安装 LSPosed 模块 phone/LSPosedTeslaBundleHook，并用 patch_bundle.sh 生成"
echo "   patched.bundle 放到 /sdcard/Android/data/com.teslamotors.tesla/files/patched.bundle"
echo "3) 然后强行停止并重开 Tesla App"
