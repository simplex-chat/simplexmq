import base64
import http.client
import io
import ipaddress
import json
import logging
import socket
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import dns.exception
import dns.flags
import dns.message
import dns.rcode
import dns.rdatatype
import dns.rrset
from eth_abi import decode, encode
from eth_account import Account
from eth_account.messages import encode_typed_data
from eth_account.typed_transactions import TypedTransaction
from eth_hash.auto import keccak
from hexbytes import HexBytes

import web_domains_oracle as oracle

KEY = bytes.fromhex("4c0883a69102937d6231471b5dbb6204fe5129617082792ae468d01a3f362318")
SIGNER = Account.from_key(KEY)
CONTRACT = bytes.fromhex("5fbdb2315678afecb367f032d93f642f64180aa3")
TOKEN = bytes.fromhex("ab" * 32)
OTHER_TOKEN = bytes.fromhex("cd" * 32)
ZERO = bytes(32)
RESOLVER = "192.0.2.1"
PROXY = ("127.0.0.1", 1080)
SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141


def proof(token: bytes) -> str:
    return f'"simplex-domain={token.hex()}"'


def typed_confirmation(domain: str, token: bytes, checked_at: int, chain_id: int = 1, contract: bytes = CONTRACT):
    return encode_typed_data(
        full_message={
            "types": {
                "EIP712Domain": [
                    {"name": "name", "type": "string"},
                    {"name": "version", "type": "string"},
                    {"name": "chainId", "type": "uint256"},
                    {"name": "verifyingContract", "type": "address"},
                ],
                "Confirmation": [
                    {"name": "domain", "type": "string"},
                    {"name": "token", "type": "bytes32"},
                    {"name": "checkedAt", "type": "uint64"},
                ],
            },
            "primaryType": "Confirmation",
            "domain": {"name": "WebDomains", "version": "1", "chainId": chain_id, "verifyingContract": "0x" + contract.hex()},
            "message": {"domain": domain, "token": token, "checkedAt": checked_at},
        }
    )


class FakeDns:
    def __init__(self):
        self.name_servers = {}
        self.addresses = {
            "ns1.host.example": ["198.51.100.1", "2001:db8::1"],
            "ns2.host.example": ["198.51.100.2"],
        }
        self.txt = {}
        self.overrides = {}
        self.queries = []
        self.lock = threading.Lock()

    def exchange(self, query, server, proxy):
        question = query.question[0]
        name = question.name.to_text(omit_final_dot=True)
        with self.lock:
            self.queries.append((proxy, server, name, question.rdtype, bool(query.flags & dns.flags.RD)))
        response = dns.message.make_response(query)
        if server == RESOLVER:
            response = self.resolve(response, question, name, proxy)
        else:
            behaviour = self.overrides.get((proxy, server), self.overrides.get(server, self.txt.get(name.removeprefix("_simplex."), [proof(TOKEN)])))
            response = self.answer(response, question, behaviour)
        return dns.message.from_wire(response.to_wire())

    def resolve(self, response, question, name, proxy):
        if self.overrides.get((proxy, RESOLVER)) == "timeout":
            raise dns.exception.Timeout
        if question.rdtype == dns.rdatatype.NS:
            hosts = self.name_servers.get(name, ["ns1.host.example", "ns2.host.example"])
            if hosts == "nxdomain":
                response.set_rcode(dns.rcode.NXDOMAIN)
            elif hosts == "servfail":
                response.set_rcode(dns.rcode.SERVFAIL)
            elif hosts:
                response.answer.append(dns.rrset.from_text(question.name, 300, "IN", "NS", *(h + "." for h in hosts)))
            return response
        version = 4 if question.rdtype == dns.rdatatype.A else 6
        addresses = [a for a in self.addresses.get(name, []) if ipaddress.ip_address(a).version == version]
        if addresses:
            response.answer.append(dns.rrset.from_text(question.name, 300, "IN", question.rdtype, *addresses))
        return response

    def answer(self, response, question, behaviour):
        match behaviour:
            case "timeout":
                raise dns.exception.Timeout
            case "refused":
                response.set_rcode(dns.rcode.REFUSED)
            case "nxdomain":
                response.flags |= dns.flags.AA
                response.set_rcode(dns.rcode.NXDOMAIN)
            case "unauthoritative":
                response.answer.append(dns.rrset.from_text(question.name, 300, "IN", "TXT", proof(OTHER_TOKEN)))
            case texts:
                response.flags |= dns.flags.AA
                if texts:
                    response.answer.append(dns.rrset.from_text(question.name, 300, "IN", "TXT", *texts))
        return response

    def txt_queries(self):
        return [q for q in self.queries if q[3] == dns.rdatatype.TXT]


def selector(function: str) -> bytes:
    return keccak(function.encode())[:4]


