#!/bin/sh
set -eu

board=""
kernel=""
rootfs=""
outfile=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --board)
            [ "$#" -ge 2 ] || exit 2
            board="$2"
            shift 2
            ;;
        --kernel)
            [ "$#" -ge 2 ] || exit 2
            kernel="$2"
            shift 2
            ;;
        --rootfs)
            [ "$#" -ge 2 ] || exit 2
            rootfs="$2"
            shift 2
            ;;
        -*)
            echo "Nepoznata opcija: $1" >&2
            exit 2
            ;;
        *)
            [ -z "$outfile" ] || {
                echo "Neočekivan dodatni argument: $1" >&2
                exit 2
            }
            outfile="$1"
            shift
            ;;
    esac
done

[ "$board" = "keenetic,kn-1012" ] || {
    echo "Ova skripta je namenjena samo KN-1012." >&2
    exit 1
}
[ -n "$kernel" ] && [ -r "$kernel" ] || {
    echo "Kernel ne postoji ili nije čitljiv." >&2
    exit 1
}
[ -n "$rootfs" ] && [ -r "$rootfs" ] || {
    echo "Rootfs ne postoji ili nije čitljiv." >&2
    exit 1
}
[ -n "$outfile" ] || {
    echo "Nedostaje izlazni fajl." >&2
    exit 2
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT HUP INT TERM
dir="$tmpdir/sysupgrade-keenetic,kn-1012"
mkdir -p "$dir"

printf '%s\n' 'BOARD=keenetic,kn-1012' > "$dir/CONTROL"
cp "$kernel" "$dir/kernel"

case "$(od -An -tx1 -N4 "$rootfs" | tr -d ' \n')" in
    68737173)
        dd if="$rootfs" of="$dir/root" bs=1024 conv=sync 2>/dev/null
        ;;
    *)
        cp "$rootfs" "$dir/root"
        ;;
esac

mtime=""
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    mtime="--mtime=@${SOURCE_DATE_EPOCH}"
fi

(
    cd "$tmpdir"
    if [ -n "$mtime" ]; then
        tar --sort=name --owner=0 --group=0 --numeric-owner "$mtime" \
            -cf "$tmpdir/sysupgrade.tar" "sysupgrade-keenetic,kn-1012"
    else
        tar --sort=name --owner=0 --group=0 --numeric-owner \
            -cf "$tmpdir/sysupgrade.tar" "sysupgrade-keenetic,kn-1012"
    fi
)
cp "$tmpdir/sysupgrade.tar" "$outfile"
