#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The Reader (Tolino Vision 3 HD) in an emulated 32-bit ARM machine (qemu-system-arm
# virt, cortex-a15, 512 MB), with QEMU's emulated eMMC (boot areas and all) holding the
# Reader's MBR and an invented waveform. The kernel is Debian's generic armmp kernel, not
# the Reader's: the device's kernel, boot loader, USB, panel and Wi-Fi run on no emulator.
#
#   memory        the memory system as ramenv-export-armv7 builds it, with a stand-in for
#                 glassine-readerwrite (ramenv/test/reader-standin.sh) and no kernel
#                 modules (they are the Reader's): the boot image's limits; over a stream,
#                 the program starts with the eMMC read-only and the facts file, the
#                 reader restarts when it ends, and after 30 s when it fails; over USB on
#                 the dummy controller, the gadget is bound and a host sees it
#   first-start   a release of the Reader's own tree (device-tolino-vision3hd, plus a
#                 test stage for the checks) made by materialize and pool-image, written
#                 to the eMMC as the installer does, booted with the release's initramfs
#                 and command line: the first start grows the pool, formats partition 4,
#                 selects the deployment and restarts; it boots, reads the waveform and
#                 is accepted
#   hibernate     after first-start, on a copy of its storage, as an SD card
#                 (scripts/test-reader-qemu-hibernate-agent.sh): the swap file is made;
#                 a hibernate powers off and a new QEMU resumes the session (boot id,
#                 a process's memory and open files), twice; a normal restart; a start
#                 with glassine.noresume, and one after another deployment was selected
#                 while powered off, cancel the image and boot; a power cut while the
#                 image is written boots as usual
#   update        after first-start: a second base is received and staged as an update
#                 (scripts/test-reader-qemu-update-agent.sh): account, setting and files
#                 stay, then back to the first deployment
#   kernel        after first-start, on a copy of its storage: the updater's kernel
#                 switch, HANDOFF=bootpart-test (scripts/test-reader-qemu-kernel-agent.sh).
#                 The harness plays the boot loader: slot 2 once after a restart with
#                 reason recovery, else slot 1, and each start's kernel, ramdisk and
#                 command line are read from that slot's bytes. A candidate is accepted
#                 and written to slot 1; one whose initramfs hangs, and one cut by a
#                 power loss before the accept, leave slot 1 as it was
#
#   scripts/test-reader-qemu.sh [memory|first-start|hibernate|update|kernel]   default: all
#   exit 0 = every QTEST check passed
#
# Needs docker (buildx with arm/v7 emulation, privileged containers), python3, git and
# the network. LOCK=refresh: build with the lock comparison off. QTEST_BOOT_TIMEOUT:
# seconds per boot (default 1800). QTEST_KEEP=1 keeps the large files. Works in
# .out/test-reader-qemu/. QTEST_EXPORTS: a directory `scripts/registry exports` made
# before, instead of pulling or building the kernel here.
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
O=$P/.out/test-reader-qemu
what=${1:-all}
case $what in all|memory|first-start|hibernate|update|kernel) ;; *) sed -n 's/^#   //p' "$0" >&2; exit 2 ;; esac
D=tolino-vision3hd
pin() { sed -n "s/^ARG $1=//p" "$P/Dockerfile" | head -n 1; }
die() { echo "test-reader-qemu: $*" >&2; exit 1; }
ALPINE=$(pin ALPINE)
C=$P/scripts/test-reader-qemu-container.sh
TO=${QTEST_BOOT_TIMEOUT:-1800}
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$O}"
T0=$(date +%s); t0=$T0
tick() { t0=$(date +%s); }
tock() { printf 'time %-28s %5d s\n' "$1" $(($(date +%s) - t0)); }

