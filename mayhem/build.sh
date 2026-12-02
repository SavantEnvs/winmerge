#!/usr/bin/env bash
#
# mayhem/build.sh — build WinMerge's headless syntax-highlighting core (crystaledit editlib parsers)
# natively on Linux, the fuzz harness linked against it, and upstream's own parser unit test.
#
# WinMerge itself only builds with MSVC (.sln/.vcxproj). The source list below is the one upstream's
# Externals/crystaledit/editlib/editlibparsers.vcxitems compiles; it is portable C++ that only needs
# `pch.h` (Src/pch.h: std + boost/flyweight, boost is vendored in Externals/boost).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
EDITLIB=Externals/crystaledit/editlib
OUT=mayhem/out

# editlibparsers.vcxitems' sources (all of them; CrystalLineSyntaxParser.cpp is the public adapter).
SOURCES=(
  "$EDITLIB/CrystalLineSyntaxParser.cpp"
  "$EDITLIB/SyntaxParserRegistry.cpp"
  "$EDITLIB/TextDefinition.cpp"
  "$EDITLIB/utils/fpattern.cpp"
  "$EDITLIB/utils/string_util.cpp"
)
for f in "$EDITLIB"/parsers/*.cpp; do SOURCES+=("$f"); done

# php.cpp/smarty.cpp use the Win32 DWORD typedef, and fpattern.h the MFC export macro
# EDITPADC_CLASS (defined by editlib's MFC headers); those are the only Windows-isms in the set.
COMMON_FLAGS=(-std=c++20 -DUNICODE -D_UNICODE "-DDWORD=unsigned int" -DEDITPADC_CLASS=
  -ISrc -ISrc/Common -I"$EDITLIB" -I"$EDITLIB/parsers" -IExternals/boost)

# compile_set <objdir> <flags...> : compile every SOURCE into <objdir>, in parallel
compile_set() {
  local objdir="$1"; shift
  mkdir -p "$objdir"
  printf '%s\n' "${SOURCES[@]}" | xargs -P "$MAYHEM_JOBS" -I{} sh -c \
    'o="$0/$(echo "{}" | tr / _).o"; exec '"$CXX"' "$@" -c "{}" -o "$o"' "$objdir" "$@" "${COMMON_FLAGS[@]}"
}

# 1) the project, sanitized + DWARF 3 (put DEBUG_FLAGS after SANITIZER_FLAGS so -gdwarf-3 wins)
# shellcheck disable=SC2086
# -fsanitize=fuzzer-no-link: SanCov on the library itself (not only the harness), unconditionally so a
# no-sanitizer build (SANITIZER_FLAGS=) still records coverage.
compile_set "$OUT/fuzz" -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS
rm -f "$OUT/libeditlibparsers_fuzz.a"
llvm-ar rcs "$OUT/libeditlibparsers_fuzz.a" "$OUT"/fuzz/*.o

# 2) harness: libFuzzer binary + standalone reproducer
# shellcheck disable=SC2086
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OUT/lsan_off.o"
# shellcheck disable=SC2086
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/standalone_main.o"
# shellcheck disable=SC2086
$CXX -O1 $SANITIZER_FLAGS $DEBUG_FLAGS "${COMMON_FLAGS[@]}" -c mayhem/fuzz_syntax_parser.cpp -o "$OUT/fuzz_syntax_parser.o"
# shellcheck disable=SC2086
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/fuzz_syntax_parser.o" "$OUT/lsan_off.o" \
  "$OUT/libeditlibparsers_fuzz.a" -o /mayhem/fuzz_syntax_parser
# shellcheck disable=SC2086
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/standalone_main.o" "$OUT/fuzz_syntax_parser.o" "$OUT/lsan_off.o" \
  "$OUT/libeditlibparsers_fuzz.a" -o /mayhem/fuzz_syntax_parser-standalone

# 2b) Poco XML (vendored in Externals/poco; WinMerge reads its .WinMerge project files with Poco's
#     SAXParser, Src/ProjectFile.cpp) + Poco's own fuzz harness Externals/poco/XML/fuzzing/XMLParse.cpp.
#     WinMerge trims Poco's dependencies/ (no zlib/utf8proc/ordered_map CMake dirs), so Poco's CMake
#     cannot configure; compile the source list Poco's CMake would (src/*.cpp minus the per-platform
#     files the generic ones #include; WinMerge's unity files PocoFoundation.cpp/PocoXML.cpp are left out
#     because they #include those same units), minus the Var*/UTF8String units that need the trimmed deps and
#     that XML never links. Static archive: only the objects the harness references are linked.
P=Externals/poco
POCO_FLAGS=(-DPOCO_STATIC -DPOCO_NO_AUTOMATIC_LIBS -DPOCO_NO_FASTLOGGER -DPOCO_NO_SOO
  -DXML_STATIC -DXML_NS -DXML_DTD -DXML_GE=1 -DHAVE_GETRANDOM
  -I"$P/Foundation/include" -I"$P/Foundation/src" -I"$P/XML/include" -I"$P/XML/src"
  -I"$P/dependencies/expat/src" -I"$P/dependencies/v8_double_conversion/src" -I"$P/dependencies/pcre2/src")
