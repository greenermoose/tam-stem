#!/usr/bin/env python3
"""Owned theme, background, font and branding writers. No inherited fallback.

Generated themes are published only after validation. Private journals preserve
original bytes and link identities before writers run, and restore on failure.
"""
import contextlib
import ctypes
import ctypes.util
import filecmp
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import struct
import sys
import tempfile
import tomllib
import uuid
import zlib
from xml.sax.saxutils import escape
import xml.etree.ElementTree as ET

HOME = Path.home()
CONFIG = Path(os.environ.get('XDG_CONFIG_HOME') or HOME / '.config')
STATE = Path(os.environ.get('XDG_STATE_HOME') or HOME / '.local/state') / 'tamlinux'
CACHE = Path(os.environ.get('XDG_CACHE_HOME') or HOME / '.cache') / 'tamlinux'
CURRENT = STATE / 'current'
BACKGROUND_SELECTION = CURRENT / 'background.selection'
ASSETS = Path(os.environ.get('TAMLINUX_ASSETS_DIR') or Path(__file__).resolve().parents[1] / 'assets')
IMAGE_SUFFIXES = {'.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp'}
GTK_THEME_KEYS = tuple('/org/gnome/desktop/interface/' + key
                       for key in ('color-scheme', 'gtk-theme', 'icon-theme'))

def gtk_read(executable):
    values = {}
    for key in GTK_THEME_KEYS:
        value = run(executable, 'read', key, capture=True).stdout
        if len(value) > 65536:
            raise ValueError('GTK value exceeds limit')
        values[key] = value.strip() or None
    return values

def run(command, *args, check=True, capture=False, env=None):
    return subprocess.run([command, *map(str, args)], check=check,
                          stdout=subprocess.PIPE if capture else None,
                          text=True, env=env, timeout=45)

def name(value):
    value = re.sub(r'<[^>]+>', '', value).lower().replace(' ', '-')
    if not re.fullmatch(r'[a-z0-9_][a-z0-9._+-]{0,127}', value):
        raise ValueError('invalid theme name')
    return value

def atomic(path, data=None, link=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.parent / ('.' + path.name + '.' + uuid.uuid4().hex)
    try:
        if link is not None:
            temporary.symlink_to(link)
        else:
            temporary.write_bytes(data.encode() if isinstance(data, str) else data)
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)

def publish_theme_directory(stage, destination, archive=None):
    """Publish atomically and retain the old directory, including late writes."""
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.parent / ('.theme-publish-' + uuid.uuid4().hex)
    shutil.copytree(stage, temporary, symlinks=True)
    exchanged = False
    try:
        if not destination.exists() and not destination.is_symlink():
            os.replace(temporary, destination)
            return None
        libc = ctypes.CDLL(None, use_errno=True)
        rename = getattr(libc, 'renameat2', None)
        if rename is None:
            raise OSError('atomic theme exchange is unavailable')
        rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        rename.restype = ctypes.c_int
        if rename(-100, os.fsencode(temporary), -100, os.fsencode(destination), 2) != 0:
            error = ctypes.get_errno()
            raise OSError(error, os.strerror(error))
        exchanged = True
        if temporary.is_dir() and not temporary.is_symlink():
            archive = archive or (STATE / 'theme-generations' / ('retired-' + uuid.uuid4().hex))
            archive.parent.mkdir(parents=True, exist_ok=True)
            os.replace(temporary, archive)
            return archive
        remove(temporary)
        return None
    finally:
        # If archiving failed after exchange, leave the old directory in place
        # for recovery rather than deleting a user's concurrent writes.
        if not exchanged:
            remove(temporary)


def background_selection_data(target, theme=None):
    """Describe an active background image cleanly without generation or store paths."""
    resolved = Path(target).resolve()
    active_bg = (CURRENT / 'theme/backgrounds').resolve()
    if resolved.is_relative_to(active_bg):
        return {'format': 1, 'kind': 'theme',
                'theme': name(theme) if theme else selected(),
                'file': resolved.relative_to(active_bg).as_posix()}
    generations = (STATE / 'theme-generations').resolve()
    if resolved.is_relative_to(generations):
        parts = resolved.relative_to(generations).parts
        if 'backgrounds' in parts:
            index = parts.index('backgrounds')
            if index >= 1 and index + 1 < len(parts):
                gen = parts[0]
                inferred = None if gen.startswith('retired-') else gen.split('.', 1)[0]
                chosen = name(theme or inferred or selected())
                return {'format': 1, 'kind': 'theme', 'theme': chosen,
                        'file': Path(*parts[index + 1:]).as_posix()}
    for base in (ASSETS / 'themes', CONFIG / 'tamlinux/themes'):
        resolved_base = base.resolve()
        if resolved.is_relative_to(resolved_base):
            parts = resolved.relative_to(resolved_base).parts
            if len(parts) >= 3 and parts[1] == 'backgrounds':
                return {'format': 1, 'kind': 'theme', 'theme': name(parts[0]),
                        'file': Path(*parts[2:]).as_posix()}
    resolved_home = HOME.resolve()
    if resolved.is_relative_to(resolved_home):
        return {'format': 1, 'kind': 'home',
                'path': resolved.relative_to(resolved_home).as_posix()}
    return {'format': 1, 'kind': 'path', 'path': str(resolved)}


def write_background_selection(payload):
    atomic(BACKGROUND_SELECTION, json.dumps(payload, sort_keys=True) + '\n')


def read_background_selection():
    if not BACKGROUND_SELECTION.is_file() or BACKGROUND_SELECTION.is_symlink():
        return None
    data = json.loads(BACKGROUND_SELECTION.read_text())
    if not isinstance(data, dict) or data.get('format') != 1:
        raise ValueError('unsupported background selection format')
    return data


