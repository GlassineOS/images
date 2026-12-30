#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The privileged half of scripts/pool-image: runs in its container (Alpine, as root),
# never on the host. Loop devices on a tmpfs for the scratch file system; no block device
# of the host is opened.
#
# The pool image is built to be BYTE-REPRODUCIBLE: the same inputs (the base's and the
# modules' streams, the boot files, boot's commit, the size margin, the btrfs-progs of the
# image) give the same pool.img. The kernel can't do that (it stamps times, orders
# writeback and assigns inode sequence numbers as it goes), so it only reads here: the
# streams are received on a scratch file system, boot's `glassine-deploy init` lays it
# out, and the trees are copied out to a plain directory. mkfs.btrfs --rootdir makes the
# pool image from that directory in user space, with its clock fixed at
# SOURCE_DATE_EPOCH and its UUIDs from a seed (scripts/pool-image-shim.c, LD_PRELOAD), and
# scripts/btrfs-patch-roots.py gives the two read-only subvolumes their received UUIDs
# (docs/artifacts.md, "Reproducible base").
#
# Mounts: /a (the artifacts folder, ro), /b (GlassineOS/boot's checkout, ro), /s (scripts/,
# ro), /o (the staging directory, where every output goes). Environment, set by pool-image:
#   BASE      the base id                   RUUID    its received UUID (the base record)
#   STREAM    its full stream, under /a     RELEASE  the kernel release (modules/<RELEASE>)
#   MSTREAM   the modules stream, under /a  MARGIN   bytes left free beyond what is allocated
#   BOOTFILES the base's boot/ files, paths under /a (boot/dtb/<device>@<id>.dtb, boot/initramfs/
#             <commit12>@<id>.cpio.gz, each with its .manifest), checked by pool-image
#   LOADERPART  with a value: the bytes of the raw boot partition's first contents, made
#             from the base's loader by /s/loader-partition.sh with /board.conf (mounted, ro)
#   IMG       the largest pool tried (the first try is the streams' size + 256 MiB)
#   TMPFS     tmpfs size                    HOST_UID, HOST_GID  owner of the outputs
#   SOURCE_DATE_EPOCH  every time stamp the build makes (pool-image: midnight UTC of the
#             base id's date; one tree is one base id, so it is the same for every build)
# Outputs in /o: pool.img, result (key=value: size, sha256, used_*, keep_updates,
# min_partition_bytes, fsid).
set -eu
W=/w
P=$W/p		# the scratch file system, mounted: the streams are received here, boot's init lays it out
R=$W/r		# the plain directory the pool image is made from
V=$W/v		# a made pool image, mounted read-only to read it back
say() { echo "pool-image: $*"; }
die() { echo "pool-image: FAIL: $*" >&2; exit 1; }
up() { cut -d' ' -f1 /proc/uptime; }
T0=$(up); t0=$T0
tick() { t0=$(up); }
tock() { awk -v a="$t0" -v b="$(up)" -v n="$1" 'BEGIN { printf "time %-26s %6.2f s\n", n, b - a }'; }
res() { echo "$1=$2" >> /o/result; }
MIB=1048576
[ -n "${SOURCE_DATE_EPOCH:-}" ] || die "no SOURCE_DATE_EPOCH"
export SOURCE_DATE_EPOCH

cleanup() {
	set +e
	for m in $V $P; do mountpoint -q $m 2>/dev/null && umount $m; done
	mountpoint -q $W && umount $W
	chown -R "$HOST_UID:$HOST_GID" /o 2>/dev/null
}
trap cleanup EXIT

tick
apk add -q --no-progress btrfs-progs zstd rsync python3 gcc musl-dev >/dev/null || die "apk add failed"
for i in $(seq 0 31); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
mkdir -p $W && mount -t tmpfs -o size="$TMPFS" tmpfs $W
: > /o/result
gcc -shared -fPIC -O1 -o $W/shim.so /s/pool-image-shim.c || die "building the LD_PRELOAD shim failed"
tock "container setup"
say "$(mkfs.btrfs --version | head -n 1), source date $SOURCE_DATE_EPOCH"

