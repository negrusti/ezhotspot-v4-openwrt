# OpenWrt for the EZWiFi EZ311 v4

Builds an OpenWrt 25.12.7 image for the EZWiFi EZ311 v4 hotspot (PCB marked T830 V1.1, a YunCore T830 board). OpenWrt has no ready-made image for it. The build uses the official ath79 ImageBuilder and packages, and adds a device tree for this board.

| | |
| --- | --- |
| SoC | Qualcomm Atheros QCA9533 v2, 650 MHz |
| RAM / flash | 128 MiB / 16 MiB SPI NOR (W25Q128) |
| Ethernet | WAN port and 4 LAN ports, 100 Mbit/s |
| Wi-Fi | One 2.4 GHz radio, two antenna connections |
| USB | One USB 2.0 port |
| Serial console | 115200 8N1 |

## What works

Tested on one unit: booting from flash, one LAN port, SSH, the LuCI login page, settings kept across reboots and `sysupgrade`, the front LED, and a USB Bluetooth adapter (TP-Link UB500, scanning).

Not tested yet: Wi-Fi transmission, mesh and repeater operation, the WAN port, the other LAN ports, the reset button, USB storage and USB serial adapters.

The image includes LuCI with only the footstrap theme, full `wpad-mbedtls` (encrypted 802.11s mesh), `relayd`, BlueZ, and drivers for USB storage and common USB serial adapters. Edit `packages.txt` to change the selection.

## Build

On x86_64 Linux. For Debian or Ubuntu:

```sh
sudo apt install build-essential cpp device-tree-compiler python3 zstd curl gawk unzip rsync file wget perl
git clone https://github.com/negrusti/ezhotspot-v4-openwrt
cd ezhotspot-v4-openwrt
cp ~/.ssh/id_ed25519.pub authorized_keys    # optional: SSH login with your key
./build.sh
```

The image is written to `out/`. The first run downloads about 115 MB plus packages and needs about 2 GB of disk space. Downloads made by the script are checked against pinned SHA-256 values.

## First install, over the serial console

**This erases the stock firmware. There is no way back to it without a flash dump.** The `art` partition at `0xFF0000` holds the radio calibration and MAC addresses of your unit and cannot be recreated. The steps below do not touch it, but save a copy first.

You need a 3.3 V serial adapter (measure the logic level first, and leave VCC disconnected), an Ethernet cable to a LAN port, and a TFTP server on the PC.

1. Power on and press a key at `Hit any key to stop autoboot`. The `ath>` prompt appears.
2. Save the calibration: log the terminal output of `md.b 0x9fff0000 0x10000`.
3. Calculate the length to write: the size of the `sysupgrade.bin` file, rounded down to a multiple of `0x10000`. The rest is metadata that must not be written. This prints the length and the CRC32 to expect:

   ```sh
   python3 -c "import sys,zlib; d=open(sys.argv[1],'rb').read(); n=len(d)&~0xffff; print('length 0x%x crc32 %08x' % (n, zlib.crc32(d[:n])))" out/*sysupgrade.bin
   ```

4. Load the image into RAM. Adjust the addresses to your PC, and replace `LENGTH` with the value from step 3:

   ```text
   setenv ipaddr 192.168.93.2
   setenv serverip 192.168.93.100
   tftpboot 0x84000000 IMAGE-sysupgrade.bin
   crc32 0x84000000 LENGTH
   ```

   Stop here if the CRC32 differs.

5. Write it. Do not cut power until this is finished:

   ```text
   erase 0x9f050000 0x9ffeffff
   cp.b 0x84000000 0x9f050000 LENGTH
   crc32 0x9f050000 LENGTH
   reset
   ```

   Run `reset` only if the CRC32 matches. If it does not, repeat this step.

Do not use `saveenv`, or the stock `run lu`, `run lf` and `run lk` macros. `run lu` overwrites the bootloader. The U-Boot environment does not need to change: the stock boot command already tries `0x9f050000` first.

The first boot takes a few minutes. After that, the network comes up a little over a minute after power-on.

## First login

- LAN address `192.168.93.1`, with DHCP. LuCI is at <http://192.168.93.1/>.
- User `root`. The default password is the unit's LAN MAC address in lowercase without colons. To find it, run `arp -a` on a connected PC and look for `192.168.93.1`.
- **The MAC address is not a secret. Set your own password before enabling Wi-Fi.** Wi-Fi is off by default.

The front LED blinks green during boot and updates, and is steady green when running. Blue shows Wi-Fi traffic. Both together look cyan.

If only one antenna is connected, set `txantenna` and `rxantenna` on `wireless.radio0` to `1` or `2`.

## Updating over Ethernet

```sh
scp -O IMAGE-sysupgrade.bin root@192.168.93.1:/tmp/fw.bin
ssh root@192.168.93.1 "sysupgrade -T /tmp/fw.bin && sysupgrade /tmp/fw.bin"
```

Settings are kept. `sysupgrade -n` discards them, which also restores the default password. The flash holds a single image, so if an update does not boot, recover with the serial console steps above.

## Flash layout

| Region | Offset | Length |
| --- | ---: | ---: |
| U-Boot | `0x000000` | `0x040000` |
| U-Boot environment | `0x040000` | `0x010000` |
| OpenWrt (kernel, root, settings) | `0x050000` | `0xFA0000` |
| ART (calibration, MAC addresses) | `0xFF0000` | `0x010000` |

The board definition is based on the [original T830 support for OpenWrt](https://lists.infradead.org/pipermail/lede-commits/2018-February/006185.html).