# what docker writes as root is given back, or removed, through a container
own() { [ ! -d "$O" ] || docker run --rm -v "${O:?}":/o "$ALPINE" chown -R "$(id -u):$(id -g)" /o >/dev/null 2>&1 || :; }
own; rm -rf "${O:?}"; mkdir -p "$O"
cleanup() {
	own
	[ "${QTEST_KEEP:-}" = 1 ] || rm -rf "${O:?}"/*.img "${O:?}"/*.cpio.gz "${O:?}"/base.tar "${O:?}"/artifacts \
		"${O:?}"/release "${O:?}"/k "${O:?}"/kit "${O:?}"/ramenv "${O:?}"/ird "${O:?}"/slot.*
}
trap cleanup EXIT
# the Reader's kernel and device tree, pulled from the registry (or built)
if [ -n "${QTEST_EXPORTS:-}" ]; then
	cp -a "$QTEST_EXPORTS" "$O/reg"
else
	"$P/scripts/registry" exports $D "$O/reg" > "$O/registry.out" 2>&1 || { tail -30 "$O/registry.out" >&2; die "the registry exports failed"; }
fi
[ -d "$O/reg/kernel-export" ] && [ -d "$O/reg/dtb-export" ] || die "no kernel or device tree in $O/reg"
BARGS="--platform linux/arm/v7 --build-arg DEVICE=$D --build-arg KERNEL=imx6sl --build-arg LOCK=${LOCK:-check}
	--build-context kernel-export=$O/reg/kernel-export --build-context dtb-export-armv7=$O/reg/dtb-export"

tick
docker run --rm -v "$O":/o -v "$C":/c.sh:ro debian:trixie sh /c.sh kit > "$O/kit.out" 2>&1 || { tail -30 "$O/kit.out" >&2; die "the kernel kit failed"; }
own
tail -n 1 "$O/kit.out"
KREL=$(cat "$O/kit/krel")
tock "generic kernel"

# run NAME INITRD CMDLINE EMMC [DOCKER-OPTION]: one boot until QEMU exits (-no-reboot).
# The limit's signal alone doesn't show in the exit status (QEMU exits 0 on it, and
# busybox's timeout passes that on): the log says it. CARD: QEMU's options for the storage,
# else the eMMC
run() {
	rc=0
	card=${CARD:-"-drive if=none,id=e,file=/o/$4,format=raw -device emmc,drive=e,boot-partition-size=1048576"}
	docker run --rm ${5:-} -v "$O":/o "$ALPINE" sh -c "apk add -q --no-progress qemu-system-arm >/dev/null && \
		timeout $TO qemu-system-arm -M virt,highmem=off -cpu cortex-a15 -smp 2 -m 512 -nographic -no-reboot -nic none \
		-kernel /o/${QKERNEL:-kit/Image} -initrd /o/$2 -append '$3 console=ttyAMA0' \
		-device sdhci-pci $card" > "$O/$1.log" 2>&1 || rc=$?
	! grep -aq 'qemu-system-arm: terminating on signal' "$O/$1.log" || rc=124
	if [ $rc = 0 ]; then echo "QTEST ok $1: the machine restarted or powered off by itself" >> "$O/$1.log"
	else echo "QTEST FAIL $1: QEMU exit $rc (124: the limit of $TO s)" >> "$O/$1.log"; fi
}
show() { grep -a 'QTEST \|glassine-reader:\|glassine-first-start:\|glassine-deploy-accept:\|glassine-panel-waveform' "$O/$1.log" | sed 's/\r$//; s/^/    /'; }
has() {	# has LOG PATTERN NAME
	if grep -aq "$2" "$O/$1.log"; then echo "QTEST ok $1: $3" >> "$O/$1.log"; else echo "QTEST FAIL $1: $3" >> "$O/$1.log"; fi
}
# shim NAME DIR INITRAMFS: DIR becomes a second archive over INITRAMFS, loading the
# generic kernel's modules before INITRAMFS's own /init
shim() {
	mkdir -p "$2/lib/qtest" "$O/x/$1"
	(cd "$O/x/$1" && zcat "$3" | cpio -id --quiet init) 2>/dev/null || :
	[ -x "$O/x/$1/init" ] || die "$3 has no /init"
	cp "$O/x/$1/init" "$2/init.real"
	cp "$O/kit/mods"/* "$2/lib/qtest/"
	cat > "$2/init" <<'SH'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc
/bin/busybox mount -t proc proc /proc 2>/dev/null
while read -r m; do /bin/busybox insmod /lib/qtest/$m; done < /lib/qtest/load.list
/bin/busybox umount /proc
exec /init.real
SH
	chmod 755 "$2/init" "$2/init.real"
	(cd "$2" && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet | gzip -9n) > "$O/$1.cpio.gz"
}

memory() {
	echo "== the memory system"
	tick
	mkdir -p "$O/standin"; install -m 755 "$P/ramenv/test/reader-standin.sh" "$O/standin/glassine-readerwrite"
	# shellcheck disable=SC2086  # BARGS: options
	docker buildx build -q $BARGS --build-context "readerwrite=$O/standin" --target ramenv-export-armv7 \
		-o "type=local,dest=$O/ramenv" "$P" > "$O/build-ramenv.out" 2>&1 || { cat "$O/build-ramenv.out" >&2; die "ramenv-export-armv7 failed"; }
	tock "build ramenv-export-armv7"
	# the boot image's header, against the boot loader's limits; its ramdisk and command line
	python3 -I - "$O/ramenv/ramenv" "$O" "$P/targets/$D/board.conf" > "$O/image.log" <<'PY'
import glob, struct, sys
img, = glob.glob(sys.argv[1] + '/*.img')
b = open(img, 'rb').read()
board = dict(l.split('=', 1) for l in open(sys.argv[3]).read().splitlines() if '=' in l and not l.startswith('#'))
ks, ka, rs, ra, ss, sa, ta, page = struct.unpack_from('<8I', b, 8)
cmd = b[64:576].split(b'\0')[0].decode()
up = lambda n: (n + page - 1) // page * page
def res(ok, what): print(f'QTEST {"ok" if ok else "FAIL"} image: {what}')
res(b[:8] == b'ANDROID!' and struct.unpack_from('<I', b, 40)[0] == 0, 'an Android boot image, header v0')
res(ks <= 16744448, f'the kernel with the tree appended: {ks} bytes (at most 16744448)')
res(len(cmd) <= 149 and len(cmd.split()) <= 12, f'command line: {len(cmd)} characters, {len(cmd.split())} words: {cmd}')
res(ra == int(board['RAMDISK_ADDR'], 16) and ka == int(board['KERNEL_ADDR'], 16), f'kernel at {ka:#x}, ramdisk at {ra:#x} (board.conf)')
open(sys.argv[2] + '/ramdisk.cpio.gz', 'wb').write(b[page + up(ks):page + up(ks) + rs])
open(sys.argv[2] + '/cmdline', 'w').write(cmd + '\n')
PY
	cat "$O/image.log"
	# the shim: no modules of the Reader's kernel, and for the stream runs a
	# configuration without USB
	for m in stream usb; do
		mkdir -p "$O/shim-$m/lib/modules-ramenv" "$O/shim-$m/etc/glassine"
		: > "$O/shim-$m/lib/modules-ramenv/load.list"
		{ cat "$P/ramenv/targets/$D.conf"
		  if [ $m = usb ]; then echo RAMENV_UDC_WAIT=30
		  else printf 'RAMENV_TRANSPORT=stream\nRAMENV_STREAM=/dev/null\n'; fi
		} > "$O/shim-$m/etc/glassine/ramenv.conf"
		shim "shim-$m" "$O/shim-$m" "$O/ramdisk.cpio.gz"
		cat "$O/ramdisk.cpio.gz" "$O/shim-$m.cpio.gz" > "$O/mem-$m.cpio.gz"
	done
	if cmp -s "$O/x/shim-usb/init" "$P/ramenv/reader-init"; then echo "QTEST ok image: the init is ramenv/reader-init"
	else echo "QTEST FAIL image: the init is ramenv/reader-init"; fi | tee -a "$O/image.log"
	docker run --rm -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" sh /c.sh emmc /o/mem.img
	own
	before=$(sha256sum "$O/mem.img" | cut -c1-64)
	CMD=$(cat "$O/cmdline")
	for r in "ok:stream" "fail:stream" "usb:usb"; do
		s=${r%:*}; tick
		run "memory-$s" "mem-${r#*:}.cpio.gz" "$CMD standin=$s" mem.img
		case $s in
		ok) has memory-$s 'glassine-reader: glassine-readerwrite ended (exit 0); restarting' "the reader restarts when the program ends" ;;
		fail) has memory-$s 'glassine-reader: glassine-readerwrite failed (exit 1); restarting in 30 s' "a failure is said in the kernel log, then the restart" ;;
		usb) has memory-$s 'glassine-reader: USB gadget on dummy_udc' "the gadget is bound to the controller"
		     has memory-$s 'glassine-reader: glassine-readerwrite ended (exit 3); restarting' "the reader restarts after the idle end" ;;
		esac
		show "memory-$s"; tock "boot memory-$s"
	done
	if [ "$(sha256sum "$O/mem.img" | cut -c1-64)" = "$before" ]; then echo "QTEST ok image: the eMMC is byte for byte unchanged by the three runs"
	else echo "QTEST FAIL image: the eMMC is byte for byte unchanged"; fi | tee -a "$O/image.log"
}

first_start() {
	echo "== the first start"
	# the tree: the Reader's, plus a test stage
	Q=$O/qtest
	mkdir -p "$Q/usr/local/sbin" "$Q/etc/init.d" "$Q/etc/glassine"
	install -m 755 "$P/scripts/test-first-start-qemu-agent.sh" "$Q/usr/local/sbin/qtest-first-start"
	install -m 755 "$P/scripts/test-reader-qemu-agent.sh" "$Q/usr/local/sbin/qtest-reader"
	install -m 755 "$P/scripts/test-reader-qemu-update-agent.sh" "$Q/usr/local/sbin/qtest-update"
	install -m 755 "$P/scripts/test-reader-qemu-hibernate-agent.sh" "$Q/usr/local/sbin/qtest-hibernate"
	install -m 755 "$P/scripts/test-reader-qemu-kernel-agent.sh" "$Q/usr/local/sbin/qtest-kernel"
	install -m 644 "$P/scripts/test-reader-qemu-marker.py" "$Q/usr/local/sbin/qtest-marker.py"
	cat > "$Q/etc/init.d/qtest-first-start" <<'SH'
#!/sbin/openrc-run
# scripts/test-reader-qemu.sh: the checks, once the system is up
depend() { after *; }
start() { setsid sh -c 'grep -qw qtest.kernel /proc/cmdline && exec /usr/local/sbin/qtest-kernel; grep -qw qtest.hibernate /proc/cmdline && exec /usr/local/sbin/qtest-hibernate; /usr/local/sbin/qtest-update; /usr/local/sbin/qtest-reader; exec /usr/local/sbin/qtest-first-start' </dev/null >/dev/console 2>&1 & }
SH
	chmod 755 "$Q/etc/init.d/qtest-first-start"
	# the invented waveform of the emulated eMMC (test-reader-qemu-container.sh)
	yes 'an invented waveform' | head -c 204801 | sha256sum | cut -c1-64 > "$Q/etc/glassine/qtest-waveform.sha256"
	{ cat "$P/Dockerfile"; cat <<'DF'

# --- test-reader-qemu only -------------------------------------------------------------
FROM base-export AS qtest-reader
COPY --from=qtest / /
# no display in the emulator: the desktop's health check can't pass. The base's own is
# kept, for the check of what it asks for (test-reader-qemu-agent.sh)
RUN cp /etc/glassine-bootimg/health.d/40-glassine-desktop /etc/glassine/qtest-health \
    && printf '#!/bin/sh\n# test: no display in the emulator\nexit 0\n' > /etc/glassine-bootimg/health.d/40-glassine-desktop \
    && sed -i 's/^ACCEPT_AFTER=.*/ACCEPT_AFTER=40/' /etc/glassine/deploy.conf \
    && { grep -qx ACCEPT_AFTER=40 /etc/glassine/deploy.conf || echo ACCEPT_AFTER=40 >> /etc/glassine/deploy.conf; } \
    && ln -s /etc/init.d/qtest-first-start /etc/runlevels/default/qtest-first-start

# what the update test updates to: the same system with one file more
FROM qtest-reader AS qtest-reader-second
RUN touch /usr/share/glassine/qtest-second-base
DF
	} > "$O/Dockerfile"
	tick
	docker buildx build -q --platform linux/arm/v7 --build-arg DEVICE=$D --build-arg LOCK="${LOCK:-check}" \
		--build-context qtest="$Q" --target qtest-reader -f "$O/Dockerfile" -o "type=tar,dest=$O/base.tar" "$P" \
		> "$O/build-base.out" 2>&1 || { tail -40 "$O/build-base.out" >&2; die "the base's build failed"; }
	tock "build base"
	docker buildx build -q --platform linux/arm/v7 --build-arg LOCK="${LOCK:-check}" --target initramfs-export-armv7 \
		-o "type=local,dest=$O/ird" "$P" > "$O/build-initramfs.out" 2>&1 || { cat "$O/build-initramfs.out" >&2; die "the initramfs's build failed"; }
	IRD=$(cd "$O/ird/boot/initramfs" && ls ./*.cpio.gz | sed 's|^\./||; s|\.cpio\.gz$||')
	# the kernel side of the release: the generic kernel's modules, the release's initramfs,
	# placeholders for the device tree and boot image
	K=$O/k; mkdir -p "$K/modules/$KREL" "$K/boot/dtb" "$K/boot/initramfs" "$K/bootimg" "$K/select"
	tar -C "$K/modules/$KREL" -xf "$O/kit/modules.tar"
	printf 'format=1\nrelease=%s\nprovides=\nfeatures=\n' "$KREL" > "$K/modules/$KREL/kernel.manifest"
	# kernel: the boot loader of that part starts what the slots hold, so the release needs a
	# real boot image, packed by the base's own packer. Stand-ins: the generic kernel as the
	# module set's zImage, with its release once more in a gzip stream behind it (the packer
	# and the tools read a zImage's release from gzip, xz or lzo; the generic kernel may use
	# another compression); the placeholder device tree, appended to it and ignored by QEMU;
	# and provides= in the kernel's record (below)
	echo placeholder > "$O/dtb"; DSHA=$(sha256sum < "$O/dtb" | cut -c1-64); DTB=$D@$(printf '%.16s' "$DSHA"); IMG=0000000000000000
	mv "$O/dtb" "$K/boot/dtb/$DTB.dtb"; printf 'format=1\ndevice=%s\nsha256=%s\n' $D "$DSHA" > "$K/boot/dtb/$DTB.manifest"
	cp "$O/ird/boot/initramfs/$IRD.cpio.gz" "$O/ird/boot/initramfs/$IRD.manifest" "$K/boot/initramfs/"
	case $what in
	kernel|all)
		{ cat "$O/kit/Image"; printf 'Linux version %s (stand-in) ' "$KREL" | gzip -9n; } > "$K/modules/$KREL/zImage"
		needs=$({ sed -n 's/^needs=//p' "$K/boot/initramfs/$IRD.manifest" 2>/dev/null || :
			sed 's/#.*//' "$P"/stages/*/kernel-needs; } | tr ' ' '\n' | sed '/^$/d' | sort -u | tr '\n' ' ')
		printf 'format=1\nrelease=%s\nimage=zImage\nprovides=%s\nfeatures=\n' "$KREL" "$needs" > "$K/modules/$KREL/kernel.manifest"
		tar -xOf "$O/base.tar" usr/lib/glassine-bootimg/glassine-bootimg-pack > "$O/pack.py" || die "the base has no boot image packer"
		r=$(python3 -I "$O/pack.py" "$P/targets/$D/board.conf" "$K/modules/$KREL/zImage" "$K/boot/dtb/$DTB.dtb" \
			"$O/ird/boot/initramfs/$IRD.cpio.gz" "$O/first.img" --expect-release "$KREL") || die "the packer refused"
		IMG=${r#ID=}; IMG=${IMG%% *}
		mv "$O/first.img" "$K/bootimg/$IMG.img" ;;
	*) echo placeholder > "$K/bootimg/$IMG.img" ;;
	esac
	printf 'format=1\nid=%s\ndevice=%s\nkernel=%s\ndtb=%s\ninitramfs=%s\nsize=%s\nsha256=%s\n' $IMG $D "$KREL" "$DTB" "$IRD" \
		"$(stat -c %s "$K/bootimg/$IMG.img")" "$(sha256sum < "$K/bootimg/$IMG.img" | cut -c1-64)" > "$K/bootimg/$IMG.manifest"
	printf 'format=1\ndevice=%s\nkernel=%s\ndtb=%s\ninitramfs=%s\n' $D "$KREL" "$DTB" "$IRD" > "$K/select/$D"
	clean=yes; [ -z "$(git -C "$P" status --porcelain)" ] || clean=no
	printf 'images_commit=%s\nimages_clean=%s\n' "$(git -C "$P" rev-parse HEAD)" "$clean" > "$O/info"
	tick
	n=0
	while :; do
		rc=0
		"$P/scripts/materialize" --build-info "$O/info" --no-parent "$O/base.tar" "$K" $D "$O/artifacts" > "$O/materialize.out" 2>&1 || rc=$?
		[ $rc = 4 ] && [ $n -lt 360 ] || break
		sleep 10; n=$((n + 1))
	done
	[ $rc = 0 ] || { cat "$O/materialize.out" >&2; die "materialize failed (exit $rc)"; }
	rm -f "${O:?}/base.tar"
	"$P/scripts/pool-image" --out "$O/release" "$O/artifacts" $D > "$O/pool-image.out" 2>&1 || { cat "$O/pool-image.out" >&2; die "pool-image failed"; }
	grep -v '^time ' "$O/pool-image.out" | sed 's/^/    /'
	tock "materialize, pool-image"
	eval "$(python3 -I - "$O/release/release.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))['artifacts']
