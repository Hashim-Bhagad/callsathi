#!/usr/bin/env python3
"""A rerun of gen_diagram.py must give the text and geometry of the committed page.

Run: python3 docs/architecture/test_gen_diagram_matches_page.py
"""
import os, pathlib, re, subprocess, sys, tempfile, unittest

HERE = pathlib.Path(__file__).parent

# The parts of the skill template that gen_diagram.py fills in.
TEMPLATE = """    <p class="lede"><!-- LEDE: 1-2 short sentences, or delete this <p> --></p>
    <!-- GROUPS ==== -->
    <!-- EDGES ==== -->
      </defs>
      <path/>
    </svg>
    <!-- NODES ==== -->
  </div>
  </div>
  <div class="legend">
  </div>
"""

PARTS = {
    "lede": r'<p class="lede">.*?</p>',
    "groups": r"<!-- GROUPS -->\n.*?(?=\n\s*<!-- EDGES)",
    "edges and their labels": r"</defs>\n.*?(?=\n    </svg>)",
    "nodes": r"<!-- NODES -->\n.*?(?=\n\s*</div>\n  </div>)",
    "legend and notes": r'<div class="legend">.*?</section>',
}


def parts(html):
    html = re.sub(r'src="[^"]*"', 'src=""', html)
    return {name: re.search(rx, html, re.S).group(0) for name, rx in PARTS.items()}


class GenDiagramMatchesPage(unittest.TestCase):
    maxDiff = None

    def test_rerun_gives_the_committed_page(self):
        with tempfile.TemporaryDirectory() as home:
            tpl = pathlib.Path(home, ".claude/skills/stack-diagram/assets/template.html")
            tpl.parent.mkdir(parents=True)
            tpl.write_text(TEMPLATE)
            out = pathlib.Path(home, "out.html")
            subprocess.run([sys.executable, str(HERE / "gen_diagram.py"), str(out)],
                           env={**os.environ, "HOME": home}, check=True, stdout=subprocess.DEVNULL)
            generated = parts(out.read_text())
        page = parts((HERE / "callsathi-architecture.html").read_text())
        for name in PARTS:
            with self.subTest(name):
                self.assertEqual(generated[name], page[name])


if __name__ == "__main__":
    unittest.main()
