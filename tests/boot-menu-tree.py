"""Validate expanded template hierarchy without requiring a bootloader binary."""
from pathlib import Path
import re

base = Path('config/bootloaders')
expected = ['Live (icewm)', 'Other flavors', 'Safe / Survey', 'Start installer',
            'Advanced install options', 'Utilities']


def grub_tree(text):
    root = []
    stack = [root]
    blocks = []
    for line in text.splitlines():
        stripped = line.strip()
        match = re.match(r'\s*(menuentry|submenu)\s+[\'"]([^\'"]+)[\'"]', line)
        if match:
            if 'other' in blocks or 'other-menu' in blocks:
                blocks.append('open-other')
            else:
                node = [match[2], []]
                stack[-1].append(node)
                stack.append(node[1])
                blocks.append('open')
        elif stripped == '{':
            if blocks and blocks[-1] == 'open':
                blocks[-1] = 'menu'
            elif blocks and blocks[-1] == 'open-other':
                blocks[-1] = 'other-menu'
            else:
                blocks.append('other')
        elif stripped == '}':
            assert blocks, 'unbalanced GRUB submenu'
            kind = blocks.pop()
            assert kind not in ('open', 'open-other'), 'unbalanced GRUB submenu'
            if kind == 'menu':
                stack.pop()
    assert len(stack) == 1
    assert not blocks
    return root


def syslinux_tree(text):
    root = []
    stack = [root]
    current = None
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith('menu begin '):
            current = ['', []]
            stack[-1].append(current)
            stack.append(current[1])
        elif stripped == 'menu end':
            stack.pop()
            current = None
        elif stripped.startswith('label '):
            current = ['', []]
            stack[-1].append(current)
        elif stripped.startswith('menu label '):
            assert current is not None
            current[0] = stripped[len('menu label '):].replace('^', '')
    assert len(stack) == 1
    return root


def check(tree):
    assert [node[0] for node in tree] == expected, tree
    assert [node[0] for node in tree[1][1]] == ['Live (cli)', 'Live (lxqt)']
    safe = [node[0] for node in tree[2][1]]
    assert len(safe) in (3, 6), safe
    assert set(safe[:3]) == {'Live system, safe mode', 'Live system, copy to RAM',
                             'Live system, fail-safe mode'}
    if len(safe) == 6:
        assert safe[3:] == ['Hardware survey: generic, auto',
                            'Hardware survey: Lenovo G560, auto',
                            'Hardware survey: ThinkPad Edge 14 (0578), auto']
    assert [node[0] for node in tree[3][1]] == [
        'Start installer (icewm)', 'Start installer (lxqt)',
        'Start installer (cli)', 'mataPad (RAID 1)', 'Dynamata (single disk)']
    stack = list(tree)
    while stack:
        node = stack.pop()
        assert node[0].isascii(), node[0]
        stack.extend(node[1])


def expand_grub(text, kind):
    files = {
        '/boot/grub/install_start.cfg': base / ('grub-pc/install_start_' + kind + '.cfg'),
        '/boot/grub/config.cfg': base / 'grub-pc/config.cfg',
        '/boot/grub/theme.cfg': base / 'grub-pc/theme.cfg',
        '/boot/grub/install.cfg': base / ('grub-pc/install_' + kind + '.cfg'),
        '/boot/grub/memtest.cfg': base / 'grub-pc/memtest.cfg',
    }
    def split_commands(line):
        commands = []
        current = []
        quote = None
        var_depth = 0
        i = 0
        while i < len(line):
            c = line[i]
            if quote:
                current.append(c)
                if c == '\\' and quote == '"' and i + 1 < len(line):
                    current.append(line[i + 1])
                    i += 2
                    continue
                if c == quote:
                    quote = None
            else:
                if c in ('"', "'"):
                    quote = c
                    current.append(c)
                elif c == '\\' and i + 1 < len(line):
                    current.append(c)
                    current.append(line[i + 1])
                    i += 2
                    continue
                elif c == '$' and i + 1 < len(line) and line[i + 1] == '{':
                    var_depth += 1
                    current.append(c)
                    current.append('{')
                    i += 2
                    continue
                elif c == '}' and var_depth > 0:
                    var_depth -= 1
                    current.append(c)
                elif c == ';' and var_depth == 0:
                    commands.append(''.join(current))
                    current = []
                elif c in ('{', '}') and var_depth == 0:
                    commands.append(''.join(current))
                    commands.append(c)
                    current = []
                elif c == '#':
                    break
                else:
                    current.append(c)
            i += 1
        commands.append(''.join(current))
        return commands

    def split_words(command):
        words = []
        current = []
        in_token = False
        quote = None
        i = 0
        while i < len(command):
            c = command[i]
            if quote:
                if c == '\\' and quote == '"' and i + 1 < len(command):
                    current.append(command[i + 1])
                    i += 2
                    continue
                if c == quote:
                    quote = None
                else:
                    current.append(c)
            else:
                if c.isspace():
                    if in_token:
                        words.append(''.join(current))
                        current = []
                        in_token = False
                elif c in ('"', "'"):
                    quote = c
                    in_token = True
                elif c == '\\' and i + 1 < len(command):
                    current.append(command[i + 1])
                    in_token = True
                    i += 2
                    continue
                elif c == '#':
                    break
                else:
                    current.append(c)
                    in_token = True
            i += 1
        if in_token:
            words.append(''.join(current))
        return words

    def expand(text, seen):
        out = []
        for line in text.splitlines():
            for command in split_commands(line):
                words = split_words(command)
                while words and words[0] in ('then', 'else', 'do', 'if', 'elif', 'while', 'until'):
                    words = words[1:]
                if words and words[0] == 'source':
                    if len(words) != 2:
                        raise AssertionError(f'unparsed GRUB source: {command.strip()}')
                    path = words[1]
                    if path not in files:
                        raise AssertionError(f'unregistered GRUB source: {path}')
                    if path in seen:
                        raise AssertionError(f'circular GRUB source: {path}')
                    out.append(expand(files[path].read_text(), seen | {path}).rstrip('\n'))
                else:
                    out.append(command)
        return '\n'.join(out) + '\n'

    return expand(text, set())


