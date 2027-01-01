#!/usr/bin/env bash
# Downloads Ubuntu's kernel for virtual machines, and the modules XFS needs.
# usage: get-kernel.sh FOLDER   (creates FOLDER/vmlinuz and FOLDER/modules/NN.ko)
set -euo pipefail
mkdir -p "$1/modules" "$1/packages"
cd "$1"
image=$(apt-cache depends linux-image-virtual \
  | awk '$1 == "Depends:" && $2 ~ /^linux-image-[0-9]/ && !found { print $2; found = 1 }')
version=${image#linux-image-}
(cd packages && apt-get download "$image" "linux-modules-$version")
for package in packages/*.deb; do dpkg-deb -x "$package" files; done
cp "files/boot/vmlinuz-$version" vmlinuz
depmod -b files "$version"
# One module per line, in the order they must be loaded.
modprobe -d files -S "$version" --show-depends xfs | awk '$1 == "insmod" { print $2 }' > list
[ -s list ] || { echo "FAIL: this kernel has no XFS module"; exit 1; }
n=10
while read -r file; do
  case $file in
    *.zst) zstd -q -d "$file" -o "modules/$n.ko" ;;
    *) cp "$file" "modules/$n.ko" ;;
  esac
  n=$((n + 1))
done < list
echo "kernel $version, modules: $(xargs -n1 basename < list | xargs)"
