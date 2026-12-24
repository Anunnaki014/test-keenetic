RAMFS_COPY_BIN='mkfs.f2fs blkid blockdev fw_printenv fw_setenv'
RAMFS_COPY_DATA="/etc/fw_env.config /var/lock/fw_printenv.lock"

nand_remove_ubiblock() {
	local ubivol="$1"

	local ubiblk="ubiblock${ubivol:3}"
	if [ -e "/dev/$ubiblk" ]; then
		umount "/dev/$ubiblk" && echo "unmounted /dev/$ubiblk" || :
		if ! ubiblock -r "/dev/$ubivol"; then
			echo "cannot remove $ubiblk"
			return 1
		fi
	fi
}

xiaomi_mt7981_nand_upgrade_tar()
{
	CI_UBIPART=ubi
	local tar_file="$1"
	local board_dir="$(tar tf "$tar_file" | grep -m 1 '^sysupgrade-.*/$')"
	board_dir="${board_dir%/}"

	local kernel_length=$( (tar xf "$tar_file" "$board_dir/kernel" -O | wc -c) 2> /dev/null)
	[ "$kernel_length" = 0 ] && kernel_length=

	local rootfs_length=$( (tar xf "$tar_file" "$board_dir/root" -O | wc -c) 2> /dev/null)
	[ "$rootfs_length" = 0 ] && rootfs_length=

	local rootfs_type
	[ "$rootfs_length" ] && rootfs_type="$(identify_tar "$tar_file" "$board_dir/root")"

	[ -n "$rootfs_length" -o -n "$kernel_length" ] || return 1

	local mtdnum="$( find_mtd_index "$CI_UBIPART" )"
	if [ ! "$mtdnum" ]; then
		echo "cannot find ubi mtd partition ubi"
		return 1
	fi
	local ubidev="$( nand_find_ubi "$CI_UBIPART" )"
	#cleanup old data volume if exist
	if [ "$ubidev" ] && [ "$( nand_find_volume $ubidev data )" ]; then
		ubidetach -m "$mtdnum"
		ubiformat /dev/mtd$mtdnum -y
		ubiattach -m "$mtdnum"
		ubidev="$( nand_find_ubi "$CI_UBIPART" )"
	fi
	if [ ! "$ubidev" ]; then
		ubiattach -m "$mtdnum"
		ubidev="$( nand_find_ubi "$CI_UBIPART" )"
		if [ ! "$ubidev" ]; then
			ubiformat /dev/mtd$mtdnum -y
			ubiattach -m "$mtdnum"
			ubidev="$( nand_find_ubi "$CI_UBIPART" )"

			if [ ! "$ubidev" ]; then
				echo "cannot attach ubi mtd partition ubi"
				return 1
			fi
		fi
	fi

	local kern_mtdnum="$( find_mtd_index "ubi_kernel" )"
	if [ ! "$kern_mtdnum" ]; then
		echo "cannot find ubi_kernel mtd partition ubi_kernel"
		return 1
	fi
	local kern_ubidev="$( nand_find_ubi "ubi_kernel" )"
	if [ ! "$kern_ubidev" ]; then
		ubiattach -m "$kern_mtdnum"
		kern_ubidev="$( nand_find_ubi "ubi_kernel" )"
		if [ ! "$kern_ubidev" ]; then
			ubiformat /dev/mtd$kern_mtdnum -y
			ubiattach -m "$kern_mtdnum"
			kern_ubidev="$( nand_find_ubi "ubi_kernel" )"
			if [ ! "$kern_ubidev" ]; then
				echo "cannot attach ubi_kernel mtd partition ubi_kernel"
				return 1
			fi
		fi
	fi

	local kern_ubivol="$( nand_find_volume $kern_ubidev "kernel" )"
	local root_ubivol="$( nand_find_volume $ubidev "rootfs" )"
	local data_ubivol="$( nand_find_volume $ubidev rootfs_data )"

	[ "$kern_ubivol" ] && { nand_remove_ubiblock $kern_ubivol || return 1; }
	[ "$root_ubivol" ] && { nand_remove_ubiblock $root_ubivol || return 1; }
	[ "$data_ubivol" ] && { nand_remove_ubiblock $data_ubivol || return 1; }

	[ "$data_ubivol" ] && ubirmvol /dev/$ubidev -N rootfs_data || :
	[ "$root_ubivol" ] && ubirmvol /dev/$ubidev -N "rootfs" || :
	ubirmvol /dev/$kern_ubidev -N rootfs_data 2>/dev/null || :
	ubirmvol /dev/$kern_ubidev -N rootfs 2>/dev/null || :
	[ "$kern_ubivol" ] && ubirmvol /dev/$kern_ubidev -N "kernel" || :

	# create kernel vol in ubi_kernel
	if ! ubimkvol /dev/$kern_ubidev -N "kernel" -s $kernel_length; then
		echo "cannot create kernel volume"
		return 1
	fi

	# create rootfs vol in ubi
	local rootfs_size_param
	if [ "$rootfs_type" = "ubifs" ]; then
		rootfs_size_param="-m"
	else
		rootfs_size_param="-s $rootfs_length"
	fi
	if ! ubimkvol /dev/$ubidev -N "rootfs" $rootfs_size_param; then
		echo "cannot create rootfs volume"
		return 1;
	fi

	# create rootfs_data vol for non-ubifs rootfs in ubi
	if [ "$rootfs_type" != "ubifs" ]; then
		local rootfs_data_size_param="-m"
		if ! ubimkvol /dev/$ubidev -N rootfs_data $rootfs_data_size_param; then
			if ! ubimkvol /dev/$ubidev -N rootfs_data -m; then
				echo "cannot initialize rootfs_data volume"
				return 1
			fi
		fi
	fi

	root_ubivol="$( nand_find_volume $ubidev "rootfs" )"
	if [ "$root_ubivol" ]; then
		tar xf "$tar_file" "$board_dir/root" -O | \
			ubiupdatevol /dev/$root_ubivol -s $rootfs_length -
	fi

	kern_ubivol="$( nand_find_volume $kern_ubidev "kernel" )"
	if [ "$kern_ubivol" ]; then
		tar xf "$tar_file" "$board_dir/kernel" -O | \
			ubiupdatevol /dev/$kern_ubivol -s $kernel_length -
	fi

	nand_do_upgrade_success
}

