# La cola de conversión en ventana (`Convert-gui.cmd`)

Panel único con **todos los archivos de `Original\`**, en qué estado está cada uno, qué worker lo está codificando y por dónde va, más el log en vivo. Sustituye a tener varias consolas negras abiertas (`Convert.cmd -WorkerOnly`) y mirarlas de una en una.

Es la fase **WORKER** con ratón, y también la de **PREPARAR** para el caso normal: con doble clic en un archivo se abre el editor de su job (más abajo). Lo que no está en ventana se sigue haciendo en la consola de siempre: ver [ref-flujo.md](ref-flujo.md).

| Lanzador | Qué hace |
|---|---|
| **`Convert-gui.cmd`** | Va **directo** con la configuración de siempre, sin preguntar… **salvo que mantengas Mayús** mientras arranca (unos 2 s, hasta que salga la pregunta): entonces se comporta como el de abajo. La tecla se cambia en `gui.askConfigKey` (`shift` de fábrica, `ctrl`, `any`, `off`). |
| **`extras\Convert-gui-Config.cmd`** | **Pregunta** siempre con qué configuración trabajar (es este mismo con `-AskConfig`): lista los `config*.json` de `config\` (`config.json`, `config.debug.json`…) y deja buscar otro en disco. Es el equivalente de elegir entre `Convert.cmd` y `extras\Convert-Debug.cmd` sin cambiar de lanzador. |

Con **`-Config <ruta>`** no pregunta ninguno de los dos, ni con la tecla: dar una ruta es más concreto que una tecla.

```
powershell -NoProfile -ExecutionPolicy Bypass -Sta -File bin\Convert-gui.ps1 [-Config <ruta>]
```

La regla es esa: **con `-Config` va directo, sin `-Config` pregunta** (el mismo selector que `setup-gui.cmd`).

## Al abrir: comprueba las herramientas

Lo primero que hace la ventana es mirar si está lo necesario (`Test-CvConvertReady`):

- **Falta `ffmpeg`** (no está instalada la versión que fija `downloads.ffmpeg.selected`): no se puede ni analizar ni codificar. Se dice **qué versión falta y cuáles hay instaladas**, y se ofrece **abrir setup ahí mismo** para instalarla o elegir otra ([ref-setup.md](ref-setup.md) → *Usar una versión YA instalada*). Si dices que no, la cola se abre igualmente para mirar, pero preparar y codificar seguirán avisando.
- **Faltan opcionales que esta configuración SÍ usa** (`aacgain` con `volume.method = aacgain`, `mkvtoolnix` con la limpieza de etiquetas activada): no bloquean, pero se avisa al abrir en vez de descubrirlo a mitad de una conversión.

Antes esto salía como la excepción cruda de `Process.Start` (*"el sistema no puede encontrar el archivo especificado"*) en medio de un análisis, que no dice nada.

## Qué se ve

| Columna | Contenido |
|---|---|
| Archivo | Nombre base (el mismo que identifica su job y su salida). |
| Tamaño | Del archivo de entrada. |
| Estado | Uno de los cinco de abajo. |
| Worker | PID del worker que lo tiene reclamado. |
| Progreso | Paso + barra + % + velocidad mientras se codifica; tamaño de la salida (y % respecto al original) cuando está hecho. Es la columna que **se estira** con la ventana: se queda con todo el espacio libre (las demás tienen ancho fijo). |
| ETA | Lo que falta, según el worker. |

Estados (catálogo único `Get-CvQueueStates`, en `lib\WorkerCore.psm1`):

| Estado | Cuándo | Qué hacer |
|---|---|---|
| **Sin preparar** | Hay vídeo en `Original\` pero no tiene `.job.json`. | Botón `Preparar pendientes` (o `Editar` para uno solo). |
| **En cola** | Tiene job y nadie lo ha reclamado. | `Iniciar`. |
| **Codificando** | Lo tiene un worker vivo. | Mirar el progreso. |
| **Bloqueo huérfano** | Quedó un `.lock` de un worker que ya no existe. | Menú contextual → *Liberar el bloqueo huérfano* (o lo roba solo el siguiente worker). |
| **Sin terminar** | Existe la salida **pero el job sigue ahí**: la conversión no acabó, así que lo que hay en `Convertido\` está **a medias**. Desde la 4.7.4 una codificación cortada ya no deja esto (ver abajo); sale con salidas de versiones anteriores o copiadas a mano. | Menú contextual → *Eliminar la salida a medias*: vuelve a la cola y se rehace. |
| **Hecho** | Existe `Convertido\<nombre>_fix.<ext>` **y ya no queda job**. | — |

## De dónde sale cada dato

Casi todo el estado de la cola **ya está en disco** y la ventana solo lo cruza (`Get-CvQueueStatus`), sin lanzar `ffprobe`: el job (`Proceso\<n>.job.json`), el bloqueo (`<n>.lock`, que guarda `PID`+equipo — ver [ref-jobs.md](ref-jobs.md)) y la salida (`Convertido\<n>_fix.<ext>`).

Ahí está la señal que distingue **hecho** de **cortado a medias**: el worker borra el `.job.json` **solo cuando termina bien**, así que *salida + job todavía presente* significa que la conversión no acabó. Importa más de lo que parece, porque el worker **salta** los archivos que ya tienen salida: mientras ese resto esté ahí, ese vídeo no se rehace nunca.

Por eso, desde la 4.7.4, **la salida no existe con su nombre hasta que está completa**: se escribe en `Convertido\<nombre>_fix.<ext>.part` y se renombra al acabar (`Get-CvPartialPath` / `Complete-CvOutput`). Si la codificación se corta —el botón *Cortar*, cerrar la consola, un apagón— lo que queda es el `.part`, que **no cuenta como salida**: el archivo vuelve a *En cola* y el siguiente worker lo rehace solo (ffmpeg sobrescribe el `.part`). Un `.part` solo se queda huérfano si ese vídeo no se vuelve a convertir nunca. La salida se busca además por su **nombre exacto**: una `<nombre>_fix.mp4` de cuando la salida era mp4 no es la `_fix.mkv` que espera el worker.

Lo único que **no** está en disco es el avance dentro de un archivo, así que cada worker lo publica en **`Proceso\<pid>.worker.json`**: archivo en curso, paso, %, ETA y velocidad. Lo escribe `Update-CvWorkerProgress` desde `Invoke-ToolProgress`, con **los mismos números que pinta la consola**, así que las dos caras enseñan lo mismo. Es best-effort: si falla la escritura, el worker sigue codificando como si nada.

Esto vale para **cualquier** worker, no solo los que abre la ventana: `Convert.ps1` publica su estado siempre, así que una consola arrancada a mano también aparece en el panel.

```mermaid
flowchart LR
    GUI["Convert-gui.ps1<br/>(ventana, no codifica)"] -->|abre| W1["Convert.ps1 -WorkerOnly -Unattended"]
    GUI -->|abre| W2["Convert.ps1 -WorkerOnly -Unattended"]
    W1 -->|"&lt;pid&gt;.worker.json"| P[("Proceso\")]
    W2 -->|"&lt;pid&gt;.worker.json"| P
    W1 -->|"&lt;nombre&gt;.lock"| P
    P -->|"lee cada segundo"| GUI
    GUI -->|"stop.flag (Parar)"| P
    P -->|"lo miran entre archivos"| W1
```

## Preparar en ventana (editor del job)

Dos caminos, los mismos que en consola.

### Preparar pendientes (el flujo normal)

Botón **`Preparar pendientes (N)`**. Decide lo mismo que la consola, pero **sin pararse mientras respondes**:

1. **Pregunta el perfil una vez** para todo el lote (mismo catálogo y mismas etiquetas que el menú de consola; *Auto* preseleccionado).
2. Hace el **autodiscover** de cada archivo (`Get-CvJobAutoPlan`): pistas, idiomas, subtítulos, escalado y **detección de bordes según el perfil** (`detectBorder` false/auto/true, con los mismos umbrales de votos). Va **en segundo plano** (`Start-CvPrepareAnalysis`: un *runspace* aparte del mismo proceso, porque WinForms solo tiene un hilo y ahí iba todo lo lento), archivo tras archivo, y cada fase se escribe en la barra de estado.
3. Lo que la consola resolvería sola **se guarda solo** (fila *preparado / automático*), **aunque tengas abierto el editor de otro archivo**. Solo pregunta **en los mismos casos en que preguntaría la consola**: esos archivos quedan *en espera* y su editor —ya relleno y con el motivo escrito arriba— se abre en orden, **en cuanto cierras el anterior**. Antes, al abrirse un editor se paraba todo hasta que le dabas a guardar, y con un lote largo el resto esperaba a que volvieras. Funciona porque el temporizador de la ventana sigue vivo debajo del editor (su bucle de mensajes le despacha los tics): esos tics solo recogen y guardan, nunca abren un segundo editor encima.

| Se para cuando... | Igual que en consola |
|---|---|
| Hay **varias pistas de vídeo** | elige cuál usar |
| Vídeo **anamórfico** y se recodifica | revisa el escalado |
| **Ninguna** pista de audio en el idioma preferido | elige una |
| **Varias** pistas de audio en el idioma preferido | cuáles conservar y cuál es la predeterminada |
| Hay subtítulos pero **ninguno** del idioma preferido | cuáles conservar |
| Recorte **desproporcionado** (> `border.autoMaxCropPct`), o `detectBorder = true` | confirma el recorte propuesto |

4. Al terminar, resumen: cuántos preparados (y cuántos necesitaron revisión), omitidos y con error. Los jobs ya están escritos y la cola los ve *en cola*.

La lista lleva una columna **`Bordes / tamano`** para ver de un vistazo en qué archivos ha entrado el recorte, sin abrir ningún job:

| Celda | Significa |
|---|---|
| `[x] 1920x960` | Se han detectado barras: se recortan y el vídeo queda con ese tamaño (ya con el escalado aplicado). |
| `[ ] sin barras` | Se buscaron (el perfil detecta bordes) y no había. |
| `1280x720` | No hay recorte, pero el escalado sí cambia el tamaño. |
| *(vacío)* | Ni se buscó ni cambia nada (por ejemplo, con el vídeo en `copy`). |

Si un archivo se revisa a mano, la celda se rellena con lo que **se guardó de verdad**, no con lo que proponía el borrador (en el editor se puede quitar el recorte o poner otro).

La regla del prefijo `_` (forzar detección de bordes) se respeta igual que en consola.

### Editar un job suelto

Botón **`Editar`** (o doble clic en la fila, o menú contextual): abre el editor de **ese** archivo, para verlo o retocarlo. Sin nada seleccionado coge el primer archivo sin preparar.

**Varios seguidos: `Guardar y siguiente ▸`** (o `Ctrl+Intro`). Abierto desde la cola, el editor tiene ese botón además de *Guardar job*: guarda y abre el editor del **siguiente** archivo editable **por debajo** en la lista, en el orden en que se ve. Editables son *sin preparar*, *en cola* y *sin worker*, los mismos que deja `Editar` (`Test-CvQueueRowEditable`). Se saltan los que se codifican, los hechos y los que quedaron a medias, y no se vuelve a empezar por arriba (`Get-CvQueueNextEditable`, en `GuiConvert.psm1`). Entre uno y otro se refresca la cola y se **marca** la fila que se abre. En el último sale apagado; *Cancelar* o cerrar corta la cadena. El editor no sabe nada de la cola: recibe el nombre del siguiente (`Show-CvJobWindow -ShowNext -NextName`) y dice si se pidió seguir (`-Result`). En *Preparar pendientes* no se pasa, porque allí los que necesitan revisión ya se abren uno detrás de otro.

**Atajos del editor** (`Get-CvJobShortcuts`, catálogo como el de la cola, y resueltos con la misma `Find-CvQueueShortcut -Items`): `Ctrl+S` *Guardar job*, `Ctrl+Intro` *Guardar y siguiente*, `Esc` *Cancelar*. Como en la cola, la ventana los engancha con `KeyPreview` y **pulsa el botón**, así que apagado = no pasa nada, y la ayuda emergente de cada botón añade su tecla desde el catálogo. `Intro` solo no es atajo (confirma los campos de idioma/Sync y la celda). `Esc` va marcado **`Yield`**: se **cede** si la tecla es de otro, es decir, si hay una celda en edición (`cvCellEditor`), donde la deshace, o un desplegable abierto, que lo cierra. No se usa la `CancelButton` de WinForms justo por eso: con ella, un `Esc` dentro de una celda cerraba el editor y se perdía lo hecho.

Si el archivo **aún no tiene job**, lo primero que hace es **preguntar el perfil**, igual que la consola antes de preparar: el perfil decide si se recodifica, con qué encoder y a qué tamaño, así que no se elige por su cuenta (cancelar ahí = no se abre nada). Si el job ya existe, manda el perfil que tiene **congelado** — y se puede cambiar en el desplegable.

Ese perfil congelado **no tiene por qué estar en el catálogo**: *Auto* se guarda ya **resuelto** al mejor encoder de este equipo (p. ej. `av1/M10/CRF30`), y un perfil de `config.json` puede haberse editado después. Cuando pasa, el desplegable añade su propia entrada al principio, *(el de este job) …*, y la deja seleccionada: así se ve lo que el job tiene de verdad.

| Zona | Qué se elige |
|---|---|
| Perfil | Todos los de serie, los propios de `config.json` y **Auto** (el mejor encoder de este equipo), con la misma etiqueta que el menú de consola. Con **`Ajustar...`** se cambia *un* valor del perfil para **este** job (ver abajo), y desde ahí se puede **guardar con un nombre** como perfil propio ([ref-perfiles.md](ref-perfiles.md)). |
| Vídeo | Pista (si hay varias), **copiar sin recodificar**, recorte, escalado y *Animación*. Con *copy* los campos que no aplican se desactivan. Si el perfil **detecta bordes** (`AUTO-BORDE` o siempre) o el nombre empieza por `_`, el recorte se **detecta al abrir**, igual que haría la consola, y el pie cuenta qué se decidió; *Detectar bordes* fuerza un escaneo completo, *Ver recorte* lo enseña con ffplay y *Ver original* reproduce el archivo sin recortar (la otra mitad de la comprobación). Los tres números de la fila *Escaneo* —desde qué segundo, segundos por muestra y cuántas muestras— salen de `encode.video.border.*` y se pueden cambiar **para este archivo** antes de pulsar *Detectar bordes*, sin tocar la configuración; se normalizan a lo que se va a escanear de verdad (la muestra tiene el suelo de `Get-CvCropSampleWindow`, 5 s). Cambiar de perfil vuelve a aplicar **su** regla de bordes, reusando el escaneo ya hecho (no se lee el vídeo dos veces). Un job que **ya existe** conserva su recorte congelado: eso se decidió al prepararlo. |
| Audio | Una fila por pista con idioma, canales, códec: se **marcan** las que se conservan, se fija **cuál es la predeterminada**, y se puede corregir el **idioma** (útil si viene mal etiquetado) y el **retardo de sincronía**. *Escuchar original* la reproduce con ffplay tal cual y *Con el retardo* con el mismo filtro `adelay` que aplicará el worker —empezando pasado el retardo (`Get-CvSyncPreviewAt`), no en el segundo 0, donde solo habría silencio—, para dar por bueno un desfase sin convertir nada. *Detectar sincronía* vuelve a **medir** las pistas **marcadas** (`Set-CvJobDraftAudioSync -Force`, el mismo análisis que el autodescubrimiento) y pisa su retardo: al marcar otra pista, esa no se había medido nunca. Los dos campos de la barra (idioma y `Sync`) se confirman con **Intro** además de al salir del campo, y escriben en la fila que se estaba editando aunque la marca se haya movido; sin fila marcada se apagan. |
| Subtítulos | Una fila por pista con idioma, códec (y qué se hará con él: copiar / a `.srt` / rescatar), número de cues y si está **vacío**; se marcan los que se conservan y cuáles son **forzado** / **predeterminado**. Las pistas **vacías** (0 cues) se enseñan pero **no vienen marcadas** (`encode.subtitles.dropEmpty`): mapearlas deja la barra de progreso clavada en 0% — si marcas una, se avisa. Con una pista de **texto**, *Ver texto* abre su contenido. Con una de **imagen** (PGS, VobSub) no hay texto que enseñar —son mapas de bits—, así que el botón pasa a ser ***Extraer y abrir***: saca la pista a su formato (`.sup` / `.idx`+`.sub`) y la abre con el **programa asociado** de Windows, que es quien sabe leerla (SubtitleEdit y compañía, que además hacen OCR). Y *Reproducir con este* abre el vídeo con ese subtítulo encima (ffplay), que es como se distingue un normal de un SDH o de unos forzados. |

Viene relleno con lo que se elegiría solo, usando las mismas funciones de decisión que la consola (`Select-AudioStream`, `Split-CvSubtitlesByRole`, `Get-CvResize`): `lib\JobCore.psm1` devuelve el **borrador** y la ventana solo deja retocarlo. El pie avisa en verde/naranja/rojo de lo que falta (por ejemplo, exactamente **una** pista de audio predeterminada, o un recorte mal escrito) y *Guardar job* está desactivado mientras haya un error. Lo guardado es un `.job.json` **idéntico** al de la consola ([ref-jobs.md](ref-jobs.md)).

No se puede editar el job de un archivo que se está codificando: el worker ya trabaja con la copia que leyó.

El pie del recorrido: el botón es *Cancelar* mientras trabaja (la bandera la mira **entre** archivos, no corta el que está analizando) y pasa a *Cerrar* al acabar, momento en el que el resumen se pinta con su rol de color —verde si todo bien, naranja si hubo error o se canceló—, el título añade *terminado* y el botón queda como `AcceptButton`. La casilla *Cerrar al terminar* (**`gui.prepareAutoClose`**, y **`gui.prepareAutoCloseMs`** lo que se ve el resumen antes de cerrar) se guarda en el config al marcarla. Qué texto, qué color y si se cierra sola lo decide una función pura, `Get-CvPrepareEndState`: **solo se cierra si todo se ha preparado en automático y bien**; con algún archivo **revisado a mano** u **omitido**, un **error** o si se **cancela**, se queda abierta, y con la casilla marcada lo **dice** detrás del resumen, en naranja (`Reason`: *No se cierra sola: 1 con revisión, 2 omitido(s)…*).

### Editar varios jobs a la vez

Cuarenta capítulos y quieres que **todos** copien el vídeo en vez de recodificarlo: abrirlos de uno en uno no es plan. Marca las filas (`Ctrl`/`Mayús`, o `Ctrl+A` para todas) y el botón pasa a **`Editar los N jobs`**; también está en el botón derecho, *Editar los N jobs elegidos a la vez…*.

Se cambia **solo lo que marques**. Todo lo demás se queda **como está en cada job**: su pista de audio, su idioma, su retardo, sus subtítulos, su recorte, su pista de vídeo, su HDR y las líneas ya contadas. Por eso solo se ofrecen los ajustes que **no dependen** de lo que lleve dentro cada archivo (`Get-CvJobBulkFields`):

| Ajuste | Qué hace |
|---|---|
| **Perfil** | Cambia el perfil entero (encoder, calidad, audio) y, con él, si se recodifica vídeo y audio — igual que al preparar, porque un perfil `copy` con el vídeo marcado para recodificar dejaría el job incoherente (el worker mira `video.skip`). *Auto* se resuelve **una vez** para todo el lote. |
| **Vídeo** / **Audio** | Copiar (sin recodificar) o recodificar. No cambia **qué** pistas de audio se conservan en cada archivo, solo si se recodifican. Marcarlo manda sobre lo que implique el perfil. |
| **Animación** | El *tune* del encoder para dibujos. |
| **Escalado** | Se escribe igual en todos, así que conviene `-2` de alto (`1280:-2`) si no todos tienen la misma proporción. Vacío = sin escalar. |
| **Recorte** | Los bordes son de cada archivo: en bloque lo normal es dejarlo **vacío** para quitárselo a todos. |

Reglas de la lista: entran las filas que **tengan job** y que **nadie esté codificando** (las mismas que se pueden quitar de la cola); con **una sola** no es una acción en bloque y se abre el editor de siempre. No se analiza ningún archivo —se lee el `.job.json`, se le cambia lo marcado y se vuelve a escribir—, así que es instantáneo aunque sean cuarenta; si uno falla, se cuenta y los demás siguen. Lo aplicado se apunta en el log (`[BLOQUE]`).

### Ver qué está haciendo (o qué hizo) un archivo

**Doble clic** en una fila —o *Ver el proceso (log)* en el botón derecho— abre una ventana con el log:

- **Codificándose**: el log **en vivo** de su worker, refrescado cada segundo (`Show-CvWorkerLogWindow`). Sale del transcript (`logs\Convert_<fecha>_<PID>.log`, cuya ruta publica el propio worker en su estado), así que **depende de `behavior.log`**, va unos segundos por detrás y **no** trae la barra de progreso: esa línea se escribe con `[Console]::Write` para no inundar el log, y el `%` en vivo está en la fila de la cola.
- **Ya terminado o a medias**: se busca en los logs (de más nuevo a más viejo, leyendo solo la cola de cada uno) el **tramo de ese archivo** — de su `CODIFICANDO: <nombre>` al del siguiente (`Get-CvLogSection`, pura y con tests) — y se enseña tal cual. Con reintentos manda el último, que es como quedó la cosa.
- En las demás filas, el doble clic sigue abriendo el **editor del job**.

La ventana es **modal**, como el resto de diálogos del programa: mientras está abierta no se toca la cola (que sigue refrescándose por dentro). Se intentó sin modo —para dejarla mirando mientras se trabaja en la lista— y no salió: toda la aplicación cuelga de `ShowDialog` y una ventana sin modo encima dejaba ventanas que no se cerraban.

### Ajustar el perfil (`Ajustar...`)

Las plantillas cubren lo habitual, pero a veces hace falta cambiar **una** cosa: subir el bitrate del audio, pasar de GPU a CPU, capar el ancho, quitar la detección de bordes… Para eso está el botón **`Ajustar...`**, el equivalente en ventana de la opción **Custom** del menú de perfiles de la consola. Está en los dos sitios: en el diálogo del perfil (al preparar) y junto al desplegable del editor.

Se parte del perfil que haya y se puede tocar: encoder de vídeo, `-profile:v` y `-level:v` (que se recargan según la familia del códec), CRF / Qmin / Qmax, 2-pass NVENC, detección de bordes, escalado fijo (con *solo reducir*) y ancho máximo; y en audio: recodificar o copiar, códec, bitrate, frecuencia, canales y downmix. **Vacío = sin valor**: se usa el global de `config.json` o no se aplica esa opción.

Todas las listas salen de los **catálogos del código** (`Get-CvVideoEncoders`, `Get-CvCodecOptions`, `Get-CvNvencMultipass`, `Get-CvDetectBorderModes`, `Get-CvAudioEncoders`, `Get-CvAudioCodecs`, `Get-CvAudioChannels`, `Get-CvDownmixModes`), así que no hay una segunda lista que se desincronice. Un valor que **no** esté en su catálogo (el encoder `auto` de un perfil de `config.json`, un `-level` de otra familia) se conserva como entrada propia en vez de perderse.

El perfil resultante **no se guarda como plantilla**: se congela en *ese* job, que es donde vive lo decidido por archivo. Para plantillas propias, `config.json` → [ref-perfiles.md](ref-perfiles.md).

### Ver un subtítulo que no es texto

PGS (Blu-ray) y VobSub (DVD) no llevan texto: son **imágenes**. Sacar su texto pediría OCR, que el conversor no hace. Lo que sí se hace es **extraer la pista tal cual** y dársela a quien la entienda (`Export-CvSubtitleFile`):

| Códec | Sale a | Cómo |
|---|---|---|
| texto (subrip, ass…) | `.srt` | ffmpeg, transcodificando |
| PGS | `.sup` | ffmpeg, copiando la pista (muxer `sup`) |
| VobSub | `.idx` + `.sub` | **mkvextract** — nuestro ffmpeg no trae el muxer `vobsub` |

Si el códec no se sabe sacar, o Windows no tiene programa asociado a esa extensión, se dice en el pie (con la ruta del fichero, para abrirlo a mano). Lo mismo vale en **consola** con el comando `V N`, que antes se limitaba a avisar de que no era texto.

### Por qué la ventana se abre antes de analizar

Analizar un archivo puede tardar: contar los cues de un subtitulo **sin el tag `NUMBER_OF_FRAMES` demultiplexa el fichero entero, por pista** ([caso-rendimiento-subtitulos.md](caso-rendimiento-subtitulos.md)), y la detección de bordes son varios `ffmpeg`. Por eso la ventana **aparece primero**, con una barra en marcha y el paso en curso escrito (*"Subtítulos (contando cues; en ficheros grandes puede tardar)..."*), y el análisis va después. Al revés —analizar y luego abrir— daba la sensación de que el programa se había colgado.

## Los botones

| Botón | Qué hace |
|---|---|
| **Iniciar** | Comprueba que se puede trabajar desatendido (`Test-CvConvertReady`) y abre N workers, sin pasar de los archivos que hay en cola. Si hay filas **en cola marcadas**, codifica **solo esas** — el botón lo dice: *Iniciar (3 elegidos)*. **Completa hasta el máximo, nunca abre un grupo entero encima**: con workers en marcha abre solo los que falten hasta *Workers en paralelo* (`Get-CvQueueStartCount`), así que subir ese número y pulsar *Iniciar* añade los que falten; con el máximo ya en marcha se apaga (el tooltip dice por qué). Tras **Parar** vuelve a encenderse al momento: pulsarlo **anula la parada** —los workers que siguen codificando continúan con la cola en vez de salir al acabar su archivo— y abre los que falten hasta el máximo, que pueden ser ninguno. Mientras nacen los recién abiertos sigue apagado (`gui.queueStartGraceSec`). *Codificar solo estos* del menú contextual sigue el mismo tope. |
| **Parar al acabar** | Parada **ordenada**: deja una bandera (`Proceso\stop.flag`) que los workers miran **entre archivos**; cada uno termina el que tenga y no coge más. Es la forma buena de parar: no deja temporales a medias. |
| **Cancelar todo** | Corta en seco los workers y su `ffmpeg` (primero los hijos, para no dejar el `ffmpeg` huérfano comiendo CPU). Pide confirmación: se pierde lo que llevara el archivo en curso y quedan temporales y un bloqueo caducado (se limpian desde setup, ver [ref-setup.md](ref-setup.md)). |
| **Preparar pendientes (N)** | El flujo normal: pregunta el perfil una vez y recorre los archivos sin preparar (arriba). Lleva el número de pendientes. |
| **Editar** | Abre el editor del archivo seleccionado o, si no hay ninguno, del primero sin preparar. |
| **Parar este** | Lo mismo que *Parar la conversión de este archivo* del botón derecho: mata **su** worker (y su `ffmpeg`), no los demás; el archivo vuelve a la cola. Solo se enciende con una fila que se está codificando. |
| **Quitar de la cola** | Lo mismo que la opción del botón derecho: borra el job de los marcados que no esté codificando nadie. |
| **Actualizar** | Refresca ya (la ventana se refresca sola cada segundo). |
| **Ver las consolas de los workers** | Marcado, los workers abren su ventana; desmarcado (por defecto) van ocultos y se siguen por el panel de log. |

Los botones son una **barra de herramientas**: planos, con icono y tooltip, y separados por una línea en grupos según **a qué afectan** — **toda la cola** (*Iniciar*, *Parar al acabar*, *Cancelar todo*), **el archivo marcado** (*Editar*, *Parar este*, *Quitar de la cola*, sin rótulo: la fila marcada ya se ve en la lista; antes parar o quitar uno solo estaba en el botón derecho y no se encontraba), **preparación** (*Preparar pendientes*), y **carpetas y vista**, solo con icono para que la barra quepa: *Original* y *Convertido* (las abre en el explorador, tal como estén configuradas en `paths`), *Actualizar* y ***Tema***, que cambia entre claro y oscuro en caliente y lo **guarda** en `gui.theme`; el resto de ventanas lo cogen al abrirse), y **setup**, también solo con icono: ***Configuración*** y ***Herramientas*** abren `setup-gui.ps1 -Open config|tools` en su propio proceso (`Start-CvSetupGui`, orden en `Get-CvSetupGuiArgs`), ya en esa sección y sobre el mismo config; la cola no se bloquea. Los iconos son los de **Segoe MDL2 Assets**, la fuente de iconos que trae Windows 10/11: los mismos símbolos que usa el sistema, nítidos a cualquier DPI y sin ficheros que instalar (`New-CvGuiIcon`; los códigos de glifo, en `Get-CvGuiIconGlyphs`). En un Windows sin esa fuente se cae a unos iconos dibujados con GDI+.

Los **ajustes de la sesión** no están en la barra: viven en la pestaña **`Sesión`** de abajo, junto al resumen y el log — *workers en paralelo* (arranca con `behavior.workers`) y *ver las consolas de los workers*. No son acciones, y en la barra se salían de la ventana en pantallas normales.

Para codificar **solo unos cuantos**, márcalos en la lista (Ctrl+clic) y pulsa *Iniciar* — o botón derecho → *Codificar solo estos*: a los workers se les pasa `-Only` con esos nombres y no tocan el resto. Con varios workers, todos llevan la misma lista y se la reparten por el lock de siempre.

> **Cómo le llega la lista al worker.** Los nombres elegidos viajan en la línea de comandos (`Convert.ps1 -WorkerOnly -Unattended -Only "A|B|C"`), separados por **`|`**: `powershell -File` no interpreta los argumentos —cada uno llega como cadena literal—, así que una lista de verdad no cabe ahí, y la coma no vale de separador porque es legal en un nombre de archivo. `|` no lo es. El worker los desdobla con `Expand-CvOnlyList`. Si la selección es tan grande que no cabe en la orden (el límite de Windows son 32767 caracteres), la ventana lo dice antes de abrir nada.

> Al pulsar *Iniciar* con una parte de la cola marcada, **se pregunta** qué codificar (*solo los marcados* / *toda la cola* / *no arrancar*). Es a propósito: marcar una fila es también como se lee su **resumen**, así que la selección no siempre significa "quiero solo esto". Desde el menú contextual no pregunta: ahí la elección ya es explícita.

Entre la cola y la zona de abajo hay un **divisor arrastrable**, con su **agarre** pintado (la línea con tres puntos) para que se vea que se puede mover: se reparte el alto como se quiera (un resumen largo pide sitio; mirar la cola entera, también). De serie la zona de abajo se lleva algo menos de la mitad (`gui.queueSplitPercent`).

### Cuándo se relee el disco

La lista de archivos **no se relee sola**: para eso está *Actualizar*. Las carpetas (`Original\`, `Proceso\`, `Convertido\`) se leen enteras solo cuando hay algo que mirar:

| Cuándo | Qué se lee |
| --- | --- |
| Al abrir la ventana, y con *Actualizar* | Las tres carpetas (refresco completo). |
| Al volver a la ventana desde otra cosa | Ídem — así aparece lo que hayas dejado en `Original\` (`gui.queueRefreshOnActivate`). |
| Después de cada acción de la ventana | Preparar, iniciar, parar, limpiar, borrar un job… cada una refresca al terminar. |
| Mientras hay workers, cada segundo (`gui.queueRefreshMs`) | **Solo** `Proceso\*.worker.json`, que es lo único que se mueve: paso, %, ETA y velocidad. Las carpetas no se tocan. |
| Cuando un worker coge otro archivo, termina, arranca o se muere | Refresco completo: eso sí cambia la lista. Lo detecta la **huella** de los workers (`Get-CvWorkerSignature`: pid + archivo + estado), no el porcentaje. |
| Al abrir workers, mientras **nacen** | Solo `Proceso\*.worker.json`, al mismo ritmo, hasta que el primero publique su estado (o se agote `gui.queueStartGraceSec`, 20 s). Entre pulsar *Iniciar* y que un worker aparezca pasan unos segundos, y en ese hueco no hay nadie vivo pero sí hay algo que esperar. |
| Sin nada en marcha | Nada: el temporizador se **para**. Con `gui.queueIdleRefreshMs` distinto de 0 se puede pedir un latido cada tantos ms. |

Medido con la ventana abierta y un worker publicando progreso: **0** relecturas de carpetas en 5 s codificando, **1** cuando el worker termina (la fila pasa a *Hecho*), **0** en 6 s con la cola parada y **1** al pulsar *Actualizar*. Antes eran tres listados de carpeta por segundo — justo mientras el disco está ocupado convirtiendo, y peor aún si `Original\` está en red.

Los **botones** no esperan a nada de esto: el texto de *Iniciar* (`Iniciar (N elegidos)`), el de *Preparar pendientes*, y qué está disponible y qué no, se recalculan al marcar filas, con lo ya leído y sin tocar el disco.

**Si recodificar no compensa, se queda el vídeo original.** En *Sesión* hay una casilla: *«Si el vídeo recodificado engorda, quedarse con el original»*. Marcada, al terminar de codificar el vídeo se compara con la pista del original y, si ha salido **más grande**, se tira lo codificado y se multiplexa el vídeo original — el audio y los subtítulos ya hechos se conservan, no se repite nada. Solo pasa cuando la imagen no se toca (sin recorte, escalado, tone-mapping ni cambio de fps). Lo que se marca aquí es el valor **de partida** y se guarda en la configuración (`encode.video.keepOriginalIfBigger`); cada archivo lo lleva congelado en su job, así que se puede cambiar por archivo en su editor o en varios a la vez. Cuando ocurre, la fila lo dice en la columna *Progreso*: **`[video ORIGINAL]`**, junto al tamaño. Se sabe porque la salida queda marcada (`CV_VIDEO=original`) y la cola lo lee con el mismo `ffprobe` que ya usa para deducir los bordes — así que aparece igual que ellos: con la cola parada y cacheado. Funciona por los dos caminos: por etapas se decide **antes** de multiplexar (se tira el temporal de vídeo y se une el original, que es lo que ya hace el perfil `copy`), y en la beta de una pasada se compara el fichero ya hecho y se le **cambia la pista de vídeo** con un remux.

**La lista sigue al archivo que se está codificando.** Con la cola larga, la fila en curso se va por debajo de la zona visible y deja de verse justo lo único que se mueve. La lista se desplaza sola para dejarla a la vista, pero **solo cuando hay un motivo nuevo**, y nunca mientras la estás usando:

- Se mueve cuando se pone a codificar **otro archivo** (o el primero, al abrir). Con varios workers intenta enseñar el bloque entero de filas en curso; si no cabe, manda la primera.
- **No** se mueve si la fila en curso se sale de la vista por cualquier otro motivo (cambias el tamaño de la ventana, aparecen archivos nuevos por encima): mover la lista por su cuenta mientras la miras es peor que no seguir a nadie.
- **No** se mueve mientras tienes el ratón apretado ni durante unos segundos después de tocarla (`gui.queueFollowHoldSec`, 3 s). Esto es lo que evita el efecto raro de que un *Ctrl/Mayús+clic* acabe seleccionando lo que no era porque la lista ha dado un salto en medio: el resumen de la fila marcada llama a `DoEvents` mientras lee el archivo, y ahí es donde entraba el temporizador.
- Si el que ha movido el scroll eres **tú** y has dejado la fila en curso fuera de la vista, se suelta y no da tirones mientras miras otra parte; vuelve a engancharse en cuanto la tienes otra vez delante.

Se apaga del todo con `gui.queueFollowWorker = false`.

**Un listado vacío no vacía la lista sin más.** Si `Get-CvFiles` devuelve `@()` teniendo filas a la vista, casi siempre es un tropiezo del disco y no una carpeta vacía (esa función se traga los errores), así que la ventana vuelve a mirar la carpeta a lo bruto y **solo conserva** las filas si sigue habiendo vídeos: se cuentan con los **mismos filtros** que el listado (`Get-CvQueueRealCount`), no «cuántos ficheros hay» — contando cualquier cosa, un `.srt` al lado bastaba para que la última fila no se borrara nunca. La decisión es pura (`Test-CvQueueKeepRows`) y se ve en el log (`COLA`) cuando ocurre.

**Atajos de teclado** (`Get-CvQueueShortcuts`, catálogo): `F5` actualizar, `F2` / `Intro` editar el job, `F6` preparar pendientes, `F9` iniciar, `Esc` parar, `Ctrl+A` marcar todas, `Ctrl+1/2/3` las pestañas, `Ctrl+O` / `Ctrl+D` las carpetas y `Ctrl+T` el tema. La ventana los engancha con `KeyPreview` y **pulsa el botón**, así que un atajo no puede hacer lo que el botón no deja (apagado = no pasa nada) y no hay una segunda copia de la lógica. Tres detalles que costaron: `Esc` **pregunta antes** (es la tecla refleja para cerrar cualquier cosa y aquí pararía la cola); `Ctrl+A` e `Intro` solo valen **con el foco en la lista**, porque dentro de un campo de texto significan otra cosa; y ese "¿tiene el foco la lista?" se le pregunta al control (`$lv.Focused`), no al formulario — `Form.ActiveControl` devuelve el contenedor de arriba (el divisor), no el control que de verdad lo tiene. Cada botón anuncia su tecla en la ayuda emergente.

**La ventana puede vivir en el área de notificación** (`gui.minimizeToTray`, apagado; también en la pestaña *Sesión*). Al minimizarla se esconde y deja su icono junto al reloj, con menú (*Abrir* / *Cerrar*) y doble clic para volver — y vuelve **delante**, con el mismo `Set-CvGuiForeground`. El rótulo del icono es el resumen del pie (cuántos hay, cuántos se están codificando), recortado a los 63 caracteres que admite `NotifyIcon.Text`. Dos detalles que **no** son opcionales: el `NotifyIcon` se hace `Dispose` al cerrar (si no, queda el icono fantasma hasta que pasas el ratón por encima), y la ventana se abre con **`Application.Run`** y no con `ShowDialog` — sobre un diálogo modal, `Hide()` (o tocar `ShowInTaskbar`) **termina su bucle**, así que minimizarla cerraba el programa: medido, y por eso está escrito aquí.

**Escondida, el icono se mueve mientras codifica** (`gui.trayAnimation`, de serie `progress`). Con la ventana junto al reloj lo único que se ve es su icono, así que con algún worker vivo deja de estar quieto: `progress` llena el anillo con el **avance de la tanda** y le hace parpadear la punta (el % tarda minutos en cambiar y sin el parpadeo parecería parado), `spin` gira la flecha de 45 en 45 grados, `dot` enciende y apaga un punto verde en la esquina y `off` lo deja quieto. Un fotograma cada `gui.trayAnimMs` (500 ms). Los fotogramas son el **mismo dibujo** del icono (`New-CvGuiAppBitmap` con `-Progress` / `-Spin` / `-Dot` / `-Pulse`), se montan una vez por dibujo y se guardan (`Get-CvGuiTrayFrameIcon`): la animación pasa una y otra vez por los mismos pocos. Qué pintar en cada fotograma es una función pura (`Get-CvTrayAnimFrame`) y cuándo moverse también (`Test-CvTrayAnimate`: escondida, con workers y con animación elegida); con la ventana a la vista o sin nada en marcha, el temporizador se para y vuelve el icono de siempre.

**A la vista, el avance va en el botón de la barra de tareas** (`gui.taskbarProgress`, activado): la barra verde que pone Windows al copiar ficheros; **amarilla** mientras se está parando, y la que va y viene mientras arrancan los workers y todavía no hay avance que dar (`Get-CvTaskbarProgressPlan`, pura). Es la interfaz COM `ITaskbarList3`, declarada en C# una vez por sesión (`Set-CvGuiTaskbarProgress`). Un detalle medido: al esconder la ventana y volver a enseñarla, el botón es **nuevo** y ha perdido la barra, así que la ventana la vuelve a poner al cambiar de visibilidad.

El icono y la barra miden lo mismo: la **tanda** (`Update-CvQueueBatch` + `Get-CvQueueProgress`), no la carpeta entera. La tanda son los archivos de este *Iniciar* —los elegidos, o lo que había en cola— más cualquiera que se ponga a codificar después (un worker de otra consola); cada uno hecho cuenta 100, uno en curso lo que diga su worker, y uno esperando 0. Sin workers se vacía y la siguiente empieza de cero; los convertidos de antes no cuentan, o una carpeta con 50 hechos y 2 por hacer marcaría un 96 % nada más empezar.

**Una sola cola por instalación** (`gui.singleInstance`, activado). Volver a lanzar `Convert-gui.cmd` con una ya abierta —aunque esté escondida junto al reloj— la trae al frente en vez de abrir otra: dos colas sobre las mismas carpetas funcionaban (el estado sale del disco), pero cada una tenía su máximo de workers y las dos podían abrir más, así que entre ambas se pasaba del límite, y *Parar* en una paraba los de la otra.

```mermaid
sequenceDiagram
    participant B as Convert-gui (segundo arranque)
    participant W as Windows (mutex + evento con nombre)
    participant A as Cola ya abierta
    A->>W: crea el mutex y el evento (Request-CvQueueInstance)
    B->>W: intenta crear el mutex: ya existe
    B->>W: AllowSetForegroundWindow + levanta el evento
    B-->>B: se cierra (sin preguntar config ni abrir nada)
    loop cada gui.singleInstancePollMs
        A->>W: ¿evento levantado? (WaitOne(0))
    end
    A->>A: sale del área de notificación / al frente
```

Los nombres salen de la carpeta del **programa**, normalizada y en minúsculas (`Get-CvQueueInstanceNames`: dos copias del programa en carpetas distintas son dos colas; la misma escrita de otra forma es la misma), en el espacio `Local\` (por sesión de Windows). Se mira **antes** de preguntar la config —con Mayús pulsada o con `Convert-gui-Config.cmd`, si ya hay cola abierta lo que toca es traerla—, así que `singleInstance` sale de `Get-CvStartupPrefs`. Dos detalles: el segundo arranque llama a `AllowSetForegroundWindow` antes de avisar, porque el que tiene el primer plano es **él** (lo acaba de lanzar quien sea) y sin ese permiso Windows no dejaría que la cola se pusiera delante; y un proceso que muere suelta su mutex solo, así que una cola que se cerró mal no bloquea la siguiente. Medido con la cola real escondida en la bandeja y un segundo proceso: el segundo se va y la primera vuelve a la vista en 0,2 s. `Convert.cmd` y los workers no se ven afectados: esos sí tienen que poder ir en paralelo.

**Pantalla de arranque** (`gui.splash`, activada). Entre el doble clic y la cola pasaban 8-12 s sin **nada** a la vista —medido: ~2,5 s cargando módulos (`Gui.psm1` sola, casi uno), ~2 s de sesión y comprobaciones y ~6 s montando la ventana—, y no se sabía si el programa estaba haciendo algo. Ahora `Convert-gui.ps1` carga primero **solo lo ligero** (`Log`, `Io`, `I18n`, `Config`, `Context`, `GuiConvert` y `form\GuiSplashWindow`), lee las preferencias de arranque (idioma, cola única, pantalla), y si no sobra —ya hay cola abierta— saca la pantalla de arranque: el nombre, el paso en curso (*Cargando el programa…*, *Leyendo la configuración…*, *Comprobando las herramientas…*, *Abriendo la cola…*) y una barra que va y viene; en la barra de tareas, con el icono del programa (`icon.ico`) y su nombre, o sin botón si el icono no está (nada de icono genérico de WinForms). `setup-gui` saca la misma, con *Abriendo setup…*. Vive en **su propio hilo** (un runspace STA con su bucle de WinForms): el hilo principal está ocupado justo en lo que tarda, y una ventana suya no se movería. Los dos hilos solo comparten un hashtable sincronizado (`Set-CvSplashText`, `Stop-CvSplashWindow`). La cola la quita en cuanto tiene la lista pintada; también se quita antes de preguntar la config o de enseñar un aviso de herramientas, y se cierra sola a los `gui.splashTimeoutSec` pase lo que pase. Medido con la cola real: algo a la vista a los **2,8 s** (antes, nada hasta los ~10 s).

Dos detalles de Windows: sale **siempre encima** (`TopMost`) mientras dura, porque lanzada desde un acceso directo con *Ejecutar: Minimizada* el proceso nace sin derecho de primer plano y se quedaba **detrás** del explorador desde el que se abrió —`TopMost` es orden de apilado, no foco, y eso Windows sí lo deja—; y si nace minimizada (Windows aplica el «minimizada» del acceso directo a la **primera** ventana del proceso, que es esta), se restaura sola. Sigue el **tema** de las ventanas (`gui.theme`), decidido con la misma `Resolve-CvGuiTheme` que ellas: con el claro lleva el azul de la pastilla del icono y con el oscuro los colores de la paleta oscura, con una franja azul arriba. Como sale antes de cargar `Gui.psm1`, no puede pedirle la paleta: los colores están en `Get-CvSplashColors` y un test comprueba que los del oscuro coinciden con los de `Get-CvGuiPalette`. Por lo mismo, `Resolve-CvGuiTheme` y `Test-CvWindowsDarkMode` viven ahora en `Config.psm1`, junto al catálogo `Get-CvGuiThemes`.

Además, el **primer** refresco de la cola ya no lanza `ffprobe` (calidad, bordes): la lista sale y lo que falte lo rellena el temporizador con la ventana a la vista (~1 s menos de ventana en blanco, medido). Y el C# de la barra de tareas (`ITaskbarList3`, ~250 ms de compilar) no se paga al abrir, sino la primera vez que hay algo que enseñar.

**La ventana se pone delante al abrirse** (`gui.bringToFront`, activado). No es gratis: Windows **no deja** que un proceso que no está en primer plano se ponga delante por las buenas —`Activate()`/`BringToFront()` solo hacen parpadear el botón de la barra de tareas—, y eso es justo lo que pasa al lanzar desde un **acceso directo minimizado**. `Set-CvGuiForeground` sube una escalera y para en cuanto lo consigue: restaurar + `Activate`, engancharse a la cola de entrada del hilo que tiene el primer plano (`AttachThreadInput`) para que `SetForegroundWindow` funcione, y como último recurso `TopMost` un instante. Medido con un acceso directo minimizado de verdad: sin esto la ventana no llegaba al frente en 30 s; con esto, sale delante en cuanto termina de abrirse.

**La ventana se abre como la dejaste.** Al cerrarla se apunta su tamaño, si estaba maximizada, dónde quedó el divisor y los anchos de columna, y la siguiente vez se aplica todo. Se guarda en `<config>.gui.json` (junto al config en uso), y se puede desactivar con `gui.rememberLayout = false`; los tamaños de partida son `gui.queueWidth` / `queueHeight` / `queueSplitPercent` — ver [ref-configuracion.md](ref-configuracion.md#gui--apariencia-de-las-ventanas). Lo recordado se valida al abrir: nunca deja la ventana más pequeña que su mínimo ni más grande que la pantalla de hoy, ni el divisor fuera de los mínimos de los paneles.

Dos columnas salen del **job** (no de `ffprobe`), para ver de un vistazo qué le va a pasar a cada archivo y cuáles conviene repasar **después** de codificar, y una tercera dice su **calidad**:

| Columna | Qué muestra |
|---|---|
| **Calidad** | `1080p`, `4K`, `720p`… la del original y, **si el job la cambia**, también la de la salida: `1080p → 720p`. Recortar barras no la cambia (un 1920x800 sigue siendo 1080p), así que lo normal es ver una sola. Sin ser estricto (`Get-CvVideoQuality`, pura): un vídeo cae en el primer escalón (8K, 4K, 1440p, 1080p, 720p, 576p, 480p, 360p, 240p) al que llega por el **ancho o** por el **alto**, con un margen de `gui.queueQualityTolerance` (10 %), de modo que un 1920x1063 o un 1904x1072 siguen siendo 1080p. Por el ancho o el alto y no solo por el alto: una película panorámica sin barras mide 800 de alto y es 1080p. En los anamórficos cuenta el ancho **que se ve**. De dónde sale, de lo más fiable a lo menos: de un **hecho**, los dos tamaños que ya se miraron para *Bordes*; de un job, el tamaño del original que el job guarda desde esta versión (`video.width` / `height` / `sar`) y lo que le va a hacer (`Get-CvVideoQualityPair`, el mismo cálculo que el resumen); y si no hay ni eso (sin preparar, o un job de antes), un `ffprobe` del original —`gui.queueQualityProbe` por refresco, solo con la cola parada, cacheado en `<config>.gui.json` como los bordes—. Mientras quedan archivos por mirar, el temporizador sigue pasando aunque `queueIdleRefreshMs` sea 0 (`Get-CvQueueTickPlan -Probing`): antes, una columna así se quedaba a medias hasta pulsar *Actualizar*. |
| **Bordes** | `[x]` se han detectado barras y se recortan · `[ ]` se buscaron y no había · *(vacío)* no se buscó, o no se puede saber. En un archivo **ya convertido** no hay job (el worker lo borra al terminar), así que se **deduce**: recortar cambia la proporción y reescalar la conserva, de modo que comparando el tamaño del original con el de la salida se sabe si se quitaron barras (`Get-CvBorderFromSizes`, pura y con tests). Eso cuesta dos `ffprobe` por archivo (~300 ms medidos), y no por el tamaño del archivo —leer un mkv de 1 GB cuesta lo mismo que uno de 3 MB, 99 ms: lo que se paga es **arrancar** un ejecutable de 231 MB—, así que se analizan unos pocos por refresco —`gui.queueDoneProbe`, 2 de serie— y **solo con la cola parada**: mientras hay workers, el refresco tiene que seguir siendo barato. Lo analizado se cachea **en disco** —en `<config>.gui.json`, junto a cómo quedó la ventana—, así que solo se calcula la primera vez: al volver a abrir la cola la columna sale rellena de entrada (medido: 1.701 ms la primera vez, **116 ms** la siguiente). La huella es el tamaño y la fecha de los **dos** ficheros, de modo que si cambia alguno se vuelve a mirar; y al cerrar la ventana se tiran las entradas de archivos que ya no existen, para que la caché no acumule restos. Se puede vaciar a mano desde *setup → Mantenimiento*. |
| **Audio** | `[x] sync -0,25s` se aplica un retardo a alguna pista (**esto es lo que hay que comprobar oyendo**) · `2 pistas` se conservan varias · `5.1` hay una 5.1 de origen (se mezcla a estéreo) · *(vacío)* nada raro |

El job se lee **una vez** y se cachea por fecha+tamaño (`Get-CvJobPeek`), así que el refresco de cada segundo no reparsea nada. Ojo a una consecuencia del diseño: el worker **borra el job al terminar bien**, así que en un archivo ya *Hecho* las dos columnas quedan en blanco — la información está mientras el archivo está pendiente, en cola o codificándose.

La ventana se refresca sola: **cada segundo** mientras haya workers trabajando y **cada 3 s** cuando no hay nada en marcha. La lista va con **doble búfer** y solo se reescribe la celda que cambia, y el panel del log solo se relee si el fichero ha cambiado de tamaño o fecha — así el refresco no se nota.

### Cerrar la ventana no para nada

Cada worker es un **proceso aparte** (`Start-Process`), así que **sobrevive** a la ventana: si cierras con conversiones en marcha, siguen codificando — y como van con la consola oculta, sin nada a la vista. No queda estado roto (cada worker termina su archivo, borra su job, suelta el `.lock` y escribe su salida y su log, y al volver a abrir la cola se ven otra vez con su progreso), pero sí `ffmpeg` gastando GPU y CPU sin que se note.

Por eso, al cerrar con workers vivos se **pregunta** (`gui.confirmCloseWithWorkers`, activado de serie):

| Salida | Qué hace |
|---|---|
| *Dejarlos en segundo plano* | Cierra y los deja. Siguen codificando; al volver a abrir la cola aparecen con su progreso. |
| *Parada ordenada* | Deja `stop.flag` y cierra: terminan el archivo que tengan y no cogen más. **No se pierde nada.** |
| *Cancelar todo* | Corta los workers **y su `ffmpeg`** y cierra. Se pierde el archivo en curso y quedan temporales y un bloqueo caducado. |
| *No cerrar* | Vuelve a la cola (también si cierras el aviso con la X). |

Con `gui.confirmCloseWithWorkers = false` se cierra sin preguntar y los workers siguen vivos, que es el comportamiento de siempre.

### Resumen del archivo

La zona de abajo tiene tres pestañas: **Resumen del archivo** (la que sale al abrir), **Log** y **Sesión** (antes *Opciones*: son los ajustes de esta sesión, no la configuración). Al marcar una fila, el resumen dice **qué se le va a hacer exactamente**:

```
ARCHIVO : Serie_1x02   dura 0:42:10
PERFIL  : A: 192K, V: h265[NV]/M10/L5/Q(1-23)/AUTO-BORDE/RESIZE<=1920w
VIDEO   : 1 pista(s) en el archivo, se recodifica
  *[x] [0] 1920x1080  h264  High  8 bits  23.976 fps  4521 kbps
       recorte  1920x800   quita 140px arriba y abajo (barras horizontales)
       escalado 1280:-2    -> 1280x534
       QUEDA    1280x534 (2.4:1)  h265 (GPU)  10 bits  23.976 fps
AUDIO   : 3 pista(s) en el archivo, se conservan 2 (se recodifican)
  *[x] [1] spa   2ch  eac3  640 kbps  48 kHz  stereo  'Castellano'
       QUEDA    aac  2ch  192 kbps  48 kHz
   [x] [2] eng   6ch  eac3  640 kbps  48 kHz  5.1  'English'  sync 0,25s
       QUEDA    aac  2ch  192 kbps  48 kHz  downmix desde 6ch  voz reforzada
   [ ] [3] fra   2ch  eac3  640 kbps  48 kHz  stereo  'Francais'
SUBS    : 4 pista(s) en el archivo, se conservan 2
   [x] [4] spa   subrip  842 lineas  completo  'Castellano'
  *[x] [5] spa   subrip  37 lineas  forzado  'Castellano (Forzados)'
   [ ] [6] eng   subrip  790 lineas  'English'
   [ ] [7] fra   subrip  41 lineas  forzado en origen  'Francais (Forces)'
```

Debajo de la pista que se va a **codificar** sale la **cadena de transformación**, y solo las líneas que tienen algo que contar:

| Línea | Qué dice |
|---|---|
| `recorte` | El tamaño que queda tras cortar y, en **píxeles y por lados**, qué se va (`quita 140px arriba y abajo`). El `W:H:X:Y` del filtro no dice ni cuánto se quita por cada lado ni con qué te quedas. |
| `escalado` | El valor de `scale=` tal cual (es lo que va a ffmpeg) y a qué tamaño lleva — o `no cambia el tamano`, que también hay que saberlo. |
| `QUEDA` | El resultado: tamaño final con su **proporción** (`2.4:1` es lo que de verdad dice si las barras se fueron bien), encoder, profundidad de bits y **fps de salida** (que puede no ser el del origen: `encode.video.forceFps`). |

Y bajo cada pista de audio **que se conserva**, su `QUEDA`: códec, canales, bitrate y frecuencia de salida, más el **downmix** si lo hay. Los canales salen de `Resolve-CvAudioTrackPlan`, la misma decisión que toma el codificador, no de una cuenta aparte.

**Las tres secciones se leen igual**: una cabecera que dice qué se hace y, debajo, **todas** las pistas del archivo con el mismo prefijo de tres marcas:

| Marca | Significado |
|---|---|
| `[x]` / `[ ]` | La pista **se conserva** / se descarta. |
| `*` delante | Es la **predeterminada** (la que reproducirá el reproductor). En vídeo, la pista que se codifica. |
| `[N]` | Índice de la pista en el archivo (el que usa ffmpeg). |

De cada pista de **vídeo**: resolución, códec y perfil, profundidad de bits, fps, bitrate, y si es **anamórfico** o **HDR**. De cada pista de **audio**, su calidad: canales, códec, bitrate, frecuencia y disposición. De cada **subtítulo**: códec, número de **líneas** y su papel (forzado / completo). En las que se conservan se enseña lo que se va a **escribir** (si se reetiqueta el idioma, si va a `.srt`, el retardo de sincronía); en las descartadas, cómo vienen en el origen.

La **duración** va en la cabecera. La ruta de salida no se repite: ya se sabe dónde va (`Convertido\<nombre>_fix.mkv`).

No es una suposición: sale del **job**, que es justo lo que el worker va a ejecutar (`Get-CvJobSummaryLines`), así que la parte de "qué se hace" es instantánea — solo lee el `.job.json`. La lista **completa** de pistas y los canales piden un `ffprobe`: solo se hace **cuando la pestaña está a la vista** y se guarda por archivo para no repetirlo. Sin `ffprobe` disponible se enseñan solo las elegidas, y se dice.

Con el **botón derecho sobre el resumen**: *Contar las lineas de los subtitulos* y *Copiar el resumen*. Va en menú y no en un botón porque el texto es largo y un botón con texto largo acaba **cortado** según la fuente y el DPI del equipo; la línea gris de debajo lo anuncia, que si no un menú contextual no lo encuentra nadie.

El **número de líneas** de un subtítulo tiene truco: si el MKV trae el tag `NUMBER_OF_FRAMES` (los de mkvmerge sí) es instantáneo, pero si no, la única forma de saberlo es **demultiplexar el fichero entero, por cada pista** — varios segundos cada una ([caso-rendimiento-subtitulos.md](caso-rendimiento-subtitulos.md)). Así que:

- Si el job se preparó **desde la ventana**, el recuento ya se hizo ahí (el editor lo necesita para su tabla) y **se guarda en el job** — el de **todas** las pistas, también las descartadas (campo `subtitleCues`), para poder compararlas: sale gratis, para siempre.
- Si no, el resumen **no se lo inventa**; la opción **`Contar las lineas de los subtitulos`** (botón derecho sobre el resumen) lo calcula cuando tú quieras, y queda guardado en memoria mientras la ventana siga abierta.

Un archivo **sin preparar** lo dice, y un job incompleto (de una versión anterior, o a medio escribir) también: se muestra lo que haya en vez de fallar.

El desplegable de abajo elige **qué log** se ve (`logs\Convert_*.log`, el más reciente arriba, marcando el del worker en curso); *Seguir* mantiene la vista al final, y *Abrir fuera* lo abre con el programa asociado.

La lista es de **selección múltiple** (Ctrl+clic, Mayús+clic, Ctrl+A). El menú contextual distingue lo que es de un archivo de lo que va en bloque:

| Opción | Sobre qué actúa |
|---|---|
| *Codificar solo estos* | **todos** los marcados que estén *en cola* — lo mismo que *Iniciar* con selección |
| *Parar la conversión de este archivo (vuelve a la cola)* | **todos** los marcados que se estén *codificando*: mata **su** worker (y su `ffmpeg`), no los demás. El archivo **vuelve a la cola** (su salida a medias es un `.part`, que no cuenta): lo coge el siguiente worker libre. Para que no se convierta, después *Quitar de la cola* |
| *Ver el proceso (log)* | el **primero** marcado. Si se está codificando, abre el log **en vivo** de su worker; si ya terminó (o quedó a medias), busca en `logs\` el **tramo** donde se convirtió ese archivo |
| *Reproducir el ORIGINAL* / *Reproducir el CONVERTIDO* | el **primero** marcado: abre el archivo de entrada o el de salida para **verlo**. El de salida solo se ofrece si el fichero ya existe (también mientras se codifica — dice *(a medio hacer)* —, que es como se comprueba que va bien sin esperar al final). Lo abre lo que diga `preview.player`: por defecto el **reproductor asociado de Windows**, o el `ffplay` de `tools\`, o el de `preview.playerExe`. **No bloquea la cola**: el reproductor se abre aparte y la ventana sigue refrescándose |
| *Preparar / editar el job* | el **primero** marcado (es una ventana por archivo) |
| *Ver el job* / *Abrir la carpeta del archivo* | el **primero** marcado |
| *Liberar el bloqueo huérfano* | **todos** los marcados que tengan uno caducado |
| *Eliminar la salida a medias* | **todos** los marcados que estén *sin terminar* |
| *Quitar de la cola (borrar sus jobs)* | **todos** los marcados que tengan job y no esté codificando nadie |

Las dos últimas llevan el recuento en el texto (*"Quitar de la cola los 3 seleccionados"*) y la de borrar confirma listando los archivos. Un archivo **en curso** nunca entra: quitarle el job no pararía al worker —ya lo leyó— y solo dejaría la cola inconsistente; para eso están *Parar este*, *Parar al acabar* y *Cancelar todo*.

## Workers desatendidos (`-Unattended`)

La ventana **no codifica**: WinForms es de un solo hilo y se quedaría congelada durante horas. Cada worker es un proceso aparte, igual que `setup-gui` lanza `setup.ps1 -Task ...`:

```
bin\Convert.ps1 -WorkerOnly -Unattended [-Config <ruta>]
```

`-Unattended` implica `-WorkerOnly` y es lo que hace seguro tenerlo **sin consola a la vista**: no pregunta nada (si falta la versión de `ffmpeg` del job, aborta con el motivo en el log en vez de ofrecer el menú de descarga) y no se queda en la pausa final. Un prompt en una consola oculta sería un proceso colgado para siempre; por eso la ventana comprueba `ffmpeg` **antes** de abrir ningún worker.

También sirve para automatizar desde un `.cmd` o CI.

## Ficheros de control en `Proceso\`

Además del `.job.json`, el `.lock` y los temporales ([ref-jobs.md](ref-jobs.md)):

| Fichero | Qué es | Se limpia |
|---|---|---|
| `<pid>.worker.json` | Estado que publica un worker (archivo, paso, %, ETA). Se borra al terminar. | Con los *bloqueos*, desde setup. |
| `stop.flag` | Parada ordenada pedida desde la ventana. | La ventana la retira cuando no queda ningún worker; abrir `Convert.cmd`/`Convert.ps1` **a mano** también la retira (es un "adelante" explícito, así una bandera olvidada no deja la cola muerta sin explicación). |

## Qué no hace (todavía)

- El recorrido cubre el **caso normal**, incluida la **detección de audio adelantado**: el retardo se deja puesto y el archivo va **a revisar**, porque la consola nunca lo acepta sin hacértelo oír (con el tope `encode.audio.syncMaxAhead` para no tomar por desfase un final sin sonido). Lo que sigue estando mejor en consola es el ajuste fino **escuchando** el resultado (su preview A/B del desfase) y el rescate de subtítulos raros: para eso se abre `Convert.cmd` a mano.
- Los perfiles propios se eligen, pero se siguen editando en `config.json` ([ref-perfiles.md](ref-perfiles.md)).

## Pruebas

`test\gui-convert-tests.ps1` (batería *cola*, también desde setup) siembra una cola completa en un root temporal —vídeos, jobs, bloqueos vivos y caducados, salidas y ficheros de estado— y comprueba los datos y la ventana **abierta de verdad**, dirigida sin ratón. También cubre el **editor de jobs** sobre una fixture real (opciones, borrador automático, guardar y releer, y la ventana: marcar una pista, cambiarle el idioma, hacerla predeterminada y guardar); esos casos necesitan **ffprobe** y se saltan si no está. Sin GUI/STA los casos de ventana se saltan. Ver [ref-pruebas.md](ref-pruebas.md).

```
powershell -ExecutionPolicy Bypass -Sta -File test\gui-convert-tests.ps1
```
