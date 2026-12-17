# Swarm's runner for qBittorrent search plugins (nova3 format). MIT licence, see Swarm's LICENSE.
#
#   python3 swarm_run.py info <engine>
#   python3 swarm_run.py search <engine> <category> <query words...>
#   python3 swarm_run.py download <engine> <link>
#
# The first line of stdin is a JSON object with the network settings, e.g.
#   {"proxy": {"type": "socks5", "host": "127.0.0.1", "port": 9050, "user": "", "pass": ""}}
#   {"block": "Tor isn't connected yet"}
# It is applied before any plugin code runs. With a SOCKS proxy, destination names are resolved by the
# proxy (no DNS leaks) and nothing can connect directly. Credentials never go in argv or the environment.

import ipaddress
import json
import os
import socket
import sys
import traceback
import urllib.parse

RUNTIME = os.path.dirname(os.path.abspath(__file__))
if RUNTIME not in sys.path:
    sys.path.insert(0, RUNTIME)

config = json.loads(sys.stdin.readline() or "{}")
for var in ("qbt_socks_proxy", "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"):
    os.environ.pop(var, None)


def _is_ip(host):
    try:
        ipaddress.ip_address(str(host).strip("[]"))
        return True
    except ValueError:
        return False


def _blocked(reason):
    def fail(*_a, **_k):
        raise OSError(reason)
    socket.getaddrinfo = fail
    socket.gethostbyname = fail
    socket.create_connection = fail
    socket.socket.connect = fail
    socket.socket.connect_ex = fail


if config.get("block"):
    _blocked(config["block"])

proxy = config.get("proxy")
if proxy and proxy.get("type") == "socks5":
    import socks  # PySocks, bundled with qBittorrent's nova3

    host, port = proxy["host"], int(proxy["port"])
    socks.setdefaultproxy(socks.PROXY_TYPE_SOCKS5, host, port, True,
                          proxy.get("user") or None, proxy.get("pass") or None)
    socket.socket = socks.socksocket
    _real_getaddrinfo = socket.getaddrinfo

    def _getaddrinfo(name, port_, family=0, type_=0, proto=0, flags=0):
        # The proxy itself (and literal IPs) resolve normally; every other name goes to the proxy unresolved.
        if name == host or name is None or _is_ip(name):
            return _real_getaddrinfo(name, port_, family, type_, proto, flags)
        return [(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", (name, port_))]

    def _gethostbyname(name):
        if name == host or _is_ip(name):
            return socket._real_gethostbyname(name)
        raise OSError("Swarm: local name lookups are disabled while search uses a proxy")

    def _create_connection(address, timeout=socket._GLOBAL_DEFAULT_TIMEOUT, source_address=None, **_kw):
        s = socks.socksocket(socket.AF_INET, socket.SOCK_STREAM)
        if timeout is not socket._GLOBAL_DEFAULT_TIMEOUT:
            s.settimeout(timeout)
        s.connect(address)
        return s

    socket._real_gethostbyname = socket.gethostbyname
    socket.getaddrinfo = _getaddrinfo
    socket.gethostbyname = _gethostbyname
    socket.create_connection = _create_connection
elif proxy and proxy.get("type") == "http":
    auth = ""
    if proxy.get("user"):
        auth = urllib.parse.quote(proxy["user"], safe="") + ":" + urllib.parse.quote(proxy.get("pass", ""), safe="") + "@"
    url = f"http://{auth}{proxy['host']}:{int(proxy['port'])}"
    os.environ["http_proxy"] = os.environ["https_proxy"] = url

import helpers  # noqa: E402  (after the network is set up)

CATEGORIES = ["all", "anime", "books", "games", "movies", "music", "pictures", "software", "tv"]


def load(name):
    import importlib
    module = importlib.import_module(f"engines.{name}")
    return getattr(module, name)


def main(argv):
    mode, name = argv[1], argv[2]
    engine_class = load(name)
    if mode == "info":
        cats = [c for c in getattr(engine_class, "supported_categories", {}) if c in CATEGORIES and c != "all"]
        print(json.dumps({"name": getattr(engine_class, "name", name), "url": getattr(engine_class, "url", ""),
                          "categories": sorted(cats)}))
        return 0
    engine = engine_class()
    if mode == "search":
        category, what = argv[3], urllib.parse.quote(" ".join(argv[4:]))
        if hasattr(engine, "supported_categories"):
            if category in engine.supported_categories:
                engine.search(what, category)
        else:
            engine.search(what)
        return 0
    if mode == "download":
        if hasattr(engine, "download_torrent"):
            engine.download_torrent(argv[3])
        else:
            print(helpers.download_file(argv[3]))
        return 0
    print(f"unknown mode {mode}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except SystemExit:
        raise
    except BaseException:  # noqa: BLE001
        traceback.print_exc()
        sys.exit(1)
