#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Boot the disposable source machine and run the fork experiment inside it."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'iso'))
import vm

HERE = Path(__file__).resolve().parent
OUT = Path(vm.BUILD) / 'fork'


def source(interactive):
    disk = OUT / 'run.qcow2'
    subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-F', 'raw',
                    '-b', vm.image(OUT / 'source.raw'), vm.image(disk)], check=True)
    boot = (OUT / 'kernel', OUT / 'initrd',
            'root=/dev/vda rootflags=subvol=@rootfs rw noresume console=tty0 console=ttyS0 lumen.fork-test=1')
    return vm.Machine(str(OUT), disks=[(disk, None)], secure_boot=False, network='none',
                      direct_boot=boot, memory=8192, width=1600, height=1000,
                      display='gtk,zoom-to-fit=on' if interactive else 'none')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--interactive', action='store_true', help='show the source and keep both forks open')
    args = parser.parse_args()
    with source(args.interactive) as machine:
        machine.wait_agent()
        share = Path(machine.share)
        for name in ('setup', 'init', 'experiment.py', 'probe'):
            shutil.copyfile(HERE / name, share / name)
        print(machine.guest('bash /run/lumentest/setup')[1], flush=True)
        machine.screenshot(OUT / 'source.png')
        print('Starting two offline forks…', flush=True)
        ready = share / 'ready-for-review'
        discard = share / 'discard'
        for marker in (ready, discard):
            marker.unlink(missing_ok=True)
        with ThreadPoolExecutor(max_workers=1) as pool:
            result = pool.submit(machine.guest, 'python3 -Bu /run/lumentest/experiment.py',
                                 seconds=float('inf') if args.interactive else 360)
            try:
                while not result.done() and not ready.exists():
                    time.sleep(.2)
                if ready.exists():
                    machine.screenshot(OUT / 'both.png')
                    if args.interactive:
                        input('Try both desktops. Press Enter here to discard both and verify the source. ')
            finally:
                discard.touch()
            print(result.result()[1], flush=True)
        print('PASS: both forks discarded and source verified')


if __name__ == '__main__':
    main()
