# The random program generator

A test system for Transient that generates **random programs** and checks them against a **pure oracle**.

Most tests check the cases that somebody thought of. The generator checks the cases that nobody thought of: it builds
programs by combining the operators of the library (`<|>`, `>>=`, `<>`) with asynchronous and remote atoms, computes
**what the program must produce** with a pure function, runs the real program, and compares. Any difference is a bug in
the library, in the oracle, or in our understanding of the semantics, and every one of them has been informative.

It is the only test of the stack that

* explores combinations of operators, nesting and timing automatically, instead of the ones written by hand;
* has a **formal specification** executable as a pure function (the oracle), not only examples with expected values;
* runs the same programs **in a cluster of nodes** (`runAt`, `wormhole`, `teleport`), where the result must not depend on
  where each part of the computation runs;
* **reduces** a failing program to the smallest one that still fails (shrinking), so that a failure is a small
  program that can be read.

## The idea

A program is first a pure value, a `Tree` (`tests/GeneratorCore.hs`). From the tree we derive three things:

| function  | what it gives                                                                                  |
|-----------|-----------------------------------------------------------------------------------------------|
| `render`  | the text of the program, with no parentheses except the explicit `Group`s                      |
| `eval`    | the expected results, as events with a **logical time** (a pure function)                      |
| `compile` | the `TransIO` / `Cloud` computation that is run and compared with `eval`                       |

Because the text has no parentheses of its own, it means what the tree says only if the precedences used to build the tree
are the real ones of Haskell (`>>=` 1, `<|>` 3, `<>` 6). So the generator checks the precedence rules too.

### Atoms and operators

| atom           | meaning                                                  |
|----------------|----------------------------------------------------------|
| `Ret`          | `return x`: one result, inline, at the start time        |
| `Async d`      | `async` that waits `d` units of logical time             |
| `React d`      | the same, through `react` (an event)                     |

| operator   | semantics modeled by the oracle                                                                    |
|------------|----------------------------------------------------------------------------------------------------|
| `a <\|> b` | the results of `a` and of `b`; `b` runs only if `a` produced nothing inline                         |
| `a >>= f`  | for each result of `a` at time `t`, the results of `f` applied at time `t`                          |
| `a <> b`   | *combineLatest*: each time a result arrives at either side, and both sides have a value, their combination is a result (it is **not** the cartesian product) |

Every asynchronous atom has an explicit delay (`threadDelay (d * unit)`), so the arrival time of every result is
deterministic: the oracle computes *what* and *when*. `UNIT` (environment variable, microseconds per unit of logical time,
default 60000 locally and 300000 in the cluster) must be large compared with the latency of a call.

The programs whose prediction is ambiguous (for example two results at the same instant when the order matters) are
discarded, not "fixed": the oracle only claims what the semantics determine.

### Cloud: the same programs in other nodes

`tests/GeneratorCloud.hs` runs the same trees in a cluster of four nodes of one machine. The tree has three more forms:

* `At k t`: `runAt node_k t` (the whole of `t` runs in the node `k`);
* `Worm k t` and `Port`: `wormhole node_k t` and `teleport`, to jump in a wormhole more than twice or to leave the
  computation in the other node (`GEN_TELE=1` enables them; `At k t` is `Worm k (Port >>= t >>= Port)`).

The oracle is the same one: **the location of a computation does not change its results**. It only adds the tag `@k`
of the node where each value was computed, so a result that ran in the wrong node is a failure too. A program with
teleports that stay in the other node is taken back with a last `wormhole origin teleport` (`closeAtOrigin`).

All the nodes build the same tree (same `SEED`), because a called node replays the program from the root.

## Running it

### Local (a single process)

```
cabal test generator                                      # 50 random programs, random seed
cabal test generator --test-options="200 seed=1 ordered"  # 200 programs, seed 1, results compared in order
```

or, once built, directly: `generator [N] [seed=S] [nomon] [ordered] [serial|parallel]`.

* `N`: number of programs (default 50). The program `i` is the one of the seed `S + i`.
* `seed=S`: the starting seed; without it a random one, which is printed.
* `nomon`: no `<>`. `ordered`: the order of arrival is also compared (the programs with ties are discarded).
* `serial|parallel`: force the execution mode of the computation.

It prints one line per program and a summary. The exit code is the number of programs that failed. **Every failure
prints the command that runs only that program again** (`replay:`).

### In a cluster (Cloud)

The cluster runner is a script, not a cabal test: it starts four nodes per program and needs a local disk.

1. Build the binary (once, and again after changing the library):

   ```
   cd transient-stack
   cabal build transient-universe:lib:transient-universe
   cabal exec -- ghc -package transient -package transient-universe -package bytestring -package directory \
       -package unix -package TCache -package random -threaded -O1 -itransient-universe/tests \
       -outputdir /tmp/bld-gc -o /tmp/dtests/generatorcloud transient-universe/tests/GeneratorCloud.hs
   cp transient-universe/tests/distributed/rungeneratorcloud.sh /tmp/dtests/
   ```

   Run from a **local disk** (`/tmp/dtests` here): the mounted folders do not support `mkfifo` and are slow.

