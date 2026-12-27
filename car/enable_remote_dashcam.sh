#!/bin/sh
# 车机侧第二步：QtCarServer 补丁（远程行车记录仪回放 + webcam 能力上报）
# 仅限个人研究，禁止商用；与 Tesla, Inc. 无关。详见仓库根目录 LICENSE / docs/DISCLAIMER.md
#
# 目标版本：Intel ICE 固件 feature-2026.14.13-4-d87d2e2c46
# 原版 /usr/tesla/UI/bin/QtCarServer md5: f9b6946ca73120381e7a1de4a9771d72
# 补丁后                                  md5: 73af1cc9eca7413e23550dc58079be25
# 用法（车机 root）： sh enable_remote_dashcam.sh

set -e

PATCHED=/tmp/QtCarServer.patched
ORIG_MD5=f9b6946ca73120381e7a1de4a9771d72
PATCHED_MD5=73af1cc9eca7413e23550dc58079be25

# [0] 若存在 xpin（新固件/其它型号可能有），先关闭以允许 bind-mount 覆盖可执行文件
[ -e /sys/kernel/security/xpin/enforce ] && { echo 0 > /sys/kernel/security/xpin/enforce; echo "xpin disabled"; } || true

# 若已挂载旧补丁，先停服务再卸载以便从原版复制（否则 umount busy）
/sbin/sv stop qtcar-carserver 2>/dev/null || true
sleep 1
grep -q " /usr/tesla/UI/bin/QtCarServer " /proc/mounts && umount /usr/tesla/UI/bin/QtCarServer || true

# [1] 复制并 patch（文件偏移 = 虚拟地址，已验证）
cp /usr/tesla/UI/bin/QtCarServer "$PATCHED"
chmod 755 "$PATCHED"
# ① hasMobileDashcamViewer CN 判断 jne->jmp        @0xc4a288 (dec 12886664)
printf '\xeb\x1e' | dd of="$PATCHED" bs=1 seek=12886664 conv=notrunc 2>/dev/null
# ② mobileDashcamViewerEnabled CN 判断 jne->jmp    @0xc4a3ad (dec 12886957)
printf '\xeb\x21' | dd of="$PATCHED" bs=1 seek=12886957 conv=notrunc 2>/dev/null
# ③ mobileDashcamViewerEnabled 入口 mov eax,1; ret @0xc4a370 (dec 12886896)
printf '\xb8\x01\x00\x00\x00\xc3' | dd of="$PATCHED" bs=1 seek=12886896 conv=notrunc 2>/dev/null
# ④ hasWebcamFeature 入口 mov eax,1; ret           @0xc56130 (dec 12935472)
#    -> 上报 VehicleConfig.webcam_supported / VehicleState.webcam_available = true
printf '\xb8\x01\x00\x00\x00\xc3' | dd of="$PATCHED" bs=1 seek=12935472 conv=notrunc 2>/dev/null

got=$(md5sum "$PATCHED" | awk '{print $1}')
if [ "$got" != "$PATCHED_MD5" ]; then
    echo "ERROR: patched QtCarServer md5=$got (期望 $PATCHED_MD5；原版应为 $ORIG_MD5，固件版本不同需重定位偏移)" >&2
    exit 1
fi

# [2] bind-mount -> 启动
mount --bind "$PATCHED" /usr/tesla/UI/bin/QtCarServer
/sbin/sv start qtcar-carserver
sleep 10

# [3] 远程录像标志文件 + 配置开关（Debug 服务启动可能有延迟，带重试）
mkdir -p /tmp/dashcam
printf '\n' > /tmp/dashcam/remote_dashcam_enabled
chown tesla:tesla /tmp/dashcam/remote_dashcam_enabled
chmod 770 /tmp/dashcam/remote_dashcam_enabled
for i in 1 2 3 4 5 6 7 8 9 10; do
    /usr/local/bin/sdv FEATURE_CamViewerServiceEnabled true >/dev/null 2>&1 && break
    sleep 2
done
/usr/local/bin/sdv GUI_CamViewerServiceEnabled true >/dev/null 2>&1 || true

echo "done. FEATURE_CamViewerServiceEnabled=$(/usr/local/bin/lv FEATURE_CamViewerServiceEnabled 2>&1)"