ruuid() { btrfs subvolume show "$1" | sed -n 's/^[[:space:]]*Received UUID:[[:space:]]*//p'; }
stransid() { btrfs subvolume show "$1" | sed -n 's/^[[:space:]]*Send transid:[[:space:]]*//p'; }
is_ro() { [ "$(btrfs property get -ts "$1" ro)" = ro=true ]; }
super() { btrfs inspect-internal dump-super "$1" | awk -v k="$2" '$1 == k { print $2; exit }'; }
man() { python3 -I /s/tree-manifest.py "$1" > "$2"; }
# receive STREAM DIR NAME: one read-only subvolume with a received UUID, named NAME
receive() {
	before=$(ls "$2" | wc -l)
	zstd -dc "$1" | btrfs -q receive "$2" || die "receive $1 failed"
	[ "$(ls "$2" | wc -l)" = $((before + 1)) ] || die "$1: not exactly one subvolume"
	[ -d "$2/$3" ] || die "$1: the subvolume is not named $3"
	is_ro "$2/$3" || die "$1: received $3 is not read-only"
}
# layout_ok: what boot's init lays out, the base and the modules, nothing more in bases/ and modules/
layout_ok() {
	[ "$(ls $V/bases)" = "$BASE" ] || die "bases/ holds $(ls $V/bases | tr '\n' ' '), not only $BASE"
	[ "$(ls $V/modules)" = "$RELEASE" ] || die "modules/ holds $(ls $V/modules | tr '\n' ' '), not only $RELEASE"
	is_ro $V/bases/"$BASE" || die "bases/$BASE is not read-only"
	is_ro $V/modules/"$RELEASE" || die "modules/$RELEASE is not read-only"
	[ "$(ruuid $V/bases/"$BASE")" = "$RUUID" ] || die "bases/$BASE: received UUID $(ruuid $V/bases/"$BASE"), the base record says $RUUID"
	[ "$(ruuid $V/modules/"$RELEASE")" = "$MRUUID" ] || die "modules/$RELEASE: received UUID $(ruuid $V/modules/"$RELEASE"), the received stream gave $MRUUID"
	[ -f $V/state/format ] || die "no state/format"
	[ -e $V/state/install ] || die "no install marker state/install"
	# boot/: exactly the base's boot files, each the build's bytes
	have=$(cd $V && find boot -type f | sort | tr '\n' ' ')
	want=$(printf '%s\n' $BOOTFILES | sort | tr '\n' ' ')
	[ "$have" = "$want" ] || die "boot/ holds $have, not $want"
	for f in $BOOTFILES; do cmp -s "/a/$f" "$V/$f" || die "$f in the pool is not the build's"; done
}

# --- 1. the scratch file system: boot's layout, the base and the modules received
tick
[ -f /b/sbin/glassine-deploy ] && [ -f /b/lib/glassine-state.sh ] || die "/b is not a GlassineOS/boot checkout"
printf '# pool-image: no configuration\n' > $W/deploy.conf
mkdir $P $R $V $W/bin
# init's install marker has the date in it: the source date, not the clock
printf '#!/bin/sh\nexec /bin/date -d @%s "$@"\n' "$SOURCE_DATE_EPOCH" > $W/bin/date; chmod 755 $W/bin/date
truncate -s "$IMG" $W/s.img
mkfs.btrfs -q $W/s.img || die "mkfs.btrfs (scratch) failed"
mount -o loop,noatime,compress=zstd $W/s.img $P || die "mounting the scratch file system failed"
# the layout: boot's own verb, on the empty, mounted file system (docs/artifacts.md, Releases)
rc=0
PATH=$W/bin:$PATH GLASSINE_DEPLOY_LIB=/b/lib/glassine-state.sh GLASSINE_DEPLOY_CONF=$W/deploy.conf \
	sh /b/sbin/glassine-deploy init $P --install-marker || rc=$?
[ $rc = 0 ] || die "boot's 'glassine-deploy init $P --install-marker' failed (exit $rc): this boot commit has no init verb, or it refused the pool"
for d in bases modules state; do [ -d $P/$d ] || die "init made no $d/"; done
[ -f $P/state/format ] || die "init wrote no state/format"
[ -e $P/state/install ] || die "init wrote no install marker state/install"
receive "/a/$STREAM" $P/bases "$BASE"
receive "/a/$MSTREAM" $P/modules "$RELEASE"
[ "$(ruuid $P/bases/"$BASE")" = "$RUUID" ] || die "the received base has the UUID $(ruuid $P/bases/"$BASE"), the base record says $RUUID"
MRUUID=$(ruuid $P/modules/"$RELEASE"); [ -n "$MRUUID" ] || die "modules/$RELEASE has no received UUID"
BST=$(stransid $P/bases/"$BASE"); MST=$(stransid $P/modules/"$RELEASE")
case "$BST$MST" in ''|*[!0-9]*) die "no send transid from btrfs subvolume show ($BST, $MST)" ;; esac
say "state/format: $(cat $P/state/format | tr '\n' ' ')"
[ ! -f $P/state/kernel ] || say "state/kernel: $(cat $P/state/kernel | tr '\n' ' ')"
man $P/bases/"$BASE" $W/base.man; man $P/modules/"$RELEASE" $W/modules.man
tock "scratch: init + receive"
if [ -n "${LOADERPART:-}" ]; then
	tick
	sh /s/loader-partition.sh /b /board.conf "$P/bases/$BASE/usr/share/glassine/loader" "$LOADERPART" /o/loader-partition.img ||
		die "the loader partition's contents were not made"
	tock "loader partition"
