#!/bin/bash
# 车机侧第一步：libQtCarGUI 补丁（绕过 CN + Premium 门控）+ 绕过 hermes-livestream 的 factory 门控
# 仅限个人研究，禁止商用；与 Tesla, Inc. 无关。详见仓库根目录 LICENSE / docs/DISCLAIMER.md
#
# 运行环境：车机 root shell（Intel ICE 固件 2026.14.13 / feature-2026.14.13-4-d87d2e2c46）
# 所有改动均在 /tmp (tmpfs)，不改只读 rootfs；重启即失效，重启后重新执行 car/apply_all.sh 即可。
#
# 用法： bash enable_live_camera.sh apply | revert | status

set -u

LIB=/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0
PATCHED=/tmp/libQtCarGUI.patched
LIB_MD5_ORIG=d9ad2569ca554a0fb3befd9e6766e7bc
LIB_MD5_PATCHED=f34e65828128943ba8048f55c1dc6417

RUN=/etc/sv/hermes-livestream/run
RUN_ORIG=/tmp/hl_run.orig
RUN_PATCHED=/tmp/hl_run.patched
RUN_MD5_ORIG=8a6b015e6bf1c9f6627519ef76f8c996
RUN_MD5_PATCHED=e3adaa14225b3e5143840b1beb08ce45

DV=GUI_mobileCameraAccessEnabled
SVD=/usr/local/bin/sdv
LV=/usr/local/bin/lv

md5_of() { md5sum "$1" 2>/dev/null | awk '{print $1}'; }

apply() {
    # ---------- 1) libQtCarGUI.so 补丁 + bind-mount ----------
    if [ "$(md5_of "$PATCHED")" != "$LIB_MD5_PATCHED" ]; then
        cur=$(md5_of "$LIB")
        cp "$LIB" "$PATCHED" || exit 1
        chmod 0755 "$PATCHED"
        if [ "$cur" = "$LIB_MD5_ORIG" ]; then
            # ① 0x38291a8 hasMobileDashcamViewer: CN 判断 jne -> jmp
            printf '\xeb\x1e' | dd of="$PATCHED" bs=1 seek=58888616 conv=notrunc 2>/dev/null
            # ② 0x3829237 mobileDashcamViewerEnabled: 跳过 premium 判断
            printf '\x90\x90' | dd of="$PATCHED" bs=1 seek=58888759 conv=notrunc 2>/dev/null
            # ③ 0x230d17f WebcamSwitch::updateSwitch: 跳过无 premium 时的禁用/清零
            printf '\x90\x90' | dd of="$PATCHED" bs=1 seek=36753791 conv=notrunc 2>/dev/null
        elif [ "$cur" != "$LIB_MD5_PATCHED" ]; then
            echo "ERROR: $LIB md5=$cur 与已知版本不符 (期望 $LIB_MD5_ORIG 或 $LIB_MD5_PATCHED)" >&2
            exit 1
        fi
    fi
    if [ "$(md5_of "$PATCHED")" != "$LIB_MD5_PATCHED" ]; then
        echo "ERROR: patched lib md5 mismatch: $(md5_of "$PATCHED")" >&2; exit 1
    fi
    if ! grep -q " $LIB " /proc/mounts; then
        mount --bind "$PATCHED" "$LIB" || exit 1
    fi

    # ---------- 2) hermes-livestream run 脚本去掉 is-factory-gated 分支 ----------
    if ! grep -q " $RUN " /proc/mounts; then
        if [ ! -f "$RUN_ORIG" ]; then
            cp "$RUN" "$RUN_ORIG" || exit 1
        fi
        if [ "$(md5_of "$RUN_ORIG")" != "$RUN_MD5_ORIG" ]; then
            echo "WARN: $RUN_ORIG md5=$(md5_of "$RUN_ORIG") != $RUN_MD5_ORIG (固件可能不同)" >&2
        fi
        awk '
            BEGIN{st=0}
            /^if \/usr\/bin\/is-factory-gated/ {st=1; next}
            st==1 && /^fi$/ {st=2; next}
            st==1 {next}
            st==2 && /^[[:space:]]*$/ {st=0; next}
            st==2 {st=0}
            {print}
        ' "$RUN_ORIG" > "$RUN_PATCHED"
        chmod 0755 "$RUN_PATCHED"
        if [ "$(md5_of "$RUN_PATCHED")" != "$RUN_MD5_PATCHED" ]; then
            echo "WARN: $RUN_PATCHED md5=$(md5_of "$RUN_PATCHED") != $RUN_MD5_PATCHED (内容可能有差异，但功能通常正常)" >&2
        fi
        mount --bind "$RUN_PATCHED" "$RUN" || exit 1
    fi

    # ---------- 3) 拉起 hermes-livestream、重启 UI、设置 DV ----------
    /sbin/sv up hermes-livestream
    /sbin/sv restart qtcar
    echo "waiting for qtcar ..."
    sleep 20
    ok=0
    for i in $(seq 1 15); do
        $SVD "$DV" true >/dev/null 2>&1 || true
        sleep 2
        if [ "$($LV "$DV" 2>/dev/null)" = '"true"' ]; then ok=1; break; fi
    done
    echo "activated (ok=$ok). $DV = $($LV "$DV" 2>&1)"
    [ "$ok" = 1 ] || echo "WARN: $DV 仍不是 true；稍后可重试: bash $0 apply" >&2
}

revert() {
    /sbin/sv down hermes-livestream 2>/dev/null
    umount "$RUN" 2>/dev/null && echo "unmounted run"
    /sbin/sv stop qtcar 2>/dev/null; sleep 1
    umount "$LIB" 2>/dev/null && echo "unmounted lib"
    /sbin/sv start qtcar
    $SVD "$DV" false >/dev/null 2>&1 || true
    echo "reverted (lib + hermes-livestream)"
}

status() {
    echo "libQtCarGUI mounted patched: $(grep -c " $LIB " /proc/mounts) (md5=$(md5_of "$LIB"))"
    echo "hermes run mounted patched: $(grep -c " $RUN " /proc/mounts)"
    /sbin/sv status hermes-livestream 2>&1
    /sbin/sv status qtcar 2>&1 | head -1
    echo "$DV = $($LV "$DV" 2>&1)"
    ls -la /tmp/dashcam/remote_dashcam_enabled 2>&1
}

case "${1:-status}" in
    apply)  apply ;;
    revert) revert ;;
    status) status ;;
    *) echo "usage: $0 apply|revert|status"; exit 1 ;;
esac