print(f"POOL={a['base']['file']} BASE={a['base']['base']} BOOTIMG={a['kernel']['file']}")
PY
)"
	docker run --rm -e POOL="$POOL" -e BOOTIMG="$BOOTIMG" -v "$O":/o -v "$O/release":/r:ro -v "$C":/c.sh:ro "$ALPINE" sh /c.sh emmc /o/emmc.img
	own
	# the release's initramfs with the board archive, as its boot image holds it, and the
	# generic kernel's modules in front
	mkdir -p "$O/shim/etc/glassine-boot"
	cp "$P/targets/$D/board.conf" "$O/shim/etc/glassine-boot/board.conf"
	shim shim "$O/shim" "$O/ird/boot/initramfs/$IRD.cpio.gz"
	cat "$O/ird/boot/initramfs/$IRD.cpio.gz" "$O/shim.cpio.gz" > "$O/first.cpio.gz"
	CMD="$(sed -n 's/^CMDLINE="\(.*\)"$/\1/p' "$P/targets/$D/board.conf") glassine.img=$IMG"
	for n in 1 2; do
		echo "--- boot $n"; tick
		run "boot$n" first.cpio.gz "$CMD" emmc.img
		own
		[ $n != 1 ] || has boot1 'glassine-first-start: first deployment .* selected' "the first start selected the first deployment and restarted"
		show "boot$n"; tock "boot $n"
		docker run --rm --privileged -e BASE="$BASE" -e KREL="$KREL" -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" \
			sh /c.sh check $n > "$O/check$n.log" 2>&1 || echo "QTEST FAIL after boot $n: the disk check ran" >> "$O/check$n.log"
		own
		cat "$O/check$n.log"
	done
	has boot2 'QTEST ok .* accepted by the boot-success step' "the deployment was accepted"
}

