import base64
import hmac
import ipaddress
import json
import logging
import os
import re
import signal
import socket
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from enum import Enum
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import NamedTuple
from urllib.parse import unquote, urlparse, urlsplit
from urllib.request import Request, urlopen

import dns.exception
import dns.flags
import dns.message
import dns.name
import dns.query
import dns.rcode
import dns.rdataclass
import dns.rdatatype
import dns.resolver
from eth_abi import decode, encode
from eth_account import Account
from eth_account.signers.local import LocalAccount
from eth_hash.auto import keccak
from publicsuffixlist import PublicSuffixList


def authorization_header(setting: str) -> str | None:
    if not setting:
        return None
    match setting.split():
        case [scheme, token] if scheme.lower() == "bearer":
            return "Bearer " + token
        case [scheme, credentials] if scheme.lower() == "basic" and credentials.find(":") > 0:
            return "Basic " + base64.b64encode(credentials.encode()).decode()
    raise ValueError("ORACLE_AUTH must be `bearer <token>` or `basic <user>:<password>`")


def proxy_addresses(setting: str) -> list[tuple[str, int]]:
    urls = [urlsplit("//" + entry.strip()) for entry in setting.split(",") if entry.strip()]
    if any(not url.hostname or not url.port for url in urls):
        raise ValueError("ORACLE_DNS_PROXIES must be a comma-separated list of host:port")
    return [(url.hostname, url.port) for url in urls]


RPC = os.environ.get("ORACLE_RPC", "") or "http://127.0.0.1:8545"
CHAIN_ID = int(os.environ.get("ORACLE_CHAIN_ID", "") or 1)
KEY_FILE = os.environ.get("ORACLE_KEY_FILE", "") or "/run/secrets/oracle_key"
BIND = os.environ.get("ORACLE_BIND", "") or "127.0.0.1"
PORT = int(os.environ.get("ORACLE_PORT", "") or 8001)
AUTHORIZATION = authorization_header(os.environ.get("ORACLE_AUTH", ""))
DNS_RESOLVER = os.environ.get("ORACLE_DNS_RESOLVER", "") or dns.resolver.Resolver().nameservers[0]
DNS_PROXIES = proxy_addresses(os.environ.get("ORACLE_DNS_PROXIES", ""))
DNS_TIMEOUT_S = float(os.environ.get("ORACLE_DNS_TIMEOUT", "") or 2)
POLL_S = float(os.environ.get("ORACLE_POLL", "") or 600)
LOG_FORMAT = os.environ.get("ORACLE_LOG_FORMAT", "") or "text"
LOG_LEVEL = os.environ.get("ORACLE_LOG_LEVEL", "") or "info"

CONTRACT = bytes(20)
SIGNER: LocalAccount | None = None

