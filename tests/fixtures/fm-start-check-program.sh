#!/usr/bin/env bash
[ "$*" != 'config get -h github.com user' ] || [ ! -e "$0.signed-out" ]