# the lines of a boot's log that tell of a hibernate
pm() { grep -a 'PM: .*\(Wrote\|Read\) [0-9]* kbytes\|glassine-hibernate:\|resuming the hibernated\|hibernated session\|reboot: \(Power down\|Restarting\)\|PM: .*[Ee]rror\|PM: .*[Ff]ail\|PM: Not enough' "$O/$1.log" | sed 's/\r$//; s/^/    /'; }
hibstate() { docker run --rm --privileged -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" sh /c.sh hib state; }
# hibstart N CMDLINE END [STATE]: start N of the hibernate part; the log says how it
# ended (END: off, restart), and STATE is what the eMMC then holds
hibstart() {
	echo "--- hibernate, start $1"; tick
	run "hib$1" first.cpio.gz "$2" hib.img
	own
	case $3 in off) has "hib$1" 'reboot: Power down' "the machine powered off" ;; restart) has "hib$1" 'reboot: Restarting system' "the machine restarted" ;; esac
	if [ -n "${4:-}" ]; then
		s=$(hibstate) || s='the eMMC could not be read'
		if [ "$s" = "$4" ]; then echo "QTEST ok hib$1: powered off, the eMMC has $4"
		else echo "QTEST FAIL hib$1: powered off, the eMMC has $4 (got: $s)"; fi >> "$O/hib$1.log"
	fi
	show "hib$1"; pm "hib$1"; tock "hibernate, start $1"
}

