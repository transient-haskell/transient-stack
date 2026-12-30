# Unifying Async, Distributed, Reactive, and Transactional Code Under Two Binary Operators and Four Primitives

*And Addressing Persistent Problems in Software Engineering in the Process*

**Alberto Gómez Corona**

---

## Abstract

Software systems fracture across incompatible models: asynchrony uses callbacks, distribution uses RPC, reactivity uses streams, transactions use sagas. Each boundary introduces accidental complexity because these models do not compose. Long configuration files are one consequence: the glue that holds things together in a brittle way.

We identify a common root: these effects were unified separately but never together. We present a model with four foundational effects (continuations, an implicit typed state map, early termination, and a result log) from which any effect derives as a library function under two operators: `<*>` for combination and `<|>` for alternative. With standard sequencing, they induce a semiring over lifted operators, making formulas over effectful terms well-defined.

We implement the model in Haskell (Transient). A distributed PID controller, a crowdfunding workflow with automatic refunds, and many of the persistent problems surveyed in this paper become uniform instances of the same algebra, with no callbacks, RPC layers, or saga orchestrators; distribution, streaming, and recovery are library code.

The essential complexity of each domain remains; the accidental complexity of coordinating incompatible frameworks is replaced by the algebraic laws.

---

## 1. Introduction

Software systems have grown increasingly complex not because the problems they solve have grown harder, but because the tools used to build them have remained fragmented. The standard response to each new execution challenge (asynchrony, distribution, reactivity, transactions) has been a new framework, each with its own abstraction boundary that conflicts with the others. As argued in Section 5.19, the growing complexity of configuration files is itself a symptom of this fragmentation: composition logic that cannot be expressed in the program is displaced into declarative formats maintained separately.

We argue that the root of these difficulties lies in computer science: not the absence of unified models (lambda calculus, Pi-calculus [Mil92], CSP [Hoa78], and algebraic effects are all genuine unifications) but the absence of a unification that covers reactive event handling, concurrent execution, transparent distribution, transactional compensation, and fault recovery simultaneously at a level of abstraction directly usable by programmers. Section 3 traces the historical origin of this gap and explains why it propagates into engineering practice as incompatible frameworks.

**For the computer scientist**, the contribution is a small algebra with stated laws: two binary operators and four primitives that induce a semiring over lifted operators, whose distributivity is what makes formulas over effectful terms well defined. The laws are stated precisely enough to be candidates for machine-checked proof, and the type-level layer (`tltransient`) shows that the model admits static effect tracking in a required/provided (Hoare-style) discipline.

**For the software engineer**, the contribution is expressive power. The following example is from the reference implementation; it illustrates what the model makes possible, not what it requires syntactically. In the reference implementation, a distributed PID controller whose sensors are streams on remote nodes *is* the control formula itself —

```haskell
reactorControl = kp * (tSetpoint - temperature) + ki * integral err + ...
```

where `temperature` is a remote sensor stream and `flowRate` an HTTP endpoint, with no reactive framework, RPC layer, or session store (Section 5.5). The same algebra expresses a crowdfunding workflow with automatic refunds in ten lines (Appendix C.10).

This paper proposes such a foundation: four foundational effects from which all execution models derive as instances of the same algebraic structure, composable under two binary operators over standard sequencing. The engineering consequences follow from the unification. When effects such as concurrency, distribution, reactivity, and transactional recovery, among others, are combinations of the same primitives rather than separate frameworks, their incompatibility is reduced, not because the engineering problems are addressed separately, but because they are no longer separate problems.

We demonstrate an implementation in Haskell (Transient), chosen as a reference language for its native support for first-class continuations and algebraic effect composition. The model is not Haskell-specific: the primitives, their laws, and the derived effects are language-agnostic, and the portability argument is in Section 8. Code examples throughout the paper use Haskell syntax; the model can be implemented following the specification in this document in practically any language.

The term "algebra" in the title is used in the precise sense: lifting any pure binary operator through `<*>` yields an operator that, together with `<|>` as addition and `empty` as zero, satisfies the laws of a semiring, so any algebraic structure defined over pure values can be lifted to effectful computations while preserving its properties (Section 4.6, Appendix A).

We claim the following contributions:

1. **Identification of a common root cause** for a broad class of persistent problems in software engineering: the absence of a unified computational model covering concurrent, distributed, reactive, and transactional effects, among others, at a level of abstraction directly usable by programmers.

2. **A formal model** built on four foundational effects, two binary operators, and four basic primitives, under which the following effects derive as library functions:
   - Exception handling and typed backtracking
   - Transactional compensation and saga-style recovery
   - Resource management and finalization
   - Reactive streaming from push and pull sources
   - Transparent distributed execution with stack continuity
   - Persistence and fault-tolerant long-running workflows
   - Parallel composition and thread lifecycle management
   - Compositional web applications with stateful multi-step interactions
   - Compositional standard input and configuration management
   - N-to-N communication via reactive channels

3. **Algebraic laws** (a semiring structure induced over lifted operators by `<*>` and `<|>`) that formally justify lifting any binary operator from pure values to effectful computations, including distributed, streaming, and parallel terms.

4. **A universal efficient language-agnostic serialization/deserialization of continuations**, addressing the three classical objections to distributed continuations and showing that full stack continuity can reduce network traffic relative to RPC.

