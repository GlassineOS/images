#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# scripts/initramfs.sh for 32-bit ARM. GlassineOS/boot's build-initramfs.sh names musl's
# loader after `apk --print-arch`, and on armv7 Alpine the loader is ld-musl-armhf.so.1:
# the build stops with "no /lib/ld-musl-armv7.so.1". Until boot maps the name, an apk
# that answers --print-arch with the loader's name stands before the real one for that
# script; nothing else in it calls apk. Libraries that want libc.musl-armv7.so.1 get it
# from the loader itself (musl resolves every libc.* to itself).
# A second stand-in for chroot, only under BuildKit's own emulator (a host with no binfmt
# handler): the emulator isn't inside the new root, so what build-initramfs.sh runs there
# runs by that root's loader instead.
set -eu
[ -e /lib/ld-musl-armhf.so.1 ] || { echo "initramfs-armv7.sh: no /lib/ld-musl-armhf.so.1" >&2; exit 1; }
shim=$(mktemp -d)
cat > "$shim/apk" <<'SHIM'
#!/bin/sh
[ "$*" = --print-arch ] && { echo armhf; exit 0; }
exec /sbin/apk "$@"
SHIM
chmod +x "$shim/apk"
if [ -e /dev/.buildkit_qemu_emulator ]; then
	cat > "$shim/chroot" <<'SHIM'
#!/bin/sh
r=$1 p=$2; shift 2
exec "$r/lib/ld-musl-armhf.so.1" --library-path "$r/lib:$r/usr/lib" "$r$p" "$@"
SHIM
	chmod +x "$shim/chroot"
fi
PATH=$shim:$PATH sh /run/initramfs.sh
rm -rf "$shim"
