#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# scripts/kernel.sh for a kernel stage that names its architecture and image
# (stages/kernel-<kernel>/kernel: arch, cross, image), today 32-bit ARM and its zImage.
# The record, the release name and cfg6 are kernel.sh's; its comments explain the steps.
# A script of its own because kernel.sh is part of the registry keys of the published
# arm64 kernels: a change there rebuilds them all. Merge the two with a change that
# rebuilds those anyway.
#
#   kernel-arm.sh build   /out/modules/<release>/ (the image, the modules, depmod's files,
#                         firmware/, kernel.manifest with image=<its name>)
#   kernel-arm.sh dtb     /out/boot/dtb/<device>@<id>.dtb + .manifest
#
# Mounts: /src/linux, /run/stage, /run/features, /cache (build), /run/target (dtb).
# Environment: REPO, COMMIT, BUILDER (build), DEVICE (dtb), JOBS.
set -eu
S=/src/linux
# The tree layout version (part of cfg6): as in kernel.sh, for this script's trees
LAYOUT=1
die() { echo "kernel-arm.sh: $*" >&2; exit 1; }
val() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
sha() { sha256sum "$1" | cut -c1-64; }
c12() { printf '%.12s' "$1"; }
settle() { chmod -R u=rwX,go=rX "$1"; find "$1" -exec touch -h -d @0 {} +; }

check_source() {
	head=$(git -C $S rev-parse HEAD) || die "$S is not a git checkout"
	[ "$head" = "$COMMIT" ] || die "the source is at $head, the pin is $COMMIT"
	[ -z "$(git -C $S --no-optional-locks status --porcelain)" ] || die "the source tree has changes"
}

stage() {
	ARCH=$(val arch /run/stage/kernel)
	CROSS=$(val cross /run/stage/kernel)
	IMAGE=$(val image /run/stage/kernel)
	DEFCONFIG=$(val defconfig /run/stage/kernel)
	[ -n "$ARCH" ] && [ -n "$CROSS" ] && [ -n "$IMAGE" ] && [ -n "$DEFCONFIG" ] \
		|| die "/run/stage/kernel: arch, cross, image and defconfig are required"
	[ "$IMAGE" = zImage ] || die "/run/stage/kernel: image=$IMAGE; this script packages a zImage"
}

fragment_path() {
	set -- "$S/kernel/configs/$1" "$S/arch/$ARCH/configs/$1"
	if [ -f "$1" ] && [ -f "$2" ]; then die "fragment $(basename "$1") is in kernel/configs and arch/$ARCH/configs"
	elif [ -f "$1" ]; then echo "$1"
	elif [ -f "$2" ]; then echo "$2"
	else die "no fragment $(basename "$1") in kernel/configs or arch/$ARCH/configs"; fi
}

check_fragments() {
	cfg=$1; shift
	bad=0
	for f in "$@"; do
		grep -E '^(CONFIG_[A-Z0-9_]+=|# CONFIG_[A-Z0-9_]+ is not set)' "$f" | sed "s|^|$(basename "$f") |"
	done | grep -v ' CONFIG_LOCALVERSION=' \
		| awk '{ f = $1; l = substr($0, length(f) + 2)
		         s = l ~ /^# / ? $3 : substr(l, 1, index(l, "=") - 1)
		         if (!(s in w)) o[++n] = s; w[s] = l; src[s] = f }
		       END { for (i = 1; i <= n; i++) print src[o[i]], w[o[i]] }' > /tmp/want
	while read -r f l; do
		case $l in
		'# '*) s=${l#\# }; s=${s%% *}
			git -C $S grep -qE "^[[:space:]]*(menu)?config ${s#CONFIG_}[[:space:]]*\$" -- '*Kconfig*' \
				|| { echo "kernel-arm.sh: $f: no symbol ${s#CONFIG_} in the source's Kconfig files" >&2; false; } \
				&& ! grep -q "^$s=" "$cfg" ;;
		*) grep -qxF "$l" "$cfg" ;;
		esac || { echo "kernel-arm.sh: $f: option not applied: $l" >&2; bad=1; }
	done < /tmp/want
	return $bad
}

# the zImage carries its release inside its gzip payload
says_release() {
	python3 - "$1" "$2" <<-'EOF'
	import sys, zlib
	image, want = open(sys.argv[1], 'rb').read(), b'Linux version ' + sys.argv[2].encode() + b' '
	i = image.find(b'\x1f\x8b\x08')
	while i >= 0:
	    try:
	        if want in zlib.decompressobj(31).decompress(image[i:]):
	            sys.exit(0)
	    except zlib.error:
	        pass
	    i = image.find(b'\x1f\x8b\x08', i + 1)
	sys.exit(1)
	EOF
}

