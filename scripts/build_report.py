#!/usr/bin/env python3
"""
Build the project report from docs/report_template.html.

The template contains placeholders of the form <!--@NAME args--> that are
replaced with material produced by the last database build (output/*.txt),
excerpts of the SQL source files and the schema description used for the
diagrams, so the report always matches the code that was actually run.

Outputs
  docs/Project_Report.html   self-contained HTML (diagrams referenced from docs/diagrams)
  docs/Project_Report.pdf    printed with headless Chromium (if available)

Usage: python3 scripts/build_report.py [--no-pdf]
"""
import html
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
OUT = ROOT / "output"
SQL = ROOT / "sql"
sys.dont_write_bytecode = True          # keep the project folder free of __pycache__
sys.path.insert(0, str(ROOT / "scripts"))
from draw_diagrams import TABLES, FKS  # noqa: E402  (schema description shared with the diagrams)

esc = html.escape


def read(p):
    return Path(p).read_text(encoding="utf-8")


# ----------------------------------------------------------------------------- psql parsing
def parse_psql_table(lines):
    """Parse a psql 'aligned' table (header, separator, rows) into (header, rows)."""
    sep = next(i for i, l in enumerate(lines) if re.match(r"^-+(\+-+)*$", l.strip()))
    header = [h.strip() for h in lines[sep - 1].split("|")]
    rows = []
    for l in lines[sep + 1:]:
        if not l.strip() or (l.startswith("(") and l.rstrip().endswith(")")):
            break                                   # a table ends at the first blank line
        rows.append([c.strip() for c in l.split("|")])
    return header, rows


def html_table(header, rows, cls="data", align=None):
    align = align or {}
    o = [f'<table class="{cls}"><thead><tr>']
    o += [f"<th>{esc(h)}</th>" for h in header]
    o.append("</tr></thead><tbody>")
    for r in rows:
        o.append("<tr>")
        for i, c in enumerate(r):
            a = align.get(i, "right" if re.fullmatch(r"-?[\d.,]+", c or "x") else "left")
            o.append(f'<td style="text-align:{a}">{esc(c)}</td>')
        o.append("</tr>")
    o.append("</tbody></table>")
    return "".join(o)


def pre(text, cls="out"):
    """Monospaced block; wide psql output is set in a smaller font so that no column is cut off."""
    text = text.rstrip()
    width = max((len(l) for l in text.splitlines()), default=0)
    css = []
    if width > 108:
        css.append(f"font-size:{max(4.6, 488 / (0.602 * width)):.2f}pt")
    if len(text.splitlines()) <= 40:
        css.append("break-inside:avoid")          # short blocks are never split across pages
    style = f' style="{";".join(css)}"' if css else ""
    return f'<pre class="{cls}"{style}>{esc(text)}</pre>'


# ----------------------------------------------------------------------------- query blocks
def query_blocks():
    blocks, cur, key = {}, [], None
    for line in read(OUT / "query_results.txt").splitlines():
        m = re.match(r"^=== Q(\d\d)\. (.*)$", line)
        if m:
            if key:
                blocks[key] = cur
            key, cur = m.group(1), []
            blocks.setdefault("_titles", {})[key] = m.group(2)
            continue
        if key:
            cur.append(line)
    if key:
        blocks[key] = cur
    return blocks


def query_sql(num):
    text = read(SQL / "10_queries.sql").splitlines()
    start = next(i for i, l in enumerate(text) if f"=== Q{num}." in l)
    body = []
    for l in text[start + 1:]:
        if l.startswith("-- ------") or "=== Q" in l:
            break
        body.append(l)
    return "\n".join(body).strip()


def code_excerpt(fname, start_pat, end_pat):
    lines = read(SQL / fname).splitlines()
    s = next(i for i, l in enumerate(lines) if start_pat in l)
    e = next(i for i in range(s, len(lines)) if re.search(end_pat, lines[i]) and i > s)
    return "\n".join(lines[s:e + 1])


# ----------------------------------------------------------------------------- specific blocks
def tests_html():
    lines = read(OUT / "test_results.txt").splitlines()
    i = next(i for i, l in enumerate(lines) if "TEST RESULTS" in l)
    header, rows = parse_psql_table(lines[i + 1:])
    rows = [r for r in rows if len(r) == 4]
    o = ['<table class="data tests"><thead><tr><th>#</th><th>Area</th><th>Test case</th><th>Result</th></tr></thead><tbody>']
    for no, area, test, res in rows:
        c = "pass" if res == "PASS" else "fail"
        o.append(f'<tr><td style="text-align:right">{esc(no)}</td><td>{esc(area)}</td><td>{esc(test)}</td>'
                 f'<td class="{c}">{esc(res)}</td></tr>')
    o.append("</tbody></table>")
    return "".join(o), rows