xiaomi_mt7981_initial_setup()
{
	# initialize UBI and setup uboot-env if it's running on initramfs
	[ "$(rootfs_type)" = "tmpfs" ] || return 0

	local mtdnum="$( find_mtd_index ubi )"
	if [ ! "$mtdnum" ]; then
		echo "unable to find mtd partition ubi"
		return 1
	fi

	local kern_mtdnum="$( find_mtd_index ubi_kernel )"
	if [ ! "$kern_mtdnum" ]; then
		echo "unable to find mtd partition ubi_kernel"
		return 1
	fi

	ubidetach -m "$mtdnum"
	ubiformat /dev/mtd$mtdnum -y

	ubidetach -m "$kern_mtdnum"
	ubiformat /dev/mtd$kern_mtdnum -y

	if ! fw_printenv -n flag_try_sys2_failed &>/dev/null; then
		echo "failed to access u-boot-env. skip env setup."
		return 0
	fi

	fw_setenv boot_wait on
	fw_setenv uart_en 1
	fw_setenv flag_boot_rootfs 0
	fw_setenv flag_last_success 1
	fw_setenv flag_boot_success 1
	fw_setenv flag_try_sys1_failed 8
	fw_setenv flag_try_sys2_failed 8

	local board=$(board_name)
	case "$board" in
	xiaomi,mi-router-ax3000t-stock|\
	xiaomi,mi-router-ax3000t-an8855-stock|\
	xiaomi,mi-router-wr30u-stock)
		fw_setenv mtdparts "nmbm0:1024k(bl2),256k(Nvram),256k(Bdata),2048k(factory),2048k(fip),256k(crash),256k(crash_log),34816k(ubi),34816k(ubi1),32768k(overlay),12288k(data),256k(KF)"
		;;
	esac
}

