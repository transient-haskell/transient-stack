#!/bin/bash
# usage: rungeneratorcloud.sh <tag> <binary> <base port> <seed> <trials> [parallel]
#
# Runs the random programs of GeneratorCloud: the program of the trial i is the one of the seed SEED + i. Each program runs in a
# cluster of its own (four nodes of this machine: a leader and three more), several clusters at the same time (default 4):
# the nodes identify a closure by the path of the execution, not by the code, and two different programs that reach the same
# path would use the closure of the other one. A program in a cluster that has run another one is not a test of the library.
#
# It prints one line per program (ok / FAIL, and the command that runs again the one that failed) and the summary; the exit
# code is the number of programs that failed. The nodes of a cluster end by themselves, so the ports of each program are its own
# (BASE + 4 * i).
S=$(cd $(dirname $0) && pwd); TAG=$1; B=$2; P=$3; SEED=$4; N=$5; J=${6:-4}
# Cloud needs a bigger unit than the local generator: the latency of a remote call must be small compared with it
export UNIT=${UNIT:-300000}
R=$S/run-$TAG; rm -rf "${R:?}"; mkdir -p $R

one() {   # one <i>: the cluster of the program i; writes its line in $R/line-<i>
  local i=$1 T=$R/p$1 PB=$((P + 4 * $1)) LIMIT=40
  mkdir -p $T/n0 $T/n1 $T/n2 $T/n3
  for k in 1 2 3; do (cd $T/n$k && sleep $((LIMIT+10)) | SEED=$((SEED + i - 1)) TRIALS=1 timeout $LIMIT $S/$B -p start/127.0.0.1/$((PB+k)) > out.log 2>&1 &); done
  sleep 4
  (cd $T/n0 && sleep $((LIMIT+10)) | SEED=$((SEED + i - 1)) TRIALS=1 timeout $((LIMIT-3)) $S/$B -p start/127.0.0.1/$PB/add/127.0.0.1/$((PB+1))/n/add/127.0.0.1/$((PB+2))/n/add/127.0.0.1/$((PB+3))/n/go > out.log 2>&1 &)
  for w in $(seq 1 $((LIMIT-5))); do grep -aq "GENERATOR DONE" $T/n0/out.log 2>/dev/null && break; sleep 1; done
  sleep 1
  if [ -s $T/n0/RESULT.txt ]; then sed "1s/^\([a-zA-Z]*  *\)1 /\1$i /" $T/n0/RESULT.txt > $R/line-$i
  else echo "FAIL $i  (no result: the leader did not finish)" > $R/line-$i; fi
}

i=1
while [ $i -le $N ]; do
  for slot in $(seq 1 $J); do
    [ $i -le $N ] && { one $i & i=$((i + 1)); }
  done
  wait
done

fails=0
for i in $(seq 1 $N); do cat $R/line-$i; grep -aq "^FAIL" $R/line-$i && fails=$((fails + 1)); done
echo "passed $((N - fails)) of $N   failed $fails   seed=$SEED"
exit $fails
