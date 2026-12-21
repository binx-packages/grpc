# grpc

[gRPC](https://grpc.io) for [BinX](https://github.com/binx-lang/compiler), written in BinX: clients and servers, unary and streaming calls, over HTTP/2 with or without TLS. It speaks to every other gRPC implementation; it's tested against Google's own Go client and server.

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
| `keepalive(every_ms, timeout_ms)` | PINGs on an idle connection; one that doesn't answer is made again |
| `connect_timeout(ms)`, `max_receive(bytes)`, `max_send(bytes)`, `compress()`, `user_agent(text)` | |
| `max_calls_per_connection(n)` | A new connection after `n` calls, so calls spread again over the servers behind one address |
| `intercept(f)`, `intercept_stream(f)` | Code around every call: tokens, logging, tracing |
| `grpc.dial_all(targets)`, `pick_first()` | Several servers: calls take turns over those that are up (round robin), or use the first that answers |

A lost connection is made again for the next call, waiting longer between failed attempts (1 s, then 1.6 times more, up to 2 minutes, as Go does). A call the server never started (its connection was closing, the server refused it) is sent again on another connection, as gRPC's transparent retry says.

**Server** (`grpc.server()` then methods and settings, then `.start(port)`, `.start_tls(port, cert, key)` or `.serve(port)`):

| Setting | What it does |
|---|---|
| `unary(method, f)`, `unary_full(method, f)`, `stream(method, f)` | The methods; `unary_full` answers with headers and trailers too |
| `client_ca(path)` | Mutual TLS: clients must show a certificate this authority signed; `Context.peer` says who it names |
| `health()` | The standard health service (`grpc.health.v1`), with `Running.set_serving` |
| `reflection(descriptors)` | Server reflection (v1 and v1alpha), so grpcurl, Postman and Evans list and call the methods |
| `max_streams(n)`, `max_receive(bytes)`, `max_send(bytes)`, `compress()` | |
| `keepalive(every_ms, timeout_ms)`, `max_idle(ms)`, `max_age(ms)`, `grace_period(ms)` | Connection lifetimes, as Go's keepalive.ServerParameters |
| `intercept(f)`, `intercept_stream(f)` | Code around every call; `Context.with(name, value)` passes values on |

`serve` stops gracefully on TERM or INT: no new calls, the ones under way finish (within the grace period). `Running.stop()` does the same from code; `stop_now()` doesn't wait.

A handler gets a `Context`: the method, the client's metadata, its deadline (`left_ms()`), the TLS client's name (`peer`), and `set_header` / `set_trailer` for a unary answer. A streaming handler's `ServerStream` has `receive`, `send`, `set_header`, `send_headers` and `set_trailer`. A handler still running at the client's deadline is stopped, and the client gets DEADLINE_EXCEEDED.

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

## Tested against Google's gRPC

`interop/run.sh` runs gRPC's official interoperability tests both ways: Google's Go test client against a BinX server (14 cases), and a BinX client against Google's Go test server (16 cases), including large messages, every kind of streaming, cancelling, deadlines, status messages with any characters, and custom metadata. It needs Go; CI runs it on every change.

## Testing

```sh
./test.sh
```

Every line of `grpc.bx`, `h2.bx` (HTTP/2) and `hpack.bx` (HTTP/2's header compression) runs in the tests: 100% coverage is required. They include RFC 7541's examples byte for byte, raw HTTP/2 peers that break every rule on purpose, servers and clients that answer gRPC badly, TLS, and a server stopped by TERM. `testdata/tls` holds test certificates only ([what they are](testdata/tls/README.md)); `testdata/make.sh` remakes the reflection descriptors with Google's protoc.

## License

Apache-2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE).
