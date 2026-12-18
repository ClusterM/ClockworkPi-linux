#!/usr/bin/env bash
# Build the metapackage of one kernel flavor that Depends on linux-image-<KERNELRELEASE>
# and ships the /etc/kernel/{postinst,postrm}.d firmware hooks:
#   16k -> linux-image-clockworkpi     (CM5; the default)
#   4k  -> linux-image-clockworkpi-4k  (CM4 and CM5)
# The two metapackages Conflict/Replace each other (same hook paths): installing
# one switches the boot kernel flavor. @FLAVOR@ in the hooks is set to the flavor.
#
# Hooks belong here (stable package name), not in each versioned linux-image-*.deb:
# those packages must be co-installable, and dpkg forbids two packages owning the
# same path without Replaces. Putting the hooks in every image package caused:
#   trying to overwrite '/etc/kernel/postinst.d/zz-clockworkpi-rpi-firmware',
#   which is also in package linux-image-<older-release>
#
# Usage:
#   build-meta-package.sh <flavor> <KERNELRELEASE> <debian-version> <out-dir> [hooks-dir] [prev-apt-dir]
# Example:
#   build-meta-package.sh 16k 7.3.9-clockworkpi-cluster-16k 142 ./debs .github/kernel-hooks ./prev-apt

set -euo pipefail

if [[ $# -lt 4 || $# -gt 6 ]]; then
	echo "usage: $0 <flavor> <KERNELRELEASE> <debian-version> <out-dir> [hooks-dir] [prev-apt-dir]" >&2
	exit 2
fi

flavor="$1"
kernelrelease="$2"
debver="$3"
out_dir="$(readlink -f "$4")"
hooks_dir="${5:-}"
prev_apt="${6:-}"
mkdir -p "$out_dir"

case "$flavor" in
16k)
	pkg_name="linux-image-clockworkpi"
	other_meta="linux-image-clockworkpi-4k"
	summary="ClockworkPi / uConsole Raspberry Pi kernel, 16K pages (CM5)"
	boards=" This flavor uses 16K pages and boots on CM5 only. On CM4 install
 linux-image-clockworkpi-4k instead."
	;;
4k)
	pkg_name="linux-image-clockworkpi-4k"
	other_meta="linux-image-clockworkpi"
	summary="ClockworkPi / uConsole Raspberry Pi kernel, 4K pages (CM4/CM5)"
	boards=" This flavor uses 4K pages and boots on CM4 and CM5. Installing it
 replaces linux-image-clockworkpi (16K pages, CM5 only)."
	;;
*)
	echo "error: unknown flavor '$flavor' (expected 16k or 4k)" >&2
	exit 2
	;;
esac
case "$kernelrelease" in
*-"$flavor") ;;
*)
	echo "error: KERNELRELEASE '$kernelrelease' does not end with -$flavor" >&2
	exit 1
	;;
esac

arch="arm64"
depends="linux-image-${kernelrelease}"

if [[ -n "$hooks_dir" ]]; then
	hooks_dir="$(readlink -f "$hooks_dir")"
	if [[ ! -d "$hooks_dir" ]]; then
		echo "error: hooks dir not found: $hooks_dir" >&2
		exit 1
	fi
fi
if [[ -n "$prev_apt" ]]; then
	prev_apt="$(readlink -f "$prev_apt")"
fi

work="$(mktemp -d)"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

mkdir -p "$work/${pkg_name}/DEBIAN"

# Take over hook paths previously shipped inside versioned linux-image-* packages
# and by the other flavor's metapackage. Replaces without Conflicts allows
# overwriting those files while keeping old kernels installed for rollback.
#
# Sources (merged, unique):
#   1) current Depends target and the other metapackage (always)
#   2) static historical list next to hooks (packages dropped from the index)
#   3) Package: names from any Packages index under prev-apt
#   4) Package fields from linux-image-*.deb under prev-apt
replaces_file=""
if [[ -n "$hooks_dir" && -f "$hooks_dir/replaces-images.list" ]]; then
	replaces_file="$hooks_dir/replaces-images.list"
fi