def resolve_background_selection(data, theme=None):
    kind = data.get('kind')
    if kind == 'theme':
        sel_theme = name(data.get('theme', ''))
        rel = Path(data.get('file', ''))
        if rel.is_absolute() or '..' in rel.parts or not str(data.get('file', '')):
            raise ValueError('invalid theme background relative path')
        for root in (CURRENT / 'theme/backgrounds',
                     CONFIG / 'tamlinux/backgrounds' / sel_theme,
                     CONFIG / 'tamlinux/themes' / sel_theme / 'backgrounds',
                     ASSETS / 'themes' / sel_theme / 'backgrounds'):
            candidate = root / rel
            if candidate.is_file() and candidate.suffix.lower() in IMAGE_SUFFIXES:
                return candidate
        # A missing image is not a choice; the caller keeps what is shown.
        return None
    if kind == 'home':
        rel = Path(data.get('path', ''))
        if rel.is_absolute() or '..' in rel.parts or not str(data.get('path', '')):
            raise ValueError('invalid home background relative path')
        candidate = HOME / rel
        if candidate.is_file() and candidate.suffix.lower() in IMAGE_SUFFIXES:
            return candidate
        return None
    if kind == 'path':
        candidate = Path(data.get('path', ''))
        if candidate.is_absolute() and candidate.is_file() and candidate.suffix.lower() in IMAGE_SUFFIXES:
            return candidate
        return None
    raise ValueError('unknown background selection kind')


def preserve_active_background():
    """Detach a background inside the active directory before it is replaced."""
    background = CURRENT / 'background'
    active = CURRENT / 'theme'
    if not background.is_symlink() or active.is_symlink() or not active.is_dir():
        return
    target = background.resolve()
    if not target.is_file() or not target.is_relative_to(active.resolve()):
        return
    saved_dir = STATE / 'theme-generations' / ('background-' + uuid.uuid4().hex)
    saved_dir.mkdir(parents=True)
    saved = saved_dir / target.name
    shutil.copy2(target, saved)
    atomic(background, link=saved)


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink(missing_ok=True)

class Journal:
    def __init__(self, kind, paths, dconf=None):
        base = STATE / 'settings-recovery'
        base.mkdir(parents=True, exist_ok=True)
        self.directory = Path(tempfile.mkdtemp(prefix=kind + '.', dir=base))
        self.entries = []
        self.retired_theme = None
        self.dconf = dconf
        self.gtk_before = gtk_read(dconf) if dconf else None
        self.gtk_after_failure = None
        for index, path in enumerate(dict.fromkeys(map(Path, paths))):
            entry = {'path': str(path), 'present': path.exists() or path.is_symlink()}
            if entry['present']:
                saved = self.directory / str(index)
                if path.is_symlink():
                    entry['symlink'] = os.readlink(path)
                    # Preserve the original link and what its reader sees.
                if path.is_dir():
                    shutil.copytree(path, saved, symlinks=True)
                    entry['directory'] = True
                elif path.exists():
                    shutil.copy2(path, saved)
                entry['saved'] = str(index) if saved.exists() else None
            self.entries.append(entry)
        self.status('prepared')

    def status(self, status):
        atomic(self.directory / 'manifest.json', json.dumps(
            {'schema': 1, 'status': status, 'files': self.entries,
             **({'gtkBefore': self.gtk_before} if self.gtk_before is not None else {}),
             **({'gtkAfterFailure': self.gtk_after_failure} if self.gtk_after_failure is not None else {}),
             **({'retiredTheme': str(self.retired_theme)} if self.retired_theme else {})}, indent=2) + '\n')

    def restore(self):
        # Capture every observed post-failure path before restoring any of the
        # originals. Adapters and users may have written since the snapshot.
        later = self.directory / 'after-failure'
        later.mkdir(mode=0o700)
        for index, entry in enumerate(self.entries):
            path = Path(entry['path'])
            observed = {'present': path.exists() or path.is_symlink()}
            if observed['present']:
                saved = later / str(index)
                if path.is_symlink():
                    observed['symlink'] = os.readlink(path)
                    saved.symlink_to(observed['symlink'])
                    if path.is_file():
                        target_saved = later / (str(index) + '.target')
                        shutil.copy2(path, target_saved)
                        observed['targetSaved'] = str(target_saved.relative_to(self.directory))
                elif path.is_dir():
                    shutil.copytree(path, saved, symlinks=True)
                    observed['directory'] = True
                else:
                    shutil.copy2(path, saved)
                observed['saved'] = str(saved.relative_to(self.directory))
            entry['afterFailure'] = observed
            if 'symlink' in entry and not entry.get('directory'):
                target = Path(entry['symlink'])
                if not target.is_absolute():
                    target = path.parent / target
                target_state = {'present': target.exists()}
                if target.is_file():
                    if observed.get('symlink') == entry['symlink'] and observed.get('targetSaved'):
                        target_state['saved'] = observed['targetSaved']
                    else:
                        target_saved = later / (str(index) + '.original-target')
                        shutil.copy2(target, target_saved)
                        target_state['saved'] = str(target_saved.relative_to(self.directory))
                entry['originalTargetAfterFailure'] = target_state
        if self.dconf:
            self.gtk_after_failure = gtk_read(self.dconf)
        self.status('restoring-after-failure')
        for entry in reversed(self.entries):
            path = Path(entry['path'])
            remove(path)
            if entry['present']:
                path.parent.mkdir(parents=True, exist_ok=True)
                if 'symlink' in entry:
                    atomic(path, link=entry['symlink'])
                elif entry.get('directory'):
                    shutil.copytree(self.directory / entry['saved'], path, symlinks=True)
                else:
                    shutil.copy2(self.directory / entry['saved'], path)
        if self.dconf:
            for key, value in self.gtk_before.items():
                if value is None:
                    run(self.dconf, 'reset', key)
                else:
                    run(self.dconf, 'write', key, value)
            if gtk_read(self.dconf) != self.gtk_before:
                raise ValueError('GTK settings were not restored')
        for entry in self.entries:
            if 'symlink' not in entry or entry.get('directory'):
                continue
            path = Path(entry['path'])
            saved = entry.get('saved')
            if saved:
                original = self.directory / saved
                if (not path.is_file() or not filecmp.cmp(path, original, shallow=False)
                        or stat.S_IMODE(path.stat().st_mode) != stat.S_IMODE(original.stat().st_mode)):
                    raise ValueError(f'symlink target changed during theme apply: {path}')
            elif path.exists():
                raise ValueError(f'previously unavailable symlink target now exists: {path}')
        self.status('restored-after-failure')

