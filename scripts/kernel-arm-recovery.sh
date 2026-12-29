#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# scripts/kernel-arm.sh for a 32-bit ARM recovery kernel (stages/kernel-<kernel>recovery):
# everything built in, no modules, no firmware, as scripts/kernel.sh does with modules=no.
# A script of its own because kernel-arm.sh is part of the registry key of the published
# system kernel: a change there rebuilds it. The record, the release name and cfg6 are
# kernel.sh's; its comments explain the steps.
#
#   kernel-arm-recovery.sh build   /out/modules/<release>/ (zImage, an EFI stub;
#                                  modules.builtin, modules.builtin.modinfo, an empty
#                                  firmware/, kernel.manifest)
#
# Mounts: /src/linux, /run/stage, /run/features, /cache. Environment: REPO, COMMIT,
# BUILDER, JOBS.
set -eu
S=/src/linux
LAYOUT=1
die() { echo "kernel-arm-recovery.sh: $*" >&2; exit 1; }
val() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
sha() { sha256sum "$1" | cut -c1-64; }
c12() { printf '%.12s' "$1"; }

# the zImage carries its release inside its compressed payload (xz)
says_release() {
	python3 - "$1" "$2" <<-'PY'
	import lzma, sys
	image, want = open(sys.argv[1], 'rb').read(), b'Linux version ' + sys.argv[2].encode() + b' '
	i = image.find(b'\xfd7zXZ\x00')
	while i >= 0:
	    try:
	        if want in lzma.LZMADecompressor().decompress(image[i:]):
	            sys.exit(0)
	    except lzma.LZMAError:
	        pass
	    i = image.find(b'\xfd7zXZ\x00', i + 1)
	sys.exit(1)
	PY
}

# every line of build.config in the final configuration
check_config() {
	cfg=$1 bad=0
	grep -E '^(CONFIG_[A-Z0-9_]+=|# CONFIG_[A-Z0-9_]+ is not set)' /run/stage/build.config > /tmp/want
	while read -r l; do
		case $l in
		'# '*) s=${l#\# }; s=${s%% *}
			git -C $S grep -qE "^[[:space:]]*(menu)?config ${s#CONFIG_}[[:space:]]*\$" -- '*Kconfig*' \
				|| { echo "kernel-arm-recovery.sh: no symbol ${s#CONFIG_} in the source's Kconfig files" >&2; false; } \
				&& ! grep -q "^$s=" "$cfg" ;;
		*) grep -qxF "$l" "$cfg" ;;
		esac || { echo "kernel-arm-recovery.sh: option not applied: $l" >&2; bad=1; }
	done < /tmp/want
	return $bad
}

