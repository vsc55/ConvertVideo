# 2. Preparar: decidir qué se le hace a cada vídeo

[⬅ Primeros pasos](01-primeros-pasos.md) · [Índice](README.md) · [Siguiente: convertir ➡](03-convertir.md)

El programa trabaja en dos tiempos, y esto es el primero:

1. **PREPARAR** — se decide (o se detecta) todo lo de cada archivo: qué pista de vídeo, si hay bandas negras que recortar, a qué tamaño, qué audio y en qué idioma, si hay desfase que corregir, qué subtítulos se conservan. Eso se **congela** en `Proceso\<nombre>.job.json`.
2. **CODIFICAR** — los workers cogen archivos preparados y los convierten sin preguntar nada ([página 3](03-convertir.md)).

Separarlo así tiene una ventaja práctica: contestas todo de una sentada y luego dejas la máquina codificando horas sin tener que estar delante.

## El perfil

Lo primero que se pregunta, **una sola vez para todo el lote**, es con qué perfil preparar. El perfil es el "cómo se codifica": encoder, calidad, si se buscan bandas negras, si se reescala y qué se hace con el audio.

![Elegir perfil](img/job-perfil.png)

Las etiquetas se leen así:

| Trozo | Significa |
|---|---|
| `A: 192K` | El audio se recodifica a 192 kbps. |
| `V: h265[NV]` | Vídeo H.265 por **GPU** NVIDIA (`[NV]`). Sin `[NV]`, es CPU. |
| `M10` | 10 bits (más color, menos *banding*). |
| `L5` | Level del códec. |
| `Q(1-23)` | Control de calidad (aquí, Qmín/Qmáx de NVENC). |
| `AUTO-BORDE` | **Busca bandas negras** y recorta solo si lo tiene claro. `DETECT BORDE` = las busca siempre y te lo enseña para que lo confirmes. |
| `RESIZE<=1920w` | Reduce a ese ancho como mucho (nunca amplía). |
| `COPY` | No recodifica el vídeo: lo copia tal cual (rapidísimo; solo arregla el contenedor, el audio y las pistas). |
| `Auto` | Elige el mejor encoder **de este equipo**: GPU si puede, si no CPU. Se resuelve al preparar y se guarda ya concretado en el job. |

Con **`Ajustar...`** se parte de un perfil y se cambia solo lo que quieras: subir el bitrate del audio, pasar de GPU a CPU, capar el ancho…

![Ajustar el perfil](img/job-ajustar.png)

Los campos vacíos significan "lo que diga la configuración global".

Y aquí está lo importante: el ajuste tiene **dos finales**.

| Botón | Qué pasa |
|---|---|
| **Aceptar** | Se usa en **este** lote y nada más. Lo ajustado se congela en el job. |
| **Guardar como perfil** | Le pones un **nombre** y además queda guardado: a partir de ahí sale en la lista de perfiles como uno más, marcado con `[config]`, en la ventana **y** en la consola. |

## Tus propios perfiles

Los perfiles guardados son tuyos y se mantienen desde tres sitios, todos equivalentes:

- **En el diálogo de arriba**: `Nuevo...` crea uno partiendo de cero, `Ajustar...` guarda el que estés tocando y `Borrar` quita el marcado (solo los `[config]`; los de serie no se tocan).
- **En setup** (`setup-gui.cmd` → *Configuración → Perfiles...*): la lista completa, con *Nuevo*, *Duplicar*, *Editar* y *Borrar*. Debajo de los tuyos salen los **de serie** en gris: no se pueden editar ni borrar, pero sí **duplicar** — es lo más cómodo para hacerte uno, porque partes de algo que ya funciona y solo cambias lo que quieras.

![Perfiles propios](img/setup-perfiles.png)

Con el botón **Predeterminado** marcas cuál de todos sale ya elegido cada vez que preparas (con un `*` delante); el mismo botón lo quita y vuelve a salir *Auto*. Si siempre usas el mismo perfil, esto te ahorra elegirlo cada vez.

- **En consola**: `setup.cmd` → *Configuración → Perfiles*, y también al terminar un perfil *Custom* en el menú de perfiles, que pregunta si lo quieres guardar (por defecto **no**).

Tres detalles que conviene saber:

- **El nombre es la identidad**: guardar con un nombre que ya existe **sustituye** ese perfil (así se edita). Si el nombre ya lo usa otro, se avisa y no se guarda nada.
- **Lo que dejes vacío no se guarda**, y eso es a propósito: significa "usa el valor global". Así, si mañana cambias el bitrate de audio general, tus perfiles lo siguen en vez de quedarse anclados a lo de aquel día.
- Un perfil guardado **aparece al momento** en la lista; no hay que reiniciar nada.