def expand_syslinux(text):
    files = {
        'stdmenu.cfg': base / 'syslinux_common/stdmenu.cfg',
        'live.cfg': base / 'syslinux_common/live.cfg.in',
        'utilities.cfg': base / 'syslinux_common/utilities.cfg',
        'memtest.cfg': base / 'syslinux_common/memtest.cfg',
    }
    memtest = files['memtest.cfg'].read_text()
    pattern = re.compile(r'''(?im)^\s*include\s+(?:"([^"]*)"|'([^']*)'|(\S+))(?:\s+#.*)?\s*$''')

    def expand(text, seen):
        text = text.replace('@OPTIONAL_MEMTEST_INCLUDE@', memtest)
        def include(match):
            name = match.group(1) or match.group(2) or match.group(3)
            if name not in files:
                raise AssertionError(f'unregistered Syslinux include: {name}')
            if name in seen:
                raise AssertionError(f'circular Syslinux include: {name}')
            return expand(files[name].read_text(), seen | {name})
        return pattern.sub(include, text)

    return expand(text, set())


for kind in ('text', 'gui'):
    grub = expand_grub((base / 'grub-pc/grub.cfg').read_text(), kind)
    check(grub_tree(grub))
    installer = (base / ('syslinux_common/install_' + kind + '.cfg')).read_text()
    syslinux = (base / 'syslinux_common/menu.cfg').read_text().replace(
        '@OPTIONAL_INSTALLER_INCLUDE@', installer)
    check(syslinux_tree(expand_syslinux(syslinux)))
    start = (base / ('grub-pc/install_start_' + kind + '.cfg')).read_text()
    sys_start = installer.split('menu begin install\n')[0]
    kernel = 'DI' if kind == 'text' else 'GI'
    args = 'vga=788 @APPEND_INSTALL@ bootkit.flavor='
    expected_args = [args + f + ' --- quiet' for f in ('icewm', 'lxqt', 'cli')]
    expected_args += ['vga=788 @APPEND_INSTALL@ auto=true '
        f'bootkit.flavor={m} preseed/file=/cdrom/preseed-{m}.cfg --- quiet' for m in ('matapad', 'dynamata')]
    assert re.findall(r'^\s*linux\s+@KERNEL_' + kernel + r'@ (.+)$', start, re.M) == expected_args
    assert re.findall(r'^\s*append (.+)$', sys_start, re.M) == expected_args
    assert re.findall(r'^\s*linux (.+)$', sys_start, re.M) == [f'@KERNEL_{kernel}@'] * 5
    for text in (start, sys_start):
        assert re.findall(r'^\s*initrd\s+(.+)$', text, re.M) == [f'@INITRD_{kernel}@'] * 5
        assert text.isascii()
tabbed = expand_grub('menuentry\t"Tabbed" {\n}\n', 'text')
assert grub_tree(tabbed) == [['Tabbed', []]]
print('PASS: six root items, installer submenu order and exact boot arguments')
