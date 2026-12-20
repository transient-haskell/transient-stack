#!/bin/bash
# usage: runhostile.sh <tag> <binary> <port>   what a node does with what comes from the network: a peer with a bad cookie, a
# handshake that is not complete, a message that announces more than the node accepts, garbage. The node (the binary of
# tests/ConnectNodes.hs) must go on serving, add only the peers that know the cookie to its nodes, and write them in RESULT.txt.
# Prints PASS or FAIL for each case; the exit code is the number of failures.
S=$(cd $(dirname $0) && pwd); T=$S/run-$1; B=$2; P=$3; rm -rf $T; mkdir -p $T
cd $T
(sleep 8; echo dump; sleep 7) | timeout 16 $S/$B -p start/127.0.0.1/$P > out.log 2>&1 &
sleep 1.5
python3 -I $S/hostile_probe.py $P > probe.txt
wait
fail=0
check() { # <name> <expected answer in probe.txt, "" = connection closed without answer>
  got=$(grep "^$1" probe.txt | cut -d' ' -f2-)
  if [ "$got" == "$2" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$got'"; fail=$((fail+1)); fi
}
check bad-cookie NOK
check bad-port ""
check no-host ""
check huge-length OK
check garbage OK
check not-a-number OK
check huge-post ""
check alive OK
# only who knows the cookie is among the nodes
r=$(cat RESULT.txt 2>/dev/null)
exp="[$P,9990,9995,9996,9998]"
if [ "$r" == "$exp" ]; then echo "PASS nodes"; else echo "FAIL nodes: expected $exp, got '$r'"; fail=$((fail+1)); fi
exit $fail
