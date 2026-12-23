#!/usr/bin/env bash
# fm-prepared-defect.sh - the prepared defect of docs/architecture/proof-check.md.
#
# Usage:
#   . tests/fixtures/fm-prepared-defect.sh
#   fm_prepared_defect <new folder>    prints "<defect commit> <correct commit>"
#
# The folder becomes a repository without a branch and without a checked-out
# file. The two commits have the same text and the same message. Only the packed
# prices differ: the defect commit still has the old price of the large item.

fm_prepared_commit() {
  local repo=$1 large_price=$2 tree
  printf 'small 10\nlarge %s\n' "$large_price" | gzip -n > "$repo/rates.gz" \
    && git -C "$repo" add rates.txt rates.gz price.sh \
    && tree=$(git -C "$repo" write-tree) \
    && GIT_AUTHOR_NAME='Prepared Project' GIT_AUTHOR_EMAIL=project@example.invalid \
      GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_NAME='Prepared Project' \
      GIT_COMMITTER_EMAIL=project@example.invalid GIT_COMMITTER_DATE='1700000000 +0000' \
      git -C "$repo" commit-tree "$tree" -m 'Add the price program'
}

fm_prepared_defect() {
  local repo=$1 defect correct
  git init -q "$repo" \
    && printf 'small 10\nlarge 25\n' > "$repo/rates.txt" \
    && printf '%s\n' '#!/bin/sh' \
      "price=\$(gzip -dc rates.gz | awk -v item=\"\$1\" '\$1 == item { print \$2 }')" \
      "echo \"\$((price * \$2))\"" > "$repo/price.sh" \
    && defect=$(fm_prepared_commit "$repo" 20) \
    && correct=$(fm_prepared_commit "$repo" 25) \
    && rm -f -- "$repo/.git/index" "$repo/rates.txt" "$repo/rates.gz" "$repo/price.sh" \
    && printf '%s %s\n' "$defect" "$correct"
}
