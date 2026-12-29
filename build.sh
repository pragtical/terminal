#!/usr/bin/env bash

: ${CC=gcc}
: ${BIN=libterminal.so}

CFLAGS="$CFLAGS -fPIC -Ilib/pragtical/resources/include"
LDFLAGS=""

[[ "$@" == "clean" ]] && rm -f *.so *.dll && exit 0
[[ $OSTYPE != 'msys'* && $OSTYPE != 'cygwin'* && $CC != *'mingw'* ]] && LDFLAGS="$LDFLAGS -lutil"
if [[ $GITHUB_ACTIONS == true ]]; then
  # Strip at link time so cross-builds use the target toolchain.
  case "$OSTYPE" in
    darwin*) LDFLAGS+=" -Wl,-x" ;;
    *)       LDFLAGS+=" -s" ;;
  esac
fi
$CC $CFLAGS src/*.c $@ -shared -o $BIN $LDFLAGS
