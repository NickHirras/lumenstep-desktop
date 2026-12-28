# SPDX-License-Identifier: GPL-2.0-or-later
"""Drop-in plugin and bundle registration contract for LumenStep Desktop Widgets.

Bundled widgets live under `desktop/widget_bundles/<slug>/` (and optionally
`/usr/share/lumenstep/widget_bundles/<slug>/`). User-local declarative bundles
may also live under `$XDG_DATA_HOME/lumenstep/widget_bundles/<slug>/`, though
trusted `plugin.py` modules are loaded ONLY from bundled system/tree paths.

Each bundle folder contains:
- `widget.json` (required): standard widget manifest plus optional catalog keys
  (`id`, `category`, `prompt_card`, `keywords`, `order`, and `available`: false
  for a widget that cannot do its work yet. It is not offered, and one that is
  on a desktop already keeps working).
- `plugin.py` (optional, trusted bundled dirs only):
    - `SOURCE_TYPES: tuple[str, ...]`
    - `PRIVATE_SOURCE: bool` (optional, default False)
    - `ACTION_PREFIXES: tuple[str, ...]` (optional)
    - `REFRESH_POLICY: dict[str, Any]` (optional)
    - `def refresh_policy(settings, state) -> dict[str, Any]` (optional)
    - `def resolve(broker, settings, state) -> dict[str, Any] | None` (optional)
    - `def on_action(broker, action, args, settings, state, *, dropped_paths=None, dropped_text=None) -> dict[str, Any] | None` (optional)
    - `def customize_bundle(bundle) -> dict[str, Any]` (optional)
    - `READS: dict[str, str]` / `WAKES: dict[str, str]` (optional provenance copy)
- `source.py` (optional): standard Bubblewrap-sandboxed Python provider.
- `test_widget.py` (optional): executed by `desktop/check-widget-bundle`.
"""
from __future__ import annotations

from copy import deepcopy
from dataclasses import dataclass, field
import importlib.util
import json
import os
from pathlib import Path
import sys
from types import ModuleType
from typing import Any


BUNDLED_DIRNAME = 'widget_bundles'
SYSTEM_BUNDLES_DIR = Path('/usr/share/lumenstep/widget_bundles')
CATALOG_META_KEYS = frozenset({'id', 'category', 'prompt_card', 'keywords', 'order', 'available'})


@dataclass
class WidgetPluginEntry:
    template_id: str
    bundle_dir: Path
    manifest: dict[str, Any]
    category: str
    prompt_card: str
    keywords: list[str] = field(default_factory=list)
    order: int = 100
    available: bool = True
    source_py: str | None = None
    trusted: bool = False
    module: ModuleType | None = None
    source_types: tuple[str, ...] = ()
    action_prefixes: tuple[str, ...] = ()
    private_source: bool = False
    reads: dict[str, str] = field(default_factory=dict)
    wakes: dict[str, str] = field(default_factory=dict)

    def build_bundle(self) -> dict[str, Any]:
        bundle = deepcopy(self.manifest)
        customize = getattr(self.module, 'customize_bundle', None) if self.module is not None else None
        if callable(customize):
            custom = customize(bundle)
            if isinstance(custom, dict):
                bundle = custom
        return bundle

    def to_catalog_item(self) -> dict[str, Any]:
        bundle = self.build_bundle()
        return {
            'template_id': self.template_id,
            'category': self.category,
            'prompt_card': self.prompt_card,
            'keywords': list(self.keywords),
            'order': self.order,
            'bundle': bundle,
            'source_py': self.source_py,
            'bundle_dir': str(self.bundle_dir),
            'plugin': True if self.module is not None else False,
        }


def _search_roots(extra_roots: tuple[Path, ...] = ()) -> list[tuple[Path, bool]]:
    roots: list[tuple[Path, bool]] = []
    tree_dir = Path(__file__).resolve().parent / BUNDLED_DIRNAME
    if tree_dir.is_dir():
        roots.append((tree_dir, True))
    if SYSTEM_BUNDLES_DIR.is_dir() and SYSTEM_BUNDLES_DIR.resolve() != tree_dir.resolve():
        roots.append((SYSTEM_BUNDLES_DIR, True))
    for root in extra_roots:
        if root.is_dir():
            roots.append((root, False))
    env_flag = os.environ.get('LUMEN_WIDGET_USER_BUNDLES', '')
    if env_flag != '0':
        data_home = os.environ.get('XDG_DATA_HOME')
        user_dir = (Path(data_home) if data_home else Path.home() / '.local/share') / 'lumenstep' / BUNDLED_DIRNAME
        if user_dir.is_dir():
            roots.append((user_dir, False))
    return roots


