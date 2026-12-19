"""
hooks.py - Retoques de MkDocs para publicar la documentacion tal cual esta en el repositorio.

1. Los enlaces que salen de lo publicado (al codigo: ../lib/Audio.psm1, ../bin/Convert.ps1, test/...)
   pasan a ser enlaces a ese fichero en GitHub. En el repositorio funcionan como estan; en la web no
   hay nada a lo que apuntar, y con 'strict' cada uno pararia la compilacion.
2. Las imagenes con '#gh-light-mode-only' / '#gh-dark-mode-only' (los logos claro y oscuro, como los
   entiende GitHub) pasan a '#only-light' / '#only-dark', que es como los entiende Material: si no, la
   web ensenaria los dos.

Un enlace a algo que NO existe ni en lo publicado ni en el repositorio no se toca: MkDocs lo marca, que
es lo que tiene que pasar con un enlace roto.
"""
import os
import posixpath
import re

REPO = "https://github.com/vsc55/ConvertVideo"
RAMA = "master"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Destino de un enlace markdown '](...)' o de un atributo HTML src="..." / href="...".
_ENLACE = re.compile(r'(?P<pre>\]\(|(?:src|href)=")(?P<url>[^)"\s]+)')
_ESQUEMA = re.compile(r"^(?:[a-z][a-z0-9+.-]*:|#|/)", re.IGNORECASE)


def _a_github(markdown, page, files):
    base = posixpath.dirname(page.file.src_uri)

    def cambiar(m):
        url = m.group("url")
        if _ESQUEMA.match(url):
            return m.group(0)
        ruta, almohadilla, ancla = url.partition("#")
        if not ruta:
            return m.group(0)
        destino = posixpath.normpath(posixpath.join(base, ruta))
        if destino.startswith("..") or files.get_file_from_path(destino) is not None:
            return m.group(0)
        real = os.path.join(ROOT, destino)
        if not os.path.exists(real):
            return m.group(0)
        tipo = "tree" if os.path.isdir(real) else "blob"
        nuevo = f"{REPO}/{tipo}/{RAMA}/{destino}" + (almohadilla + ancla if almohadilla else "")
        return m.group("pre") + nuevo

    return _ENLACE.sub(cambiar, markdown)


def on_page_markdown(markdown, page, config, files, **kwargs):
    markdown = _a_github(markdown, page, files)
    markdown = markdown.replace("#gh-light-mode-only", "#only-light").replace("#gh-dark-mode-only", "#only-dark")
    return markdown


def on_page_context(context, page, config, nav, **kwargs):
    # 3. Los indices se titulan 'Manual de uso — ConvertVideo' (en GitHub no se sabe de que proyecto
    #    son); en la web el nombre ya lo pone Material detras: sin esto, la pestana decia
    #    'Manual de uso — ConvertVideo - ConvertVideo'.
    sufijo = " — " + config["site_name"].split(" ")[0]
    if page.title and page.title.endswith(sufijo):
        page.title = page.title[: -len(sufijo)]
    return context
