# SPDX-License-Identifier: GPL-2.0-or-later
import tempfile
from pathlib import Path
from migrate import migrate

with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    old = home / 'LumenStep'
    old.mkdir(mode=0o700)
    (old / 'Documents').mkdir()
    (old / 'Documents/new').write_text('original')
    (old / 'Documents/collision').write_text('older')
    (old / 'Documents/link').symlink_to('/etc/passwd')
    (home / 'Documents').mkdir()
    (home / 'Documents/collision').write_text('keep')
    (old / '.config').mkdir()
    (old / '.config/lumenstep-idle').write_text('300')
    (old / '.config/autostart').mkdir()
    migrate(home)
    assert not (home / 'Documents/new').exists()
    (old / '.lumenstep-profile').write_text('1\n')
    migrate(home)
    assert (home / 'Documents/new').read_text() == 'original'
    assert (home / 'Documents/collision').read_text() == 'keep'
    assert not (home / 'Documents/link').is_symlink()
    assert not (home / '.config/autostart').exists()
    assert (home / '.config/lumenstep-idle').read_text() == '300'
    (home / 'Documents/new').unlink()
    migrate(home)
    assert not (home / 'Documents/new').exists()
    assert (old / 'Documents/new').read_text() == 'original'
print('Legacy profile migration passed')
