#!/bin/sh
# Build mbhaptic.sys with mingw-w64 (Arch: pacman -S mingw-w64-gcc). No WDK needed.
set -e
cd "$(dirname "$0")"
mkdir -p build/pkg
x86_64-w64-mingw32-gcc -O2 -Wall -Wextra -Wno-multichar -Wno-unused-parameter \
	-Wno-missing-field-initializers \
	-I/usr/x86_64-w64-mingw32/include/ddk -D_AMD64_ -D_WIN64 \
	-DNTDDI_VERSION=0x0A000000 -D_WIN32_WINNT=0x0A00 \
	-fno-stack-protector -mno-red-zone -fno-asynchronous-unwind-tables \
	-nostdlib -shared -Wl,--subsystem,native -Wl,--entry,DriverEntry \
	-Wl,--image-base,0x140000000 -Wl,--dynamicbase -Wl,--nxcompat \
	-Wl,--file-alignment,0x200 -Wl,--section-alignment,0x1000 \
	-o build/pkg/mbhaptic.sys driver/mbhaptic.c -lntoskrnl -lhal
python3 tools/pe_checksum.py build/pkg/mbhaptic.sys
cp driver/mbhaptic.inf build/pkg/
echo "built build/pkg: copy it to Windows and run scripts/sign-and-stage.ps1"
