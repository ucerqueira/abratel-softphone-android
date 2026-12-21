#!/bin/bash
# Roda DENTRO de um container debian:12 (mesma base da imagem bc-dev-android-r30 da Belledonne,
# ver docker-files/bc-dev-android-r30 no linphone-sdk). Monta: /work = workspace do runner.
set -euo pipefail

CONFIG="${CONFIG:?}"; SDK_REF="${SDK_REF:?}"; ARCHS="${ARCHS:-arm64}"
NDK_REL="${NDK_REL:-r30}"
export DEBIAN_FRONTEND=noninteractive

echo "::group::Ferramentas (apt)"
apt-get update -qq
apt-get install -y -qq build-essential ca-certificates curl unzip zip wget rsync file binutils \
  ccache doxygen git make cmake nasm ninja-build meson perl pkg-config yasm \
  openjdk-17-jdk-headless python3 python3-pip python3-six python3-pystache python3-graphviz >/dev/null
cmake --version | head -1; ninja --version; java -version 2>&1 | head -1; doxygen --version; git --version
echo "::endgroup::"

echo "::group::Android NDK $NDK_REL + SDK"
cd /opt
wget -q "https://dl.google.com/android/repository/android-ndk-${NDK_REL}-linux.zip"
unzip -q "android-ndk-${NDK_REL}-linux.zip" && rm -f "android-ndk-${NDK_REL}-linux.zip"
export ANDROID_NDK_HOME="/opt/android-ndk-${NDK_REL}"
export ANDROID_HOME=/opt/android-sdk-linux ANDROID_SDK_ROOT=/opt/android-sdk-linux
mkdir -p "$ANDROID_HOME/cmdline-tools/latest"
wget -q https://dl.google.com/android/repository/commandlinetools-linux-9477386_latest.zip
unzip -q commandlinetools-linux-9477386_latest.zip && cp -R cmdline-tools/* "$ANDROID_HOME/cmdline-tools/latest/" && rm -rf cmdline-tools commandlinetools-linux-*.zip
export PATH="$ANDROID_NDK_HOME:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
yes | sdkmanager --licenses >/dev/null 2>&1 || true
sdkmanager "platform-tools" "platforms;android-34" >/dev/null
cat "$ANDROID_NDK_HOME/source.properties"
echo "::endgroup::"

echo "::group::Código do linphone-sdk @ $SDK_REF"
git config --global --add safe.directory '*'
git config --global advice.detachedHead false
cd /work
git clone -q --filter=blob:none https://github.com/BelledonneCommunications/linphone-sdk.git src
cd src
git checkout -q "$SDK_REF"
git submodule sync -q --recursive
git submodule update --init --recursive --jobs 4 --filter=blob:none
git describe
git submodule status | sed 's/^/  /'
du -sh /work/src; df -h /work | tail -1
echo "::endgroup::"

echo "::group::Ajustes da Abratel no linphone-sdk (scripts/abratel-patch-sdk.py)"
python3 /work/repo/.github/abratel-sdk/abratel-patch-sdk.py /work/src
echo "::endgroup::"

export CCACHE_DIR=/work/ccache CCACHE_BASEDIR=/work CCACHE_MAXSIZE=3G CCACHE_COMPRESS=1
mkdir -p "$CCACHE_DIR"; ccache -z >/dev/null; ccache -s | head -5 || true

OPTS=$(grep -v '^\s*#' "/work/repo/.github/abratel-sdk/${CONFIG}.options" | grep -v '^\s*$' | tr '\n' ' ')
echo "Opções ($CONFIG): $OPTS"

echo "::group::cmake configure"
# shellcheck disable=SC2086
cmake --preset=android-sdk -B /work/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DLINPHONESDK_ANDROID_ARCHS="$ARCHS" $OPTS
echo "::endgroup::"

echo "::group::cmake build"
cmake --build /work/build
echo "::endgroup::"

ccache -s | head -12 || true
df -h /work | tail -1

mkdir -p /work/out
cd /work/build
grep -E '^(ENABLE_|LINPHONESDK_VERSION|CMAKE_BUILD_TYPE)' CMakeCache.txt | sort > /work/out/cmake-options-top.txt || true
for a in android-*/CMakeCache.txt; do
  grep -E '^(ENABLE_|BUILD_)' "$a" | sort > "/work/out/cmake-options-$(dirname "$a").txt"
done
cp linphone-sdk/bin/outputs/aar/*.aar /work/out/
cp -r maven_repository /work/out/maven_repository
( cd /work/src && git describe ) > /work/out/gitdescribe.txt
grep LINPHONESDK_VERSION_CACHED CMakeCache.txt | cut -d= -f2 > /work/out/linphonesdkversion.txt
ls -la /work/out /work/out/maven_repository/org/linphone/*/ || true

NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin" CONFIG="$CONFIG" \
  bash /work/repo/.github/abratel-sdk/verify-aar.sh /work/out