class FakeChain:
    def __init__(self):
        self.now = 1_766_300_000
        self.oracles = [SIGNER.address.lower(), "0x" + "22" * 20]
        self.confirmed = [0, 0]
        self.records = []
        self.sent = []
        self.reverting = set()
        self.receipts = {}
        self.lock = threading.Lock()

    def rpc(self, method, params):
        match method:
            case "eth_chainId":
                return hex(1)
            case "eth_getBlockByNumber":
                return {"number": hex(100), "timestamp": hex(self.now), "baseFeePerGas": hex(10**9)}
            case "eth_call":
                return "0x" + self.call(bytes.fromhex(params[0]["data"][2:])).hex()
            case "eth_estimateGas":
                return hex(50_000)
            case "eth_maxPriorityFeePerGas":
                return hex(10**8)
            case "eth_getTransactionCount":
                return hex(len(self.sent))
            case "eth_sendRawTransaction":
                return self.send(HexBytes(params[0]))
            case "eth_getTransactionReceipt":
                return self.receipts[params[0]]
        raise RuntimeError({"code": -32601, "message": f"{method} is not served"})

    def call(self, data: bytes) -> bytes:
        function, args = data[:4], data[4:]
        if function == selector("domainCount()"):
            return encode(["uint256"], [len(self.records)])
        if function == selector("domainAt(uint256)"):
            [index] = decode(["uint256"], args)
            return encode(["bytes32", "string", "bytes32", "bytes32", "uint64[2]"], self.records[index])
        if function == selector("oracles()"):
            return encode(["address[2]"], [self.oracles])
        if function == selector("confirmedAt()"):
            return encode(["uint64[2]"], [self.confirmed])
        raise RuntimeError("execution reverted")

    def send(self, raw: HexBytes) -> str:
        tx = TypedTransaction.from_bytes(raw).as_dict()
        function, args = tx["data"][:4], tx["data"][4:]
        name = "withdraw" if function == selector("withdraw(bytes32,bytes32)") else "confirmAll"
        with self.lock:
            self.sent.append({"function": name, "args": decode(["bytes32", "bytes32"], args) if args else (), "tx": tx, "from": Account.recover_transaction(raw)})
            if name == "confirmAll" and name not in self.reverting:
                self.confirmed[0] = self.now
        tx_hash = "0x" + keccak(bytes(raw)).hex()
        self.receipts[tx_hash] = {"transactionHash": tx_hash, "status": "0x0" if name in self.reverting else "0x1"}
        return tx_hash

    def calls(self):
        return [(s["function"], s["args"]) for s in self.sent]


class OracleTestCase(unittest.TestCase):
    def setUp(self):
        self.dns = FakeDns()
        self.chain = FakeChain()
        settings = {
            "CONTRACT": CONTRACT,
            "SIGNER": SIGNER,
            "CHAIN_ID": 1,
            "AUTHORIZATION": None,
            "DNS_RESOLVER": RESOLVER,
            "DNS_PROXIES": [],
            "RETRY_WAIT_S": 0,
            "exchange": self.dns.exchange,
            "rpc": self.chain.rpc,
        }
        for name, value in settings.items():
            patcher = mock.patch.object(oracle, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)


class DomainTests(OracleTestCase):
    def test_registrable_domains_are_checked_in_dns(self):
        for domain in ("acme.com", "acme.co.uk", "a-b.io", "123.com", "x.org", "alice.github.io"):
            with self.subTest(domain=domain):
                self.assertIs(oracle.check(domain, TOKEN), oracle.Check.FOUND)

    def test_a_domain_the_contract_refuses_is_refused(self):
        for domain in (
            "ACME.com",
            "acme.com.",
            ".acme.com",
            "acme..com",
            "-acme.com",
            "acme-.com",
            "acme_x.com",
            "xn--80ak6aa92e.com",
            "acme.xn--p1ai",
            "аcme.com",
            "a" * 64 + ".com",
            ".".join(["a" * 63] * 4) + ".com",
            "com",
            "acme.simplex",
            "acme.testing",
            "acme.com/x",
        ):
            with self.subTest(domain=domain):
                self.assertIs(oracle.check(domain, TOKEN), oracle.Check.INVALID_DOMAIN)

    def test_a_public_suffix_or_a_subdomain_is_not_registrable(self):
        for domain in ("co.uk", "github.io", "www.acme.com", "shop.acme.co.uk", "acme.unknowntld", "acme.local"):
            with self.subTest(domain=domain):
                self.assertIs(oracle.check(domain, TOKEN), oracle.Check.NOT_REGISTRABLE)

    def test_a_refused_domain_is_not_looked_up(self):
        oracle.check("www.acme.com", TOKEN)
        oracle.check("acme.simplex", TOKEN)
        self.assertEqual(self.dns.queries, [])