@contextlib.contextmanager
def transaction(kind, paths, dconf=None):
    journal = Journal(kind, paths, dconf)
    try:
        yield journal
    except BaseException as original:
        try:
            journal.restore()
        except (OSError, ValueError, subprocess.SubprocessError) as recovery:
            raise ValueError(f'operation failed: {original}; recovery incomplete: {recovery}; '
                             f'inspect journal {journal.directory}') from recovery
        raise
    else:
        journal.status('completed')

def selected():
    path = CURRENT / 'theme.name'
    return name(path.read_text().strip()) if path.exists() else 'tokyo-night'

def themes():
    return sorted({p.name for base in (ASSETS / 'themes', CONFIG / 'tamlinux/themes')
                   if base.is_dir() for p in base.iterdir() if p.is_dir()
                   and re.fullmatch(r'[a-z0-9_][a-z0-9._+-]{0,127}', p.name)})

def images(*directories):
    return sorted({p.absolute() for base in directories if base.is_dir()
                   for p in base.iterdir() if p.is_file() and p.suffix.lower() in IMAGE_SUFFIXES}, key=str)

def background_paths():
    return images(CURRENT / 'theme/backgrounds', CONFIG / 'tamlinux/backgrounds' / selected())

def retired_background(path, theme):
    """Only retire bundled selections, never a same-named personal image."""
    retired = json.loads((ASSETS / 'retired-backgrounds.json').read_text())['backgrounds']
    if theme + '/backgrounds/' + path.name not in retired:
        return False
    roots = [STATE / 'theme-generations', ASSETS / 'themes']
    # Prior immutable package outputs remain valid rollback inputs.
    parts = path.parts
    packaged = (len(parts) > 4 and parts[:3] == ('/', 'nix', 'store')
                and '/share/tamlinux/assets/themes/' in str(path))
    return packaged or any(path.is_relative_to(root) for root in roots)

def sync_shell():
    # A stopped shell is valid during staging/fresh provisioning.
    for service, method in (('theme', 'reload'), ('background', 'refresh')):
        try: run('tam-shell', '-q', service, method, check=False)
        except (OSError, subprocess.SubprocessError): pass

def stage_tree(source, destination, restricted=False):
    destination.mkdir(parents=True, exist_ok=True)
    for item in source.iterdir():
        if item.name.startswith('.'):
            continue
        if restricted and (item.is_symlink() or item.suffix == '.lua' or item.name in
                           {'alacritty.toml', 'foot.ini', 'ghostty.conf', 'kitty.conf', 'vscode.json'}):
            continue
        target = destination / item.name
        if item.is_dir():
            stage_tree(item, target, restricted)
        elif item.is_file():
            shutil.copyfile(item, target)

ADAPTERS = ['foot', 'tmux', 'gnome', 'browser', 'pi', 'claude', 't3code', 'vscode', 'obsidian', 'keyboard']

def application_paths():
    paths = [CONFIG / 'gtk-4.0/gtk.css',
             CONFIG / 'Code/User/settings.json', CONFIG / 'Code - Insiders/User/settings.json',
             CONFIG / 'VSCodium/User/settings.json', CONFIG / 'Cursor/User/settings.json',
             *[HOME / base / 'extensions' / leaf for base in ('.vscode', '.vscode-insiders', '.vscode-oss', '.cursor') for leaf in ('tam-theme', 'extensions.json', '.obsolete')],
             HOME / '.pi/agent/themes/tam-system.json', HOME / '.pi/agent/settings.json',
             Path(os.environ.get('CLAUDE_CONFIG_DIR') or HOME / '.claude') / 'themes/tamlinux.json',
             Path(os.environ.get('CLAUDE_CONFIG_DIR') or HOME / '.claude') / 'settings.json',
             Path(os.environ.get('T3CODE_HOME') or HOME / '.t3') / 'userdata/themes/tamlinux.json']
    obsidian = CONFIG / 'obsidian/obsidian.json'
    if obsidian.exists():
        vaults = json.loads(obsidian.read_text()).get('vaults', {}).values()
        paths += [Path(v['path']) / '.obsidian/themes/Tamlinux' for v in vaults]
    return paths


def gtk4_media_supported():
    """GTK 4.20 added colour-scheme CSS media queries."""
    try:
        library = ctypes.util.find_library('gtk-4')
        if not library:
            return False
        gtk = ctypes.CDLL(library)
        return (gtk.gtk_get_major_version(), gtk.gtk_get_minor_version()) >= (4, 20)
    except (OSError, AttributeError):
        return False


