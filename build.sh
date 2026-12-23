#!/bin/bash
# Build OpenWrt for the EZWiFi EZ311 v4 (YunCore T830, QCA9533) with the official ImageBuilder.
#   ./build.sh [output dir]      default: out
# Downloads go to $WORK (default: work). An optional ./authorized_keys is built in for SSH login.
set -euo pipefail
export LC_ALL=C
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-$HERE/work}; mkdir -p "$WORK/dt-bindings" "${1:-$HERE/out}"; WORK=$(cd "$WORK" && pwd); OUT=$(cd "${1:-$HERE/out}" && pwd)
RELEASE=25.12.7; KERNEL=6.12.122
IBNAME=openwrt-imagebuilder-$RELEASE-ath79-generic.Linux-x86_64.tar.zst
LINUX=https://raw.githubusercontent.com/gregkh/linux/v$KERNEL/include

for tool in cpp dtc python3 zstd curl make sha256sum; do
	command -v $tool > /dev/null || { echo "Missing tool: $tool (see README.md)" >&2; exit 1; }
done

fetch() { # url, file, sha256
	if [ ! -f "$2" ]; then
		mkdir -p "$(dirname "$2")"; curl -fsSL --retry 3 -o "$2.part" "$1"
		echo "$3  $2.part" | sha256sum -c --quiet || { echo "Checksum mismatch: $1" >&2; exit 1; }
		mv "$2.part" "$2"
	fi
	echo "$3  $2" | sha256sum -c --quiet
}
fetch https://downloads.openwrt.org/releases/$RELEASE/targets/ath79/generic/$IBNAME "$WORK/$IBNAME" \
	98eeee1451e08f3427b836b34beafde96acdef6551aa0afddd304becccfc365f
B=$WORK/dt-bindings
fetch $LINUX/dt-bindings/clock/ath79-clk.h "$B/dt-bindings/clock/ath79-clk.h" 33b6e729d8fa3665f61fc2c49beaf936fcc00aa7005419964b71f98504e0d991
fetch $LINUX/dt-bindings/gpio/gpio.h "$B/dt-bindings/gpio/gpio.h" 5423b3866877ead0920ec978b5b072f06087443033a72445b39faed8f288ddc1
fetch $LINUX/dt-bindings/input/input.h "$B/dt-bindings/input/input.h" 2f7ae2ec64f1b033e9c3d34d9128c0851f86cfffa010a890b46ac49aae4f17ea
fetch $LINUX/uapi/linux/input-event-codes.h "$B/dt-bindings/input/linux-event-codes.h" b80e5fca567aca455c6a7ecd53cd162c49f8c774fc49543139333e2fc57dc74b

IB=$WORK/ib
if [ ! -f "$IB/.unpacked" ]; then
	mkdir -p "$IB"; tar -I zstd -xf "$WORK/$IBNAME" -C "$IB" --strip-components=1; touch "$IB/.unpacked"
fi
DEV=ezwifi_ez311; H=$IB/staging_dir/host/bin
K=$(echo "$IB"/build_dir/target-*/linux-ath79_generic)
MK=$IB/target/linux/ath79/image/generic.mk

mkkernel() { # dtb, output: same steps as KERNEL := kernel-bin | append-dtb | lzma | uImage lzma
	cat "$K/vmlinux" "$1" > "$2.bin"
	"$H/lzma" e "$2.bin" -lc1 -lp2 -pb2 "$2.lzma" > /dev/null
	SOURCE_DATE_EPOCH=1797698925 "$H/mkimage" -A mips -O linux -T kernel -C lzma -a 0x80060000 -e 0x80060000 \
		-n 'MIPS OpenWrt Linux-'$KERNEL -d "$2.lzma" "$2" > /dev/null
}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# Self-test: rebuilding a stock board's kernel must reproduce OpenWrt's own file (header timestamp/CRC aside).
mkkernel "$K/image-qca9533_yuncore_cpe830.dtb" "$T/ref"
cmp <(tail -c +65 "$T/ref") <(tail -c +65 "$K/yuncore_cpe830-kernel.bin") || { echo "Self-test failed: kernel packing differs from OpenWrt's" >&2; exit 1; }
echo "self-test: kernel packing matches OpenWrt"

cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "$IB/target/linux/ath79/dts" -I "$B" \
	"$HERE/qca9533-ez311.dts" | dtc -q -I dts -O dtb -o "$K/image-qca9533_$DEV.dtb" -
mkkernel "$K/image-qca9533_$DEV.dtb" "$T/ez"; cp "$T/ez" "$K/$DEV-kernel.bin"

if ! grep -q "Device/$DEV" "$MK"; then
	cat >> "$MK" <<'M'

define Device/ezwifi_ez311
  SOC := qca9533
  DEVICE_VENDOR := EZWiFi
  DEVICE_MODEL := EZ311
  DEVICE_PACKAGES := kmod-usb2
  IMAGE_SIZE := 16000k
endef
TARGET_DEVICES += ezwifi_ez311
M
	# Register the profile with the ImageBuilder
	python3 - "$IB/.targetinfo" <<'P'
import sys
p=sys.argv[1]; s=open(p).read(); at=s.index('Target-Profile: DEVICE_yuncore_cpe830\n')
s=s[:at]+"""Target-Profile: DEVICE_ezwifi_ez311
Target-Profile-Name: EZWiFi EZ311
Target-Profile-Packages: kmod-usb2
Target-Profile-hasImageMetadata: 1
Target-Profile-SupportedDevices: ezwifi,ez311

Target-Profile-Description:
Build firmware images for EZWiFi EZ311
@@

"""+s[at:]
open(p,'w').write(s)
P
	rm -f "$IB/.profiles.mk"
fi

rm -rf "$T/files"; cp -r "$HERE/files" "$T/files"
chmod 755 "$T"; chmod -R u=rwX,go=rX "$T/files"; 
if [ -f "$HERE/authorized_keys" ]; then
	install -d -m 700 "$T/files/etc/dropbear"
	tr -d '\r' < "$HERE/authorized_keys" > "$T/files/etc/dropbear/authorized_keys"; chmod 600 "$T/files/etc/dropbear/authorized_keys"
else
	echo "No authorized_keys file: SSH will accept only the default password"
fi
make -C "$IB" image PROFILE=$DEV FILES="$T/files" PACKAGES="$(sed 's/#.*//' "$HERE/packages.txt" | xargs)" > "$OUT/build.log" 2>&1 \
	|| { tail -40 "$OUT/build.log"; exit 1; }
cp "$IB"/bin/targets/ath79/generic/*$DEV*sysupgrade.bin "$IB"/bin/targets/ath79/generic/*$DEV*.manifest "$OUT/"
(cd "$OUT" && sha256sum *sysupgrade.bin | tee SHA256SUMS && ls -la)