class DnsCheckTests(OracleTestCase):
    def test_the_token_is_read_from_every_address_of_every_name_server(self):
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.FOUND)
        self.assertEqual(
            sorted(q for q in self.dns.queries if q[1] == RESOLVER),
            sorted(
                [
                    (None, RESOLVER, "acme.com", dns.rdatatype.NS, True),
                    (None, RESOLVER, "ns1.host.example", dns.rdatatype.A, True),
                    (None, RESOLVER, "ns1.host.example", dns.rdatatype.AAAA, True),
                    (None, RESOLVER, "ns2.host.example", dns.rdatatype.A, True),
                    (None, RESOLVER, "ns2.host.example", dns.rdatatype.AAAA, True),
                ]
            ),
        )
        self.assertEqual(
            sorted(self.dns.txt_queries()),
            sorted((None, server, "_simplex.acme.com", dns.rdatatype.TXT, False) for server in ("198.51.100.1", "2001:db8::1", "198.51.100.2")),
        )

    def test_a_name_server_without_the_token_fails_the_check(self):
        self.dns.overrides["2001:db8::1"] = [proof(OTHER_TOKEN)]
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.TOKEN_NOT_FOUND)

    def test_an_empty_answer_or_a_missing_name_fails_the_check(self):
        for behaviour in ([], "nxdomain"):
            with self.subTest(behaviour=behaviour):
                self.dns.txt["acme.com"] = behaviour
                self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.TOKEN_NOT_FOUND)

    def test_the_token_is_found_beside_other_records_and_in_split_strings(self):
        self.dns.txt["acme.com"] = ['"v=spf1 -all"', f'"simplex-domain=" "{TOKEN.hex()[:20]}" "{TOKEN.hex()[20:]}"']
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.FOUND)

    def test_the_token_is_matched_exactly(self):
        for text in (f'"simplex-domain={TOKEN.hex().upper()}"', f'"simplex-domain=0x{TOKEN.hex()}"', f'"simplex-domain={TOKEN.hex()} "'):
            with self.subTest(text=text):
                self.dns.txt["acme.com"] = [text]
                self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.TOKEN_NOT_FOUND)

    def test_a_domain_without_name_servers_fails_the_check(self):
        for hosts in ("nxdomain", []):
            with self.subTest(hosts=hosts):
                self.dns.name_servers["acme.com"] = hosts
                self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.NO_NAME_SERVERS)

    def test_name_servers_that_do_not_answer_leave_the_check_unanswered(self):
        for server in ("198.51.100.1", "2001:db8::1", "198.51.100.2"):
            self.dns.overrides[server] = "timeout"
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.DNS_UNAVAILABLE)

    def test_a_resolver_that_fails_leaves_the_check_unanswered(self):
        self.dns.name_servers["acme.com"] = "servfail"
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.DNS_UNAVAILABLE)

    def test_name_servers_without_addresses_leave_the_check_unanswered(self):
        self.dns.addresses.clear()
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.DNS_UNAVAILABLE)

    def test_only_authoritative_answers_count(self):
        self.dns.overrides["198.51.100.1"] = "refused"
        self.dns.overrides["2001:db8::1"] = "unauthoritative"
        self.dns.overrides["198.51.100.2"] = "timeout"
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.DNS_UNAVAILABLE)
        del self.dns.overrides["198.51.100.2"]
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.FOUND)


class ProxyCheckTests(OracleTestCase):
    def setUp(self):
        super().setUp()
        patcher = mock.patch.object(oracle, "DNS_PROXIES", [PROXY])
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_the_check_is_made_directly_and_through_each_proxy(self):
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.FOUND)
        self.assertEqual({q[0] for q in self.dns.queries}, {None, PROXY})
        self.assertEqual(
            sorted(q[1] for q in self.dns.queries if q[0] == PROXY),
            sorted([RESOLVER] * 5 + ["198.51.100.1", "2001:db8::1", "198.51.100.2"]),
        )

    def test_a_network_that_sees_no_token_fails_the_check(self):
        self.dns.overrides[(PROXY, "198.51.100.2")] = [proof(OTHER_TOKEN)]
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.TOKEN_NOT_FOUND)

    def test_a_network_without_answers_leaves_the_check_unanswered(self):
        self.dns.overrides[(PROXY, RESOLVER)] = "timeout"
        self.assertIs(oracle.check("acme.com", TOKEN), oracle.Check.DNS_UNAVAILABLE)


