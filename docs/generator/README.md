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

Local (a single process):

```
cabal test generator                                      # 50 random programs
cabal test generator --test-options="200 seed=1 ordered"  # 200 programs, seed 1, results compared in order
generator 1 seed=<S> [nomon] [ordered] [serial|parallel]  # one program again
```

`nomon` generates no `<>`; `ordered` also compares the order of arrival; `serial|parallel` forces the execution mode.
The exit code is the number of programs that failed. **Every failure prints the command that runs only that program
again.**

In a cluster (`tests/distributed/rungeneratorcloud.sh`):

```
distributed/rungeneratorcloud.sh <tag> generatorcloud <base port> <seed> <trials> [parallel]
```

Each program runs in a cluster of its own (a leader and three nodes, ports `base + 4*i`), several clusters at the
same time. The nodes identify a closure by the **path of the execution**, not by the code: two different programs that reach
the same path would use the closure of the other one, so a cluster that has run another program is not a test of the
library. Binaries: `tests/GeneratorCloud.hs` (`generatorcloud`), `tests/GeneratorShrinks.hs` (`generatorshrinks`).

Run the scripts from a local disk (`/tmp`), not from a mounted folder: the mounts do not support `mkfifo` and are slow.

Environment: `SEED`, `TRIALS` (per cluster), `UNIT`, `GEN_TELE=1`, and `TREE="<text of a tree>"`, which runs that program
instead of the one of the seed.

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
