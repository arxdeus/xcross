# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import contextlib
import io
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import check_docs  # noqa: E402

GOOD = """---
title: Page
description: A page.
---

Intro with [other](other.md#second-part) and [self](#first) and [repo](../README.md).

## First

```steps
Do it | xcross setup | See [other](other.md).
```

```cards
icon | Title | body | other.md
```

```sh
# not a heading, [not](/a/link)
```
"""

OTHER = """---
title: Other
description: Another page.
---

## Second part
"""


class CheckDocsTest(unittest.TestCase):
    def run_check(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / 'README.md').write_text('# repo\n')
            docs = root / 'docs'
            docs.mkdir()
            for name, text in files.items():
                path = docs / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            with contextlib.redirect_stdout(io.StringIO()):
                pages, errors = check_docs.check(docs)
            return [p.name for p in pages], errors

    def test_valid_docs_pass(self):
        sidebar = '- title: A\n  items:\n    - slug: page\n      children:\n        - hash: first\n'
        pages, errors = self.run_check({
            'page.md': GOOD, 'other.md': OTHER, 'sidebar.yml': sidebar,
            'README.md': 'not a page', '_draft.md': 'not a page',
        })
        self.assertEqual(errors, [])
        self.assertEqual(sorted(pages), ['other.md', 'page.md'])

    def test_frontmatter_required(self):
        _, errors = self.run_check({'page.md': '# Title\n\nBody\n'})
        joined = '\n'.join(errors)
        self.assertIn('missing YAML frontmatter', joined)
        self.assertIn('drop the `# H1`', joined)

    def test_broken_links_and_anchors(self):
        _, errors = self.run_check({
            'page.md': GOOD.replace('other.md#second-part', 'other.md#nope')
                           .replace('(#first)', '(/docs/other)'),
            'other.md': OTHER,
        })
        joined = '\n'.join(errors)
        self.assertIn("no heading #nope", joined)
        self.assertIn('root-relative link', joined)

    def test_visual_cell_links_checked(self):
        _, errors = self.run_check({'page.md': GOOD, 'other.md': OTHER.replace(
            'title: Other', 'title: Other')})
        self.assertEqual(errors, [])
        _, errors = self.run_check({'page.md': GOOD})
        self.assertTrue(any('other.md' in e for e in errors))

    def test_sidebar_references(self):
        sidebar = '- title: A\n  items:\n    - slug: missing\n    - slug: page\n      children:\n        - hash: gone\n'
        _, errors = self.run_check({'page.md': GOOD, 'other.md': OTHER, 'sidebar.yml': sidebar})
        joined = '\n'.join(errors)
        self.assertIn("no page for slug 'missing'", joined)
        self.assertIn('no heading #gone', joined)

    def test_slugify_matches_github_slugger(self):
        seen = set()
        self.assertEqual(check_docs.slugify('Pair on iOS 27+', seen), 'pair-on-ios-27')
        self.assertEqual(check_docs.slugify('`xcross flutter`', seen), 'xcross-flutter')
        self.assertEqual(check_docs.slugify('Pair on iOS 27+', seen), 'pair-on-ios-27-1')


if __name__ == '__main__':
    unittest.main()
