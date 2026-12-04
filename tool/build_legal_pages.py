"""Genera las páginas de stockealo.online que salen de textos de la app.

- /terminos y /privacidad: de lib/features/legal/presentation/screens/legal_document_screen.dart
- /versiones (0.18.17): de lib/features/home/data/whats_new_entries.dart, la misma
  lista de las Novedades de la app

Si cambian en la app, la web se actualiza al publicar.

Uso:  python tool/build_legal_pages.py [carpeta_de_salida]   (por defecto: web_site)
      python tool/build_legal_pages.py --apk-notes archivo.md  (notas del APK)
"""

import html
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "lib/features/legal/presentation/screens/legal_document_screen.dart"
VERSIONS = ROOT / "lib/features/home/data/whats_new_entries.dart"
PUBSPEC = ROOT / "pubspec.yaml"
VERSIONS_URL = "https://stockealo.online/versiones/"
# Las mismas que muestra la app (WhatsNewSheet.shownInApp)
APK_NOTES_VERSIONS = 4

# Literal de Dart entre comillas simples, con escapes
_LITERAL = re.compile(r"'((?:[^'\\]|\\.)*)'")


def _dart_string(code: str) -> str:
    """Une los literales adyacentes de Dart ('a' 'b') y resuelve sus escapes."""
    parts = []
    for raw in _LITERAL.findall(code):
        parts.append(re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), raw))
    return "".join(parts)


def _block(text: str, start: str, end: str | None) -> str:
    i = text.index(start)
    j = text.index(end, i) if end else len(text)
    return text[i:j]


def _field(code: str, name: str) -> str:
    """Valor de un argumento con nombre hecho de literales de texto: name: 'a' 'b'"""
    m = re.search(name + r":\s*((?:'(?:[^'\\]|\\.)*'\s*)+)", code)
    if not m:
        raise SystemExit(f"No se encontró {name} en: {code[:80]}")
    return _dart_string(m.group(1))


def parse(text: str, view: str, next_view: str | None) -> dict:
    block = _block(text, f"class {view}", f"class {next_view}" if next_view else "Widget _buildHeader(")
    header = block[block.index("_buildHeader("):block.index("_buildSection(")]
    sections = []
    for part in block.split("_buildSection(")[1:]:
        sections.append({
            "number": _field(part, "number"),
            "title": _field(part, "title"),
            "content": _field(part, "content"),
        })
    return {"title": _field(header, "title"), "subtitle": _field(header, "subtitle"), "sections": sections}


def _content_html(content: str) -> str:
    """Párrafos separados por línea en blanco; las líneas con • se vuelven lista."""
    out = []
    for para in content.split("\n\n"):
        lines = [l for l in para.split("\n") if l.strip()]
        bullets = [l for l in lines if l.lstrip().startswith("•")]
        if bullets and len(bullets) == len(lines):
            items = "".join(f"<li>{html.escape(l.lstrip()[1:].strip())}</li>" for l in lines)
            out.append(f"<ul>{items}</ul>")
        else:
            out.extend(f"<p>{html.escape(l)}</p>" for l in lines)
    return "\n".join(out)


PAGE = """<!doctype html>
<html lang="es">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{page_title} · Stockealo</title>
  <meta name="description" content="{page_title} de Stockealo, la app de inventario y ventas para negocios pequeños.">
  <link rel="icon" href="/favicon.png">
  <script src="/theme.js"></script>
  <link rel="stylesheet" href="/site.css">
</head>
<body>
  <header class="topbar">
    <div class="wrap topbar-in">
      <a class="brand" href="/"><img src="/logo.png" alt="" width="32" height="32"> Stockealo</a>
      <nav class="legal-nav">
        <a href="/terminos/"{terms_current}>Términos</a>
        <a href="/privacidad/"{privacy_current}>Privacidad</a>
      </nav>
    </div>
  </header>
  <main class="wrap doc">
    <h1>{title}</h1>
    <p class="muted">{subtitle}</p>
    {sections}
  </main>
  <footer class="footer">
    <div class="wrap">
      <a href="/">Inicio</a> · <a href="/terminos/">Términos y condiciones</a> · <a href="/privacidad/">Política de privacidad</a>
      <p class="muted">Este texto es el mismo que aparece en la app (Ajustes › Términos y privacidad).</p>
    </div>
  </footer>
</body>
</html>
"""


def render(doc: dict, page_title: str, current: str) -> str:
    sections = "\n".join(
        f'<section class="doc-section"><h2><span class="num">{html.escape(s["number"])}</span>'
        f'{html.escape(s["title"])}</h2>\n{_content_html(s["content"])}</section>'
        for s in doc["sections"]
    )
    return PAGE.format(
        page_title=page_title,
        title=html.escape(doc["title"]),
        subtitle=html.escape(doc["subtitle"]),
        sections=sections,
        terms_current=' aria-current="page"' if current == "terms" else "",
        privacy_current=' aria-current="page"' if current == "privacy" else "",
    )


_ENTRY = re.compile(
    r"\(\s*version: '([^']*)',\s*date: '([^']*)',\s*title: ((?:'(?:[^'\\]|\\.)*')),"
    r"\s*isNew: (true|false),\s*items: \[(.*?)\],\s*\),",
    re.S,
)
_VERSION = re.compile(r"^\d+\.\d+\.\d+$")
_DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_MONTHS = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"]


def _version_key(v: str) -> tuple:
    return tuple(int(x) for x in v.split("."))


