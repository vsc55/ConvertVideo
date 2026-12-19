"""
preparar.py - Junta en docs-web/_src/ lo que publica la web de documentacion (MkDocs).

MkDocs solo publica lo que hay dentro de UNA carpeta (docs_dir), y la documentacion de ConvertVideo
vive en varias: README.md, changelog.md, docs/ y manual/ (con sus capturas). Se copian con la MISMA
estructura que en el repositorio, asi los enlaces relativos entre ellas (../manual/README.md,
../docs/ref-configuracion.md...) siguen valiendo tal cual, sin tocar ningun documento. Los que salen
de aqui (al codigo: ../lib/Audio.psm1...) los convierte en enlaces a GitHub docs-web/hooks.py.

Uso (desde la raiz del repositorio):
    python docs-web/preparar.py
    mkdocs serve -f docs-web/mkdocs.yml      # o: mkdocs build --strict -f docs-web/mkdocs.yml
"""
import shutil
import sys
from pathlib import Path

WEB = Path(__file__).resolve().parent
ROOT = WEB.parent
SRC = WEB / "_src"

# Lo que se publica: ficheros sueltos de la raiz y carpetas enteras (solo lo que es documentacion:
# markdown e imagenes; los scripts que generan las capturas se quedan fuera).
FICHEROS = ["README.md", "changelog.md"]
CARPETAS = ["docs", "manual"]
EXTENSIONES = {".md", ".png", ".gif", ".jpg", ".jpeg", ".svg", ".webp"}


def main() -> int:
    if SRC.exists():
        shutil.rmtree(SRC)
    SRC.mkdir(parents=True)
    copiados = 0
    for nombre in FICHEROS:
        origen = ROOT / nombre
        if not origen.is_file():
            print(f"falta {nombre}", file=sys.stderr)
            return 1
        shutil.copy2(origen, SRC / nombre)
        copiados += 1
    for carpeta in CARPETAS:
        base = ROOT / carpeta
        if not base.is_dir():
            print(f"falta la carpeta {carpeta}", file=sys.stderr)
            return 1
        for origen in base.rglob("*"):
            if origen.is_file() and origen.suffix.lower() in EXTENSIONES:
                destino = SRC / origen.relative_to(ROOT)
                destino.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(origen, destino)
                copiados += 1
    # El icono de la aplicacion (lo genera manual/generar-logo.ps1) como favicon de la web.
    icono = ROOT / "icon.ico"
    if icono.is_file():
        (SRC / "assets").mkdir(exist_ok=True)
        shutil.copy2(icono, SRC / "assets" / "favicon.ico")
    print(f"docs-web/_src: {copiados} ficheros")
    return 0


if __name__ == "__main__":
    sys.exit(main())
