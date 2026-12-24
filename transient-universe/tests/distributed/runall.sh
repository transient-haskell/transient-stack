#!/bin/bash
# usage: runall.sh [name-filter]
#
# Runs the scenarios that need several processes (nodes that are killed and restarted, nodes started in a given
# order) and checks the result of each one against what is expected. It prints PASS or FAIL for every scenario and the
# number of failures at the end (the exit code is the number of failures).
#
# The scenarios that do not need to kill or restart processes (the applicative with any number of terms, the derived
# operators, the parsers in Serial mode...) are in AssertTests.hs. The binaries (see README.md) are next to this script.
#
# A scenario that is expected to fail is marked XFAIL: it is run, but its failure is not counted.
S=$(cd $(dirname $0) && pwd)
FILTER=${1:-}
FAILS=0
n=0

# expect <name> <regex> <command...>   : runs the command and looks for the regex in its output.
# Several regexes can be given separated by ';;': all of them have to be found.
expect() {
  local name=$1 re=$2; shift 2
  [ -n "$FILTER" ] && [[ "$name" != *$FILTER* ]] && return
  n=$((n + 1))
  local out ok=1 r; out=$("$@" 2>&1)
  while [ -n "$re" ]; do
    r=${re%%;;*}; [ "$re" = "$r" ] && re= || re=${re#*;;}
    echo "$out" | grep -aqE -- "$r" || ok=0
  done
  if [ $ok = 1 ]; then echo "PASS  $name"
  else echo "FAIL  $name"; echo "$out" | tail -6 | sed 's/^/        /'; FAILS=$((FAILS + 1)); fi
}

# count <name> <min> <regex> <command...>   : the regex must appear at least <min> times
count() {
  local name=$1 min=$2 re=$3; shift 3
  [ -n "$FILTER" ] && [[ "$name" != *$FILTER* ]] && return
  n=$((n + 1))
  local out c; out=$("$@" 2>&1); c=$(echo "$out" | grep -aEc -- "$re")
  if [ "$c" -ge "$min" ]; then echo "PASS  $name"
  else echo "FAIL  $name   (expected at least $min x $re, found $c)"; echo "$out" | tail -6 | sed 's/^/        /'; FAILS=$((FAILS + 1)); fi
}

cd $S

# --- the applicative in the nodes, with the log sent to them
expect "seqfail: three calls in sequence"                'RESULT \(1,2\)'          ./runseq.sh
count  "appwait: sequence"                          1 'TEST END'                    ./run.sh seq 0 1
count  "appwait: applicative"                       1 'TEST END'                    ./run.sh app 0 0
count  "appwait: applicative, the first term last"  1 'TEST END'                    ./run.sh appswap 1 0
for d in "1000000,2500000,4000000" "4000000,2500000,1000000" "2500000,4000000,1000000"; do
  count "appthree: $d" 1 'TEST END' ./runthree.sh three "$d"
done

# --- restarts
count  "apprestart: the job after the applicative"  2 'AFTER JOB \(1,2\)'           ./runrestart.sh restart 0
expect "runatrestart: the called node restarts"          'RESULT before after'      ./runrr.sh rr runatrestart 9970
expect "multiuser: restart, invoked without session"      'GUESS alice \(7,7\).*result msg: 1.*errors: 0' ./mur.sh mur 9420 multiuser nocookie
expect "multiuser: restart, invoked by the same session"  'GUESS alice \(7,7\).*result msg: 1.*errors: 0' ./mur.sh mua 9440 multiuser alice
expect "multiuser: restart, invoked by another session"   'GUESS alice \(7,7\).*result msg: 1.*errors: 0' ./mur.sh mub 9450 multiuser bob
expect "minput: two sessions invoke the endpoint of a third"  'GUESS alice \(7,3\);;GUESS alice \(7,7\);;errors: 0' ./mu2.sh mu 9430 multiuser
expect "collectc: restart"                               'collected: \["[ab]","[ab]"\] results: 1 called: 1' ./runcol.sh col collecttest 9960

# --- jobs and calls to other nodes (AppJob). The summary line says: the result and the number of BACK arrived
job() { AJ_SLOW=$1 ./runajob.sh "$2" "$3" "$4" ajob "$5"; }
expect "ajob: job in the body of the called node, it falls"        'RESULT \(1,2\); BACK: 1'  job 8000000  j1 jobterm n2 9700
expect "ajob: nested runAt, the inner node falls"                  'RESULT \(12,0\); BACK: 1' job 8000000  j2 nested  n2 9710
expect "ajob: job before an applicative, the caller falls"         'RESULT \(1,2\); BACK: 1'  job 15000000 j3 caller  n0 9720
expect "ajob: job before a call, the caller falls"                 'RESULT \(1,0\); BACK: 1'  job 15000000 j4 seqjob  n0 9730
expect "ajob: job inside a term, nothing falls"                    'RESULT \(1,2\); BACK: 1'  job 3000000  j5 injob   none 9740
expect "ajob: job inside a term, the caller falls"                 'RESULT \(1,2\); BACK: 1'  job 15000000 j6 injob   n0 9750
expect "ajob: a term of two calls"                                 'RESULT \(4,2\); BACK: 1'  job 3000000  j7 seqterm none 9760
expect "jobTask: finished before the fall, it is not launched again" 'after-job: 1 / 0'       job 1000000  j8 task    n0 9770
expect "jobTask: the caller falls, the task is executed again"     'after-job: 1 / 1'         job 15000000 j9 task    n0 9780
expect "both nodes fall, the called one restarts first"            'RESULT \(1,0\);  BACK: 1' ./runboth.sh b1 n1 ajob 9790
expect "both nodes fall, the caller restarts first"                'RESULT \(1,0\);  BACK: 1' ./runboth.sh b2 n0 ajob 9800
expect "ping: the called node starts after the call failed"        'RESULT \(1,0\);  BACK: 1' ./runping.sh pg ajob 9810

expect "files: only the closures of a job are stored, not the runAt ones" 'n0 during: closures=2 counted=2 zero=0;;n1 during: closures=0;;n0 after: closures=0 jobs=0;;RESULT \(1,0\); BACK: 1;;errors: $' ./runfiles.sh f1 ajob 9980

expect "files: the closures of the path to a job are all stored" 'n1 during: closures=2 counted=2 zero=0 broken-path=0;;n0 during: broken-path=0;;n0 after: closures=0 jobs=0;;RESULT \(1,0\); BACK: 1;;errors: $' ./runfiles.sh f2 ajob 9990 chain

expect "federated: two peers, three workers announced at runtime, every peer gets all the aggregates" 'n0: .*\[11002,11003\];;n0: .*\[11004\];;n1: .*\[11002,11003\];;n1: .*\[11004\];;errors: $' ./runfederated.sh fed federated 11000

expect "connect': a node that connects with add/.../y and the nodes of the other end get to know each other" 'n0: \[11100,11101,11102\];;n1: \[11100,11101,11102\];;n2: \[11100,11101,11102\];;errors: $' ./runconnect.sh conn connectnodes 11100
expect "exploreNet: a chain of three nodes, the crawl reaches the node that the leader does not know" 'n0: \[11300,11301,11302\] ;;errors: $' ./runpatterns.sh px patternstest 11300 explore
count  "exploreNetUntil: the same chain gives one result"  1 'n0: \[1131[0-2]\] $'  ./runpatterns.sh pu patternstest 11310 until
expect "clustered: one result per node"                  'n0: \[11320\] \[11321\] \[11322\] ;;errors: $' ./runpatterns.sh pc patternstest 11320 clustered
expect "mclustered: the results of the three nodes in one" 'n0: \[11330,11331,11332\] ;;errors: $' ./runpatterns.sh pm patternstest 11330 mclustered
expect "syncNodes []: the program does not go on"        'n0: $;;errors: $' ./runpatterns.sh ps patternstest 11340 syncempty
expect "job: the process is killed with SIGKILL right after a job, the restart goes on after it" 'run1: before 1 after 1  run2: before 0 after 1' ./runjobkill.sh jk jobkill 11500

# --- the link between two nodes fails in the middle of a stream (both alive), and a node dies in the middle of a stream
if [ -w /etc/hosts ]; then      # runcut.sh writes /etc/hosts
  expect "streamcut: the link fails and recovers, every result arrives"  'missing:  none  pending jobs: 0  cut: [1-9]'  ./runcut.sh cut streamcut 11200
fi
expect "streamcut: the calling node dies, the called one stays idle"     'called node idle: yes  connection errors: 1'    ./rundead.sh dead streamcut 11210

expect "claimjobs: several pings launch each job only once"               'claimed: 1 0'                              ./claimjobs

expect "lostsend: the request of a call is lost, the job sends it again"   'called=1 got=1 jobs=0'                     ./runlost.sh lostreq lostsend 11220 request
expect "lostsend: the response is lost, the call is executed again"       'called=2 got=1 jobs=0'                     ./runlost.sh lostresp lostsend 11230 response

expect "replay: failures are stored, run again later, packed and run again in an empty directory" 'TEST END 12 of 12' ./runreplay.sh

echo "$((n - FAILS)) of $n scenarios passed"
exit $FAILS