# after first_start, on a copy of its emulated storage
hibernate() {
	echo "== hibernation"
	cp --sparse=always "$O/emmc.img" "$O/hib.img"
	# The eMMC's user area as an SD card, not as QEMU's eMMC: that one aborts QEMU
	# (hw/sd/sd.c sd_mode, seen with 11.0.5 and in its current source) on the first command
	# after the guest put it to sleep, which the kernel does for a hibernate. Same driver,
	# device names and partitions; no boot areas, which a hibernate doesn't touch
	CARD="-drive if=none,id=e,driver=raw,offset=2097152,size=4294967296,file.filename=/o/hib.img -device sd-card,drive=e"
	HC="$CMD qtest.hibernate"
	waiting='sig=S1SUSPEND guard=yes'
	hibstart 1 "$HC" off "$waiting"
	has hib1 'PM: .*Wrote [0-9]* kbytes' "the image was written"
	hibstart 2 "$HC" off "$waiting"
	has hib2 'resuming the hibernated session' "the initramfs resumed the image"
	hibstart 3 "$HC" restart 'sig=SWAPSPACE2 guard=no'
	has hib3 'resuming the hibernated session' "the initramfs resumed the second image"
	hibstart 4 "$HC" off "$waiting"
	hibstart 5 "$HC glassine.noresume" restart
	hibstart 6 "$HC" off "$waiting"
	docker run --rm --privileged -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" sh /c.sh hib select ||
		echo "QTEST FAIL hib6: the host selected the first deployment" >> "$O/hib6.log"
	# start 7 ends with the power cut: the machine is killed while the image is written
	echo "--- hibernate, start 7 (the power is cut while the image is written)"; tick
	cut=qtest-reader-cut-$$
	rm -f "$O/hib7.log"
	run hib7 first.cpio.gz "$HC" hib.img "--name $cut" &
	n=0
	until grep -aq 'PM: .*Image saving progress: *[2-5]0%' "$O/hib7.log" 2>/dev/null; do
		kill -0 $! 2>/dev/null && [ $n -lt $((TO * 5)) ] || break
		sleep 0.2; n=$((n + 1))
	done
	docker kill "$cut" >/dev/null 2>&1 || :
	wait $! || :
	own
	# the kill is this start's end: run's own verdict on it doesn't count
	sed -i '/^QTEST ok hib7: the machine\|^QTEST FAIL hib7: QEMU exit/d' "$O/hib7.log"
	if grep -aq 'Image saving progress: *[2-5]0%' "$O/hib7.log" &&
		! grep -aq 'PM: .*Wrote [0-9]* kbytes\|reboot: Power down\|Image saving progress: *100%' "$O/hib7.log"; then
		echo "QTEST ok hib7: the power was cut while the image was being written"
	else echo "QTEST FAIL hib7: the power was cut while the image was being written"; fi >> "$O/hib7.log"
	s=$(hibstate) || s='the eMMC could not be read'
	if [ "$s" = 'sig=SWAPSPACE2 guard=yes' ]; then echo "QTEST ok hib7: the half-written image is not marked as one"
	else echo "QTEST FAIL hib7: the half-written image is not marked as one (got: $s)"; fi >> "$O/hib7.log"
	show hib7; pm hib7; tock "hibernate, start 7"
	hibstart 8 "$HC" off
	has hib8 'QTEST hibernate test done' "the hibernate test ran to the end"
	docker run --rm --privileged -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" sh /c.sh hib check > "$O/hibcheck.log" 2>&1 ||
		echo "QTEST FAIL after the hibernates: the disk check ran" >> "$O/hibcheck.log"
	own
	cat "$O/hibcheck.log"
	CARD=''
}

