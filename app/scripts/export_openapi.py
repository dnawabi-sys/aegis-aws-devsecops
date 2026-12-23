"""Write the API's OpenAPI schema to a file.

The deployed API doesn't serve its schema (smaller attack surface), so CI exports it at build
time and feeds it to the OWASP ZAP API scan.

Usage: python scripts/export_openapi.py [output-path]   (default: openapi.json)
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from aegis_api.main import app


def main() -> None:
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("openapi.json")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(app.openapi(), indent=2) + "\n")
    print(f"OpenAPI schema written to {output}")


if __name__ == "__main__":
    main()
