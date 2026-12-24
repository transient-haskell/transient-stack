#!/bin/bash
# The failures of a node are stored and, in a later execution, listed and run again; they are packed in a compressed file
# and run again from it, in an empty directory.
#
#  1. node A (9641) fails four times: a remote step called from B (throwt), an error, an IO exception and a division by 0
#  2. A is not running. From a copy of its directory: failures lists the four, and each one is run again (replay)
#  3. each one is exported from a copy, imported in an empty directory and run again there
# It prints REPLAY <i>, EXPORT <i> and IMPORT <i> for each one that works, and TEST END with the count.
S=$(cd $(dirname $0) && pwd); T=$S/run-replay; B=$S/replayfail
rm -rf $T; mkdir -p $T/a $T/b
clean() { sed 's/\x1b\[[0-9;]*m//g' "$1"; }
ok=0

# 1. the failures
(cd $T/a && (sleep 5; echo err; sleep 1; echo io; sleep 1; echo div; sleep 5) | timeout 16 $B -p start/localhost/9641 > out.log 2>&1) &
sleep 2
(cd $T/b && (sleep 6) | timeout 8 $B -p start/localhost/9642/go > out.log 2>&1)
wait
N=$(clean $T/a/trans.log | grep -ac .)
echo "STORED $N"

# 2. a later execution
mkdir $T/list; cp -r $T/a/.tcachedata $T/a/trans.log $T/list/
(cd $T/list && (sleep 3; echo failures; sleep 1) | timeout 6 $B -p start/localhost/9643 > out.log 2>&1)
clean $T/list/out.log | grep -a '^[0-9]  ' > $T/list.txt
echo "LISTED $(grep -ac . $T/list.txt)"
text() { sed -n "${1}p" $T/list.txt | awk -F'  ' '{print substr($4,1,10)}'; }

for i in 1 2 3 4; do
  d=$T/r$i; mkdir $d; cp -r $T/a/.tcachedata $T/a/trans.log $d/
  (cd $d && (sleep 3; echo replay; sleep 1; echo $i; sleep 4) | timeout 11 $B -p start/localhost/$((9650 + i)) > out.log 2>&1)
  if clean $d/out.log | grep -aq 'replay: reproduced' && clean $d/out.log | grep -a 'ERROR: ' | grep -aqF "$(text $i)"; then
    echo "REPLAY $i"; ok=$((ok + 1))
  else echo "NO REPLAY $i ($(text $i))"; fi
done

# 3. packed in a file, and run again in an empty directory
for i in 1 2 3 4; do
  x=$T/x$i; mkdir $x; cp -r $T/a/.tcachedata $T/a/trans.log $x/
  (cd $x && (sleep 3; echo export; sleep 1; echo $i; sleep 3) | timeout 9 $B -p start/localhost/$((9660 + i)) > out.log 2>&1)
  f=$(cd $x && ls failure-*.tar.gz 2>/dev/null | head -1)
  if [ -n "$f" ] && ! tar tzf $x/$f | grep -q persistId; then echo "EXPORT $i"; ok=$((ok + 1)); else echo "NO EXPORT $i"; continue; fi
  d=$T/d$i; mkdir $d; cp $x/$f $d/
  (cd $d && (sleep 3; echo import; sleep 1; echo $f; sleep 1; echo replay; sleep 1; echo 1; sleep 4) | timeout 13 $B -p start/localhost/$((9670 + i)) > out.log 2>&1)
  if clean $d/out.log | grep -aq 'replay: reproduced' && clean $d/out.log | grep -a 'ERROR: ' | grep -aqF "$(text $i)"; then
    echo "IMPORT $i"; ok=$((ok + 1))
  else echo "NO IMPORT $i"; fi
done
echo "TEST END $ok of 12"
