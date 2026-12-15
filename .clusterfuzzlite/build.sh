#!/bin/bash -eu

# shellcheck disable=SC2086
$CC $CFLAGS -Wall -Wextra -Werror -std=c11 -c fuzz/fuzz_uri_origin.c -o "$WORK/fuzz_uri_origin.o"
# shellcheck disable=SC2086
$CXX $CXXFLAGS "$WORK/fuzz_uri_origin.o" -o "$OUT/fuzz_uri_origin" $LIB_FUZZING_ENGINE
