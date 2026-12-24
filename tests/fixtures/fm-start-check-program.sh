#!/usr/bin/env bash
[ "$*" = 'config get -h github.com user' ] || exit 0
[ ! -e "$0.signed-out" ] || exit 1
echo invented-gh-account