# after first_start, on its emulated storage: an update to a second base, and back
update() {
	echo "== an update without erasing, and back"
	tick
	docker buildx build -q --platform linux/arm/v7 --build-arg DEVICE=$D --build-arg LOCK="${LOCK:-check}" \
		--build-context qtest="$Q" --target qtest-reader-second -f "$O/Dockerfile" -o "type=tar,dest=$O/base2.tar" "$P" \
		> "$O/build-base2.out" 2>&1 || { tail -40 "$O/build-base2.out" >&2; die "the second base's build failed"; }
	n=0
	while :; do
		rc=0
		"$P/scripts/materialize" --build-info "$O/info" --no-parent "$O/base2.tar" "$K" $D "$O/artifacts" > "$O/materialize2.out" 2>&1 || rc=$?
		[ $rc = 4 ] && [ $n -lt 360 ] || break
		sleep 10; n=$((n + 1))
	done
	[ $rc = 0 ] || { cat "$O/materialize2.out" >&2; die "the second materialize failed (exit $rc)"; }
	rm -f "${O:?}/base2.tar"
	BASE2=$(sed -n 's/^materialize: build .*: base \([^ ]*\) (new).*/\1/p' "$O/materialize2.out")
	[ -n "$BASE2" ] && [ "$BASE2" != "$BASE" ] || die "no second base in $O/materialize2.out"
	docker run --rm --privileged -e BASE2="$BASE2" -e STREAM="artifacts/$D/bases/$BASE2/base.btrfs.zst" -v "$O":/o -v "$C":/c.sh:ro \
		"$ALPINE" sh /c.sh put || die "the second base could not be put on the emulated storage"
	own
	tock "second base"
	for n in 1 2 3; do
		echo "--- update, start $n"; tick
		run "update$n" first.cpio.gz "$CMD" emmc.img
		own; show "update$n"; tock "update, start $n"
	done
	has update3 'QTEST update test done' "the update and the way back ran to the end"
}

