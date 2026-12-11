"""Contact sheets and a summary for the screenshot tour.

    python3 scripts/screenshots/contact_sheet.py SHOTS OUT

SHOTS holds one folder per configuration (large-light, large-dark,
small-default, small-ax3), each with the tour's `<state>-NN.png`,
`<state>.tree.txt` and `<state>.audit.txt`. OUT gets one
`contact-<state>.png` per state (rows are screens, columns are
configurations, so the same screen sits side by side) and `summary.md`, a
table of screens and audit results that the workflow adds to the run page.

Needs Pillow. Exits 1 if a configuration is missing a state another one
has, or an audit log is missing or reports issues, so the summary job
fails the same way the tour does.
"""

import re
import sys
from pathlib import Path

CONFIG_ORDER = ["large-light", "large-dark", "small-default", "small-ax3"]
SHOT = re.compile(r"^(?P<state>.+)-(?P<screen>\d{2})\.png$")
CELL_WIDTH = 280
GAP = 12
LABEL_HEIGHT = 22
SHEET_BACKGROUND = (245, 242, 236)
LABEL_COLOR = (40, 36, 32)
MISSING_COLOR = (220, 214, 204)


def scan(shots):
    """{config: {state: [png paths in screen order]}}, the failing audit logs
    and the report-only audit logs (AuditPolicy.swift)."""
    configs = sorted(
        (p for p in shots.iterdir() if p.is_dir()),
        key=lambda p: (CONFIG_ORDER.index(p.name) if p.name in CONFIG_ORDER else len(CONFIG_ORDER), p.name),
    )
    table, audits, reported = {}, {}, {}
    for folder in configs:
        states = {}
        for png in sorted(folder.glob("*.png")):
            match = SHOT.match(png.name)
            if match:
                states.setdefault(match["state"], []).append(png)
        table[folder.name] = states
        audits[folder.name] = {
            log.name[: -len(".audit.txt")]: log.read_text(encoding="utf-8").strip()
            for log in folder.glob("*.audit.txt")
        }
        reported[folder.name] = {
            log.name[: -len(".reported.txt")]: log.read_text(encoding="utf-8").strip()
            for log in folder.glob("*.reported.txt")
        }
    return table, audits, reported


def audit_result(text, clean="no issues"):
    """'ok', or the number of issue lines; None when there is no log."""
    if text is None:
        return None
    if text == clean:
        return "ok"
    return str(len([line for line in text.splitlines() if line.strip()]))


def summarize(table, audits, reported):
    """Markdown summary and the list of problems."""
    configs = list(table)
    states = sorted({state for per_config in table.values() for state in per_config})
    problems = []
    lines = [
        "## Screenshot tour",
        "",
        "Screens per state, failing accessibility audit issues (ok = none) and report-only findings, "
        "which never fail the tour (UITests/AuditPolicy.swift). Contact sheets are in the `contact-sheets` artifact.",
        "",
        "| State | " + " | ".join(configs) + " |",
        "|---|" + "---|" * len(configs),
    ]
    for state in states:
        cells = []
        for config in configs:
            screens = len(table[config].get(state, []))
            result = audit_result(audits[config].get(state))
            if screens == 0:
                problems.append(f"{config}: no screenshots for {state}")
            if result is None:
                problems.append(f"{config}: no audit log for {state}")
            elif result != "ok":
                problems.append(f"{config}: {result} audit issue(s) on {state}")
            cell = f"{screens} screens, audit {result or 'missing'}"
            noted = audit_result(reported[config].get(state), clean="none")
            if noted not in (None, "ok"):
                cell += f", {noted} reported"
            cells.append(cell)
        lines.append(f"| {state} | " + " | ".join(cells) + " |")
    lines.append("")
    if problems:
        lines += ["### Problems", "", *[f"- {p}" for p in problems], ""]
    return "\n".join(lines), problems


def sheet(state, table):
    from PIL import Image, ImageDraw, ImageFont

    configs = list(table)
    rows = max(len(table[c].get(state, [])) for c in configs)
    cells = [[None] * len(configs) for _ in range(rows)]
    for col, config in enumerate(configs):
        for row, path in enumerate(table[config].get(state, [])):
            with Image.open(path) as image:
                height = round(image.height * CELL_WIDTH / image.width)
                cells[row][col] = image.convert("RGB").resize((CELL_WIDTH, height))
    row_heights = [max((c.height for c in row if c), default=CELL_WIDTH * 2) for row in cells]
    width = GAP + len(configs) * (CELL_WIDTH + GAP)
    height = LABEL_HEIGHT + GAP + sum(h + LABEL_HEIGHT + GAP for h in row_heights)
    canvas = Image.new("RGB", (width, height), SHEET_BACKGROUND)
    draw = ImageDraw.Draw(canvas)
    font = ImageFont.load_default()
    for col, config in enumerate(configs):
        draw.text((GAP + col * (CELL_WIDTH + GAP), GAP // 2), config, fill=LABEL_COLOR, font=font)
    y = LABEL_HEIGHT + GAP
    for row, row_height in enumerate(row_heights):
        draw.text((GAP, y), f"{state}  /  screen {row + 1:02d}", fill=LABEL_COLOR, font=font)
        y += LABEL_HEIGHT
        for col, cell in enumerate(cells[row]):
            x = GAP + col * (CELL_WIDTH + GAP)
            if cell is None:
                draw.rectangle((x, y, x + CELL_WIDTH, y + row_height), fill=MISSING_COLOR)
                draw.text((x + GAP, y + GAP), "missing", fill=LABEL_COLOR, font=font)
            else:
                canvas.paste(cell, (x, y))
        y += row_height + GAP
    return canvas


def main():
    if len(sys.argv) != 3:
        print("usage: contact_sheet.py SHOTS OUT", file=sys.stderr)
        return 2
    shots, out = Path(sys.argv[1]), Path(sys.argv[2])
    if not shots.is_dir():
        print(f"error: {shots} is not a folder", file=sys.stderr)
        return 1
    out.mkdir(parents=True, exist_ok=True)
    table, audits, reported = scan(shots)
    if not table:
        print(f"error: no configuration folders in {shots}", file=sys.stderr)
        return 1
    summary, problems = summarize(table, audits, reported)
    states = sorted({state for per_config in table.values() for state in per_config})
    for state in states:
        sheet(state, table).save(out / f"contact-{state}.png", optimize=True)
    (out / "summary.md").write_text(summary, encoding="utf-8")
    print(summary)
    for problem in problems:
        print(f"::error::{problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