def parse_versions(text: str, app_version: str | None = None) -> list[dict]:
    """Lee kWhatsNewEntries. Se niega (SystemExit) si algo no cuadra, para no
    publicar una página incompleta."""
    body = text[text.index("const kWhatsNewEntries"):]
    entries = []
    for m in _ENTRY.finditer(body):
        version, date, title, is_new, items_src = m.groups()
        items = [_dart_string(f"'{raw}'") for raw in _LITERAL.findall(items_src)]
        entry = {"version": version, "date": date, "title": _dart_string(title), "is_new": is_new == "true", "items": items}
        if not _VERSION.match(version) or not _DATE.match(date) or not entry["title"].strip() or not items:
            raise SystemExit(f"Versión incompleta en whats_new_entries.dart: {version}")
        entries.append(entry)
    if not entries or len(entries) != body.count("version: '"):
        raise SystemExit("No se pudieron leer todas las versiones de whats_new_entries.dart")
    for a, b in zip(entries, entries[1:]):
        if _version_key(a["version"]) <= _version_key(b["version"]):
            raise SystemExit(f"Versiones fuera de orden: {a['version']} antes de {b['version']}")
    # Una versión sin nada para contar puede no estar (0.18.17), pero nunca una más nueva que la app
    if app_version and _version_key(entries[0]["version"]) > _version_key(app_version):
        raise SystemExit(f"La versión {entries[0]['version']} es más nueva que la de pubspec.yaml ({app_version})")
    return entries


def _app_version() -> str:
    m = re.search(r"^version:\s*([\d.]+)\+", PUBSPEC.read_text(encoding="utf-8"), re.M)
    if not m:
        raise SystemExit("No se encontró version: en pubspec.yaml")
    return m.group(1)


def _date_es(date: str) -> str:
    y, m, d = (int(x) for x in date.split("-"))
    return f"{d} {_MONTHS[m - 1]} {y}"


VERSIONS_PAGE = """<!doctype html>
<html lang="es">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Todas las versiones · Stockealo</title>
  <meta name="description" content="Lo que trajo cada versión de Stockealo, la app de inventario y ventas para negocios pequeños.">
  <link rel="icon" href="/favicon.png">
  <script src="/theme.js"></script>
  <link rel="stylesheet" href="/site.css">
</head>
<body>
  <header class="topbar">
    <div class="wrap topbar-in">
      <a class="brand" href="/"><img src="/logo.png" alt="" width="32" height="32"> Stockealo</a>
      <nav class="legal-nav">
        <a href="/app/">Abrir la app</a>
      </nav>
    </div>
  </header>
  <main class="wrap doc">
    <h1>Todas las versiones</h1>
    <p class="muted">Lo que trajo cada versión de Stockealo, de la más nueva a la más vieja. La app muestra las últimas {shown} en Novedades.</p>
    {sections}
  </main>
  <footer class="footer">
    <div class="wrap">
      <a href="/">Inicio</a> · <a href="/terminos/">Términos y condiciones</a> · <a href="/privacidad/">Política de privacidad</a>
    </div>
  </footer>
</body>
</html>
"""


def render_versions(entries: list[dict]) -> str:
    sections = "\n".join(
        f'<section class="doc-section" id="v{e["version"]}"><h2><span>{html.escape(e["version"])} · {html.escape(e["title"])}</span>'
        f'<span class="tag{" tag-new" if e["is_new"] else ""}">{"Novedad" if e["is_new"] else "Arreglos"}</span></h2>\n'
        f'<p class="doc-date">{_date_es(e["date"])}</p>\n'
        f'<ul>{"".join(f"<li>{html.escape(i)}</li>" for i in e["items"])}</ul></section>'
        for e in entries
    )
    return VERSIONS_PAGE.format(sections=sections, shown=APK_NOTES_VERSIONS)


def render_apk_notes(entries: list[dict], app_version: str) -> str:
    """Notas del APK en GitHub: las mismas versiones que la app y el enlace a todas"""
    out = [f"## Stockealo v{app_version}: lo más reciente", ""]
    for e in entries[:APK_NOTES_VERSIONS]:
        out.append(f"### {e['title']} ({e['version']})")
        out.extend(f"- {i}" for i in e["items"])
        out.append("")
    out.append(f"Todas las versiones: {VERSIONS_URL}")
    return "\n".join(out) + "\n"


def main() -> None:
    app_version = _app_version()
    versions = parse_versions(VERSIONS.read_text(encoding="utf-8"), app_version)
    if len(sys.argv) > 2 and sys.argv[1] == "--apk-notes":
        Path(sys.argv[2]).write_text(render_apk_notes(versions, app_version), encoding="utf-8")
        print(f"{sys.argv[2]}: {min(len(versions), APK_NOTES_VERSIONS)} versiones")
        return
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "web_site"
    text = SOURCE.read_text(encoding="utf-8")
    terms = parse(text, "_TermsOfServiceView", "_PrivacyPolicyView")
    privacy = parse(text, "_PrivacyPolicyView", None)
    if not terms["sections"] or not privacy["sections"]:
        raise SystemExit("No se encontraron secciones legales: revisa legal_document_screen.dart")
    for folder, doc, name, current in [
        ("terminos", terms, "Términos y condiciones", "terms"),
        ("privacidad", privacy, "Política de privacidad", "privacy"),
    ]:
        target = out / folder / "index.html"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(render(doc, name, current), encoding="utf-8")
        print(f"{target}: {len(doc['sections'])} secciones")
    target = out / "versiones" / "index.html"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(render_versions(versions), encoding="utf-8")
    print(f"{target}: {len(versions)} versiones")


if __name__ == "__main__":
    main()
