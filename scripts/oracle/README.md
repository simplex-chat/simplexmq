# Web domains oracle

The oracle service of the WebDomains contract, run by each of its two operators.
It answers confirmation requests: it reads a domain's `TXT` record from the domain's name servers
and signs a confirmation when the record contains the registration's token.
Every day it checks every token on chain, withdraws each failed token and confirms the rest.

| | What the oracle does |
|---|---|
| Request | `GET /v1/confirm/<domain>/<token>`: check the domain, read `_simplex.<domain>` `TXT`, answer with a signed EIP-712 `Confirmation` or a refusal and its reason |
| Daily | read every token with `domainCount()` and `domainAt(i)`, check each in DNS, send `withdraw(node, token)` for each failed token, then `confirmAll()` once |

```mermaid
sequenceDiagram
  participant S as SMP server
  participant O as Oracle
  participant D as DNS
  participant W as WebDomains
  S->>O: GET /v1/confirm/acme.com/<token>
  O->>D: NS of acme.com, addresses of each name server
  O->>D: TXT of _simplex.acme.com, at every address
  O->>W: latest block
  O-->>S: Confirmation(domain, token, checkedAt), signed
  Note over O,W: daily
  O->>W: domainCount(), domainAt(i)
  O->>D: each token
  O->>W: withdraw(node, token), for each failed token
  O->>W: confirmAll()
```

## Requirements

- Docker with Compose v2 on Linux: the service uses the host's network.
- Ethereum RPC access: an own node, such as the reth of the names resolver stack (`scripts/resolver`),
  or a provider.

## Setup

Run these steps on the oracle's host, in `scripts/oracle`.

**1. Build the image:**

```sh
docker compose build
```

**2. Generate the signer key** on this host; the key stays on it.
The first command writes the key to `oracle.key`, the second prints the signer's address:

```sh
(umask 077; docker run --rm --entrypoint python web-domains-oracle:local \
  -c 'from eth_account import Account; print(Account.create().key.hex())' > oracle.key)
docker run --rm -i --entrypoint python web-domains-oracle:local \
  -c 'import sys; from eth_account import Account; print(Account.from_key(sys.stdin.read().strip()).address)' < oracle.key
sudo chown 10002:10002 oracle.key
```

The service runs as user 10002 and reads the key from the secret `/run/secrets/oracle_key`.
Keep a copy of `oracle.key` offline.

**3. Send the signer's address to SimpleX Chat**, and only the address.
The admin Safe sets it as the operator's oracle in the contract.

**4. Fund the signer's address** with ETH.
The signer's account sends the daily `confirmAll()` and each `withdraw(node, token)`;
both calls revert for any other sender.