build() {
	head=$(git -C $S rev-parse HEAD) || die "$S is not a git checkout"
	[ "$head" = "$COMMIT" ] || die "the source is at $head, the pin is $COMMIT"
	[ -z "$(git -C $S --no-optional-locks status --porcelain)" ] || die "the source tree has changes"
	flavor=$(val flavor /run/stage/kernel)
	defconfig=$(val defconfig /run/stage/kernel)
	ARCH=$(val arch /run/stage/kernel)
	CROSS=$(val cross /run/stage/kernel)
	[ -n "$flavor" ] && [ -n "$defconfig" ] && [ -n "$ARCH" ] && [ -n "$CROSS" ] \
		|| die "/run/stage/kernel: flavor, defconfig, arch and cross are required"
	[ "$(val image /run/stage/kernel)" = zImage ] || die "/run/stage/kernel: image is zImage"
	[ "$(val modules /run/stage/kernel)" = no ] || die "/run/stage/kernel: modules=no"
	[ -z "$(val fragments /run/stage/kernel)" ] || die "/run/stage/kernel: fragments aren't supported here"
	echo "$BUILDER" | grep -qE '^[^@[:space:]]+@sha256:[0-9a-f]{64}$' \
		|| die "BUILDER is not <image>@sha256:<digest>: $BUILDER"
	mkdir -p /cache/src /cache/obj
	rsync -rlpc --delete --exclude=/.git $S/ /cache/src/
	KBUILD_BUILD_TIMESTAMP=$(TZ=UTC git -C $S log -1 --format=%cd --date=format-local:'%a %b %d %H:%M:%S UTC %Y')
	export KBUILD_BUILD_USER=glassine KBUILD_BUILD_HOST=images KBUILD_BUILD_VERSION=1 KBUILD_BUILD_TIMESTAMP
	M="make --no-print-directory -C /cache/src O=/cache/obj ARCH=$ARCH CROSS_COMPILE=$CROSS"
	$M -s "$defconfig" >/dev/null
	# every module of the defconfig left out (with MODULES off, kconfig would build each
	# one in) before build.config builds in what it names
	sed -i -E 's/^(CONFIG_[A-Za-z0-9_]+)=m$/# \1 is not set/' /cache/obj/.config
	{ cat /run/stage/build.config; echo 'CONFIG_LOCALVERSION=""'
	  echo '# CONFIG_LOCALVERSION_AUTO is not set'; } >> /cache/obj/.config
	$M -s olddefconfig >/dev/null
	ok=0
	check_config /cache/obj/.config || ok=1
	grep -qx 'CONFIG_LOCALVERSION=""' /cache/obj/.config || ok=1
	! grep -q '=m$' /cache/obj/.config || { echo "kernel-arm-recovery.sh: still a module: $(grep '=m$' /cache/obj/.config | head -n 3)" >&2; ok=1; }
	[ $ok = 0 ] || die "the configuration isn't what build.config asks for"
	cfg6=$({ cat /cache/obj/.config; printf 'builder=%s\nfirmware=\nlayout=%s\n' "$BUILDER" "$LAYOUT"; } \
		| sha256sum | cut -c1-6)
	lv="-$flavor.$cfg6-g$(c12 "$COMMIT")"
	rel="$($M -s kernelversion)$lv"
	$M -s -j"${JOBS:-$(nproc)}" LOCALVERSION="$lv" zImage
	got=$($M -s LOCALVERSION="$lv" kernelrelease)
	[ "$got" = "$rel" ] || die "the kernel calls itself $got, expected $rel"
	rm -rf /out
	o=/out/modules/$rel
	mkdir -p "$o/firmware"
	cp /cache/obj/modules.builtin /cache/obj/modules.builtin.modinfo "$o/"
	cp "/cache/obj/arch/$ARCH/boot/zImage" "$o/zImage"
	chmod 644 "$o/zImage"
	says_release "$o/zImage" "$rel" || die "zImage doesn't say Linux version $rel"
	# an EFI stub starts with the PE signature MZ
	[ "$(head -c 2 "$o/zImage")" = MZ ] || die "zImage is not an EFI stub"
	ms=$(cd "$o" && find . -type f ! -path ./zImage -print | sed 's|^\./||' | LC_ALL=C sort \
		| while read -r f; do printf '%s %s\n' "$f" "$(sha "$f")"; done | sha256sum | cut -c1-64)
	[ -r /run/features/kernel-features ] || die "no feature table in /run/features"
	feat=$(sh /run/features/glassine-kernel-features derive /run/features/kernel-features /cache/obj/.config) \
		|| die "the feature table doesn't derive from the .config"
	cat > "$o/kernel.manifest" <<-M2
	format=1
	release=$rel
	source=$REPO@$COMMIT
	image=zImage
	builder=$BUILDER
	layout=$LAYOUT
	config_sha256=$(sha /cache/obj/.config)
	image_sha256=$(sha "$o/zImage")
	modules_sha256=$ms
	firmware=
	$feat
	M2
	rm -f /tmp/want
	chmod -R u=rwX,go=rX /out
	find /out -exec touch -h -d @0 {} +
	echo "kernel-arm-recovery.sh: $rel: zImage $(stat -c %s "$o/zImage") bytes"
	cat "$o/kernel.manifest"
}

case ${1:-} in
build) build ;;
*) die "usage: kernel-arm-recovery.sh build" ;;
esac