replaces="$(
	{
		echo "$depends"
		echo "$other_meta"
		if [[ -n "$replaces_file" ]]; then
			awk '!/^#/ && NF { print $1 }' "$replaces_file"
		fi
		if [[ -n "$prev_apt" && -d "$prev_apt" ]]; then
			find "$prev_apt" -type f \( -name Packages -o -name Packages.gz \) -print0 2>/dev/null \
				| while IFS= read -r -d '' idx; do
					case "$idx" in
					*.gz) gzip -dc "$idx" ;;
					*) cat "$idx" ;;
					esac
				done | awk '/^Package: linux-image-/ { print $2 }'
			find "$prev_apt" -type f -name 'linux-image-*.deb' -print0 2>/dev/null \
				| while IFS= read -r -d '' deb; do
					dpkg-deb -f "$deb" Package
				done
		fi
	} | awk -v meta="$pkg_name" '$0 != meta && $0 ~ /^linux-image-/ { print }' \
		| LC_ALL=C sort -u \
		| paste -sd, - || true
)"

control_extra=""
if [[ -n "$replaces" ]]; then
	control_extra="Replaces: ${replaces}"
fi

cat >"$work/${pkg_name}/DEBIAN/control" <<EOF
Package: ${pkg_name}
Version: ${debver}
Section: kernel
Priority: optional
Architecture: ${arch}
Depends: ${depends}
Conflicts: ${other_meta}
${control_extra}
Maintainer: ClockworkPi-linux CI <noreply@users.noreply.github.com>
Description: ${summary} (metapackage)
 This metapackage always depends on the latest ClockworkPi linux-image
 build of its flavor published by the project's APT repository. Installing
 or upgrading it pulls in the matching versioned kernel package and installs
 firmware boot hooks (kernel_2712.img / kernel8.img via /etc/kernel hooks).
${boards}
EOF
# Drop empty line if Replaces was omitted
sed -i '/^$/d' "$work/${pkg_name}/DEBIAN/control"

if [[ -n "$hooks_dir" ]]; then
	mkdir -p "$work/${pkg_name}/etc/kernel/postinst.d" \
		"$work/${pkg_name}/etc/kernel/postrm.d"
	if [[ -d "$hooks_dir/postinst.d" ]]; then
		cp -a "$hooks_dir"/postinst.d/* "$work/${pkg_name}/etc/kernel/postinst.d/"
		chmod 755 "$work/${pkg_name}/etc/kernel/postinst.d"/*
	fi
	if [[ -d "$hooks_dir/postrm.d" ]]; then
		cp -a "$hooks_dir"/postrm.d/* "$work/${pkg_name}/etc/kernel/postrm.d/"
		chmod 755 "$work/${pkg_name}/etc/kernel/postrm.d"/*
	fi
	find "$work/${pkg_name}/etc/kernel" -type f -exec sed -i "s/@FLAVOR@/${flavor}/g" {} +
	if grep -rq '@FLAVOR@' "$work/${pkg_name}/etc/kernel"; then
		echo "error: unsubstituted @FLAVOR@ left in hooks" >&2
		exit 1
	fi

	# Apply the hooks once the metapackage is configured: the kernel package's
	# own postinst may have run the previously installed (older or other-flavor)
	# hooks, e.g. when switching between linux-image-clockworkpi and -4k.
	hook=/etc/kernel/postinst.d/zz-clockworkpi-rpi-firmware
	if [[ -f "$work/${pkg_name}${hook}" ]]; then
		printf '%s\n' \
			'#!/bin/sh' \
			'set -e' \
			"if [ \"\$1\" = configure ] && [ -x ${hook} ]; then" \
			"	DEB_MAINT_PARAMS= ${hook}" \
			'fi' \
			'exit 0' \
			>"$work/${pkg_name}/DEBIAN/postinst"
		chmod 755 "$work/${pkg_name}/DEBIAN/postinst"
	fi
fi

dpkg-deb --root-owner-group -b "$work/${pkg_name}" \
	"$out_dir/${pkg_name}_${debver}_${arch}.deb"
echo "Built $out_dir/${pkg_name}_${debver}_${arch}.deb (Depends: ${depends}; Conflicts: ${other_meta}${replaces:+; Replaces: ${replaces}})"
