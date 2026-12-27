#!/bin/sh
# 把原版 index.android.bundle 打上 3 字节补丁（绕过 capableShowingWebcam 的 isCNUser 门控）
# 用法: ./patch_bundle.sh <原版 index.android.bundle> <输出 patched.bundle>
set -e
IN="$1"; OUT="$2"
if [ -z "$IN" ] || [ -z "$OUT" ]; then
    echo "usage: $0 <original index.android.bundle> <output patched.bundle>" >&2
    exit 1
fi
cp "$IN" "$OUT"
# 偏移 0x03b8fc0b : 0b 00 00 (Not r0,r0) -> 6e 00 01 (LoadConstUInt8 r0,1)
OFFSET=$((0x03b8fc0b))
# sanity check
ORIG=$(dd if="$OUT" bs=1 skip=$OFFSET count=3 2>/dev/null | od -An -tx1 | tr -d ' \n')
if [ "$ORIG" != "0b0000" ]; then
    echo "ERROR: unexpected bytes at 0x03b8fc0b: $ORIG (expected 0b0000)" >&2
    exit 1
fi
printf '\x6e\x00\x01' | dd of="$OUT" bs=1 seek=$OFFSET conv=notrunc 2>/dev/null
# ② shouldShowVehicleCameraRow (#115087 @ 0x03d7fa54, 77 bytes) -> 恒 true（强制显示摄像头行）
#    LoadConstTrue r0 (78 00) ; Ret r0 (5c 00) ; 其余 73 字节填 Unreachable(00)
OFF2=$((0x03d7fa54))
if [ "$(dd if="$OUT" bs=1 skip=$OFF2 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')" != "6c030137" ]; then
    echo "ERROR: unexpected bytes at 0x03d7fa54" >&2; exit 1
fi
printf '\x78\x00\x5c\x00' | dd of="$OUT" bs=1 seek=$OFF2 conv=notrunc 2>/dev/null
dd if=/dev/zero of="$OUT" bs=1 seek=$((OFF2+4)) count=73 conv=notrunc 2>/dev/null
# ③ 重新计算 Hermes 文件末尾 20 字节的 SHA1（sha1(file[:-20])）
python3 - "$OUT" <<'PY'
import sys,hashlib
p=sys.argv[1]; d=bytearray(open(p,'rb').read())
d[-20:]=hashlib.sha1(bytes(d[:-20])).digest()
open(p,'wb').write(d)
PY
echo "patched -> $OUT"
if command -v md5sum >/dev/null 2>&1; then
    echo "md5: $(md5sum "$OUT" | awk '{print $1}')  (expected a074622f031b1f8363f55eaa4da30e9f)"
else
    echo "md5: $(md5 -q "$OUT")  (expected a074622f031b1f8363f55eaa4da30e9f)"
fi