## Preparar pendientes (lo normal)

En la cola, el botón **`Preparar pendientes (N)`** recorre todos los archivos que aún no tienen job: pregunta el perfil una vez y luego va archivo por archivo **decidiendo lo que puede decidir solo**.

![Preparar pendientes](img/preparar.png)

| Columna | Qué dice |
|---|---|
| **Estado** | `preparado` (job escrito), `en espera` si necesita que lo revises y todavía no le toca, `revisar...` mientras te pregunta, `omitido` si cancelaste su ventana, `error` si el archivo no se puede leer. |
| **Bordes / tamaño** | `[x] 1920x800` = se han detectado barras y se recortan (el tamaño es el que queda). `[ ] sin barras` = se buscaron y no había. Un tamaño a secas = no hay recorte, pero el escalado cambia el tamaño. Vacío = ni se buscó ni cambia nada (por ejemplo con el vídeo en `copy`). |
| **Detalle** | `automatico` cuando se resolvió solo, `revisado a mano` cuando lo confirmaste tú, y el motivo cuando se paró a preguntar. Aquí también aparece lo que se detectó y se aplicó solo, como un retardo de audio. |

Abajo, el pie cuenta en qué va y el botón de la derecha dice lo que hace: mientras recorre es **`Cancelar`** (para después del archivo en curso, no a mitad), y al terminar pasa a **`Cerrar`**. Cuando acaba se nota: el resumen sale en **verde** —*"Hecho: 3 preparado(s) (0 con revisión), 0 omitido(s), 0 con error"*—, el título de la ventana dice *terminado* (para verlo desde la barra de tareas sin traerla delante) y el botón responde también a **Intro**. Si algo ha fallado o lo has cancelado, el resumen sale en **naranja**.

La casilla **`Cerrar al terminar`** hace que la ventana se cierre sola al acabar el recorrido, y se recuerda para la próxima vez (es la opción `gui.prepareAutoClose`). Solo se cierra si **todo** se ha preparado en automático y bien: si has **revisado** alguno a mano, lo has **omitido**, ha habido un **error** o la **cancelas**, se queda abierta aunque esté marcada y te dice por qué (*No se cierra sola: 1 con revisión…*). Ese resumen es el único sitio donde se cuenta lo que ha pasado.

**Solo se para a preguntar en los mismos casos en que se pararía la consola**: varias pistas de vídeo, vídeo anamórfico, ninguna o varias pistas de audio en tu idioma, subtítulos pero ninguno en tu idioma, o un recorte que no está claro. En esos casos abre el editor **ya relleno** y con el motivo escrito arriba; tú confirmas o cambias. **Mientras respondes no se para**: el análisis sigue con el resto en segundo plano, lo que no necesita nada se va guardando, y los que también necesitan que los mires quedan **en espera** y se abren uno detrás de otro según vas guardando. Si se ha parado a **confirmar un recorte** (perfil con detección de bordes completa, o un archivo que empieza por `_`), antes te enseña el vídeo **original** y luego **con el recorte**, igual que la consola; se desactiva con `gui.previewCropOnAsk`. Si ese recorte lo ven **todos** los puntos del escaneo y no hay nada más que revisar en el archivo, al terminar el foco queda en **`Guardar job`**: con **Intro** está hecho (`gui.focusSaveCropPct`).

```mermaid
flowchart TD
    A["Preparar pendientes<br/>eliges el perfil UNA vez"] --> B["Analiza cada archivo<br/>(mientras, puedes seguir)"]
    B --> Q{"¿Hay algo que la consola<br/>te preguntaría?"}
    Q -.- M["Varias pistas de vídeo · vídeo anamórfico ·<br/>audio en tu idioma: ninguna o varias ·<br/>subtítulos, pero ninguno en tu idioma ·<br/>un recorte de bordes dudoso"]
    Q -->|"no"| G["Se guarda solo<br/>Detalle: automático"]
    Q -->|"sí"| E["Se abre su editor<br/>con el motivo arriba, en naranja"]
    E -->|"Guardar job"| GR["Guardado<br/>Detalle: revisado a mano"]
    E -->|"Cancelar"| OM["Omitido<br/>(sigue sin preparar)"]
```

![Preparar se ha parado a revisar un archivo: dos pistas de audio en tu idioma](img/preparar-revision.png)

