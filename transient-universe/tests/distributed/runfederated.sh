#!/bin/bash
# usage: runfederated.sh <tag> <binary> <base port>   two peers (base, base+1) and three workers (base+2..4), announced to the
# peers at runtime. Each peer prints the aggregates of all the peers: the results of the workers of each one.
S=$(cd $(dirname $0) && pwd); T=$S/run-$1; B=$2; P=$3; rm -rf $T; mkdir -p $T/n0 $T/n1 $T/n2 $T/n3 $T/n4
ALL=""  # peers do not know the workers: they are announced at runtime; the peers only know each other
for i in 2 3 4; do (cd $T/n$i && sleep 30 | BASE=$P timeout 25 $S/$B -p start/127.0.0.1/$((P+i)) > out.log 2>&1 &); done
sleep 1
(cd $T/n1 && sleep 20 | BASE=$P timeout 22 $S/$B -p start/127.0.0.1/$((P+1))/add/127.0.0.1/$P/n/go > out.log 2>&1 &)
(cd $T/n0 && sleep 20 | BASE=$P timeout 22 $S/$B -p start/127.0.0.1/$P/add/127.0.0.1/$((P+1))/n/go > out.log 2>&1)
sleep 1
for n in n0 n1; do echo "$n: $(cat $T/$n/RESULT.txt 2>/dev/null | tr '\n' ' ')"; done
echo "errors: $(cat $T/n*/out.log | sed 's/\x1b\[[0-9;]*m//g' | grep -a 'ERROR' | head -3 | tr '\n' ';')"
