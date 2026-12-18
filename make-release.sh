#!/bin/sh
# Builds the release zip: our driver + installer + mac-precision-touchpad's signed package.
set -e
cd "$(dirname "$0")"
VER=$(sed -n 's/^DriverVer *= *[^,]*,\(.*\)$/\1/p' driver/mbhaptic.inf | tr -d '\r')
MPT_TAG=2105-3979
MPT_SHA=cea0449aa773dbbb70abdfc787be99335dabbd2719588cebbb8806f397b4fad2
./build.sh
mkdir -p build/app
mcs -target:winexe -optimize+ -platform:anycpu -sdk:4.5 \
	-r:System.Windows.Forms.dll -r:System.Drawing.dll \
	-out:build/app/TouchpadForceSettings.exe app/TouchpadForceSettings.cs
OUT=dist/applespi-haptic-windows-$VER
rm -rf dist && mkdir -p "$OUT/driver" "$OUT/touchpad" "$OUT/app" dist/mpt
curl -fsSL -o dist/mpt/mpt.zip \
	"https://github.com/imbushuo/mac-precision-touchpad/releases/download/$MPT_TAG/Drivers-amd64-ReleaseMSSigned.zip"
echo "$MPT_SHA  dist/mpt/mpt.zip" | sha256sum -c -
(cd dist/mpt && bsdtar -xf mpt.zip)
cp dist/mpt/drivers/amd64/* "$OUT/touchpad/"
for f in LICENSE.md LICENSE-MIT.md LICENSE-GPL.md; do
	curl -fsSL -o "$OUT/touchpad/$f" "https://raw.githubusercontent.com/imbushuo/mac-precision-touchpad/master/$f"
done
cp build/pkg/mbhaptic.sys driver/mbhaptic.inf "$OUT/driver/"
cp build/app/TouchpadForceSettings.exe "$OUT/app/"
cp installer/* "$OUT/"
cp LICENSE "$OUT/LICENSE.txt"
cp README.md "$OUT/README.md"
(cd dist && bsdtar -a -cf "applespi-haptic-windows-$VER.zip" "applespi-haptic-windows-$VER")
makensis -V2 -DVERSION="$VER" -DSRC="$PWD/$OUT" -DOUTFILE="$PWD/dist/applespi-haptic-windows-setup-$VER.exe" setup/setup.nsi
rm -rf dist/mpt
ls -la dist/*.zip dist/*.exe
