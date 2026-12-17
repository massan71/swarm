# nova3 runtime for qBittorrent search plugins

`helpers.py`, `novaprinter.py`, `nova2.py`, `nova2dl.py` and `socks.py` are copied unchanged from
qBittorrent's `src/searchengine/nova3` (commit f3cfbccd42dc07e7aa174b525f6d6dfd2d0595a0). They are
BSD-licensed (see each file's header; `socks.py` is PySocks by Anorov / Dan Haim), so plugins written
for qBittorrent find the same modules they import.

`swarm_run.py` is Swarm's own runner (MIT). It applies Swarm's privacy settings before any plugin
code is imported, then runs one plugin per process.
