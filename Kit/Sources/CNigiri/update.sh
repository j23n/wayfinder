#!/bin/bash
# Copies the part of nigiri (https://github.com/motis-project/nigiri) that searches a timetable, and the headers that it
# uses, into this folder. Nothing in the copies is changed. The commit is in VERSION.
#
#   Kit/Sources/CNigiri/update.sh <nigiri folder>
#
# The folder is a clone of nigiri after `cmake -G Ninja -S . -B build`, which also gets its dependencies into deps/. Build
# `nigiri-import` there too, and make the maps again with it: a timetable only opens in the version that wrote it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
from=$(cd "$1" && pwd)
cxx=${CXX:-clang++}

sources=(
  src/routing/*.cc src/routing/raptor/*.cc
  src/rt/rt_timetable.cc src/rt/frun.cc src/rt/service_alert.cc
  src/timetable.cc src/shapes_storage.cc src/clasz.cc src/td_footpath.cc src/transfer_rules.cc src/logging.cc
  src/common/day_list.cc src/common/indent.cc src/common/mam_dist.cc
  deps/utl/src/timer.cc deps/utl/src/logging.cc
)
includes=(include deps/ctx/include deps/utl/include deps/geo/include deps/cista/include deps/fmt/include deps/date/include
  deps/unordered_dense/include deps/opentelemetry-cpp/api/include deps/oh/include)

cd "$from"
# shellcheck disable=SC2206 # the names are patterns
files=(${sources[@]})
flags=(-std=gnu++23 -DFMT_HEADER_ONLY=1 -DCISTA_FMT -DCISTA_FNV1A=1 -DUSE_OS_TZDB=0 -DOPENTELEMETRY_ABI_VERSION_NO=1 -DOPENTELEMETRY_STL_VERSION=2020 "-I$here/shim")
for i in "${includes[@]}"; do flags+=("-I$from/$i"); done

rm -rf "$here/nigiri"
mkdir -p "$here/nigiri"
{
  "$cxx" "${flags[@]}" -I"$here/include" -MM "${files[@]}" "$here/transit.cc" "$here/shim/shim.cc" | tr -d '\\' | tr ' ' '\n' | grep "^$from/" | sed "s|^$from/||"
  printf '%s\n' "${files[@]}"
  ls LICENSE deps/{ctx,utl,geo,cista,fmt,date,unordered_dense,oh,opentelemetry-cpp}/LICENSE*
} | sort -u | while read -r f; do
  mkdir -p "$here/nigiri/$(dirname "$f")"
  cp "$f" "$here/nigiri/$f"
done
git rev-parse HEAD > "$here/VERSION"
du -sh "$here/nigiri"
