# SPDX-License-Identifier: GPL-2.0-or-later
"""Pinned FastFlowLM companions. As a script this runs only inside Bubblewrap."""
from pathlib import Path

# Keyed by the existing GGUF model. Only these fixed filenames enter the sandbox.
# Each entry has the FastFlowLM catalog folder, immutable HF revision and files.
BUNDLES = {
    'qwen3-0.6b': ('Qwen3-0.6B-NPU2', '6fd0c18ca5e89984c5286871d83688b3d45fbf5f', (
        ('config.json', 869, '8a5ec72f5c96766168a4024f88d70841ae341900a0c84fd4fd23f8eeae16c6a7'),
        ('model.q4nx', 683820832, 'db8dec4dff653817218ff920c5d25d28d1805512906485e654f03980053fa667'),
        ('tokenizer.json', 11422654, 'aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4'),
        ('tokenizer_config.json', 10055, '51015f78470ac7f7b8c128a6b6ee31a0081285a453db4caba9d46104063908a2'),
    )),
    'qwen3-1.7b': ('Qwen3-1.7B-NPU2', 'fee82843812eaf30e826347cf67d0173364c99c1', (
        ('config.json', 869, '9c57c7059482fc07da4ba6fc344ea65f303a9467b4094ff1942a1243c4228699'),
        ('model.q4nx', 1697894568, 'b1c1fe9d6c4a6d0ceab667b4971dd22f372abc8d320b5b58f861ac74736cb157'),
        ('tokenizer.json', 11422654, 'aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4'),
        ('tokenizer_config.json', 10055, '51015f78470ac7f7b8c128a6b6ee31a0081285a453db4caba9d46104063908a2'),
    )),
    'qwen3-4b': ('Qwen3-4B-NPU2', '2a5f449855a3941c08d7c1722325956cb46bce7d', (
        ('config.json', 852, 'd273f02569c3b1ee10ca61bea97339d3ad790003c81b65bfd57dfd59f49ef420'),
        ('model.q4nx', 3292269616, '095b851cdfad1c04af1fcbf7eb37a5db9d4872028706ff34d54ad347ef2275b9'),
        ('tokenizer.json', 11422654, 'aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4'),
        ('tokenizer_config.json', 10055, '51015f78470ac7f7b8c128a6b6ee31a0081285a453db4caba9d46104063908a2'),
    )),
}


def files(root, key):
    folder, revision, entries = BUNDLES[key]
    for name, size, digest in entries:
        path = root / f'ryzen-{key}-{name}'
        source = f'FastFlowLM/{folder}/resolve/{revision}/{name}'
        yield path, name, source, size, digest


def tag(key):
    return key.replace('-', ':')


def resident(payload, key):
    """FLM returns a placeholder while starting and can also serve GPU models."""
    rows = payload.get('models') if isinstance(payload, dict) else None
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
        return False
    details = rows[0].get('details')
    return (rows[0].get('model') == tag(key) and isinstance(details, dict)
            and details.get('device') == 'npu')


def sandbox(path, runtime):
    key = path.stem
    folder = BUNDLES[key][0]
    args = ['--ro-bind', str(runtime), '/runtime',
            '--ro-bind', '/usr/bin/python3', '/usr/bin/python3',
            '--ro-bind', str(Path(__file__).resolve()), '/worker.py']
    for source, name, *_ in files(path.parent, key):
        args.extend(['--ro-bind', str(source), f'/flm/models/{folder}/{name}'])
    return args + ['/usr/bin/python3', '-IB', '/worker.py', key]


def serve(key):
    import asyncio
    import hashlib
    import os

    # Verify the exact read-only mounts before FLM can parse them. Never let
    # the runtime fetch missing files, inspect a user's cache or update itself.
    folder, _, entries = BUNDLES[key]
    for name, size, digest in entries:
        with open(Path('/flm/models') / folder / name, 'rb') as stream:
            if os.fstat(stream.fileno()).st_size != size or hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
                raise SystemExit('Invalid Ryzen AI model file.')

    async def pump(reader, writer):
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()

    # FLM only speaks TCP. Loopback belongs to this private network namespace.
    # A single Unix socket is the only endpoint visible to the shell.
    async def relay(reader, writer):
        peer = None
        tasks = []
        try:
            upstream, peer = await asyncio.open_connection('127.0.0.1', 52625)
            tasks = [asyncio.create_task(pump(reader, peer)), asyncio.create_task(pump(upstream, writer))]
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        except OSError:
            pass
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            writer.close()
            if peer:
                peer.close()

    async def run():
        env = dict(os.environ, FLM_MODEL_PATH='/flm', FLM_DISABLE_UPDATE_CHECK='1', XILINX_XRT='/runtime',
                   LD_LIBRARY_PATH='/runtime/lib/x86_64-linux-gnu:/runtime/lib')
        server = await asyncio.create_subprocess_exec(
            '/runtime/flm-real', 'serve', tag(key), '--host', '127.0.0.1', '--port', '52625',
            '--ctx-len', '4096', '--prefix-slots', '0', env=env)
        async with await asyncio.start_unix_server(relay, '/ipc/ai.sock'):
            await server.wait()

    asyncio.run(run())


if __name__ == '__main__':
    import sys
    serve(sys.argv[1])