2. Run it:

   ```
   cd /tmp/dtests
   ./rungeneratorcloud.sh <tag> generatorcloud <base port> <seed> <trials> [parallel]
   ./rungeneratorcloud.sh gc1 generatorcloud 30000 0 20 4     # 20 programs, seeds 1..20, 4 clusters at a time
   ```

   * `tag`: name of the folder `run-<tag>` with the console of every node (`run-gc1/p<i>/n<k>/out.log`) and the result.
   * `base port`: the program `i` uses the ports `base + 4*i` .. `+3`. Take a range that nobody uses (two runs at the
     same time need different ranges).
   * `seed`, `trials`: the program `i` is the one of the seed `seed + i`.
   * `parallel`: clusters at the same time (default 4). Each program runs in a cluster **of its own** (a leader and
     three nodes of this machine): the nodes identify a closure by the path of the execution, not by the code, so a
     cluster that has run another program is not a test of the library.

   A cluster takes up to 40 seconds. 20 programs with 4 clusters at a time take a few minutes.

3. Read the result. One line per program and the summary; the exit code is the number of failures:

   ```
   ok   3  return "x" >>= \x -> asyncD 2 x <|> reactD 1 x
   ok   4  return "x" >>= \x -> asyncD 4 x <|> (reactD 4 x <> asyncD 1 x <|> at 2 (asyncD 5 x))
   FAIL 17  return "x" >>= \x -> (at 3 (at 1 (asyncD 3 x) <> return x <> asyncD 6 x <> at 2 (asyncD 6 x))) <> return x <|> reactD 2 x
        expected ["x","x@3@1@3x@3x@3x@3@2@3@0x"]
        got      ["x","x@3@1@3x@3x@3x@3@2@0@0x"]
        replay:   SEED=16 TRIALS=1
   passed 19 of 20   failed 1   seed=0
   ```

   The program is printed in the notation of the generator: `asyncD d x` is an `async` of `d` units, `reactD d x` the same
   through `react`, `at k t` is `runAt node_k t`. A value carries the nodes that it went through: `x@3@1` is a value
   that was computed in the node 3 and then in the node 1; the last `@k` is where it arrived. A result that is right
   but computed in the wrong node is a failure.

4. Run again only the failed program, with the `replay:` line (the seed is the one of the program minus one):

   ```
   ./rungeneratorcloud.sh rp generatorcloud 31500 16 1 1
   ```

   The console of each node is in `run-rp/p1/n0/out.log` (the leader) to `n3`. If the library is compiled with the
   `debug` flag (`cabal build --constraint="transient +debug"`), the nodes print the trace of the execution.

Environment variables (they are read by the nodes, so set them before the script): `UNIT` (microseconds of a unit of
logical time; default 300000 in the cluster, 60000 locally: it has to be large compared with the latency of a call),
`GEN_TELE=1` (also `Worm`/`Port`, see above), `TREE="<text of a tree>"` (run that program instead of the one of the seed),
`SEED` and `TRIALS` (for the nodes; the script sets them).

### Reducing a failure

```
distributed/shrinkgeneratorcloud.py <file with the text of the tree> [repetitions] [parallel]
```

`generatorshrinks "<tree>"` prints the programs that are simpler than a given one (a term instead of the operation, an atom
that runs in the same node, shorter delays). The script runs them in clusters of their own and goes on with the first that
still fails, until none does. A program that fails only some of the times is repeated `repetitions` times. A candidate is
only valid if its text parses back to the same tree, otherwise the program run would not be the one evaluated.

## What it found

Every item was a real bug found with a program that nobody had written:

* A nested applicative whose first term is synchronous and the second asynchronous did not complete (`648016b`).
* Applicatives nested over two remote hops did not complete (`c819c78`).
* `federated` counted the workers in the synchronisation of the peers (`e4d5898`).
* Two different closures got the same name: an applicative that ended without a value hashed like the one that resolved
  (`hashWait`), and the alternative after an `async` in the first term of an applicative started at the same hash as its
  second term (`hashAlt`).
* A call inside a `collectc` reused the closure of a previous call as destination while its content hung from the root
  (see "What follows a collect" in `AGENTS.md`).

## Not covered yet

* Stops and restarts of nodes (the atom would be a node that falls and comes back).
* `job` and `collect` as atoms.
* The same generator for the Rust port (`transient-rs`): the oracle is language independent, only `compile` changes.
* The Cloud generator is not in `runeverything.sh` nor in `cabal test`.

## Files

| file                                          | what it is                                                     |
|-----------------------------------------------|----------------------------------------------------------------|
| `tests/GeneratorCore.hs`                      | the tree, `render`, `eval` (the oracle), generation, `shrinks` |
| `tests/generator.hs`                          | local runner (`cabal test generator`)                          |
| `tests/GeneratorCloud.hs`                     | runner in a cluster                                            |
| `tests/GeneratorShrinks.hs`                   | prints the simpler programs of a given one                     |
| `tests/distributed/rungeneratorcloud.sh`      | runs N programs, one cluster each                              |
| `tests/distributed/shrinkgeneratorcloud.py`   | reduces a failing program                                      |
