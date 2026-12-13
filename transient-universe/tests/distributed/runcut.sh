#!/bin/bash
# usage: runcut.sh <tag> <binary of StreamCut> <base port>
#
# The link between two nodes fails in the middle of a stream and recovers some seconds later. Both nodes stay alive.
#  - at 8 s the called node shuts down its established sockets (CUTAT, see StreamCut.hs)
#  - the calling node is known by the name n0.test, which during 4 s points to ::1, where nobody listens (the nodes listen
#    in IPv4): the connections are refused
# All the 20 results have to reach the calling node and no job has to be left pending.
#
# It writes /etc/hosts (and restores it): it needs permission to do it.
S=$(cd $(dirname $0) && pwd); T=$S/run-$1; B=$2; P=$3; rm -rf $T; mkdir -p $T/n0 $T/n1
[ -w /etc/hosts ] || { echo "SKIP: /etc/hosts is not writable"; exit 0; }
cp /etc/hosts $T/hosts.orig
hosts() { { grep -v 'n0\.test' $T/hosts.orig; echo "$1 n0.test"; } > /etc/hosts; }
trap 'cat $T/hosts.orig > /etc/hosts' EXIT

hosts 127.0.0.1
(cd $T/n1 && sleep 60 | CUTAT=8200 timeout 50 $S/$B -p start/127.0.0.1/$((P+1))/jobs/exec > out.log 2>&1 &)
sleep 3
(cd $T/n0 && sleep 60 | timeout 45 $S/$B -p start/n0.test/$P/add/127.0.0.1/$((P+1))/n/jobs/exec/go > out.log 2>&1 &)
sleep 5
hosts ::1
sleep 4
hosts 127.0.0.1
sleep 25

clean() { sed 's/\x1b\[[0-9;]*m//g' "$@"; }
missing=""
for i in $(seq 1 20); do clean $T/n0/out.log | grep -aqE "GOT $i\$" || missing="$missing $i"; done
echo "missing: ${missing:- none}  pending jobs: $(ls $T/n1/.tcachedata 2>/dev/null | grep -c '^J')  cut: $(clean $T/n1/out.log | grep -ac '^CUT')"
