import json
import os
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from eth_hash.auto import keccak

HERE = os.path.dirname(os.path.abspath(__file__))
DEV_CHAIN = os.environ.get("SNRC_DEV_CHAIN", "")
MAINNET_RPC = os.environ.get("SNRC_MAINNET_RPC", "")
DAY = 86400
ZERO_ADDRESS = "0x" + "00" * 20
FEED_DECIMALS = 8
BASE_PRICE = 5000
REGISTRATION_PRICES = {6: 20000, 7: 10000}
MIN_LABEL_LENGTH = 6
BAKERY_CONTACT = "https://smp8.simplex.im/a#Y8m3qT0vLw2Ab7cD9eF1gH3jK5mN7pQ9rSAAAAAAAAA"
BAKERY_CHANNEL = "https://smp9.simplex.im/c#Rk27xN4pDe9Tz1Wb3Yc5Vd7Xf9Hg2Jk4LmAAAAAAAAA"
EXPIRING_CONTACT = "https://localhost/a#ground-truth"
MENU_CONTACT = "https://localhost/a#menu"
BAKERY_ETH = "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
RESERVED_INTERNAL = 1
RESERVED_TRADEMARK = 2
RESERVED_COMMUNITY = 3


def get(url):
    try:
        with urlopen(url, timeout=30) as r:
            return r.status, json.load(r)
    except HTTPError as e:
        return e.code, json.load(e)


def wait_for(url, process):
    for _ in range(600):
        if process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} exited with {process.returncode}")
        try:
            urlopen(url, timeout=1).close()
            return
        except HTTPError:
            return
        except OSError:
            time.sleep(0.5)
    raise TimeoutError(url)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def start_resolver(test_class, env):
    port = free_port()
    log = tempfile.NamedTemporaryFile()
    test_class.addClassCleanup(log.close)
    process = subprocess.Popen(
        [sys.executable, os.path.join(HERE, "snrc-resolve.py")],
        env={**{k: v for k, v in os.environ.items() if not k.startswith("SNRC_")}, **env,
             "SNRC_BIND": "127.0.0.1", "SNRC_PORT": str(port), "SNRC_WORKERS": "1"},
        stderr=log,
    )
    test_class.addClassCleanup(process.wait)
    test_class.addClassCleanup(process.terminate)
    url = f"http://127.0.0.1:{port}"
    try:
        wait_for(url + "/health", process)
    except (RuntimeError, TimeoutError) as e:
        with open(log.name) as f:
            raise RuntimeError(f.read()) from e
    return url, log.name


def rpc(chain, method, *params):
    request = Request(chain, json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(), {"Content-Type": "application/json"})
    with urlopen(request, timeout=30) as r:
        body = json.load(r)
    if "error" in body:
        raise RuntimeError(f"{method}: {body['error']}")
    return body["result"]


def namehash(name):
    node = bytes(32)
    for label in reversed(name.split(".")):
        node = keccak(node + keccak(label.encode()))
    return node


def call_data(signature, *args):
    return keccak(signature.encode())[:4] + encode(param_types(signature), args)


def param_types(signature):
    params = signature[signature.index("(") + 1 : -1]
    types, depth, start = [], 0, 0
    for i, c in enumerate(params):
        depth += {"(": 1, ")": -1}.get(c, 0)
        if c == "," and depth == 0:
            types.append(params[start:i])
            start = i + 1
    return types + [params[start:]] if params else []


def encode(types, values):
    return encode_tuple(types, values)[1]


def encode_tuple(types, values):
    encoded = [encode_value(type_, value) for type_, value in zip(types, values, strict=True)]
    offset = sum(32 if dynamic else len(data) for dynamic, data in encoded)
    heads, tails = [], []
    for dynamic, data in encoded:
        if dynamic:
            heads.append(offset.to_bytes(32, "big"))
            tails.append(data)
            offset += len(data)
        else:
            heads.append(data)
    return any(dynamic for dynamic, _ in encoded), b"".join(heads + tails)


def encode_value(type_, value):
    match type_:
        case "bytes":
            return True, len(value).to_bytes(32, "big") + value + bytes(-len(value) % 32)
        case "string":
            return encode_value("bytes", value.encode())
        case _ if type_.endswith("[]"):
            return True, len(value).to_bytes(32, "big") + encode([type_[:-2]] * len(value), value)
        case _ if type_.startswith("("):
            return encode_tuple(param_types(type_), value)
        case "address":
            return False, int(value, 16).to_bytes(32, "big")
        case "bytes32" if len(value) == 32:
            return False, value
        case "bool" | "uint8" | "uint256":
            return False, int(value).to_bytes(32, "big")
        case "int256":
            return False, value.to_bytes(32, "big", signed=True)
    raise ValueError(f"{value!r} is not an ABI {type_}")