# slot N: what partition N of kern.img holds: "<glassine.img= of its header, or -> <sha256 of
# the whole partition> <sha256 of the image>"
slot() { python3 -I - "$O/kern.img" "$1" <<'PY'
import hashlib, re, struct, sys
f = open(sys.argv[1], 'rb')
f.seek(2 * 1048576 + {'1': 40960, '2': 106496}[sys.argv[2]] * 512)
p = f.read(65536 * 512)
ks, _, rs, _, ss, _, _, page = struct.unpack_from('<8I', p, 8)
up = lambda n: (n + page - 1) // page * page
m = re.search(rb'glassine\.img=([0-9a-f]+)', p[64:576])
n = page + up(ks) + up(rs) + up(ss)
print(m.group(1).decode() if p[:8] == b'ANDROID!' and m else '-', hashlib.sha256(p).hexdigest(), hashlib.sha256(p[:n]).hexdigest())
PY
}
# load N: the boot loader's read of partition N: slot.kernel, slot.initrd (the slot's ramdisk,
# unchanged, and behind it the archive with the generic kernel's modules) and slot.cmdline
load() { python3 -I - "$O" "$1" <<'PY'
import struct, sys
o = sys.argv[1]
f = open(o + '/kern.img', 'rb')
f.seek(2 * 1048576 + {'1': 40960, '2': 106496}[sys.argv[2]] * 512)
p = f.read(65536 * 512)
assert p[:8] == b'ANDROID!' and struct.unpack_from('<I', p, 40)[0] == 0, 'no boot image, header v0'
ks, _, rs, _, _, _, _, page = struct.unpack_from('<8I', p, 8)
up = lambda n: (n + page - 1) // page * page
rd = p[page + up(ks):page + up(ks) + rs]
open(o + '/slot.kernel', 'wb').write(p[page:page + ks])
open(o + '/slot.initrd', 'wb').write(rd + b'\0' * (-len(rd) % 4) + open(o + '/shimk.cpio.gz', 'rb').read())
open(o + '/slot.cmdline', 'w').write(p[64:576].split(b'\0')[0].decode() + '\n')
PY
}
# same N WHAT TEST...: a check of start N made on the host
same() {
	n=$1 name=$2; shift 2
	if "$@"; then echo "QTEST ok kern$n: $name"; else echo "QTEST FAIL kern$n: $name"; fi >> "$O/kern$n.log"
}
lacks() { ! grep -aq "$2" "$O/$1.log"; }
# kstart N SLOT [hang|cut]: start N of the kernel part, from partition SLOT as the boot loader
# chose it. hang: the guest is expected to stop in its initramfs; cut: the guest asks for the
# power cut. Both end with QEMU killed (the power button held)
kstart() {
	echo "--- kernel, start $1 (slot $2)"; tick
	load "$2" || die "start $1: slot $2 holds nothing to start"
	CMD_SLOT="$(cat "$O/slot.cmdline") rdinit=/qtest-init qtest.kernel"
	QKERNEL=slot.kernel
	if [ -z "${3:-}" ]; then
		run "kern$1" slot.initrd "$CMD_SLOT" kern.img
	else
		cut=qtest-reader-kern-$$ marker='this initramfs hangs here'
		[ "$3" != cut ] || marker='cut the power now'
		rm -f "$O/kern$1.log"
		run "kern$1" slot.initrd "$CMD_SLOT" kern.img "--name $cut" &
		n=0
		until grep -aq "$marker" "$O/kern$1.log" 2>/dev/null; do
			kill -0 $! 2>/dev/null && [ $n -lt $((TO * 5)) ] || break
			sleep 0.2; n=$((n + 1))
		done
		# a hang: a minute on, the machine still runs and nothing has moved
		[ "$3" != hang ] || sleep 60
		alive=no; ! kill -0 $! 2>/dev/null || alive=yes
		docker kill "$cut" >/dev/null 2>&1 || :
		wait $! || :
		# the kill is this start's end: run's own verdict on it doesn't count
		sed -i "/^QTEST ok kern$1: the machine\|^QTEST FAIL kern$1: QEMU exit/d" "$O/kern$1.log"
		same "$1" "the machine was still running when the power was cut" [ $alive = yes ]
		has "kern$1" "$marker" "the guest got as far as: $marker"
	fi
	QKERNEL=''
	own
	# a check the guest printed onto an unfinished line of the init system's: on a line of its
	# own, where the count at the end finds it (a FAIL too)
	sed -i 's/\(..*\)\(QTEST \(ok\|FAIL\) \)/\1\n\2/' "$O/kern$1.log"
	# the boot loader: the second slot once, after a restart with reason recovery (the
	# request is cleared before the load, so whatever else happens, the first slot follows)
	NEXT=1
	! grep -aq "reboot: Restarting system with command 'recovery'" "$O/kern$1.log" || NEXT=2
	grep -a 'glassine-bootimg:\|kernel trial\|reboot: Restarting\|Kernel panic' "$O/kern$1.log" | sed 's/\r$//; s/^/    /'
	show "kern$1"; tock "kernel, start $1"
}
# candidate_of N X: the id the guest said candidate X has, in start N's log
candidate_of() { sed -n "s/.*QTEST info candidate $2 \([0-9a-f]*\).*/\1/p" "$O/kern$1.log" | head -n 1; }