keenetic_kn1012_do_upgrade() {
	local tar_file="$1"
	local board_dir="sysupgrade-keenetic,kn-1012"
	local work="/tmp/kn1012-upgrade"
	local image="$work/firmware.bin"
	local kernel="$work/kernel"
	local root="$work/root"
	local kernel_length root_length pad image_length

	[ -f "$tar_file" ] || {
		echo "GRESKA: sysupgrade TAR fajl ne postoji"
		return 1
	}

	rm -rf "$work"
	mkdir -p "$work" || return 1

	tar -xOf "$tar_file" "$board_dir/kernel" > "$kernel" || {
		echo "GRESKA: ne mogu da izdvojim kernel iz TAR-a"
		rm -rf "$work"
		return 1
	}
	tar -xOf "$tar_file" "$board_dir/root" > "$root" || {
		echo "GRESKA: ne mogu da izdvojim rootfs iz TAR-a"
		rm -rf "$work"
		return 1
	}

	[ "$(get_magic_long "$kernel")" = "d00dfeed" ] || {
		echo "GRESKA: kernel nije FIT slika"
		rm -rf "$work"
		return 1
	}
	[ "$(get_magic_long "$root")" = "68737173" ] || {
		echo "GRESKA: rootfs nije SquashFS"
		rm -rf "$work"
		return 1
	}

	kernel_length="$(wc -c < "$kernel")"
	root_length="$(wc -c < "$root")"
	pad=$(( (131072 - kernel_length % 131072) % 131072 ))
	image_length=$((kernel_length + pad + root_length))

	[ "$image_length" -gt 0 ] && [ "$image_length" -le 120586240 ] || {
		echo "GRESKA: slika prelazi velicinu particije firmware"
		rm -rf "$work"
		return 1
	}

	cat "$kernel" > "$image" || return 1
	if [ "$pad" -gt 0 ]; then
		dd if=/dev/zero bs=1 count="$pad" >> "$image" 2>/dev/null || {
			echo "GRESKA: ne mogu da dopunim poravnanje kernela"
			rm -rf "$work"
			return 1
		}
	fi
	cat "$root" >> "$image" || return 1

	[ "$(wc -c < "$image")" -eq "$image_length" ] || {
		echo "GRESKA: pogresna velicina sastavljene slike"
		rm -rf "$work"
		return 1
	}

	echo "KN-1012: upisujem FIT + SquashFS sliku ($image_length bajtova) u firmware."
	mtd -r write "$image" firmware
}

platform_do_upgrade() {
	local board=$(board_name)

	case "$board" in
	xiaomi,mi-router-wr30u-112m|\
	xiaomi,mi-router-ax3000t|\
	xiaomi,mi-router-ax3000t-an8855|\
	*mt3000* |\
	glinet,x3000-emmc |\
	*xe3000* |\
	*mt2500* |\
	*zr-3020* |\
	*360,t7* |\
	ruijie,rg-x30e* |\
	*abt,asr3000* |\
	*cetron,ct3003* |\
	*clt,r30b1* |\
	*imou,lc-hx3001* |\
	*jcg,q30* |\
	nradio,wt9103 |\
	cmcc,a10 |\
	cmcc,rax3000m |\
	cmcc,xr30 |\
	h3c,nx30pro |\
	*honor,fur-602* |\
	*konka,komi-a31* |\
	routerich,ax3000 |\
	*nokia,ea0326gmp* |\
	*newland,nl-wr8103* |\
	newland,nl-wr9103 |\
*snand*)
	nand_do_upgrade "$1"
		;;
	keenetic,kn-1012)
		keenetic_kn1012_do_upgrade "$1"
		;;
	cmcc,rax3000m-emmc |\
	cmcc,xr30-emmc |\
	*emmc*)
		CI_KERNPART="kernel"
		CI_ROOTPART="rootfs"
		emmc_do_upgrade "$1"
		;;
	xiaomi,mi-router-ax3000t-stock|\
	xiaomi,mi-router-ax3000t-an8855-stock|\
	xiaomi,mi-router-wr30u-stock)
		xiaomi_mt7981_nand_upgrade_tar "$1"
		;;
	*)
		default_do_upgrade "$1"
		;;
	esac
}

PART_NAME=firmware

