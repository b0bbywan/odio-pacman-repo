#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Add the web pages to an assembled repository: README.md as index.html,
# robots.txt and sitemap.xml.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
URL="https://pacman.odio.love"

die() { echo "error: $*" >&2; exit 1; }

case "${1:-}" in
  -h|--help|"")
    echo "Usage: render-site.sh <site-dir>"
    [ $# -gt 0 ] || exit 2
    exit 0
    ;;
esac

site="$1"
[ -f "${site}/key.gpg" ] || die "not an assembled repository: ${site}"

header="$(mktemp)"
trap 'rm -f "${header}"' EXIT
cat > "${header}" <<'EOF'
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  body { max-width: 760px; margin: 2rem auto; padding: 0 1rem;
         font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
         line-height: 1.6; color: #1a1a1a; }
  h1, h2, h3 { line-height: 1.25; }
  pre { background: #f4f4f4; padding: 1rem; border-radius: 4px; overflow-x: auto; }
  code { background: #f4f4f4; padding: 0.1rem 0.3rem; border-radius: 3px; font-size: 0.9em; }
  pre code { background: transparent; padding: 0; font-size: 0.85em; }
  table { border-collapse: collapse; margin: 1rem 0; }
  th, td { border: 1px solid #ddd; padding: 0.5rem 0.75rem; text-align: left; }
  th { background: #f4f4f4; }
  a { color: #0082FC; }
  img { max-width: 100%; }
</style>
EOF

pandoc "${ROOT}/README.md" --standalone \
  --metadata pagetitle="Odio Pacman Repository" \
  --include-in-header "${header}" \
  -o "${site}/index.html"

# Only the landing page belongs in search indexes.
cat > "${site}/robots.txt" <<EOF
User-agent: *
Disallow: /x86_64/
Disallow: /aarch64/

Sitemap: ${URL}/sitemap.xml
EOF

cat > "${site}/sitemap.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url>
    <loc>${URL}/</loc>
    <lastmod>$(date -u +%Y-%m-%d)</lastmod>
    <changefreq>weekly</changefreq>
  </url>
</urlset>
EOF