def prepare_gtk4_pair(stage, theme):
    """Generate both built-in Tamarack variants without changing user CSS."""
    if theme not in ('tamarack-dark', 'tamarack-light'):
        return False
    other = 'tamarack-light' if theme.endswith('dark') else 'tamarack-dark'
    # Arbitrary personal CSS may contain top-level-only rules. Preserve it and
    # leave it in control rather than embedding it into a media query.
    overrides = [CONFIG / 'tamlinux/themed/gtk4.css.tpl',
                 CONFIG / 'tamlinux/themed/gtk4-adaptive.css.tpl',
                 CONFIG / 'tamlinux/themes' / theme / 'gtk4.css',
                 CONFIG / 'tamlinux/themes' / other / 'gtk4.css',
                 CONFIG / 'tamlinux/themes' / theme / 'gtk4-adaptive.css',
                 CONFIG / 'tamlinux/themes' / other / 'gtk4-adaptive.css']
    if any(path.exists() or path.is_symlink() for path in overrides):
        return False
    with tempfile.TemporaryDirectory(prefix='gtk4-pair-', dir=STATE / 'theme-generations') as scratch:
        alternate = Path(scratch)
        (alternate / 'colors.toml').write_text(tamarack_colors(other.removeprefix('tamarack-')))
        user = CONFIG / 'tamlinux/themes' / other
        if user.is_dir():
            stage_tree(user, alternate, (user / '.git').exists())
        run('tam-theme-colors-from-alacritty', alternate)
        run('tam-theme-set-templates', env=dict(os.environ, TAMLINUX_THEME_STAGE=str(alternate)))
        current_css = (stage / 'gtk4.css').read_text()
        other_css = (alternate / 'gtk4.css').read_text()
        if any('{{' in css for css in (current_css, other_css)):
            raise ValueError('unresolved GTK 4 palette template')
        styles = {theme.removeprefix('tamarack-'): current_css,
                  other.removeprefix('tamarack-'): other_css}
        (stage / 'gtk4-adaptive.css').write_text(''.join(
            f'@media (prefers-color-scheme: {mode}) {{\n{styles[mode]}\n}}\n'
            for mode in ('dark', 'light')))
    return True


def apply_gtk4_link(enabled):
    """Manage only our exact symlink; never replace a personal GTK file."""
    path = CONFIG / 'gtk-4.0/gtk.css'
    target = str(CURRENT / 'theme/gtk4-adaptive.css')
    owned = path.is_symlink() and os.readlink(path) == target
    if not enabled:
        if owned:
            path.unlink()
        return
    if owned:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        path.symlink_to(target)
    except FileExistsError:
        print(f'GTK 4: preserving existing personal stylesheet {path}', file=sys.stderr)

def tamarack_colors(variant):
    if variant not in ('dark', 'light'):
        raise ValueError('invalid Tamarack variant')
    tokens = tomllib.loads((ASSETS / 'tamarack.toml').read_text())[variant]
    required = ('background', 'surface', 'foreground', 'muted', 'primary', 'accent', 'danger', 'info')
    if any(not re.fullmatch(r'#[0-9a-fA-F]{6}', tokens.get(key, '')) for key in required):
        raise ValueError('invalid Tamarack colour token')
    def luminance(color):
        channels = [int(color[i:i+2], 16) / 255 for i in (1, 3, 5)]
        values = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in channels]
        return sum(a * b for a, b in zip(values, (0.2126, 0.7152, 0.0722)))
    def contrast(a, b):
        low, high = sorted((luminance(a), luminance(b)))
        return (high + 0.05) / (low + 0.05)
    for foreground in ('foreground', 'muted', 'primary', 'accent', 'danger', 'info'):
        for background in ('background', 'surface'):
            if contrast(tokens[foreground], tokens[background]) < 4.5:
                raise ValueError(f'Tamarack contrast fails for {foreground} on {background}')
    if contrast(tokens['background'], tokens['accent']) < 4.5:
        raise ValueError('Tamarack accent fill has insufficient contrast')
    # The existing adapter vocabulary is generated from these semantic tokens.
    mapped = dict(mode=variant, background=tokens['background'], surface=tokens['surface'], foreground=tokens['foreground'],
                  dark_background=tokens['surface'], lighter_background=tokens['surface'],
                  dark_foreground=tokens['muted'], light_foreground=tokens['foreground'],
                  accent_text=tokens['background'],
                  bright_foreground=tokens['foreground'], muted=tokens['muted'],
                  accent=tokens['accent'], selection=tokens['accent'],
                  hyprland_active_border=tokens['primary'], hyprland_inactive_border=tokens['muted'],
                  selection_background=tokens['accent'], selection_foreground=tokens['background'],
                  red=tokens['danger'], green=tokens['primary'], yellow=tokens['accent'],
                  blue=tokens['info'], cyan=tokens['info'], magenta=tokens['danger'],
                  orange=tokens['accent'], brown=tokens['muted'])
    for name in ('red', 'green', 'yellow', 'blue', 'cyan', 'magenta'):
        mapped['bright_' + name] = mapped[name]
    return ''.join(f'{key} = "{value}"\n' for key, value in mapped.items())


def solid_png(color):
    pixel = bytes.fromhex(color[1:])
    def chunk(kind, data):
        return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', zlib.crc32(kind + data))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('!IIBBBBB', 1, 1, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b'\x00' + pixel)) + chunk(b'IEND', b'')


