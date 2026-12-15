#!/usr/bin/env python3
"""The doorman: answers for the Minecraft server while its VM is off, and wakes it when someone joins.

It runs on a small always-on VM that holds the server's public address. Every connection starts with
a Minecraft handshake. If the server is up, the doorman connects to it, replays the handshake and
then passes the bytes both ways untouched, so the mods don't matter. If it's down, a server-list ping
gets a "sleeping" reply, and a join starts the VM and disconnects the player with a message to try
again in a couple of minutes.

Settings come from the environment, which door-startup.sh sets: PROJECT, ZONE and TARGET (the
Minecraft VM's name). UPSTREAM overrides the server's address, and DRY_RUN=1 skips the Google API,
for testing. Standard library only.
"""
import asyncio
import base64
import json
import logging
import os
import socket
import time
import urllib.request

PROJECT = os.environ["PROJECT"]
ZONE = os.environ["ZONE"]
TARGET = os.environ["TARGET"]
UPSTREAM = os.environ.get("UPSTREAM") or f"{TARGET}.{ZONE}.c.{PROJECT}.internal"
LISTEN_PORT = int(os.environ.get("LISTEN_PORT", "25565"))
DRY_RUN = os.environ.get("DRY_RUN") == "1"
ICON_FILE = "/opt/door/server-icon.png"
VERSION = {"name": "1.21.1", "protocol": 767}

API = f"https://compute.googleapis.com/compute/v1/projects/{PROJECT}/zones/{ZONE}/instances/{TARGET}"
TOKEN_URL = "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token"
UP = {"PROVISIONING", "STAGING", "RUNNING", "REPAIRING"}  # on, or on its way
OFF = {"TERMINATED", "STOPPED"}  # can be started

log = logging.getLogger("door")


# Google Compute Engine API, with the VM's own service account (blocking: run in a thread)

def _api(method, url):
    token_req = urllib.request.Request(TOKEN_URL, headers={"Metadata-Flavor": "Google"})
    with urllib.request.urlopen(token_req, timeout=5) as resp:
        token = json.load(resp)["access_token"]
    req = urllib.request.Request(url, method=method, headers={"Authorization": f"Bearer {token}"},
                                 data=b"" if method == "POST" else None)
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.load(resp)


_state = ("", 0.0)


async def vm_state(max_age=5.0):
    """The Minecraft VM's status (RUNNING, TERMINATED, ...), cached for max_age seconds."""
    global _state
    if DRY_RUN:
        return "TERMINATED"
    if time.monotonic() - _state[1] < max_age:
        return _state[0]
    try:
        state = (await asyncio.to_thread(_api, "GET", API))["status"]
    except Exception as e:
        log.warning("Couldn't read the VM's state: %s", e)
        state = "UNKNOWN"
    _state = (state, time.monotonic())
    return state


_waking = None


def wake():
    """Start the VM, waiting first if it's still shutting down. Does nothing if a wake is underway."""
    global _waking
    if _waking is None or _waking.done():
        _waking = asyncio.create_task(_wake())


async def _wake():
    if DRY_RUN:
        log.info("Would start %s (dry run)", TARGET)
        return
    try:
        for _ in range(60):  # up to 5 minutes for a shutdown to finish
            state = await vm_state(max_age=0)
            if state in UP:
                return
            if state in OFF:
                await asyncio.to_thread(_api, "POST", API + "/start")
                log.info("Started %s", TARGET)
                return
            await asyncio.sleep(5)
        log.warning("Gave up waiting for %s to stop (still %s)", TARGET, state)
    except Exception as e:
        log.error("Couldn't start %s: %s", TARGET, e)


# Minecraft protocol, just enough for the handshake, the server list and the login rejection

def varint(n):
    out = b""
    n &= 0xFFFFFFFF
    while True:
        byte, n = n & 0x7F, n >> 7
        out += bytes([byte | (0x80 if n else 0)])
        if not n:
            return out


