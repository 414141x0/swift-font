#!/bin/zsh
# Compiles every core module as Embedded Swift with strict memory safety and warnings as errors,
# and checks that none of them says `unsafe`. Usage: Tools/audit.sh [path to swiftc]
set -e
root=${0:A:h:h}
swiftc=${1:-swiftc}
out=$(mktemp -d)
trap "rm -rf '$out'" EXIT
export SDKROOT=${SDKROOT:-$(xcrun --show-sdk-path)}
# The C part, with checks of bounds, memory that is cleared, and signed pointers.
for cpu in arm64 arm64e; do
    print '#include "memory.h"' | xcrun clang -x c -target $cpu-apple-macos27.0 -std=c17 -O2 -fbounds-safety -ftrivial-auto-var-init=zero -fstack-protector-strong \
        -Wall -Wextra -Werror -Wno-unused-function -I $root/Sources/CFontABI/include -c - -o $out/header.out
    print '#include "swiftfont.h"' | xcrun clang -x c -target $cpu-apple-macos27.0 -std=c17 -O2 -fbounds-safety -ftrivial-auto-var-init=zero -fstack-protector-strong \
        -Wall -Wextra -Werror -Wno-unused-function -I $root/Sources/CFontABI/include -c - -o $out/header.out
done
print "CFontABI: ok"
flags=(-O -wmo -package-name SwiftFont -parse-as-library -swift-version 6 -enable-experimental-feature Embedded
       -enable-experimental-feature Lifetimes -enable-experimental-feature SafeInteropWrappers -strict-memory-safety -warnings-as-errors -I $out -I $root/.build/checkouts/swift-parallel/Sources/CParallel -I $root/.build/checkouts/swift-sync/Sources/CSync/include)
# The packages this one stands on, where SwiftPM or a local copy has them.
packages=($root/Packages $root/.build/checkouts $root:h)
# The program that writes `@OnGPU` and `@Drawing` down runs on this machine, and is no part of an app.
plugin=($^packages/swift-shaders/Sources/ShaderDialectPlugin(N))
$swiftc -O -swift-version 6 -parse-as-library -module-name ShaderDialectPlugin -o $out/plugin $plugin[1]/*.swift
flags+=(-load-plugin-executable $out/plugin#ShaderDialectPlugin)
targets=(Sync SIMDKit Parallel ShaderIR Shaders ShaderDialect GPU Raster CG PackedBits ByteCodecs ImageCodecs FontCore FontUnicode FontPhrases FontParser FontShaper FontHinting FontGraphics FontSubsetter FontBuilding FontLayout FontRules FontDrawing FontText FontGPU)
failed=0
for m in $targets; do
    # `Sync` has what the others needn't say, and an audit of its own.
    own=(); if [[ $m == Sync ]] own=(-Xfrontend -target-cpu -Xfrontend apple-m1 -enable-upcoming-feature InternalImportsByDefault
        -enable-experimental-feature RawLayout -enable-experimental-feature StaticExclusiveOnly -enable-experimental-feature BuiltinModule -enable-experimental-feature Extern)
    sources=($root/Sources/$m(N) $^packages/*/Sources/$m(N))
    if $swiftc $flags $own -module-name $m -emit-module -emit-module-path $out/$m.swiftmodule \
        -emit-object -o $out/$m.o $sources[1]/**/*.swift 2> $out/log; then
        print "$m: ok ($(stat -f %z $out/$m.o) bytes)"
    else
        print "$m: FAILED"; grep -E "error:|warning:|Stack dump" -A3 $out/log | head -40 || tail -20 $out/log; failed=1
    fi
    # Comments may use the word. `Sync` is the one module that has to.
    if [[ $m != Sync ]] && sed 's,//.*,,' $sources[1]/**/*.swift | grep -nE '(^|[^a-zA-Z])(unsafe|@safe|@unchecked)([^a-zA-Z]|$)|Unsafe[A-Z][a-zA-Z]*Pointer'; then
        print "$m: contains unsafe code"; failed=1
    fi
done
exit $failed
