# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Validate docs/ as the content source of xcross.sh.

Every `docs/**/*.md` page (except README.md and `_`/`.`-prefixed paths) is
rendered as https://xcross.sh/docs/<slug>. The website build is private, so
pull requests check the contract here instead:

  * YAML frontmatter with non-empty `title` and `description`.
  * No `# H1` in the body: the site renders the title from frontmatter.
  * Every relative link resolves: `page.md`, `page.md#anchor`, `#anchor`,
    and files outside docs/ (`../README.md`). Links in the visual fences
    (steps, cards, ...) count too.
  * `docs/sidebar.yml` only references existing pages and headings.

Usage: python3 .github/scripts/check_docs.py docs
"""

import pathlib
import re
import sys
import unicodedata
import urllib.parse

VISUAL_FENCES = {'flow', 'cards', 'steps', 'matrix', 'keys'}
LINK = re.compile(r'(?<!!)\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')
IMAGE = re.compile(r'!\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')
HEADING = re.compile(r'^(#{1,6})\s+(.*?)\s*#*\s*$')
FENCE = re.compile(r'^(\s*)(`{3,}|~{3,})\s*([^\s`]*)?(.*)$')
EXTERNAL = re.compile(r'^[a-zA-Z][a-zA-Z0-9+.-]*:|^//')


def is_page(path, root):
    rel = path.relative_to(root)
    if path.suffix != '.md' or rel.name.lower() == 'readme.md':
        return False
    return not any(part.startswith(('_', '.')) for part in rel.parts)


def split_frontmatter(text):
    if not text.startswith('---\n'):
        return None, text, 0
    end = text.find('\n---\n', 4)
    if end < 0:
        return None, text, 0
    fields = {}
    for line in text[4:end].splitlines():
        match = re.match(r'^([A-Za-z_][\w-]*):\s*(.*)$', line)
        if match:
            value = match.group(2).strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in '"\'':
                value = value[1:-1]
            fields[match.group(1)] = value
    body = text[end + 5:]
    return fields, body, text[:end + 5].count('\n')


def plain_heading(text):
    text = re.sub(r'!?\[([^\]]*)\]\([^)]*\)', r'\1', text)
    text = re.sub(r'<[^>]+>', '', text)
    return text.replace('`', '').replace('*', '')


def slugify(text, seen):
    """github-slugger, which rehype-heading-ids uses for heading ids."""
    slug = plain_heading(text).lower()
    slug = ''.join(
        ch for ch in slug
        if ch in '- _' or unicodedata.category(ch)[0] in 'LNM'
    )
    slug = slug.replace(' ', '-')
    base, n = slug, 0
    while slug in seen:
        n += 1
        slug = f'{base}-{n}'
    seen.add(slug)
    return slug


def scan(body):
    """Yield (kind, line_no, payload) for headings and links outside code."""
    fence = None
    for number, line in enumerate(body.splitlines(), 1):
        match = FENCE.match(line)
        if fence is None and match:
            fence = (match.group(2)[0], len(match.group(2)), match.group(3) or '')
            continue
        if fence is not None:
            closing = match and match.group(2)[0] == fence[0] \
                and len(match.group(2)) >= fence[1] and not match.group(3) \
                and not match.group(4).strip()
            if closing:
                fence = None
            elif fence[2] in VISUAL_FENCES:
                for target in LINK.findall(line):
                    yield 'link', number, target
                if fence[2] == 'cards':
                    cells = [c.strip() for c in line.split('|')]
                    if len(cells) >= 4 and cells[3] and ' ' not in cells[3]:
                        yield 'link', number, cells[3]
            continue
        code_free = re.sub(r'`[^`]*`', '', line)
        heading = HEADING.match(line)
        if heading:
            yield 'heading', number, (len(heading.group(1)), heading.group(2))
        for target in LINK.findall(code_free):
            yield 'link', number, target
        for target in IMAGE.findall(code_free):
            yield 'image', number, target


def heading_ids(path, cache):
    if path not in cache:
        text = path.read_text(encoding='utf-8')
        _, body, _ = split_frontmatter(text)
        seen = set()
        cache[path] = {
            slugify(payload[1], seen)
            for kind, _, payload in scan(body) if kind == 'heading'
        }
    return cache[path]


def check_link(target, page, root, repo, cache):
    target = urllib.parse.unquote(target)
    if EXTERNAL.match(target) or target.startswith('mailto:'):
        return None
    if target.startswith('/'):
        return f'root-relative link {target!r}: use a relative path (page.md)'
    path_part, _, anchor = target.partition('#')
    dest = page if not path_part else (page.parent / path_part).resolve()
    if path_part and not dest.exists():
        return f'broken link {target!r}: {dest.relative_to(repo)} does not exist'
    if anchor and dest.suffix == '.md' and anchor not in heading_ids(dest, cache):
        return f'broken anchor {target!r}: no heading #{anchor} in {dest.relative_to(repo)}'
    if path_part and root in dest.parents and dest.suffix == '.md' \
            and not is_page(dest, root):
        return f'link {target!r} points at a docs file that is not published'
    return None


def parse_sidebar(text):
    """Minimal reader for docs/sidebar.yml: [(slug, [hashes], line)]."""
    entries = []
    for number, line in enumerate(text.splitlines(), 1):
        match = re.match(r'^\s*(?:-\s+)?(slug|hash):\s*["\']?([^"\'#\s]+)', line)
        if not match:
            continue
        if match.group(1) == 'slug':
            entries.append((match.group(2), [], number))
        elif entries:
            entries[-1][1].append((match.group(2), number))
    return entries


def check(root):
    root = pathlib.Path(root).resolve()
    repo = root.parent
    errors, cache = [], {}
    pages = sorted(p for p in root.rglob('*.md') if is_page(p, root))
    slugs = {}
    for page in pages:
        rel = page.relative_to(repo)
        slug = page.relative_to(root).with_suffix('').as_posix().lower()
        if slug in slugs:
            errors.append(f'{rel}: slug {slug!r} collides with {slugs[slug]}')
        slugs[slug] = rel
        text = page.read_text(encoding='utf-8')
        fields, body, offset = split_frontmatter(text)
        if fields is None:
            errors.append(f'{rel}:1: missing YAML frontmatter (title, description)')
            fields = {}
        for key in ('title', 'description'):
            if not fields.get(key):
                errors.append(f'{rel}:1: frontmatter needs a non-empty `{key}`')
        for kind, number, payload in scan(body):
            where = f'{rel}:{number + offset}'
            if kind == 'heading' and payload[0] == 1:
                errors.append(f'{where}: drop the `# H1`, the title comes from frontmatter')
            elif kind in ('link', 'image'):
                problem = check_link(payload, page, root, repo, cache)
                if problem:
                    errors.append(f'{where}: {problem}')
    sidebar = root / 'sidebar.yml'
    if sidebar.exists():
        listed = set()
        for slug, hashes, number in parse_sidebar(sidebar.read_text(encoding='utf-8')):
            where = f'{sidebar.relative_to(repo)}:{number}'
            if slug not in slugs:
                errors.append(f'{where}: no page for slug {slug!r}')
                continue
            if slug in listed:
                errors.append(f'{where}: slug {slug!r} listed twice')
            listed.add(slug)
            ids = heading_ids(repo / slugs[slug], cache)
            for anchor, line in hashes:
                if anchor not in ids:
                    errors.append(
                        f'{sidebar.relative_to(repo)}:{line}: no heading #{anchor} in {slugs[slug]}')
        for slug in sorted(set(slugs) - listed):
            print(f'note: {slugs[slug]} is not in sidebar.yml, the site appends it under "More"')
    return pages, errors


def main(argv):
    root = argv[1] if len(argv) > 1 else 'docs'
    pages, errors = check(root)
    for error in errors:
        print(f'error: {error}')
    if errors:
        print(f'{len(errors)} problem(s) in {root}/')
        return 1
    print(f'{len(pages)} pages in {root}/ OK')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
