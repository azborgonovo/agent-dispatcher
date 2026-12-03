#!/bin/zsh
# Runs every test file. Exits 1 when a test fails.
result=0
for f in ${0:A:h}/*.test.zsh; do
  print -r -- "# ${f:t}"
  zsh "$f" || result=1
done
exit $result
