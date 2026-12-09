# Link-State Routing Engine

A small link-state routing control plane in Java 21. It accepts topology events
(`INIT`, `LINK_DOWN`, `LINK_UP`) over a newline-delimited JSON/TCP protocol,
recomputes shortest paths for every router, and publishes a complete,
versioned set of forwarding tables that clients can read with `SNAPSHOT` or
`QUERY` while updates are in progress.

Written for CSC 138 (Computer Networks) at Sacramento State, Fall 2026.
Case study: <https://gtsetsegmaa.github.io/projects/link-state-routing.html>

## What I built vs. what was provided

This was a course project with a substantial starter. To be precise about
ownership:

| Component (all in `src/cpe.java`) | Author |
|---|---|
| `RoutingController.handle` – event ordering, validation-before-commit, generation numbering, one-snapshot computation, atomic publication, audit timestamps | **Me** |
| `ForwardingTableBuilder.build` – turns a Dijkstra predecessor tree into first-hop forwarding entries, including unreachable destinations | **Me** |
| TCP server and framing (`cpe.main`, `serve`, `readLine`), JSON codec, `TopologyGraph`, `DijkstraSolver`, records, `ForwardingStore` | Provided by the instructor |
| `test/ForwardingTests.java`, `test/TopologySimulator.py` | Provided by the instructor |
| `Makefile`, `scripts/e2e.sh`, this README | Me (added when publishing) |

The instructor has given students explicit permission to publish course
scaffolding alongside their own work.

## Architecture

```
 client ──JSON line──▶ serve() ──▶ RoutingController.handle(event)   [synchronized: one writer]
                                     1. validate + apply to TopologyGraph (throws ⇒ nothing changes)
                                     2. generation++
                                     3. GraphSnapshot  ← one immutable copy of active links
                                     4. for each router: Dijkstra → ForwardingTableBuilder.build
                                     5. ForwardingStore.publish(new ForwardingSnapshot)  (AtomicReference.set)
                                     6. return AuditRecord (4 nanoTime stamps)

 client ──SNAPSHOT / QUERY──▶ ForwardingStore.current()   [lock-free read of the last published snapshot]
```

Design points:

- **Single writer, lock-free readers.** `handle` is `synchronized`, so topology
  events are applied and published strictly in order; a slow computation can
  never be overtaken by a later, faster one that would then be overwritten by
  stale tables. Readers never take that lock: they read an `AtomicReference`
  to an immutable `ForwardingSnapshot`, so a `QUERY` sees either the entire
  old generation or the entire new one, never a mix.
- **Validate before mutating.** `TopologyGraph.initialize/change` throw before
  touching state, and `generation++` happens only after they succeed. A
  rejected event (unknown link, duplicate `INIT`, link change before `INIT`)
  leaves both the graph and the published generation unchanged.
- **One snapshot per generation.** All router tables for a generation are
  computed from the same `GraphSnapshot`, so tables are mutually consistent.
- **First hops follow the solver's tree.** `build` walks each destination's
  predecessor chain back to the source rather than re-deriving a path, so it
  agrees with the solver's equal-cost tie-break (lexicographically smallest
  first hop). It enumerates destinations from the topology, not from the
  distance map, so partitioned routers appear as `reachable: false` instead of
  silently disappearing.

## Build and run

Requirements: JDK 21+, GNU Make, Python 3 (for the end-to-end check).

```sh
make            # compile to build/
make run        # start the engine on 127.0.0.1:8080 (PORT=9000 make run to change)
make test       # 9 ForwardingTableBuilder unit tests
make e2e        # start a fresh engine and run the end-to-end simulator against it
make check      # both
```

Single-file mode also works: `java --source 21 src/cpe.java 8080`.

## Example session

Five routers, then two link failures that partition the network, then an
invalid event. (Timestamps trimmed.)

```text
>> {"id":"init","type":"INIT","nodes":["R1","R2","R3","R4","R5"],"links":[{"a":"R1","b":"R2","cost":10},{"a":"R1","b":"R4","cost":5},{"a":"R2","b":"R3","cost":20},{"a":"R3","b":"R5","cost":5},{"a":"R4","b":"R5","cost":15}]}
<< {"type":"ACK","id":"init","eventType":"INIT","generation":1,...,"elapsedNanos":5056385}

>> {"id":"q1","type":"QUERY","queries":[{"from":"R1","to":"R3"}]}
<< {"type":"ROUTES","id":"q1","generation":1,"routes":[{"nextHop":"R4","cost":25,"reachable":true,"from":"R1","to":"R3"}]}

>> {"id":"e2","type":"LINK_DOWN","a":"R4","b":"R5"}
<< {"type":"ACK","id":"e2","eventType":"LINK_DOWN","generation":2,...}
>> {"id":"q2","type":"QUERY","queries":[{"from":"R1","to":"R3"}]}
<< {"type":"ROUTES","id":"q2","generation":2,"routes":[{"nextHop":"R2","cost":30,"reachable":true,"from":"R1","to":"R3"}]}

>> {"id":"e3","type":"LINK_DOWN","a":"R2","b":"R3"}
<< {"type":"ACK","id":"e3","eventType":"LINK_DOWN","generation":3,...}
>> {"id":"q3","type":"QUERY","queries":[{"from":"R1","to":"R3"},{"from":"R5","to":"R3"}]}
<< {"type":"ROUTES","id":"q3","generation":3,"routes":[{"nextHop":null,"cost":null,"reachable":false,"from":"R1","to":"R3"},{"nextHop":"R3","cost":5,"reachable":true,"from":"R5","to":"R3"}]}

>> {"id":"bad","type":"LINK_DOWN","a":"R1","b":"R3"}
<< {"type":"ERROR","id":"bad","message":"Unknown link"}
>> {"id":"q4","type":"QUERY","queries":[{"from":"R1","to":"R3"}]}
<< {"type":"ROUTES","id":"q4","generation":3,...}          # still generation 3
```

## Verification

```text
$ make test
PASS  self route
PASS  direct neighbor
PASS  multi-hop route
PASS  unreachable destination
PASS  complete table
PASS  selected equal-cost predecessor tree
PASS  large path cost
PASS  unmodifiable result
PASS  rebuild without obsolete routes
9/9 cases passed

$ make e2e
PASS  initial tables (generation 1)
PASS  generation 2: R4-R5 down
PASS  generation 3: R2-R3 down
PASS  generation 4: R5-R4 up
PASS  generation 5: R2-R3 up
PASS  generation 6: R2-R3 up
PASS  generation 7: R4-R5 up
PASS  rejection preserves installed state
TCP baseline, failure, partition, recovery, rejection, and framing: PASS
```

The simulator checks every (source, destination) pair after each event
against an independent Floyd–Warshall oracle, verifies the four audit
timestamps are monotonic, confirms seven kinds of invalid request leave
generation 7 untouched, and sends TCP messages split across writes and
coalesced into one write.

## Limitations / next steps

- Every event recomputes all `N` shortest-path trees inside the writer lock
  (`O(N · E log N)`). That is fine at the 64-router cap; a larger network would
  want incremental SPF or coalescing a burst of link flaps into one
  recomputation.
- `build` walks the predecessor chain for every destination
  (`O(N · depth)` per source). Memoizing each node's first hop while walking
  would make it linear.
- There is no event persistence: restarting the engine loses the topology.

## License

Course work shared for portfolio purposes. Instructor-provided files remain
the instructor's work.
