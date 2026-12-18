#!/usr/bin/env bash
# Write pages/index.html with tarball downloads and APT setup instructions
# for every kernel flavor (16k: CM5, the default; 4k: CM4 and CM5).
# Usage: generate-pages-index.sh <pages-dir> <flavor> <KERNELRELEASE> <archive> [<flavor> <KERNELRELEASE> <archive> ...]
set -euo pipefail

if [[ $# -lt 4 || $(( ($# - 1) % 3 )) -ne 0 ]]; then
	echo "usage: $0 <pages-dir> <flavor> <KERNELRELEASE> <archive> [<flavor> <KERNELRELEASE> <archive> ...]" >&2
	exit 2
fi

pages_dir="$(readlink -f "$1")"
shift
mkdir -p "$pages_dir"

owner="${GITHUB_REPOSITORY_OWNER:-ClusterM}"
repo="${GITHUB_REPOSITORY:-ClusterM/ClockworkPi-linux}"
repo_name="${repo#*/}"
base="https://${owner}.github.io/${repo_name}"
apt_base="${base}/apt"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${repo}/actions/runs/${GITHUB_RUN_ID:-0}"
updated="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"

python3 - "$pages_dir" "$apt_base" "$repo" "$run_url" "$updated" "$@" <<'PY'
import html
import sys
from pathlib import Path

pages_dir, apt_base, repo, run_url, updated = sys.argv[1:6]
rest = sys.argv[6:]
builds = {rest[i]: (rest[i + 1], rest[i + 2]) for i in range(0, len(rest), 3)}

FLAVORS = {
    "16k": ("linux-image-clockworkpi", "16K pages", "CM5 (default)"),
    "4k": ("linux-image-clockworkpi-4k", "4K pages", "CM4 and CM5"),
}
e = html.escape

rows = []
downloads = []
for flavor, (meta, pages, boards) in FLAVORS.items():
    if flavor not in builds:
        continue
    kernel, archive = builds[flavor]
    rows.append(
        f"    <tr><td>{e(boards)}</td><td>{e(pages)}</td>"
        f"<td><code>{e(meta)}</code></td><td><code>{e(kernel)}</code></td></tr>"
    )
    downloads.append(
        f'    <li>{e(boards)}, {e(pages)}: <a href="{e(archive)}"><code>{e(archive)}</code></a></li>'
    )
rows = "\n".join(rows)
downloads = "\n".join(downloads)

doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>ClockworkPi kernel</title>
  <style>
    body {{ font-family: system-ui, sans-serif; max-width: 46rem; margin: 2rem auto; padding: 0 1rem; line-height: 1.5; }}
    code, pre {{ background: #f0f0f0; border-radius: 4px; }}
    code {{ padding: 0.12em 0.35em; }}
    pre {{ padding: 0.75rem 1rem; overflow-x: auto; }}
    table {{ border-collapse: collapse; }}
    th, td {{ border: 1px solid #ccc; padding: 0.3rem 0.6rem; text-align: left; }}
    a {{ color: #0969da; }}
  </style>
</head>
<body>
  <h1>Raspberry Pi Kernel for uConsole CM4/CM5</h1>
  <p><strong>Last updated:</strong> {e(updated)}</p>

  <h2>Kernels</h2>
  <table>
    <tr><th>Board</th><th>Page size</th><th>APT package</th><th>Kernel release</th></tr>
{rows}
  </table>
  <p>The CM4 (Cortex-A72) cannot boot a 16K-page kernel: on CM4 use <code>linux-image-clockworkpi-4k</code>.</p>

  <h2>APT repository</h2>
  <p>Add the repository:</p>
  <pre>curl -fsSL {e(apt_base)}/key.gpg \\
  | sudo gpg --dearmor -o /usr/share/keyrings/clockworkpi-linux.gpg
echo "deb [signed-by=/usr/share/keyrings/clockworkpi-linux.gpg arch=arm64] {e(apt_base)} stable main" \\
  | sudo tee /etc/apt/sources.list.d/clockworkpi-linux.list
sudo apt update</pre>
  <p>Then install the kernel for your board and reboot:</p>
  <pre># CM5: 16K pages (default)
sudo apt install linux-image-clockworkpi

# CM4 (or CM5 with 4K pages)
sudo apt install linux-image-clockworkpi-4k

sudo reboot</pre>
  <p>The two packages replace each other: installing one switches the boot kernel.</p>

  <p>Later upgrades:</p>
  <pre>sudo apt update && sudo apt upgrade
sudo reboot</pre>

  <h2>Download archives</h2>
  <p>Kernel image, modules, and device trees (no package manager):</p>
  <ul>
{downloads}
  </ul>

  <p>Repository base: <a href="{e(apt_base)}/"><code>{e(apt_base)}/</code></a></p>
  <p><strong>Source:</strong> <a href="https://github.com/{e(repo)}">{e(repo)}</a></p>
  <p><strong>Workflow run:</strong> <a href="{e(run_url)}">{e(run_url)}</a></p>
</body>
</html>
"""
Path(pages_dir, "index.html").write_text(doc, encoding="utf-8")
print(f"Wrote {pages_dir}/index.html")
PY