def read(chain, contract, signature, *args):
    return rpc(chain, "eth_call", {"to": contract, "data": "0x" + call_data(signature, *args).hex()}, "latest")


def send(chain, tx):
    tx_hash = rpc(chain, "eth_sendTransaction", tx)
    for _ in range(100):
        receipt = rpc(chain, "eth_getTransactionReceipt", tx_hash)
        if receipt:
            if receipt["status"] != "0x1":
                raise RuntimeError(f"{tx_hash} reverted")
            return receipt
        time.sleep(0.1)
    raise TimeoutError(tx_hash)


def transact(chain, sender, contract, signature, *args):
    return send(chain, {"from": sender, "to": contract, "data": "0x" + call_data(signature, *args).hex()})


def start_chain(test_class):
    port = free_port()
    anvil = subprocess.Popen(
        [os.path.join(DEV_CHAIN, "anvil"), "--port", str(port), "--block-time", "1", "--mixed-mining"],
        stdout=subprocess.DEVNULL,
    )
    test_class.addClassCleanup(anvil.wait)
    test_class.addClassCleanup(anvil.terminate)
    chain = f"http://127.0.0.1:{port}"
    wait_for(chain, anvil)
    return chain


def deploy(chain, sender, constructor, *args):
    path = constructor[: constructor.index("(")]
    with open(os.path.join(DEV_CHAIN, "ens-contracts", "artifacts", "contracts", f"{path}.sol", f"{os.path.basename(path)}.json")) as f:
        bytecode = json.load(f)["bytecode"]
    return send(chain, {"from": sender, "data": bytecode + encode(param_types(constructor), args).hex()})["contractAddress"]


def deploy_simplex(chain, owner):
    tld = namehash("simplex")
    registry = deploy(chain, owner, "registry/ENSRegistry()")
    registrar = deploy(chain, owner, "ethregistrar/BaseRegistrarImplementation(address,bytes32)", registry, tld)
    transact(chain, owner, registry, "setSubnodeOwner(bytes32,bytes32,address)", bytes(32), keccak(b"simplex"), registrar)
    transact(chain, owner, registrar, "setMaxLabelLength(uint256)", 63)
    feed = deploy(chain, owner, "ethregistrar/DummyOracle(int256)", 10**FEED_DECIMALS)
    oracle = deploy(
        chain, owner, "simplex/SimplexPriceOracle(address,uint8,uint256,(uint256,uint256)[])",
        feed, FEED_DECIMALS, BASE_PRICE, list(REGISTRATION_PRICES.items()),
    )
    config = (tld, ".simplex", MIN_LABEL_LENGTH, ZERO_ADDRESS, False)
    controller = deploy(
        chain, owner, "simplex/SimplexControllerProxy(address,bytes)",
        deploy(chain, owner, "simplex/SimplexController()"),
        call_data(
            "initialize(address,address,uint256,uint256,address,(bytes32,string,uint8,address,bool),address)",
            registrar, oracle, 60, DAY, registry, config, owner,
        ),
    )
    subnames = deploy(chain, owner, "simplex/SubnameRegistrar(address,address)", registry, registrar)
    resolver = deploy(chain, owner, "simplex/SimplexResolver(address,address,address,address)", registry, subnames, controller, ZERO_ADDRESS)
    policy = deploy(
        chain, owner, "simplex/SimplexNamePolicyProxy(address,bytes)",
        deploy(chain, owner, "simplex/SimplexNamePolicy(address,address)", controller, registrar),
        b"",
    )
    transact(chain, owner, subnames, "setResolver(address)", resolver)
    transact(chain, owner, registrar, "setSubnameHook(address)", subnames)
    transact(chain, owner, registrar, "addController(address)", controller)
    transact(chain, owner, registrar, "addController(address)", policy)
    transact(chain, owner, registrar, "setNamePolicy(address)", policy)
    transact(chain, owner, controller, "setNamePolicy(address)", policy)
    transact(chain, owner, controller, "setDefaultResolver(address)", resolver)
    return {
        "registry": registry,
        "registrar": registrar,
        "controller": controller,
        "policy": policy,
        "subnames": subnames,
        "resolver": resolver,
        "multicall": deploy(chain, owner, "mocks/Multicall3()"),
    }


