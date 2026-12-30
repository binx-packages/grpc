# grpc

[gRPC](https://grpc.io), [gRPC-Web](https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-WEB.md) and [Connect](https://connectrpc.com) for [BinX](https://github.com/binx-lang/compiler), written in BinX: clients and servers, unary and streaming calls, over HTTP/2 and HTTP/1.1, with or without TLS, binary protobuf or JSON. One server answers all three protocols on one port, as connect-go does. It's tested against Google's own Go client and server, and passes every case of the [Connect conformance suite](#connect-conformance) as a client and as a server.

```sh
binx add github.com/binx-packages/grpc
binx add github.com/binx-packages/protobuf
```

## Typed code from your .proto files

`binx protoc`, built into the compiler, writes a typed client and server for each service:

```proto
syntax = "proto3";

package shop.v1;

service Orders {
  rpc Get(GetOrder) returns (Order);
  rpc Watch(GetOrder) returns (stream Order);
}

message GetOrder { int64 id = 1; }
message Order { int64 id = 1; string city = 2; }
```

```sh
binx protoc proto/shop/v1/orders.proto -I proto -o src
```

A server implements the methods:

```
import grpc
import orders_pb

fn get(_c: grpc.Context, r: orders_pb.GetOrder) -> orders_pb.Order! {
  if r.id != 12 {
    return NotFound("no order {r.id}")
  }
  orders_pb.Order(id: 12, city: "Montreal")
}

fn watch(_c: grpc.Context, r: orders_pb.GetOrder, s: orders_pb.OrdersWatchServerStream) -> ! {
  for city in ["Montreal", "Laval", "Quebec"] {
    s.send(orders_pb.Order(id: r.id, city: city))?
  }
}

fn main() -> ! {
  orders_pb.add_orders(grpc.server(), orders_pb.OrdersServer(get: get, watch: watch))
    .health()
    .reflection([orders_pb.file_descriptor()])
    .serve(50051)?
}
```

A client calls them:

```
let api = orders_pb.orders_client(grpc.connect("localhost:50051")?)
let order = api.get(orders_pb.GetOrder(id: 12))?
print(order.city)

let trip = api.with_timeout(2_000).watch(orders_pb.GetOrder(id: 12))?
while true {
  match trip.receive()? {
    some(o) -> print("on its way: {o.city}")
    none -> break
  }
}
```

A failure's kind becomes the status code: `NotFound` is NOT_FOUND, `Invalid` INVALID_ARGUMENT, `Unauthorized` UNAUTHENTICATED, `Forbidden` PERMISSION_DENIED, `Conflict` ALREADY_EXISTS, `Unavailable` UNAVAILABLE, anything else UNKNOWN. For an exact one: `Failed("busy", grpc.code(grpc.RESOURCE_EXHAUSTED))`. On the client, `grpc.code_of(e)` gives it back.

See [Protocol Buffers and gRPC](https://binx-lang.org/docs/protobuf) for every type `binx protoc` writes.

## Without generated code

Methods take and give bytes (the protobuf message, or anything else):

```
let srv = grpc.server()
  .unary("/shop.v1.Orders/Get", fn(_c: grpc.Context, request: Bytes) -> Bytes! {
  request
})
  .stream("/shop.v1.Orders/Watch", fn(s: grpc.ServerStream) -> ! {
  while true {
    match s.receive()? {
      some(m) -> s.send(m)?
      none -> break
    }
  }
})
  .start(50051)?

let client = grpc.connect("localhost:50051")?
let answer = client.timeout(2_000).metadata("x-city", "Laval").call("/shop.v1.Orders/Get", "hi".to_bytes())?

let s = client.stream("/shop.v1.Orders/Watch")?
s.send("one".to_bytes())?
s.close_send()?
// some(message) for each one, none at the end, a failure with its status.
let first = s.receive()?
```

## Connect and gRPC-Web

A server answers gRPC, gRPC-Web and Connect on the same port and with the same handlers, over HTTP/2 or HTTP/1.1 (it tells them apart by the request's first bytes and its content type). A client picks its protocol with `protocol(...)`. Give both the `.proto` files' types (`registry`) for JSON, and for Connect's GET to methods marked `option idempotency_level = NO_SIDE_EFFECTS`. [examples/connect.bx](examples/connect.bx), run with `binx run connect.bx`:

```
import fs
import grpc
import protobuf

fn ask(city: String, cents: Int) -> Bytes {
  var w = protobuf.writer()
  w.string(1, city)
  w.int(2, cents)
  w.done()
}

fn city_of(b: Bytes) -> String! {
  for f in protobuf.fields(b)? {
    if f.number == 1 {
      return f.string()
    }
  }
  ""
}

// Shop.Get: a shop.v1.Got for the city asked, or NOT_FOUND.
fn get(c: grpc.Context, b: Bytes) -> Bytes! {
  let city = city_of(b)
  if city == "Toronto" {
    c.set_trailer("x-closest", "Montreal")?
    return NotFound("no shop in {city}")
  }
  var w = protobuf.writer()
  w.string(1, city)
  w.int(2, 1437)
  w.string(3, c.http_method)
  w.done()
}

fn main() -> ! {
  let types = protobuf.registry([fs.read_bytes("shop.desc")?])?
  let srv = grpc.server().registry(types).unary("/shop.v1.Shop/Get", get).start(27600)?

  // Connect over HTTP/1.1 with JSON, its GET for a method without side
  // effects, then gRPC-Web, then gRPC: the same handler answers them all.
  let json = grpc.dial("localhost:27600").protocol(grpc.CONNECT).http1().registry(types).json().http_get().connect()?
  let web = grpc.dial("localhost:27600").protocol(grpc.GRPC_WEB).connect()?
  let plain = grpc.dial("localhost:27600").connect()?
  for api in [json, web, plain] {
    let got = api.call("/shop.v1.Shop/Get", ask("Quebec", 1437))?
    print(types.to_json("shop.v1.Got", got)?)
  }

  // A failure: its code, message and trailers.
  json.call("/shop.v1.Shop/Get", ask("Toronto", 0)) catch e {
    print("{grpc.code_of(e)} {e.message}, try {grpc.trailers_of(e).get("x-closest") ?? "?"}")
  }

  json.close()
  web.close()
  plain.close()
  srv.stop()
}
```

```
{"city":"Quebec","cents":"1437","seen":["GET"]}
{"city":"Quebec","cents":"1437","seen":["POST"]}
{"city":"Quebec","cents":"1437","seen":["POST"]}
5 no shop in Toronto, try Montreal
```

What each protocol carries, as their specs say:

- **Connect**: unary calls as plain HTTP (`application/proto` or `application/json`, the message is the body, errors are JSON with the HTTP status Connect gives each code, metadata in headers, trailers as `trailer-` headers), GET with the message in the query (`?connect=v1&encoding=json&message=...`, base64 for binary and compressed ones), streams in envelopes ending with an end-of-stream message, `Connect-Protocol-Version`, `Connect-Timeout-Ms`, gzip (`Content-Encoding` for unary, `Connect-Content-Encoding` for streams), error details (`google.protobuf.Any`, base64 without padding).
- **gRPC-Web**: gRPC's framing over HTTP/1.1 or 2, trailers as a last frame (flag 0x80), "trailers-only" answers in the headers.
- **gRPC over HTTP/1.1**: the server answers it (a chunked body, then HTTP trailers, as `curl --http1.1` and some proxies speak it); the client speaks gRPC over HTTP/2 only (`http1()` with `GRPC` is refused at `connect()`): over HTTP/1.1, use gRPC-Web or Connect.
- **Streams over HTTP/1.1**: server and client streaming work; full-duplex bidirectional streaming needs HTTP/2, as with every Connect implementation.

A call can be cancelled from another process: `let stop = grpc.canceller()`, then `client.options().cancel_with(stop).call(...)` (or `.stream(...)`), and `stop.cancel()` ends it with CANCELLED; the server sees the call end. One canceller can stop many calls. A failure's metadata stays readable: `grpc.headers_of(e)`, `grpc.trailers_of(e)` and `grpc.details_of(e)`.

Which methods have no side effects comes from the `.proto` file: `option idempotency_level = NO_SIDE_EFFECTS;` in the method, and the registry of its `file_descriptor()`. For a method whose file can't change: `registry.idempotency("/shop.v1.Shop/Get", protobuf.NO_SIDE_EFFECTS)`.

## Contents

**Client** (`grpc.dial(target)` then settings, then `.connect()`):

| Setting | What it does |
|---|---|
| `secure()`, `ca_file(path)`, `client_cert(cert, key)` | TLS, the authorities to trust, and mutual TLS |
| `authority(name)` | The `:authority` (and TLS name) to send, for a server behind a proxy |
| `timeout(ms)` | Every call's deadline (a call's own `timeout` wins); sent as `grpc-timeout` |
| `metadata(name, value)` | Headers sent with every call |
| `retry(attempts, codes)` | Calls failing with these codes are tried again, waiting longer each time |
| `wait_for_ready()` | While the server is down, calls wait for it (until their deadline) instead of failing at once |
| `keepalive(every_ms, timeout_ms)` | PINGs on an idle connection; one that doesn't answer within `timeout_ms` is made again. So is one whose other side takes nothing of what's sent to it for that long, also without PINGs: a computer that hangs keeps its connections open (`keepalive(0, 20_000)` unless you say otherwise; a `timeout_ms` of 0 is no limit) |
| `connect_timeout(ms)`, `max_receive(bytes)`, `max_send(bytes)`, `compress()`, `user_agent(text)` | |
| `max_calls_per_connection(n)` | A new connection after `n` calls, so calls spread again over the servers behind one address |
| `intercept(f)`, `intercept_stream(f)` | Code around every call: tokens, logging, tracing |
| `protocol(p)` | `grpc.GRPC` (the default), `grpc.GRPC_WEB` or `grpc.CONNECT` |
| `http1()`, `max_idle_connections(n)` | HTTP/1.1 instead of HTTP/2 (Connect and gRPC-Web): a pool of connections, one call at a time on each, keeping at most `n` idle (64) |
| `registry(r)`, `json()` | The `.proto` files' types (`protobuf.registry`); with `json()`, messages travel as proto3 JSON (`application/json`, `+json`) while your code still sends and gets binary protobuf |
| `http_get()`, `max_get_url(bytes)` | Connect: unary calls to methods without side effects go as GET (cacheable); a URL longer than `bytes` (no limit by default) goes as POST. `client.options().http_get()` asks it for one call |
| `compress_min(bytes)` | With `compress()`: smaller messages go uncompressed (0) |
| `grpc.dial_all(targets)`, `pick_first()` | Several servers: calls take turns over those that are up (round robin), or use the first that answers |

A lost connection is made again for the next call, waiting longer between failed attempts (1 s, then 1.6 times more, up to 2 minutes, as Go does). A call the server never started (its connection was closing, the server refused it) is sent again on another connection, as gRPC's transparent retry says; so is a stream that had not left yet. A new connection sends its first calls once the server has said its settings, as Go's client does, so a call is never lost to a server that just stopped.

**Server** (`grpc.server()` then methods and settings, then `.start(port)`, `.start_tls(port, cert, key)` or `.serve(port)`):

| Setting | What it does |
|---|---|
| `unary(method, f)`, `unary_full(method, f)`, `stream(method, f)` | The methods; `unary_full` answers with headers and trailers too |
| `client_ca(path)` | Mutual TLS: clients must show a certificate this authority signed; `Context.peer` says who it names |
| `health()` | The standard health service (`grpc.health.v1`), with `Running.set_serving` |
| `reflection(descriptors)` | Server reflection (v1 and v1alpha), so grpcurl, Postman and Evans list and call the methods |
| `max_streams(n)`, `max_receive(bytes)`, `max_send(bytes)`, `compress()` | |
| `connection_limits(net.Limits(...))` | Connections at once: 10,000 in all and 100 from one address, as for every server of BinX. `silence` is the time a client has to begin (60 seconds); then it may be quiet: see [Strangers](#strangers) |
| `max_metadata(bytes)` | The most metadata a call may bring over HTTP/2 (64 KB, as HTTP/1.1; 0: any number); more fails with `RESOURCE_EXHAUSTED`. A client has the same setting for what answers bring: see [Strangers](#strangers) |
| `max_cancelled(n)` | How many more calls a connection may cancel than it lets end (1000; 0: any number). One that does little else is closed: see [Strangers](#strangers) |
| `cancelled_within(ms)` | Which cancelled calls count for that: those cancelled within so many milliseconds of their start (100) |
| `keepalive(every_ms, timeout_ms)`, `max_idle(ms)`, `max_age(ms)`, `grace_period(ms)` | Connection lifetimes, as Go's keepalive.ServerParameters. A client that takes nothing of its answer for `timeout_ms` is let go too (20 seconds) |
| `intercept(f)`, `intercept_stream(f)` | Code around every call; `Context.with(name, value)` passes values on. The same interceptors run for gRPC, gRPC-Web and Connect |
| `registry(r)` | The types: clients may then send JSON, and Connect's GET is refused (405) for methods with side effects |
| `without_connect()`, `without_grpc_web()`, `without_http1()` | Turn a protocol off (its requests get 415), or HTTP/1.1 (the port then speaks HTTP/2 only) |
| `require_connect_header()` | Connect requests must send `Connect-Protocol-Version: 1` (GET: `connect=v1`), as connect-go's `WithRequireConnectProtocolHeader` |
| `compress_min(bytes)` | With `compress()`: smaller answers go uncompressed (0) |
| `http1_idle(ms)`, `http1_head_limits(ms, bytes)` | HTTP/1.1: how long a kept-alive connection waits for its next request (2 minutes); how long a request's head may take (30 s) and how big it may be (64 KB: 431 beyond) |

### Strangers

A server on the open internet meets clients that want to bring it down. Four things protect it without any setting:

- **Nobody can send faster than the server works.** Each connection is read only a little ahead (128 frames) of what's handled. After that the client has to wait, so a flood of messages can't fill the memory.
- **A client that only opens calls and cancels them is let go.** Opening one costs a client nothing, and a server a process. Honest clients cancel too, so each call that ends well makes up for one cancelled, and so do 30 milliseconds. Only a connection that gets 1,000 ahead is closed (`ENHANCE_YOUR_CALM`), and its client may connect again. A call cancelled after 100 milliseconds or more doesn't count: a proxy brings many people's calls over one connection, and when a server is slow, hundreds of them run into their time limits.
- **One visitor has 100 connections at most, and all together 10,000.** A computer has only so many: without a limit, one client could take them all. One connection carries many calls at once, so an honest client needs few. Addresses of private networks (`10.x`, `192.168.x`, `127.0.0.1`) aren't counted by visitor, as a proxy in front of the server has one of those. Who connects and says nothing is let go after 60 seconds.
- **Metadata has a limit once it's unfolded.** HTTP/2 compresses it, and one byte can stand for a field of 4 KB: without a limit, 4 MB sent became more than 3 GB in the server's memory. A call may bring 64 KB, counted as HTTP/2 does (each name, its value and 32 bytes more). Your own calls carry larger tokens or error details? `max_metadata(262_144)`, on the server and on the client.

Many people behind one address, or more clients than that?

```
import grpc
import net

fn echo(_c: grpc.Context, body: Bytes) -> Bytes! {
  body
}

fn main() -> ! {
  let limits = net.Limits(connections: 50_000, per_visitor: 1_000)
  grpc.server().unary("/shop.Orders/Echo", echo).connection_limits(limits).serve(8443)?
}
```

Raise `max_cancelled` for a proxy that brings many people's calls over one connection and cancels a lot of them at once: `grpc.server().max_cancelled(10_000)`. For one whose time limits are shorter than 100 milliseconds, lower the other: `grpc.server().cancelled_within(20)`.

`serve` stops gracefully on TERM or INT: no new calls, the ones under way finish (within the grace period). `Running.stop()` does the same from code; `stop_now()` doesn't wait.

A handler gets a `Context`: the method, the protocol (`protocol`, `http_method`, and a Connect GET's `query`), the client's metadata, its deadline (`left_ms()`), the TLS client's name (`peer`), and `set_header` / `set_trailer` for a unary answer. A streaming handler's `ServerStream` has `receive`, `send`, `set_header`, `send_headers` and `set_trailer`. A handler still running at the client's deadline is stopped, and the client gets DEADLINE_EXCEEDED.

## Compared with Go and Rust

| | grpc (BinX) | grpc-go | tonic (Rust) |
|---|---|---|---|
| Unary, client, server and bidirectional streaming | ✅ | ✅ | ✅ |
| Generated typed clients and servers | ✅ `binx protoc` | ✅ protoc-gen-go-grpc | ✅ tonic-build |
| Deadlines, cancellation, metadata, status details | ✅ | ✅ | ✅ |
| TLS and mutual TLS, ALPN | ✅ | ✅ | ✅ |
| gzip compression | ✅ | ✅ | ✅ |
| Interceptors (client and server, unary and streaming) | ✅ | ✅ | ✅ (tower layers) |
| Retries with back-off, transparent retry, wait for ready | ✅ | ✅ | partly |
| Several servers: round robin, pick first | ✅ | ✅ | ✅ |
| Keepalive, max idle, max age, graceful stop | ✅ | ✅ | ✅ |
| Health and reflection services | ✅ | ✅ | ✅ |
| xDS, channelz, binary logging, ORCA, ALTS | not included | ✅ | partly |
| Compression other than gzip | not included | add-ons | ✅ (zstd) |

The last two rows are for service meshes and Google Cloud internals; open an issue if you need one.

## Compared with connect-go and connect-es

| | grpc (BinX) | [connect-go](https://github.com/connectrpc/connect-go) | [connect-es](https://github.com/connectrpc/connect-es) |
|---|---|---|---|
| Connect, gRPC and gRPC-Web servers, one handler for all three | ✅ | ✅ | ✅ (Node.js, Fastify, Express, Next.js) |
| Clients for all three, picked per client | ✅ | ✅ | ✅ (gRPC: Node.js only) |
| HTTP/1.1 and HTTP/2 (h2c and TLS) on one port | ✅ | ✅ (net/http) | ✅ (Node.js) |
| Binary protobuf and proto3 JSON | ✅ | ✅ | ✅ |
| Connect GET for side-effect-free methods, URL size limit | ✅ | ✅ | ✅ |
| Deadlines (`Connect-Timeout-Ms`, `grpc-timeout`), cancellation | ✅ | ✅ | ✅ |
| Headers, trailers, error details, errors' metadata | ✅ | ✅ | ✅ |
| gzip, a minimum size to compress | ✅ | ✅ | ✅ |
| Interceptors, shared by every protocol | ✅ | ✅ | ✅ |
| Message size limits, require the Connect header | ✅ | ✅ | ✅ |
| Server, client and bidirectional streams | ✅ (bidi over HTTP/2) | ✅ (bidi over HTTP/2) | ✅ (bidi over HTTP/2; none in browsers) |
| Compression other than gzip | not included | add-ons (brotli, zstd) | add-ons |
| Generated typed Connect clients | the same `binx protoc` code, any protocol | protoc-gen-connect-go | protoc-gen-es |
| Conformance suite | every case passes ([below](#connect-conformance)) | ✅ | ✅ |

## Benchmarks

Unary Connect calls with a small message, against [connect-go](https://github.com/connectrpc/connect-go) 1.21.1 (Go 1.26), 16 callers at once, on an Apple M1 (8 cores) with the caller and the server on the same computer. Calls per second, with the 99th percentile latency in parentheses: the median of three rounds of 5 seconds. Read differences under 10% as a tie.

"Tuned" BinX is built with `--unchecked --no-preempt`; tuned Go has `GOGC=400` and 64 KB HTTP/2 frames.

**Servers**, called by connect-go's client:

| Server | proto, HTTP/1.1 | JSON, HTTP/1.1 | proto, HTTP/2 | JSON, HTTP/2 | Memory |
|---|---|---|---|---|---|
| BinX, default | 48,482 (1.0 ms) | 45,046 (1.2 ms) | 46,537 (0.8 ms) | 41,682 (0.9 ms) | 11 MB |
| BinX, tuned | 48,804 (1.0 ms) | 44,713 (1.3 ms) | 47,129 (0.8 ms) | 43,308 (0.8 ms) | 11 MB |
| connect-go, default | 34,504 (2.0 ms) | 32,679 (2.0 ms) | 22,674 (1.4 ms) | 22,117 (1.5 ms) | 43 MB |
| connect-go, tuned | 34,861 (1.9 ms) | 32,101 (2.0 ms) | 23,164 (1.4 ms) | 21,932 (1.5 ms) | 75 MB |

**Clients**, calling a connect-go server:

| Client | proto, HTTP/1.1 | JSON, HTTP/1.1 | proto, HTTP/2 | JSON, HTTP/2 | Memory |
|---|---|---|---|---|---|
| BinX, default | 38,815 (1.6 ms) | 36,210 (1.7 ms) | 24,597 (1.4 ms) | 25,195 (1.3 ms) | 14 MB |
| BinX, tuned | 38,220 (1.7 ms) | 36,013 (1.8 ms) | 26,522 (1.1 ms) | 24,778 (1.4 ms) | 14 MB |
| connect-go | 34,712 (1.9 ms) | 32,583 (2.1 ms) | 22,539 (1.4 ms) | 21,904 (1.6 ms) | 23 MB |

**Clients**, calling a BinX server:

| Client | proto, HTTP/1.1 | JSON, HTTP/1.1 | proto, HTTP/2 | JSON, HTTP/2 | Memory |
|---|---|---|---|---|---|
| BinX, default | 61,722 (0.6 ms) | 53,623 (0.7 ms) | 64,711 (0.4 ms) | 56,080 (0.5 ms) | 13 MB |
| BinX, tuned | 62,043 (0.6 ms) | 55,174 (0.7 ms) | 65,163 (0.4 ms) | 57,264 (0.4 ms) | 13 MB |
| connect-go | 48,617 (1.1 ms) | 44,997 (1.2 ms) | 46,195 (0.8 ms) | 41,404 (0.9 ms) | 23 MB |

- The BinX server answers more calls than connect-go's in every column (twice as many over HTTP/2), in about a quarter of the memory. Its memory stays flat under load.
- The BinX client makes more calls than connect-go's in every column: 9% to 15% more against a Go server, which is what limits both, and 19% to 40% more against the faster BinX server.
- These numbers need the BinX compiler of December 25, 2026 or later: before it, a process that became ready could wait for a free core.

`bench/run.sh` runs them all (it needs Go).

## Connect conformance

`conformance/run.sh` runs [connectrpc/conformance](https://github.com/connectrpc/conformance) v1.0.8, the suite every Connect implementation is checked with, against BinX: as a server (its reference client calls `conformance/server.bx`) and as a client (`conformance/client.bx` calls its reference servers), over HTTP/1.1 and HTTP/2, with Connect, gRPC and gRPC-Web, proto and JSON, gzip or not, every kind of stream, errors, deadlines, cancellation, metadata, GET and message size limits. Results, on macOS:

| BinX as | Without TLS (`config.yaml`) | With TLS and client certificates (`config-tls.yaml`) |
|---|---|---|
| Server | 2018 of 2018 cases pass | 3876 of 3876 |
| Client | 2639 of 2639 | 4822 of 4822 |

The configurations leave out what the package doesn't do: bidirectional streams over HTTP/1.1 (no implementation does them) and the suite's "half-duplex bidi" over HTTP/1.1, compression other than gzip, and Connect over WebSockets.

## Tested against Google's gRPC

`interop/run.sh` runs gRPC's official interoperability tests both ways: Google's Go test client against a BinX server (14 cases), and a BinX client against Google's Go test server (16 cases), including large messages, every kind of streaming, cancelling, deadlines, status messages with any characters, and custom metadata. It needs Go; CI runs it on every change.

## Testing

```sh
./test.sh
```

Every line of the package runs in the tests: 100% coverage is required. The Connect and gRPC-Web tests call every way there is (protocol, HTTP version, codec, compression), send HTTP/1.1 requests written by hand, and answer the client with fake servers that break the rules (cut bodies, broken JSON, wrong statuses, missing end messages). They include RFC 7541's examples byte for byte, raw HTTP/2 peers that break every rule on purpose, servers and clients that answer gRPC badly, TLS, and a server stopped by TERM. `tests/data/tls` holds test certificates only ([what they are](tests/data/tls/README.md)); `tests/data/make.sh` remakes the reflection descriptors with Google's protoc.

## License

Apache-2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE).
