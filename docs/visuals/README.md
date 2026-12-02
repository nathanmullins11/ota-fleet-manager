# Visuals

Diagrams for the final report and presentations.

| File | What it shows | Source |
|---|---|---|
| `architecture.png` | The system: simulated devices, the team laptop, the cloud control plane, and GitHub, with the ports and protocols between them | `architecture.html` |
| `database.png` | The device registry's tables and how they relate | The Mermaid `erDiagram` in [`deploy/registries/postgres/database-schema.md`](../../deploy/registries/postgres/database-schema.md) |

## Updating them

**Architecture:** edit `architecture.html`. It is self-contained (icons are inline), so open it in a browser to check it. To render the PNG at 2x with Playwright:

```bash
pip install playwright && playwright install chromium
python - <<'EOF'
from pathlib import Path
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    page = p.chromium.launch().new_page(device_scale_factor=2, viewport={"width": 1720, "height": 800})
    page.goto(Path("docs/visuals/architecture.html").resolve().as_uri())
    page.screenshot(path="docs/visuals/architecture.png", full_page=True)
EOF
```

**Database:** edit the diagram in `database-schema.md` (GitHub renders it there), so the schema doc and the picture stay the same. To make the PNG, paste the `erDiagram` block into [mermaid.live](https://mermaid.live) and export it, or render it with Mermaid CLI (`npx @mermaid-js/mermaid-cli -i diagram.mmd -o database.png`). The current PNG uses a dark theme to match the architecture diagram.
