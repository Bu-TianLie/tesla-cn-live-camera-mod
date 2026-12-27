#!/bin/sh
# 撤销车机上本仓库应用的所有改动（umount bind 补丁、停止补丁服务、清哨兵、恢复 DV）
# 仅限个人研究，禁止商用；与 Tesla, Inc. 无关。

set -u
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: 需要以 root 在车机上运行" >&2; exit 1
fi

echo "[1] QtCarServer"
/sbin/sv stop qtcar-carserver 2>/dev/null || true
sleep 1
umount /usr/tesla/UI/bin/QtCarServer 2>/dev/null && echo "  unmounted QtCarServer" || true
/sbin/sv start qtcar-carserver

echo "[2] hermes-livestream"
/sbin/sv down hermes-livestream 2>/dev/null || true
umount /etc/sv/hermes-livestream/run 2>/dev/null && echo "  unmounted hermes-livestream run" || true

echo "[3] libQtCarGUI"
/sbin/sv stop qtcar 2>/dev/null || true
sleep 1
umount /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0 2>/dev/null && echo "  unmounted libQtCarGUI" || true
/sbin/sv start qtcar

echo "[4] data values / sentinel"
/usr/local/bin/sdv GUI_mobileCameraAccessEnabled false >/dev/null 2>&1 || true
/usr/local/bin/sdv FEATURE_CamViewerServiceEnabled false >/dev/null 2>&1 || true
rm -f /tmp/dashcam/remote_dashcam_enabled

echo "reverted. (手机端请停用 LSPosed 模块或删除 patched.bundle 并强停 Tesla App)"