def tamarack_preview(variant):
    # Small generated swatch, so the picker and theme share one colour source.
    colors = tomllib.loads(tamarack_colors(variant))
    swatches = [colors[key] for key in ('background', 'foreground', 'green', 'accent')]
    rgb = [bytes.fromhex(color[1:]) for color in swatches]
    width, height = 128, 72
    scan = b''.join(b'\x00' + b''.join(rgb[min(x // 32, 3)] for x in range(width)) for _ in range(height))
    def chunk(kind, data):
        return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', zlib.crc32(kind + data))
    payload = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('!IIBBBBB', width, height, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(scan)) + chunk(b'IEND', b'')
    digest = hashlib.sha256(payload).hexdigest()[:16]
    path = CACHE / 'theme-swatches' / f'{variant}-{digest}.png'
    if not path.exists(): atomic(path, payload)
    return path


def make_tamarack_surfaces_opaque(stage, user, colors):
    """Keep built-in Tamarack cards solid without replacing user theme sections."""
    path = stage / 'shell.toml'
    if not path.is_file() or (user / 'shell.toml').exists():
        return
    sections = {'tooltip', 'launcher', 'menu', 'polkit', 'lock', 'image-picker'}
    text = path.read_text()
    chunks = re.split(r'(?=^\[[^]\n]+\]\s*$)', text, flags=re.MULTILINE)
    for index, chunk in enumerate(chunks):
        match = re.match(r'^\[([^]\n]+)\]', chunk)
        if not match or match[1] not in sections or (user / ('shell.' + match[1] + '.toml')).exists():
            continue
        chunk = re.sub(r'(?m)^(background-alpha\s*=\s*)[0-9.]+', r'\g<1>1.0', chunk)
        chunk = re.sub(r'(?m)^(scrim-alpha\s*=\s*)[0-9.]+', r'\g<1>1.0', chunk)
        if match[1] in ('launcher', 'menu'):
            chunk = re.sub(r'(?m)^(selected-background\s*=\s*)"[^"]*"',
                           lambda m: m.group(1) + '"' + colors['surface'] + '"', chunk)
            chunk = re.sub(r'(?m)^(selected-background-alpha\s*=\s*)[0-9.]+', r'\g<1>1.0', chunk)
        chunks[index] = chunk
    path.write_text(''.join(chunks))


def set_theme(value, refresh=False, apply=True):
    theme = name(value)
    builtin, user = ASSETS / 'themes' / theme, CONFIG / 'tamlinux/themes' / theme
    if not builtin.is_dir() and not user.is_dir():
        raise ValueError(f'theme {theme!r} does not exist')
    generations = STATE / 'theme-generations'
    generations.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=theme + '.', dir=generations))
    published = False
    try:
        if builtin.is_dir(): stage_tree(builtin, stage)
        if theme in ('tamarack-dark', 'tamarack-light'):
            variant = theme.removeprefix('tamarack-')
            (stage / 'colors.toml').write_text(tamarack_colors(variant))
        if user.is_dir():
            restricted = (user / '.git').exists()
            stage_tree(user, stage, restricted)
            if restricted and not (stage / 'colors.toml').exists() and (user / 'alacritty.toml').is_file() and not (user / 'alacritty.toml').is_symlink():
                with tempfile.TemporaryDirectory() as scratch:
                    scratch = Path(scratch)
                    shutil.copyfile(user / 'alacritty.toml', scratch / 'alacritty.toml')
                    run('tam-theme-colors-from-alacritty', scratch)
                    if (scratch / 'colors.toml').exists(): shutil.copyfile(scratch / 'colors.toml', stage / 'colors.toml')
        run('tam-theme-colors-from-alacritty', stage)
        colors = tomllib.loads((stage / 'colors.toml').read_text())
        for key in ('background', 'foreground'):
            if not re.fullmatch(r'#[0-9a-fA-F]{6}', colors.get(key, colors.get('color0' if key == 'background' else 'color7', ''))):
                raise ValueError('theme requires a valid foreground and background')
        if theme in ('tamarack-dark', 'tamarack-light') and not (user / 'backgrounds/tamarack.png').exists():
            atomic(stage / 'backgrounds/tamarack.png', solid_png(colors.get('background', colors.get('color0'))))
        run('tam-theme-set-templates', env=dict(os.environ, TAMLINUX_THEME_STAGE=str(stage)))
        if theme in ('tamarack-dark', 'tamarack-light') and re.fullmatch(r'#[0-9a-fA-F]{6}', str(colors.get('surface', ''))):
            make_tamarack_surfaces_opaque(stage, user, colors)
            foot = stage / 'foot.ini'
            if foot.is_file() and not (user / 'foot.ini').exists():
                data = foot.read_text()
                if data.startswith('[colors-dark]\n') and '[colors-light]' not in data:
                    foot.write_text(data + '\n' + data.replace('[colors-dark]', '[colors-light]', 1))
        gtk4_pair = False
        if apply and not os.environ.get('TAMLINUX_THEME_OFFLINE'):
            try:
                gtk4_pair = prepare_gtk4_pair(stage, theme)
            except (OSError, ValueError, UnicodeError, subprocess.SubprocessError) as error:
                print(f'GTK 4: adaptive palette unavailable; preserving theme switch: {error}', file=sys.stderr)
        elif apply and os.environ.get('TAMLINUX_THEME_OFFLINE'):
            # Offline changes deliberately skip application adapters. Keep the
            # existing managed target readable when the active directory moves.
            link = CONFIG / 'gtk-4.0/gtk.css'
            previous = CURRENT / 'theme/gtk4-adaptive.css'
            if (link.is_symlink() and os.readlink(link) == str(previous) and previous.is_file()
                    and not (stage / 'gtk4-adaptive.css').exists()):
                shutil.copyfile(previous, stage / 'gtk4-adaptive.css')
        for item in stage.glob('*'):
            if item.suffix in {'.toml', '.ini', '.json', '.conf', '.lua', '.theme', '.css', '.micro'} and '{{' in item.read_text():
                raise ValueError(f'unresolved template in {item.name}')
        try:
            previous_theme = selected()
        except (ValueError, UnicodeError):
            previous_theme = ''
        preserved_selection = None
        if (CURRENT / 'background').exists():
            try:
                preserved_selection = background_selection_data((CURRENT / 'background').resolve(), theme=previous_theme or None)
            except (OSError, ValueError):
                preserved_selection = read_background_selection()
        elif BACKGROUND_SELECTION.exists():
            try:
                preserved_selection = read_background_selection()
            except (OSError, ValueError):
                preserved_selection = None
        gtk4_link = CONFIG / 'gtk-4.0/gtk.css'
        gtk4_target = str(CURRENT / 'theme/gtk4-adaptive.css')
        gtk4_was_owned = gtk4_link.is_symlink() and os.readlink(gtk4_link) == gtk4_target
        previous_gtk4 = (CURRENT / 'theme/gtk4-adaptive.css').read_bytes() if gtk4_was_owned and (CURRENT / 'theme/gtk4-adaptive.css').is_file() else None
        if not apply and gtk4_was_owned and not (stage / 'gtk4-adaptive.css').exists():
            prepare_gtk4_pair(stage, theme)
            if not (stage / 'gtk4-adaptive.css').exists() and previous_gtk4 is not None:
                (stage / 'gtk4-adaptive.css').write_bytes(previous_gtk4)
        paths = [CURRENT / 'theme', CURRENT / 'theme.name', CURRENT / 'background', BACKGROUND_SELECTION] + (application_paths() if apply else [])
        dconf = None
        if apply and not os.environ.get('TAMLINUX_THEME_OFFLINE') and os.environ.get('DBUS_SESSION_BUS_ADDRESS'):
            if os.environ.get('GSETTINGS_BACKEND', 'dconf') not in ('', 'dconf'):
                raise ValueError('cannot preserve GNOME settings with this GSettings backend')
            dconf = shutil.which('dconf')
            if not dconf or not Path(dconf).is_absolute():
                raise ValueError('dconf is required to preserve GNOME settings')
        with transaction('theme', paths, dconf) as journal:
            # Keep a personal background valid when the old active directory
            # is exchanged. Old generations remain available for rollback.
            preserve_active_background()
            planned_archive = generations / ('retired-' + uuid.uuid4().hex)
            journal.retired_theme = planned_archive
            journal.status('prepared')
            journal.retired_theme = publish_theme_directory(stage, CURRENT / 'theme', planned_archive)
            atomic(CURRENT / 'theme.name', theme + '\n')
            old = (CURRENT / 'background').resolve()
            background = CURRENT / 'background'
            if (not background.exists() and not background.is_symlink()) or (old.is_file() and previous_theme and retired_background(old, previous_theme)):
                choices = images(stage / 'backgrounds', CONFIG / 'tamlinux/backgrounds' / theme)
                if choices:
                    old = (CURRENT / 'background').resolve()
                    index = next((i for i,p in enumerate(choices) if p.resolve() == old), -1)
                    atomic(CURRENT / 'background', link=choices[(index + 1) % len(choices)])
                    preserved_selection = background_selection_data((CURRENT / 'background').resolve(), theme=theme)
            if preserved_selection is not None:
                write_background_selection(preserved_selection)
            if apply and not os.environ.get('TAMLINUX_THEME_OFFLINE'):
                gtk4_supported = gtk4_media_supported() if gtk4_pair else False
                if theme in ('tamarack-dark', 'tamarack-light') and not gtk4_pair:
                    print('GTK 4: personal or unavailable theme styles are not replaced.', file=sys.stderr)
                elif gtk4_pair and not gtk4_supported:
                    print('GTK 4: adaptive colours need GTK 4.20 or newer.', file=sys.stderr)
                apply_gtk4_link(gtk4_pair and gtk4_supported)
                for adapter in ADAPTERS: run('tam-theme-set-' + adapter, env=dict(os.environ, TAMLINUX_THEME_JOURNALED='1'))
                for app in ('terminal', 'hyprctl', 'btop', 'opencode', 'helix'):
                    run('tam-restart-' + app, check=False)
                run('tam-hook', 'theme-set', theme)
        published = True
        gtk4_owned = gtk4_link.is_symlink() and os.readlink(gtk4_link) == gtk4_target
        current_gtk4 = (CURRENT / 'theme/gtk4-adaptive.css').read_bytes() if gtk4_owned and (CURRENT / 'theme/gtk4-adaptive.css').is_file() else None
        if apply and not os.environ.get('TAMLINUX_THEME_OFFLINE') and (gtk4_owned or gtk4_was_owned) and previous_gtk4 != current_gtk4:
            print('GTK 4: restart already-open applications to load changed theme colours.', file=sys.stderr)
        if apply: sync_shell()
    except BaseException:
        # A completed publication can have background links into this
        # generation; a failed transaction restored the previous selection.
        if not published:
            remove(stage)
        if apply: sync_shell()
        raise

def set_background(value):
    path = Path(value).resolve(strict=True)
    if not path.is_file() or path.suffix.lower() not in IMAGE_SUFFIXES:
        raise ValueError('background must be an image file')
    selection = background_selection_data(path)
    with transaction('background', [CURRENT / 'background', BACKGROUND_SELECTION]):
        atomic(CURRENT / 'background', link=path)
        write_background_selection(selection)
    run('tam-shell', '-q', 'background', 'set', path, check=False)


def sync_state():
    """Rebuild derived current/theme and current/background offline from portable state."""
    theme = selected()
    selection = read_background_selection()
    set_theme(theme, refresh=False, apply=False)
    if selection is None:
        selection = read_background_selection()
    if selection is None:
        return
    resolved = resolve_background_selection(selection, theme=theme)
    if resolved is None:
        # The saved selection names an image that no longer exists. Before
        # rebuilding, set_theme() recorded the image that was showing; keep
        # it rather than substitute an unrelated one.
        shown = read_background_selection()
        if shown is not None and shown != selection:
            resolved = resolve_background_selection(shown, theme=theme)
    if resolved is None and not (CURRENT / 'background').exists():
        # Nothing is showing: the theme's own first image, then personal ones.
        choices = images(CURRENT / 'theme/backgrounds') or images(CONFIG / 'tamlinux/backgrounds' / theme)
        resolved = choices[0] if choices else None
    if resolved is not None:
        atomic(CURRENT / 'background', link=resolved)
        write_background_selection(background_selection_data(resolved, theme=theme))

def install_theme(url):
    if not url:
        url = run('tam-prompt', 'input', '--placeholder=Git repo URL', capture=True).stdout.strip()
    if not url: return
    if not (re.fullmatch(r'https://[^\s]+', url) or re.fullmatch(r'[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+:[^\s]+', url)) or 'omarchy.org' in url.lower():
        raise ValueError('expected an independent HTTPS or SSH git URL')
    theme = name(re.sub(r'^(?:tamlinux-|omarchy-)|-theme$', '', url.rsplit('/', 1)[-1].removesuffix('.git')))
    base = CONFIG / 'tamlinux/themes'; base.mkdir(parents=True, exist_ok=True)
    destination = base / theme
    if destination.exists() or destination.is_symlink():
        raise ValueError('theme already exists; preserve/remove it before replacement')
    with tempfile.TemporaryDirectory(prefix='.install-', dir=base) as scratch:
        clone = Path(scratch) / 'theme'
        run('git', '-c', 'protocol.ext.allow=never', '-c', 'protocol.file.allow=never', 'clone', '--', url, clone)
        shutil.move(clone, destination)
    try:
        set_theme(theme)
    except BaseException:
        # Keep the failed import for inspection; never replace a working install.
        raise

def font_set(family):
    if not family or any(c in family for c in '\r\n\0'):
        raise ValueError('invalid font family')
    families = run('fc-list', '-f', '%{family}\n', capture=True).stdout.replace(',', '\n').splitlines()
    if family.casefold() not in {f.strip().casefold() for f in families}:
        raise ValueError(f'font {family!r} is not installed')
    paths = [CONFIG / 'alacritty/alacritty.toml', CONFIG / 'kitty/kitty.conf', CONFIG / 'ghostty/config', CONFIG / 'foot/foot.ini', CONFIG / 'fontconfig/conf.d/99-tamlinux-monospace.conf', CONFIG / 'fontconfig/fonts.conf']
    quoted = json.dumps(family, ensure_ascii=False)
    with transaction('font', paths):
        for path in paths[:4]:
            if not path.exists(): continue
            text = path.read_text()
            if path.suffix == '.toml': text = re.sub(r'(?m)(\bfamily\s*=\s*)"(?:\\.|[^"\\\n])*"', lambda m:m[1]+quoted, text)
            elif path.name == 'kitty.conf':
                text, n = re.subn(r'(?m)^\s*font_family\s+.*$', lambda m:'font_family '+family, text)
                if not n: text += '\nfont_family '+family+'\n'
            elif path.name == 'config':
                text, n = re.subn(r'(?m)^\s*font-family\s*=.*$', lambda m:'font-family = '+quoted, text)
                if not n: text += '\nfont-family = '+quoted+'\n'
            else:
                foot_family = family.replace('\\', '\\\\').replace(':', '\\:')
                text = re.sub(r'(?m)^font=(?:\\.|[^:\n])*', lambda m:'font='+foot_family, text)
            atomic(path, text)
        atomic(paths[-2], '<?xml version="1.0"?>\n<fontconfig><match target="pattern"><test name="family" qual="any"><string>monospace</string></test><edit name="family" mode="prepend_first" binding="strong"><string>'+escape(family)+'</string></edit></match></fontconfig>\n')
        # Apply the owned rule after any existing user matches. Preserve the
        # unrelated fontconfig tree, and reject malformed configuration before
        # committing a selection rather than silently discarding preferences.
        if paths[-1].exists():
            parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True))
            tree = ET.fromstring(paths[-1].read_text(), parser=parser)
            if tree.tag != 'fontconfig': raise ValueError('expected fontconfig root')
        else:
            tree = ET.Element('fontconfig')
            default = ET.SubElement(tree, 'include', {'ignore_missing': 'yes'})
            default.text = 'conf.d'
        for node in list(tree):
            if node.tag == 'include' and node.text == 'conf.d/99-tamlinux-monospace.conf': tree.remove(node)
        node = ET.SubElement(tree, 'include', {'ignore_missing': 'yes'})
        node.text = 'conf.d/99-tamlinux-monospace.conf'
        atomic(paths[-1], '<?xml version="1.0"?>\n' + ET.tostring(tree, encoding='unicode') + '\n')
    run('tam-restart-terminal', check=False)
    run('tam-restart-shell', check=False)
    run('tam-hook', 'font-set', family)