def test_summary(rows):
    total = len(rows)
    passed = sum(1 for r in rows if r[3] == "PASS")
    areas = {}
    for r in rows:
        a = areas.setdefault(r[1], [0, 0])
        a[0] += 1
        a[1] += r[3] == "PASS"
    names = {"A": "Declarative integrity (keys, domains, CHECK, EXCLUDE, FK actions)",
             "B": "Triggers (cycles, room/instructor clashes, state machine, grading rules)",
             "C": "Registration workflow (procedures, waiting list, RLS bypass attempts)",
             "D": "Grades, GPA, standing, term closing and degree award",
             "E": "Security (roles, column privileges, row-level security)",
             "F": "Whole-database consistency checks"}
    o = ['<table class="data"><thead><tr><th>Area</th><th>Scope</th><th>Tests</th><th>Passed</th></tr></thead><tbody>']
    for a, (n, p) in areas.items():
        o.append(f"<tr><td>{esc(a)}</td><td>{esc(names.get(a[0], ''))}</td><td style='text-align:right'>{n}</td>"
                 f"<td style='text-align:right'>{p}</td></tr>")
    o.append(f"<tr class='total'><td>Total</td><td></td><td style='text-align:right'>{total}</td>"
             f"<td style='text-align:right'>{passed}</td></tr></tbody></table>")
    return "".join(o), total, passed


def bench_html():
    text = read(OUT / "index_benchmark.txt")
    o = ['<table class="data"><thead><tr><th>Experiment</th><th>Index</th><th>Access path chosen by the planner</th>'
         '<th>Execution time</th></tr></thead><tbody>']
    speedups = []
    for exp in ("E1", "E2"):
        sec = text.split(f"=== {exp}.")[1].split("=== E")[0]
        title = sec.splitlines()[0].strip()
        parts = sec.split("--- ")[1:]
        times = []
        for part in parts:
            label = part.splitlines()[0].strip()
            node = next(l.strip().lstrip("->").strip() for l in part.splitlines()
                        if re.search(r"(Seq Scan|Index Only Scan|Index Scan|Bitmap Heap Scan)", l))
            node = re.sub(r"\s+\(cost=.*$", "", node)
            t = float(re.search(r"Execution Time: ([\d.]+) ms", part).group(1))
            times.append(t)
            o.append(f"<tr><td>{esc(exp + ' ' + title)}</td><td>{esc(label)}</td><td><code>{esc(node)}</code></td>"
                     f"<td style='text-align:right'>{t:.3f} ms</td></tr>")
        speedups.append((exp, times[0] / times[1]))
    o.append("</tbody></table>")
    note = ", ".join(f"{e}: {s:.1f}&times; faster" for e, s in speedups)
    return "".join(o) + f'<p class="caption">Measured speed-up with the index &mdash; {note}.</p>'


def bench_plan(exp):
    text = read(OUT / "index_benchmark.txt")
    sec = text.split(f"=== {exp}.")[1].split("=== E")[0]
    return pre(f"=== {exp}." + sec)


def relschema_html():
    fk_map = {}
    for child, col, parent, pcol in FKS:
        fk_map[(child, col)] = f"{parent}.{pcol}"
    o = ['<div class="relschema">']
    for t, cols in TABLES.items():
        parts = []
        for c, _, fl in cols:
            s = esc(c)
            if "F" in fl:
                s = f'<i>{s}</i><span class="ref">&rarr;{esc(fk_map[(t, c)].split(".")[0])}</span>'
            if "P" in fl:
                s = f"<u>{s}</u>"
            parts.append(s)
        o.append(f"<p><b>{esc(t.upper())}</b>(" + ", ".join(parts) + ")</p>")
    o.append("</div>")
    return "".join(o)


