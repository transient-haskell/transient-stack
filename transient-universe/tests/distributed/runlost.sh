#!/bin/bash
# usage: runlost.sh <tag> <binary> <port> request|response
# the request (or the response) of the first call is lost in the link; the caller must launch its job again, get the
# result once and leave no job
HERE=$(cd "$(dirname "$0")" && pwd)
T=$PWD/run-$1; BIN=$(realpath $2); P=$3; rm -rf $T; mkdir -p $T/n0 $T/n1
timeout 25 python3 -I $HERE/dropproxy.py $((P+2)) $((P+1)) $4 > $T/proxy.log 2>&1 &
(cd $T/n1 && sleep 20 | timeout 20 $BIN -p start/127.0.0.1/$((P+1))/jobs/exec > out.log 2>&1 &)
sleep 3
(cd $T/n0 && sleep 16 | timeout 16 $BIN -p start/127.0.0.1/$P/add/127.0.0.1/$((P+2))/n/jobs/exec/go > out.log 2>&1)
wait
count() { grep -ac "$2" $T/$1; }
echo "dropped=$(count proxy.log DROPPED) called=$(count n1/out.log CALLED) got=$(count n0/out.log 'GOT hello') jobs=$(ls $T/n0/.tcachedata 2>/dev/null | grep -c '^J')"
