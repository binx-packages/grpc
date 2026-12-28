# Test certificates

Copies of the BinX compiler's test certificates ([tests/tls](https://github.com/binx-lang/compiler/tree/main/tests/tls)), for this package's TLS tests only. **They protect nothing**: the private keys here are public on purpose, and the certificates are trusted only by `ca.pem`, a test certificate authority whose own private key was deleted after signing them, so nothing else can ever be signed with it. Never trust `ca.pem` outside these tests.

| File | What it is |
|---|---|
| `ca.pem` | "BinX Test CA" (valid until 2126) |
| `server.pem`, `server.key` | ECDSA P-256 certificate for `localhost` and `127.0.0.1` |
| `stranger-ca.pem` | Another certificate authority, that signed none of them |
| `client-ca.pem` | "BinX Test Client CA", for mutual TLS: signed `client.pem` only (its private key was deleted too) |
| `client.pem`, `client.key` | A client certificate for mutual TLS (`montreal-payments`), signed by `client-ca.pem` |
| `stranger-client.pem` | A client certificate (key: `client.key`) signed by another, deleted, authority: a server trusting `client-ca.pem` refuses it |