def seed_lookup_states(chain, owner, holder, contracts):
    registry, registrar, resolver = contracts["registry"], contracts["registrar"], contracts["resolver"]
    subnames, policy = contracts["subnames"], contracts["policy"]
    transact(chain, owner, registrar, "addController(address)", owner)
    for label, days, texts in (
        ("bakery", 730, {"simplex.contact": BAKERY_CONTACT, "simplex.channel": BAKERY_CHANNEL}),
        ("harbour", 730, {}),
        ("expiring", 30, {"simplex.contact": EXPIRING_CONTACT}),
        ("lapsed", 1, {}),
    ):
        node = namehash(f"{label}.simplex")
        transact(chain, owner, registrar, "registerWithLabel(string,address,uint256,uint256)", label, holder, days * DAY, 0)
        transact(chain, holder, registry, "setResolver(bytes32,address)", node, resolver)
        for key, value in texts.items():
            transact(chain, holder, resolver, "setText(bytes32,string,string)", node, key, value)
    transact(chain, holder, resolver, "setAddr(bytes32,address)", namehash("bakery.simplex"), BAKERY_ETH)
    transact(chain, holder, registry, "setApprovalForAll(address,bool)", subnames, True)
    transact(chain, holder, subnames, "createSubname(bytes32,string)", namehash("bakery.simplex"), "menu")
    transact(chain, holder, subnames, "createSubname(bytes32,string)", namehash("expiring.simplex"), "menu")
    transact(chain, holder, resolver, "setText(bytes32,string,string)", namehash("menu.bakery.simplex"), "simplex.contact", MENU_CONTACT)
    transact(chain, owner, policy, "addReservedNames(string[],uint8)", ["simplex"], RESERVED_INTERNAL)
    transact(chain, owner, policy, "addReservedNames(string[],uint8)", ["brandname", "harbour"], RESERVED_TRADEMARK)
    transact(chain, owner, policy, "addReservedNames(string[],uint8)", ["privacy"], RESERVED_COMMUNITY)
    grace = int(read(chain, registrar, "GRACE_PERIOD()"), 16)
    rpc(chain, "evm_increaseTime", hex(grace + 2 * DAY))
    rpc(chain, "evm_mine")


class GroundTruthTestCase(unittest.TestCase):
    def registration(self, name):
        status, body = get(f"{self.url}/v2/resolve/{name}")
        self.assertEqual(status, 200, body)
        return body["lastBlockTs"], body["registration"]

    def assert_answered_alike_by_label_hash(self, names):
        for name in names:
            label, tld = name.split(".")
            hashed = f"%5B{keccak(label.encode()).hex()}%5D.{tld}"
            self.assertEqual(self.registration(hashed)[1], self.registration(name)[1], name)

    def assert_registered(self, name, contacts=None):
        now, reg = self.registration(name)
        self.assertEqual(reg["type"], "registered", name)
        self.assertGreater(reg["graceUntil"], now)
        if contacts is not None:
            self.assertEqual(reg["nameRecord"]["simplexContact"], contacts)
        return now, reg

    def assert_type(self, name, type_, **fields):
        reg = self.registration(name)[1]
        self.assertEqual(reg["type"], type_, name)
        for key, value in fields.items():
            self.assertEqual(reg[key], value, name)

    def events_of_lookup(self, url, log_path, name):
        status, body = get(f"{url}/v2/resolve/{name}")
        self.assertEqual(status, 200, body)
        with open(log_path) as f:
            events = f.read()
        self.assertIn(f"path=/v2/resolve/{name}", events)
        return events

    def assert_no_multicall_fallback(self, name):
        events = self.events_of_lookup(self.url, self.log_path, name)
        self.assertNotIn("multicall_unavailable", events, events)