def branding(target, operation, image=None):
    destination = CONFIG / 'tamlinux/branding' / (target + '.txt')
    with transaction('branding-' + target, [destination]):
        if operation == 'reset':
            atomic(destination, (ASSETS / 'branding' / (target + '.txt')).read_bytes())
        elif operation == 'text':
            if not destination.exists(): atomic(destination, (ASSETS / 'branding' / (target + '.txt')).read_bytes())
            run('tam-launch-editor', destination)
        elif operation == 'image':
            if image is None:
                image = run('tam-file-select', '--title', 'Pick PNG or SVG', '--extensions', 'png svg', capture=True).stdout.strip()
            if not image: return
            arguments = ['--width', '54', '--height', '26']
            run('tam-transcode-ascii', image, destination, *arguments)
        else: raise ValueError('expected text, image or reset')
    run('tam-launch-about', check=False)

def main():
    action, *args = sys.argv[1:]
    os.umask(0o077)
    CURRENT.mkdir(parents=True, exist_ok=True)
    mutating = action in {'initialize', 'set', 'refresh', 'bg-set', 'bg-next', 'remove', 'install', 'font-set', 'branding-about'}
    with (open(CURRENT / '.theme.lock', 'a') if mutating else contextlib.nullcontext()) as lock:
        if mutating: fcntl.flock(lock, fcntl.LOCK_EX)
        if action == 'initialize' and args in ([], ['--sync']):
            # Initialization owns only absent fresh state, or regenerating
            # derived directories when portable state exists without them.
            if args == ['--sync']:
                sync_state()
            elif not any(path.exists() or path.is_symlink() for path in (CURRENT / 'theme', CURRENT / 'theme.name')):
                background = CURRENT / 'background'
                set_theme('tokyo-night', refresh=background.exists() or background.is_symlink(), apply=False)
            elif not os.path.lexists(CURRENT / 'theme') and (CURRENT / 'theme.name').is_file():
                sync_state()
            else:
                active = CURRENT / 'theme'
                if active.is_symlink() and active.is_dir():
                    source = active.resolve()
                    if source.is_relative_to((STATE / 'theme-generations').resolve()):
                        with transaction('theme-directory-migration', [active]):
                            publish_theme_directory(source, active)
        elif action == 'journal' and not args: print(Journal('theme-application', application_paths()).directory)
        elif action == 'set' and len(args) == 1: set_theme(args[0])
        elif action == 'refresh' and not args: set_theme(selected(), refresh=True)
        elif action == 'current' and not args: print(selected().replace('-', ' ').title())
        elif action == 'list' and not args: print('\n'.join(t.replace('-', ' ').title() for t in themes()))
        elif action == 'bg-set' and len(args) == 1: set_background(args[0])
        elif action == 'bg-next' and not args:
            choices = background_paths()
            if not choices: raise ValueError('no backgrounds for current theme')
            old = (CURRENT / 'background').resolve()
            index = next((i for i,p in enumerate(choices) if p.resolve() == old), -1)
            set_background(choices[(index + 1) % len(choices)])
        elif action == 'bg-install' and not args:
            path = CONFIG / 'tamlinux/backgrounds' / selected(); path.mkdir(parents=True, exist_ok=True)
            run('xdg-open', path)
        elif action == 'bg-switcher' and not args:
            run('tam-menu-images', '--selected', (CURRENT / 'background').resolve(), CURRENT / 'theme/backgrounds', CONFIG / 'tamlinux/backgrounds' / selected())
        elif action == 'switcher' and args in ([], ['--preload']):
            # Keep preview URLs alive after --preload returns. Picker readers
            # use immutable signature directories; concurrent queries cannot
            # replace or delete images another picker is still rendering.
            rows = []
            for theme in themes():
                for base in (CONFIG / 'tamlinux/themes', ASSETS / 'themes'):
                    source = base / theme
                    candidates = images(source) or images(source / 'backgrounds')
                    if not candidates and base == ASSETS / 'themes' and theme in ('tamarack-dark', 'tamarack-light'):
                        candidates = [tamarack_preview(theme.removeprefix('tamarack-'))]
                    if candidates:
                        preview = next((p for p in candidates if p.stem == 'preview'), candidates[0])
                        stat = preview.stat()
                        rows.append((theme, preview, stat.st_size, stat.st_mtime_ns))
                        break
            signature = hashlib.sha256(repr(rows).encode()).hexdigest()
            previews = CACHE / 'theme-picker' / signature
            previews.mkdir(parents=True, exist_ok=True)
            for theme, preview, *_ in rows:
                link = previews / (theme + preview.suffix)
                if not link.is_symlink(): atomic(link, link=preview)
            run('tam-menu-images', '--print-name', '--show-labels', '--filterable', '--lazy-thumbnails', '--selected', next(iter(previews.glob(selected()+'.*')), ''), *args, previews)
        elif action == 'remove' and len(args) <= 1:
            if not args and not (CONFIG/'tamlinux/themes').is_dir(): raise ValueError('no extra themes installed')
            theme = name(args[0] if args else run('tam-menu-select', 'Remove extra theme', *[p.name for p in (CONFIG/'tamlinux/themes').iterdir() if p.is_dir()], capture=True).stdout.strip())
            path = CONFIG / 'tamlinux/themes' / theme
            if not path.exists(): raise ValueError('no user theme by that name')
            if theme == selected(): set_theme('tokyo-night' if theme != 'tokyo-night' else next(t for t in themes() if t != theme))
            Journal('theme-remove', [path]); remove(path)
        elif action == 'install' and len(args) <= 1: install_theme(args[0] if args else '')
        elif action == 'font-set' and len(args) == 1: font_set(args[0])
        elif action == 'branding-about' and len(args) in (1,2): branding(action.removeprefix('branding-'), args[0], args[1] if len(args) == 2 else None)
        else: raise ValueError('invalid arguments for tam-theme-'+action)

if __name__ == '__main__':
    try: main()
    except (OSError, ValueError, ET.ParseError, subprocess.SubprocessError, StopIteration) as error:
        sys.exit(f'tamlinux theme: {error}')