def query_catalog(blocks):
    techniques = {
        "01": "LEFT JOIN, string_agg", "02": "window SUM() OVER, FILTER", "03": "LAG() window function",
        "04": "table function", "05": "view, ordering", "06": "CTE + window function",
        "07": "window function on a view", "08": "derived FIFO position (view)",
        "09": "relational division (double NOT EXISTS)", "10": "DENSE_RANK() OVER (PARTITION BY)",
        "11": "percentile_cont, ntile", "12": "FILTER (pivot)", "13": "HAVING, rates",
        "14": "GROUPING SETS / ROLLUP", "15": "recursive function (WITH RECURSIVE)", "16": "WITH RECURSIVE closure",
        "17": "LATERAL + business-rule function", "18": "CTE, multi-table join",
        "19": "correlated subquery on materialized view", "20": "INTERSECT / EXCEPT",
        "21": "FILTER (conditional aggregation)", "22": "FILTER, string_agg", "23": "ROLLUP + GROUPING()",
        "24": "LEFT JOIN, utilisation ratio", "25": "LEFT JOIN + COALESCE, HAVING", "26": "LATERAL top-N, NOT EXISTS",
        "27": "FILTER counts", "28": "json_build_object / json_agg", "29": "audit trail join",
        "30": "function vs. view consistency check"}
    o = ['<table class="data"><thead><tr><th>#</th><th>Question answered</th><th>Main SQL technique</th></tr></thead><tbody>']
    for k, title in blocks["_titles"].items():
        o.append(f"<tr><td>Q{k}</td><td>{esc(title)}</td><td>{esc(techniques.get(k, ''))}</td></tr>")
    o.append("</tbody></table>")
    return "".join(o)


def main():
    tpl = read(DOCS / "report_template.html")
    blocks = query_blocks()
    tests_table, test_rows = tests_html()
    summary_table, total, passed = test_summary(test_rows)
    inv_h, inv_rows = parse_psql_table(read(OUT / "object_inventory.txt").splitlines())
    rc_h, rc_rows = parse_psql_table(read(OUT / "row_counts.txt").splitlines())
    total_rows = sum(int(r[1]) for r in rc_rows)
    inv = {r[0]: r[1] for r in inv_rows}

    def repl(m):
        name, args = m.group(1), m.group(2).strip()
        if name == "INVENTORY":
            return html_table(["Object type", "Count"], inv_rows)
        if name == "INV":
            return esc(inv[args])
        if name == "ROWCOUNTS":
            half = (len(rc_rows) + 1) // 2
            return ('<div class="twocol">' + html_table(["Table", "Rows"], rc_rows[:half]) +
                    html_table(["Table", "Rows"], rc_rows[half:]) + "</div>" +
                    f'<p class="caption">Total: {total_rows:,} rows in {len(rc_rows)} tables.</p>')
        if name == "TOTALROWS":
            return f"{total_rows:,}"
        if name == "TESTS":
            return tests_table
        if name == "TESTSUMMARY":
            return summary_table
        if name == "TESTCOUNT":
            return str(total)
        if name == "TESTPASSED":
            return str(passed)
        if name == "Q":
            num, *limit = args.split()
            lines = [l for l in blocks[num]]
            while lines and not lines[-1].strip():
                lines.pop()
            if limit and len(lines) > int(limit[0]):
                extra = len(lines) - int(limit[0])
                lines = lines[:int(limit[0])] + [f"... ({extra} more rows not shown)"]
            return pre("\n".join(lines))
        if name == "QTITLE":
            return esc(blocks["_titles"][args])
        if name == "QSQL":
            return pre(query_sql(args), "sql")
        if name == "QUERYCATALOG":
            return query_catalog(blocks)
        if name == "BENCH":
            return bench_html()
        if name == "BENCHPLAN":
            return bench_plan(args)
        if name == "CONCURRENCY":
            return pre(read(OUT / "concurrency_demo.txt"))
        if name == "CODE":
            f, s, e = re.findall(r'"([^"]*)"', args)
            return pre(code_excerpt(f, s, e), "sql")
        if name == "RELSCHEMA":
            return relschema_html()
        raise KeyError(name)

    out = re.sub(r"<!--@(\w+)([^>]*?)-->", repl, tpl)
    target = DOCS / "Project_Report.html"
    target.write_text(out, encoding="utf-8")
    print("written", target)

    if "--no-pdf" in sys.argv:
        return
    browser = shutil.which("chromium") or shutil.which("chromium-browser") or shutil.which("google-chrome")
    if not browser:
        print("Chromium not found - open docs/Project_Report.html and print it to PDF manually")
        return
    pdf = DOCS / "Project_Report.pdf"
    subprocess.run([browser, "--headless", "--no-sandbox", "--disable-gpu", "--no-pdf-header-footer",
                    "--run-all-compositor-stages-before-draw", "--virtual-time-budget=5000",
                    f"--print-to-pdf={pdf}", target.as_uri()],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print("written", pdf)


if __name__ == "__main__":
    main()