@unittest.skipUnless(DEV_CHAIN, "SNRC_DEV_CHAIN is not set")
class LocalChainTests(GroundTruthTestCase):
    @classmethod
    def setUpClass(cls):
        chain = start_chain(cls)
        owner, holder = rpc(chain, "eth_accounts")[:2]
        contracts = deploy_simplex(chain, owner)
        seed_lookup_states(chain, owner, holder, contracts)
        cls.holder = holder.lower()
        settings = {
            "SNRC_RPC": chain,
            "SNRC_MULTICALL": contracts["multicall"],
            "SNRC_REGISTRY_SIMPLEX": contracts["registry"],
            "SNRC_REGISTRAR_SIMPLEX": contracts["registrar"],
            "SNRC_CONTROLLER_SIMPLEX": contracts["controller"],
        }
        cls.url, cls.log_path = start_resolver(cls, settings)
        cls.without_multicall3 = start_resolver(cls, {**settings, "SNRC_MULTICALL": ZERO_ADDRESS})

    def test_a_registered_name_is_answered_with_its_records(self):
        now, reg = self.assert_registered("bakery.simplex", [BAKERY_CONTACT])
        self.assertGreater(reg["expires"], now)
        self.assertEqual(reg["nameRecord"]["simplexChannel"], [BAKERY_CHANNEL])
        self.assertEqual(reg["nameRecord"]["eth"], BAKERY_ETH)
        self.assertEqual(reg["nameRecord"]["owner"], self.holder)
        self.assert_registered("harbour.simplex", [])

    def test_a_name_in_grace_is_registered(self):
        now, reg = self.assert_registered("expiring.simplex", [EXPIRING_CONTACT])
        self.assertLess(reg["expires"], now)

    def test_a_held_subname_is_registered(self):
        reg = self.assert_registered("menu.bakery.simplex", [MENU_CONTACT])[1]
        self.assertEqual(reg["nameRecord"]["name"], "menu.bakery.simplex")
        self.assertEqual(reg["nameRecord"]["owner"], self.holder)

    def test_names_nobody_holds_are_available_at_the_deployed_prices(self):
        pricing = {
            "registrationPrices": {str(length): cents for length, cents in REGISTRATION_PRICES.items()},
            "basePrice": BASE_PRICE,
            "minLabelLength": MIN_LABEL_LENGTH,
        }
        for name in ("sunflower.simplex", "lapsed.simplex", "menu.expiring.simplex"):
            self.assert_type(name, "available", pricing=pricing)

    def test_reserved_names_are_answered_with_their_reason(self):
        for name, reason in (("simplex.simplex", "internal"), ("brandname.simplex", "trademark"), ("privacy.simplex", "community")):
            self.assert_type(name, "reserved", reservedReason=reason)

    def test_a_registered_name_held_back_is_answered_with_its_reason(self):
        self.assertEqual(self.assert_registered("harbour.simplex")[1]["reservedReason_"], "trademark")
        self.assertIsNone(self.assert_registered("bakery.simplex")[1]["reservedReason_"])

    def test_a_2ld_queried_by_its_label_hash_is_answered_as_by_its_name(self):
        self.assert_answered_alike_by_label_hash((
            "bakery.simplex", "harbour.simplex", "expiring.simplex", "sunflower.simplex",
            "lapsed.simplex", "simplex.simplex", "brandname.simplex", "privacy.simplex",
        ))

    def test_a_lookup_does_not_fall_back_from_multicall3(self):
        self.assert_no_multicall_fallback("bakery.simplex")

    def test_a_lookup_falls_back_from_an_address_without_multicall3(self):
        events = self.events_of_lookup(*self.without_multicall3, "bakery.simplex")
        self.assertIn("multicall_unavailable", events, events)

    def test_v1_answers_each_state_by_its_status(self):
        for name, code, key, value in (
            ("bakery.simplex", 200, "simplexContact", [BAKERY_CONTACT]),
            ("expiring.simplex", 200, "status", "grace"),
            ("simplex.simplex", 404, "reasonCode", "internal"),
            ("sunflower.simplex", 404, "status", "unregistered"),
            ("lapsed.simplex", 410, "status", "expired"),
            ("menu.expiring.simplex", 404, "status", "unregistered"),
        ):
            status, body = get(f"{self.url}/resolve/{name}")
            self.assertEqual((status, body[key]), (code, value), name)


@unittest.skipUnless(MAINNET_RPC, "SNRC_MAINNET_RPC is not set")
class MainnetTests(GroundTruthTestCase):
    @classmethod
    def setUpClass(cls):
        cls.url, cls.log_path = start_resolver(cls, {"SNRC_RPC": MAINNET_RPC})

    def test_known_names_are_registered(self):
        self.assert_registered("foobar.testing", ["https://smp16.simplex.im/a#Q_F00BA7"])
        self.assert_registered("bitcoin.testing")
        self.assert_registered("evgenypoberezkin.simplex")

    def test_reserved_names_are_answered_with_their_reason(self):
        for name in ("simplex.testing", "simplex.simplex"):
            self.assert_type(name, "reserved", reservedReason="internal")

    def test_a_name_nobody_registered_is_available(self):
        label = secrets.token_hex(8)
        for name in (f"{label}.testing", f"{label}.simplex"):
            self.assert_type(name, "available")

    def test_a_2ld_queried_by_its_label_hash_is_answered_as_by_its_name(self):
        self.assert_answered_alike_by_label_hash((
            "foobar.testing", "bitcoin.testing", "evgenypoberezkin.simplex",
            "simplex.testing", "simplex.simplex", f"{secrets.token_hex(8)}.simplex",
        ))

    def test_a_lookup_does_not_fall_back_from_multicall3(self):
        self.assert_no_multicall_fallback("evgenypoberezkin.simplex")
