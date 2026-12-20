# 3. Convertir: la cola en marcha

[⬅ Preparar](02-preparar.md) · [Índice](README.md) · [Siguiente: cuando algo no sale ➡](04-cuando-algo-falla.md)

`Convert-gui.cmd` abre un panel con **todos los vídeos de `Original\`**, en qué estado está cada uno, quién lo está codificando y por dónde va. Sustituye a tener cuatro consolas negras abiertas mirándolas de una en una.

Nada más lanzarlo sale una **pantalla azul de arranque** con lo que está haciendo (cargar, leer la configuración, comprobar herramientas, abrir la cola) mientras se prepara la ventana, que tarda unos segundos; se quita sola en cuanto la cola está lista. Si ya tienes la cola abierta, aunque esté escondida junto al reloj, volver a lanzarlo **la trae al frente** en vez de abrir otra.

![La cola](img/cola.png#gh-light-mode-only)![La cola](img/cola-oscuro.png#gh-dark-mode-only)

Al abrir comprueba que están las herramientas necesarias. Si falta FFmpeg te lo dice y se ofrece a abrir setup ahí mismo, en vez de dejarte descubrirlo a mitad de una conversión.

## La tabla

| Columna | Qué enseña |
|---|---|
| **Archivo** | El nombre base, el mismo que identifica su job y su salida. |
| **Tamaño** | Del archivo de entrada. |
| **Calidad** | `1080p`, `4K`, `720p`… del original; si el perfil lo reescala, también cómo queda: `1080p → 720p`. Quitar barras no la cambia. En los que aún no tienen job se rellena sola en unos segundos (hay que mirar el archivo). |
| **Estado** | Los seis de la tabla siguiente. |
| **Bordes** | `[x]` si a ese archivo se le recorta; `[ ]` si se buscaron barras y no había; vacío si ni se miró. |
| **Audio** | Lo que conviene **revisar después de codificar**: `[x] sync 0,25s` (se aplica un retardo: escúchalo), `2 pistas` (comprueba que tu reproductor coge la buena), `5.1` (hay mezcla a estéreo por medio). |
| **Worker** | El PID del proceso que lo tiene cogido. |
| **Progreso** | Paso, barra, % y velocidad mientras se codifica; cuando está hecho, el tamaño de la salida y qué porcentaje es del original. Es la columna que se estira al agrandar la ventana. |
| **ETA** | Lo que falta, según el worker. |

Debajo, una línea con los totales: *6 archivo(s) · 1 codificando · 1 en cola · 1 sin preparar · 1 hecho(s) · 1 sin terminar · 1 bloqueo(s) huérfano(s) · 1 worker(s) activo(s)*.

### Los estados

```mermaid
flowchart LR
    SP["Sin preparar"] -->|"Preparar pendientes<br/>o Editar"| EC["En cola"]
    EC -->|"Quitar de la cola"| SP
    EC -->|"Iniciar"| CO["Codificando"]
    CO -->|"termina bien"| HE["Hecho"]
    CO -->|"Parar este"| EC
    CO -->|"su worker muere"| BH["Bloqueo huérfano"]
    BH -->|"Liberar el bloqueo huérfano<br/>(o lo coge otro worker)"| EC
    CO -->|"se corta con la salida escrita<br/>(cancelado, cerrado, sin luz)"| ST["Sin terminar"]
    ST -->|"Eliminar la salida a medias"| EC