class ConfirmationTests(OracleTestCase):
    def test_the_digest_is_the_known_vector(self):
        self.assertEqual(
            oracle.confirmation_digest("acme.co.uk", TOKEN, 1766300000).hex(),
            "33776a49dd9984bb3c2273f62f956f8b0e3342cb9f60d36c549c1acca62a5457",
        )

    def test_the_signature_is_the_known_vector(self):
        signature = SIGNER.unsafe_sign_hash(oracle.confirmation_digest("acme.co.uk", TOKEN, 1766300000)).signature
        self.assertEqual(
            bytes(signature).hex(),
            "0cf5e84d42e246a5610ffc839827beeee542eb1dc00b6335dec8580c65edf7ac"
            "093bdc41bff9b9ee8b5cc131fb7ef02cdd886505f9f4db81e12d38a5175316a31c",
        )

    def test_the_digest_is_the_eip712_digest_of_the_confirmation(self):
        for domain, token, checked_at, chain_id, contract in (
            ("acme.com", TOKEN, 1, 1, CONTRACT),
            ("acme.co.uk", OTHER_TOKEN, 2**64 - 1, 31337, bytes.fromhex("e7f1725e7734ce288f8367e1bb143e90bb3f0512")),
        ):
            with self.subTest(domain=domain), mock.patch.object(oracle, "CHAIN_ID", chain_id), mock.patch.object(oracle, "CONTRACT", contract):
                signable = typed_confirmation(domain, token, checked_at, chain_id, contract)
                self.assertEqual(
                    oracle.confirmation_digest(domain, token, checked_at),
                    keccak(b"\x19" + signable.version + signable.header + signable.body),
                )

    def test_the_signature_recovers_to_the_signer_in_the_form_the_contract_accepts(self):
        answer = oracle.confirmation("acme.com", TOKEN)
        signature = bytes.fromhex(answer["signature"][2:])
        self.assertEqual(
            Account.recover_message(typed_confirmation("acme.com", TOKEN, answer["checkedAt"]), signature=signature),
            SIGNER.address,
        )
        self.assertEqual(len(signature), 65)
        self.assertIn(signature[64], (27, 28))
        self.assertLessEqual(int.from_bytes(signature[32:64], "big"), SECP256K1_N // 2)

    def test_a_confirmation_is_dated_by_the_latest_block(self):
        answer = oracle.confirmation("acme.com", TOKEN)
        self.assertEqual(
            answer,
            {
                "type": "confirmed",
                "domain": "acme.com",
                "token": "0x" + TOKEN.hex(),
                "checkedAt": self.chain.now,
                "signature": answer["signature"],
            },
        )

    def test_a_failed_check_is_a_refusal_with_its_reason(self):
        self.dns.txt["acme.com"] = [proof(OTHER_TOKEN)]
        self.assertEqual(oracle.confirmation("acme.com", TOKEN), {"type": "refused", "reason": "tokenNotFound"})
        self.assertEqual(oracle.confirmation("co.uk", TOKEN), {"type": "refused", "reason": "notRegistrable"})


class DailyCheckTests(OracleTestCase):
    def record(self, domain, token=ZERO, pending=ZERO, withdrawn_at=(0, 0)):
        node = keccak(domain.encode())
        self.chain.records.append((node, domain, token, pending, list(withdrawn_at)))
        return node

    def test_failed_tokens_are_withdrawn_before_the_confirmation(self):
        self.record("ok.com", TOKEN)
        gone = self.record("gone.com", TOKEN)
        new = self.record("new.com", pending=TOKEN)
        self.record("flaky.com", TOKEN)
        waiting = self.record("waiting.com", pending=OTHER_TOKEN)
        moving = self.record("moving.com", TOKEN, OTHER_TOKEN)
        self.dns.txt.update(
            {
                "gone.com": [proof(OTHER_TOKEN)],
                "new.com": [],
                "flaky.com": "timeout",
                "waiting.com": "timeout",
                "moving.com": [proof(OTHER_TOKEN)],
            }
        )
        with self.assertLogs("web_domains_oracle", "INFO") as logs:
            oracle.run_daily(0)
        self.assertEqual(
            self.chain.calls(),
            [
                ("withdraw", (gone, TOKEN)),
                ("withdraw", (new, TOKEN)),
                ("withdraw", (waiting, OTHER_TOKEN)),
                ("withdraw", (moving, TOKEN)),
                ("confirmAll", ()),
            ],
        )
        events = [(r.getMessage(), r.fields.get("domain")) for r in logs.records]
        self.assertIn(("token_unchecked", "flaky.com"), events)
        self.assertEqual(events[-1], ("confirmed", None))

    def test_a_token_this_oracle_withdrew_is_not_checked_again(self):
        self.record("withdrawn.com", TOKEN, withdrawn_at=(self.chain.now, 0))
        other = self.record("other.com", TOKEN, withdrawn_at=(0, self.chain.now))
        moving = self.record("moving.com", TOKEN, OTHER_TOKEN, withdrawn_at=(self.chain.now, 0))
        self.dns.txt.update({"withdrawn.com": [], "other.com": [], "moving.com": []})
        oracle.run_daily(0)
        self.assertEqual(
            self.chain.calls(),
            [("withdraw", (other, TOKEN)), ("withdraw", (moving, OTHER_TOKEN)), ("confirmAll", ())],
        )
        self.assertNotIn("_simplex.withdrawn.com", [q[2] for q in self.dns.txt_queries()])
        self.assertIn("_simplex.other.com", [q[2] for q in self.dns.txt_queries()])

    def test_an_unanswered_check_is_made_again_before_any_transaction(self):
        self.record("ok.com", TOKEN)
        node = self.record("flaky.com", pending=TOKEN)
        self.dns.txt["flaky.com"] = "timeout"
        with mock.patch.object(oracle.time, "sleep", side_effect=lambda _: self.dns.txt.pop("flaky.com")) as sleep:
            oracle.run_daily(0)
        sleep.assert_called_once_with(oracle.RETRY_WAIT_S)
        self.assertEqual(self.chain.calls(), [("confirmAll", ())])
        self.dns.txt["flaky.com"] = "timeout"
        self.chain.sent.clear()
        oracle.run_daily(0)
        self.assertEqual(self.chain.calls(), [("withdraw", (node, TOKEN)), ("confirmAll", ())])

    def test_a_run_without_any_answer_sends_nothing(self):
        self.record("a.com", TOKEN)
        self.record("b.com", pending=TOKEN)
        self.dns.txt.update({"a.com": "timeout", "b.com": "timeout"})
        with self.assertLogs("web_domains_oracle", "ERROR") as logs:
            oracle.run_daily(0)
        self.assertEqual(self.chain.sent, [])
        self.assertEqual([r.getMessage() for r in logs.records], ["daily_check_unanswered"])

    def test_an_empty_registry_is_confirmed(self):
        oracle.run_daily(0)
        self.assertEqual(self.chain.calls(), [("confirmAll", ())])

    def test_a_failed_withdrawal_stops_the_run_before_the_confirmation(self):
        self.record("gone.com", TOKEN)
        self.dns.txt["gone.com"] = []
        self.chain.reverting.add("withdraw")
        with self.assertRaisesRegex(RuntimeError, "reverted"):
            oracle.run_daily(0)
        self.assertEqual([c[0] for c in self.chain.calls()], ["withdraw"])

    def test_transactions_are_signed_by_the_oracle_for_the_contract(self):
        oracle.run_daily(0)
        [sent] = self.chain.sent
        tx = sent["tx"]
        self.assertEqual(sent["from"], SIGNER.address)
        self.assertEqual(
            (tx["type"], tx["chainId"], tx["to"], tx["nonce"], tx["value"], tx["data"]),
            (2, 1, CONTRACT, 0, 0, selector("confirmAll()")),
        )
        self.assertEqual(tx["gas"], 50_000 + oracle.GAS_HEADROOM)
        self.assertEqual((tx["maxPriorityFeePerGas"], tx["maxFeePerGas"]), (10**8, 2 * 10**9 + 10**8))

    def test_the_run_starts_a_day_after_the_last_confirmation(self):
        self.chain.confirmed = [self.chain.now - oracle.DAY_S + 1, 0]
        oracle.confirm_if_due()
        self.assertEqual(self.chain.sent, [])
        self.chain.confirmed = [self.chain.now - oracle.DAY_S, 0]
        oracle.confirm_if_due()
        self.assertEqual(self.chain.calls(), [("confirmAll", ())])
        oracle.confirm_if_due()
        self.assertEqual(self.chain.calls(), [("confirmAll", ())])

    def test_the_oracle_confirms_at_its_own_index(self):
        self.chain.oracles.reverse()
        self.chain.confirmed = [0, self.chain.now]
        oracle.confirm_if_due()
        self.assertEqual(self.chain.sent, [])

    def test_a_signer_that_is_not_an_oracle_sends_nothing(self):
        self.chain.oracles = ["0x" + "11" * 20, "0x" + "22" * 20]
        with self.assertLogs("web_domains_oracle", "WARNING") as logs:
            oracle.confirm_if_due()
        self.assertEqual(self.chain.sent, [])
        self.assertEqual([r.getMessage() for r in logs.records], ["not_an_oracle"])


class HttpTestCase(OracleTestCase):
    def setUp(self):
        super().setUp()
        self.server = oracle.OracleServer(("127.0.0.1", 0), oracle.Handler)
        threading.Thread(target=self.server.serve_forever, args=(0.05,), daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def get(self, path, headers=None):
        url = f"http://127.0.0.1:{self.server.server_address[1]}{path}"
        try:
            with urlopen(Request(url, headers=headers or {}), timeout=5) as response:
                return response.status, json.load(response)
        except HTTPError as e:
            return e.code, json.load(e)


class ConfirmRouteTests(HttpTestCase):
    def test_a_found_token_is_confirmed(self):
        status, body = self.get(f"/v1/confirm/acme.com/{TOKEN.hex()}")
        self.assertEqual((status, body["type"], body["domain"], body["token"], body["checkedAt"]), (200, "confirmed", "acme.com", "0x" + TOKEN.hex(), self.chain.now))
        signature = bytes.fromhex(body["signature"][2:])
        self.assertEqual(Account.recover_message(typed_confirmation("acme.com", TOKEN, self.chain.now), signature=signature), SIGNER.address)

    def test_the_token_is_accepted_in_either_case(self):
        status, body = self.get(f"/v1/confirm/acme.com/{TOKEN.hex().upper()}")
        self.assertEqual((status, body["type"], body["token"]), (200, "confirmed", "0x" + TOKEN.hex()))

    def test_a_refusal_is_an_answer(self):
        self.dns.txt["acme.com"] = []
        self.assertEqual(self.get(f"/v1/confirm/acme.com/{TOKEN.hex()}"), (200, {"type": "refused", "reason": "tokenNotFound"}))
        self.assertEqual(self.get(f"/v1/confirm/ACME.com/{TOKEN.hex()}"), (200, {"type": "refused", "reason": "invalidDomain"}))

    def test_a_malformed_token_is_a_bad_request(self):
        for token in (TOKEN.hex()[:-1], "0x" + TOKEN.hex()[2:], "g" * 64, TOKEN.hex()[:32] + " " + TOKEN.hex()[33:]):
            with self.subTest(token=token):
                self.assertEqual(self.get(f"/v1/confirm/acme.com/{token.replace(' ', '%20')}"), (400, {"error": "invalidToken"}))

    def test_other_paths_are_not_found(self):
        for path in ("/v1/confirm/acme.com", f"/v1/confirm/acme.com/{TOKEN.hex()}/x", "/v2/confirm/acme.com/" + TOKEN.hex(), "/"):
            with self.subTest(path=path):
                self.assertEqual(self.get(path), (404, {"error": "noSuchRoute"}))

    def test_a_chain_that_does_not_answer_is_an_upstream_error(self):
        with mock.patch.object(oracle, "rpc", side_effect=OSError("connection refused")):
            self.assertEqual(self.get(f"/v1/confirm/acme.com/{TOKEN.hex()}"), (502, {"error": "upstreamError"}))

    def test_a_request_with_a_body_is_refused_and_the_connection_closed(self):
        with socket.create_connection(self.server.server_address, timeout=5) as sock:
            sock.sendall(f"GET /v1/confirm/acme.com/{TOKEN.hex()} HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n{{}}".encode())
            data = b""
            while chunk := sock.recv(65536):
                data += chunk
        self.assertIn(b"HTTP/1.1 400 ", data)
        self.assertIn(b"Connection: close", data)
        self.assertIn(b"unexpectedBody", data)

    def test_requests_share_one_connection(self):
        conn = http.client.HTTPConnection(*self.server.server_address, timeout=5)
        self.addCleanup(conn.close)
        sockets = []
        for _ in range(3):
            conn.request("GET", f"/v1/confirm/acme.com/{TOKEN.hex()}")
            response = conn.getresponse()
            response.read()
            sockets.append(conn.sock)
            self.assertEqual((response.version, response.status), (11, 200))
        self.assertIs(sockets[0], sockets[2])


class HealthRouteTests(HttpTestCase):
    def test_health_reports_the_signer_and_its_last_confirmation(self):
        self.chain.confirmed = [self.chain.now - 60, 0]
        self.assertEqual(
            self.get("/health"),
            (
                200,
                {
                    "ok": True,
                    "signer": SIGNER.address,
                    "contract": "0x" + CONTRACT.hex(),
                    "chainId": 1,
                    "blockNumber": 100,
                    "chainLagSeconds": mock.ANY,
                    "confirmedAt": self.chain.now - 60,
                },
            ),
        )

    def test_health_answers_while_the_chain_does_not(self):
        with mock.patch.object(oracle, "rpc", side_effect=OSError("connection refused")):
            status, body = self.get("/health")
        self.assertEqual((status, body["ok"], body["blockNumber"], body["confirmedAt"]), (200, True, None, None))


class AuthorizationTests(HttpTestCase):
    def setUp(self):
        super().setUp()
        patcher = mock.patch.object(oracle, "AUTHORIZATION", oracle.authorization_header("bearer s3cret"))
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_a_confirmation_requires_the_configured_credentials(self):
        path = f"/v1/confirm/acme.com/{TOKEN.hex()}"
        self.assertEqual(self.get(path), (401, {"error": "unauthorized"}))
        self.assertEqual(self.get(path, {"Authorization": "Bearer wrong"}), (401, {"error": "unauthorized"}))
        self.assertEqual(self.get(path, {"Authorization": "bearer s3cret"}), (401, {"error": "unauthorized"}))
        self.assertEqual(self.get(path, {"Authorization": "Bearer s3cret"})[0], 200)

    def test_basic_credentials_are_accepted_as_the_smp_server_sends_them(self):
        with mock.patch.object(oracle, "AUTHORIZATION", oracle.authorization_header("basic smp:pa:ss")):
            header = "Basic " + base64.b64encode(b"smp:pa:ss").decode()
            self.assertEqual(self.get(f"/v1/confirm/acme.com/{TOKEN.hex()}", {"Authorization": header})[0], 200)

    def test_health_requires_no_credentials(self):
        self.assertEqual(self.get("/health")[0], 200)


class SettingsTests(unittest.TestCase):
    def test_authorization_settings_take_the_smp_servers_form(self):
        self.assertIsNone(oracle.authorization_header(""))
        self.assertEqual(oracle.authorization_header("Bearer abc"), "Bearer abc")
        self.assertEqual(oracle.authorization_header("BASIC user:"), "Basic " + base64.b64encode(b"user:").decode())

    def test_a_malformed_authorization_setting_is_refused_without_its_secret(self):
        for setting in ("bearer", "bearer a b", "token s3cret", "basic :s3cret", "basic s3cret"):
            with self.subTest(setting=setting), self.assertRaises(ValueError) as raised:
                oracle.authorization_header(setting)
            self.assertNotIn("s3cret", str(raised.exception))

    def test_proxies_are_host_and_port(self):
        self.assertEqual(oracle.proxy_addresses(""), [])
        self.assertEqual(oracle.proxy_addresses("127.0.0.1:1080, [::1]:1081"), [("127.0.0.1", 1080), ("::1", 1081)])
        for setting in ("127.0.0.1", "127.0.0.1:x", ":1080"):
            with self.subTest(setting=setting), self.assertRaises(ValueError):
                oracle.proxy_addresses(setting)

    def test_the_contract_is_an_address(self):
        self.assertEqual(oracle.contract_address("0x" + CONTRACT.hex().upper()), CONTRACT)
        for setting in ("", CONTRACT.hex(), "0x" + CONTRACT.hex()[:-2]):
            with self.subTest(setting=setting), self.assertRaises(ValueError):
                oracle.contract_address(setting)


class SignerKeyTests(unittest.TestCase):
    def key_file(self, text):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        path = f"{directory}/oracle.key"
        with open(path, "w") as f:
            f.write(text)
        return path

    def test_the_key_file_holds_the_key_in_hex(self):
        for text in (KEY.hex(), "0x" + KEY.hex() + "\n"):
            with self.subTest(text=text):
                self.assertEqual(oracle.read_signer(self.key_file(text)).address, SIGNER.address)

    def test_a_malformed_key_file_is_refused_without_its_content(self):
        text = KEY.hex()[:-1] + "z"
        with self.assertRaises(ValueError) as raised:
            oracle.read_signer(self.key_file(text))
        self.assertNotIn(text, str(raised.exception))
        self.assertNotIn(KEY.hex()[:16], str(raised.exception))


class LogTests(HttpTestCase):
    def test_no_line_contains_the_key_the_requester_or_the_requested_domain(self):
        out = io.StringIO()
        with mock.patch.object(oracle, "LOG_LEVEL", "debug"):
            oracle.setup_logging(out)
        self.addCleanup(setattr, oracle.LOGGER, "propagate", True)
        self.addCleanup(oracle.LOGGER.setLevel, logging.NOTSET)
        self.addCleanup(oracle.LOGGER.handlers.clear)
        self.dns.txt["secret.com"] = []
        for path in (f"/v1/confirm/acme.com/{TOKEN.hex()}", f"/v1/confirm/secret.com/{TOKEN.hex()}", "/health", "/acme.com"):
            self.get(path, {"X-Forwarded-For": "203.0.113.7"})
        with mock.patch.object(oracle, "rpc", side_effect=OSError("connection refused")):
            self.get(f"/v1/confirm/acme.com/{TOKEN.hex()}")
        self.chain.records.append((keccak(b"gone.com"), "gone.com", OTHER_TOKEN, ZERO, [0, 0]))
        oracle.run_daily(0)
        lines = out.getvalue()
        self.assertEqual(lines.count(" request "), 5, lines)
        self.assertIn("token_withdrawn", lines)
        for secret in ("acme.com", "secret.com", TOKEN.hex(), "127.0.0.1", "203.0.113.7", KEY.hex(), KEY.hex()[:16]):
            self.assertNotIn(secret, lines)

    def test_json_lines_carry_the_event_and_its_fields(self):
        out = io.StringIO()
        with mock.patch.object(oracle, "LOG_FORMAT", "json"):
            oracle.setup_logging(out)
        self.addCleanup(setattr, oracle.LOGGER, "propagate", True)
        self.addCleanup(oracle.LOGGER.setLevel, logging.NOTSET)
        self.addCleanup(oracle.LOGGER.handlers.clear)
        oracle.log_event(logging.WARNING, "token_unchecked", domain="flaky.com")
        line = json.loads(out.getvalue())
        self.assertEqual((line["level"], line["event"], line["domain"]), ("warn", "token_unchecked", "flaky.com"))

    def test_unknown_log_settings_are_refused(self):
        for name, value in (("LOG_FORMAT", "xml"), ("LOG_LEVEL", "loud")):
            with self.subTest(name=name), mock.patch.object(oracle, name, value), self.assertRaises(ValueError):
                oracle.setup_logging(io.StringIO())


class DnsServer(threading.Thread):
    def __init__(self, listener: socket.socket, socks: bool):
        super().__init__(daemon=True)
        self.listener = listener
        self.socks = socks
        self.target = None

    def run(self):
        conn, _ = self.listener.accept()
        with conn:
            if self.socks:
                self.accept_socks(conn)
            length = int.from_bytes(self.receive(conn, 2), "big")
            query = dns.message.from_wire(self.receive(conn, length))
            response = dns.message.make_response(query)
            response.flags |= dns.flags.AA
            response.answer.append(dns.rrset.from_text(query.question[0].name, 300, "IN", "TXT", proof(TOKEN)))
            wire = response.to_wire()
            conn.sendall(len(wire).to_bytes(2, "big") + wire)

    def accept_socks(self, conn):
        assert self.receive(conn, 3) == b"\x05\x01\x00"
        conn.sendall(b"\x05\x00")
        head = self.receive(conn, 4)
        assert head[:3] == b"\x05\x01\x00"
        packed = self.receive(conn, 4 if head[3] == 1 else 16)
        port = int.from_bytes(self.receive(conn, 2), "big")
        self.target = (str(ipaddress.ip_address(packed)), port)
        conn.sendall(b"\x05\x00\x00\x01" + bytes(4) + bytes(2))

    @staticmethod
    def receive(conn, size):
        data = b""
        while len(data) < size:
            data += conn.recv(size - len(data))
        return data


class TransportTests(unittest.TestCase):
    def serve(self, socks: bool) -> DnsServer:
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)
        server = DnsServer(listener, socks)
        server.start()
        return server

    def test_a_query_is_sent_over_tcp(self):
        server = self.serve(socks=False)
        with mock.patch.object(oracle, "DNS_PORT", server.listener.getsockname()[1]):
            response = oracle.exchange(dns.message.make_query("_simplex.acme.com", "TXT", flags=0), "127.0.0.1", None)
        self.assertEqual([b"".join(rd.strings) for rd in response.answer[0]], [proof(TOKEN)[1:-1].encode()])

    def test_a_query_is_sent_through_a_socks5_proxy(self):
        for target in ("198.51.100.7", "2001:db8::7"):
            with self.subTest(target=target):
                server = self.serve(socks=True)
                response = oracle.exchange(dns.message.make_query("_simplex.acme.com", "TXT", flags=0), target, server.listener.getsockname())
                server.join(5)
                self.assertEqual(server.target, (target, 53))
                self.assertEqual([b"".join(rd.strings) for rd in response.answer[0]], [proof(TOKEN)[1:-1].encode()])

    def test_a_proxy_that_requires_authentication_is_a_connection_error(self):
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)

        def refuse():
            conn, _ = listener.accept()
            with conn:
                conn.recv(3)
                conn.sendall(b"\x05\xff")

        threading.Thread(target=refuse, daemon=True).start()
        with self.assertRaises(ConnectionError):
            oracle.exchange(dns.message.make_query("_simplex.acme.com", "TXT", flags=0), "198.51.100.7", listener.getsockname())