fi

# --- 2. the plain directory: the same trees, owner and mode as they are, the times of the
# streams' files; what boot's init and this script made gets the source date
tick
install -d -m 755 -o 0 -g 0 $R $R/bases $R/modules
rsync -aHAX --numeric-ids $P/bases/"$BASE"/ $R/bases/"$BASE"/
rsync -aHAX --numeric-ids $P/modules/"$RELEASE"/ $R/modules/"$RELEASE"/
rsync -aHAX --numeric-ids $P/state/ $R/state/
for f in $BOOTFILES; do
	install -d -m 755 -o 0 -g 0 "$R/${f%/*}"
	install -m 644 -o 0 -g 0 "/a/$f" "$R/$f"
done
umount $P; rm -f $W/s.img
touch -h -d @"$SOURCE_DATE_EPOCH" $R $R/bases $R/modules
find $R/state $R/boot -exec touch -h -d @"$SOURCE_DATE_EPOCH" {} +
tock "stage the tree"

# --- 3. the pool image, in user space
# UUIDs and times come from the base and the kernel release, never from a random source
SEED="$BASE $RELEASE"
uuid_of() { printf '%s %s' "$1" "$SEED" | sha256sum | cut -c1-32 | sed -E 's/(.{8})(.{4})(.{4})(.{4})(.{12})/\1-\2-\3-\4-\5/'; }
FSID=$(uuid_of fsid); DEVUUID=$(uuid_of device)
# mk OUT SIZE SUBVOL...: a file system of SIZE bytes (shrunk to what it holds when it is
# larger) from $R; SUBVOL = a path under $R made a read-only subvolume. Not-fitting: 1.
mk() {
	out=$1 sz=$2; shift 2
	sv=''; for x in "$@"; do sv="$sv --subvol ro:$x"; done
	# the directories moving things in and out of $R touched, and the subvolumes' top
	# directories (their time is when they were received)
	touch -h -d @"$SOURCE_DATE_EPOCH" $R $R/bases $R/modules; for x in "$@"; do touch -h -d @"$SOURCE_DATE_EPOCH" "$R/$x"; done
	rm -f $out; truncate -s "$sz" $out
	UUID_SEED=$SEED LD_PRELOAD=$W/shim.so mkfs.btrfs -q -f -U "$FSID" --device-uuid "$DEVUUID" \
		--rootdir $R --compress zstd --shrink $sv $out > $W/mkfs.log 2>&1 || {
		grep -q -i "no space\|ENOSPC\|too small\|not enough" $W/mkfs.log && return 1
		cat $W/mkfs.log >&2; die "mkfs.btrfs --rootdir failed"; }
}
# the used bytes of the file system (data + metadata + system, as the superblock counts them)
used_of() { super "$1" bytes_used; }
# the layout alone, the layout and the base, the whole: what each part adds
mv $R/bases/"$BASE" $W/hold-base; mv $R/modules/"$RELEASE" $W/hold-mod
mk $W/e.img $((256 * MIB)) || die "the layout alone does not fit in 256 MiB"
U0=$(used_of $W/e.img)
mv $W/hold-base $R/bases/"$BASE"
raw=$(( $(zstd -dc "/a/$STREAM" | wc -c) + $(zstd -dc "/a/$MSTREAM" | wc -c) ))
size=$(( (raw + 256 * MIB + MIB - 1) / MIB * MIB ))
say "streams: $raw bytes uncompressed; first try $((size / MIB)) MiB"
until mk $W/b.img $size bases/"$BASE"; do
	say "base: did not fit in $((size / MIB)) MiB"
	size=$((size * 2))
	[ $size -le "$IMG" ] || die "the base and the modules don't fit in $IMG bytes"
done
U1=$(used_of $W/b.img); rm -f $W/b.img
mv $W/hold-mod $R/modules/"$RELEASE"
until mk $W/pool.img $size bases/"$BASE" modules/"$RELEASE"; do
	say "did not fit in $((size / MIB)) MiB"
	size=$((size * 2))
	[ $size -le "$IMG" ] || die "the base and the modules don't fit in $IMG bytes"
