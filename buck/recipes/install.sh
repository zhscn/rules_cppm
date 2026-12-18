#!/usr/bin/env bash
set -euo pipefail

offline=$1
shift
for option in "$@"; do
    if [[ ! $option =~ ^-D[a-zA-Z_][a-zA-Z0-9_.+-]*= || $option == -DCMAKE_* || $option == -DFETCHCONTENT_FULLY_DISCONNECTED=* ]]; then
        echo "Invalid or reserved CMake option ${option%%=*}" >&2
        exit 1
    fi
done

if [[ -v CMK_REPORT ]]; then
    mkdir -p .cmake/api/v1/query
    touch .cmake/api/v1/query/codemodel-v2
fi

# CMake reads CFLAGS, CXXFLAGS and LDFLAGS on the first configure. Keep
# its per-configuration defaults from overriding the selected build mode.
flags=()
if [[ -n $CMK_BUILD_TYPE ]]; then
    for lang in C CXX EXE_LINKER SHARED_LINKER MODULE_LINKER; do
        flags+=("-DCMAKE_${lang}_FLAGS_${CMK_BUILD_TYPE^^}=")
    done
fi

cmake -S "$CMK_SRC" -B . -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$CMK_TOOLCHAIN_FILE" \
    -DCMAKE_MAKE_PROGRAM="$(command -v ninja)" \
    -DCMAKE_BUILD_TYPE="$CMK_BUILD_TYPE" \
    -DCMAKE_CXX_STANDARD_REQUIRED=ON \
    -DCMAKE_POSITION_INDEPENDENT_CODE="$CMK_PIC" \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_PREFIX_PATH="${CMAKE_PREFIX_PATH//:/;}" \
    -DFETCHCONTENT_FULLY_DISCONNECTED="$offline" \
    "${flags[@]}" "$@"

if [[ -v CMK_REPORT ]]; then
    /usr/bin/python3 -B "$(dirname "$0")/audit.py"
fi
cmake --build . --parallel "$CMK_JOBS"
# Stage absolute install destinations too. Publish just the logical prefix.
DESTDIR="$CMK_WORK/stage" cmake --install . --prefix /usr
mv -T stage/usr "$CMK_PREFIX"