class FakeNode(ThreadingHTTPServer):
    def __init__(self, answers):
        super().__init__(("127.0.0.1", 0), FakeNodeHandler)
        self.answers = answers
        self.requests = []
        threading.Thread(target=self.serve_forever, args=(0.05,), daemon=True).start()


class FakeNodeHandler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append((body, self.headers["User-Agent"]))
        data = json.dumps({"jsonrpc": "2.0", "id": body["id"], **self.server.answers[body["method"]]}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


class RpcTests(unittest.TestCase):
    def node(self, answers):
        node = FakeNode(answers)
        self.addCleanup(node.server_close)
        self.addCleanup(node.shutdown)
        patcher = mock.patch.object(oracle, "RPC", f"http://127.0.0.1:{node.server_address[1]}")
        patcher.start()
        self.addCleanup(patcher.stop)
        return node

    def test_a_call_returns_its_result(self):
        node = self.node({"eth_chainId": {"result": "0x1"}})
        self.assertEqual(oracle.rpc("eth_chainId", []), "0x1")
        [(body, agent)] = node.requests
        self.assertEqual((body["method"], body["params"], agent), ("eth_chainId", [], "web-domains-oracle/1.0"))

    def test_an_error_answer_raises(self):
        self.node({"eth_call": {"error": {"code": 3, "message": "execution reverted"}}})
        with self.assertRaisesRegex(RuntimeError, "execution reverted"):
            oracle.rpc("eth_call", [])

    def test_startup_waits_for_the_node(self):
        answers = iter([OSError("connection refused"), OSError("connection refused"), "0x7a69"])

        def rpc(method, params):
            answer = next(answers)
            if isinstance(answer, Exception):
                raise answer
            return answer

        with mock.patch.object(oracle, "rpc", rpc), mock.patch.object(oracle.time, "sleep") as sleep:
            with self.assertLogs("web_domains_oracle", "WARNING") as logs:
                self.assertEqual(oracle.wait_for_chain(), 31337)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [1, 2])
        self.assertEqual([r.getMessage() for r in logs.records], ["node_unavailable"] * 2)