```

| Estado | Qué significa | Qué hacer |
|---|---|---|
| **Sin preparar** | Está el vídeo, pero no tiene job. | `Preparar pendientes` ([página 2](02-preparar.md)). |
| **En cola** | Tiene job y nadie lo ha cogido. | `Iniciar`. |
| **Codificando** | Lo tiene un worker vivo. | Mirar el progreso. |
| **Hecho** | Existe la salida y ya no queda job. | Nada. |
| **Sin terminar** | Existe la salida **pero el job sigue ahí**: la conversión no llegó a acabar (se canceló, se cerró, se fue la luz). Lo que hay en `Convertido\` está a medias. | Botón derecho → *Eliminar la salida a medias*, y vuelve a la cola. |
| **Bloqueo huérfano** | Quedó un bloqueo de un worker que ya no existe. | Botón derecho → *Liberar el bloqueo huérfano* (o lo roba solo el siguiente worker). |

Esa diferencia entre *Hecho* y *Sin terminar* importa más de lo que parece: el worker **salta** los archivos que ya tienen salida, así que mientras el resto a medias siga ahí, ese vídeo no se rehace nunca.

## La barra de herramientas

![La barra](img/cola-barra.png#gh-light-mode-only)![La barra](img/cola-barra-oscuro.png#gh-dark-mode-only)

Cuatro grupos, separados por una línea:

| Grupo | Botones |
|---|---|
| **Toda la cola** | **`Iniciar`** abre los workers y empieza. **`Parar al acabar`** es la parada **ordenada**: cada worker termina el archivo que tenga y no coge más (no se pierde nada). **`Cancelar todo`** corta en seco los workers y su ffmpeg: se pierde lo que estuviera en curso, por eso pide confirmación. |
| **El archivo marcado** | Lo que se le puede hacer al que tengas marcado en la lista: **`Editar`** su job, **`Parar este`** (solo ese worker; el archivo vuelve a la cola) y **`Quitar de la cola`**. Son las mismas opciones del botón derecho, a la vista. |
| **Preparación** | **`Preparar pendientes (N)`**. |
| **Carpetas y vista** | Solo con icono (el nombre y el atajo salen al pasar el ratón): carpeta **Original**, carpeta **Convertido**, **Actualizar** y **Tema**. |
| **Setup** | También solo con icono: **Configuración** (la rueda) abre el editor de la configuración y **Herramientas** (la llave) la ventana para instalar o cambiar la versión de ffmpeg y las demás. Abren la ventana de setup **ya en esa sección**, sobre el mismo config que la cola y en su propia ventana: la cola sigue a lo suyo. Lo que cambies en la configuración vale para los workers que se lancen **después**. |
| **Carpetas** | **`Original`** y **`Convertido`** las abren en el explorador. |
| **Vista** | **`Actualizar`**: refresca ya (la lista se refresca sola cada segundo mientras hay algo en marcha, y cada tres cuando no). **`Tema`**: cambia entre claro y oscuro al momento, y lo deja guardado para la próxima vez ([página 1](01-primeros-pasos.md#claro-u-oscuro)). |

Los botones se encienden y se apagan según lo que se puede hacer: `Iniciar` nunca pasa de **Workers en paralelo**: con menos en marcha abre solo los que falten (sube el número y púlsalo para añadir más), con el máximo en marcha se apaga, y sin nada en cola también (el tooltip dice por qué). Si has pulsado `Parar` y te arrepientes, `Iniciar` vuelve a estar disponible al momento: **anula la parada** y los workers que siguen codificando continúan con la cola, sin abrir ninguno de más.

### Codificar solo unos cuantos

Si marcas filas antes de pulsar, `Iniciar` cambia a **`Iniciar (N elegidos)`**. Y si lo marcado es solo una parte de la cola, se pregunta antes de arrancar:

> Tienes 3 archivo(s) marcados de los 12 que hay en cola. ¿Qué codifico?
> **Solo los 3 marcados** · **Toda la cola** · Cancelar

Está así porque es una trampa fácil: marcas una fila solo para leer su resumen y, sin darte cuenta, el botón pasa a codificar únicamente esa.

## El botón derecho

![Menú contextual](img/cola-menu.png#gh-light-mode-only)![Menú contextual](img/cola-menu-oscuro.png#gh-dark-mode-only)

| Opción | Sobre qué actúa |
|---|---|
| *Codificar solo este* | Los marcados que estén **en cola**: abre un worker solo para ellos. |
| *Parar la conversión de este archivo (vuelve a la cola)* | Mata **su** worker (y su ffmpeg), no los demás. El archivo vuelve a la cola y lo empieza de nuevo el siguiente worker libre; si no quieres convertirlo, después *Quitar de la cola*. |
| *Ver el proceso (log)* | Si se está codificando, su log **en vivo**; si ya terminó, el tramo del log donde se convirtió. |
| *Reproducir el ORIGINAL* / *el CONVERTIDO* | Abre el vídeo para verlo. El convertido aparece en cuanto existe el archivo — también **mientras se codifica** (*a medio hacer*), que es la forma rápida de comprobar que va bien sin esperar al final. |
| *Preparar / editar el job* | Abre el editor ([página 2](02-preparar.md)). No se puede con un archivo que se está codificando: el worker ya trabaja con la copia que leyó. |
| *Ver el job* | El `.job.json` tal cual, para mirar qué se decidió. |
| *Abrir la carpeta del archivo* | En el explorador. |
| *Eliminar la salida a medias* | Borra el resto de una conversión cortada para que se rehaga. |
| *Liberar el bloqueo huérfano* | Quita un bloqueo de un worker que ya no existe. |
| *Quitar de la cola* | Borra su job: el archivo vuelve a *sin preparar*. |

Las opciones que no tienen sentido para la fila marcada salen en gris.

### Ver el resultado

Lo normal después de convertir es querer **verlo**: *Reproducir el CONVERTIDO* lo abre, y *Reproducir el ORIGINAL* abre el de entrada para comparar (se pueden tener los dos abiertos a la vez y saltar de uno a otro).

Lo abre **tu reproductor de siempre** (el que Windows tenga asociado a los `.mkv`), así que tienes tus atajos y tus subtítulos como los tengas configurados. Si no hubiera ninguno asociado, se usa el `ffplay` que ya trae el programa. Y si prefieres uno concreto, en `config.json` → `preview.player` puedes fijar `ffplay` o `external` con la ruta a tu reproductor (`preview.playerExe`).

La cola **no se queda bloqueada** mientras ves el vídeo: el reproductor se abre aparte y la lista sigue refrescándose.

## Ver qué está haciendo un archivo

**Doble clic** en una fila que se esté codificando (o *Ver el proceso*) abre su log en vivo, refrescado cada segundo:

![El proceso de un archivo](img/cola-proceso.png#gh-light-mode-only)![El proceso de un archivo](img/cola-proceso-oscuro.png#gh-dark-mode-only)

En un archivo **ya terminado** hace lo equivalente: busca en `logs\` el **tramo de ese archivo** y lo enseña tal cual, que es como se averigua qué pasó con una conversión de hace tres horas.

Dos cosas que conviene saber: el log va unos segundos por detrás (PowerShell lo vuelca por bloques) y **no** trae la barra de progreso — esa se escribe aparte justamente para no inundar el log; el % en vivo lo tienes en la fila de la cola.

La ventana es **modal**: mientras la miras no se toca la cola (que sigue refrescándose por dentro). Se probó a hacerla sin modo y no salió bien, está contado en [ref-gotchas.md](../docs/ref-gotchas.md).

## Las pestañas de abajo

La línea con los puntitos que separa la lista de las pestañas **se arrastra**: reparte el alto como te convenga.

- **Resumen del archivo** — lo que se le va a hacer al archivo marcado, sacado de su job, en **tres bloques** (*Vídeo*, *Audio*, *Subtítulos*): el perfil **en palabras** (y debajo, en gris, su etiqueta de siempre), recorte y tamaño que queda, qué pistas de audio se conservan y cómo quedan, qué subtítulos. Lo que se descarta sale en gris y lo que **QUEDA**, en verde. Es la forma rápida de comprobar que lo preparado es lo que querías. Con el **botón derecho** sobre el resumen puedes copiarlo o contar las líneas de los subtítulos (eso último hay que leerse el archivo entero, así que solo se hace si lo pides).
- **Log** — el transcript completo de cualquier worker, con *Seguir* para quedarse en el final y *Abrir fuera* para verlo en tu editor.

![Pestaña de log](img/cola-log.png#gh-light-mode-only)![Pestaña de log](img/cola-log-oscuro.png#gh-dark-mode-only)

- **Sesión** — los ajustes de **esta** sesión:

![Pestaña de opciones](img/cola-opciones.png#gh-light-mode-only)![Pestaña de opciones](img/cola-opciones-oscuro.png#gh-dark-mode-only)

| Ajuste | Qué hace |
|---|---|
| **Workers en paralelo** | Cuántas conversiones a la vez al pulsar `Iniciar`. Arranca con lo que diga `behavior.workers` del config; lo que pongas aquí vale para esta sesión. |
| **Ver las consolas de los workers** | Marcado, cada worker abre su ventana negra. Desmarcado van ocultos y se siguen desde la pestaña *Log*. |
| **Si el vídeo recodificado engorda, quedarse con el original** | Valor de partida para los jobs **nuevos**; cada archivo se lo lleva congelado en el suyo y ahí se puede cambiar. |
| **Al minimizar, esconder en el área de notificación** | La ventana se va junto al reloj en vez de quedarse en la barra de tareas. Vuelve con **doble clic** en su icono, o con *Abrir* en el menú del botón derecho; desde ahí también se puede *Cerrar*. La primera vez de cada sesión avisa de dónde se ha metido. Las conversiones **siguen igual**: los workers son procesos aparte y no dependen de esta ventana. Mientras codifica, el icono **se mueve** (de serie, el anillo se va llenando con el avance; se cambia en `gui.trayAnimation`). Se recuerda (`gui.minimizeToTray`). |

¿Cuántos workers? Cada uno es un proceso aparte con su propio ffmpeg, y todos comparten la misma GPU y el mismo disco, así que subir el número no multiplica la velocidad: a partir de cierto punto solo se estorban. Lo sensato es probar con dos y mirar la velocidad (`1.8x` y compañía) en la columna de progreso antes de subir más.

## Atajos de teclado

| Tecla | Qué hace |
|---|---|
| **F5** | Actualizar la lista. |
| **F2** | Lo mismo que el botón *Editar*: con el archivo **ya preparado** abre su job para retocarlo; si **no** lo está, abre su editor preguntando el perfil (o sea, lo prepara); y con **varias filas marcadas** que tengan job, la **edición en bloque**. Si no hay nada que editar, el botón está apagado y la tecla no hace nada. |
| **Intro** | Lo mismo que `F2`, cuando el foco está en la lista. |
| **F6** | Preparar pendientes. |
| **F9** | Iniciar las conversiones. |
| **Esc** | Parar (los workers terminan el archivo en curso y no cogen más). **Pregunta antes**: es la tecla que se pulsa sin pensar para cerrar cualquier cosa, y aquí pararía la cola. |
| **Ctrl+A** | Marcar todas las filas (con el foco en la lista). |
| **Ctrl+1 / 2 / 3** | Ir a *Resumen del archivo* / *Log* / *Sesión*. |
| **Ctrl+O** | Abrir la carpeta `Original\`. |
| **Ctrl+D** | Abrir la carpeta `Convertido\`. |
| **Ctrl+T** | Cambiar el tema (claro/oscuro). |

Un atajo hace **exactamente lo mismo que su botón**, incluido no hacer nada cuando el botón está apagado: `F9` no arranca nada si ya hay workers, y `Esc` no pregunta si no hay nada que parar. Cada botón lo dice en su ayuda emergente (*Actualizar la lista (F5)*).

Los avisos también se contestan con el teclado: el **primer botón** arranca con el foco (y es el que responde a **Intro**), **Tab** va a los demás y **Esc** cierra sin elegir, que siempre es la opción segura.

## Cerrar con conversiones en marcha

Cada worker es un **proceso aparte**: cerrar la ventana **no** lo para, seguiría codificando sin nada a la vista. Por eso, si cierras con workers vivos, se pregunta:

| Opción | Qué pasa |
|---|---|
| **Dejarlos en segundo plano** | Siguen codificando; al volver a abrir la cola aparecen otra vez. |
| **Parada ordenada** | Terminan el archivo que tengan y no cogen más. No se pierde nada. |
| **Cancelar todo** | Se cortan los workers y su ffmpeg: se pierde el archivo en curso. |
| **No cerrar** | Volver a la cola. |

---

Si algo se queda a medias o no aparece lo que esperabas: [4. Cuando algo no sale ➡](04-cuando-algo-falla.md)