*Así se abre el editor cuando el recorrido se para: el **motivo**, en naranja arriba (aquí, dos pistas de audio en castellano: elige cuáles se quedan y cuál es la predeterminada), y lo demás ya relleno. Al guardarlo, en la lista sale como "revisado a mano".*

## El editor de un archivo

Lo abre el botón `Editar` de la barra, el doble clic en una fila, o el propio recorrido de arriba cuando necesita una decisión.

![Editor del job](img/job-editor.png)

| Zona | Qué se decide |
|---|---|
| **Perfil** | El de arriba. Cambiarlo aquí recalcula lo que dependa de él (incluida la regla de bordes) sin volver a leer el vídeo entero. |
| **Vídeo** | Qué pista, si se copia sin recodificar, el **recorte** (`ancho:alto:x:y`) y el **escalado**. `Detectar bordes` fuerza un escaneo completo, `Ver recorte` te lo enseña con el reproductor para que veas si te has pasado y `Ver original` reproduce el archivo **tal cual**, sin recortar: mirar los dos seguidos es la forma de decidir si el recorte se pasa o se queda corto. |
| **Escaneo** | Sale **plegado**: una línea con sus tres valores (*desde el segundo 120, 120 s por muestra, 6 muestras*) y *Avanzado: cambiarlo ▸*, que despliega las cajas. Son los tres números con los que se buscan las bandas negras: **desde** qué segundo, cuántos segundos dura **cada muestra** y **cuántas** se miran repartidas por el vídeo. Vienen puestos con lo que tengas en la configuración (`encode.video.border.*`) —el **desde**, según sea un episodio o una película (las películas saltan más cabecera)— y puedes cambiarlos **para este archivo** sin tocarla: un vídeo con logos al principio pide empezar más tarde, y uno con muchos planos oscuros, más muestras. Se usan al pulsar `Detectar bordes`, que además deja sin mirar el **final** del vídeo (los créditos). Lo que teclees se corrige a lo que se va a escanear de verdad (la muestra no baja de 5 s, que es lo mínimo para que `cropdetect` vea algo). |
| **Si engorda** | La casilla *«Si el vídeo recodificado engorda, quedarse con el original»*. A veces recodificar sale peor: el archivo ya venía muy comprimido y el resultado ocupa **más**. Con esto marcado, el worker lo comprueba al terminar el vídeo y, si ha engordado, se queda la pista original (el audio y los subtítulos ya hechos se conservan). Solo aplica si no tocas la imagen: sin recorte, sin escalado y sin cambiar el fps. Viene marcada o no según lo que tengas en *Sesión*, en la cola. |
| **Audio** | Una fila por pista. **Marcas** las que se conservan, dices cuál es la **predeterminada**, corriges el **idioma** si viene mal etiquetado y ajustas el **retardo** (`Sync`) si la voz va adelantada o atrasada. `Empieza (s)` dice cuántos segundos después del vídeo **empieza cada pista**, todas, del idioma que sean y marcadas o no (una puede empezar a los 14,9 s y otra en el 0). Es **informativo**: ese desfase ya sale bien en la conversión, con silencio delante, así que **no** lo copies al `Sync`, que es un retardo **extra** y se sumaría. `Escuchar original` reproduce la pista **tal cual** (con su desfase, si lo tiene) y `Con el retardo` la reproduce **como va a quedar**, aplicando el mismo retardo que aplicará el worker: es la comparación que hacía la consola al detectar un desfase (empieza pasado el retardo, para no oír segundos de silencio). `Detectar sincronía` vuelve a medir las pistas **marcadas**: úsalo si cambias de pista, porque la nueva no se había medido. Si un archivo llega aquí con un retardo propuesto, **escúchalo** antes de guardar: se propone, no se da por bueno. El idioma y el `Sync` se confirman con **Intro** (o al salir del campo) y la lista se entera en el sitio. También se pueden escribir **en la propia lista**: **doble clic** en la celda del idioma o del `Sync`, escribes e **Intro** (Esc lo deja como estaba). Es lo mismo que los campos de abajo, y el doble clic ahí no marca ni desmarca la pista. La lista mide lo que sus pistas (entre 3 y 8 filas, `gui.jobListRowsMin`/`jobListRowsMax`): la ventana ya no deja media pantalla en blanco. |
| **Subtítulos** | Una fila por pista, con idioma, códec, cuántas líneas tiene y si es **forzado**. Marcas los que se conservan. `Ver texto` enseña el contenido (o, si es de imagen tipo PGS, lo extrae y lo abre con tu programa asociado) y `Reproducir con este` abre el vídeo con ese subtítulo encima, que es la forma rápida de distinguir unos normales de unos forzados o unos SDH. El idioma, también con **doble clic** en su celda. |