done
U2=$(used_of $W/pool.img)
rm -f $W/e.img
tock "mkfs --rootdir"

# the subvolumes are the streams' received ones
tick
python3 -I /s/btrfs-patch-roots.py $W/pool.img "$BASE=$RUUID,$BST" "$RELEASE=$MRUUID,$MST" || die "btrfs-patch-roots failed"
tock "received UUIDs"

# --- 4. what mkfs --shrink left is what the pool holds: add MARGIN, a whole MiB (at least 256 MiB);
# the first start grows the file system to the partition
tick
alloc=$(super $W/pool.img total_bytes)
[ -n "$alloc" ] || die "no total_bytes in the superblock"
size=$(( (alloc + MARGIN + MIB - 1) / MIB * MIB ))
[ $size -ge $((256 * MIB)) ] || size=$((256 * MIB))	# the kernel refuses a smaller btrfs
truncate -s "$size" $W/pool.img
UUID_SEED=$SEED LD_PRELOAD=$W/shim.so btrfs -q filesystem resize --offline "$size" $W/pool.img || die "resize to $size failed"
[ "$(super $W/pool.img total_bytes)" = "$size" ] || die "total_bytes $(super $W/pool.img total_bytes) after the resize, not $size"
btrfs inspect-internal dump-super $W/pool.img | grep -q MIXED_GROUPS && die "mixed block groups"
btrfs check --readonly $W/pool.img > $W/check.log 2>&1 || { tail -20 $W/check.log >&2; die "btrfs check failed"; }
tock "margin + check"

# keep_updates: how many base updates the device keeps (GlassineOS/boot spec 007), as its
# glassine-deploy reads it: KEEP_UPDATES in the base's /etc/glassine/deploy.conf, which
# the device's package derives from its description's [data_partition] keep_updates
# (installer spec 002 FR-018c; on a PC the device stage derives it from the same
# description, scripts/keep-updates.sh). Read as text, the
# last assignment; missing or not a whole number of 1 or more: 1, as glassine-deploy.
keep_of() {
	_k=$(sed -n 's/^[[:space:]]*KEEP_UPDATES=//p' "$1" 2>/dev/null | tail -n 1 | sed "s/[[:space:]]*\(#.*\)\{0,1\}\$//; s/^[\"']//; s/[\"']\$//")
	case "$_k" in ''|*[!0-9]*|0*) echo 1 ;; *) echo "$_k" ;; esac
}

# --- 5. read back what the installer writes: mounted read-only, the same layout, the same trees
tick
mount -o loop,ro $W/pool.img $V
layout_ok
man $V/bases/"$BASE" $W/img-base.man; man $V/modules/"$RELEASE" $W/img-modules.man
cmp -s $W/base.man $W/img-base.man || { diff $W/base.man $W/img-base.man | head -20 >&2; die "bases/$BASE in the image is not the received tree"; }
cmp -s $W/modules.man $W/img-modules.man || { diff $W/modules.man $W/img-modules.man | head -20 >&2; die "modules/$RELEASE in the image is not the received tree"; }
keep=$(keep_of "$V/bases/$BASE/etc/glassine/deploy.conf")
umount $V
tock "read back"
say "the base keeps $keep update(s) (KEEP_UPDATES in its /etc/glassine/deploy.conf, else 1)"

# min_partition_bytes (GlassineOS/installer spec 002, FR-019a): one base as received
# (its used bytes) + 64 MiB for each of keep_updates kept updates + the modules, x 1.25,
# at least 1 GiB, rounded up to a whole MiB; never below the image itself
ub=$((U1 - U0)); um=$((U2 - U1))
min=$(( (ub + keep * 64 * MIB + um) * 5 / 4 ))
[ $min -ge $((1024 * MIB)) ] || min=$((1024 * MIB))
min=$(( (min + MIB - 1) / MIB * MIB ))
[ $min -ge "$size" ] || min=$size
tick
mv $W/pool.img /o/pool.img
res size "$size"
res sha256 "$(sha256sum /o/pool.img | cut -c1-64)"
res used_empty "$U0"; res used_base "$ub"; res used_modules "$um"
res keep_updates "$keep"
res min_partition_bytes "$min"
res fsid "$(super /o/pool.img fsid)"
tock "hash"
say "pool image: $size bytes ($((size / MIB)) MiB), base $ub B, modules $um B used; min partition $min B"
t0=$T0; tock "pool-image (container)"
