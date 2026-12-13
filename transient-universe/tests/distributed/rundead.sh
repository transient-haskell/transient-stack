#!/bin/bash
# usage: rundead.sh <tag> <binary of StreamCut> <base port>
#
# The calling node is killed in the middle of a stream. The called node has to notice it, give up each send with an error and
# stay idle: it does not try to connect for ever nor spin reading a closed connection. The CPU that it uses in 5 s, after
# some seconds, is measured (in clock ticks: 500 is one busy core).
S=$(cd $(dirname $0) && pwd); T=$S/run-$1; B=$2; P=$3; rm -rf $T; mkdir -p $T/n0 $T/n1

# the pid of the node that listens in the port $1
pidof() { ps -eo pid,args | awk -v p="start/127.0.0.1/$1/" -v b="$S/$B" '$2 == b && index($0,p) {print $1}' | head -1; }

(cd $T/n1 && sleep 40 | timeout 30 $S/$B -p start/127.0.0.1/$((P+1))/jobs/exec > out.log 2>&1 &)
sleep 3
(cd $T/n0 && sleep 40 | timeout 30 $S/$B -p start/127.0.0.1/$P/add/127.0.0.1/$((P+1))/n/jobs/exec/go > out.log 2>&1 &)
sleep 3
n0=$(pidof $P); n1=$(pidof $((P+1)))
kill -TERM $n0
sleep 8
a=$(awk '{print $14+$15}' /proc/$n1/stat); sleep 5; b=$(awk '{print $14+$15}' /proc/$n1/stat)
ticks=$((b - a))
[ -n "$a" ] && [ $ticks -lt 100 ] && idle=yes || idle="no ($ticks ticks)"
echo "called node idle: $idle  connection errors: $(sed 's/\x1b\[[0-9;]*m//g' $T/n1/out.log | grep -a -m1 -c 'Connection Error')"
