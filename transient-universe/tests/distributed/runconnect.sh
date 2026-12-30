#!/bin/bash
# usage: runconnect.sh <tag> <binary> <base port>   connect' between three nodes: n1 (base+1) alone, n0 (base) knows n1, and
# n2 (base+2) connects to n0 with add/.../y. Each node prints the ports of the nodes that it knows at the end.
S=$(cd $(dirname $0) && pwd); T=$S/run-$1; B=$2; P=$3; rm -rf $T; mkdir -p $T/n0 $T/n1 $T/n2
(cd $T/n1 && sleep 12 | timeout 10 $S/$B -p start/127.0.0.1/$((P+1))/dump > out.log 2>&1 &)
sleep 1
(cd $T/n0 && sleep 12 | timeout 10 $S/$B -p start/127.0.0.1/$P/add/127.0.0.1/$((P+1))/n/dump > out.log 2>&1 &)
sleep 1
(cd $T/n2 && sleep 12 | timeout 10 $S/$B -p start/127.0.0.1/$((P+2))/add/127.0.0.1/$P/y/dump > out.log 2>&1)
sleep 1
for n in n0 n1 n2; do echo "$n: $(cat $T/$n/RESULT.txt 2>/dev/null)"; done
echo "errors: $(cat $T/n*/out.log | sed 's/\x1b\[[0-9;]*m//g' | grep -a 'ERROR' | head -3 | tr '\n' ';')"
