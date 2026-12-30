# AGENTS.md

This file provides guidance to agents when working with code in this repository.

## Build/Test Commands (Non-Obvious)

- **Debug compilation**: `cabal install -f debug test-transient1 --overwrite-policy=always`
- **Run monitor in debug mode**: `runghc -w -threaded -rtsopts -i../src -i../../transient/src ../app/server/Transient/Move/Services/MonitorService.hs -p start/localhost/3000`
- **Run test suite in debug mode**: `runghc -DDEBUG -w -threaded -rtsopts -i../src -i../../transient/src TestSuite.hs`
- **Run examples**: `runghc -DDEBUG -w -threaded -rtsopts -i../src -i../../transient/src flow.hs -p g 2>&1 | tee 8000.ansi`
- **Compile examples**: `ghc -DDEBUG -w -threaded -rtsopts -i../src -i../../transient/src flow.hs 2>&1 | tee 8000.ansi`

## Code Style & Architecture (Non-Obvious)

- **Distributed computing patterns**: Use `wormhole` for node communication, `teleport` for stack transport
- **State management**: Non-serializable mutable variables in stack are kept across successive invocations
- **Exception handling**: `onException` handlers execute in LIFO order (last defined, first executed)
- **Exception recovery**: Use `continue` to stop propagation and resume normal execution after handler
- **Event propagation**: `forward` is the general primitive for event control, `continue` is `forward` for exceptions
- **Concurrency patterns**: `collect` with `threads` parameter controls parallelism level
- **Logging system**: Uses custom logging with `logged` and `loggedc` for checkpointing and recovery
- **Handler inheritance**: Event handlers (`onException`, `onUndo`, `onFinish`) are inherited by child threads
- **Finalization**: `onFinish` handlers execute exactly once when entire computation branch finishes

## Project Structure (Non-Obvious)

- **Main packages**: `transient` (core), `transient-universe` (distributed), `transient-universe-tls` (secure comms), `axiom` (web UI)
- **Test organization**: Tests are in same directory as source files, not separate test folders
- **Cross-compilation**: Supports GHCJS for browser execution alongside native compilation
- **Dependency resolution**: Use `cabal install --lib --package-env . <library>` when libraries not found

## Testing Patterns (Non-Obvious)

- **Single test execution**: Use `runghc` with specific include paths rather than cabal test
- **Distributed testing**: Tests require multiple nodes running on different ports
- **Debug output**: Use `-DDEBUG` flag and pipe to ANSI color files for log analysis
- **Performance profiling**: Built-in profiling with `-prof -fprof-auto -rtsopts`

## Critical Gotchas

- **File encoding**: Use `sed -i 's/\r//g' file` if encountering "No such file or directory" errors
- **Docker development**: Many scripts assume Docker environment with specific image
- **WebSocket connections**: Browser nodes use WebSockets, server nodes use sockets
- **State recovery**: Execution logs are serialized and can restore computation state
- **Handler ordering**: `onException` handlers execute in reverse order of definition (LIFO stack)
- **Thread safety**: Event handlers propagate to child threads automatically via state inheritance
- **Resource cleanup**: Use `onFinish` for guaranteed cleanup, not `onException` for resource management
- **Exception control**: `continue` resumes execution AFTER the handler scope, not at the failure point

## Random program generator (see `docs/generator/README.md`)

- **What it is**: random programs of `<|>`, `>>=`, `<>` with async/react atoms (and `runAt`/`wormhole`/`teleport` in a cluster), checked against a pure oracle with logical time. Run it before touching the applicative (`CEngine`/`LEngine`): `cabal test generator`.
- **Cluster runner**: `tests/distributed/rungeneratorcloud.sh <tag> generatorcloud <base port> <seed> <trials> [parallel]`; reduce a failure with `tests/distributed/shrinkgeneratorcloud.py`. Every failure prints the command that replays it.
- **Do not "fix" the oracle to make a program pass**: a discrepancy is either a bug of the library or a rule of the semantics that is not written down yet. Understand which before changing anything.

## Closures, collect and calls to nodes

- **Closure names are path hashes** (`hashStep`: `hashExec`, `hashDone`, `hashWait`, `hashApp`, `hashTerm`, `hashNode`, `hashAlt`). Two points of the program that give the same hash are the same closure in every node. An applicative that ends without a value takes `hashWait`; the alternative after an `async` in the first term of an applicative takes `hashAlt`.
- **Destination of `teleport`**: `ClosToRespond` (we are answering), else `lastClosureForConnection` (the last closure reached on that connection: calls in sequence continue the dialogue), else `dbClos0` (the root). `receive1` records the last closure with the id of the message connection, which is the one `teleport` reads.
- **What follows a collect starts at the root**: the branches of a collect are concurrent, so there is no "last closure" to continue from. `collectc` sets the closures of the connections to `dbClos0` when it ends, and `collect` removes `EndCollect` when it ends (by result, by time or by signal). Do not use flags for this: `EndCollect` (an `RState`) is the indicator of being inside a collect, in `collect` and `collectc`, with or without persistence.
- **`SLast`**: `notifyCallingNode` sends it to the closure to respond to when the threads of a branch end. It arrives while the code that follows the collect is already running, so nothing that follows may depend on that closure being alive.
- **A finalizer registered inside a collect fires at the end of the branch**, not at the end of the program: a resource that must live after the collect (a remote closure) cannot be finalized by the branch.

## Running the distributed tests

- Run the multi-process scripts (`runall.sh`, `assertone.sh`, `rungeneratorcloud.sh`) from a local disk (`/tmp`): the mounted folders do not support `mkfifo` and are slow. Three scenarios of `runall.sh` fail only because of that.
- `cabal test distributed` runs the 29 distributed tests of `AssertTests.hs` (`DISTRIBUTED_ONLY="27" cabal test distributed` for some). `runall.sh` runs 42 scenarios (about 35 minutes).
- `cabal test transient:test-transient` does not build (`Data.Default` is missing in its `build-depends`); compile `transient/tests/TestSuite.hs` with `ghc -package transient` instead.