build() {
	check_source
	stage
	flavor=$(val flavor /run/stage/kernel)
	fragments=$(val fragments /run/stage/kernel)
	[ -n "$flavor" ] || die "/run/stage/kernel: flavor is required"
	echo "$BUILDER" | grep -qE '^[^@[:space:]]+@sha256:[0-9a-f]{64}$' \
		|| die "BUILDER is not <image>@sha256:<digest>: $BUILDER"
	fw=$(cd /run/firmware && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while read -r f; do
		printf '%s@%.16s ' "$f" "$(sha "$f")"; done)
	fw=${fw% }
	mkdir -p /cache/src /cache/obj
	rsync -rlpc --delete --exclude=/.git $S/ /cache/src/
	KBUILD_BUILD_TIMESTAMP=$(TZ=UTC git -C $S log -1 --format=%cd --date=format-local:'%a %b %d %H:%M:%S UTC %Y')
	export KBUILD_BUILD_USER=glassine KBUILD_BUILD_HOST=images KBUILD_BUILD_VERSION=1 KBUILD_BUILD_TIMESTAMP
	M="make --no-print-directory -C /cache/src O=/cache/obj ARCH=$ARCH CROSS_COMPILE=$CROSS"
	# shellcheck disable=SC2086
	$M -s $DEFCONFIG $fragments >/dev/null
	{ cat /run/stage/build.config; echo 'CONFIG_LOCALVERSION=""'
	  echo '# CONFIG_LOCALVERSION_AUTO is not set'; } >> /cache/obj/.config
	$M -s olddefconfig >/dev/null
	ok=0
	paths=
	for f in $fragments; do paths="$paths $(fragment_path "$f")"; done
	# shellcheck disable=SC2086
	check_fragments /cache/obj/.config $paths /run/stage/build.config || ok=1
	grep -qx 'CONFIG_LOCALVERSION=""' /cache/obj/.config || ok=1
	! grep -q '^CONFIG_LOCALVERSION_AUTO=' /cache/obj/.config || ok=1
	[ $ok = 0 ] || die "the configuration isn't what the fragments ask for"
	cfg6=$({ cat /cache/obj/.config; printf 'builder=%s\nfirmware=%s\nlayout=%s\n' "$BUILDER" "$fw" "$LAYOUT"; } \
		| sha256sum | cut -c1-6)
	lv="-$flavor.$cfg6-g$(c12 "$COMMIT")"
	rel="$($M -s kernelversion)$lv"
	$M -s -j"${JOBS:-$(nproc)}" LOCALVERSION="$lv" "$IMAGE" modules
	got=$($M -s LOCALVERSION="$lv" kernelrelease)
	[ "$got" = "$rel" ] || die "the kernel calls itself $got, expected $rel"
	o=/out/modules/$rel
	rm -rf /tmp/mod /out
	mkdir -p "$o"
	$M -s LOCALVERSION="$lv" INSTALL_MOD_PATH=/tmp/mod INSTALL_MOD_STRIP=1 modules_install >/dev/null
	rm -f "/tmp/mod/lib/modules/$rel/build" "/tmp/mod/lib/modules/$rel/source"
	cp -a "/tmp/mod/lib/modules/$rel/." "$o/"
	cp "/cache/obj/arch/$ARCH/boot/$IMAGE" "$o/$IMAGE"
	chmod 644 "$o/$IMAGE"	# the build makes it executable; every file of the tree is 0644
	says_release "$o/$IMAGE" "$rel" || die "$IMAGE doesn't say Linux version $rel"
	mkdir -p "$o/firmware"
	cp -R /run/firmware/. "$o/firmware/"
	[ -z "$(find "$o" ! -type f ! -type d)" ] \
		|| die "modules/$rel has entries that are neither files nor directories: $(find "$o" ! -type f ! -type d | head -n 3)"
	ms=$(cd "$o" && find . -path ./firmware -prune -o -type f ! -path "./$IMAGE" -print \
		| sed 's|^\./||' | LC_ALL=C sort | while read -r f; do printf '%s %s\n' "$f" "$(sha "$f")"; done \
		| sha256sum | cut -c1-64)
	[ -r /run/features/kernel-features ] || die "no feature table in /run/features"
	feat=$(sh /run/features/glassine-kernel-features derive /run/features/kernel-features /cache/obj/.config) \
		|| die "the feature table doesn't derive from the .config"
	cat > "$o/kernel.manifest" <<-EOF
	format=1
	release=$rel
	source=$REPO@$COMMIT
	image=$IMAGE
	builder=$BUILDER
	layout=$LAYOUT
	config_sha256=$(sha /cache/obj/.config)
	image_sha256=$(sha "$o/$IMAGE")
	modules_sha256=$ms
	firmware=$fw
	$feat
	EOF
	rm -rf /tmp/mod /tmp/want
	settle /out
	echo "kernel-arm.sh: $rel: $(find "$o" -name '*.ko*' | wc -l) modules, $IMAGE $(stat -c %s "$o/$IMAGE") bytes"
	cat "$o/kernel.manifest"
}

dtb() {
	check_source
	stage
	dts=$(val dts /run/target/target)
	[ -n "$dts" ] || die "/run/target/target has no dts"
	rm -rf /out
	mkdir -p /out/boot/dtb
	M="make -s --no-print-directory -C $S O=/tmp/dtb-obj ARCH=$ARCH CROSS_COMPILE=$CROSS"
	$M "$DEFCONFIG" >/dev/null
	$M -j"${JOBS:-$(nproc)}" "$dts.dtb"
	id=$DEVICE@$(sha "/tmp/dtb-obj/arch/$ARCH/boot/dts/$dts.dtb" | cut -c1-16)
	cp "/tmp/dtb-obj/arch/$ARCH/boot/dts/$dts.dtb" "/out/boot/dtb/$id.dtb"
	printf 'format=1\ndevice=%s\nsha256=%s\n' "$DEVICE" "$(sha "/out/boot/dtb/$id.dtb")" > "/out/boot/dtb/$id.manifest"
	rm -rf /tmp/dtb-obj
	settle /out
	echo "kernel-arm.sh: $id.dtb from $(c12 "$COMMIT")"
}

case ${1:-} in
build|dtb) "$1" ;;
*) die "usage: kernel-arm.sh build|dtb" ;;
esac