**5. Configure** in `.env`, copied from `.env.example` (all settings: [Configuration](#configuration)):

```sh
cp .env.example .env
```

| Setting | Value |
|---|---|
| `ORACLE_CONTRACT` | the WebDomains proxy address, from SimpleX Chat |
| `ORACLE_CHAIN_ID` | `1` for mainnet |
| `ORACLE_RPC` | the RPC URL: `http://127.0.0.1:8545` for the resolver stack's reth on this host |
| `ORACLE_AUTH` | `bearer <token>` or `basic <user>:<password>`, the credentials of confirmation requests |
| `ORACLE_DNS_RESOLVER`, `ORACLE_DNS_PROXIES` | the resolver and the networks of DNS queries ([DNS check](#dns-check)) |

**6. Run:**

```sh
docker compose up -d
docker compose logs -f oracle
```

The log line `listening` shows the signer, the contract and the chain.
The service waits for the node: it reads `eth_chainId` after 1 s, then after twice as long each time, up to 30 s.
It exits when the node's chain differs from `ORACLE_CHAIN_ID`.

**7. Verify**, here with `ORACLE_AUTH` set to `bearer <token>`:

```sh
curl -s http://127.0.0.1:8001/health | jq
curl -s -H 'Authorization: Bearer <token>' http://127.0.0.1:8001/v1/confirm/example.com/$(printf '0%.0s' $(seq 64)) | jq
# → {"type": "refused", "reason": "tokenNotFound"}
```

`confirmedAt` in `/health` is the time of the oracle's last `confirmAll()`, read on chain.
A run starts within `ORACLE_POLL` seconds after it is 24 hours old, so alert when it is older than 25 hours:
a record is verified only while each oracle's last `confirmAll()` is at most 3 days old.

**8. Connect the SMP server.**
The oracle listens only on `127.0.0.1:8001`, for the operator's SMP server on the same host.
Its route has the form of the names resolver's route that the SMP server calls
(`src/Simplex/Messaging/Server/Names/HttpResolver.hs`):
a `GET` with the query in the path, the optional `Authorization` header and a JSON answer.
The SMP command that forwards confirmation requests is added to smp-server separately.

After an update of this directory, run `docker compose up -d --build oracle`.

## HTTP API

### Confirmation: `GET /v1/confirm/<domain>/<token>`

`<token>` is the registration's token, 64 hex digits without `0x`.
When `ORACLE_AUTH` is set, the request has the `Authorization` header that an SMP server builds from the same setting:
`Bearer <token>`, or `Basic` and the base64 of `<user>:<password>`.

A confirmed token:

```json
{
  "type": "confirmed",
  "domain": "acme.com",
  "token": "0xabab…",
  "checkedAt": 1766300000,
  "signature": "0x…"
}
```

`signature` is the signer's 65-byte signature of the EIP-712 digest of
`Confirmation(string domain,bytes32 token,uint64 checkedAt)`,
with the domain `WebDomains`, version `1`, `ORACLE_CHAIN_ID` and `ORACLE_CONTRACT`:
the digest of the contract's `confirmationDigest(domain, token, checkedAt)`.
`checkedAt` is the timestamp of the latest block, read after the DNS check;
the confirmation is valid in `register`, `takeover` and `reconfirm` for one hour after `checkedAt`.

A refused token:

```json
{"type": "refused", "reason": "tokenNotFound"}
```

| `reason` | Meaning |
|---|---|
| `invalidDomain` | a domain for which the contract's `nodeOf` reverts: a label that is empty, longer than 63 characters, with a character other than a lowercase letter, a digit or a hyphen, with a hyphen first or last, or starting with `xn--`; a single label; more than 253 characters; the TLD `simplex` or `testing` |
| `notRegistrable` | not a registrable domain by the Public Suffix List: a public suffix, a subdomain, or a TLD outside the list |
| `noNameServers` | the resolver answers that the domain does not exist or has no `NS` records |
| `tokenNotFound` | an authoritative answer without the token |
| `dnsUnavailable` | the resolver failed, or no authoritative answer came from the name servers, directly or through a proxy |

| Status | Body |
|---|---|
| 200 | a confirmation or a refusal |
| 400 | `{"error": "invalidToken"}`, or `unexpectedBody` for a request with a body |
| 401 | `{"error": "unauthorized"}` |
| 404 | `{"error": "noSuchRoute"}` |
| 502 | `{"error": "upstreamError"}`: the latest block could not be read |

### Health: `GET /health`

Without credentials. `signer`, `contract` and `chainId` are the configured ones;
`blockNumber` and `chainLagSeconds` are of the latest block,
and `confirmedAt` is this oracle's last `confirmAll()`, `null` while the signer is not an oracle of the contract.
The three are `null` when the node does not answer.

## Domain check

A domain is checked as the contract's `nodeOf` checks it, then by the Public Suffix List:
it is accepted when it is its own registrable domain, as `acme.com` and `acme.co.uk`.
The list is the one of the `publicsuffixlist` package locked in `uv.lock`, both its sections;
a TLD outside the list is refused.

## DNS check

All queries are sent over TCP, with `ORACLE_DNS_TIMEOUT` seconds for each.

1. The domain's `NS` records and the `A` and `AAAA` records of each name server are read from `ORACLE_DNS_RESOLVER`.
2. `_simplex.<domain>` `TXT` is read without recursion from every address of every name server.
   Only an authoritative answer (flag `AA`, `NOERROR` or `NXDOMAIN`) is counted.
3. The token is found when at least one answer is counted and every counted answer contains a `TXT` record
   `simplex-domain=<token>`, the token in 64 lowercase hex digits; the strings of one record are joined.

With `ORACLE_DNS_PROXIES`, steps 1 to 3 are also made through each SOCKS5 proxy, from its network.
The token is found only when it is found directly and through every proxy;
with an authoritative answer without the token, directly or through any proxy, the result is `tokenNotFound`.
`ORACLE_DNS_RESOLVER` is then a resolver that answers TCP queries from every proxy's network, such as `9.9.9.9`.
A proxy is any SOCKS5 server without authentication that the operator runs in another network,
such as `ssh -N -D 127.0.0.1:1080 <host in another network>` on the oracle's host.

## Daily confirmation

At startup and then every `ORACLE_POLL` seconds, the oracle reads its index in `oracles()`,
its last `confirmAll()` in `confirmedAt()` and the latest block.
A run starts when the latest block is at least 24 hours after this oracle's last `confirmAll()`, and at once when it has none.
While the signer is not one of `oracles()`, each poll logs `not_an_oracle`.

1. Every nonzero token of `domainAt(i)`, for `i` below `domainCount()`, is checked as a request is: the current token and the pending token.
   `domainAt(i)` gives the current token while the record is registered, up to the end of its grace period.
   A current token that this oracle has withdrawn, by its entry in `withdrawnAt`, is skipped until `reconfirm` clears it.
2. The tokens with `dnsUnavailable` are checked again after 60 s.
3. When the run has tokens and every check is `dnsUnavailable`, nothing is sent; the run is made again at the next poll.
4. `withdraw(node, token)` is sent for each failed token:
   a current token with a reason other than `dnsUnavailable`, and a pending token with any reason.
   A current token with `dnsUnavailable` is logged as `token_unchecked`.
5. `confirmAll()` is sent once, after every withdrawal is included in a block.
   A pending registration or takeover is applied only after both oracles' `confirmAll()` at or after its `effectiveAt`,
   so a withdrawal sent after the run's `confirmAll()` would not stop it.
   When a withdrawal reverts or is not included within 600 s, the run ends without `confirmAll()`
   and is made again at the next poll.

Transactions are EIP-1559, signed by the signer,
with the nonce of `eth_getTransactionCount(<signer>, "pending")`,
a gas limit of the node's estimate plus 300000,
and a maximum fee of twice the latest base fee plus the node's `eth_maxPriorityFeePerGas`.
The oracle waits up to 600 s for each receipt.

## Configuration

Set in `.env` for docker compose, or in the environment of a direct run.
An unset or empty setting takes its default.

| Variable | Default | Meaning |
|---|---|---|
| `ORACLE_CONTRACT` | required | the WebDomains proxy address |
| `ORACLE_CHAIN_ID` | `1` | the chain id of the EIP-712 domain and of transactions |
| `ORACLE_RPC` | `http://127.0.0.1:8545` | JSON-RPC endpoint |
| `ORACLE_KEY_FILE` | `/run/secrets/oracle_key` | the file of the signer's private key, 64 hex digits with or without `0x`; read once at startup |
| `ORACLE_BIND` | `127.0.0.1` | listen address |
| `ORACLE_PORT` | `8001` | listen port; the image's health check calls 8001 |
| `ORACLE_AUTH` | unset | `bearer <token>` or `basic <user>:<password>`, as the SMP server's `resolver_auth` |
| `ORACLE_DNS_RESOLVER` | the first name server of `/etc/resolv.conf` | resolver of `NS`, `A` and `AAAA` records |
| `ORACLE_DNS_PROXIES` | unset | SOCKS5 proxies of further networks, comma-separated `host:port` |
| `ORACLE_DNS_TIMEOUT` | `2` | seconds for each DNS query |
| `ORACLE_POLL` | `600` | seconds between readings of the last confirmation |
| `ORACLE_LOG_FORMAT` | `text` | `text` (`key=value`) or `json`, one object per line |
| `ORACLE_LOG_LEVEL` | `info` | `debug` also logs each request |

## Logs

Each event is one line: UTC time, level, event name, then `key=value` fields.
The log of requests omits client addresses, domains and tokens;
the events of the daily run name the domains and tokens on chain.
The signer's key is not logged.

| Event | Level | Meaning |
|---|---|---|
| `listening` | info | started: address, signer, contract, chain, RPC endpoint, DNS settings |
| `node_unavailable` | warn | the node did not answer `eth_chainId` at startup; read again after `retry_s` |
| `wrong_chain` | error | the node's chain differs from `ORACLE_CHAIN_ID`; the service exits |
| `request` | debug, warn for 5xx | one answered request: route, status, size, duration |
| `upstream_error` | warn | the latest block could not be read for a confirmation; the caller got 502 |
| `token_withdrawn` | warn | `withdraw(node, token)` included: domain, token, `pending`, reason, transaction |
| `token_unchecked` | warn | a current token with `dnsUnavailable` after the second check; not withdrawn |
| `confirmed` | info | `confirmAll()` included: tokens checked, withdrawals, transaction |
| `daily_check_unanswered` | error | every check of the run was `dnsUnavailable`; nothing was sent |
| `daily_check_failed` | error | the run stopped on an error; made again at the next poll |
| `not_an_oracle` | warn | the signer is not one of the contract's `oracles()` |
| `client_gone` | warn | the caller closed the connection before the answer |
| `http_error` | warn | a malformed request; an idle keep-alive connection closed, at debug |
| `request_failed` | error | a request failed unexpectedly, with its traceback |
| `stopping` | info | stopped by a signal |

## Tests

From `scripts/oracle/service`:

```sh
uv run --frozen pytest -v
uv run --frozen ruff check .
```

DNS and the chain are replaced by fakes; the transport tests send queries over TCP to local servers,
directly and through a local SOCKS5 server.
Dependencies are locked in `uv.lock`; the Docker image installs exactly those.