Abajo del todo, en gris, la ventana va contando lo que ha hecho: en la captura, *"Sin barras (lo detectado es ruido de borde): no se recorta"*. Es el resultado de la detección de bandas negras que ha corrido al abrir, porque el perfil elegido las busca.

**`Guardar job`** escribe el `.job.json` y el archivo pasa a estar *en cola*. **`Cancelar`** no guarda nada.

| Tecla | Hace |
|---|---|
| **`Ctrl+S`** | *Guardar job*. |
| **`Ctrl+Intro`** | *Guardar y siguiente* (solo si lo abriste desde la cola). |
| **`Esc`** | *Cancelar*. Pero si estás escribiendo en una celda de la lista, `Esc` solo deshace esa celda; y si tienes un desplegable abierto, solo lo cierra. El editor sigue abierto: no se pierde lo que llevas hecho. |

`Intro` solo **no** guarda: confirma el campo de idioma o de Sync, o la celda que estés editando. Cada botón dice su tecla al pasar el ratón por encima. Si el botón está apagado (por ejemplo, *Guardar job* con un error en el pie), su tecla tampoco hace nada.

Si lo abriste desde la **cola**, además está **`Guardar y siguiente ▸`** (o **`Ctrl+Intro`**): guarda igual que *Guardar job* y abre directamente el **siguiente archivo de la lista** que se pueda editar, el que esté justo por debajo y no se esté codificando, ya hecho ni a medias. En la cola se marca, para que sepas por dónde vas; su ayuda emergente dice cuál viene. Así se repasan varios seguidos sin volver a la cola entre uno y otro. Si el siguiente está sin preparar, primero pregunta el perfil, como siempre. En el último sale apagado, y **`Cancelar`** corta la cadena. En *Preparar pendientes* no aparece: ahí el siguiente que necesita revisión ya se abre solo.

```mermaid
flowchart LR
    C["Cola: Editar<br/>(o doble clic)"] --> E["Editor del archivo"]
    E -->|"Guardar job<br/>o Cancelar"| V["Vuelves a la cola"]
    E -->|"Guardar y siguiente ▸<br/>(Ctrl+Intro)"| S{"¿Hay otro editable<br/>por debajo?"}
    S -->|"sí: se marca en la cola<br/>y se abre su editor"| E
    S -->|"no"| V
```

> Las pistas de subtítulos **vacías** (0 líneas) se enseñan pero no vienen marcadas: mapear una deja la barra de progreso clavada en 0% (es un fallo conocido de ffmpeg con pistas sin cues).

## Cambiar lo mismo en muchos jobs

Cuarenta capítulos y quieres que **todos** copien el vídeo en vez de recodificarlo: no hay que abrirlos uno a uno. Marca las filas en la cola (`Ctrl` / `Mayús`, o `Ctrl+A` para todas) y el botón pasa a decir **`Editar los N jobs`** — también está en el botón derecho.

![Editar varios jobs a la vez](img/job-bloque.png)

Se cambia **solo lo que marques**; lo demás se queda como está en **cada** job: su pista de audio, su idioma, su retardo, sus subtítulos, su recorte. Por eso arriba solo salen los ajustes que no dependen de lo que lleve dentro cada archivo: perfil, copiar/recodificar vídeo y audio, animación, escalado y recorte.

- Entran los archivos que ya tienen job y que **nadie está codificando**; con uno solo marcado se abre el editor de siempre.
- Cambiar el **perfil** arrastra si se recodifica vídeo y audio, como al preparar. Lo que marques debajo manda sobre eso.
- El **escalado** se escribe igual en todos: usa `1280:-2` (alto automático) si no todos tienen la misma proporción.
- No analiza nada, así que es inmediato aunque sean cuarenta.

## Detalles que ahorran tiempo

- Un archivo cuyo nombre empieza por **`_`** fuerza la detección de bordes aunque el perfil no la pida.
- Un archivo que empieza por **`TEST_`** se vuelve a preparar desde cero cada vez que arranca `Convert.cmd` en consola: su job viejo se tira. Va bien para iterar sobre la misma muestra cambiando opciones.
- Lo que decidas manda siempre sobre lo que proponía la detección automática.
- ¿Por qué a veces detecta bandas negras y a veces dice que no hay? Está explicado, con diagramas, en [explica-deteccion-bordes.md](../docs/explica-deteccion-bordes.md).

---

Con los jobs escritos, toca convertir: [3. La cola en marcha ➡](03-convertir.md)