DNS_PORT = 53
DNS_ERRORS = (dns.exception.DNSException, OSError, EOFError)
TXT_PREFIX = "simplex-domain="
RESERVED_TLDS = ("simplex", "testing")
LABEL = re.compile(r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?")
HEX_32 = re.compile(r"[0-9a-fA-F]{64}")
PSL = PublicSuffixList(accept_unknown=False)

EIP712_DOMAIN_TYPE = keccak(b"EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
CONFIRMATION_TYPE = keccak(b"Confirmation(string domain,bytes32 token,uint64 checkedAt)")

ZERO_TOKEN = bytes(32)
DAY_S = 86400
RETRY_WAIT_S = 60
STARTUP_RETRY_MIN_S = 1
STARTUP_RETRY_MAX_S = 30
RPC_TIMEOUT_S = 10
RPC_HEADERS = {"Content-Type": "application/json", "User-Agent": "web-domains-oracle/1.0"}
GAS_HEADROOM = 300_000
TX_TIMEOUT_S = 600
RECEIPT_POLL_S = 2


LOGGER = logging.getLogger("web_domains_oracle")
LEVEL_NAMES = {logging.DEBUG: "DEBUG", logging.INFO: "INFO", logging.WARNING: "WARN", logging.ERROR: "ERROR"}


def log_event(level: int, name: str, /, exc_info=None, **fields):
    LOGGER.log(level, name, exc_info=exc_info, extra={"fields": fields})


def _log_time(record: logging.LogRecord) -> str:
    return datetime.fromtimestamp(record.created, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _log_value(value) -> str:
    if value is None:
        return "-"
    s = str(value)
    if not s or any(c in s for c in ' ="\\') or not s.isprintable():
        return json.dumps(s)
    return s


class TextFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        level = LEVEL_NAMES.get(record.levelno, record.levelname)
        line = f"{_log_time(record)} {level:<5} {record.getMessage()}"
        fields = " ".join(f"{k}={_log_value(v)}" for k, v in getattr(record, "fields", {}).items())
        if fields:
            line += "  " + fields
        if record.exc_info:
            line += "\n" + self.formatException(record.exc_info)
        return line


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        out = {
            "time": _log_time(record),
            "level": LEVEL_NAMES.get(record.levelno, record.levelname).lower(),
            "event": record.getMessage(),
            **getattr(record, "fields", {}),
        }
        if record.exc_info:
            out["exception"] = self.formatException(record.exc_info)
        return json.dumps(out, default=str)


def setup_logging(stream=None):
    if LOG_FORMAT not in ("text", "json"):
        raise ValueError(f"ORACLE_LOG_FORMAT must be text or json, not {LOG_FORMAT!r}")
    level = logging.getLevelName(LOG_LEVEL.upper())
    if not isinstance(level, int):
        raise ValueError(f"ORACLE_LOG_LEVEL must be debug, info, warning or error, not {LOG_LEVEL!r}")
    handler = logging.StreamHandler(stream or sys.stderr)
    handler.setFormatter(JsonFormatter() if LOG_FORMAT == "json" else TextFormatter())
    LOGGER.handlers[:] = [handler]
    LOGGER.setLevel(level)
    LOGGER.propagate = False


def hex_of(data: bytes) -> str:
    return "0x" + bytes(data).hex()


def parallel(fn, items: list) -> list:
    if not items:
        return []
    with ThreadPoolExecutor(max_workers=len(items)) as pool:
        return list(pool.map(fn, items))


class Check(Enum):
    FOUND = "found"
    INVALID_DOMAIN = "invalidDomain"
    NOT_REGISTRABLE = "notRegistrable"
    NO_NAME_SERVERS = "noNameServers"
    TOKEN_NOT_FOUND = "tokenNotFound"
    DNS_UNAVAILABLE = "dnsUnavailable"


def check(domain: str, token: bytes) -> Check:
    if not valid_domain(domain):
        return Check.INVALID_DOMAIN
    if PSL.privatesuffix(domain) != domain:
        return Check.NOT_REGISTRABLE
    return combined(parallel(lambda proxy: check_from(proxy, domain, token), [None, *DNS_PROXIES]))


def valid_domain(domain: str) -> bool:
    labels = domain.split(".")
    return (
        len(domain) <= 253
        and len(labels) > 1
        and labels[-1] not in RESERVED_TLDS
        and all(LABEL.fullmatch(label) and not label.startswith("xn--") for label in labels)
    )


def combined(checks: list[Check]) -> Check:
    absent = [c for c in checks if c not in (Check.FOUND, Check.DNS_UNAVAILABLE)]
    if absent:
        return absent[0]
    return Check.FOUND if all(c is Check.FOUND for c in checks) else Check.DNS_UNAVAILABLE


def check_from(proxy: tuple[str, int] | None, domain: str, token: bytes) -> Check:
    servers = name_servers(proxy, domain)
    if isinstance(servers, Check):
        return servers
    name = dns.name.from_text("_simplex." + domain)
    answers = [values for values in parallel(lambda server: txt_values(proxy, name, server), servers) if values is not None]
    if not answers:
        return Check.DNS_UNAVAILABLE
    expected = (TXT_PREFIX + token.hex()).encode()
    return Check.FOUND if all(expected in values for values in answers) else Check.TOKEN_NOT_FOUND


def name_servers(proxy: tuple[str, int] | None, domain: str) -> list[str] | Check:
    try:
        response = exchange(dns.message.make_query(domain, dns.rdatatype.NS), DNS_RESOLVER, proxy)
    except DNS_ERRORS:
        return Check.DNS_UNAVAILABLE
    if response.rcode() not in (dns.rcode.NOERROR, dns.rcode.NXDOMAIN):
        return Check.DNS_UNAVAILABLE
    ns_records = response.get_rrset(response.answer, dns.name.from_text(domain), dns.rdataclass.IN, dns.rdatatype.NS)
    if ns_records is None:
        return Check.NO_NAME_SERVERS
    lookups = [(record.target, rdtype) for record in ns_records for rdtype in (dns.rdatatype.A, dns.rdatatype.AAAA)]
    servers = [address for addresses in parallel(lambda lookup: addresses_of(proxy, *lookup), lookups) for address in addresses]
    return servers or Check.DNS_UNAVAILABLE


def addresses_of(proxy: tuple[str, int] | None, host: dns.name.Name, rdtype: dns.rdatatype.RdataType) -> list[str]:
    try:
        response = exchange(dns.message.make_query(host, rdtype), DNS_RESOLVER, proxy)
    except DNS_ERRORS:
        return []
    return [rdata.address for rrset in response.answer if rrset.rdtype == rdtype for rdata in rrset]


def txt_values(proxy: tuple[str, int] | None, name: dns.name.Name, server: str) -> set[bytes] | None:
    try:
        response = exchange(dns.message.make_query(name, dns.rdatatype.TXT, flags=0), server, proxy)
    except DNS_ERRORS:
        return None
    if not response.flags & dns.flags.AA or response.rcode() not in (dns.rcode.NOERROR, dns.rcode.NXDOMAIN):
        return None
    txt = response.get_rrset(response.answer, name, dns.rdataclass.IN, dns.rdatatype.TXT)
    return {b"".join(rdata.strings) for rdata in txt or []}


def exchange(query: dns.message.Message, server: str, proxy: tuple[str, int] | None) -> dns.message.Message:
    if proxy is None:
        return dns.query.tcp(query, server, timeout=DNS_TIMEOUT_S, port=DNS_PORT)
    with socks_connection(proxy, server) as sock:
        return dns.query.tcp(query, server, timeout=DNS_TIMEOUT_S, sock=sock)


def socks_connection(proxy: tuple[str, int], server: str) -> socket.socket:
    sock = socket.create_connection(proxy, timeout=DNS_TIMEOUT_S)
    try:
        address = ipaddress.ip_address(server)
        sock.sendall(b"\x05\x01\x00")
        if receive(sock, 2) != b"\x05\x00":
            raise ConnectionError("the SOCKS5 proxy requires authentication")
        address_type = b"\x01" if address.version == 4 else b"\x04"
        sock.sendall(b"\x05\x01\x00" + address_type + address.packed + DNS_PORT.to_bytes(2, "big"))
        reply = receive(sock, 4)
        bound_length = {1: 4, 4: 16}.get(reply[3])
        if reply[1] != 0 or bound_length is None:
            raise ConnectionError(f"the SOCKS5 proxy did not connect: reply {reply[1]}, address type {reply[3]}")
        receive(sock, bound_length + 2)
    except BaseException:
        sock.close()
        raise
    sock.setblocking(False)
    return sock


def receive(sock: socket.socket, size: int) -> bytes:
    data = b""
    while len(data) < size:
        chunk = sock.recv(size - len(data))
        if not chunk:
            raise ConnectionError("the SOCKS5 proxy closed the connection")
        data += chunk
    return data


def confirmation_digest(domain: str, token: bytes, checked_at: int) -> bytes:
    separator = keccak(
        encode(
            ["bytes32", "bytes32", "bytes32", "uint256", "address"],
            [EIP712_DOMAIN_TYPE, keccak(b"WebDomains"), keccak(b"1"), CHAIN_ID, CONTRACT],
        )
    )
    confirmation = keccak(
        encode(
            ["bytes32", "bytes32", "bytes32", "uint64"],
            [CONFIRMATION_TYPE, keccak(domain.encode()), token, checked_at],
        )
    )
    return keccak(b"\x19\x01" + separator + confirmation)


def confirmation(domain: str, token: bytes) -> dict:
    result = check(domain, token)
    if result is not Check.FOUND:
        return {"type": "refused", "reason": result.value}
    checked_at = chain_now()
    signed = SIGNER.unsafe_sign_hash(confirmation_digest(domain, token, checked_at))
    return {
        "type": "confirmed",
        "domain": domain,
        "token": hex_of(token),
        "checkedAt": checked_at,
        "signature": hex_of(signed.signature),
    }


def rpc(method: str, params: list):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    with urlopen(Request(RPC, body, RPC_HEADERS), timeout=RPC_TIMEOUT_S) as response:
        answer = json.load(response)
    if "error" in answer:
        raise RuntimeError(answer["error"])
    return answer["result"]


def calldata(function: str, *args) -> bytes:
    types = function[function.index("(") + 1 : -1]
    return keccak(function.encode())[:4] + encode(types.split(",") if types else [], args)


def read(function: str, returns: list[str], *args) -> tuple:
    result = rpc("eth_call", [{"to": hex_of(CONTRACT), "data": hex_of(calldata(function, *args))}, "latest"])
    return decode(returns, bytes.fromhex(result.removeprefix("0x")))


def chain_now() -> int:
    return int(rpc("eth_getBlockByNumber", ["latest", False])["timestamp"], 16)


def oracle_index() -> int | None:
    [signers] = read("oracles()", ["address[2]"])
    return next((i for i, signer in enumerate(signers) if signer == SIGNER.address.lower()), None)


def confirmed_at() -> tuple[int, int]:
    [times] = read("confirmedAt()", ["uint64[2]"])
    return times


def transact(data: bytes) -> dict:
    call = {"from": SIGNER.address, "to": hex_of(CONTRACT), "data": hex_of(data)}
    priority_fee = int(rpc("eth_maxPriorityFeePerGas", []), 16)
    base_fee = int(rpc("eth_getBlockByNumber", ["latest", False])["baseFeePerGas"], 16)
    signed = SIGNER.sign_transaction(
        {
            "type": 2,
            "chainId": CHAIN_ID,
            "nonce": int(rpc("eth_getTransactionCount", [SIGNER.address, "pending"]), 16),
            "to": CONTRACT,
            "data": data,
            "value": 0,
            "gas": int(rpc("eth_estimateGas", [call]), 16) + GAS_HEADROOM,
            "maxPriorityFeePerGas": priority_fee,
            "maxFeePerGas": 2 * base_fee + priority_fee,
        }
    )
    tx = rpc("eth_sendRawTransaction", [hex_of(signed.raw_transaction)])
    deadline = time.monotonic() + TX_TIMEOUT_S
    while (receipt := rpc("eth_getTransactionReceipt", [tx])) is None:
        if time.monotonic() > deadline:
            raise TimeoutError(f"transaction {tx} was not included in {TX_TIMEOUT_S} s")
        time.sleep(RECEIPT_POLL_S)
    if receipt["status"] != "0x1":
        raise RuntimeError(f"transaction {tx} reverted")
    return receipt


class RecordToken(NamedTuple):
    node: bytes
    domain: str
    token: bytes
    pending: bool


def record_tokens(oracle: int) -> list[RecordToken]:
    [count] = read("domainCount()", ["uint256"])
    tokens = []
    for index in range(count):
        node, domain, token, pending_token, withdrawn_at = read(
            "domainAt(uint256)", ["bytes32", "string", "bytes32", "bytes32", "uint64[2]"], index
        )
        if withdrawn_at[oracle]:
            token = ZERO_TOKEN
        tokens += [
            RecordToken(node, domain, t, pending)
            for t, pending in ((token, False), (pending_token, True))
            if t != ZERO_TOKEN
        ]
    return tokens


def must_withdraw(entry: RecordToken, result: Check) -> bool:
    if entry.pending:
        return result is not Check.FOUND
    return result not in (Check.FOUND, Check.DNS_UNAVAILABLE)


def run_daily(oracle: int):
    checks = {entry: check(entry.domain, entry.token) for entry in record_tokens(oracle)}
    unanswered = [entry for entry, result in checks.items() if result is Check.DNS_UNAVAILABLE]
    if unanswered:
        time.sleep(RETRY_WAIT_S)
        checks.update({entry: check(entry.domain, entry.token) for entry in unanswered})
    if checks and all(result is Check.DNS_UNAVAILABLE for result in checks.values()):
        log_event(logging.ERROR, "daily_check_unanswered", tokens=len(checks))
        return
    withdrawals = 0
    for entry, result in checks.items():
        if must_withdraw(entry, result):
            receipt = transact(calldata("withdraw(bytes32,bytes32)", entry.node, entry.token))
            withdrawals += 1
            log_event(
                logging.WARNING,
                "token_withdrawn",
                domain=entry.domain,
                token=hex_of(entry.token),
                pending=entry.pending,
                reason=result.value,
                tx=receipt["transactionHash"],
            )
        elif result is Check.DNS_UNAVAILABLE:
            log_event(logging.WARNING, "token_unchecked", domain=entry.domain, token=hex_of(entry.token))
    receipt = transact(calldata("confirmAll()"))
    log_event(logging.INFO, "confirmed", tokens=len(checks), withdrawn=withdrawals, tx=receipt["transactionHash"])


def confirm_if_due():
    index = oracle_index()
    if index is None:
        log_event(logging.WARNING, "not_an_oracle", signer=SIGNER.address)
    elif chain_now() >= confirmed_at()[index] + DAY_S:
        run_daily(index)


def confirm_daily():
    while True:
        try:
            confirm_if_due()
        except Exception as e:
            log_event(logging.ERROR, "daily_check_failed", error=type(e).__name__, message=str(e))
        time.sleep(POLL_S)


def chain_status() -> dict:
    try:
        block = rpc("eth_getBlockByNumber", ["latest", False])
        index = oracle_index()
        return {
            "blockNumber": int(block["number"], 16),
            "chainLagSeconds": int(time.time()) - int(block["timestamp"], 16),
            "confirmedAt": None if index is None else confirmed_at()[index],
        }
    except Exception:
        return {"blockNumber": None, "chainLagSeconds": None, "confirmedAt": None}


def health() -> dict:
    return {"ok": True, "signer": SIGNER.address, "contract": hex_of(CONTRACT), "chainId": CHAIN_ID, **chain_status()}


def authorized(header: str | None) -> bool:
    if AUTHORIZATION is None:
        return True
    return header is not None and hmac.compare_digest(header.encode("latin-1"), AUTHORIZATION.encode())


def confirm_response(authorization: str | None, domain: str, token: str) -> tuple[int, dict]:
    if not authorized(authorization):
        return 401, {"error": "unauthorized"}
    if not HEX_32.fullmatch(token):
        return 400, {"error": "invalidToken"}
    try:
        return 200, confirmation(domain, bytes.fromhex(token))
    except Exception as e:
        log_event(logging.WARNING, "upstream_error", error=type(e).__name__, message=str(e))
        return 502, {"error": "upstreamError"}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60

    def setup(self):
        super().setup()
        self.request.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def handle_one_request(self):
        self._started = self._sent = self._route = None
        super().handle_one_request()

    def do_GET(self):
        self._started = time.monotonic()
        if self._has_body():
            self._respond(400, {"error": "unexpectedBody"}, close=True)
            return
        match [unquote(p) for p in urlparse(self.path).path.split("/") if p]:
            case ["health"]:
                self._route = "/health"
                self._respond(200, health())
            case ["v1", "confirm", domain, token]:
                self._route = "/v1/confirm"
                self._respond(*confirm_response(self.headers.get("Authorization"), domain, token))
            case _:
                self._respond(404, {"error": "noSuchRoute"})

    def _has_body(self) -> bool:
        if self.headers.defects or self.headers.get_payload():
            return True
        if self.headers.get_all("Transfer-Encoding"):
            return True
        return any(length.strip() != "0" for length in self.headers.get_all("Content-Length") or [])

    def _respond(self, status: int, body: dict, close: bool = False):
        data = json.dumps(body, indent=2).encode()
        self._sent = len(data)
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if close:
            self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def send_error(self, code, message=None, explain=None):
        super().send_error(code, None, explain)

    def log_request(self, code="-", size="-"):
        started = self._started
        status = getattr(code, "value", code)
        log_event(
            logging.WARNING if status >= HTTPStatus.INTERNAL_SERVER_ERROR else logging.DEBUG,
            "request",
            method=getattr(self, "command", None),
            route=self._route,
            status=status,
            bytes=self._sent,
            ms=round((time.monotonic() - started) * 1000) if started else None,
        )

    def log_error(self, fmt, *args):
        message = fmt % args
        level = logging.DEBUG if message.startswith("Request timed out") else logging.WARNING
        log_event(level, "http_error", message=message)

    def log_message(self, fmt, *args):
        log_event(logging.INFO, "http", message=fmt % args)


class OracleServer(ThreadingHTTPServer):
    request_queue_size = 128

    def handle_error(self, request, client_address):
        error = sys.exc_info()[1]
        if isinstance(error, ConnectionError):
            log_event(logging.WARNING, "client_gone", error=type(error).__name__)
        else:
            log_event(logging.ERROR, "request_failed", exc_info=True)


def public_endpoint(url: str) -> str:
    parsed = urlparse(url)
    return f"{parsed.scheme}://{parsed.netloc.rpartition('@')[2]}"


def contract_address(setting: str) -> bytes:
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", setting):
        raise ValueError("ORACLE_CONTRACT must be the contract's address: 0x and 40 hex digits")
    return bytes.fromhex(setting[2:])


def read_signer(path: str) -> LocalAccount:
    with open(path) as f:
        key = f.read().strip().removeprefix("0x")
    if not HEX_32.fullmatch(key):
        raise ValueError(f"{path} must hold the signer's private key: 64 hex digits")
    return Account.from_key(bytes.fromhex(key))


def wait_for_chain() -> int:
    delay = STARTUP_RETRY_MIN_S
    while True:
        try:
            return int(rpc("eth_chainId", []), 16)
        except Exception as e:
            log_event(logging.WARNING, "node_unavailable", error=type(e).__name__, message=str(e), retry_s=delay)
        time.sleep(delay)
        delay = min(delay * 2, STARTUP_RETRY_MAX_S)


def stop_on(signum, _frame):
    log_event(logging.INFO, "stopping", signal=signal.Signals(signum).name)
    sys.exit(0)


def main():
    global CONTRACT, SIGNER
    setup_logging()
    signal.signal(signal.SIGTERM, stop_on)
    signal.signal(signal.SIGINT, stop_on)
    CONTRACT = contract_address(os.environ.get("ORACLE_CONTRACT", ""))
    SIGNER = read_signer(KEY_FILE)
    chain_id = wait_for_chain()
    if chain_id != CHAIN_ID:
        log_event(logging.ERROR, "wrong_chain", configured=CHAIN_ID, node=chain_id)
        sys.exit(1)
    threading.Thread(target=confirm_daily, daemon=True).start()
    server = OracleServer((BIND, PORT), Handler)
    log_event(
        logging.INFO,
        "listening",
        bind=BIND,
        port=PORT,
        signer=SIGNER.address,
        contract=hex_of(CONTRACT),
        chain_id=CHAIN_ID,
        rpc=public_endpoint(RPC),
        dns_resolver=DNS_RESOLVER,
        dns_proxies=",".join(f"{host}:{port}" for host, port in DNS_PROXIES) or None,
        auth=AUTHORIZATION is not None,
    )
    try:
        server.serve_forever()
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