async def read_varint(reader, first=None):
    n = 0
    for i in range(5):
        b = first if (i == 0 and first is not None) else (await reader.readexactly(1))[0]
        n |= (b & 0x7F) << (7 * i)
        if not b & 0x80:
            return n
    raise ValueError("varint too long")


def parse_varint(buf, i):
    n = 0
    for shift in range(0, 35, 7):
        b = buf[i]
        i += 1
        n |= (b & 0x7F) << shift
        if not b & 0x80:
            return n, i
    raise ValueError("varint too long")


def mc_string(s):
    b = s.encode()
    return varint(len(b)) + b


def packet(packet_id, payload=b""):
    body = varint(packet_id) + payload
    return varint(len(body)) + body


async def read_packet(reader, first=None, limit=4096):
    length = await read_varint(reader, first)
    if not 0 < length <= limit:
        raise ValueError(f"bad packet length {length}")
    return length, await reader.readexactly(length)


def status_json(text):
    status = {"version": VERSION, "players": {"max": 20, "online": 0}, "description": {"text": text}}
    if os.path.exists(ICON_FILE):
        with open(ICON_FILE, "rb") as f:
            status["favicon"] = "data:image/png;base64," + base64.b64encode(f.read()).decode()
    return json.dumps(status)


# Connections

def no_delay(writer):
    sock = writer.get_extra_info("socket")
    if sock is not None:
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)


async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        writer.close()


async def connect_upstream():
    if await vm_state() not in {"RUNNING", "UNKNOWN"}:
        return None
    try:
        return await asyncio.wait_for(asyncio.open_connection(UPSTREAM, 25565), 2)
    except (OSError, asyncio.TimeoutError):
        return None


async def handle(reader, writer):
    peer = writer.get_extra_info("peername")
    try:
        first = (await asyncio.wait_for(reader.readexactly(1), 10))[0]
        if first == 0xFE:  # pre-1.7 server-list ping
            return
        length, data = await asyncio.wait_for(read_packet(reader, first, limit=1024), 10)
        packet_id, i = parse_varint(data, 0)
        if packet_id != 0:
            return
        _, i = parse_varint(data, i)  # protocol version
        addr_len, i = parse_varint(data, i)
        i += addr_len + 2  # server address, port
        next_state, _ = parse_varint(data, i)
        handshake = varint(length) + data

        upstream = await connect_upstream()
        if upstream:
            up_reader, up_writer = upstream
            no_delay(writer)
            no_delay(up_writer)
            up_writer.write(handshake)
            await up_writer.drain()
            await asyncio.gather(pipe(reader, up_writer), pipe(up_reader, writer))
            return

        starting = await vm_state() in UP
        if next_state == 1:  # server list
            await asyncio.wait_for(read_packet(reader), 10)  # status request
            text = ("§eStarting up... try again in a minute" if starting
                    else "§7Asleep. §fJoin to wake it up!")
            writer.write(packet(0x00, mc_string(status_json(text))))
            await writer.drain()
            _, ping = await asyncio.wait_for(read_packet(reader), 10)
            writer.write(varint(len(ping)) + ping)  # pong: the same packet back
            await writer.drain()
        else:  # login (or transfer)
            name = "Someone"
            try:
                _, login = await asyncio.wait_for(read_packet(reader), 5)
                n, j = parse_varint(login, 1)
                name = login[j:j + n].decode(errors="replace")
            except Exception:
                pass
            if starting:
                msg = "The server is starting up. Try again in a minute!"
            else:
                msg = "Waking the server up! Try again in about 2 minutes."
                log.info("%s wants to play (from %s): waking %s", name, peer and peer[0], TARGET)
                wake()
            writer.write(packet(0x00, mc_string(json.dumps({"text": msg}))))
            await writer.drain()
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, ConnectionError, ValueError, IndexError):
        pass
    finally:
        writer.close()


async def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    server = await asyncio.start_server(handle, "0.0.0.0", LISTEN_PORT)
    log.info("Listening on %d for %s (%s)", LISTEN_PORT, TARGET, UPSTREAM)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