platform_check_image() {
	local board=$(board_name)
	local magic="$(get_magic_long "$1")"

	[ "$#" -gt 1 ] && return 1

	if [ "$board" = "keenetic,kn-1012" ]; then
		local board_dir="sysupgrade-keenetic,kn-1012"
		local check_kernel="/tmp/kn1012-kernel-check"
		local check_root="/tmp/kn1012-root-check"
		local control kernel_magic root_magic kernel_length rootfs_length padded_kernel_length total_size

		magic="$(dd if="$1" bs=1 skip=257 count=5 2>/dev/null)"
		[ "$magic" = "ustar" ] || {
			echo "Greska: Za KN-1012 je potreban sysupgrade TAR."
			return 1
		}

		for member in CONTROL kernel root; do
			tar -tf "$1" 2>/dev/null | grep -Fxq "$board_dir/$member" || {
				echo "Greska: TAR ne sadrzi $board_dir/$member."
				return 1
			}
		done

		control="$(tar -xOf "$1" "$board_dir/CONTROL" 2>/dev/null)"
		[ "$control" = "BOARD=keenetic,kn-1012" ] || {
			echo "Greska: BOARD u CONTROL-u nije keenetic,kn-1012."
			return 1
		}

		rm -f "$check_kernel" "$check_root"
		if ! tar -xOf "$1" "$board_dir/kernel" > "$check_kernel" 2>/dev/null ||
		   ! tar -xOf "$1" "$board_dir/root" > "$check_root" 2>/dev/null; then
			rm -f "$check_kernel" "$check_root"
			echo "Greska: Ne mogu da izdvojim kernel i root iz TAR-a."
			return 1
		fi

		kernel_magic="$(get_magic_long "$check_kernel")"
		root_magic="$(get_magic_long "$check_root")"
		kernel_length="$(wc -c < "$check_kernel")"
		rootfs_length="$(wc -c < "$check_root")"
		rm -f "$check_kernel" "$check_root"

		[ "$kernel_magic" = "d00dfeed" ] || {
			echo "Greska: Kernel unutar TAR-a nije FIT."
			return 1
		}
		[ "$root_magic" = "68737173" ] || {
			echo "Greska: Root unutar TAR-a nije SquashFS."
			return 1
		}
		[ "$kernel_length" -gt 0 ] && [ "$rootfs_length" -gt 0 ] || {
			echo "Greska: Kernel ili root imaju nultu velicinu."
			return 1
		}

		padded_kernel_length=$(( (kernel_length + 131071) / 131072 * 131072 ))
		total_size=$(( padded_kernel_length + rootfs_length ))
		[ "$total_size" -le 120586240 ] || {
			echo "Greska: Slika je veca od MTD particije firmware."
			return 1
		}
		return 0
	fi
	case "$board" in
	*mt3000* |\
	glinet,x3000-emmc |\
	*xe3000* |\
	*mt2500* |\
	*zr-3020* |\
	*360,t7* |\
	ruijie,rg-x30e* |\
	xiaomi,mi-router-wr30u-stock|\
	xiaomi,mi-router-wr30u-112m|\
	xiaomi,mi-router-ax3000t* |\
	*abt,asr3000* |\
	*cetron,ct3003* |\
	*clt,r30b1* |\
	*imou,lc-hx3001* |\
	*jcg,q30* |\
	cmcc,a10 |\
	cmcc,rax3000m* |\
	cmcc,xr30* |\
	h3c,nx30pro |\
	*honor,fur-602* |\
	*konka,komi-a31* |\
	*nokia,ea0326gmp* |\
	*newland,nl-wr8103* |\
	newland,nl-wr9103 |\
	nradio,wt9103 |\
	*snand* |\
	*emmc* |\
	routerich,ax3000)
		# tar magic `ustar`
		magic="$(dd if="$1" bs=1 skip=257 count=5 2>/dev/null)"

		[ "$magic" != "ustar" ] && {
			echo "Invalid image type."
			return 1
		}

		return 0
		;;
	*)
		[ "$magic" != "d00dfeed" ] && {
			echo "Invalid image type."
			return 1
		}
		return 0
		;;
	esac

	return 0
}

platform_pre_upgrade() {
	local board=$(board_name)
	local mtdnum

	case "$board" in
	keenetic,kn-1012)
	        # Pripremu particije obavlja nand.sh.
	        ;;


	xiaomi,mi-router-ax3000t-stock|\
	xiaomi,mi-router-ax3000t-an8855-stock|\
	xiaomi,mi-router-wr30u-stock)
		xiaomi_mt7981_initial_setup
		;;
	esac
}