def _load_plugin_module(template_id: str, plugin_path: Path) -> ModuleType | None:
    safe_name = ''.join(ch if ch.isalnum() else '_' for ch in template_id)
    mod_name = f'_lumen_widget_plugin_{safe_name}'
    try:
        spec = importlib.util.spec_from_file_location(mod_name, plugin_path)
        if spec is None or spec.loader is None:
            return None
        module = importlib.util.module_from_spec(spec)
        sys.modules[mod_name] = module
        spec.loader.exec_module(module)
        return module
    except Exception as exc:
        print(f'widget_registry: failed to load plugin {plugin_path}: {exc}', file=sys.stderr, flush=True)
        return None


class WidgetRegistry:
    """Discovers drop-in widget bundles and trusted plugins without core engine edits."""

    def __init__(self, extra_roots: tuple[Path, ...] = ()) -> None:
        self._extra_roots = extra_roots
        self._entries: dict[str, WidgetPluginEntry] = {}
        self._by_source: dict[str, WidgetPluginEntry] = {}
        self._by_action_prefix: list[tuple[str, WidgetPluginEntry]] = []
        self._loaded = False
        self._revision: int = 0

    def _rebuild_indexes(self) -> None:
        by_source: dict[str, WidgetPluginEntry] = {}
        by_action_prefix: list[tuple[str, WidgetPluginEntry]] = []
        for entry in self._entries.values():
            for st_name in entry.source_types:
                by_source[st_name] = entry
            for prefix in entry.action_prefixes:
                by_action_prefix.append((prefix, entry))
        by_action_prefix.sort(key=lambda pair: len(pair[0]), reverse=True)
        self._by_source = by_source
        self._by_action_prefix = by_action_prefix

    def reload(self) -> None:
        entries: dict[str, WidgetPluginEntry] = {}

        for root, trusted in _search_roots(self._extra_roots):
            for child in sorted(root.iterdir()):
                if not child.is_dir() or child.name.startswith(('.', '_')):
                    continue
                manifest_path = child / 'widget.json'
                if not manifest_path.is_file():
                    continue
                try:
                    raw = json.loads(manifest_path.read_text(encoding='utf-8'))
                except (OSError, ValueError) as exc:
                    print(f'widget_registry: invalid manifest {manifest_path}: {exc}', file=sys.stderr, flush=True)
                    continue
                if not isinstance(raw, dict):
                    continue
                tid = str(raw.get('id') or child.name).strip()
                if not tid:
                    continue
                category = str(raw.get('category') or 'utilities_ai').strip()
                prompt_card = str(raw.get('prompt_card') or raw.get('description') or raw.get('name') or tid).strip()
                raw_kw = raw.get('keywords')
                keywords = [str(k).strip().lower() for k in raw_kw if str(k).strip()] if isinstance(raw_kw, list) else []
                try:
                    order = int(raw.get('order', 100))
                except (TypeError, ValueError):
                    order = 100

                source_py: str | None = None
                src_path = child / 'source.py'
                if src_path.is_file():
                    try:
                        source_py = src_path.read_text(encoding='utf-8')
                    except OSError:
                        source_py = None

                # Untrusted user folders cannot override a trusted bundled widget id with code.
                module: ModuleType | None = None
                source_types: tuple[str, ...] = ()
                action_prefixes: tuple[str, ...] = ()
                private_source = False
                reads: dict[str, str] = {}
                wakes: dict[str, str] = {}
                if trusted and (child / 'plugin.py').is_file():
                    module = _load_plugin_module(tid, child / 'plugin.py')
                    if module is not None:
                        st = getattr(module, 'SOURCE_TYPES', ())
                        if isinstance(st, (list, tuple, set, frozenset)):
                            source_types = tuple(str(x).strip() for x in st if str(x).strip())
                        ap = getattr(module, 'ACTION_PREFIXES', ())
                        if isinstance(ap, (list, tuple, set, frozenset)):
                            action_prefixes = tuple(str(x).strip() for x in ap if str(x).strip())
                        private_source = bool(getattr(module, 'PRIVATE_SOURCE', False))
                        raw_reads = getattr(module, 'READS', None)
                        if isinstance(raw_reads, dict):
                            reads = {str(k): str(v) for k, v in raw_reads.items()}
                        raw_wakes = getattr(module, 'WAKES', None)
                        if isinstance(raw_wakes, dict):
                            wakes = {str(k): str(v) for k, v in raw_wakes.items()}

                entry = WidgetPluginEntry(
                    template_id=tid,
                    bundle_dir=child,
                    manifest=raw,
                    category=category,
                    prompt_card=prompt_card,
                    keywords=keywords,
                    order=order,
                    available=raw.get('available') is not False,
                    source_py=source_py,
                    trusted=trusted,
                    module=module,
                    source_types=source_types,
                    action_prefixes=action_prefixes,
                    private_source=private_source,
                    reads=reads,
                    wakes=wakes,
                )
                entries[tid] = entry

        self._entries = entries
        self._rebuild_indexes()
        self._loaded = True
        self._revision += 1

    @property
    def revision(self) -> int:
        self.ensure_loaded()
        return self._revision

    def register(self, entry: WidgetPluginEntry) -> int:
        self.ensure_loaded()
        self._entries[entry.template_id] = entry
        self._rebuild_indexes()
        self._revision += 1
        return self._revision

    def unregister(self, template_id: str) -> bool:
        self.ensure_loaded()
        if template_id not in self._entries:
            return False
        self._entries.pop(template_id, None)
        self._rebuild_indexes()
        self._revision += 1
        return True

    def ensure_loaded(self) -> None:
        if not self._loaded:
            self.reload()

    def entries(self) -> list[WidgetPluginEntry]:
        self.ensure_loaded()
        return sorted(self._entries.values(), key=lambda e: (e.order, e.template_id))

    def get(self, template_id: str) -> WidgetPluginEntry | None:
        self.ensure_loaded()
        return self._entries.get(template_id)

    def source_types(self) -> frozenset[str]:
        self.ensure_loaded()
        return frozenset(self._by_source.keys())

    def private_sources(self) -> frozenset[str]:
        self.ensure_loaded()
        return frozenset(st for st, entry in self._by_source.items() if entry.private_source)

    def plugin_for_source(self, src_type: str) -> WidgetPluginEntry | None:
        self.ensure_loaded()
        return self._by_source.get(src_type)

    def plugin_for_action(self, action: str, src_type: str = '') -> WidgetPluginEntry | None:
        self.ensure_loaded()
        if src_type and src_type in self._by_source:
            entry = self._by_source[src_type]
            if entry.module is not None and callable(getattr(entry.module, 'on_action', None)):
                if not entry.action_prefixes or any(action.startswith(p) for p in entry.action_prefixes):
                    return entry
        for prefix, entry in self._by_action_prefix:
            if action.startswith(prefix) and entry.module is not None and callable(getattr(entry.module, 'on_action', None)):
                return entry
        return None

    def reads_map(self) -> dict[str, str]:
        self.ensure_loaded()
        out: dict[str, str] = {}
        for entry in self._entries.values():
            out.update(entry.reads)
        return out

    def wakes_map(self) -> dict[str, str]:
        self.ensure_loaded()
        out: dict[str, str] = {}
        for entry in self._entries.values():
            out.update(entry.wakes)
        return out

    def resolve_source(
        self,
        src_type: str,
        broker: Any,
        settings: dict[str, Any],
        state: dict[str, Any],
    ) -> tuple[bool, dict[str, Any] | None]:
        entry = self.plugin_for_source(src_type)
        if entry is None or entry.module is None:
            return (False, None)
        resolver = getattr(entry.module, 'resolve', None)
        if not callable(resolver):
            return (False, None)
        return (True, resolver(broker, settings, state))

    def refresh_policy(
        self,
        src_type: str,
        settings: dict[str, Any],
        state: dict[str, Any],
    ) -> dict[str, Any] | None:
        entry = self.plugin_for_source(src_type)
        if entry is None or entry.module is None:
            return None
        fn = getattr(entry.module, 'refresh_policy', None)
        if callable(fn):
            res = fn(settings, state)
            if isinstance(res, dict):
                return res
        const = getattr(entry.module, 'REFRESH_POLICY', None)
        return dict(const) if isinstance(const, dict) else None


_DEFAULT_REGISTRY: WidgetRegistry | None = None


def default_registry() -> WidgetRegistry:
    global _DEFAULT_REGISTRY
    if _DEFAULT_REGISTRY is None:
        _DEFAULT_REGISTRY = WidgetRegistry()
    return _DEFAULT_REGISTRY