5. **A reference implementation** in Haskell (Transient, https://github.com/transient-haskell/transient-stack). An earlier version of the implementation at https://github.com/agocorona/Transient has received 600+ GitHub stars.

The paper follows a four-level structure. Section 2 states the practical problems (the contract of the paper). Section 3 identifies the effects involved in those problems and why their lack of composition is the common cause. Section 4 presents the core: operators, primitives, and the algebraic laws they satisfy. Section 5 shows how the core composes those effects, with one representative example per group. Section 6 assesses, problem by problem, what the model resolves, what it partially addresses, and what is out of scope. Section 7 discusses related work and Section 8 concludes. The appendices develop each level in depth: A (algebraic laws), B (derived effects in detail), C (annotated examples), D (problem survey and quick reference), E (type-level tracking and masterless architectures).

**A note on scope, length, and audience.** This paper covers a wide range of computational problems and their treatment under a single model. By necessity, each topic is treated at an overview level. Many of the effects described in Section 5 could merit a dedicated paper of their own. The goal is not exhaustive formal treatment of any single effect, but to demonstrate the breadth that a single compositional algebra can address.

This breadth is not incidental; it is the central claim. A paper about five of these effects would be a paper about an effect system. A paper about the breadth covered here is a paper about unification.

**Reading guide.** *Computer scientists:* Sections 3–4, then Appendix A (laws) and Appendix E (type-level tracking). *Software engineers:* Sections 2, 5 and 6, then Appendix C (examples) and Appendix B (effects in detail). Appendix D.4 is a one-page quick reference of operators, primitives, and laws.

## 2. Practical Problems in Software Engineering

The following table summarises the software engineering problems addressed by the model and the conventional mechanisms they replace. Full descriptions are in Appendix D.

| Derived effect | Problem addressed | Replaces | Ref |
|----------------|-------------------|----------|-----|
| Exception handling | Unpredictable control flow interactions | Runtime exception primitive | Sec. 5.1, App. B.9 |
| Backtracking | Logic incompatible with effects | Logic programming layer | §5.2 |
| Transactional compensation | Distributed transaction coordination | Saga orchestrator | Sec. 5.3 |
| Resource management | Bracketing incompatible with async/distributed | `bracket`/`finally` constructs | §5.4 |
| Reactive streaming | Callback problem, abstraction break | Reactive framework | Sec. 5.5 |
| Transparent distribution | Local/remote abstraction boundary | Distribution framework | Sec. 5.15, App. B.11 |
| Persistence and fault tolerance | Dedicated checkpointing infrastructure | Checkpointing systems, message queues, restart supervisors | Sec. 5.13 |
| Parallel composition | Multithreading breaks compositional reasoning | Locks, STM, actor frameworks | Sec. 5.7, App. B.8 |
| Compositional iteration | Loops are opaque to composition | `for`/`while` loops | Sec. 5.8, App. B.1 |
| Direct-style callback integration | External frameworks invert control flow | Callback registration, event handlers | Sec. 5.9 |
| Compositional N-to-N communication | Channel listening breaks compositional flow | Message queues, select loops | Sec. 5.10, App. B.2 |
| Compositional input sources | Input APIs are mutually incompatible | readline loops, HTTP routers | Sec. 5.11, App. B.3 |
| Compositional blocking I/O | Pull-based I/O blocks thread and breaks composition | Async/await, thread management | Sec. 5.12, App. B.4 |
| Compositional web applications | Multi-step web state requires external session infrastructure | Session stores, framework stacks | Sec. 5.14, App. B.10 |
| Batch recovery | Long-running jobs require separate infrastructure | Job queues, checkpointing systems | Sec. 5.13, App. B.5 |
| HTTP as named continuation | Web requests and interactive flows are incompatible | HTTP routers, RPC frameworks | Sec. 5.14, App. B.10 |
| Distributed stack continuity | RPC degrades execution context at every hop | RPC, parameter serialization | Sec. 5.15, App. B.11 |
| Compositional user interfaces | UI event domain has no algebraic composition with effects | React, virtual DOM, event bus | Sec. 5.16, App. B.6 |
| High-availability infrastructure | 24/7 availability requires external orchestrators, state replication, and centralised coordination | External orchestrators (Kubernetes, supervisors), load balancers, state replication | Sec. 5.6, App. E |
| Configuration complexity | Wiring logic externalised into config files | YAML/JSON config, annotations | Sec. 5.19, App. B.12 |

## 3. The Effects Behind the Problems

The problems of Section 2 are not independent difficulties that happened to accumulate. Behind each stands a small set of computational effects (asynchrony, concurrency, distribution, transactional recovery, reactivity, persistence), and the problems arise where those effects meet: A callback is asynchrony failing to compose with sequencing. A saga orchestrator is transactions failing to compose with distribution. A session store is interaction state failing to compose with stateless HTTP. The common cause is not any effect in isolation but the absence of a structure under which they compose.

Computer science has unified models of computation: lambda calculus for sequential computation, Pi-calculus [Mil92] and CSP [Hoa78] for concurrency, the actor model [Hew73] for distributed message passing, and algebraic effect systems for user-defined effects. The problem is not the absence of unification but its scope: none of these unifies, at a level of abstraction directly usable by programmers, the full combination of effects that real software requires. Each captures some concerns and leaves others out. The consequence is that practitioners work with multiple incompatible frameworks, each grounded in a different theoretical model that was never unified with the others.

The gap can be traced historically. The Unix model of the 1970s was compositional in a precise sense: blocking single-stream I/O composed freely with pure computation within a single thread, and the shell composed whole programs through pipes. That foundation was broken by three successive disruptions:

- **GUIs (1980s):** a second input source (mouse events) the blocking single-thread model could not accommodate
- **Networked sockets:** multiple concurrent connections requiring non-blocking I/O
- **The web:** stateless HTTP, session management, and distributed systems with partial failures

Each disruption demanded an event-driven model incompatible with sequential composition. Threading solved blocking while introducing race conditions and synchronisation; two threaded computations cannot be combined under a binary operator without coordination infrastructure. The event loop and object-oriented programming organised the result, but OOP is oriented toward message dispatch and encapsulated state, not composition of data flows. The compositional simplicity of Unix was replaced by objects, callbacks, threads, and handlers wired together by hand, reminiscent of the hand-wired backplanes of early computers before standardized connectors. Subsequent paradigms (reactive programming, actor models, saga patterns) each addressed one symptom without addressing the cause.

A further symptom of this fragmentation is visible in the APIs of conventional frameworks: their primitives tend to have large numbers of parameters. Two categories of parameters accumulate as composability breaks down:

- **State transport parameters.** When sequential composition breaks at a boundary, state available implicitly in the continuation must be passed explicitly as arguments. A callback cannot access the variables in scope at its registration point unless explicitly passed them.
- **Continuation parameters.** Event handlers, exception handlers, completion callbacks, and iteration bodies are manual continuations. The programmer passes "what to do next" because the language cannot capture it automatically.

In a compositional model, both categories disappear. 

Consider the following mechanisms, present in virtually every production software system:

**Exceptions** signal that a computation cannot continue and transfer control to a handler. **Backtracking** signals that a computation should retry from a previous choice point. **Transactional compensation** signals that a completed computation must be undone. **Resource finalization** signals that acquired resources must be released regardless of how a computation terminates. **Reactive termination** signals that a stream has no more values to produce.

These are, structurally, the same operation: *a computation is interrupted and control is transferred to a previously registered handler*. Yet in conventional systems each is implemented as a separate primitive with incompatible composition rules. Exceptions in Java do not compose with transactional compensation without explicit coordination. Resource management via `bracket` in Haskell interacts with exceptions in ways that require careful reasoning. Saga orchestrators for distributed transactions are architecturally separate from the exception handling of individual services. Reactive stream termination is handled by a different abstraction layer.

The same fragmentation applies to the mechanisms that *continue* computation rather than interrupt it. Synchronous function calls, asynchronous callbacks, reactive event handlers, and distributed message handlers are all, structurally, the same operation: *invoke a continuation with a value*. Yet each requires a different programming model, and composing across them, for instance a synchronous function that calls an asynchronous service that emits a reactive stream, requires explicit adaptation at every boundary.

If all of these mechanisms are instances of a single pattern, a model in which that pattern is first-class and composable eliminates the fragmentation at its source rather than at each of its symptoms.

Continuations are the key mechanism that makes this unification possible [Fel88]. They were proposed for several of these problems in the past and largely set aside due to three practical objections (resource cost, non-serializability, and unavailability in most languages) plus a fourth: their reputation for enabling counterintuitive control constructs. The model addresses all four:

- **Resource cost.** The result log reconstructs execution state by reading stored results, not re-executing; the overhead is bounded and predictable [KSS18]. Unreferenced continuations are reclaimed through timeout-based expiry and garbage collection.
- **Serialization.** What crosses network boundaries is the log of results, not the continuation; non-serializable elements are handled by re-execution keys (Section 4.4).
- **Availability.** Most runtimes already implement continuations internally (coroutines, async/await, exception handling), and the model is correct without native support, using the log alone (Section 4.4).
- **Counterintuitive constructs.** Continuations are not exposed to the programmer; they are managed internally by four primitives. The programmer writes sequential code under familiar operators. The expressiveness comes from the algebra, not from direct continuation manipulation.

---

## 4. The Four Foundational Effects

The model rests on four foundational effects: **continuations**, an **implicit state map** (TypeMap), **early termination**, and a **result log**. Of these, only two are strictly necessary for the model to be correct:

- **Early termination** (`empty`): required for `<|>` to function as an alternative operator
- **Result log**: required for checkpoint recovery, distributed execution, and state transport across boundaries

The other two are optimisations:

- **Continuations**: improve performance by avoiding full log reconstruction; the log alone is sufficient for correctness (Section 4.1)
- **TypeMap**: an ergonomic convenience that eliminates explicit parameter threading; the execution stack already carries all needed values (Section 4.2)

These are not primitives the application programmer uses directly; they are the internal substrate managed by the library. The programmer-facing API consists of the derived primitives in the table below (`abduce`, `react`, `teleport`, `local`, `tryState`, `getState`, `setState`, etc.), which the library implements in terms of these four effects. Section 5 presents the derived effects as the programming interface.

| Primitive / Operator | Type | Meaning |
|----------------------|------|---------|
| `>>=` | `m a → (a → m b) → m b` | Sequential composition |
| `<*>` | `m (a→b) → m a → m b` | Combination (series or parallel) |
| `<\|>` | `m a → m a → m a` | Alternative / parallel branch |
| `empty` | `m a` | Early termination; no result |
| `abduce` | `m ()` | Fork continuation into new thread; terminate current |
| `react` | `((a→IO())→IO()) → m a` | Register continuation as callback |
| `teleport` | `m ()` | Serialize log; send to remote node; terminate current |
| `local` | `m a → m a` | Checkpoint: save result to log; recover on restart |
| `tryState` | `m a` | Read TypeMap entry; yields `empty` if absent; compose with `<\|>` |
| `getState` | `Def a => m a` | Read TypeMap entry; returns `def` if absent (for types with a default) |
| `setState` | `a → m ()` | Write TypeMap entry |
| `back` | `e → m a` | Code backtracking: invoke typed handlers in reverse |
| `EVar` | `data EVar a` | Reactive variable: write to notify all subscribers |
| `wormhole` | `node → m a → m a` | Establish connection context for `teleport` |


### 4.1 Continuations

**Foundational effect 1.** The implementation language must support first-class continuations. A continuation represents the remainder of a computation from a given point: formally, a function from a value to a further computation. Continuations can be captured, stored, and invoked explicitly, allowing the program to transfer control arbitrarily without breaking the compositional flow.

The model uses simple continuations, not the scope-delimited form used in many effect systems. Early termination (Section 4.3) serves as an implicit scope boundary, making explicit delimitation operators unnecessary.

Continuations are stored in the state map (Section 4.2) at programmer-defined keys corresponding to conditions under which they should be invoked. This makes the set of active continuations explicit, inspectable, and composable.

First-class continuation support is not strictly required for a correct implementation. As described in Section 4.4, the result log alone is sufficient to reconstruct the execution state at any point; continuations are a performance optimisation, not a semantic requirement. An implementation in a language without first-class continuations can use the log mechanism exclusively.

### 4.2 Implicit Computation Context (TypeMap)

**Foundational effect 2.** The computation carries an implicit dictionary that travels with it, a store indexed by type, accessible anywhere downstream without being passed explicitly as a parameter. The concept is the same as Python's `contextvars`, Java's `ThreadLocal`, Kotlin's coroutine context, or C#'s `AsyncLocal`: a value set at one point in a computation is automatically available to everything called from that point, without appearing in any function signature.

The TypeMap is not semantically necessary; it is an ergonomic optimisation. The execution stack already carries all the information needed: any variable bound in the enclosing scope is accessible to everything that follows. The TypeMap exists to avoid threading commonly needed values explicitly through every intermediate function call. Without it, a database connection or configuration value would need to be passed as a parameter through every function in the call chain that happens to need it, including those that merely forward it. The TypeMap eliminates that boilerplate. It is the same tradeoff as dependency injection or thread-local storage in any other language: explicit parameter passing is always an option; the TypeMap is a convenience.

Rather than threading a configuration value, session identifier, or database connection through every layer of the call stack, any code can store it once and retrieve it downstream by type. This eliminates a large category of boilerplate parameters. The TypeMap is a pure (immutable) structure. Each branch naturally retains its own version at the point of branching; no copying is needed, as structural sharing provides this for free. Changes made downstream in one branch are not visible to siblings unless explicitly shared via `setRState`/`getRState`.

The store is open: any library can add its own entry types without modifying the computation's type signature. This is what makes the effect system open: new effects can be added as library functions without changing the computation type.

Alternative approaches (conventional effect systems, monad transformer stacks, algebraic effect libraries) require each state to be declared explicitly in every function signature and propagated through every call in the tree. A real program with dozens of independent state variables across libraries becomes unmanageable at that scale. The TypeMap reduces that burden significantly, trading static visibility for uniform composability. The `tltransient` layer recovers static verification for cases where it is needed.

The TypeMap has four roles:

- **Programmer-defined state:** any data the application needs to carry through the computation, retrieved by type without explicit passing
- **Continuation store:** saved continuations indexed by condition type
- **Effect state:** state required by derived effects (distribution, streaming, transactions)
- **Inter-effect communication:** effects composed together can communicate through shared TypeMap entries

**State isolation and sharing.** The TypeMap is an implementation detail of the library, not something the programmer interacts with directly. Values are stored via `setState` and retrieved via `tryState` or `getState` and are automatically propagated downstream to child threads but not shared laterally or upward. This gives controlled isolation by default: each branch receives the same snapshot of the state at the point of the fork, so algebraic composition behaves predictably regardless of execution order.

When shared mutable state between threads is needed, `setRState`/`getRState` creates a mutable reference that is shared across all threads that descend from the point where it was set. For example, to share a mutable value between two forked threads, call `setRState value` before `abduce`; both branches will then share the same mutable reference. The model does not impose immutability as a restriction; it provides controlled isolation as the default and explicit sharing as an opt-in. In practice the programmer rarely needs to reason about the TypeMap directly.

**Compile-time safety.** The TypeMap exposes two typed access primitives:

```haskell
tryState :: TransIO a          -- yields empty if absent; compose with <|>
getState :: Def a => TransIO a -- yields the stored value, or the type's default if absent

class Def a where def :: a     -- declares the default value for a type
```

`tryState` is for explicit compositional branching: it returns `empty` when the type is not present, activating the `<|>` alternative exactly as a `None` branch activates in Rust or Scala pattern matching: absence is a branch, not an error.

```haskell
-- branch on which type is present (no exceptions, no null checks):
idOrName <- (Left <$> tryState) <|> (Right <$> tryState) <|> doIfNone
```

`getState` is for types that have a declared default; it always returns a value, either the one stored or the type's `def`. Both are fully type-safe: the compiler verifies that the type retrieved matches the type stored. There is no runtime lookup failure.

### 4.3 Early Termination

**Foundational effect 3.** The language must support early termination: a computation can signal that it produces no result, stopping the current branch. This is the `<|>` operator in action, the fallback operator:

```
p <|> q    -- run p; if p produces no result, run q
```

Early termination serves two distinct roles simultaneously:

**As fallback.** `p <|> q` tries `p`; if `p` produces no result, `q` runs. This is the basis for alternatives, stream exhaustion, and any mechanism that branches on absence of a value. Think of it as a composable `null` check: instead of `if result != null then use(result) else fallback`, the algebra handles it structurally.

**As scope boundary.** When a computation terminates early, the current continuation scope ends naturally. This replaces explicit scope operators found in some effect systems.

Early termination is *data backtracking*, signalling that the current branch produces no value, triggering the `<|>` alternative. The model also supports *code backtracking* via the `back` primitive: unlike `empty`, which discards the current branch silently, `back` invokes typed handlers registered in the TypeMap in reverse order, used for transactional compensation and resource finalization. These two mechanisms are orthogonal and independent: `empty` does not invoke `back` handlers, and `back` does not trigger `<|>`. The distinction and its engineering consequences are described in Section 5.1.

### 4.4 Result Log

**Foundational effect 4.** Distribution requires transmitting computations across nodes. Continuations are not serializable in general; they are runtime structures that reference the memory space of a specific process. The result log resolves this without requiring continuations to be serializable.

The result log stores computed values: not code, not operations, but the results that computations have already produced. During checkpoint recovery, when execution reaches a point where a result is stored in the log, that result is used directly: the computation that produced it is not re-executed. The primitive `local` saves a result to the log and retrieves it during checkpoint recovery; it is the boundary between what has already been computed and what still needs to be computed:

```haskell
result <- local $ expensiveComputation  -- saves result to log on first run,
                                         -- retrieves from log on recovery
```

On first execution, `local` runs `expensiveComputation`, stores the result in the current log segment, and returns it. On checkpoint recovery, `local` reads the stored result directly and returns it without running `expensiveComputation` again.

The result log records the sequence of values produced by a computation up to a given point. Its primary function is to serialize and deserialize the execution stack, specifically the variables that are in scope at any given point in the computation. Crucially, the log is not a complete history of all values ever produced: completed sub-computations collapse to their final result, intermediate values are discarded, and only the variables actually in scope at the current point of execution are retained. The log is therefore minimal: it contains precisely what a conventional stack would contain at that moment, no more.

The log is structured as a chain of segments, each identified by a unique key and referencing its predecessor. The key type depends on the primitive: `minput` (HTTP endpoints) uses a human-readable name combined with a session identifier; `job` and `teleport` use a hash of the execution point. Each segment includes the key, a predecessor reference, and a reactive variable (EVar) that invokes the continuation when an input value arrives. All three share the same underlying `endpoint` primitive. The uniform structure is described in detail in Section 5.14.

Consequently, any point in a computation (including a `job` checkpoint or a distributed `teleport` call) can be invoked as an HTTP endpoint: the hash is the URL path and the log is the REST parameters. A computation that was interrupted, migrated, or simply paused at a checkpoint can be resumed by any external client that has the hash and the log, using the same mechanism as an ordinary web request. This makes the boundary between web service, distributed computation, and persistent workflow a matter of key naming rather than a structural distinction.

When a computation is interrupted, migrated, or recovered, log-guided execution resumes: the code advances through prior checkpoints, reading stored results from the log rather than recomputing them. All variables in scope are reconstructed to exactly the state they were at the point of interruption. The remote node returns its own log (the values it produces from the migration point onward), and the originating node advances by consuming that delta. The result is transparent continuation of a single computation across node boundaries.

This replay principle is related to the *thermometer continuations* of Koppel et al. [KSS18], which implement delimited continuations by replaying computation from the start, guided by a recording. The result log uses the same insight for a different purpose: transporting execution state across node boundaries and time rather than capturing a local continuation.

A key distinction: checkpoint recovery here is **incremental**: from the last ancestor continuation, not from the beginning. Each log segment recovers only the delta from the previous checkpoint, making the cost proportional to the distance between successive continuations. Koppel et al. cite MFlow [GC14], an earlier web framework by the present author, as a precedent for log-based session state recovery.

The same mechanism that enables distributed migration also enables web communication: sending and receiving REST request and response chains in web applications follows the same log-based protocol, without requiring a separate abstraction.

The result log serves multiple purposes:

- **Persistence and recovery:** a computation interrupted at any point can be resumed from its last checkpoint
- **Migration and distributed execution:** a computation can continue on a different node by transmitting its log, reconstructing the execution stack incrementally on the remote node. This is the basis for transparent distributed computing described in Section 5.15
- **Reproducible execution:** the log is the authoritative record of what a computation has produced, enabling re-execution of the same sequence of domain values for debugging deterministic failures
- **Web request handling:** the URL path of a web request is equivalent to a log from a named continuation, encoding the state of the computation from that entry point
- **Program configuration:** an interactive configuration session can be recorded as a log and reused automatically to configure subsequent instances, as described in Section 5.19
- **Stack reproduction:** the log reconstructs execution state without requiring native continuation support, enabling portability across languages

The result log interacts with the TypeMap: log state is stored as a TypeMap entry, making it subject to the same compositional rules as all other effect state.

**Serialization keys for non-serializable elements.** Not all elements of an execution stack are serializable. Exception handlers, sockets, mutable variables, and closures cannot in general be transmitted across a network boundary. The result log addresses this through serialization keys: annotations in the log that instruct the recovery mechanism on how to reconstruct non-serializable elements without transmitting them.

A *re-execution key* marks an operation or stack fragment as re-executable in recovery mode. Instead of serializing the handler or socket, the log records an instruction to re-execute the code that produced it. When the stack is reconstructed on the remote node, that code runs locally, producing the handler or socket in the new execution context. The non-serializable element is available to the continuation without having crossed the network.

An *alternative exclusion key* marks a `<|>` branch as excluded during recovery. When during checkpoint recovery that branch is skipped, following exactly the path the original execution took. This ensures the reconstructed stack is identical to the original without requiring the decision state to be serialized.

Together, these keys mean that serializability is not a global requirement of the model; only the log entries themselves must be serializable, and non-serializable elements are reconstructed locally on demand. This removes the last structural objection to remote continuation transport.

**Minimal log.** When a sub-computation completes, its intermediate log entries are replaced by its final result, analogous to how a function call is replaced by its return value on the call stack. Only live variables at the current point remain. The data transmitted between nodes is proportional to the live variables at transfer time, not to the full history.

Some entries (those affecting external state like sockets or mutable variables) are marked for local re-execution on the remote node rather than substitution. The log is minimal in the common case and correct in the general case.

**Continuations as an optimization.** The result log is semantically sufficient to implement the full model without native continuation support. To resume a computation from any point, checkpoint recovery advances through the log to that point and execution continues from there. Continuations are an optimization of this process: they avoid re-execution by keeping the execution state in memory, acting as a cache of the checkpoint recovery. This has a significant practical consequence: the model is portable to any language capable of storing values in a list and resuming from checkpoints, regardless of whether that language supports first-class continuations. Native continuation support improves performance but is not required for correctness.

In practice, first-class continuations are available in most modern language runtimes, since compilers and interpreters use them internally for tail call optimization, exception handling, coroutines, async/await, and garbage collection. Exposing them as a user-facing primitive is largely a matter of API design rather than new implementation: Python generators, Java virtual threads (Project Loom), JavaScript generators, Lua coroutines, and Ruby fibers are all forms of continuations already present in those runtimes. A Transient implementation in any of these languages can leverage existing runtime support rather than building continuation infrastructure from scratch.

**The result log as a universal protocol.** The roles enumerated above are not separate uses of the log that happen to share a representation; they are the same protocol applied along different axes. The log is the common medium through which otherwise incompatible systems communicate. It carries execution state between temporal executions of a program (checkpoint recovery) and between spatial nodes (distribution), but it is equally the protocol between machines of different architectures (x86, ARM, WebAssembly), since what crosses is a sequence of results, not machine code or memory layouts; between web client and server, since an HTTP request is a log addressed to a named continuation; and between the stored form of a computation and its execution, since a paused or persisted computation is reconstructed from its log on demand. Web service, distributed call, persistent workflow, and configuration session differ only in how the segment key is named and along which axis the log travels, not in the underlying protocol. In the same way that a narrow common format is what makes interoperation possible in any layered architecture, the result log is the narrow waist on which all of these converge: a single representation of what a computation has produced, from which its continuation can be resumed anywhere, at any time, on any architecture.

### 4.5 Optional Type-Level Effect Tracking (Haskell-specific)

The Haskell implementation includes an optional compile-time layer, `tltransient`, built on a graded type constructor:

```haskell
T (required :: [*]) (produced :: [*]) a
```

This tracks which effects a computation requires as preconditions and which it produces as postconditions, closer to Hoare logic than to conventional effect systems. Effects that appear in only one branch of `<|>` are tagged as `Maybe Effect`. Domain effects are empty types requiring no runtime machinery. Effect combination rules are programmer-extensible: effects can be summarised, discarded, or renamed. The TypeMap provides dependency injection equivalent to algebraic effect handlers. The full treatment, including comparison with Koka and examples, is in Appendix E.

---

### The Operators and Basic Primitives

The derived effects in this section are built from two binary operators (plus standard sequencing) and four basic primitives. A programmer familiar with any language can follow the examples with these definitions.

**Sequencing (`>>=`):** "do this, then do that with the result." The standard imperative statement sequence. `a >>= b` means: run `a`, take its result, pass it to `b`, run `b`. This operator is already present in every language as basic statement sequencing; it is not a contribution of this model. The two operators that this model adds over that foundation are `<|>` and `<*>`, referenced in the title.

**Combination (`<*>`):** "run both and combine their results with a function." `f <$> a <*> b` means: run `a` and `b` (possibly concurrently) and apply `f` to their results. (`<$>` is the map operator: `f <$> a` applies function `f` to the result of `a`; `<*>` then applies the result to the next argument.) Any binary operator works: `(+) <$> a <*> b` adds the results of `a` and `b`. If `a` or `b` produce streams of values, the formula recomputes automatically each time either produces a new value.

**Alternative (`<|>`):** "try the left; if it yields no result, try the right." On its own, `<|>` is a fallback operator. Combined with `abduce`, it becomes a fork: both sides run concurrently in separate threads, each producing values independently.

**`empty`:** "this branch yields no result." Used to signal that a computation is done, to exit a loop, or to trigger the `<|>` alternative. It is the explicit way to stop a branch and hand control to the right side of `<|>`.

**`abduce`:** "execute the preceding term in a new thread, then yield no result in the current thread, so the alternative `<|>` continues the current computation." The result is that the continuation (everything that comes after the `<|>` in the sequence) is fed with two different results in two different threads, each with its own copy of the shared state at the point of the fork. From the continuation's perspective, it simply receives values, without knowing or caring how many threads are producing them.

**`react`:** "register the current continuation as a callback with an external push source, then yield no result in the current thread." The effect is that when the external source fires the event, the continuation resumes with the event value. From the computation's perspective, it is a statement like any other, with no inversion of control and no structural break. Used for push-based event sources: UI callbacks, framework events, external libraries.

**`teleport`:** "serialize the result log up to this point, transmit it to the remote node via the current wormhole connection, and yield no result in the current thread." The remote node reconstructs the execution stack from the log and continues from that point. From the computation's perspective, subsequent statements run on the remote node without any structural change to the code.

`abduce`, `react`, and `teleport` share the same structure: each yields no result in the current thread, disappearing from the current computation, while performing its effect in another context (new thread, external callback, remote node). This is what allows all three to appear in `<|>` expressions composably, and what makes threading, reactivity, and distribution three instances of the same pattern rather than three incompatible mechanisms.

Although these building blocks are expressed here in Haskell syntax, they are not Haskell-specific concepts. All can be implemented in any programming language. Sequencing (`>>=`) is already present in every language as the basic statement sequence. The remaining primitives require library or runtime support, but as discussed in Section 8, the infrastructure needed exists in most modern languages either natively or in easily accessible libraries.

One important clarification: although the operators are binary (each takes two operands), they can be combined in any number and variety to form arbitrarily complex expressions. Just as arithmetic operators can be chained into formulas of any length (`a + b * c - d / e + ...`), these operators compose freely:

```haskell
result <- op1 <|> op2 <|> op3 <|> op4   -- any number of alternatives
total  = f <$> a <*> b <*> c <*> d       -- any number of combined computations
do x <- step1; y <- step2 x; z <- step3 y; step4 z  -- any length sequence
```

The `do` block notation is Haskell's syntactic sugar for sequential composition: each line `x <- step` runs `step` and binds its result to `x`. It is equivalent to `step1 >>= \x -> step2 x >>= \y -> step3 y >>= \z -> step4 z`, the same statement sequence that any imperative language expresses with variable assignment. The `<-` arrow binds a result to a name; it is the local equivalent of `=` in an assignment statement.

There is no limit on the depth or breadth of composition. A large application is simply a larger formula built from the same building blocks.

**Lifting arithmetic and other binary operators.** Because `<*>` combines two computations applicatively, any binary operator over pure values can be lifted to operate over computations:

```haskell
-- For any operator ⊕ over pure values (written as prefix function (⊕)):
ma ⊕ mb  =  (⊕) <$> ma <*> mb

-- Arithmetic operators lifted to computations:
ma + mb  =  (+) <$> ma <*> mb   -- (+) is addition as a prefix function
ma * mb  =  (*) <$> ma <*> mb
```

This means that arithmetic formulas written over plain values work equally well when the values are computations, whether local, remote, streaming, or reactive. A formula like `kp * (setpoint - sensor)` works whether `sensor` is a local variable, a remote distributed value, or a stream of values from a callback. When any term in the formula produces a new value, the formula recomputes automatically. The algebraic laws that justify this, specifically the semiring structure that `<*>` and `<|>` induce over lifted operators, are established formally in Appendix A.4.

**Algebraic structure in brief.** Lifting a pure operator through `<*>` yields an operator that, with `<|>` and `empty`, satisfies a semiring structure (distributivity over `<|>`, `empty` as additive identity and multiplicative absorber), which is what makes lifting arithmetic and other formulas to computations correct and predictable. The formal treatment is in Appendix A.4.


### 4.6 Algebraic Properties (Summary)

The operators satisfy the standard monad, applicative, and alternative laws, and, central to this paper, a semiring structure:

```
a <*> (b <|> c)  =  (a <*> b) <|> (a <*> c)   -- distributivity
empty <|> a      =  a                            -- additive identity
a <|> empty      =  a
empty <*> a      =  empty  -- -- series mode: a not launched; parallel mode: both run but result is empty
```

Distributivity, `f <$> (a <|> b) = (f <$> a) <|> (f <$> b)`, means that a formula applied to a stream of values produces a stream of results: each new value from `a` or `b` triggers a recomputation. A formula such as `speed = distance / time` where both terms are sensor streams (possibly on remote nodes) recomputes automatically on each new reading, with no explicit subscription logic and no knowledge of whether the terms are local or distributed. The laws hold because branches are isolated by construction (Section 4.2).

`<*>` has two execution modes. In series mode (used when effect order matters, as in parsers), the second argument is only launched after the first produces a value; `empty <*> a` therefore does not evaluate `a`. In parallel mode (needed for streaming), both terms run concurrently. The execution mode is stored in the computation state and is under programmer control via `threads`.

Commutativity is **not** claimed for effectful terms, and strict ordering of side effects is expressed with `>>=`. The full treatment (monad/applicative/alternative laws, observational preservation under composition, the interaction with unbounded IO, and the MonadPlus comparison) is in Appendix B.



---

## 5. Composing the Effects

The four foundational effects of Section 4, exposed through four basic primitives (`abduce`, `react`, `teleport`, and `local`) are sufficient to derive the mechanisms that conventional systems implement as incompatible primitives. These four primitives are the ones referenced in the title: each makes one foundational capability available as an ordinary statement: threading, reactivity, distribution, and checkpointing. Each subsection identifies the problem addressed and describes the derivation.

This paper proposes an algebraic model (operators, primitives, and laws) rather than a particular implementation. Code examples throughout this section and the appendices are from the reference implementation (Transient [GCA14], https://github.com/transient-haskell/transient-stack) and use Haskell syntax. They serve as evidence that the model is realizable and that the derived effects are expressible as ordinary library functions; any conforming implementation in another language would differ in syntax but not in structure. Full derivations and annotated examples are in Appendices B and C.


#### A. Control Flow and Transactions

### 5.1 Exception Handling

**Problem addressed:** Exceptions in conventional systems are a runtime primitive that interacts unpredictably with resource management and transactions.

**Derivation:** An exception handler is both a handler and a continuation saved in the TypeMap under the key corresponding to the exception type. When an exception occurs, the handler can stop (propagate), resume (call `continue` to invoke the stored continuation), or rethrow. Native exceptions from any language are caught and redirected into the same code backtracking mechanism automatically. The full derivation and interaction with transactions is in Appendix B.9.

### 5.2 Backtracking

**Problem addressed:** Backtracking in conventional systems requires a separate logic programming layer, incompatible with effectful computation.

**Derivation:** A backtracking point is a continuation saved in the TypeMap at a choice point. When a computation fails (signals early termination), the saved continuation is invoked, resuming execution from the choice point with an alternative value. Multiple backtracking continuations can be active simultaneously, each saved under a distinct TypeMap key, enabling non-linear backtracking over independent choice dimensions.

A distributed computation can backtrack across node boundaries using the result log to restore the relevant stack state.

### 5.3 Transactional Compensation

**Problem addressed:** Distributed transactions in conventional systems require an external saga orchestrator, architecturally separate from the computation it coordinates.

**Derivation:** A compensation handler is a continuation saved in the TypeMap under a compensation key. When a transactional step cannot be completed, `back` triggers the compensation continuation, which undoes the effects of completed steps in reverse order. No external coordinator is required; the compensation logic is part of the same computation as the forward execution, and is invoked by the same code backtracking mechanism as exception handling.

This unification has a practical consequence: the interaction between exceptions and transactional compensation, notoriously difficult in conventional systems, becomes clearer in this model. Both are continuations in the TypeMap invoked by code backtracking via `back reason`. The interaction between them is governed by the same mechanism: `back reason` invokes only the handlers registered for that specific type of reason, in reverse order. Exceptions and compensation handlers are therefore independent by type, each responding only to its own reason type, and their interaction is explicit and predictable rather than implicit and error-prone.

### 5.4 Resource Management

**Problem addressed:** Resource management in conventional systems requires bracketing constructs that interact poorly with exceptions and are incompatible with asynchronous and distributed computation.

**Derivation:** A resource finalizer is a continuation saved in the TypeMap under a finalization type key at the point of resource acquisition. Unlike programmer-triggered backtracking, finalization is invoked automatically by the thread lifecycle manager when a thread and all threads in its subtree have terminated, at which point the resource is provably unused and unreachable. The mechanism is described in detail in Appendix B.8, which covers the thread tree structure and the `onFinish` event that triggers finalization handlers.

#### B. Streaming and Persistence

### 5.5 Reactive Streaming

**Problem addressed:** Reactive and streaming systems require a separate abstraction layer that composes poorly with synchronous computation, introducing the callback problem and breaking direct style.

**Derivation:** A stream is a computation that invokes its continuation multiple times, once per value, and signals early termination when exhausted. There is no separate stream type; a stream is simply a computation that happens to produce multiple values. The source of those values can be a push callback (`react`), a recurring pull IO call (`waitEvents`), or any combination, running in a single thread or across multiple threads. The streaming problem reduces to invoking the same continuation as many times as needed, from whatever source produces values, without any structural distinction from a single-value computation.

Each value invokes its own continuation in a disjoint parallel branch; per-element operations (transformation, filtering) run concurrently without coordination. Aggregation across values uses `collect` (Section 5.7), which gathers N branches into a list. Multi-producer streams arise from `abduce` with `<|>`; no separate merge operator is required, and the programmer does not distinguish streaming from non-streaming computations.

**Reactive propagation under any operator.** When one or more terms in an algebraic combination are streams, the result is itself a stream that produces a new value each time any of its constituent terms produces a new value. This applies uniformly to any operator constructible from `<*>`.

Assuming a numeric type class for the computation, arithmetic operators apply directly to computation terms including distributed streams. The following example implements a distributed PID controller for a chemical reactor, where sensors are streams on remote nodes.

This example illustrates the consequence of uniform effect composition: the formula `kp * (setpoint - temperature) + ki * integral(error) + ...` is the domain expression a control engineer would write to specify the system. It is directly executable regardless of the effects used by its terms. `temperature` could be a local variable, a remote distributed value, a push callback, or a blocking pull; the formula is the same in all cases, because the effects are composed orthogonally to the domain logic.

```haskell
-- Distributed sensor streams
temperature = runAt sensorNode1 readTemp
pressure    = runAt sensorNode2 $ react onPressureChanged

-- Flow rate via HTTP endpoint
flowRate = minput "/flowInput" "endpoint for entering a new flowrate parameter" :: TransIO Double

-- Reactor control equation
reactorControl =   kp * (tSetpoint - temperature)
                 + ki * integral (tSetpoint - temperature)
                 + kd * derivative (tSetpoint - temperature)
                 * (pressure / pSetpoint)
                 + alpha * sin (omega * flowRate)
                 + compensation

-- Send control signal to actuator whenever reactorControl produces a new value
main = keep $ do
    signal <- reactorControl
    runAt actuatorNode $ setControlSignal signal
```

`reactorControl` is a stream: it produces a new control signal value each time any of its inputs changes. `temperature`, `pressure`, and `flowRate` are themselves streams from heterogeneous sources: a remote sensor poll, a push event from a remote node, and an HTTP endpoint respectively. The formula combines them with standard arithmetic operators. Each time any source produces a new value, `reactorControl` produces a new result and it is sent to the actuator node. No reactive framework or event bus is needed; the reactivity emerges from the combination of `<*>` and the streaming sources.

The same contextual efficiency argument that applies to distributed execution (Section 5.15) applies to streaming. A conventional stateless event handler must reconstruct its operational context on each invocation. In this model, the handler is a continuation with its full execution context preserved: TypeMap entries and all variables in scope at the waiting point. This context is established once and amortized across subsequent invocations, both between successive stream events and between distributed calls.

### 5.6 Persistence and Fault Tolerance

**Problem addressed:** Fault tolerance in conventional systems requires dedicated infrastructure (checkpointing systems, message queues, restart supervisors), each with its own abstraction boundary.

The `job` primitive unifies persistence, fault tolerance, and batch recovery under a single mechanism. The full treatment is in Section 5.13 (Appendix B.5), which describes how `job` checkpoints the result log to durable storage, how recovery resumes from the checkpoint log to restore execution state, and how `persistentCollect` extends this to long-running workflows that survive multiple restarts.

#### C. Concurrency and I/O

### 5.7 Parallel Composition

**Problem addressed:** Multithreading in conventional systems breaks compositional reasoning. Shared mutable state requires explicit synchronization (locks, semaphores, STM, or actor frameworks), each with its own abstraction boundary.

**Solution:** `abduce` captures the current continuation, launches it in a new thread, and signals early termination to the current thread. Combined with `<|>`, this yields parallel fork without new primitives. `abduce` creates a new branch; because the TypeMap is pure, each branch retains its own version from that point. Downstream mutations in one thread are invisible to others unless explicitly shared via `setRState`. `collect n timeout` gathers N results from parallel branches. `threads n` limits parallelism. `fork f = (do { abduce; f; empty }) <|> return ()` is a derived convenience that launches `f` in a new thread while the current thread continues. All compose under the same operators as any other effect. Full technical treatment in Appendix B.1; thread lifecycle in Appendix B.8.

### 5.8 Compositional Iteration

**Problem addressed:** Conventional loops are opaque to the algebra; a loop body cannot be composed under binary operators with other effects. Full treatment in Appendix B.1.


### 5.9 Direct-Style Callback Integration

**Problem addressed:** External frameworks that require callback registration (event systems, UI frameworks, network libraries) invert control flow. The programmer must provide a function to be called later, breaking the direct style of the computation and making composition with other effects impossible at the call site.

**Derivation:** The primitive `react` accepts a callback setter: a function that takes a callback and registers it with an external event source (the standard pattern of any event registration API) and returns a computation that produces values whenever the event fires. In Haskell notation, this signature is `(a -> IO ()) -> IO ()`: a function that receives another function (the callback) and performs the registration.

Internally, `react` provides the current continuation as the callback to the external framework. The framework calls the callback when the event occurs, which invokes the continuation and resumes the flow with the event value. 

From the perspective of the surrounding computation, `react onSomeEvent` is a statement like any other in the flow; it produces a stream of values that composes uniformly with all other effects. A computation that reacts to external events can combine any derived effects.

### 5.10 Compositional N-to-N Communication

**Problem addressed:** N-to-N communication between arbitrary points requires dedicated channel infrastructure with non-compositional listening loops. Full treatment in Appendix B.2.


### 5.11 Compositional Input Sources

**Problem addressed:** External input sources (console, web forms, UI events) use dedicated, mutually incompatible APIs that do not compose with the rest of the computation. Full treatment in Appendix B.3.


### 5.12 Compositional Blocking I/O

**Problem addressed:** Pull-based input sources force a listening loop that is opaque to the algebra. Full treatment in Appendix B.4. The HTTP socket case is in Section 5.14.


#### D. Distribution and Web

### 5.13 Batch and Interactive Computation

**Problem addressed:** Mixing interactive and long-running batch computation requires separate infrastructure (job queues, checkpointing systems) that does not compose with the interactive flow.

The `job` primitive checkpoints the result log to durable storage, enabling resumption after failure. `persistentCollect` accumulates results across restarts for long-running workflows such as crowdfunding or auctions. Details in Appendix B.5.

### 5.14 Compositional Web Applications and HTTP Endpoints

**Problem addressed:** Multi-step stateful web interactions require explicit session infrastructure. Each request handler is isolated from the others with no compositional connection.

**Solution:** Each step of a multi-step web interaction is a `minput` call, a named continuation that sends a JSON description of the endpoint to the client and resumes when the client responds. State between steps is reconstructed from the accumulated log chain; no external session store is required. HTTP endpoints, `job` checkpoints, and `teleport` calls all use the same underlying log segment mechanism (Section 4.4); the difference is only whether the key is a human-readable name or a hash. Full details in Appendix B.10.

### 5.15 Distributed Execution and Stack Continuity

**Problem addressed:** RPC invokes a remote routine with explicit parameters but carries no notion of the caller's execution stack. This makes it impossible to extend algebraic composition to the distributed domain; each RPC call resets the execution context and the algebra breaks at the boundary.

**Solution:** The `teleport` primitive serializes the result log to the remote node via a wormhole connection and yields no result in the current thread. The remote node reconstructs the execution stack from the log and continues from that point. The log is minimal by the self-collapsing mechanism described in Section 4.4; only the live variables at the point of transfer are transmitted. Parallel branches under `<|>` do not appear in each other's logs. Full treatment in Appendix B.11.

Full stack continuity is not a cost introduced by abstraction: it avoids repeated retransmission of context variables that stateless RPC requires on every call. When context is stable across calls, subsequent calls transmit less data than an equivalent RPC exchange. The three classical objections to remote continuations are introduced in Section 3 and addressed in full technical detail in Appendix B.11, together with `wormhole`, `runAt`, incremental log transmission, and timeout-based cleanup.

**Distributed algebraic operations.** Because `runAt` is an ordinary term in the algebra, any algebraic expression or sequence of operations over nodes composes without abstraction breaks. The reference implementation includes a `MapReduce` module with Spark-equivalent semantics: distributed datasets partitioned across connected nodes, with distributed `map` and `reduce` operations (shown here in Haskell; any conforming implementation would express the same structure):

```haskell
wordcount = reduce (+) . mapKeyB (\w -> (w, 1)) $ getText words nodes
```

Beyond MapReduce, any fold, scan, aggregation, or algebraic formula over node-resident data is expressible as a regular expression under `<*>`, `<|>`, and `>>=`. A distributed sum, a reactive join between remote streams, and a transactional workflow across nodes all use the same operators; there is no separate cluster programming model. The distributed operations are library functions derived from the same primitives as all other effects.

#### E. Integration and Configuration

### 5.16 Compositional User Interfaces

**Problem addressed:** UI event handlers do not compose algebraically with asynchronous operations, distributed calls, or other computational effects.

UI elements are computations that register event handlers as continuations in the TypeMap. Widgets compose under `<|>` and `<*>`. Details in Appendix B.6.

### 5.17 Compositional Standard Input

**Problem addressed:** Standard input is owned by a single blocking thread; combining two modules that both read from stdin requires explicit coordination.

A background routine multiplexes stdin, command-line arguments, and file input into a shared handler queue. `option`, `option1`, and `input` consume commands in LIFO order. A standard `--file filename` command reads commands from a file. Details in Appendix B.7.

### 5.18 Thread Lifecycle Management

**Problem addressed:** Thread lifecycle and condition detection over thread groups requires explicit management with no compositional mechanism.

The runtime maintains a thread tree with three lifecycle states: Alive, Dead, and Listener. Conditions detected on this tree trigger `onFinish` for resource release (Section 5.4), `killChildren` used by `collect` (Section 5.7), and `onWaitThreads` for stream closure and chunked HTTP (Section 5.14). Full details in Appendix B.8.

### 5.19 Configuration Complexity as a Composability Failure

**Problem addressed:** Modern applications require multiple configuration files (YAML, JSON, TOML), each with its own format, interpreter, and wiring logic. These are not just parameters but composition logic expressed outside the program because the program cannot express it directly.

**Solution:** In Transient, configuration is part of the program. `option` and `input` present questions inline, at the point in the code where configuration is needed. Each module defines its own questions without a central configuration file. The answers become the initialization log, which is saved and reused automatically on subsequent runs. The historical root of this problem, from IBM JCL to modern YAML, and the full argument are in Appendix B.12.

**Source code fragmentation.** The same lack of composability shapes codebases: a feature spanning UI to database cannot be written as one composable component, so each layer is integrated separately into its framework (frontend, backend, ORM), wired together in configuration. The directory structure of a project reflects the architecture of the tools, not of the problem. A composable model allows a complete feature (input, storage, reactive behaviour, error handling) to be a single library component.

### Summary

The table in Section 2 maps each derived effect of this section to the software engineering problem it addresses, the conventional mechanism it replaces, and the section or appendix where it is treated.

---

## 6. Assessment: Which Problems Are Addressed

Returning to the table of Section 2, the criterion for "addressed" is structural: a problem counts as addressed when the dedicated infrastructure that conventional systems require for it becomes unnecessary, not when its essential complexity disappears. The programmer still decides what to compensate, when to recover, and how to structure flows; what is eliminated is the accidental complexity of coordinating incompatible frameworks.

**Fully addressed by construction.** Callbacks and flow fragmentation, non-compositional concurrency, opaque loops, the incompatibility of exceptions/transactions/resources, saga orchestration, session state management, transparent distribution, persistence and high-availability recovery, configuration complexity, and reproducibility of execution. Each is a derived effect of Section 5: the conventional mechanism in the third column of the Section 2 table is replaced by a library function under the same operators.

**Partially addressed.** Architectural degradation, the specification-to-implementation gap, technical debt, API evolution, formal correctness, and dependency fragility. The model reduces the surface on which these act (one algebra instead of many frameworks, features as single components instead of cross-layer fragments), but all involve human and organizational factors beyond any computational model. The justification per problem is in Appendix D.2.

**Outside scope.** Software estimation, Conway's law, tacit knowledge transfer, legacy migration as such, and hardware trust (Appendix D.3). The model offers incremental adoption paths (Section 8) but does not claim to address these.

## 7. Related Work

### 7.1 Functional Reactive Programming

Functional Reactive Programming (FRP), introduced by Elliott and Hudak [Ell97], establishes the foundational insight that time-varying values and event streams can be treated as first-class values in a purely functional setting. Elliott's denotational semantics for FRP gives streams and behaviors a precise mathematical meaning and eliminates callbacks in reactive programming.

Subsequent work has significantly advanced the model. Yampa [HCN02] instantiated FRP using arrows (a generalisation of monads), providing better performance and cleaner separation of continuous and discrete semantics. Reflex [Tri15] provides a higher-order, deterministic FRP system for Haskell targeting native and browser environments, achieving practical scalability for large applications. These are mature, well-engineered systems with significant production use.

Transient shares the elimination of callbacks and the treatment of streams as first-class values. The difference is structural: in FRP systems, the stream type and the computation type remain distinct. A Yampa or Reflex computation cannot be combined with a distributed computation or a transactional computation under `<*>` or `<|>` without adaptation. In the proposed model, a stream is a computation that invokes its continuation multiple times; there is no separate type, and streams compose with distribution, transactions, and backtracking under the same operators.

### 7.2 Algebraic Effects and Effect Handlers

Algebraic effects, developed by Plotkin and Power [PP02] and later by Bauer and Pretnar [BP12], provide a general framework for user-defined computational effects with a clean separation between effect declaration and effect handling. Several systems implement this approach with varying tradeoffs:

**Eff** (Bauer and Pretnar [BP12]) is one of the earliest practical implementations of algebraic effects. Effects are declared as operations and handled by effect handlers that can intercept, transform, or re-interpret them. Eff provides strong static guarantees and a clear semantics, but does not address distribution, streaming, or cross-node execution.

**Koka** (Leijen [Lei17]) adds row-polymorphic effect types, enabling precise effect inference and composability. Koka's effect system is more expressive than most Haskell effect libraries in terms of static analysis. However, Koka's effects are scoped to a single execution context; there is no treatment of effects that persist through distribution, node migration, or computation recovery. The comparison with `tltransient` is discussed in Section 4.5.

**Frank** (Lindley et al. [Lin17]) takes a different approach, integrating effect handlers into the type system at a finer granularity. Frank eliminates the syntactic overhead of handler installation by making handling implicit in function application. Like Koka and Eff, Frank does not address distribution.

**Effekt** (Brachthäuser et al. [Bra20]; Ostermann) explores effect safety in object-oriented settings and addresses some limitations of earlier systems regarding effect polymorphism. Its focus is on static safety within a single node.

The common characteristic of these systems is that effects are declared separately and handled independently; composition of effects requires explicit handler stacking. Transient differs in that all effects derive from a single computation model with four fixed primitives under fixed binary operators. The composition operators are algebraically uniform across all effects. The tradeoff is that Transient sacrifices some static verification (the TypeMap is dynamic) in exchange for openness, uniformity, and treatment of distribution and recovery as first-class effects.

There is also a distinction in how contracts at the requirements level are expressed. Domain invariants such as `HasPaid` can be modelled in Koka or other algebraic effect systems using phantom types or type-level proofs. What `tltransient` offers is a required/provided effect model, a Hoare-logic style separation of preconditions and postconditions, that makes contracts at the level of business requirements explicit and checkable as part of the effect signature, rather than encoded separately in the type structure of the program. This required/provided model is more expressive for specifying what a computation needs and what it guarantees, and remains enforced across node boundaries, restarts, and execution interruptions.

**Ergonomic contrast.** A significant but easily overlooked difference is the cognitive load imposed on the programmer. In algebraic effect systems (Koka, Eff, Frank, Effekt), the programmer must learn a new programming style: declare effects, write effect handlers, understand handler stacking, and reason about row-polymorphism or similar type-level mechanisms. These are genuine intellectual demands, regardless of the expressiveness gained.

In the proposed model, the effect system is entirely hidden inside the library. The programmer does not declare effects, does not write handlers, and does not need to understand the algebraic structure to use it. They use derived primitives (`tryState`, `runAt`, `react`, `local`) that are ready to use as ordinary functions. The algebra is present, but only for the programmer who wishes to derive new primitives or verify properties; using existing ones requires no more theoretical background than using `async/await` in Python requires knowing the definition of a monad. The difference is that `async/await` does not compose; asynchronous and synchronous code remain structurally distinct, and combining them with concurrent, distributed, or transactional code requires crossing abstraction boundaries. Within the proposed model, composable definitions of `async` and `await` can be derived directly from the primitives, making no structural distinction between synchronous and asynchronous code and extending uniformly to concurrency, distribution, and transactions under the same operators. This is a different point on the expressiveness/accessibility tradeoff than algebraic effect systems occupy, and is relevant to the adoption argument of Section 8.

### 7.3 Delimited Continuations

Delimited continuations, introduced by Felleisen and developed through systems such as shift/reset and control/prompt, provide the foundation for many effect systems and are a standard tool for implementing backtracking, coroutines, and non-local control flow compositionally.

Transient uses simple undelimited continuations. Early termination subsumes the role of the delimiter, making explicit delimitation operators unnecessary and simplifying the primitive set while preserving composability.

### 7.4 Cloud Haskell and Eden

Cloud Haskell [EBH11] adapts the Erlang actor model to Haskell, providing primitives for distributed message passing, process spawning, and fault tolerance. It addresses the problem of distribution in a functional setting and provides a degree of composability within its own model.

Eden [LOP05] takes a complementary approach: it extends Haskell with process abstractions and stream communication, allowing parallel and distributed programs to be expressed as functional compositions of process skeletons. Eden explicitly separates coordination from computation and provides higher-level distributed programming patterns such as map-reduce as library functions.

Both systems are significant contributions to distributed functional programming. However, both treat distribution as a separate architectural layer with its own types and operators. A distributed program in Cloud Haskell uses different types and different composition rules from a local one. Eden's process abstractions are distinct from ordinary Haskell values. In the proposed model, distribution is a library function applied to an ordinary computation with no change to its type or operators.

Furthermore, neither Cloud Haskell nor Eden addresses reactive streaming, transactional compensation, or resource management within the same algebra as distribution.

### 7.5 Reactive Extensions and Stream Processing Frameworks

Reactive Extensions [Rx], available across many languages, and stream processing frameworks such as Apache Kafka Streams, Apache Flink, and Akka Streams provide rich operator algebras for stream composition. These systems achieve high expressiveness within the streaming domain.

However, they treat streams as a distinct type from ordinary computations. Composing a stream operator with a non-streaming computation (a database transaction, an exception handler, a distributed call) requires explicit adaptation. The stream algebra and the computation algebra are separate. In the proposed model, streams are computations that invoke their continuation multiple times under the same operator set.

### 7.6 Saga Pattern and Distributed Transaction Frameworks

The saga pattern, introduced by Garcia-Molina and Salem [GS87], addresses long-running distributed transactions by decomposing them into a sequence of local transactions with compensating actions. Implementations such as Axon Framework and choreography-based saga orchestrators provide infrastructure for this pattern.

In conventional saga implementations, the compensation logic is architecturally separate from the forward execution; it is registered in an external coordinator and invoked by infrastructure rather than by the computation itself. In the proposed model, compensation is a continuation saved in the TypeMap and invoked by the same early termination mechanism as exceptions. 

### 7.7 Actor Model [Hew73]

The actor model, as implemented in Erlang and Akka, provides a model of concurrent and distributed computation based on message passing between isolated processes. It achieves fault tolerance through supervision trees and compositional reasoning within the actor hierarchy.

The actor model does not provide a unified algebra across local computation, streaming, and distribution. Actors communicate through channels, which are not composable with the binary operators of the computation. In the proposed model, N-to-N communication is handled by EVars, which are composable within the same algebra. Furthermore, the actor model does not address the callback problem, transactional compensation, or backtracking.

### 7.8 Async/Await and Structured Concurrency

Async/await, as implemented in Python, JavaScript, Rust, and C#, addresses the callback problem by restoring direct style to asynchronous code. Structured concurrency, as proposed by Sústrik and implemented in libraries such as Trio, addresses the composability of concurrent tasks.

These systems restore composability within the asynchronous domain but do not extend it to distribution, streaming, or transactional effects. The async boundary remains a distinct abstraction layer. In the proposed model, there is no async boundary; a computation that happens to block or distribute is structurally identical to one that does not.

### 7.9 ObjectSpace Voyager [MS97]

ObjectSpace Voyager [MS97] (1997) was one of the earliest systems to implement mobile objects in Java: objects that could migrate between Java Virtual Machines carrying their state, and agents that could move computation across nodes. Voyager demonstrated that computation migration was feasible in a managed runtime and influenced subsequent work on distributed object systems and mobile agents.

Transient's `teleport` shares the conceptual goal of computation migration but differs in three respects. First, the unit of migration in Voyager is the object, a self-contained entity with state and methods. In the proposed model, the unit of migration is the current execution context, represented by the result log. Second, Voyager's migration is explicit and object-centric; the programmer moves objects deliberately. In Transient, migration is compositional: `teleport` is a statement in a sequential flow that composes with any derived effect under the same binary operators. Third, Voyager does not provide algebraic composition of migration with other effects; each migration is an isolated operation. In Transient, a computation that migrates can combine any derived effects, expressed as a composition of the same four foundational effects.

### 7.10 Unison

Unison is the system most closely related to Transient in ambition. It addresses the gap between the single-process model of most languages and the distributed nature of most production systems, and proposes transparent distribution as a first-class language property.

Unison identifies each definition by a hash of its syntax tree rather than by name, giving each definition a unique and deterministic address. This content-addressed model solves the serialization problem for distribution: dependencies are deployed on the fly and there is no need to write encoders and decoders at every network boundary.

Unison's effect system (called abilities) tracks effects in types, making it impossible for a function to use an ability it has not declared, allowing the programmer to see every interface with the outside world from the type signature.

Transient and Unison share the goal of transparent distribution and compositional effects, but differ fundamentally in their approach:

**Serialization mechanism.** Unison solves the non-serializability of continuations through content-addressed code: the code itself is deployable on demand. Transient solves it through the result log: the execution history travels instead of the code. The two approaches have different tradeoffs: Unison requires its own runtime and codebase infrastructure; Transient works within standard Haskell.

**Effect model.** Unison's `Remote` ability uses a local handler that serializes events and stores their order in a local task queue. This is not a theoretical limitation of Unison's model; with a different implementation approach Unison could support genuine concurrency. Indeed, Unison's content-addressed code and distributed-by-design semantics make it arguably the most natural substrate for implementing the composition model described in this paper. Transient's parallelism is native in the current implementation: `abduce` produces genuine concurrent threads whose outputs merge as a stream.

**Unification of effects.** Unison's abilities are declared separately and handled independently. Streaming, distribution, and exceptions are distinct abilities. In the proposed model, all effects derive from the same four primitives under the same binary operators. 

**Streaming.** In Unison, streaming is a separate `Stream` ability. In the proposed model, a stream is a computation that invokes its continuation multiple times; there is no separate type or operator set.

Unison represents the most sophisticated prior attempt at transparent distribution in a functional language. The key distinction is that Transient achieves uniform composability across all derived effects under a single algebra, while Unison achieves transparent distribution with more developed tooling infrastructure but a more fragmented effect model.

### 7.11 MapReduce and Distributed Data Processing

MapReduce (Dean and Ghemawat, 2004) and its descendants (Apache Spark, Flink, and related systems) provide a programming model for distributed computation over large datasets. These systems achieve high scalability for batch data processing but are architecturally separate from general-purpose computation.

The Transient reference implementation includes a `MapReduce` module that defines distributed datasets (collections partitioned across all connected nodes) and distributed `map` and `reduce` operations with the same semantics as Spark [DG04]. For example:

```haskell
-- (.) is function composition; $ is function application
-- equivalent to: getText words targetText |> mapKeyB(w -> (w,1)) |> reduce(+)
reduce (+) . mapKeyB (\w -> (w, 1)) $ getText words targetText
```

The key difference is structural: a MapReduce computation in Transient is a first-class term in the algebra, composable with `<|>`, `<*>`, and `>>=` alongside web requests, reactive streams, and transactional workflows. It is not a separate program launched against a cluster but an expression in the same computation as everything else. The distributed dataset operations are library functions derived from the same primitives as all other distributed effects in the model.

### 7.12 Summary

Each of the systems described in this section addresses one or more of the problem dimensions that Transient targets. Reactive Extensions provides rich streaming composition. The actor model and Cloud Haskell address distribution and parallelism. Algebraic effect systems provide composable effects with static verification. Saga orchestrators handle distributed transaction compensation. Async/await structures concurrent code in direct style. Unison addresses distribution through content-addressed code.

The difference is not that these systems lack the capabilities they are credited with; many are mature, well-engineered, and highly capable within their domains. The difference is structural: in each system, the capabilities that exist are provided by distinct mechanisms that do not compose with each other under a common set of operators. Akka Streams composes with Akka actors, but not with algebraic effects or with Saga compensation under the same operators. Reactive Extensions has transactional operators in some implementations, but they do not compose with distribution. The actor model's supervision trees provide a form of structural backtracking, but not one that composes with streaming or transactions. In Transient, all capabilities participate in the same algebra.

---

## 8. Conclusions

We have presented a unified computational model in which four foundational effects are sufficient to derive the full range of mechanisms that conventional software systems implement as incompatible primitives.

The central contribution is not any individual derived effect or engineering solution, but the demonstration that they share a common algebraic structure. All derived effects are instances of the same pattern: continuations stored in a TypeMap, invoked by early termination, composed under imperative sequencing and algebraic formula operators.

This unification has practical consequences that go beyond elegance. The problems it addresses (the callback problem, non-compositional concurrency, saga orchestration, session state management, and configuration complexity) are among the most persistent sources of accidental complexity in software engineering (see Appendix D for the full survey). Each has resisted solution in isolation because each is a symptom of the same underlying cause: insufficient unification. Treating them as instances of a single structure addresses them simultaneously, not through dedicated solutions, but because the accidental complexity of coordinating between incompatible abstractions is eliminated.

The essential complexity of each effect remains: the programmer still decides what to compensate, when to recover, and how to structure reactive flows. What disappears is the overhead of managing incompatible frameworks and implicit contracts between layers: what Brooks [Bro86] called accidental complexity. **This is replaced by the algebraic laws of the model**, a different kind of complexity, but one that is essential rather than accidental: irreducible, expressed in first-principle terms, and learned once rather than relearned per framework.

A key technical insight is that simple undelimited continuations are sufficient. Early termination acts as an implicit delimiter, eliminating the need for explicit reset or prompt operators and simplifying the primitive set.

A second insight concerns the result log. It is not merely one of the four foundational effects but the universal protocol of the model: the single representation through which otherwise incompatible systems communicate. The same log carries execution state across time and across nodes, across machines of different architectures, between web client and server, and between the stored form of a computation and its execution. Web service, distributed call, persistent workflow, and configuration session are not distinct mechanisms but the same protocol applied along different axes. This is what reduces a wide range of integration problems to a single representation of what a computation has produced.

The implementation, Transient, demonstrates the model concretely: a distributed, reactive, transactional web application with backtracking and fault tolerance. That program, which in conventional systems spans multiple incompatible frameworks, is expressed as a single sequential computation. The problems surveyed in Appendix D are not addressed individually but emerge as uniform instances of the underlying algebraic structure, reducing the cognitive load of coordinating disparate frameworks without eliminating the essential complexity of each domain problem.

A further practical consequence of uniform effect composability is that it brings programming closer to the level of requirements. Because any combination of effects is a first-class expression under the same binary operators, domain-specific languages that directly capture the requirements of a problem domain can be constructed as libraries within the algebra. 

Brooks distinguished between essential complexity (inherent to the problem being solved) and accidental complexity (introduced by tools, frameworks, and mismatched abstractions). He argued that essential complexity cannot be eliminated, only managed. This paper addresses accidental complexity: the fragmentation of execution models that forces programmers to manage the boundaries between effects manually. By eliminating those boundaries, it removes the accidental complexity that obscures the essential complexity of the domain.

Essential complexity remains, but it becomes more directly accessible. In algebraic composition, essential complexity can be not only encapsulated but composed: the interactions between components are governed by algebraic laws rather than ad hoc contracts. A driver need not understand the engine or the suspension; the design ensures they compose correctly. In this model, interactions between effects are guaranteed by the algebra rather than negotiated by the programmer, and domain requirements are expressed directly as operator compositions without a separate coordination layer.

**A note on AI-assisted code generation.** Large language models are increasingly used to generate code, and they are effective at generating the boilerplate that fragmented frameworks require: callbacks, saga orchestrators, RPC handlers, configuration files. They reduce the cost of writing fragmented code but do not eliminate the fragmentation itself. The generated code is still distributed across multiple incompatible abstractions and remains difficult to audit for the same reason that hand-written code is: the logic is spread across frameworks that do not compose.

A compositional model changes the nature of AI-assisted code generation in two ways. First, the code a language model generates under algebraic composition is structurally verifiable; an incorrect composition produces a type error rather than a silent runtime failure. Second, the logic of any computation, however complex, is a single expression, making it auditable in one place rather than across multiple files and frameworks. As language models become more capable of generating correct compositional programs, the algebraic structure provides a mechanical correctness criterion that neither the programmer nor the model needs to enforce manually.

### Limitations

Several limitations of the current model and implementation merit explicit acknowledgement.

**TypeMap and static verification.** The compile-time safety of TypeMap access is discussed in Section 4.2. In brief: the idiomatic access pattern `tryState <|> return defaultValue` (or `getState` for types with a `Def` instance) provides the same compile-time guarantees as any typed algebraic value; there is no runtime lookup failure. The `tltransient` layer provides additional static enforcement for cases where stronger effect-level guarantees are needed.

**Log-based checkpoint recovery overhead.** Reconstructing execution state is a cost inherent to any system that transfers execution context: RPC pays it in parameters, web sessions in store reads, and workflows in database checkpoints. The log makes this cost transparent and amortizes it: stable context is not retransmitted on subsequent calls (Section 5.15).

That said, there are scenarios where the log mechanism introduces overhead that a more targeted approach would not: computations with many short-lived continuations and no stable context, or high-frequency calls where even the delta is larger than a minimal RPC payload.

For elements that correspond to functionality not available on the destination node (a browser-side widget on a server node, a database operation on a browser node), re-execution can be skipped regardless of whether the element is serializable or not. A simple serializable flag set before the call is sufficient. For example, the `onBrowser` combinator used by browser-side widgets runs a computation only when the current node is a browser instance:

```haskell
onBrowser :: Cloud a -> Cloud a
onBrowser x = do
    r <- local $ return isBrowserInstance
    if r then x else empty
```

The flag `isBrowserInstance` is serializable and travels with the log. The remote node reads it and skips or executes accordingly. The programmer controls exactly what re-executes and where, with no unpredictable overhead. Environments with strict latency requirements should profile their specific workloads, but the mechanism is not inherently expensive.

**Adoption and ecosystem.** The reference implementation demonstrates that the approach is correct and that the derived effects are expressible as ordinary library functions under the model. It is not a production framework; it is a proof of concept whose purpose is to validate the theoretical claims of this paper. The ideas presented here are independent of the Haskell implementation, and the formal treatment is intended to facilitate reimplementation in more accessible languages.

Transient is not a completed system but one under continuous refinement. Core primitives such as `abduce` and `job` were established as fundamental only recently, after a process of consolidation that subsumed many earlier alternatives and experiments. Each step validates or refines the model. Cross-session state recovery and `persistentCollect` (which enables long-running workflows that survive multiple restarts) are solid recent additions that, to the authors' knowledge, have not been attempted in comparable systems. Priority has been given to consolidating a coherent and correct model over promoting a half-finished solution. The limited adoption reflects this choice, not a lack of practical applicability.

**Debugging and traceability.** The result log provides more diagnostic information than a conventional stack trace: at the point of any error, the log contains the full sequence of domain values produced up to that point, together with all variables in scope, making the execution state at failure directly inspectable. There is no need to reproduce the error; the log captures what happened at the point where it happened. Any value can be inserted into the log at any point with a single line:

```haskell
logMsg message = local $ return message
```

This stores the message in the execution sequence at that point, creating an auditable trace without any additional infrastructure.

Non-deterministic race conditions are possible only when the programmer explicitly uses `setRState` to create shared mutable state between threads. The model does not introduce shared mutable state by default, so the points of potential conflict are explicit, controlled, and limited to the few places where the programmer has opted into sharing. If a race condition does occur between two branches, the logs of both branches are available and their respective values at the point of conflict can be compared directly. Programming with few building blocks and no opaque loops reduces the surface of possible failure modes; there are few moving parts, and the ones that exist are known.

**Formal verification.** The algebraic laws in Appendix A are stated and argued for observationally, but not formally proved. A denotational semantics and machine-checked proofs would strengthen the theoretical contribution considerably.

**Learning curve and incremental adoption.** The algebraic model requires learning a different way of thinking about effects, unfamiliar to most practitioners. This is a genuine adoption barrier, mitigated by three factors: the API surface is small (four primitives, two operators); predefined patterns for common workflows can be used without understanding the algebra fully; and language models can assist in translating conventional code into the algebraic style.

Adoption is not all-or-nothing. The model can be introduced in any part of a codebase without affecting the rest. `react` wraps any callback-based API into a composable primitive. `waitEvents` wraps any blocking or polling source. EVars bridge any push-based system. Existing frameworks are not replaced; they are wrapped in thin adapters that expose composable interfaces, and the algebra composes the adapters. A single component, a single event source, or a single service boundary can participate in the algebra while the rest of the system remains unchanged.

### Future Work

**Compositional operating system primitives.** Implementing the foundational effects at the OS level would yield a system interface composable by construction: `select` would become a reactive primitive rather than a blocking call managed by event loops, and reasoning about system errors would reduce to a small number of building blocks.

A practical path towards this is a composable integration layer over existing operating systems, exposing their services through the algebraic surface described in this paper. Concretely, such a layer could provide:

- A reactive shell extending bash syntax with the compositional effects described here
- Harnesses wrapping existing Unix commands to participate in reactive pipelines
- Composable shell scripts defining entire process systems — installation, lifecycle, restart, inter-process communication — without separate configuration files or management utilities

The backtracking effects would handle failure and recovery; store-and-forward would handle persistence and restart; streaming would handle continuous data flow.

The pipe-based composition of Unix shells, designed in the 1970s, still surpasses the composability of most subsequent systems and frameworks. This is an unfortunate indication of how little progress has been made in that dimension since it was made insufficient by new computing problems (the mouse, sockets, the web, and distributed systems), and a further motivation for the approach proposed here.

**Compositional heterogeneous data access** — the operators provide a generalised relational algebra: `<*>` as join, `<|>` as union, `>>=` as dependent selection, `collect` as aggregation. Since these compose uniformly with distribution and streaming, a query can span a database, a REST API, a sensor stream, and a local file under the same operators, without adapters or ETL. The algebraic foundation is present in the model; concrete implementations remain future work.

Several directions remain open:

**Formal verification of derived effects** — The algebraic laws of the primitives are established. A formal proof that each derived effect preserves these laws under composition would strengthen the theoretical foundation.

**Type-level effect tracking** — A static type-level layer, `tltransient`, has been developed as described in Section 4.5. Extending its coverage to all derived effects and integrating it fully into the Transient stack remains ongoing work.

**Performance characterization** — Three interchangeable implementations of the continuation mechanism (`Engine.hs`) allow direct performance comparison without changing application code. TypeMap lookups can be replaced by direct offset access when the active effect set is statically known — the same technique V8 uses with hidden classes — without changes to the programming model.

**Additional examples and applications** — The examples in Appendix C demonstrate the core mechanisms. A broader library of derived operators and application patterns would lower the barrier to adoption and demonstrate the model's coverage of real-world engineering problems.

**Formal comparison with Pi-calculus** — The model's treatment of distribution and parallelism has structural similarities to process calculi. A formal embedding of the model into Pi-calculus or a related formalism would situate the contribution precisely within the theoretical landscape of concurrent computation.

**Content-addressed distributed computation** — analogous to content-addressed data, a computation can be identified by the pair `(hash(executable), hash(log))`: the first identifies what runs, the second how far it has run, with all accumulated state. Any node with access to the executable can reproduce that exact execution point. `teleport` would target a content hash rather than an IP address, and the runtime would find or create a matching node — addressing computations by what they execute rather than where they run.

The log chain is naturally incremental: `hash(log_n) = hash(hash(log_{n-1}), delta_n)`, so only the delta from the last known state is transmitted — in steady-state interactions, the same data an RPC call would send as parameters, but with full execution context continuity. This structure, analogous to a Merkle tree of execution states, generalizes both Unison's content-addressed code and Transient's log-based distribution into a model of computation as addressable, reproducible, and location-independent.

**Portability to C++ and other languages** — The result log is the key to portability. Its primary role is not persistence or distribution but stack reproduction: log-guided checkpoint recovery reconstructs the execution state at any point without requiring native continuation support. Serialization and deserialization only appear when the log crosses a boundary — network, disk, or process. When used internally within a single process, the log is a sequence of values in memory used to reproduce the stack. Koppel et al. [KSS18] demonstrate empirically that the overhead of checkpoint recovery is manageable and predictable rather than prohibitive.

This means that a correct implementation of the model requires only the ability to store values in a list and recover from checkpoints — a capability available in most programming languages. No native continuations, no fibers, no `ucontext`, no runtime support beyond basic memory management is required for a correct implementation. Native continuation support improves performance but is not required for correctness.

The two remaining portability requirements are early termination and an implicit pure TypeMap. Early termination is straightforward in every language — a special exception or an `Option`/`Result` type. Most modern languages provide implicit heterogeneous context propagation as a native mechanism, making the TypeMap as invisible to the programmer as it is in Haskell:

- **Kotlin** — `CoroutineContext` is an immutable heterogeneous map that travels implicitly with every coroutine. It is the natural TypeMap for a Kotlin implementation.
- **Java 21+** — `ScopedValue` provides immutable scoped context designed exactly for this purpose.
- **Python 3.7+** — `contextvars.ContextVar` propagates implicitly and is copied automatically when a new task is created.
- **C# / .NET** — `AsyncLocal<T>` propagates implicitly through async continuations.

In these languages, a Transient implementation would look almost identical to the Haskell version from the programmer's perspective — the TypeMap is invisible and flows automatically. The explicit two-field structure `{value, state}` is reserved as a fallback for languages without implicit context infrastructure — C, C++, Go, or embedded languages — where the context must be threaded manually or via a source-to-source transpiler.

The isolation guarantee — each branch or iteration receives the same snapshot of the state at the point where it was created — is what makes `for`, `<|>`, and `abduce` algebraically uniform. Shared mutable state can be introduced explicitly via `setRState` before a fork when needed.

Once implemented in C++, the model becomes available as a native library callable from virtually any language via FFI, WebAssembly, JNI, or P/Invoke. The reference implementation in Haskell and the formal specification in this paper provide a sufficient basis for reimplementation: the four primitives, their algebraic laws, and the derived effects are described precisely enough to make any reimplementation verifiable against the specification.

## References

**[Bro86]** Brooks, F. P. (1986). No Silver Bullet: Essence and Accidents of Software Engineering. *IEEE Computer*, 20(4), 10–19.

**[BP12]** Bauer, A., & Pretnar, M. (2012). Programming with algebraic effects and handlers. *Journal of Logical and Algebraic Methods in Programming*, 80(1), 74–113.

**[Ell97]** Elliott, C., & Hudak, P. (1997). Functional reactive animation. *ACM SIGPLAN Notices*, 32(8), 263–273.

**[HCN02]** Hudak, P., Courtney, A., Nilsson, H., & Peterson, J. (2002). Arrows, robots, and functional reactive programming. *Lecture Notes in Computer Science*, 2638, 159–187.

**[Tri15]** Trinkle, R. (2015). Reflex: Practical functional reactive programming. *New York Haskell User's Group*. https://github.com/reflex-frp/reflex

**[LOP05]** Loogen, R., Ortega-Mallén, Y., & Peña-Marí, R. (2005). Parallel functional programming in Eden. *Journal of Functional Programming*, 15(3), 431–475.

**[Fel88]** Felleisen, M. (1988). The theory and practice of first-class prompts. *Proceedings of POPL*, 180–190.

**[KSS18]** Koppel, J., Scherer, G., & Solar-Lezama, A. (2018). Capturing the Future by Replaying the Past. *Proceedings of ICFP*. arXiv:1710.10385.

**[EBH11]** Epstein, J., Black, A. P., & Peyton Jones, S. (2011). Towards Haskell in the Cloud. *Proceedings of Haskell Symposium*, 118–129.

**[Lei17]** Leijen, D. (2017). Type Directed Compilation of Row-typed Algebraic Effects. *Proceedings of POPL*. https://koka-lang.github.io

**[Lin17]** Lindley, S., McBride, C., & McLaughlin, C. (2017). Do Be Do Be Do. *Proceedings of POPL*.

**[Bra20]** Brachthäuser, J. I., Schuster, P., & Ostermann, K. (2020). Effects as Capabilities. *Proceedings of OOPSLA*.

**[GC14]** Gómez Corona, A. (2014). MFlow: Stateful Navigation for Haskell Web Applications. https://hackage.haskell.org/package/MFlow

**[GCA14]** Gómez Corona, A. (2014). Transient: Composable, Distributed, Reactive Programming in Haskell. https://github.com/transient-haskell/transient-stack

**[DG04]** Dean, J., & Ghemawat, S. (2004). MapReduce: Simplified Data Processing on Large Clusters. *Proceedings of OSDI*, 137–150.

**[PP02]** Plotkin, G., & Power, J. (2002). Notions of Computation Determine Monads. *Proceedings of FoSSaCS*, 342–356.

**[Hoa78]** Hoare, C. A. R. (1978). Communicating Sequential Processes. *Communications of the ACM*, 21(8), 666–677.

**[Mil92]** Milner, R. (1992). The Polyadic Pi-Calculus: A Tutorial. *Logic and Algebra of Specification*, NATO ASI Series.

**[Hew73]** Hewitt, C., Bishop, P., & Steiger, R. (1973). A Universal Modular ACTOR Formalism for Artificial Intelligence. *Proceedings of IJCAI*, 235–245.

**[GS87]** Garcia-Molina, H., & Salem, K. (1987). Sagas. *Proceedings of ACM SIGMOD*, 249–259.

**[MS97]** Mira, A. J., & Soni, D. (1997). ObjectSpace Voyager Core Technology Technical Overview. *ObjectSpace Inc.* https://dl.acm.org/doi/10.1145/263698.263728

**[Rx]** Microsoft. (2010). Reactive Extensions (Rx). https://reactivex.io

---

## Appendix A: Algebraic Laws


**Why this matters for developers.** The algebraic laws in this section are what guarantee that compositions of effects behave predictably. Consider a reactive formula `speed = distance / time` where `distance` and `time` are sensor streams — potentially on remote nodes. Distributivity (`<*>` over `<|>`, Appendix A.4) means that applying a formula to a stream of values is equivalent to a stream of the formula applied to each value. The programmer writes the formula once; the law guarantees the result is the same regardless of whether the inputs are local values, remote streams, or event callbacks — without explicit subscription logic and without knowing how the terms are implemented.

Similarly, the monad laws guarantee that `a >>= b >>= c` is the same sequential computation regardless of how it is grouped — essential for checkpoint recovery to work correctly. The alternative laws guarantee that `empty <|> a` is `a` — that a failed branch truly contributes nothing and the alternative runs cleanly.

The Transient computation model is required to satisfy the standard laws of three operator classes: sequential composition (`>>=`), applicative combination (`<*>`), and alternative (`<|>`). We discuss each in turn, distinguishing between the primitive operations, for which the laws hold strictly, and derived effects, for which the laws hold observationally — that is, no program expressible within the algebra can distinguish the two sides. These laws are stated and argued informally throughout this appendix; we conjecture that they hold as stated, but mechanized proofs (e.g. in Coq or Agda) are ongoing work and not yet available.

### A.1 Monad Laws

*Notation:* `return x` wraps a pure value into the computation type (equivalent to `pure x` or `Task.FromResult(x)`); `\ x -> expr` is an anonymous function (equivalent to `x => expr` in JavaScript or `lambda x: expr` in Python); `f . g` is function composition (`g` applied first, then `f`).

```haskell
return a >>= f   ≡   f a                        -- left identity
m >>= return     ≡   m                           -- right identity
(m >>= f) >>= g  ≡   m >>= (\x -> f x >>= g)   -- associativity
```

`return` is pure and produces no effects. Left and right identity therefore hold strictly: `return` contributes nothing observable to either side.

Associativity of `>>=` holds strictly for the primitive operations. For derived effects, it holds observationally: the result produced is the same on both sides, though internal execution details such as thread scheduling or log ordering may differ in ways no program within the algebra can observe.

### A.2 Applicative Laws

```haskell
return f <*> return x            ≡   return (f x)              -- homomorphism
return id <*> v                  ≡   v                          -- identity
return (.) <*> u <*> v <*> w    ≡   u <*> (v <*> w)           -- composition
u <*> return y                   ≡   return ($ y) <*> u         -- interchange: pure values can move across <*>
```

These laws hold strictly for the primitive operations, since `pure` is equivalent to `return` and is effect-free. For derived effects, they hold observationally under the same conditions as the sequencing laws.

### A.3 Alternative Laws

```haskell
empty <|> m          ≡   m                      -- left identity
m <|> empty          ≡   m                      -- right identity
(p <|> q) <|> r      ≡   p <|> (q <|> r)       -- associativity
```

`empty` is early termination, which produces no value and no effect. Left and right identity therefore hold strictly.

Associativity of `<|>` holds strictly for the primitive operations. In the presence of `abduce`, where `<|>` acts as a fork operator, both sides launch the same set of parallel branches with the same initial data — the associativity of the branching structure is preserved, though thread scheduling order is non-deterministic and not considered observable within the algebra.

### A.4 Distributivity of `<*>` over `<|>` and the role of `empty`

The semiring laws relating `<*>` and `<|>` (stated here over `<*>` directly for readability; the precise formulation, in which the multiplication is the lifted operator `(op) <$> _ <*> _` rather than `<*>` itself, is given in Appendix A.7):

```
empty <|> a      =  a                            -- additive identity (left)
a <|> empty      =  a                            -- additive identity (right)
(a <|> b) <|> c  =  a <|> (b <|> c)             -- associativity of <|>
a <*> (b <|> c)  =  (a <*> b) <|> (a <*> c)     -- left distributivity
(b <|> c) <*> a  =  (b <*> a) <|> (c <*> a)     -- right distributivity
empty <*> a      =  empty  -- -- series mode: a not launched; parallel mode: both run but result is empty
a <*> empty      =  empty  -- -- series mode: empty not launched; parallel mode: both run but result is empty
return id <*> v  =  v                            -- applicative identity
```

These hold because branches are isolated by construction — the TypeMap is pure, so each branch retains its own version. This differs from `MonadPlus` over `IO`, where `<|>` may sequentialize effects within shared mutable context. Full treatment in Appendix A.

### A.5 Preservation Under Composition

A stronger claim holds: **the laws are preserved under composition of derived effects**. That is, a program built by composing any number of derived effects from Section 4 satisfies the same laws as the primitives from which it is built, observationally.

This follows from the structure of the derivations: every derived effect is expressed as a combination of the four primitives under the standard operators. No derived effect introduces new control flow outside the algebra. The TypeMap is the only shared state, and its operations are locally scoped to each computation. EVars introduce explicit shared references, but their read and write operations are themselves statements subject to the same laws.

The exception to strict equality — and the boundary of the observational claim — is any derived effect that introduces non-determinism in thread scheduling or network ordering. In those cases the laws hold up to the equivalence relation induced by the observable outputs of the computation, as is standard in concurrent process algebras.

Implementors of new derived effects are responsible for verifying that their effects preserve these laws. The primitives guarantee preservation for effects derived from them alone.

### A.6 Side Effects and Execution Order

The interaction between algebraic laws and explicit side effects requires careful statement, particularly regarding execution order. In `a <*> b`, if `a` and `b` contain side effects, the model does not guarantee which executes first when run in parallel.

Two points clarify the model's guarantees:

**Commutativity is not claimed for effectful computations.** The laws established in this section — associativity, identity, distributivity — do not include commutativity for side-effecting terms. Formulas containing impure operations are not expected to commute, and the model makes no such promise.

**Distinct operators serve distinct ordering requirements.** `<*>` and `<|>` are designed for parallel, unordered, or structurally independent composition. When a strict, deterministic order of side effects is required, the programmer uses `>>=`, which guarantees ordered execution in all cases:

```haskell
-- If a must complete before b and c:
do
    resultA <- a                     -- >>= guarantees a completes first
    resultBC <- f resultA <*> g resultA  -- b and c may run concurrently
    use resultBC
```

The model does not reorder, purify, or hide IO operations. Rather, it eliminates the accidental ordering violations caused by hidden framework mechanisms — such as implicit thread-locals leaking across callbacks in conventional event loops. Any remaining ordering requirements are explicit and managed with `>>=`, which is strictly ordered in all cases.

---


### A.7 Distributivity and Semiring Structure (Detail)


An important set of laws relates the applicative and alternative operators, analogous to the arithmetic laws of multiplication and addition. These laws have direct engineering consequences for distributed execution (Section 5.15) and reactive streaming (Section 5.5): they are what guarantee that algebraic formulas behave predictably regardless of whether their terms are local, remote, or streaming.

**Distributivity** — multiplication distributes over addition:
```haskell
a <*> (b <|> c)  ≡  (a <*> b) <|> (a <*> c)
```

**`empty` as additive identity** — zero is the identity of addition:
```haskell
empty <|> a  ≡  a
a <|> empty  ≡  a
```

**`empty` as multiplicative absorbing element** — the result of combining with `empty` is Nothing, regardless of the other operand:
```haskell
empty <*> a  ≡  empty    -- a is not evaluated; strict short-circuit
a <*> empty  =  empty    -- -- series mode: empty not launched; parallel mode: both run but result is empty
```

`<*>` has two execution modes, controlled by the programmer via `threads`. In series mode — used when effect order matters, as in parsers — the first term determines whether the second is launched: if the first is `empty`, the second is never evaluated. In parallel mode — used for streaming — both terms run concurrently; however, if the first term is `empty` in all its executions, the result is still `empty`. The law holds in both modes: the produced result is the same regardless of which mode is in effect.

Together, these three laws define a **semiring** structure — the same algebraic structure that underlies ordinary arithmetic. This is significant: it means that algebraic formulas over computations obey the same structural laws as arithmetic formulas, which is what makes the reactive propagation semantics of Section 5.5 work correctly and predictably.

The distributivity law holds because `a` executes exactly once per branch, each with its own isolated context. `setRState`/`getRState` provide explicit shared references when sharing is intentional.

This differs from `MonadPlus` over `IO`, where `<|>` may sequentialize and duplicate effects within a shared context — making distributivity fail observationally because `a`'s effects leak between branches. Here, isolation at the primitive level is what makes the law hold.

The absorption laws hold strictly: if any term of an applicative combination yields no result, the result is Nothing — analogous to how multiplying by zero always gives zero regardless of the other operand. This explains, among other things, why `collect` over a stream that terminates produces a finite list: when the stream signals `empty`, the combination absorbs it.

The semiring structure has a deeper implication. It justifies the use of `<*>` and `<|>` as the foundation for lifting any binary operator — arithmetic, relational, string, or domain-specific — from operations over pure values to operations over computations of arbitrary complexity. Because the semiring laws are preserved, a formula `a + b * c` over computations obeys the same structural laws as the same formula over integers: applying an operation over a stream of alternatives produces a stream of results with the operation applied to each. The terms may execute in different threads, on different machines, or be driven by different event models — the runtime executes the formula as written, and the laws guarantee the result is equivalent to any algebraically equal form. This is what makes the reactive propagation semantics of Section 5.5 and the distributed formula composition of Section 5.15 work correctly for expressions of arbitrary complexity.

**Right distributivity.** The dual law holds by the same reasoning as the left:

```
(b <|> c) <*> a = (b <*> a) <|> (c <*> a)
```

The runtime executes whichever form the programmer wrote; the law states that both forms produce identical results. Right distributivity does not follow automatically from the left, since `<*>` is not commutative for effectful terms (Appendix A.6); it holds independently because the alternative on the left of `<*>` resolves branch by branch, and `a` combines with whichever branch produces a value, exactly as the right-hand form expresses. Both distributivity laws together are what complete the semiring relationship between `<*>` and `<|>`.

**Multiplicative identity.** The applicative identity law holds:

```
return id <*> v = v
```

so `return id` is the left identity for application. There is no separate right-identity law of the form `v <*> return id = v`: in `<*>` the left operand occupies the function position and the right operand the argument position, so the two sides are not interchangeable and no simple right identity exists. The regularity of pure values in the right position is instead captured by the interchange law (Appendix A.2). For each lifted binary operator, the multiplicative identity of the resulting semiring is the identity of its base operator wrapped in `return`: `return 0` for lifted `+`, `return 1` for lifted `*`, `return mempty` for lifted `<>`. The model does not fix a single universal multiplicative identity; rather, lifting a base algebra carries that algebra's identity into the computation level — and if the base identity is two-sided, the lifted one is too, since lifting preserves the properties of the base operator. This is what allows any algebra with an identity — arithmetic, monoidal, or domain-specific — to be lifted while preserving its neutral element.

**A note on what carries the semiring structure.** Stated with full algebraic precision, `<*>` and `<|>` do not *themselves* form a semiring. A semiring requires two *internal* binary operations on a single carrier — functions of type `S × S → S`. The addition `<|>` is internal: it has type `m a → m a → m a` and is closed over `m a`. But `<*>` in its general form is heterogeneous, `m (a -> b) → m a → m b`, with three potentially distinct types; it is not a binary operation on a single carrier and therefore not, by itself, the multiplication of a semiring. What *is* internal — and what actually carries the multiplicative structure — is the lifted form of any base operator. For a binary operator `op :: a -> a -> a` over pure values, define its lift:

```haskell
a `opl` b = (op) <$> a <*> b
```

`opl` has type `m a → m a → m a`: the lifting closes the types into a homogeneous binary operation on `m a`. The lift transports the algebra of `op` to the computation level: if `op` is associative, so is `opl`; if `op` has identity `e`, then `return e` is the identity of `opl`; if `(op, e)` forms a monoid, group, or the multiplicative part of a semiring, the lifted operator preserves that structure. These properties hold over the produced values; properties concerning the order or multiplicity of effects hold only for pure or independent terms, under the discipline of Appendix A.6.

The semiring is therefore properly stated over the lifted operator: for any suitable `op`, the pair `(<|>, opl)` forms a semiring on `m a` — `<|>` as addition with `empty` as zero, `opl` as multiplication with `return e` as one, and distributivity of `opl` over `<|>` inherited from the laws of `<*>` and `<|>`. `<*>` and `<|>` are the two operators the model adds over sequencing; the semiring is the structure they *induce* on every lifted algebra, with `<*>` serving as the lifting mechanism, rather than a structure of `<*>` taken in isolation. Where this paper speaks of "`<*>` and `<|>` forming a semiring", this induced structure over `opl` is what is meant.

This generalises beyond arithmetic. The monoidal concatenation operator `<>` is lifted in the same way. A monoid is simply any type with a binary operation that combines two values into one of the same type — string concatenation, list append, numeric sum — plus an identity element that leaves any value unchanged. For strings, `<>` is concatenation and the identity is the empty string; for lists, it is append and the empty list; for numbers under addition, it is `+` and zero. Lifting `<>` to computations:

```haskell
ma <> mb = (<>) <$> ma <*> mb
```

And in general, any binary operator `⊕` over pure values can be lifted to operate over effectful computations:

```haskell
ma ⊕ mb = (⊕) <$> ma <*> mb
```

This lifted operator inherits the algebraic properties of `⊕`: if `⊕` is associative, commutative, has an identity, or forms a monoid, group, ring, or any other algebraic structure, the lifted operator preserves those properties. This means that any algebra defined for a domain in a pure, effect-free context — a graph algebra, a temporal logic, a relational algebra, a domain-specific type algebra — can be lifted to handle any computational effect by expressing it in terms of `<*>` and `<|>`. The theory of the domain is preserved; the execution model is added without changing the domain algebra.

### Concurrency, Non-Determinism, and the Limits of Equational Reasoning

A critical question arises when combining `<*>` and `<|>` with unbounded IO effects in a multithreaded environment: if `a` and `b` both perform side effects and `<*>` executes them in parallel (via `abduce`), the execution order is non-deterministic. Does this violate the algebraic laws?

The answer requires distinguishing structural equivalence from observational equivalence in the presence of concurrency.

**1. Commutativity is not claimed for effectful terms.** The algebraic laws in Appendix A hold strictly for compositional structure and the pure values produced. They do not claim that `a <*> b ≡ b <*> a` when `a` and `b` contain non-commutative IO effects (e.g., writing to the same file). Non-deterministic interleaving of thread scheduling is essential complexity inherent to concurrent programming — not accidental complexity introduced by the model.

**2. The programmer chooses the right operator.** The model provides distinct operators for distinct semantic requirements. `<*>` and `<|>` are designed for parallel, independent, or structurally disjoint composition — appropriate when effects are commutative or isolated (reading from independent sensors, writing to separate logs). `>>=` is the designated tool for strict, deterministic ordering: if `b` depends on the side effects of `a` completing first, the programmer sequences them with `>>=`. Using `<*>` to enforce temporal ordering of dependent IO effects is a programmer error, analogous to a race condition in any concurrent language. The model does not prevent this error, but it does not cause it either.

**3. Bounded non-determinism via structural isolation.** While the order of IO effects in parallel branches is non-deterministic, the model guarantees that the context in which they execute is strictly isolated. Because the TypeMap is pure, a side effect in branch `a` cannot silently mutate the implicit state of branch `b`. This is a crucial advantage over conventional approaches — `MonadPlus` over `IO`, callback-based event loops — where parallel or alternative branches often share implicit execution contexts (thread-locals, global state), leading to hidden state leakage that breaks algebraic reasoning entirely. In Transient, non-determinism is bounded and predictable: branches may interleave their IO arbitrarily, but they do so in isolated environments.

**4. A precise statement of what the model does and does not guarantee.** A critical limitation must be stated explicitly. If `a` and `b` contain non-commutative external side effects — mutating a shared database, writing to the same file, or using `setRState` — the execution order under `<*>` or `<|>` is non-deterministic due to thread scheduling. Consequently, the final state and produced values can vary depending on which term executes first. The model does not virtualize the external environment or resolve race conditions on external resources.

The distinction is precise:

- **Guaranteed:** The TypeMap is pure — branches are isolated by construction. A computation in branch `a` cannot silently mutate the implicit context of branch `b`, preventing the state leakage common in conventional frameworks (hidden thread-locals, shared event loop context).
- **Not guaranteed:** If `a` mutates an external resource that `b` subsequently reads, a race condition exists. The algebraic laws do not hold for terms that are not independent.

The programmer's contract is clear: `<*>` and `<|>` are for parallel, independent, or structurally disjoint composition. If a computation requires deterministic ordering because one term depends on the external mutations of another, the programmer uses `>>=`. Any remaining non-determinism in the final state is strictly the result of explicit, programmer-introduced external mutations — localised, auditable, and subject to the same discipline required in any concurrent programming language.


## Appendix B: Derived Effects in Detail

This appendix provides detailed treatment of derived effects summarised in Section 5. The engineering problems addressed and the derivations from the four foundational effects are the same — this material is separated to keep the main body focused on the core argument.

### B.1 Compositional Iteration

**Problem addressed:** Loops in conventional systems are opaque to composition. Two computations with internal loops cannot be combined with a binary operator — their individual values are not visible outside the loop body, making it impossible to merge, interleave, or otherwise compose their outputs without restructuring both computations.

**Derivation:** In the Transient model, a loop is not an internal control structure but a continuation that re-invokes itself after producing each value. The production point is therefore visible and composable from outside, making loops a special case of streaming.

For concurrent multi-producer iteration, `abduce` combined with `<|>` launches each producer in its own thread, merging their outputs into a single stream as described in Section 5.7. This enables composition of loops that run in parallel.

For sequential single-thread iteration, the operator `<||>` — defined as `a <||> b = threads 0 ((abduce >> a) <|> b)` (where `>>` sequences two actions, discarding the result of the first) — executes both terms within the same thread, preserving sequentiality while exposing their individual values to the rest of the algebra. A `for` loop is replaced by a stream under `<||>`, where each iteration produces a value that composes uniformly with any other term — including distributed computations, exception handlers, and transactional compensations — without restructuring the iteration logic.

This separates two properties that conventional systems conflate: concurrency and compositional value production are orthogonal. `abduce` + `<|>` gives concurrent composition. `<||>` gives sequential composition. Both produce streams composable under the same operators.

### B.2 Compositional N-to-N Communication

**Problem addressed:** N-to-N communication between arbitrary points of a computation in conventional systems requires explicit channel infrastructure — message queues, buses, or shared channels — with non-compositional listening loops that are opaque to the rest of the algebra. Subscribing to a channel forces a structural break in the computation.

**Derivation:** An EVar is a data structure containing a list of registered continuations:

```haskell
-- data declares a new type; EVar a holds a list of callbacks
-- each callback takes a value of type a and performs an IO action
data EVar a = EVar [a -> TransIO ()]
```

Reading from an EVar is expressed as `react` on that EVar — a statement that registers the current continuation in the EVar's list and produces values whenever the EVar is written to. Writing to an EVar invokes every continuation in its list with the written value.

Because reading is `react` and writing is an action, both are first-class statements in the algebra. Any number of producers can write to an EVar and any number of consumers can read from it, with the same structure as any other composition. There is no listening loop, only continuations registered in the EVar that are invoked on demand.

EVars are passed explicitly as values, like any other reference. Their scope is local to the node where they are created — they are not serializable and a write on one node does not automatically notify subscribers on other nodes. For distributed use, an EVar must be created on all relevant nodes explicitly using `onAll`, and writes must be directed to the appropriate node via `runAt`:

```haskell
do
    evar <- onAll newEVar
    runAt nodeX $ writeEVar evar something
```

Within a single node, EVars compose uniformly with all other effects — an EVar can be read and written within transactional contexts or parallel branches without additional primitives.

**Mailbox** — a variant that eliminates the need for an explicit shared variable. `putMailbox` and `getMailbox` operate on an implicit global channel indexed by the type of the data rather than by an EVar reference. When only one channel of a given type is needed, this removes the boilerplate of creating and passing an EVar between branches:

```haskell
-- No shared variable needed
do { abduce; getMailbox >>= print } <|> putMailbox 42
```

In practice, `putMailbox`/`getMailbox` is more useful than `react` for most cases: the syntax is simpler — `putMailbox value` from anywhere, no callback setter needed — and the delivery model is 1-to-N: all `getMailbox` subscribers of the same type receive the value simultaneously. `react` is reserved for the specific case of integrating external APIs that already have their own callback mechanism and cannot be changed.

**Unrestricted write access** — `writeEVar` and `putMailbox` do not need to be part of a continuation sequence. They can be called from anywhere in the program — a timer callback, a system event handler, a thread running independently, or any external code — and all registered subscribers are notified immediately. This makes EVars and mailboxes natural integration points between the compositional flow and the rest of the system.

### B.3 Compositional Input Sources

**Problem addressed:** External input sources — console stdin, web form fields, UI widgets, REST endpoints — are handled in conventional systems through dedicated, mutually incompatible APIs: readline loops, form parsers, widget event systems, HTTP routers. None of these compose with each other or with the rest of the computation without explicit adaptation layers.

**Derivation:** External input sources fall into two categories: push sources, where the external system calls our code when an event occurs, and pull sources, where our code calls the external system and waits for a response.

**Push sources** are handled by `react`, which provides the current continuation as a callback to the external system:

- **Console input** — `react` on stdin produces a stream of lines composable with any other term
- **Web form fields** — each field is a `react` term; a form with N fields is `<*>` over N `react` terms
- **UI widgets** — widget events are `react` terms composable with application logic under `>>=`

**Pull sources** are handled by `waitEvents`, which blocks on the source, launches the continuation in a new thread via `abduce`, and recurses for the next value. A simplified illustration of the semantics:

```haskell
-- Simplified illustration; actual implementation is non-blocking from the start
-- The recursive call <|> waitEvents p listens for the next value
waitEvents p = (do x <- p; abduce; return x) <|> waitEvents p
```

`waitEvents` is asynchronous: it returns no result in the current thread immediately, launching a background thread that executes `p`. Each time `p` returns a value, the continuation runs in a new thread. The current thread does not block — which is why `waitEvents` can appear in `<|>` without preventing the alternative from running.

- **REST endpoints** — follow a more specific pattern involving named continuations and the result log, described in Sections 5.13 and 5.16

Any binary operator constructible from `<*>`, `<|>`, and `<$>` applies uniformly across all input sources. The distinction between console application, web application, and distributed application is not structural — it is a choice of which input primitives appear in the composition.

### B.4 Compositional Blocking I/O

**Problem addressed:** Pull-based input sources — sockets, blocking reads, polling APIs, REST endpoints — block the calling thread until data arrives. In conventional systems this forces a listening loop that is opaque to the algebra. The blocked thread cannot participate in composition with other computations, and combining multiple blocking sources requires explicit thread management or async/await machinery that breaks direct style.

**Derivation:** Push-based sources are handled by `react` as described in Section 5.11 (Appendix B.3). Pull-based sources require a different pattern because control does not return until data arrives.

`waitEvents p` is an asynchronous primitive: it launches a background thread that blocks on `p`, and returns immediately in the current thread. Each time `p` returns a value, the continuation runs in a new thread. This is why `waitEvents` can appear in a `<|>` expression without preventing the alternative from running.

The result is a self-sustaining pool of listening threads. Each time a blocking call returns, it invokes its continuation in a new thread independently. The threads are parallel and disjoint — each processes its value without coordination with the others. If the results need to be combined, `collect` can gather N threads into a list, though this collapses the parallelism. Otherwise each thread continues independently with full access to the effect algebra.

**REST endpoints** follow this pattern at the socket level, but the routing mechanism is more precise. A single `waitEvents` listens on the HTTP socket and accepts all incoming requests. Each request contains two components: a continuation identifier (the URL path) and a log to execute (the request parameters or body). The server looks up the EVar associated with the referenced continuation and writes the log into it. The subscribers of that EVar — the continuations registered with `minput` (defined in Section 5.14) at that named entry point — receive the value and resume execution from that point, advancing through the log to reconstruct the stack state and continuing from there.

```haskell
-- A single listener on the HTTP socket
httpServer = waitEvents acceptRequest >>= dispatch

-- The dispatcher writes to the EVar of the referenced continuation
dispatch request = do
    let (contName, logData) = parseRequest request
    evar <- lookupContinuation contName
    writeEVar evar logData
```

This means there is no conventional router — the URL path is not matched against a table of handler functions but used as a key to locate a live continuation. The request is not dispatched to a handler; it resumes an already-running computation from the exact point it left off.

This completes the treatment of external input: push sources use `react`, pull sources use `waitEvents`. Both produce streams composable under the same binary operators.

### B.5 Batch and Interactive Computation

**Problem addressed:** Programs that mix interactive computation with long-running batch processes require separate infrastructure — job queues, checkpointing systems, progress dashboards, restart supervisors — that does not compose with the interactive flow. The boundary between interactive and batch is a structural break requiring explicit coordination between two separate systems.

**Derivation:** A `job` is a named point in the computation at which the result log is saved to durable storage as a segment. The computation continues normally after the `job` point. If the process is interrupted, `runJobs` reconstructs the full log by composing all saved segments in order and executing the composite log. The computation resumes from the last saved point with no awareness of the interruption — the composite log is identical to what a continuous execution would have produced.

The restart is automatic: `runJobs` is invoked at startup and resumes from the composed checkpoint log before continuing. No external restart supervisor is required. The user can examine the log segments at any time to verify progress or inspect the final result, but does not need to intervene in the normal case.

This uses exactly the same log mechanism as transparent distribution (Section 5.15), where the log travels between nodes. In jobs, the log travels between temporal executions rather than spatial nodes. The mechanism is the same; only the axis of distribution differs.

**Persistent collect** — the `job` module provides a variant of `collect` that is persistent across restarts. Where standard `collect` gathers N results within a single execution, persistent `collect` accumulates results across multiple executions and restarts, saving progress to durable storage at each `job` checkpoint. It terminates when either the required number of results has been collected or the specified time has elapsed — which may be days, weeks, or months.

This enables long-running workflows: a crowdfunding campaign that collects pledges until a target is reached or a deadline expires, surviving any number of server restarts; an auction that collects bids over days; a multi-party approval workflow that collects signatures over weeks. A complete crowdfunding example with automatic refund is given in Appendix C (example 10).

### B.6 Compositional User Interfaces

**Problem addressed:** UI frameworks such as React address reactivity through virtual DOM diffing: when an event occurs, the framework re-renders the component tree and computes the difference to determine what changed. The domain of each event is unbounded from the program's perspective — the framework must discover which elements are affected. Furthermore, reactive UI components do not compose algebraically with asynchronous operations, distributed calls, or other computational effects. Combining a UI component with a streaming data source or a distributed computation requires adaptation layers outside the component model.

**Derivation:** In Transient, a UI element is created by a computation. The event handler for that element is the continuation of the computation that created it. The domain of the event is therefore structurally bounded: the event affects exactly the elements that are downstream in the same computation. No diffing or change detection is required — the program knows statically what the event affects.

A widget is a computation that encapsulates presentation, event handling, and any other effects — including distributed calls, streaming data, transactions, and backtracking — as a single composable unit. Widgets compose under the same binary operators as any other computation:

```haskell
-- A form with two fields combined applicatively
-- (,) is the pair constructor: combines results into a (name, email) pair
form = (,) <$> textField "name" <*> textField "email"

-- A screen with alternative views
screen = dashboardWidget <|> settingsWidget

-- A widget that loads remote data
dataWidget = runAt dataNode fetchData >>= renderChart
```

A widget that encapsulates a complete distributed, reactive, transactional functionality is a library function. It can be composed with other widgets or with non-UI computations under the same operators, with no architectural distinction between a UI component and a distributed operation. The full effect algebra — including `tltransient` type-level effect tracking — applies to widgets as to any other computation.

The same model applies to console applications. A single thread listens to stdin and registers input strings as named commands, dispatching each to its corresponding handler within the flow. A console application with multiple commands is `<|>` over N handlers — the same structure as a web router or a UI with multiple buttons. Each handler has access to the full effect algebra. The distinction between a console application, a web application, and a distributed application is not structural — it is a choice of input source.

### B.7 Compositional Standard Input

**Problem addressed:** Standard input is normally owned by a single blocking thread. A module that reads from stdin blocks the entire input channel — no other module in the composition can read from it simultaneously. This means that combining two modules that both need console input, command-line arguments, or configuration files requires explicit coordination between them, breaking composability. Programs that mix interactive input with background processing, or that combine libraries each requiring their own configuration, face this problem directly.

**Derivation:** A single background routine reads from stdin, command-line arguments, or a file and injects each string as an event into a shared EVar. This routine runs independently without blocking the rest of the program. Any module in the composition can subscribe to that shared input stream via `readEVar` — the EVar-based infrastructure multiplexes the single input source to any number of subscribers, with no coordination required between them.

Each `option string message` subscribes to that shared input stream via a handler queue — a structure similar to EVars but where each consumer can modify or consume the value before passing it to the next handler. When a handler receives a string matching its command, it consumes it and activates its continuation, removing it from the queue so subsequent handlers do not see it. Strings that do not match are passed unmodified to the next handler in the queue.

The ordering is LIFO — the most recently registered handler has priority. This means a newly registered option takes precedence over an older one with the same command, which is the correct semantics for dynamic reconfiguration and for backtracking-style handler stacks.

There are three variants: `option` is permanent — it remains in the stack and responds to the command every time it is entered. `option1` is single-use — it responds once and is removed. `input validation prompt` is also single-use — it waits for the next string, validates it, and is removed. This allows precise control over which commands remain active and which are consumed exactly once.

The primitive `input validation prompt` is used after `option` has recognized its command. It prints a prompt and waits for the next input string, validating it with the supplied function before returning the value. This allows structured argument collection following a command:

The following is a hypothetical example illustrating the compositional structure — it does not reflect the exact API of the Transient implementation:

```haskell
main = keep $ do
    option "start"   "start the server"
    host <- input parseHostPort "host:port"
    fork (do { option "verbose" "enable verbose output"; setVerbose })
    runServer host
```

where `fork f = (do { abduce; f; empty }) <|> return ()` is a derived primitive that launches `f` in a new thread and continues the main flow. The `empty` inside `fork` terminates the forked branch after `f` completes, preventing it from continuing into `runServer host`.

This also explains why `waitEvents` requires the `abduce`-based definition — see Section 5.12 (Appendix B.4) for the full explanation.

Applied to `./app --start localhost:8000 --verbose`: `option "start"` recognizes `--start`; `input parseHostPort` reads and parses `localhost:8000`; the verbose branch recognizes `--verbose` and calls `setVerbose` asynchronously while the main flow continues. In interactive mode the same sequence works identically. Adding a new option requires one line.

A standard command `--file filename` is provided out of the box: it reads a file of commands and injects them into the same input stream as interactive console input and command-line arguments. A configuration file is therefore not a separate system — it is a stream of strings processed by the same `option` and `input` primitives. The three input modes — command-line arguments, interactive console, and configuration file — are unified under a single declaration with no duplication.

**Log-based configuration** — a further mechanism addresses a deeper problem: configuration files become obsolete as programs evolve. New options are undocumented, removed options leave stale entries, and the format of the configuration file must be manually kept in sync with the program. This is a consequence of treating configuration as a separate artifact from the program itself.

Transient resolves this through the result log, which doubles as a configuration mechanism. The full argument — including the relationship to composability, the transparency of log-based checkpointing, and the problem of wiring logic in configuration files — is described in Section 5.19.

---

### B.8 Thread Lifecycle Management

**Problem addressed:** In conventional systems, thread lifecycle — creation, termination, resource cleanup, and condition detection — requires explicit management via thread descriptors, join operations, and separate monitoring infrastructure. There is no compositional mechanism for detecting conditions over a group of threads or for triggering actions when those conditions are met.

**Derivation:** The runtime maintains a global tree of thread registrations. Each node contains the thread's lifecycle state, a reference to its parent, a list of its children, and its continuation. The TypeMap of each thread includes a pointer to its own node in the tree.

Thread lifecycle has three states:

- **Alive** — the thread is actively executing
- **Dead** — the thread has finished but its registration is retained because it has live children or active listeners
- **Listener** — a thread (alive or dead) with active reactive subscriptions (`react`, `readEVar`). Its registration cannot be removed until the subscription is explicitly cancelled via its label.

**Elimination condition** — a thread registration can be removed when it is Dead, has no live or Dead children, and has no active Listeners. Removal triggers the **Finish** event, which invokes any `onFinish` resource handlers registered in the TypeMap for that thread, as described in Section 5.4.

**Progressive upward cleanup** — when a node is removed, it notifies its parent. The parent acquires a lock, removes the child from its list, and checks whether it now satisfies the elimination condition. If so, it removes itself and notifies its own parent. The lock ensures that concurrent child terminations are processed in order.

The thread tree is used to verify various conditions that trigger different effects:

- **Resource management** — `onFinish` fires when a thread and all its descendants have terminated, releasing acquired resources
- **`collect` termination** — `killChildren` is called when `collect` has gathered enough results, terminating the remaining parallel branches via the tree structure
- **Stream closure via `onWaitThreads`** — fires when all children are either Dead or Listeners — no thread is actively computing but some may still be waiting for events. This signals that the computation has produced all synchronous values it will produce. `minput` uses this internally: when multiple endpoints are composed with `<|>` or `<*>`, they are sent to the client as a JSON array in a chunked HTTP stream. The `[` is sent at the start, each option is serialized as a JSON chunk, and `]` is sent when `onWaitThreads` fires — the programmer does not manage the stream boundary explicitly.

Figure B.1 shows the thread tree of a running Transient program after a few interactions, as reported by the built-in `ps` command. Each node shows its thread identifier, lifecycle state (Alive/Dead), and active listeners in brackets (options, EVars, endpoints). The arrow (`<--`) marks the thread from which `ps` was invoked — in this case `inputLoop`, which reads from standard input and dispatches to registered options and inputs. The indentation reflects the parent-child structure of the tree.

![Thread tree of a running Transient program](figure_thread_tree.png)

**Figure B.1.** Thread tree after a few interactions. `inputLoop` (ThreadId 153, Alive) handles stdin and dispatches to the three registered options (`ps`, `errs`, `savepol`). Dead threads retain their registration while children or listeners are still active. EVars, endpoints, and wormhole connections appear as named listeners in the brackets.

### B.9 Exception Handling (Detail)

**Two kinds of backtracking** — before describing the derived effects, it is useful to establish a distinction that applies across several of them. The model supports two orthogonal backtracking mechanisms built on the foundational effects:

- **Data backtracking** — early termination (`empty`). Signals that the current branch produces no value and triggers the `<|>` alternative. This is backtracking over the data flow — the computation tries an alternative path.
- **Code backtracking** — explicit `back TypedReason`. Invokes typed handlers registered in the TypeMap in reverse order, without producing Nothing. Exceptions, transactional compensation, resource finalization, and any programmer-defined condition are instances of code backtracking. They are triggered by an explicit `back` call, not by `empty`.

These two mechanisms are independent: `empty` does not invoke `back` handlers, and `back` does not trigger `<|>`. Their interaction is explicit and predictable. Exception handling, backtracking, transactional compensation, and resource management described in the following sections are all instances of code backtracking, built as primitives over the foundational effects of Section 4.

**Problem addressed:** Exceptions in conventional systems are a runtime primitive that interacts unpredictably with other control flow mechanisms, particularly resource management and transactions.

**Derivation:** An exception handler is both an exception handler and a continuation saved in the TypeMap under the key corresponding to the exception type. When an exception occurs, the handler is invoked with the exception value. Crucially, the handler does not exit the computation — it executes its own code and then has three options:

- **Stop** — call `empty`, terminating the current branch and activating the `<|>` alternative if one exists
- **Propagate** — return normally, allowing the next registered handler for the same or a more general exception type to be invoked, following the exception hierarchy
- **Resume** — call `continue`, stopping the backtracking process and calling the continuation associated with the handler, resuming forward execution from the point where the handler and continuation were registered

This means exception handling is not a break in the compositional flow — it is a detour within it. The computation does not exit the algebra to handle an exception; it executes the handler as part of the same flow and then continues, propagates, or stops according to the handler's logic. This applies uniformly to all types of code backtracking — exceptions, transactional compensation, resource finalization, and any programmer-defined condition all follow the same three-option protocol.

Because exception handlers are continuations in the TypeMap, they compose with all other effects. A handler can itself be a distributed computation, a streaming operation, or a transactional computation. 

The primitive `onException handler` is a specialisation of `onBack` for exceptions — it registers `handler` as a code backtracking handler scoped to the continuation that follows it. When any exception occurs in that scope, `handler` is invoked with the exception value and can stop, propagate, or resume as described above. `onException` is to exceptions what `bracket` is in conventional systems, but without the structural constraints — it does not require wrapping and composes correctly with all other effects, including across thread and node boundaries.

This mechanism also handles native exceptions from any language — not just exceptions raised explicitly with `throwt`. Each thread in Transient runs with a native exception handler that catches any exception thrown by external libraries or runtime errors, and redirects it into the backtracking mechanism. From that point forward, the standard code backtracking process applies: registered `onException` and `onBack` handlers are invoked in reverse order. This means external libraries that throw standard exceptions integrate automatically with the Transient effect algebra — no wrapping or adaptation is required.

### B.10 Compositional Web Applications and HTTP Endpoints
**Problem addressed:** Web applications with multi-step stateful interactions require explicit state management infrastructure: session stores, cookies, database-backed state machines, or client-side state. Each step of the interaction is a separate request handler with no compositional connection to the others. Combining request handling with transactions, streaming responses, or distributed computation requires multiple incompatible frameworks.

HTTP endpoints are a microcosm of almost every effect in the model: pull-based socket listening (`waitEvents`), push-based endpoint invocation (`minput` via EVars), persistent execution state across requests (result log), bidirectional streaming (`onWaitThreads`, `moutput`), thread management (one thread per active session), and multi-user isolation (each session has its own TypeMap copy). 

**Derivation:** In Transient, a multi-step web interaction is a sequence of `minput` calls — described below. The endpoint name identifies the continuation; a session identifier carried in a cookie identifies the client. The URL has the form `endpoint_name/session_id`.

The state between steps is not stored in an external session store — it is reconstructed from the accumulated log chain, as described in Section 4.4. In the case of `minput`, the log segment key is the endpoint name combined with the session identifier. The cookie carries only the identifier; the log is the state.

Each endpoint continuation can have an associated timeout after which it is discarded from memory and reactivated on demand by replaying the log. This bounds memory usage to active sessions within the timeout window — sessions idle beyond the timeout consume no memory and are transparently reactivated if the user returns.

A shopping cart, for example, is a computation that collects items via successive `minput` calls, applies transactional compensation if payment fails, streams confirmation updates to the client, and distributes inventory checks to remote nodes — all within the same sequential expression, under the same binary operators.

Request handlers compose under `<|>` to form a router. Each handler has access to the full effect algebra: transactions, backtracking, streaming, distribution, fault tolerance, and N-to-N communication via EVars.

**`minput`** — `minput endpoint message` is the primitive that drives this model. It simultaneously sends a JSON description of the endpoint to the client and registers a named continuation that activates when the client responds. The response is deserialized from JSON into whatever type the continuation expects — `minput` is polymorphic and accepts any JSON-deserializable type.

When multiple `minput` terms are combined with `<|>`, the client receives a JSON array of available endpoints and can respond to any one:

```haskell
cart <- minput "addItem"  "enter an item"
    <|> minput "checkout" "checkout message"
```

The type of the return value determines the HTTP method and parameters automatically — GET parameters are plain typed values, POST body parameters are wrapped in `POSTData`. No routing configuration or serialization code is required.

This unifies HTTP request handling with distributed remote calls: from the client's perspective both are invocations of a named continuation with a value. From the debug perspective, a distributed call can be invoked as an ordinary HTTP request — the named continuation table provides a uniform address space for both.

Internally, `minput` uses `waitEvents` over sockets, making it an instance of the blocking I/O pattern of Section 5.12 (Appendix B.4). The symmetry with `job` is that both expose a named continuation that can be invoked repeatedly from the exterior, with the log providing persistence between invocations. They differ in orientation: `job` is autonomous and long-running; `minput` is interactive and request-driven.

**Continuation lifecycle and memory** — a named continuation can have an associated timeout; on expiry it is removed and its stack reclaimed by the garbage collector. The server need not keep stacks in memory between requests: stack and endpoint are reconstructible on demand from the log, which is the authoritative source of truth, enabling a stateless mode of operation. Memory in stateful mode is bounded by the timeouts of active continuations — comparing favourably with conventional servers that hold session state and connection pools until explicit expiry. See Section 5.15 for the data transport arguments relative to RPC.

**`minput` as a universal HTTP handler** — `minput` is the single primitive that handles all HTTP requests in Transient web services. It responds to GET, POST, and other HTTP methods with any number of parameters. Its flexibility is achieved by treating an HTTP request as an aggregable structure — a monoid. Starting from an empty request, the return type of `minput` determines the payload: each parameter type that has an `HTTPReq` instance contributes what needs to be added to the request for that parameter to be transmitted. Parameters without a `POSTData` wrapper are sent as GET query parameters; parameters wrapped in `POSTData` are sent as a JSON body, making the request a POST.

```haskell
(name :: String, surname :: String, POSTData (document :: Document)) <-
    minput "/submitDocument" ("use this to send a JSON document" :: String)
```

Here `name` and `surname` are GET parameters; `document` is a JSON body. The compiler determines the request structure from the types alone — no routing configuration, no serialization code.

Because the model is deterministic — the same types always produce the same request structure — a generic web client (`index.html`) has been developed in the reference implementation. It reflects the server's current execution state, showing available endpoints, example requests, and `curl` commands derived automatically from the `minput` type signatures. This demonstrates the consequences of type-driven protocol derivation, though a production deployment would typically use a custom front-end.

**Bidirectional streaming** — `minput` includes `onWaitThreads` internally, which handles stream closure via the thread lifecycle mechanism described in Appendix B.8. This enables bidirectional streaming without explicit loop constructs or WebSocket management. The following example implements a real-time auction: the server streams current bid state to all participants while simultaneously accepting new bids:

```haskell
auction =
    enterBid <|> streamBids <|> timer
  where
    enterBid = do
        bid :: Bid <- minput "/enterBid" message
        local $ putMailbox bid

    streamBids = do
        bid <- local getMailbox
        moutput bid

    timer = local $ do
        liftIO $ threadDelay time  -- liftIO lifts a plain IO action into the computation; threadDelay pauses for `time` microseconds
        deleteMailbox bid0
```

The `local` primitive records the result of its argument in the log segment, enabling the computation to be resumed or migrated from that point. It is required for operations that do not handle their own log serialization — such as `putMailbox`, `getMailbox`, and `deleteMailbox`. Primitives that manage their own serialization internally — such as `minput`, `runAt`, and `teleport` — do not require `local`. The variant `onAll` forces execution in every node the computation passes through, rather than serializing the result: used when the result is not serializable, or when the effect itself is what matters on each node — registering a handler, opening a local socket, or creating a local thread. The type system enforces the distinction between `local` and `onAll` at compile time.

`deleteMailbox` terminates the stream by removing the mailbox, which causes `getMailbox` to return `empty` in all subscriber threads. This triggers the thread lifecycle finalization mechanism described in Section 5.18 — the subscriber threads terminate, `onWaitThreads` fires, and the chunked HTTP response is closed cleanly.

The left branch listens for incoming bids via `minput` and updates the shared state. The right branch streams the current state to all participants via `moutput` and recurses until the auction ends. Both branches run concurrently under `<|>`.

**Cross-session endpoint transfer** — an endpoint is a shareable artefact: a named continuation at a specific execution state, passable to another user or stored externally. Invoking it requires reconstructing both the originating agent's stack (from the persisted log at endpoint creation) and the recipient's stack (from their session log). The two TypeMaps are merged at the point of transfer, so the recipient inherits the compensation and exception handlers registered by the agent for that scope.

This enables workflows that cross user boundaries: a payment link that resumes a shopping cart created by a different user; a published auction endpoint shared with multiple participants. Each link encodes a continuation address — invoking it rehydrates and continues a computation created by a different actor. Two primitives implement this: `publish key expr` registers a `minput` expression under a key; `published key` presents that endpoint to the current client as the next step in their flow.

### B.11 Distributed Execution and Stack Continuity

**Problem addressed:** Remote Procedure Call (RPC) invokes a remote routine with explicit parameters but carries no notion of the caller's execution stack. The remote node has access only to the parameters passed — the accumulated context of the calling computation is lost. Chained remote calls compound this degradation at every step.

A deeper consequence is algebraic: because each RPC call resets the execution context, operators like `<*>` and `<|>` cannot be applied uniformly across local and remote computations. The remote term is structurally different from a local one. The algebraic laws (Appendix A.4) hold because the TypeMap is pure — branches are isolated by construction. RPC breaks this disjointness at every network boundary, making uniform distributed composition impossible.

Full stack continuity across nodes is not often required for current programming patterns — most distributed systems are designed around stateless services precisely because stateful distribution was not available. This may reflect the constraint rather than the requirement. The availability of transparent stack continuity could enable new patterns of use where distribution is not a configuration decision but an additional capability of the user program — computations that migrate to where resources are available, that resume on a different node after failure, or that span multiple nodes as a natural consequence of composition rather than as an explicit architectural choice. Whether these patterns will be adopted is an empirical question, but the model removes the structural barrier that prevented them.

**Derivation:** Transient addresses this through two primitives: `wormhole` and `teleport`.

`wormhole node comp` opens a connection to a remote node and stores it in the TypeMap, then executes `comp` with that connection available. It is the scope within which distributed transfers can occur.

`teleport` reads the current connection from the TypeMap, serializes the result log up to that point, and transmits it to the other end of the wormhole, reconstructing the execution stack incrementally on the receiving node. The remote node is not a passive recipient of parameters — it is a replica of the caller's stack at the point of transfer.

When the computation running on the remote node encounters a second `teleport`, it transmits its accumulated log segment back to the originating node by the same mechanism, returning the computation there. This symmetry is what makes any effect that produces values on the remote node — including streaming — automatically return those values to the calling node: each value passes through `teleport` as it is produced.

![Stack communication via logs and endpoints](figure_stack_communication.png)

**Figure B.2.** Stack communication via logs and endpoints. Dark segments are original computations; light segments are log-copied reconstructions. TELEPORT 1 sends log A from the local node to the remote node, which reconstructs Segment A as a log copy. TELEPORT 2 returns log B from remote to local, where Segment B is reconstructed. Endpoints mark the named continuation boundaries at which transfers can occur.

**Network failures and recovery.** The `job` primitive is not merely a checkpointing mechanism but a distributed work queue with local persistence. It maintains two kinds of pending work: jobs queued for the local node (executed on restart), and jobs queued for remote nodes (executed when that node reconnects). When a remote node is unreachable mid-computation, the pending continuation is registered as a `job` for that node; on reconnection it fires automatically, resuming from the last checkpoint. Network failures are thus not an edge case that breaks the abstraction but a condition handled by the same model: the log records what has been computed, `job` records what remains and where. Idempotence remains the programmer's responsibility, as in any distributed system, but the recovery infrastructure is built into the model rather than requiring separate middleware.

From these two primitives, `runAt` is derived as a library function:

```haskell
runAt node comp = wormhole node $ do
    teleport          -- transfer to remote node
    result <- comp    -- execute there — any effect, including streaming
    teleport          -- return to calling node
    return result
```

```haskell
atRemote comp = do
    teleport
    x <- comp
    teleport
    return x

runAt node comp = wormhole node $ atRemote comp
```

The first `teleport` transfers the computation to the remote node with the full log. The remote node reconstructs the stack and executes `comp` with access to the complete calling context. The second `teleport` returns the partial log produced by the remote execution to the calling node, which composes it into its local stack and continues.

The local node stores the identifier of the last continuation it invoked in the TypeMap. On subsequent calls to the same remote node, `teleport` only transmits the incremental log that the remote node does not yet have — the delta since the last exchange. The remote node, which has already reconstructed its stack from previous exchanges, applies only the new segment. This means that the additional data cost relative to RPC is incurred only on the first call; subsequent calls transmit exactly the same data as an equivalent RPC call would.

If a timeout occurs, both the local and remote nodes discard the continuation from their state and clean up their execution stacks. Because the local node tracks what it last sent — via the TypeMap entry — it can determine what to transmit on reconnection: the full log from the beginning if the remote has discarded its state, or only the delta if the remote still has its stack. The timeout mechanism therefore does not break the incremental transmission model — it simply resets the delta baseline.

A common concern is that the log transmitted to a remote node carries unnecessary context from unrelated parts of the program. This is not the case — the log contains only what the computation has actually produced up to the point of the call. The effect of a stateless RPC call — where the remote code receives no context beyond its explicit parameters — is equally achievable in this model. Consider:

```haskell
main = keep $ initNode $ doSomeRPC <|> comp <|> otherIndependentComp

doSomeRPC = do
    r <- runAt rpcHost whatever
    process r
```

The log that `rpcHost` receives contains only the minimal initialisation generated by `initNode`. The parallel branches `comp` and `otherIndependentComp` run independently under `<|>` with their own TypeMap copies — they do not appear in the log of `doSomeRPC`. The remote code does not receive variables it does not use. The programmer controls the scope of the log by controlling what executes before the `runAt` call.

The performance comparison with RPC is discussed in Section 5.15. The three classical objections to remote continuations are addressed in Section 3 (briefly) and in full technical detail below.

This enables chained remote calls where each node in the chain has full context of the computation up to that point — the opposite of RPC's progressive context degradation.

**Distributed streaming** emerges from the same mechanism without additional operators:

```haskell
runAt node $ for [1..10]
```

Each iteration of `for` produces a value. Each value passes through `teleport` and arrives at the calling node as a stream element. The calling node receives a stream of remotely computed values under the same `>>=` operator as a local stream. The distribution is invisible to the consumer.

Higher-level distributed operations follow from this foundation. Since `teleport` is an effect within the computation, any binary operator constructible from `<*>` and `<|>` — including derived operators such as arithmetic, aggregation, or parallel search — applies uniformly to mixed local and remote computations. Two remote computations can be combined with `<*>` to aggregate their results, with `<|>` to race them, or with any derived operator to compose them as if they were local. Since any binary operator can be expressed as a combination of `<*>` and `<|>`, the full operator algebra applies to distributed computation without restriction. The algebra does not distinguish local from distributed operators.

**Architecture independence** — because the result log is the communication protocol between nodes, and not machine code or memory representations, the model is architecture-independent. Nodes running the same program compiled for different architectures — Linux/x86, Windows/ARM, WebAssembly in a browser — can participate in the same distributed computation. What travels between nodes is the log of results, which is architecture-neutral. Furthermore, conditional compilation via CPP preprocessing allows the same source program to provide different implementations on different nodes — one node may have access to a database, another to a GPU, another to a browser DOM — while all participate uniformly in the same distributed computation under the same operators.

### B.12 Configuration Complexity as a Composability Failure
**Problem addressed:** Modern frameworks require large, complex configuration files — YAML, JSON, TOML, XML — that are effectively declarative programs interpreted at startup. These configurations need documentation, versioning, and manual synchronization with the code they configure. New options go undocumented, removed options leave stale entries, and the configuration format must be kept in sync with the program as it evolves. This is a second program to maintain alongside the first.

In practice it is not one configuration but several. A real application typically uses multiple frameworks — a web framework, an ORM, a message broker, a logging system, a secrets manager — each with its own configuration format, its own interpreter, its own source of truth, and its own priority rules for overriding values from environment variables, command-line arguments, configuration files, and remote configuration services. These sources interact in undocumented ways, with precedence rules that differ between frameworks. The result is that configuration management — across multiple files, multiple formats, multiple interpreters, and multiple override mechanisms — can be more complex and more time-consuming than the evolutionary and corrective maintenance of the application itself. A change to a deployment requires coordinating changes across several configuration systems that have no knowledge of each other.

The root cause is the same lack of composability that motivates this paper. Unix programs do not need complex configurations because composability allows the problem to be divided into small focused programs configurable via command-line arguments. The pattern is not new: in pre-Unix IBM systems, Job Control Language served the same function — wiring logic that connected programs to their I/O resources because I/O was not composable with computation. The specific resources have changed (file names → HTTP routes, middleware chains); the cause has not. And just as JCL prevented dynamic file selection, static wiring configuration prevents dynamic runtime patterns: new endpoints in a running application, reconfiguration under load, long-running process interaction without restart.

This is sometimes described as a virtue — declarative configuration as higher-level abstraction. In practice the declarative format is less expressive than the program language: it cannot express conditions that depend on runtime state, cannot compute values dynamically, and cannot validate its own consistency against the program it configures.

To complete the picture: because the configuration must reference the program's components by name or identifier, the program code itself often requires annotations — decorators, attributes, or framework-specific extensions — that mark which classes, methods, or functions are visible to the configuration system. The program is annotated for the benefit of its own configuration interpreter. These annotations are a further maintenance burden and a coupling between the program and its configuration language that makes both harder to change independently.

**Derivation:** In Transient, because effects compose directly, the program guides its own configuration. `option` and `input` (Section 5.17) present questions in sequence; the user answers them through whatever input source is available — command line, stdin, or a file — via the same handler queue. Critically, these configuration primitives do not need to be centralised at the top level of the program. Each library or module can define its own configuration interactions inline: a database module presents its connection parameters, a web module presents its port and host, a distributed node presents its discovery settings. Each contributes its questions to the same sequential flow, at the point in the code where the configuration is needed, without a central configuration file that must know about all modules in advance.

The answers become part of the initialization log (Section 4.4), which can be saved and used automatically for checkpoint recovery on subsequent runs. When the program changes, new questions appear naturally and removed questions are simply not asked — there is no format to maintain and no possibility of desynchronization.

**Dynamic patterns.** Because configuration is ordinary code rather than a static declarative format, patterns that are normally fixed at deployment time become values the program can compute over at runtime: a new endpoint can be generated dynamically, carrying implicit data in its closure rather than reading from an external database; a computation can explore the network and hop between nodes as conditions change rather than following a statically wired topology; the set of events a computation responds to can be adjusted while it runs by registering or retiring listeners; and the degree of parallelism for a task can be tuned at runtime via `threads`, rather than fixed in a deployment manifest. What is elsewhere static configuration becomes data the program can compute over.


## Appendix C: Implementation and Examples

The reference implementation is available at https://github.com/transient-haskell/transient-stack, which contains several packages:

- **Transient** — the core module implementing the four foundational effects, the binary operators, and the derived primitives described in this paper
- **Transient.Move** — distributed execution: `wormhole`, `teleport`, `runAt`, the result log serialization, and the `Cloud` computation type (the distributed counterpart to `TransIO`)
- **Axiom** — browser-side reactive widgets, the client-side complement to `minput`/`moutput`, the direct descendant of HPlayground (an earlier prototype by the same author that explored reactive web UIs via continuation-based logging)
- **Transient-universe-tls** — secure socket support

The optional type-level effect tracking layer described in Appendix E is maintained separately at https://github.com/agocorona/tltransient.

Note: the repository at https://github.com/agocorona/Transient is an older, deprecated version (600+ GitHub stars) that attracted community interest prior to the current implementation. The current implementation is at the transient-stack repository above.

We present a series of examples of increasing complexity, each combining multiple effects under the same operators.

**Reading the examples:** The examples use Haskell syntax, but are written to be readable without prior Haskell knowledge. A `do` block is a sequence of statements. `<-` binds the result of a computation to a name. `<|>` is the alternative operator — try the left side, if it terminates try the right. `<*>` combines two computations applicatively. `print x` prints a value. Haskell-specific annotations are omitted where they do not add information.

**`keep` and `keep'` — the entry point** Every Transient program starts with a call to `keep` or `keep'`. These are not simply launchers of the computation — they reflect a fundamental property of the model: in a Transient computation there is no single main thread. After a reactive or asynchronous operation, the thread that resumes execution is generally not the thread that initiated it. Control flows between threads according to events and continuations.

`keep'` is the simpler form: it launches the computation and monitors whether any thread is still alive. When no thread remains, it returns the final result. It is appropriate for batch or purely computational programs.

`keep` is the interactive form: in addition to monitoring thread liveness, it maintains a thread that listens for console input and injects lines as events into the flow via `waitEvents`. This makes console input available as a stream composable with all other effects — the menu and command-line examples in this section rely on it.

Both forms block the calling thread only for monitoring purposes. The actual computation runs in the threads created by `abduce`, `waitEvents`, and `react`. If all threads terminate, `keep` and `keep'` return.

This absence of a fixed main thread is not an implementation detail — it is the local instance of a more general property of the model. In distributed Transient computations, there is equally no fixed master node. The role of master passes dynamically between nodes as `teleport` transfers execution: whichever node is currently executing the computation is the master at that moment. `abduce` democratizes threads in the same way that `teleport` democratizes nodes — control is a transient property of the computation, not of any fixed thread or node.

### C.1 Streaming and Parallel Composition

Two concurrent producers feeding different values into a shared downstream computation:

```haskell
example1 = do
    n <- do { abduce; return 1 }  -- fork: left branch runs in new thread, produces 1
          <|> return 2            -- current thread: terminates left, runs right, produces 2
    print n                       -- both threads print their respective n
```

`abduce` forks the computation. The left branch launches in a new thread and produces `1`. Early termination in the current thread triggers the right branch via `<|>`, which produces `2`. Both branches then execute `print n` independently with their respective values. The output is two printed values, potentially interleaved — with no explicit thread creation, channel setup, or synchronization.

Conventional equivalent: two threads, a shared channel, a producer loop, and a consumer loop — none of which compose with the rest of the computation.

### C.2 Compositional Iteration

Iteration over a list as a sequential stream, with no loop construct:

```haskell
example2 = do
    n      <- for [1..10]  -- produces each element in turn, same thread
    result <- compute n    -- called once per element
    print result           -- printed once per element; no explicit loop needed
```

`for` produces each element as a value in sequence, within the same thread. `compute n` and `print result` are invoked once per element. No loop appears in the program. Adding a transaction or a distributed call to this iteration requires no restructuring — they compose under the same operators.

### C.3 Exception Handling

An exception handler registered once, scoped over the rest of the computation:

```haskell
example3 = do
    onException (\(MyException e) ->   -- register handler for MyException
        print ("Caught: " ++ show e))  -- scope covers everything below
    n      <- for [1..10]
    result <- riskyComputation n       -- if this throws MyException, handler fires
    print result
```

`onException` registers a handler with a single argument. The pattern `\(MyException e)` matches only exceptions of type `MyException` — other exception types propagate to other handlers. Its scope extends over the rest of the computation automatically — no explicit bracketing. If `riskyComputation` fails with a `MyException`, the handler is invoked. The handler is itself a full computation composable with all other effects.

The exceptions handled here are standard Haskell exceptions — they can be thrown from anywhere with `error "this error string"`, `throw`, or `throwIO`, including from external libraries. Each thread in Transient is launched with a standard Haskell exception handler that intercepts any exception and converts it into a `back` call for the corresponding exception type, activating the backtracking mechanism described in Sections 5.1 and 5.2. This means external libraries that throw standard exceptions integrate automatically with Transient's effect algebra — no wrapping or adaptation required.

After the handler executes, the flow continues upward through any other registered handlers that match the same exception type or a more general type — following Haskell's standard exception hierarchy. A `MyException` handler fires first; if it does not stop propagation, a `SomeException` handler higher up fires next. Propagation is controlled explicitly:

- If the handler ends normally, the next matching handler up the chain is invoked
- If the handler calls `empty`, propagation stops — no further handlers are invoked
- If the handler calls `continue`, backtracking stops and forward execution resumes from that point — in this example, the `for` loop would restart from the first element

This gives the programmer precise, composable control over exception propagation — more explicit than the implicit re-throw mechanism of conventional exception systems, and uniformly composable with all other effects.

### C.4 Transactional Compensation

A purchase flow with automatic compensation if any step fails:

```haskell
example4 = do
    onException (\(SomeException e) -> do { back Compensate; empty })
    orderId    <- createOrder item
                    `onBack` (\Compensate ->           -- if compensation needed:
                        do { cancelOrder orderId        --   undo the order
                           ; continue })               --   stop backtracking
    paymentId  <- chargePayment amount
                    `onBack` (\Compensate ->           -- if compensation needed:
                        refundPayment paymentId)        --   refund the charge
    shipmentId <- dispatchShipment orderId             -- if this fails, unwind above
    print ("Shipped: " ++ show shipmentId)
    otherOps
```

`onException` is registered first, before any step that may fail — its scope covers the entire computation downstream. `onBack` registers a compensation handler inline with each step. If `dispatchShipment` fails, `onException` fires `back Compensate`, which triggers all compensation handlers in reverse order: `refundPayment` first, then `cancelOrder`. `continue` in the `cancelOrder` handler stops the backward traversal and resumes forward execution. `empty` terminates the exception branch after compensation — 

### C.5 Transparent Distribution

The same purchase flow distributed across nodes, structurally identical to the local version:

```haskell
example5 = do
    onException (\e -> do { back Compensate; empty })  -- any exception triggers compensation
    orderId    <- runAt inventoryNode $ createOrder item  -- executes on inventoryNode
                    `onBack` (\Compensate -> runAt inventoryNode $ cancelOrder orderId)
    paymentId  <- runAt paymentNode $ chargePayment amount  -- executes on paymentNode
                    `onBack` (\Compensate -> runAt paymentNode $ refundPayment paymentId)
    shipmentId <- runAt warehouseNode $ dispatchShipment orderId  -- executes on warehouseNode
    print ("Shipped: " ++ show shipmentId)  -- back on calling node
```

`onException` is registered first, before any step that may fail — its scope covers the entire computation downstream.

**Two ways to raise exceptions** — there is an important distinction between `throwt e` (the Transient exception primitive) and standard Haskell `error` or `throw`. When an exception is raised with `throwt`, the TypeMap state at the point of the raise is preserved and carried through the backtracking mechanism — all registered `onBack` compensation handlers have access to the full state accumulated up to that point. When an exception is raised with `error` or a standard Haskell `throw` from outside the Transient flow, the TypeMap state is lost at the point of raise and collapses to the state at the nearest enclosing `onException` handler. From that point on, only the backtracking mechanism operates — the state is the `onException` handler's state, not the state at the point of failure. In practice this means: use `throwt` for domain exceptions where compensation handlers need access to the accumulated state; standard exceptions from external libraries will be caught by `onException` but compensation handlers may not have the expected state.

### C.6 Reactive Web Application

A multi-step checkout flow spanning multiple HTTP requests:

```haskell
example6 = do
    cart       <- addItem <|> checkout
    address    <- minput "address"  "enter address"
    payment    <- minput "payment"  "enter payment type"
    result     <- (runAt paymentNode $ chargePayment payment)
                    `onBack` (\Compensate -> runAt paymentNode $ refundPayment result)
    shipmentId <- runAt warehouseNode $ dispatchShipment cart address
    react $ onSendConfirmation shipmentId
  where
    addItem  = do { it <- minput "addItem" "enter an item"; processItem it; empty }
    checkout = minput "checkout" "checkout message"
```

`addItem <|> checkout` sends the client a JSON array with both options — a web form, WebSocket, or AJAX call can invoke either. `addItem` processes one item and calls `empty`, which loops back to `<|>` for the next item. `checkout` exits the loop. State between HTTP requests is preserved in the continuation.

The parentheses around `runAt paymentNode $ chargePayment payment` are significant: only `chargePayment` executes on the remote node. The `onBack` handler is registered on the calling node — backtracking handlers are local to the node where they are registered. When `back Compensate` fires on the calling node, it invokes `runAt paymentNode $ refundPayment result`, sending the compensation to the remote node explicitly. 

### C.7 N-to-N Communication via EVars

Two pipelines communicating through an EVar, with no shared mutable state:

```haskell
example7 = do
    evar <- newEVar                              -- create shared reactive variable
    do { abduce; reader evar }                   -- fork: reader runs in new thread
      <|> writer evar                            -- writer runs in current thread
  where
    reader evar = do
        n <- readEVar evar                       -- blocks until a value is written
        print ("Received: " ++ show n)
    writer evar = do
        n <- for [1..10]                         -- iterate 1..10 sequentially
        writeEVar evar n                         -- push value to all subscribers
        empty                                    -- loop back to next iteration
```

The reader branch is launched first via `abduce`, registering its continuation in the EVar before any values are written. The writer then runs in the current thread. `readEVar` is not a poll — it registers the current continuation in the EVar's subscriber list. When `writeEVar` writes a value, it invokes all registered continuations directly, delivering the value to each subscriber. No channels, locks, or message queues. Adding a second reader: `<|>` over another `readEVar evar` — no other change.

### C.8 Direct-Style Callback Integration

Integrating an external event-driven library without breaking the flow:

```haskell
example8 = do
    event  <- react onExternalEvent  -- register current continuation as callback;
                                     -- resumes here when the external event fires
    result <- processEvent event     -- direct style: no callback, no inversion of control
    print result
```

`onExternalEvent :: (a -> IO ()) -> IO ()` is a function provided by an external library that the program calls to register an event handler. The library expects a callback — a function to invoke when the event occurs. `react` provides the current continuation as that callback. When the library fires the event, the continuation is invoked, resuming the flow with the event value. 

### C.9 Long-Running Batch Jobs with Automatic Recovery

A program that performs a sequence of long-running steps, resuming automatically from the last completed step if interrupted:

```haskell
main = keep' $ do
    job                                       -- checkpoint: save log to durable storage
    result1 <- local $ longRunningStep1       -- run step, log result
    job                                       -- checkpoint
    result2 <- local $ longRunningStep2 result1
    job                                       -- checkpoint
    result3 <- local $ longRunningStep3 result2
    job                                       -- checkpoint
    local $ finalizeResults result3           -- on restart, skips completed steps
```

Each step is prefixed with `local`, which executes the computation locally and logs its result. This is not merely a naming convention — `local`, `atRemote`, `runAt`, `onAll`, and `localIO` are the primitives of the `Cloud` monad, a layer over `TransIO` that enforces at compile time that every computation in a distributed or recoverable program has been explicitly logged. A computation that is not prefixed with one of these operators is a type error. `liftIO` cannot be instantiated for `Cloud` — and this is not a design choice but a consequence of the Haskell type system: `liftIO :: IO a -> m a` requires `MonadIO m`, but `MonadIO` does not mention the type parameter `a`, so there is no way to add the constraint `Loggable a` that would be necessary for logging without modifying the class definition itself. `localIO` is therefore the structurally necessary `Cloud`-compatible replacement: it lifts an IO action into the monad while enforcing the `Loggable` constraint on the result. `onAll` is the exception for cases where persistence is not required: it executes a computation on all nodes without logging.

`job` is a checkpoint operator — it saves the current result log to durable storage. If the program is interrupted at any point, `runJobs` at startup performs checkpoint recovery from the composed log of all saved segments, reconstructing the execution state up to the last `job` call, and continues from there.

The programmer does not manage checkpoints, restart logic, or state serialization — they insert `job` between steps and prefix each step with `local`. By design, a step that has already completed is not re-executed after a restart — the log records its result and checkpoint recovery skips it. The `Cloud` type system guarantees that the recovery mechanism can reconstruct every value that has been explicitly logged — silent loss of completed work is not possible within the model.

This is the same log mechanism used for distributed execution — in that case the log travels between nodes via `teleport`, here it travels between temporal executions of the same program.

### C.10 Crowdfunding with Automatic Refund

A crowdfunding campaign that collects investments until a target is reached within a deadline, and automatically refunds all investors — minus fees — if the goal is not met. This example combines persistent collection, transactional compensation, and HTTP endpoints in a single expression:

```haskell
data FailedFunding = FailedFunding

crowdFunding desiredAmount duration = do
    investments <- collectp 0 duration $ do     -- collect investments persistently
        investment <- minput "/invest" InvestmentPayload  -- wait for HTTP POST
        return investment
            `onBack` \FailedFunding ->          -- register refund handler inline
                refund (investorWallet investment)
                       (investmentAmount investment - estimateFees)
    let total = sum (map investmentAmount investments)
    guard (total > desiredAmount)               -- check if goal reached
        <|> back FailedFunding                  -- if not: trigger all refund handlers
    payTo projectOwner total
```

`collectp` is the persistent variant of `collect` — it accumulates investments across restarts until either the duration expires or the desired amount is reached. Each investment registers an `onBack` handler that performs the refund if `FailedFunding` backtracking is triggered.

If the funding goal is not reached, `back FailedFunding` initiates code backtracking, invoking the compensation handlers registered by each investment in reverse order. Each investor receives a refund of their investment minus fees. The compensation logic is part of the same expression as the investment collection, registered at the point of each investment and invoked automatically if the campaign fails.

The computation survives server restarts between investments because `collectp` persists the log at each checkpoint. A campaign can run for days or weeks — across deployments, restarts, and infrastructure changes — and the compensation handlers remain registered through the full lifetime of the computation. If the server restarts mid-campaign, execution resumes from the last persisted checkpoint with all registered handlers intact. This combines four effects that in conventional systems require entirely separate infrastructure: HTTP endpoint handling (`minput`), persistent collection across restarts (`collectp`), transactional compensation (`onBack`/`back`), and long-running process management — all expressed as a single 15-line computation.

---


## Appendix D: Problem Survey and Quick Reference

This appendix surveys the persistent practical problems of software engineering that motivate the model. These problems have been extensively documented in the literature and are well known to practitioners. We identify which problems the model addresses completely, which partially, and which it does not address.

### D.1 Core Problems Addressed

**Callbacks and flow fragmentation.** Asynchronous code forces programmers to abandon direct style in favor of callbacks, promises, or async/await chains that fragment control flow and break compositional reasoning. Transient addresses this directly: `react` absorbs external callbacks, continuations carry the flow, and there is no structural distinction between synchronous and asynchronous computation.

**Accidental complexity of distributed systems.** Building distributed systems requires dedicated frameworks with different types, operators, and composition rules from local computation. Every boundary between local and remote code is a source of accidental complexity. In Transient, distribution is a library function applied to an ordinary computation — the boundary is not structural.

**Non-compositional concurrency.** Multithreading in conventional systems requires shared mutable state with explicit synchronization — locks, semaphores, STM, or actor frameworks — each of which breaks compositional reasoning. Transient derives parallelism from `abduce` and `<|>`: branches share no state, the TypeMap is copied at fork, and composition is uniform.

**Opaque loops.** Two computations with internal loops cannot be combined with a binary operator — their values are not visible outside the loop body. Transient replaces loops with continuations that re-invoke themselves, making each iteration's value a first-class composable expression.

**Reproducibility of bugs.** The result log is the authoritative record of what a computation has produced. This enables re-execution of the same sequence of domain values that occurred during a failure, making deterministic bugs that depend on accumulated state reproducible. It does not address non-deterministic bugs caused by thread scheduling or system timing — only the observable values produced by the computation are recorded, not the execution environment that produced them.

**Architectural degradation.** Systems tend toward disorder as they grow. Algebraic composition does not prevent bad design, but it provides a structural language in which the boundaries between components are expressed as operator compositions — making coupling explicit and traceable rather than hidden in implicit contracts between objects.

**Incompatible mechanisms for exceptions, transactions, and resources.** These are handled by separate, mutually incompatible primitives in conventional systems, with notoriously difficult interactions. In Transient, all three — and any programmer-defined condition — are instances of typed code backtracking: handlers registered in the TypeMap and invoked by an explicit `back TypedReason` call in reverse order. This is distinct from data backtracking, which is early termination (`empty`) signalling that a branch produces no value and triggering the `<|>` alternative. Early termination is backtracking over data flow; `back` is backtracking over code execution. Both mechanisms share the same TypeMap and continuation infrastructure, making their interaction explicit and composable rather than unpredictable.

### D.2 Problems Partially Addressed

**The specification-to-implementation gap.** Brooks identified the translation from requirements to code as the essential difficulty of software engineering. Transient reduces this gap significantly — uniform effect composability enables DSLs that express requirements directly as operator compositions. However, the gap does not close entirely: the semantics of the domain still requires human translation into operators.

**Technical debt.** The algebraic structure makes poorly designed code more visible — debt cannot easily hide inside opaque abstractions. However, it does not prevent business logic from being poorly designed within operators. The discipline is structural, not semantic.

**Backwards compatibility and API evolution.** Operators are easier to version than imperative APIs, and compositional contracts are more explicit. However, the fundamental tension between evolution and compatibility is not resolved — it is made more manageable.

**Formal correctness.** The algebraic laws provide a foundation for property-based testing and partial formal verification. For derived effects, correctness is observational rather than strict. Full formal verification of arbitrary business logic remains as difficult as in any other system.

**Dependency management and supply chain fragility.** Algebraic composability makes dependencies more predictable and their interactions more explicit. However, the structural fragility of transitive dependency graphs — as demonstrated by incidents such as left-pad — is not addressed by the model.

### D.3 Problems Outside the Model's Scope

**Software estimation.** The systematic underestimation of software effort is a cognitive and organizational problem. No computational model addresses it.

**Conway's Law.** The tendency of system architecture to mirror team communication structure is sociological. The operators a team designs will reflect their structure regardless of the composition model.

**Tacit knowledge transfer.** A significant portion of critical system knowledge lives in the minds of specific individuals. More declarative code helps marginally but does not solve the problem of knowledge that was never written down.

**Legacy migration.** The majority of production software runs on systems written in COBOL, Fortran, and C from the 1970s and 1980s. Transient cannot read their semantics.

**Hardware trust and side-channel attacks.** Spectre, Meltdown, and their derivatives are hardware-level vulnerabilities. They are outside the scope of any programming model.

---

### D.4 Quick Reference

This appendix summarises the core formal content of the model for readers who prefer to see the structure before the exposition.

### Foundational Effects (Section 4)

| Effect | Role |
|--------|------|
| Continuations | First-class capture and invocation of the remainder of a computation |
| Implicit computation context (TypeMap) | Per-thread store indexed by type; isolated by default, shared mutable state available via `setRState` |
| Early termination (`empty`) | Yields no result; activates the `<|>` alternative |
| Result log | Chain of segments serializing the execution stack (in-scope variables) |

### Primitives

| Primitive | Behaviour |
|-----------|-----------|
| `empty` | Yields no result; triggers the `<\|>` alternative |
| `abduce` | Forks current continuation into new thread; yields no result in current thread |
| `react f` | Registers current continuation as callback with push source `f`; yields no result |
| `teleport` | Serializes log to remote node through a connection context; yields no result in current thread |

These are the four fundamental primitives. Additional auxiliary primitives exist — for example, `wormhole node` creates the connection context that `teleport` uses, and `runAt node comp` is a derived convenience that combines both. Many further derived primitives (`waitEvents`, `fork`, `collect`, `job`, `minput`, etc.) are built from these four plus the binary operators, as described in Section 5.

### Binary Operators

| Operator | Meaning |
|----------|---------|
| `>>=` | Sequential composition (standard in any language) |
| `<\|>` | Alternative / parallel: run left; if no result, run right |
| `<*>` | Applicative combination: run both, combine results |

Additional derived operators exist as optimisations or specialisations of these three. For example, `<||>` executes both alternatives of `<|>` in the same thread rather than forking — equivalent to `a <||> b = threads 0 ((abduce >> a) <|> b)` (where `>>` sequences two actions, discarding the result of the first). These derived operators do not extend the algebra; they are convenience forms that trade parallelism for reduced thread overhead.

### Algebraic Laws (Section 4.6, Appendix A)

**Sequencing (Monad laws)**
```
return a >>= f   =  f a
m >>= return     =  m
(m >>= f) >>= g  =  m >>= (\x -> f x >>= g)
```

**Alternative (semiring with `<*>`)**
```
empty <|> a           =  a                          -- additive identity
a <|> empty           =  a
(a <|> b) <|> c       =  a <|> (b <|> c)            -- associativity
a <*> (b <|> c)       =  (a <*> b) <|> (a <*> c)    -- distributivity
empty <*> a           =  empty  -- -- series mode: a not launched; parallel mode: both run but result is empty
a <*> empty           =  empty  -- empty is not evaluated
```

The multiplication of the semiring is the lifted operator `(op) <$> _ <*> _` (a binary operation on `m a`), not `<*>` itself, which is heterogeneous; see Appendix A.7 for the precise statement.

**Key property:** branches under `<|>` and `<*>` are structurally disjoint — each branch receives its own copy of the TypeMap at the point of the fork. This is what makes the distributivity law hold strictly rather than observationally.

### Derived Effects (Section 5)

All engineering solutions in Section 5 are library functions built from the primitives above under the binary operators. None require new primitives. The full list is in the Summary table at the end of Section 5.


## Appendix E: Type-Level Effect Tracking and Masterless Architectures

### E.1 Optional Type-Level Effect Tracking (tltransient)

This appendix describes `tltransient`, a Haskell-specific extension that adds a compile-time effect tracking layer over the standard Transient model. It is specific to Haskell and may not have direct equivalents in other languages, though languages with sufficiently expressive type systems (Scala, Rust, TypeScript with advanced generics) could implement similar mechanisms.

This section describes a feature specific to the Haskell implementation of Transient. The model described in Sections 4.1–4.4 is language-independent, but the following extension exploits Haskell's type system in a way that may not have direct equivalents in other languages. It is presented here as an illustration of what is possible when the host language supports sufficiently expressive static types, and as a direction for future work in other languages with comparable type systems.

The model described in Sections 4.1–4.4 uses a dynamic TypeMap for effect state, making the effect system open and extensible at the cost of static verification. A complementary Haskell implementation, `tltransient`, adds a thin compile-time layer over the same primitives using a graded monad:

```haskell
T (required :: [*]) (produced :: [*]) a
```

where `required` is the list of effects the computation needs and `produced` is the list it generates. The compiler rejects programs where required effects are not satisfied. The same Transient code compiles with or without this layer — adoption is opt-in with no changes to existing code.

This addresses the primary objection to dynamic effect systems: that errors in effect composition are only caught at runtime. With `tltransient`, a computation that requires `HasPaid` before `sendStuff` is a compile-time error if `pay` is absent — regardless of whether the computation runs locally or on a remote node, and regardless of whether it was interrupted and restarted.

One consequence of static effect tracking is that conventional `if-then-else` cannot be used when the two branches produce divergent effect types. This is not a limitation but a deliberate improvement: `<|>` replaces `if-then-else` in this model. Effects that appear in only one branch are tagged as `Maybe Effect`. When a `Maybe Effect` combines with a definite `Effect`, the result is `Effect` — if at least one branch produces it, the result may have it. When a `Maybe Effect` combines with absence, it remains `Maybe Effect`. This gives `<|>` the correct union semantics: the type of the result reflects exactly which effects either branch may produce, without losing information about which are conditional.

The composition logic is itself extensible by the programmer. Effect combination rules are not fixed — the programmer can define how effects combine, summarise multiple effects into a single higher-level effect, or discard effects that are satisfied by a given context and need not propagate further:

```haskell
-- T '[required effects] '[provided effects] result  (the apostrophe promotes lists to type level)
-- Summarise several effects into a domain-level effect
type ReadyToShip = [HasPaid, ItemsReserved, AddressVerified]

-- A function that requires the summary rather than the individual effects
dispatchShipment :: T '[ReadyToShip] '[Shipped] ()
```

This allows programming at progressively higher levels of abstraction — individual technical effects at the implementation level, domain-level summaries at the business logic level — while preserving the compiler's ability to verify the contracts at each level.

The graded approach differs from algebraic effect systems such as Koka primarily in one respect: Koka infers effects automatically from function signatures using row polymorphism. In `tltransient`, predefined technical effects — exceptions, state, I/O — are tracked automatically by the graded layer without programmer annotation, exactly as in Koka. Domain-specific effects such as `HasPaid` or `ItemsReserved` must be declared by the programmer in both systems — they are specific to the problem domain and cannot be inferred by any system. The ergonomic difference is therefore narrow.

Koka also supports handlers that re-interpret effects in different runtime contexts. Transient's TypeMap provides an equivalent mechanism through dependency injection: a handler or implementation can be registered in the TypeMap and retrieved downstream by any computation that needs it:

```haskell
-- Register a concrete implementation
setState (realDatabase :: DatabaseAccess)

-- Retrieve and invoke downstream — or substitute a mock in tests
db <- tryState :: TransIO DatabaseAccess  -- yields empty if not set
result <- dbQuery db query
```

Because the TypeMap is copied into each branch at fork time, different branches can have independent implementations of the same interface — providing the same context-sensitivity as algebraic effect handlers, through the existing state mechanism rather than a separate handler construct.

```haskell
-- Requires authentication, produces proof of payment
chargePayment :: T '[Authenticated] '[HasPaid] PaymentResult
```

This is closer to Hoare logic — preconditions and postconditions in the type — than to conventional effect tracking. Effects compose under `<|>` producing their union, and persist through distribution, node migration, and computation recovery, which algebraic effect systems such as Koka do not address. The tradeoffs are therefore complementary rather than hierarchical: Koka offers richer static analysis and effect handlers within a single node; `tltransient` offers precondition/postcondition effect tracking across the full distributed and recoverable lifecycle of a computation.

**Domain-specific effects** — a particularly valuable feature of the type-level layer is that domain effects can be declared without any implementation. A new effect is simply an empty type declaration:

```haskell
data HasPaid
data ItemsReserved
data InventoryChecked
```

No handler, no runtime machinery, no overhead. The effect exists purely as a compile-time constraint. A function can require it as a precondition in its type signature:

```haskell
shipItems :: T '[HasPaid, ItemsReserved] '[Shipped] ()
```

This is statically verified by the compiler regardless of where in the distributed computation each precondition was satisfied. In conventional distributed systems, enforcing that payment has been processed before shipment occurs — across nodes, restarts, and interruptions — requires runtime checks, database flags, or saga state. In `tltransient`, it is a compilation error. The type carries the guarantee across node boundaries, time, and execution interruptions, because the effect type travels with the computation through the log.

**Cross-library effect composition** — domain effects enable safe integration between libraries from different authors without coordination beyond type names. A payment library that produces `HasPaid` and a shipping library that requires `HasPaid` as a precondition compose correctly — the compiler verifies the integration. This requires no runtime checks, documentation conventions, or shared infrastructure. The contract between libraries is the type system itself, and it holds across node boundaries and execution interruptions.

**Computations as library functions** — in the `tltransient` layer, an entire distributed computation is a library function with a statically verified type signature encoding its required and provided effects. It composes under the same binary operators as any other computation, with the compiler verifying the contracts at each composition point. There is no architectural distinction between a library function and a distributed application — both are expressions with effect types.

---

---

### E.2 Masterless Architectures and the Elimination of Coordination Layers

Systems with a fixed master-slave topology introduce coordination as a separate architectural concern. The master node becomes the central point for resource allocation, scheduling, failover management, and configuration distribution. As the system scales, this coordination layer grows in complexity independently of the application logic: the master requires its own monitoring, its own failover strategy, its own configuration management, and its own scaling plan. What begins as a simplification becomes a nested system of problems.

Systems without a fixed master — where any node can initiate computation, coordinate with others, or become the temporary orchestrator of a distributed task — reduce this layer substantially. There is no master to configure, monitor, or fail over. Coordination is an emergent property of the composition of computations, not a separate architectural layer.

Unison, ObjectSpace Voyager [MS97], and Transient share this property, each from a different angle. Unison achieves it through content-addressed code that runs identically on any node. Voyager achieves it through mobile objects that carry their state and can execute anywhere. Transient achieves it through the result log, which encodes the full execution context and can be used for checkpoint recovery on any node to resume computation from any point — making any node capable of becoming the current execution context at any moment.

The consequence is that problems conventionally addressed by dedicated infrastructure — load balancing, failover, resource scheduling, deployment orchestration — become expressible as compositions of the same primitives used for application logic. A computation that needs more resources can migrate to a node that has them. A computation that fails on one node can resume on another. A group of nodes can coordinate without a central coordinator, using the algebra of `<|>` and `<*>` over distributed computations.

This does not mean these systems eliminate operational complexity — nodes still need to be provisioned, connected, and monitored. But it means that the application programmer does not need to reason about coordination as a separate concern. The coordination is a consequence of the composition, not a prerequisite for it.

---

---
