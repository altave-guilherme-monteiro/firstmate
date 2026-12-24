#!/usr/bin/env bash

fm_item_rule_on() {
  local file=$1/item-rule
  [ -e "$file" ] || [ -L "$file" ] || return 1
  [ -f "$file" ] && [ ! -L "$file" ] && return 0
  echo "error: config/item-rule must be a normal file" >&2
  return 2
}

fm_item_key_valid() {
  local LC_ALL=C key=$1
  local form='^(work|personal)/items/[A-Za-z0-9_][A-Za-z0-9._-]*$'
  [ "${#key}" -le 200 ] && [[ $key =~ $form ]] && [[ $key != *..* ]] && [[ $key != *.md ]]
}

fm_item_shown() {
  local LC_ALL=C value=${1:0:200}
  printf '%s' "${value//[![:print:]]/?}"
}

fm_item_require_key() {
  fm_item_key_valid "$1" && return 0
  echo "error: '$(fm_item_shown "$1")' is not an item key; the form is <work or personal>/items/<name>" >&2
  return 1
}

fm_item_resolve() {
  local config=$1 given=$2 item=$3 source=$4 known_item=$5 rule=0
  fm_item_rule_on "$config" || rule=$?
  [ "$rule" -ne 2 ] || return 1
  if [ "$given" -eq 1 ]; then
    fm_item_require_key "$item" || return 1
    if [ -n "$known_item" ] && [ "$known_item" != "$item" ]; then
      echo "error: --item is $item, but $source has item $(fm_item_shown "$known_item")" >&2
      return 1
    fi
    printf '%s\n' "$item"
    return 0
  fi
  [ "$rule" -eq 0 ] || return 0
  [ -n "$known_item" ] || {
    echo "error: this home needs an item for each start; pass --item <work or personal>/items/<name>, or put item in contract.json" >&2
    return 1
  }
  fm_item_require_key "$known_item" || return 1
  printf '%s\n' "$known_item"
}