# after first_start, on a copy of its emulated storage
kernel_switch() {
	echo "== the kernel switch (HANDOFF=bootpart-test)"
	cp --sparse=always "$O/emmc.img" "$O/kern.img"
	mkdir -p "$O/shimk/lib/qtest"; cp "$O/kit/mods"/* "$O/shimk/lib/qtest/"
	# the generic kernel's modules, then the slot's own /init
	cat > "$O/shimk/qtest-init" <<'SH'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc
/bin/busybox mount -t proc proc /proc 2>/dev/null
while read -r m; do /bin/busybox insmod /lib/qtest/$m; done < /lib/qtest/load.list
/bin/busybox umount /proc
[ ! -e /qtest-mark ] || { read -r m < /qtest-mark; echo "QTEST info the slot's ramdisk is marked $m"; }
exec /init
SH
	chmod 755 "$O/shimk/qtest-init"
	(cd "$O/shimk" && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet | gzip -9n) > "$O/shimk.cpio.gz"
	read -r _ a1 _ <<EOF
$(slot 1)
EOF
	read -r _ a2 _ <<EOF
$(slot 2)
EOF
	NEXT=1
	# start:slot the boot loader must choose:how it ends:the ramdisk's mark
	for s in 1:1:: 2:2::B 3:1::B 4:2:hang:C 5:1::B 6:1::B 7:2:cut:D 8:1::B; do
		IFS=: read -r n want how mark <<EOF
$s
EOF
		got=$NEXT
		kstart "$n" "$got" "$how"
		same "$n" "the boot loader started slot $want" [ "$got" = "$want" ]
		[ -z "$mark" ] || has "kern$n" "the slot's ramdisk is marked $mark" "the ramdisk is the one installed as $mark"
		read -r i1 h1 m1 <<EOF
$(slot 1)
EOF
		read -r i2 h2 m2 <<EOF
$(slot 2)
EOF
		case $n in
		1) b=$(candidate_of 1 B)
		   same 1 "slot 1's bytes are unchanged" [ "$h1" = "$a1" ]
		   same 1 "slot 2 holds the candidate ($i2)" [ -n "$b" -a "$i2" = "$b" -a "$h2" != "$a2" ] ;;
		2) b1=$h1
		   same 2 "slot 1 holds the accepted image ($i1), byte for byte the one tried from slot 2" [ "$i1" = "$b" -a "$m1" = "$m2" ] ;;
		3) c=$(candidate_of 3 C)
		   same 3 "slot 1's bytes are unchanged" [ "$h1" = "$b1" ]
		   same 3 "slot 2 holds the candidate C ($i2)" [ -n "$c" -a "$i2" = "$c" ] ;;
		6) d=$(candidate_of 6 D)
		   same 6 "slot 1's bytes are unchanged" [ "$h1" = "$b1" ]
		   same 6 "slot 2 holds the candidate D ($i2)" [ -n "$d" -a "$i2" = "$d" ] ;;
		*) same "$n" "slot 1's bytes are unchanged" [ "$h1" = "$b1" ] ;;
		esac
		# every start the guest is meant to finish says so
		case $n in
		4) same 4 "the initramfs never finished: no try was taken" lacks kern4 'kernel trial of image' ;;
		8) has kern8 'QTEST kernel test done' "the kernel test ran to the end" ;;
		*) has "kern$n" "QTEST kernel phase $((n < 4 ? n : n - 1)) done" "the guest's checks of this start ran to their end" ;;
		esac
		case $n in 2|7) has "kern$n" "kernel trial of image .*: its try taken" "the initramfs took the trial's try" ;; esac
	done
	docker run --rm --privileged -v "$O":/o -v "$C":/c.sh:ro "$ALPINE" sh /c.sh kern > "$O/kerncheck.log" 2>&1 ||
		echo "QTEST FAIL after the kernel switches: the disk check ran" >> "$O/kerncheck.log"
	own
	cat "$O/kerncheck.log"
}

case $what in
memory) memory ;;
first-start) first_start ;;
hibernate) first_start; hibernate ;;
update) first_start; update ;;
kernel) first_start; kernel_switch ;;
all) memory; first_start; hibernate; kernel_switch; update ;;
esac
pass=$(cat "$O"/*.log | grep -ac '^QTEST ok' || true)
fail=$(cat "$O"/*.log | grep -ac '^QTEST FAIL' || true)
t0=$T0; tock total
echo "test-reader-qemu ($what): $pass ok, $fail FAIL (generic kernel $KREL, not the Reader's)"
[ "$fail" = 0 ] && [ "$pass" -gt 0 ]
