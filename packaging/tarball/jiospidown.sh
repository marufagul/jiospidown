#!/bin/sh
# The jiospidown command line in a tarball install (`./jiospidown help`); /usr/bin/jiospidown on a package.
case $0 in */*) H=${0%/*} ;; *) H=. ;; esac   # (busybox builds without dirname exist)
B=$(cd "$H" && pwd)
JIOSPIDOWN_BASE=$B exec lua "$B/cli.lua" "$@"