POCO_SOURCES=()
for f in "$P"/Foundation/src/*.cpp "$P"/XML/src/*.cpp; do
  case "$(basename "$f")" in
    *_UNIX.cpp|*_POSIX.cpp|*_WIN32.cpp|*_WIN32U.cpp|*_VX.cpp|*_C99.cpp|*_DUMMY.cpp|*_STD.cpp|*_WINCE.cpp) continue;;
    *_Android.cpp|*_DEC.cpp|*_QNX.cpp|*_SUN.cpp|*_HPUX.cpp) continue;;
    PocoFoundation.cpp|PocoXML.cpp|WindowsConsoleChannel.cpp|EventLogChannel.cpp|FastLogger.cpp|UTF8String.cpp|Var.cpp|VarHolder.cpp|VarIterator.cpp|VarVisitor.cpp) continue;;
  esac
  POCO_SOURCES+=("$f")
done
for f in "$P"/dependencies/v8_double_conversion/src/*.cc; do POCO_SOURCES+=("$f"); done
POCO_SOURCES+=("$P/dependencies/pcre2/src/pcre2.c" "$P/dependencies/expat/src/xmlparse.c" "$P/dependencies/expat/src/xmlrole.c" "$P/dependencies/expat/src/xmltok.c")
mkdir -p "$OUT/poco"
# shellcheck disable=SC2086
printf '%s\n' "${POCO_SOURCES[@]}" | xargs -P "$MAYHEM_JOBS" -I{} sh -c \
  'o="$0/$(echo "{}" | tr / _).o"; case "{}" in *.c) exec '"$CC"' "$@" -c "{}" -o "$o";; *) exec '"$CXX"' -std=c++20 "$@" -c "{}" -o "$o";; esac' \
  "$OUT/poco" -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS "${POCO_FLAGS[@]}"
rm -f "$OUT/libpocoxml_fuzz.a"
llvm-ar rcs "$OUT/libpocoxml_fuzz.a" "$OUT"/poco/*.o
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $SANITIZER_FLAGS $DEBUG_FLAGS "${POCO_FLAGS[@]}" -c "$P/XML/fuzzing/XMLParse.cpp" -o "$OUT/XMLParse.o"
# shellcheck disable=SC2086
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/XMLParse.o" "$OUT/lsan_off.o" \
  "$OUT/libpocoxml_fuzz.a" -lpthread -o /mayhem/fuzz_poco_xml_parse
# shellcheck disable=SC2086
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/standalone_main.o" "$OUT/XMLParse.o" "$OUT/lsan_off.o" \
  "$OUT/libpocoxml_fuzz.a" -lpthread -o /mayhem/fuzz_poco_xml_parse-standalone

# 2c) WinMerge's xdiff text-compare path: Src/xdiff_gnudiff_compat.cpp (make_xdl_flags +
#     diff_2_buffers_xdiff, what CDiffWrapper calls for a non-default diff algorithm) over the vendored
#     Externals/xdiff, with Src/CompareOptions.cpp for DiffutilsOptions. xdiff_gnudiff_compat.cpp also
#     defines diff_2_files_xdiff, which needs diffutils' Win32 file I/O (read_files) and the moved-block
#     code; the harness never calls it, so the objects are built with -ffunction-sections and linked by lld
#     with --gc-sections, which drops that function and does not report its unresolved references.
#     mayhem/cio_linux.h supplies cio::ssize_t, which Src/Common/cio.h only declares for _WIN32.
XDIFF_FLAGS=(-DUNICODE -D_UNICODE -ISrc -ISrc/Common -ISrc/diffutils -ISrc/diffutils/src -ISrc/diffutils/lib
  -IExternals/boost -ffunction-sections -fdata-sections)
mkdir -p "$OUT/xdiff"
pids=()
for f in Externals/xdiff/*.c; do
  # shellcheck disable=SC2086
  $CC -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS -ffunction-sections -fdata-sections \
    -c "$f" -o "$OUT/xdiff/$(basename "$f" .c).o" & pids+=($!)
done
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS "${XDIFF_FLAGS[@]}" \
  -include mayhem/cio_linux.h -c Src/xdiff_gnudiff_compat.cpp -o "$OUT/xdiff/xdiff_gnudiff_compat.o" & pids+=($!)
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS "${XDIFF_FLAGS[@]}" \
  -c Src/CompareOptions.cpp -o "$OUT/xdiff/CompareOptions.o" & pids+=($!)
for p in "${pids[@]}"; do wait "$p"; done   # each wait returns that compile's status (set -e)
rm -f "$OUT/libxdiff_fuzz.a"
llvm-ar rcs "$OUT/libxdiff_fuzz.a" "$OUT"/xdiff/*.o
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $SANITIZER_FLAGS $DEBUG_FLAGS "${XDIFF_FLAGS[@]}" -c mayhem/fuzz_xdiff.cpp -o "$OUT/fuzz_xdiff.o"
# shellcheck disable=SC2086
$CXX -fuse-ld=lld -Wl,--gc-sections $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/fuzz_xdiff.o" \
  "$OUT/lsan_off.o" "$OUT/libxdiff_fuzz.a" -o /mayhem/fuzz_xdiff
# shellcheck disable=SC2086
$CXX -fuse-ld=lld -Wl,--gc-sections $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/standalone_main.o" "$OUT/fuzz_xdiff.o" \
  "$OUT/lsan_off.o" "$OUT/libxdiff_fuzz.a" -o /mayhem/fuzz_xdiff-standalone

# 3) the test suite with normal flags: upstream's GoogleTest parser test
#    (Testing/GoogleTest/Parsers/fsharp_test.cpp) against the unsanitized library, using the
#    vendored googletest (Externals/googletest).
# shellcheck disable=SC2086
compile_set "$OUT/test" -O1 $COVERAGE_FLAGS
GTEST=Externals/googletest/googletest
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $COVERAGE_FLAGS -I"$GTEST/include" -I"$GTEST" -c "$GTEST/src/gtest-all.cc" -o "$OUT/gtest-all.o"
# shellcheck disable=SC2086
$CXX -std=c++20 -O1 $COVERAGE_FLAGS -I"$GTEST/include" -I"$GTEST" -c "$GTEST/src/gtest_main.cc" -o "$OUT/gtest_main.o"
# shellcheck disable=SC2086
$CXX -O1 $COVERAGE_FLAGS "${COMMON_FLAGS[@]}" -I"$GTEST/include" -c Testing/GoogleTest/Parsers/fsharp_test.cpp -o "$OUT/fsharp_test.o"
# shellcheck disable=SC2086
$CXX $COVERAGE_FLAGS "$OUT/fsharp_test.o" "$OUT"/test/*.o "$OUT/gtest-all.o" "$OUT/gtest_main.o" -lpthread \
  -o "$OUT/parsers_test"
echo "build.sh: done"
