# Referencia de `config.json`

Vive en **`config\config.json`**, junto a los demás `config*.json` (`config.debug.json`…). Si vienes de una versión anterior y aún lo tienes suelto en el raíz del programa, **se sigue usando ese**: no hay que mover nada para que funcione, aunque lo suyo es llevarlo a `config\`. En `config\config.json.example` hay uno **mínimo de ejemplo** con las opciones que más se tocan, listo para copiar y renombrar.

Se carga al arrancar (`Get-CvConfig`) y se **fusiona en profundidad** con los valores por defecto (`Get-CvConfigDefaults`, la fuente única): puedes tener un `config.json` parcial y se completan las claves que falten, sin romper al añadir opciones nuevas.

Por eso el `config.json` distribuido es **mínimo**: solo lleva lo que se **sobrescribe** respecto a los defaults (p. ej. la versión de ffmpeg, el idioma de audio o el tamaño de ventana). Todo lo demás —incluido el catálogo completo de `downloads` (`ffmpeg`, `aacgain`, `sevenzip`, `mkvtoolnix`) y la sección `postprocess`— sale de los defaults. Un `config.json` vacío (`{}`) también es válido.

La forma cómoda de editarlo es `setup.cmd` → **Editar configuración** (ver [ref-herramientas.md](ref-herramientas.md)), que carga el config **fusionado** (así ves y editas TODAS las opciones aunque el fichero sea mínimo) pero al guardar aplica **solo los valores que cambiaste** sobre el `config.json` actual, sin reescribir el resto: un fichero mínimo sigue mínimo (+ lo editado) y uno completo sigue completo. Para (re)generar un `config.json` **completo** con todos los valores por defecto, usa **Restablecer config.json**.

Carga (arranque) y edición (setup):

```mermaid
flowchart TD
    D["Get-CvConfigDefaults (fuente única de defaults)"] --> MERGE["Merge-CvConfig (fusión profunda)"]
    J["config.json del usuario (parcial o vacío)"] --> MERGE
    MERGE --> CFG["Config efectiva → $ctx"]

    subgraph EDIT["setup → Editar configuración"]
      E1["Edita el config FUSIONADO (se ven todas las claves)"] --> E2["Al guardar: Update-CvConfigEdits<br/>solo lo distinto del default se escribe;<br/>lo que vuelve al default se elimina + poda secciones vacías"]
      E2 --> E3["config.json sigue MÍNIMO"]
    end

    subgraph RESET["setup → Restablecer"]
      R1["Reset-CvConfig → config.json COMPLETO (todos los defaults; copia .bak)"]
    end
```

> **Opciones avanzadas.** Cada opción declara su nivel en su propia entrada del catálogo de ayuda (`Get-CvConfigHelp`), con el marcador **`[av]`** al principio del texto. El editor **en ventana** (`setup-gui.cmd`) oculta esas ramas salvo que se marque *Mostrar opciones avanzadas*; el editor de consola las muestra siempre. Cuáles son y por qué, en [ref-setup.md](ref-setup.md).

## Estructura

Esquema completo (tras la fusión con los defaults):

```json
{
  "downloads":   { "ffmpeg": {...}, "aacgain": {...}, "sevenzip": {...}, "mkvtoolnix": {...} },
  "languages":   { "audio": [...], "subtitle": [...] },
  "encode":      { "onePass": true, "outputExtension": "mkv", "extensions": ["avi","flv","mp4","mov","mkv"], "threads": 0,
                   "video": { "videoEncoder": "hevc_nvenc", "videoProfile": "main10", "videoLevel": "5.0", "fps": "23.976", "forceFps": true, "multipass": "off", "tonemapHdr": "auto", "tonemapCurve": "bt.2390", "anamorphic": "square", "qualityCheck": "off",
                              "auto": { "gpuOnly": false, "maxCodec": "", "crf": 23, "crfAv1": 30, "qmin": 1, "qmax": 23, "level": "5.0" },
                              "tuning": { "presetNvenc": "slow", "presetX26x": "slow", "presetSvtav1": "6", "presetAv1Nvenc": "p6", "rcLookahead": 32, "refs": 4, "tier": "high" },
                              "border": { "start": 120, "duration": 120, "samples": 6, "autoAcceptPct": 60, "autoAcceptMinMargin": 2, "autoSamples": 3, "autoDuration": 15, "autoMaxCropPct": 40, "minCropPct": 2, "endSkip": 180, "filmMinutes": 70, "startFilm": 300, "endSkipFilm": 600, "autoSkipFactor": 2 } },
                   "audio": { "hz": 44100, "channels": 2, "encoder": "aac_coder", "codec": "aac", "bitrate": "192k", "downmixMode": "default", "downmixCoeffs": { "center": 0.5, "front": 0.35, "surround": 0.15 }, "syncAdelay": true, "alignStart": true, "multiAudio": true, "keepTitle": false, "syncThreshold": 2.0, "syncMaxAhead": 10.0, "syncCrossCheck": true, "syncCrossPoints": 5, "syncCrossWindow": 60, "syncCrossMinCorr": 0.5, "aacCoder": "twoloop",
                              "volume": { "method": "loudnorm", "peakTarget": 0, "loudnorm": { "I": -16, "TP": -1.5, "LRA": 11 } } },
                   "subtitles": { "toSrt": ["webvtt"], "defaultLang": "", "dropEmpty": true,
                                  "textCodecs": ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text", "eia_608", "subviewer"],
                                  "imageExtensions": { "hdmv_pgs_subtitle": ".sup", "pgssub": ".sup", "dvd_subtitle": ".idx", "dvdsub": ".idx" } } } },
  "customProfile": { "videoEncoder": "hevc_nvenc", "videoProfile": "main10", "videoLevel": "5.0", "qmin": 1, "qmax": 23, "crf": 21, "multipass": "off", "audioCodec": "aac", "audioBitrate": "192k" },
  "preview":     { "start": 0, "seconds": 0, "syncSeconds": 0, "subtitleEditor": "start", "subtitleEditorExe": "", "player": "start", "playerExe": "" },
  "postprocess": { "stripTags": true, "mkvpropedit": "", "attachments": { "keep": false, "fonts": true, "covers": false, "other": false } },
  "behavior":    { "cleanTemps": true, "separateWindow": true, "lockCloseButton": true, "log": true, "workers": 2, "retries": 2, "progress": true, "promptTimeout": { "default": 0, "sync": 5, "border": 10, "animation": 10, "anamorphic": 10, "audioSync": 15, "video": -1, "audio": -1, "subtitle": -1, "subtitleLang": 15 }, "promptTimeoutStopOnType": true },
  "debug":       { "enabled": false, "pausePerCommand": true },
  "test":        { "enabled": false, "minutes": 5, "betaDownmix": false, "betaMkvmergeAvi": false },
  "console":     { "background": "DarkBlue", "foreground": "Yellow", "font": "Cascadia Code", "fontSize": 18, "windowWidth": 150, "windowHeight": 40, "sepWidth": 64, "progressBarWidth": 20, "asciiMarks": false },
  "ui":          { "language": "auto" },
  "gui":         { "theme": "system", "rememberLayout": true, "confirmCloseWithWorkers": true, "queueWidth": 1320, "queueHeight": 760, "queueSplitPercent": 52, "setupWidth": 1040, "setupHeight": 800 },
  "paths":       { "original": "", "proceso": "", "convertido": "", "logs": "" },
  "profiles":    [ { "label": "...", "videoEncoder": "...", "crf": 18, ... } ],
  "defaultProfile": "Auto",
  "gpuCache":    { "ffmpeg": "7.1.1", "gpu": "NVIDIA GeForce ...", "encoders": ["h264","hevc"] }
}
```

> **`gpuCache`** es un nodo **auto-gestionado (dato de máquina)**: lo escribe el arranque al sondear qué encoders por GPU soporta este equipo (clavado por versión de ffmpeg + modelo de GPU). **No se muestra en el editor de `setup`** y se conserva al editar; no lo edites a mano (si cambia la ffmpeg o la GPU se re-sondea solo). Detalle en [ref-perfiles.md](ref-perfiles.md) y [ref-flujo.md](ref-flujo.md).

## `downloads` — catálogo de herramientas

Una entrada por app. Ver el sistema completo en [ref-herramientas.md](ref-herramientas.md).

| Clave | Ejemplo | Significado |
|---|---|---|
| `selected` | `"8.1.2"` | Versión por defecto (la que usa PREPARAR y se congela en el job). |
| `type` | `"zip"` / `"7z"` / `"file"` | Paquete zip (se extrae), `.7z` (se extrae con `7zr`) o ejecutable directo. |
| `url` | `".../{version}/..."` | URL de descarga; `{version}` se sustituye. |
| `binPath` | `"ffmpeg-{version}-full_build/bin"` | Carpeta dentro del zip donde están los exe. |
| `files` | `["ffmpeg.exe","ffprobe.exe","ffplay.exe"]` | Ejecutables a copiar. |
| `platform` | `"x86_64"` | Plataforma del binario (`x86`/`x64`/`x86_64`, se normaliza). |
| `versionExe` / `versionArgs` / `versionRegex` | `"ffmpeg.exe"` / `["-version"]` / `"ffmpeg version (\\d+...)"` | Cómo leer la versión instalada. |
| `versions` | `{ "7.1.1": "<sha256>" }` | Versiones disponibles y su SHA256. |
| `dependsOn` | `["sevenzip"]` | (Opcional) Otras apps del catálogo que se aseguran **antes** de instalar esta. P. ej. `mkvtoolnix` necesita `sevenzip` (7zr) para extraer su `.7z`. |

## `languages`

| Clave | Ejemplo | Uso |
|---|---|---|
| `audio` | `["es"]` | Idiomas preferidos de audio. |
| `subtitle` | `["spa","es","castellano",...]` | Idiomas preferidos de subtítulos. |

Se **canonicalizan** las variantes (`Get-CvLangCanon`): `es`, `es-ES`, `es_es`, `spa`, `esp`, `castellano`, `spanish` cuentan como el mismo idioma, así que **basta un código** en la lista para reconocer cualquier variante (p. ej. `["es"]` ya reconoce una pista etiquetada `spa`). Lo mismo para `en`/`fr`/`de`/`it`/`pt`/`ja`/`zh`/`ko`/`ru`/`ca`/`gl`/`eu`. La comparación la hace `Test-CvLanguage`.

## `ui` — idioma de la interfaz

| Clave | Ejemplo | Uso |
|---|---|---|
| `language` | `"auto"` | En qué idioma te habla el programa: `auto` (el de Windows, y si no hay traducción, castellano), `es` o `en`. **No** es el idioma de las pistas —eso es [`languages`](#languages), que es otra cosa—. |

Los textos no están en el código: están en `lang\<idioma>.json`, una clave por mensaje. Lo que falte traducir sale en **castellano**, y una clave que no exista en ningún idioma se enseña tal cual (nunca un hueco en blanco), que es como se detecta.

**Añadir un idioma es soltar un `.json` en `lang\`** y nada más: la lista de idiomas no está escrita en ningún sitio, sale de los ficheros que haya, y **cada idioma dice su propio nombre** en su fichero (`"lang.name": "English"`). Si el nombre lo tuviera que dar otro fichero, cada idioma nuevo obligaría a tocar **todos** los demás para traducir cómo se llama.

**Traducidas**: las 15 ventanas y **la ayuda de cada opción de este fichero** (las 177 entradas de `Get-CvConfigHelp`), más los catálogos de valores que se ofrecen al editarlas (temas, contenedores, tone-mapping, calidad, reproductor…). Traducido también todo lo que se ve **dentro** de una ventana: los catálogos de encoders, códecs, bitrates y tamaños, el **resumen de un archivo** (el de la pestaña *Resumen*) y los motivos por los que PREPARAR se para a preguntar. Traducido **todo**: las ventanas, la ayuda de la configuración, la consola y el **log del worker** entero (vídeo, audio, multiplexado, subtítulos, herramientas). Lo único que se queda en su sitio a propósito son las marcas de nivel del log (`[ERR]`, `[AVISO]`, `[WARN]`): están para buscarlas en un fichero, no para leerlas. Ver [ref-arquitectura.md](ref-arquitectura.md).

## `encode`

| Clave | Ejemplo | Uso |
|---|---|---|
| `onePass` | `true` | **🚦 RC.** Funde audio + vídeo + multiplexado en **una sola ejecución de ffmpeg**, en vez de tres con temporales entre medias. **Activado de serie**, pero solo se aplica donde encaja: la **elegibilidad** (códec/sincronía/volumen/HDR) y el flujo están en [ref-flujo.md](ref-flujo.md) (fuente única), y lo que no encaja sigue yendo por etapas sin que haya que decidir nada. Con `false`, todo por etapas. Mientras esté en RC el log lo marca `[rc]`. |
| `outputExtension` | `"mkv"` | Extensión del contenedor de salida. |
| `extensions` | `["avi","flv","mp4","mov","mkv"]` | Extensiones de **entrada** que se procesan de `Original\` (sin punto; se tolera `.ext`/`*.ext`). Añade aquí `ts`, `webm`, `m4v`… si las necesitas. |
| `threads` | `0` | `-threads` de ffmpeg. **`0` = auto**: el encoder decide y, en la práctica, usa **todos los núcleos** de CPU. Pon un número `N` para limitarlo a N hilos. |

Las claves de vídeo van bajo **`encode.video`** y las de audio bajo **`encode.audio`** (`outputExtension`/`extensions`/`threads` quedan en la raíz de `encode`).

**`encode.video`**

| Clave | Ejemplo | Uso |
|---|---|---|
| `video.videoEncoder` | `"hevc_nvenc"` | **Codec de vídeo por defecto** (semilla del builder custom): `libx264` / `h264_nvenc` / `libx265` / `hevc_nvenc` / `libsvtav1` / `av1_nvenc` / `copy` / `auto`. Fuente única; **la hereda `customProfile.videoEncoder`**. **Ojo:** los perfiles de serie y los de `profiles[]` declaran **su propio** encoder, así que este global **no** los sustituye — solo siembra el constructor CUSTOM (opción `0`). |
| `video.videoProfile` | `"main10"` | Perfil de codec por defecto (`main`/`main10`…); la hereda `customProfile.videoProfile`. Se ignora si no aplica al codec. |
| `video.videoLevel` | `"5.0"` | Level por defecto (`4.0`/`4.1`/`5.0`…); la hereda `customProfile.videoLevel`. Mismo formato `"5.0"` que `video.auto.level` (ffmpeg trata `"5"`=`"5.0"`). |
| `video.fps` | `"23.976"` | Fps de salida cuando `forceFps` está activo (`-r`). |
| `video.forceFps` | `true` | Si `true` (por defecto), fuerza la salida a `fps` con `-r` (reajusta dup/drop los vídeos de otro fps de origen). Si `false`, **se conserva el fps de cada archivo** (no se pasa `-r`) — recomendable si tus fuentes ya vienen a distintos fps y no quieres reajustarlas. |
| `video.multipass` | `"off"` | **2-pass de NVENC** (`-multipass`), solo `hevc_nvenc`/`h264_nvenc`: `"off"` (por defecto) · `"qres"` (1ª pasada a ¼ de resolución) · `"fullres"` (a resolución completa). Más calidad a costa de más tiempo de GPU. **No** afecta a los encoders de CPU (libx264/libx265 lo ignoran). Es el valor **global**; un perfil (custom o de `config.json`) puede **sobreescribirlo** con su propio `multipass`. |
| `video.tonemapHdr` | `"auto"` | **Tone-mapping HDR→SDR.** `"auto"` (por defecto) = si el origen es HDR (BT.2020 con PQ/HLG) lo convierte a **SDR BT.709** con `libplacebo` (GPU/Vulkan) para que no se vea lavado en SDR; `"off"` = nunca (deja el color como está). El material SDR no se toca. Detalle en [explica-tonemap-hdr.md](explica-tonemap-hdr.md). |
| `video.tonemapCurve` | `"bt.2390"` | **Curva de tone-mapping** de `libplacebo` (parámetro `tonemapping=`): `bt.2390` (por defecto, recomendada) · `bt.2446a` · `spline` · `reinhard` · `mobius` · `hable` · `gamma` · `linear` · `clip`… Solo aplica cuando `tonemapHdr` actúa. |
| `video.anamorphic` | `"square"` | Tratamiento del vídeo **anamórfico** (píxeles no cuadrados, SAR ≠ 1; p. ej. un `1920x1072` con SAR `115:87` que **se ve** a ~`2538x1072`). Al detectarlo al **recodificar**, PREPARAR **pregunta** qué hacer preseleccionando este valor (ENTER/timeout lo aceptan); en modo `copy` solo **avisa**. `"square"` (por defecto) = cuadra a píxeles cuadrados fijando el **ancho** (`1920` → `1920x810`, SAR `1:1`, sin ampliar). `"squareheight"` = cuadra fijando el **alto**. `"keep"` = conserva el SAR/DAR. En `square`/`squareheight` se elimina el SAR conservando la proporción; `maxWidth`/`changeSize` siguen aplicándose. Timeout: `behavior.promptTimeout.anamorphic`. Completa: [explica-anamorfico.md](explica-anamorfico.md). |
| `video.keepOriginalIfBigger` | `false` | **Si recodificar engorda el vídeo, quedarse con la pista original.** Al terminar de codificar se compara lo que ha salido con la pista del original: si ocupa **más**, recodificar no ha compensado, así que se tira lo codificado y se multiplexa el **vídeo original** — el audio, los subtítulos y los capítulos ya están hechos y se conservan tal cual, no se repite nada. Solo se hace cuando la imagen **no se toca**: sin recorte, sin escalado, sin tone-mapping HDR→SDR y con el mismo fps de salida que el de origen (si la imagen cambia, el original ya no sirve de sustituto). Lo que se mira es si **cambia de verdad**, no si el ajuste está puesto: un escalado que deja el mismo tamaño (`ChangeSize 1920:-2` sobre un vídeo que ya es de 1920) o un recorte que abarca el fotograma entero **no** cuentan, igual que forzar un fps que ya es el del origen — si contaran, la opción no se aplicaría casi nunca. Cuando algo sí cambia, el log lo dice: *«No se mira si compensa: la imagen cambia (escalado 1280:-2)…»*. El tamaño de la pista original se saca sin leer el fichero entero (tag `NUMBER_OF_BYTES` de mkvmerge → `bit_rate` × duración → tag `BPS` → y si no hay nada, el tamaño del archivo como cota superior, que es conservador). Es el valor **de partida**: cada archivo lo lleva congelado en su job (`video.keepOriginal`) y se puede cambiar por archivo. La salida queda **marcada** (`CV_VIDEO=original`) y la cola lo enseña en su fila. Se mira **dos veces**, porque cada comparación ve lo que la otra no: (1) por etapas, la pista codificada contra la del original, antes de multiplexar —lo más fino, pero depende de que se sepa cuánto ocupa la original—; y (2) siempre, con el fichero ya hecho, **la salida contra la entrada**, que no estima nada. En la segunda (y en la beta de una pasada, donde no hay momento intermedio) el cambio se hace con un **remux** que le pone a la salida la pista de vídeo del original, copiando: no se recodifica nada. Por eso una salida puede quedar marcada como *vídeo original* y aun así ser **más pequeña** que la entrada: el vídeo es el de partida y lo que ha adelgazado es el audio. |
| `video.keepOriginalRatio` | `1.00` | Desde qué proporción se da por no compensado. `1.00` = solo si el recodificado es **más grande**; `0.95` = también si no ahorra al menos un 5%. |
| `video.copyGenPtsFormats` | `["avi"]` | *(Avanzada.)* Formatos (el `format_name` de ffprobe) cuyo vídeo **no trae el instante en que se muestra cada fotograma** (`pts`), solo el orden de decodificación. El MKV no admite un paquete sin él, así que **copiar** su vídeo tal cual fallaba entero (*"Can't write packet with unknown timestamp"*). Con estos formatos se le pide a ffmpeg que lo rellene (`-fflags +genpts`) en cada entrada que lee esa fuente: multiplexado (perfil que copia el vídeo, *quedarse con el original* por etapas) y cambio de vídeo en una pasada. En Xvid/DivX la copia sale **exacta**. Es una lista: la de `config.json` **sustituye** a esta. Ver [ref-gotchas.md](ref-gotchas.md). |
| `video.copyLossyCodecs` | `["h264","hevc"]` | *(Avanzada.)* Códecs con los que, si llevan **fotogramas B** y vienen de uno de esos formatos, rellenar los `pts` **pierde fotogramas** (medido, H.264 en AVI: 2 de 901, el 3.º y el último). Con ellos no se copia si se puede evitar: *quedarse con el original* (`keepOriginalIfBigger`) **se queda con lo recodificado** y lo dice en el log; un perfil que copia el vídeo lo copia igual (no hay con qué recodificar), pero con un `[AVISO]`. Con la beta `test.betaMkvmergeAvi` esa copia se hace **exacta** con `mkvmerge`. Es una lista: la de `config.json` **sustituye** a esta. |
| `video.qualityCheck` | `"off"` | **Control de calidad** de la salida frente al origen tras codificar: `"off"` (por defecto), `"ssim"` o `"vmaf"`. Es una **pasada extra** de ffmpeg que decodifica **los dos vídeos enteros** → **lento** en pelís largas (ssim ~5-9× realtime; vmaf ~0,06× = puede tardar **horas**), por eso viene **desactivado**. El resultado se registra (`[QC]`). No se mide en `copy`. `vmaf` requiere `libvmaf`. Métricas: [explica-calidad.md](explica-calidad.md). |
| `video.auto` | objeto | Ajustes del **perfil Auto** (opción `A` del menú y `videoEncoder: "auto"` en un perfil): filtros de encoder + control de tasa. Claves abajo. Ver [ref-perfiles.md](ref-perfiles.md). |
| `video.auto.gpuOnly` | `false` | Filtro del **perfil Auto**. Si `true`, Auto solo considera encoders por **GPU** (NVENC); si no hay GPU compatible, cae a CPU con aviso. `false` (por defecto) = permite CPU. |
| `video.auto.maxCodec` | `""` | Filtro del **perfil Auto**: **tope de códec** hasta el que sube Auto. `""` (por defecto) = sin tope; `"h264"` / `"h265"` / `"av1"`. Ej: con `"h265"`, aunque la GPU soporte AV1, Auto no pasa de H.265. Auto escala **av1 > h265 > h264**, GPU antes que CPU. |
| `video.auto.crf` | `21` | **Perfil Auto**: CRF que usa con `libx264`/`libx265` (0-51, menor = mejor). Fuente única del control de tasa del Auto (no hardcodeado); también **la hereda `customProfile.crf`**. |
| `video.auto.crfAv1` | `30` | **Perfil Auto**: CRF que usa con `libsvtav1`/AV1 (**escala 0-63**, distinta a H.26x; `30` ≈ calidad de `23` en x265). |
| `video.auto.qmin` | `1` | **Perfil Auto**: `Qmin` de los encoders **NVENC** (control por QP). |
| `video.auto.qmax` | `23` | **Perfil Auto**: `Qmax` de los encoders **NVENC** (control por QP). |
| `video.auto.level` | `"5.0"` | **Perfil Auto**: `-level:v` de H.264/H.265 (CPU **y** NVENC: `libx264`/`libx265`/`h264_nvenc`/`hevc_nvenc`; AV1 no usa level). ffmpeg trata `"5"`=`"5.0"`. |
| `video.tuning` | objeto | **Tuning del encoder de vídeo** (fuente única; lo usa `Get-VideoArgs`): preset por familia, `rc-lookahead` (NVENC), `refs` (x264/x265) y `tier` (hevc). Claves abajo. |
| `video.tuning.presetNvenc` | `"slow"` | Preset de `hevc_nvenc`/`h264_nvenc` (p. ej. `slow`, o `p1`-`p7`). |
| `video.tuning.presetX26x` | `"slow"` | Preset de `libx264`/`libx265` (`ultrafast`…`placebo`). |
| `video.tuning.presetSvtav1` | `"6"` | Preset de `libsvtav1` (`0`-`13`; menor = más lento/mejor). |
| `video.tuning.presetAv1Nvenc` | `"p6"` | Preset de `av1_nvenc` (`p1`-`p7`). |
| `video.tuning.rcLookahead` | `32` | `-rc-lookahead:v` de los encoders **NVENC** (frames). |
| `video.tuning.refs` | `4` | `-refs` (frames de referencia) de `libx264`/`libx265`. |
| `video.tuning.tier` | `"high"` | `-tier` de `hevc_nvenc` (`main` \| `high`). |

**`encode.audio`**

| Clave | Ejemplo | Uso |
|---|---|---|
| `audio.hz` | `44100` | Samplerate de audio por defecto (Hz); `libopus` fuerza 48000. |
| `audio.channels` | `2` | Canales del audio **recodificado** (`-ac`), tratado como **máximo**: `2` = estéreo, `6` = 5.1, `8` = 7.1. Si la fuente tiene **más**, se hace **downmix**; si tiene **menos**, **no** se hace upmix (se conservan los del origen). (No afecta a `audioEncoder: copy`.) Detalle en [explica-audio.md](explica-audio.md). |
| `audio.encoder` | `"aac_coder"` | **Salida de audio por defecto** cuando un perfil no la fija: `"aac_coder"` (recodificar) o `"copy"` (copiar sin recodificar). Fuente única; la usan `New-CvProfile`, `ConvertTo-CvProfile` (perfiles de `config.json`) y `customProfile`. |
| `audio.codec` | `"aac"` | **Codec de recodificación por defecto**: `aac`/`ac3`/`eac3`/`libmp3lame`/`flac`/`libopus`. Misma fuente única que arriba. |
| `audio.bitrate` | `"192k"` | **Bitrate de audio por defecto** (`"copy"` = copiar la pista sin recodificar). Misma fuente única. |
| `audio.downmixMode` | `"default"` | **Solo al bajar 5.1 → estéreo.** `"default"` = downmix estándar de ffmpeg. `"dialogue"` 🧪 **(BETA)** = downmix con **voz reforzada** (`pan` que sube el central —diálogos— y baja los surrounds); coeficientes provisionales, el worker lo marca con `[beta]`. Detalle en [explica-audio.md](explica-audio.md). |
| `audio.downmixCoeffs` | `{ center: 0.5, front: 0.35, surround: 0.15 }` | Pesos del downmix `dialogue`: `center` = central (diálogos), `front` = frontales L/R, `surround` = surrounds (el LFE se descarta). **Clip-safe si suman ≤ 1,0**. Solo se usan con `downmixMode = "dialogue"`. |
| `audio.syncAdelay` | `true` | Método del **silencio de sincronía** audio/vídeo. `true` (por defecto) = filtro `adelay` en **una sola pasada** (sin WAV intermedio). `false` = método **clásico** (WAV `silencio + pista`). `adelay` cuantiza a **ms enteros** (ver [ref-gotchas.md](ref-gotchas.md)). **También decide si se compensa el desfase inicial** (Caso 1): con `true` el desfase ya lo convierte en silencio `audio.alignStart`, así que **no** se compensa (hacerlo lo duplicaría y desincronizaría la salida); solo el WAV clásico pierde los timestamps y necesita el silencio. Detalle en [explica-audio.md](explica-audio.md). |
| `audio.alignStart` | `true` | *(Avanzada.)* La pista de audio recodificada **empieza en el 0 del archivo**: si en el origen empezaba más tarde, se rellena ese tramo con **silencio** (filtro `aresample=async=1:first_pts=0`, el primero de la cadena, en las dos rutas). De paso rellena los huecos de más de 0,1 s. Sin él, por etapas, un audio que empezaba tarde salía **adelantado** (el multiplexado pone cada temporal a 0). Ver [ref-gotchas.md](ref-gotchas.md). |
| `audio.multiAudio` | `true` | Con **2+ pistas del idioma preferido**, permite **conservar varias** y elegir la **predeterminada**. `false` = **monopista** (elige una). Con 0-1 pistas del idioma preferido no cambia nada. Detalle en [explica-audio.md](explica-audio.md). |
| `audio.keepTitle` | `false` | Si `true`, la(s) pista(s) de audio de salida **conservan el título** del origen (útil para distinguir varias del mismo idioma). `false` (por defecto) = **título en blanco**. |
| `audio.syncThreshold` | `2.0` | **Detección de audio adelantado**: si el audio **acaba** N s (este umbral) **antes** que el vídeo con inicios alineados, PREPARAR **avisa**, hace un **preview forzoso** y **pide confirmación** del retardo (por defecto el detectado; teclear otro / `0` = ninguno; ver [explica-audio.md](explica-audio.md) · Caso 2). `0` = desactiva. El retardo se aplica con `adelay`. **Ojo:** un audio con **cola legítimamente más corta** puede dar un falso positivo → por eso pregunta y previsualiza antes de aplicar. |
| `audio.syncMaxAhead` | `10.0` | **Tope** de esa detección, en segundos: si el audio acaba **más** que esto antes que el vídeo, **no** se toma por desfase (suele ser vídeo sin sonido al final: créditos mudos, promos, fundido a negro) y no se propone retardo; solo se avisa. `0` = sin tope. Ver [explica-audio.md](explica-audio.md) · Caso 2. |
| `audio.syncCrossCheck` | `true` | **Comprobación cruzada**: si una pista acaba antes y **otra del mismo archivo llega hasta el final**, se comparan sus sonidos para **medir** el desfase. A la par → sin retardo (solo es más corta); adelantada → el retardo medido, aunque pase del tope; sin referencia o sin encaje fiable → la regla del final. Ver [explica-audio.md](explica-audio.md) · Caso 2. |
| `audio.syncCrossPoints` | `5` | *(avanzado)* En cuántos puntos de la película se comparan. Cada uno decodifica unos minutos de las dos pistas: más puntos, más seguro y más lento. |
| `audio.syncCrossWindow` | `60` | *(avanzado)* Segundos de sonido que se comparan en cada punto (mínimo 5). |
| `audio.syncCrossMinCorr` | `0.5` | *(avanzado)* Encaje mínimo (0–1) para fiarse de un punto **por sí solo**; los que coinciden con la mayoría cuentan aunque encajen menos. |
| `audio.aacCoder` | `"twoloop"` | Coder del encoder **AAC nativo** (`-aac_coder`): `twoloop` (por defecto, mayor calidad) u otros que soporte ffmpeg. Solo aplica al codec `aac`. |

**`encode.subtitles`**

| Clave | Default | Qué hace |
|---|---|---|
| `subtitles.toSrt` | `["webvtt"]` | **Lista de tipos de subtítulo (por codec) a convertir a SRT.** Un subtítulo **legible** cuyo codec esté en la lista se transcodifica a SubRip (`-c:s srt`) en el mismo comando. El **WEBVTT embebido** que ffmpeg **no puede leer** (el demuxer de Matroska lo marca `none`) se **rescata con `mkvextract`** a un temporal y se convierte a srt en la misma ejecución. Los subtítulos ilegibles **no** cubiertos por la lista (o en contenedor no-MKV) se **ignoran** con `[AVISO]` (copiarlos tumbaría la conversión). Lista **vacía** = no convertir nada. Añade p. ej. `"ass"`, `"mov_text"`. Necesita `mkvextract` (se descarga con mkvtoolnix). Detalle en [ref-gotchas.md](ref-gotchas.md). |
| `subtitles.dropEmpty` | `true` | **Descarta al preparar las pistas de subtítulo VACÍAS** (sin un solo cue). Se detectan **sin demultiplexar**, por los tags de mkvmerge (`NUMBER_OF_FRAMES = 0` o `DURATION = 00:00:00`); **ante la duda (sin tags) no se descarta nada**. Además de evitar una pista muerta en la salida, impide que la **barra de progreso se congele**: ffmpeg calcula el `out_time` de `-progress` como el **mínimo de todas las pistas de salida**, así que una pista vacía lo deja en `N/A` toda la codificación. `false` = conservarlas. |
| `subtitles.defaultLang` | `""` | **Idioma por defecto** de la pregunta de idioma del **fallback** de subtítulos (cuando ninguno es del idioma preferido). Con un código (p. ej. `"spa"`), ese es el valor que aplica **ENTER**/timeout: reetiqueta las pistas elegidas sin teclearlo cada vez (útil si siempre vienen mal etiquetadas igual). **`""` (por defecto)** = clásico: ENTER **mantiene** el idioma del subtítulo elegido. Se puede teclear otro código en el momento para sobreescribir. |
| `subtitles.textCodecs` | `["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text", "eia_608", "subviewer"]` | **Qué códecs de subtítulo son de TEXTO**: se pueden leer, contar sus líneas y sacar a `.srt`. Lo que **no** esté aquí se trata como de **imagen** (mapas de bits: PGS, VobSub, DVB), que no tiene texto que enseñar y solo se puede extraer tal cual. Si aparece un códec de texto nuevo, se añade aquí y funciona en todo el programa (visor, resumen, editor de jobs) sin tocar código. Ojo: es una **lista**, y una lista en `config.json` **sustituye** a la de serie (no se suma), así que hay que escribirla entera. |
| `subtitles.imageExtensions` | `{ "hdmv_pgs_subtitle": ".sup", "pgssub": ".sup", "dvd_subtitle": ".idx", "dvdsub": ".idx" }` | **A qué fichero se saca cada códec de IMAGEN** al extraerlo para abrirlo fuera (`códec de ffmpeg` → `extensión`). Lo que pongas **se suma** a los de serie: en `config.json` solo hacen falta los códecs nuevos, no repetir estos. Da igual cómo lo escribas (`PGSSUB`/`sup` vale: se normaliza a minúsculas y con punto). Un códec que no esté en la lista no se puede extraer, y así se dice. |

Sobre `threads` (uso de CPU):

- Por defecto (`0` = auto) **no hay límite**: ffmpeg reparte el trabajo entre todos los núcleos disponibles. Aplica a la codificación de vídeo, la de audio y el multiplexado.
- Con **NVENC** (`hevc_nvenc`/`h264_nvenc`) el peso está en la **GPU**; `threads` apenas influye (la CPU solo alimenta al encoder). Dejarlo en `0` es lo normal.
- Con encoders de **CPU** (`libx264`/`libx265`), `0` aprovecha toda la CPU. **Ojo si usas varios workers** (`behavior.workers` > 1): se lanzan varias codificaciones en paralelo y todas intentan usar todos los núcleos a la vez (se pisan, *oversubscription*, sin ganar velocidad). En ese caso, o baja `behavior.workers`, o limita `threads` (p. ej. ≈ núcleos ÷ workers). Con NVENC el límite real es el nº de sesiones simultáneas de la GPU, no la CPU.

## `customProfile`

Valores **por defecto** (semilla) del constructor de perfil **custom** interactivo (opción `0` del menú *USAR PERFIL*). En cada menú, **ENTER acepta el valor por defecto** (o eliges otro). Cada opción se ignora si no aplica al codec elegido (p. ej. `videoProfile: main10` no existe para H.264, así que ahí el default cae a "ninguno"). **Acepta los mismos campos que un perfil del array [`profiles`](#profiles--perfiles-de-codificación-propios)** (paridad): cada campo es el pre-relleno de su pregunta en el builder.

| Clave | Ejemplo | Uso |
|---|---|---|
| `videoEncoder` | `"hevc_nvenc"` | Encoder **preseleccionado** en el menú del builder: `libx264` / `h264_nvenc` / `libx265` / `hevc_nvenc` / `libsvtav1` (AV1 CPU, validado) / `av1_nvenc` (AV1 GPU, RTX 40+, **`[SIN PROBAR]`**) / `copy` / **`auto`**. **Derivado de `encode.video.videoEncoder`** (fuente única). Con **`"auto"`** el builder ofrece esa opción y, al elegirla, **se salta** las preguntas de perfil/level/tasa (las fija `Resolve-CvProfileAuto` al preparar según el mejor encoder del equipo); las de bordes/resize/audio se siguen preguntando. |
| `videoProfile` | `"main10"` | Perfil de codec por defecto (`main`/`main10` en H.265; `baseline`/`main`/`high`/`high10` en H.264). **Derivado de `encode.video.videoProfile`.** |
| `videoLevel` | `"5.0"` | Level por defecto (`4.0`, `4.1`, `5.0`, … según codec). **Derivado de `encode.video.videoLevel`.** |
| `qmin` / `qmax` | `1` / `23` | Control de tasa por defecto en NVENC (GPU). **Derivados de `encode.video.auto.qmin`/`qmax`** (fuente única). Acotados a 0–51; **`-1` (o negativo) = auto** (sin `-qmin`/`-qmax`, decide el encoder). |
| `crf` | `21` | Control de tasa por defecto en CPU (libx264/libx265). **Derivado de `encode.video.auto.crf`** (fuente única). Acotado a 0–51; **`-1` = auto** (sin `-crf`, usa el CRF por defecto del encoder). |
| `detectBorder` | `false` | Default de la pregunta de detección de bordes: `false` (No) · `true` (sí, interactivo) · `"auto"` (pre-escaneo decide). |
| `changeSize` | `""` | Default del reescalado fijo (`""` = no; `"1920:-2"` = escala a ese ancho, altura `-2` automática **par**). |
| `noUpscale` | `false` | Default de "**solo reducir**" para `changeSize`: `true` = no amplía vídeos más pequeños que el destino (un 720p **no** sube a 1080p; se deja a su tamaño original). `false` = escala siempre (también amplía). |
| `maxWidth` | `0` | Default del reescalado "ancho máximo" (`0` = no; `1920` = reduce a ese ancho **solo si es mayor**, no amplía). Alternativa a `changeSize` en el builder. |
| `multipass` | `"off"` | Default del **2-pass NVENC** (`off`/`qres`/`fullres`); solo aparece si el encoder es NVENC. |
| `audioEncoder` | `"aac_coder"` | Default de la salida de audio (`"aac_coder"`/`"copy"`). **Heredado de `encode.audio.encoder`** (fuente única). |
| `audioCodec` | `"aac"` | Codec de salida al recodificar (`aac`/`ac3`/`eac3`/`libmp3lame`/`flac`/`libopus`). **Heredado de `encode.audio.codec`**. Ver [explica-audio.md](explica-audio.md). |
| `audioBitrate` | `"192k"` | Bitrate de audio (`"copy"` = copiar sin recodificar). **Heredado de `encode.audio.bitrate`**. |
| `audioHz` | `44100` | Frecuencia de audio por defecto (Hz); `libopus` fuerza 48000 al codificar. |
| `audioChannels` | `2` | Canales de salida por defecto (MÁXIMO, no upmix): `2` = estéreo, `6` = 5.1, `8` = 7.1. |
| `downmixMode` | `"default"` | Default del downmix 5.1→estéreo: `default` · `dialogue` (voz reforzada 🧪 BETA). Solo se pregunta si la salida es estéreo. |
| `downmixCoeffs` | `{ center: 0.5, front: 0.35, surround: 0.15 }` | Pesos por defecto del downmix `dialogue`; al elegir `dialogue` el builder ofrece personalizarlos. |

Qué son CRF/QMIN/QMAX/QP, para qué sirven y cómo elegir valores: [explica-control-tasa.md](explica-control-tasa.md).

## `encode.video.border`

Detección de bordes negros con `cropdetect` en varios puntos del vídeo (ruta completa: **`encode.video.border`**, junto al resto de ajustes de vídeo). Cómo se reparten los puntos, se votan los recortes y se decide auto-aceptar o preguntar (con matriz de decisión) en [explica-deteccion-bordes.md](explica-deteccion-bordes.md).

| Clave | Ejemplo | Uso |
|---|---|---|
| `start` | `120` | Segundos del **principio** de un **episodio** que no se miran: el primer punto de `cropdetect` empieza ahí. Las películas usan `startFilm`. Si el vídeo es demasiado corto, lo que se salta encoge en proporción. |
| `duration` | `120` | Segundos que escanea **cada** punto (no es un total: con `samples=6` son 6 escaneos de `duration` s cada uno). |
| `samples` | `6` | Nº de puntos repartidos del vídeo donde se escanean bordes (`1` = solo al inicio, clásico). Cuantos más puntos, más fiable la detección (p. ej. si los créditos iniciales o una escena oscura tienen distinto encuadre); cada punto mantiene su ventana de `duration` s, así que subir `samples` **aumenta el tiempo total** de análisis (N × `duration`). |
| `autoAcceptPct` | `60` | % de votos que debe alcanzar el recorte **más votado** (sobre los puntos que detectaron borde) para **aceptarse automáticamente**, descartando los atípicos (p. ej. una escena oscura con otro encuadre). Si el más votado llega a ese % **y** cumple `autoAcceptMinMargin`, se usa sin preguntar (preview + confirmar); si no, se muestra el menú de recortes por votos para elegir a mano. `100` = exigir unanimidad. **Solo aplica al escaneo del modo interactivo** (`detectBorder: true` y el menú manual): el modo `auto` no vota, combina los puntos por unión. Detalle: [explica-deteccion-bordes.md](explica-deteccion-bordes.md). |
| `autoAcceptMinMargin` | `2` | Margen mínimo de votos del más votado sobre el segundo para auto-aceptar (**además** del %). Evita auto-aceptar con evidencia débil cuando hay pocas muestras: `2/3` = 67% pero solo `+1` de margen → pregunta; `6/9` = 67% con `+3` → auto. `0` = solo cuenta el %. Detalle y matriz de decisión: [explica-deteccion-bordes.md](explica-deteccion-bordes.md). |
| `autoSamples` / `autoDuration` | `3` / `15` | Pre-escaneo del modo `DetectBorder: 'auto'` (más ligero que el normal): nº de puntos y segundos por punto. **15 s y no 5**: en 5 s el tramo puede caer entero dentro de un plano oscuro, y como `cropdetect` acumula, su caja no llega a crecer hasta el fotograma real (medido sobre un episodio con barras: con 5 s ningún punto las daba). El escáner aplica un mínimo de 5 s/punto. |
| `autoMaxCropPct` | `40` | Tope de recorte que el modo `auto` aplica **solo**. Los puntos se combinan por **unión** (lo que está negro en todos), así que el resultado ya es conservador; pero si aun así sale un recorte mayor que este % de ancho o de alto, se **propone** y se pide confirmación en vez de aplicarlo a ciegas — casi siempre significa que ningún punto vio un plano a pantalla completa. Referencia: un 2.39:1 dentro de 16:9 se lleva ~22% del alto; un 4:3, ~25% del ancho. |
| `endSkip` | `180` | Segundos del **final** de un episodio que no se miran: los créditos o la promo de la cadena, casi siempre a **pantalla completa**. Como el modo `auto` une lo que ve cada punto, uno solo ahí bastaba para concluir que no había barras (pasó con cinco capítulos en HDTV: ninguno se recortaba solo). |
| `filmMinutes` | `70` | Desde estos minutos el vídeo se trata como **película** al buscar bordes: cabecera y créditos más largos. |
| `startFilm` / `endSkipFilm` | `300` / `600` | Lo que se salta al principio y al final de una **película** (logos y cabecera; créditos largos). |
| `autoSkipFactor` | `2` | El escaneo **rápido** del modo `auto` salta esto **veces más** principio y final que el completo: son pocos puntos y cortos, y uno mal colocado decide por todos. Con los de fábrica: 240/360 s en un episodio, 600/1200 s en una película. `1` = lo mismo. Detalle: [explica-deteccion-bordes.md](explica-deteccion-bordes.md). |
| `minCropPct` | `2` | Reducción mínima (% de ancho o alto) para que el modo `auto` considere que **hay barras de verdad**; por debajo se toma como ruido de borde y **no** recorta (p. ej. un `3824` sobre `3832` = 0,2% → se ignora). Se aplica **por eje**: unas barras arriba y abajo se recortan aunque los 2px de los lados se ignoren. |

## `preview`

Reproducción con ffplay en PREPARAR (previews de **pista de audio**, **pista de vídeo** y **bordes**). Independiente de `encode.video.border` (que es el análisis de `cropdetect`).

| Clave | Def. | Uso |
|---|---|---|
| `start` | `0` | Segundo donde **empieza** la muestra. `0` = **desde el principio**. Si el vídeo es **más corto** que el valor, el inicio se ajusta solo a ~10% de su duración (no se queda fuera). |
| `seconds` | `0` | **Duración** (s) de la muestra. `0` = **sin límite**: reproduce hasta el final (o hasta que cierres con `q`/ESC). `> 0` = una muestra de esos segundos. |
| `syncSeconds` | `0` | **Tope** (s) de **cada preview** de la comparación **A/B** de sincronía de audio (original vs corregido). Como ahora se reproduce la **fuente directa** con ffplay (no se codifica ningún clip), admite **`0` = sin límite** (reproduce hasta el final o hasta cerrar con `q`/ESC), igual que `seconds`. Ponlo `> 0` si prefieres una muestra corta. |
| `player` | `"start"` | Con qué **reproducir un vídeo entero** desde la cola (menú contextual → *Reproducir el ORIGINAL / el CONVERTIDO*): `start` = el reproductor **asociado de Windows** (el que ya tienes configurado; si no hay asociación, cae a `ffplay`), `ffplay` = el de `tools\` (siempre está), `external` = el de `playerExe`. No afecta a las **previews** de PREPARAR, que son siempre `ffplay` con sus filtros. |
| `playerExe` | `""` | Ruta al reproductor que usa `player: "external"` (VLC, MPC-HC…). Si no existe, se cae a `ffplay` y, si tampoco, al asociado: nunca se lanza un `.exe` que no está. |
| `subtitleEditor` | `"start"` | Cómo abrir el texto de un subtítulo con **`V N`** en el menú. Tres modos: **`"start"` (por defecto)** = el programa **asociado de Windows** (*fallback* a Notepad); **`"win"`** = una **ventana propia de PowerShell** (WinForms + `RichTextBox` de solo lectura, monoespaciado, con scroll; modal, ESC para cerrar), sin editor externo; **`"external"`** = el `.exe` de `subtitleEditorExe`. Si el modo elegido falla, cae al asociado de Windows. Compatibilidad: `""`≡`"start"` y `"ventana"`≡`"win"`. `V N` admite override puntual: **`V N <modo> [exe]`** (ver [ref-perfiles.md](ref-perfiles.md)). |
| `subtitleEditorExe` | `""` | Ruta al `.exe` que usa el modo **`"external"`** de `subtitleEditor` (p. ej. `C:\...\SubtitleEdit.exe`, VS Code). Ignorado en `"start"`/`"win"`. Si está vacío estando en `"external"`, cae al asociado de Windows. |
| `subtitleTempHours` | `24` | Los subtítulos sacados a la carpeta temporal para **verlos** (`cv_sub_*`) los tiene abiertos el programa con que se ven, así que no se pueden borrar al momento: se borran los de más de estas horas al sacar otro. `0` = no borrarlos nunca. |

> Por defecto (`0`/`0`) la preview reproduce **todo el vídeo desde el principio** y la cierra el usuario. Sube `seconds` si prefieres una muestra corta. En los menús de selección de pista se puede indicar un **segundo de inicio puntual**: `P N <seg>` (p. ej. `A 2 300` reproduce la pista 2 solo-audio desde el segundo 300).

## `encode.audio.volume`

Normalización de volumen del audio de salida (ruta completa: **`encode.audio.volume`**, junto al resto de ajustes de audio).

| Clave | Valores | Uso |
|---|---|---|
| `method` | **`loudnorm`** (por defecto) / `peak` (legacy) / `aacgain` | Método de normalización (ver "Audio" en [ref-comandos.md](ref-comandos.md)). **`loudnorm`** (EBU R128) iguala el volumen **percibido** entre archivos: es el recomendado y el **default desde v4.5.5**. **`peak` es LEGACY**: solo iguala el **pico**, así que archivos distintos siguen sonando a volúmenes distintos; se mantiene por compatibilidad y porque es el más rápido. `aacgain` solo aplica a AAC por etapas (con otro códec cae al default). |
| `peakTarget` | `0` | Pico objetivo (dBFS) del método `peak` (**legacy**): `0` = máximo sin recorte; `-1` deja margen (*headroom*) contra el clipping inter-sample del AAC. Solo amplifica (si el pico ya supera el objetivo, no atenúa). Se limita a ≤ 0. |
| `loudnorm.I` | ej. `-16` | Integrated loudness (LUFS) — solo `loudnorm`. |
| `loudnorm.TP` | ej. `-1.5` | True peak (dBTP). |
| `loudnorm.LRA` | ej. `11` | Loudness range (LU). |

## `postprocess`

Limpieza del MKV final tras multiplexar (ver "Tag DURATION y limpieza con mkvpropedit" en [ref-comandos.md](ref-comandos.md)).

| Clave | Def. | Uso |
|---|---|---|
| `stripTags` | `true` | Ejecuta `mkvpropedit <out> --tags all:` para quitar las etiquetas `DURATION` por pista que añade el muxer de ffmpeg (conservando Cues, duración y dispositions). |
| `mkvpropedit` | `""` | Ruta a `mkvpropedit.exe`. **Vacío** = usar la versión descargada en `tools\mkvtoolnix\<ver>\<plataforma>` (se auto-descarga la 1ª vez). Se puede fijar una ruta propia para usar otra instalación. |
| `attachments.keep` | `false` | Interruptor maestro: conservar adjuntos del original (fuentes, carátulas…). Por defecto **no** se conserva ninguno. |
| `attachments.fonts` | `true` | Si `keep`, permite las **fuentes** (`.ttf`/`.otf`, `font/*`) — útiles para subtítulos ASS/SSA. |
| `attachments.covers` | `false` | Si `keep`, permite las **carátulas/imágenes** (`image/*`, `cover*`…). |
| `attachments.other` | `false` | Si `keep`, permite el **resto** de adjuntos. |

## `behavior`

| Clave | Def. | Uso | Marcador equivalente |
|---|---|---|---|
| `cleanTemps` | `true` | Borra temporales al terminar cada archivo. | `keep_temp` (los conserva) |
| `separateWindow` | `true` | Codifica en ventana aparte minimizada **sin robar el foco** (`SW_SHOWMINNOACTIVE`). | `same_window` (todo en la principal) |
| `lockCloseButton` | `true` | Desactiva el botón X durante el proceso. | — |
| `log` | `true` | Guarda un transcript de la ejecución en `logs\` (un fichero por ventana: fecha + PID). | `no_log` (lo desactiva) |
| `workers` | `2` | Nº de workers en paralelo propuesto al terminar PREPARAR (esta ventana + N−1 nuevas). Es el valor por defecto del prompt; se puede cambiar en el momento (**0** = solo preparar y salir, sin codificar). | — |
| `retries` | `2` | Reintentos por archivo si su codificación falla, antes de abandonarlo. (Distinto de `workers`.) | — |
| `installLockWaitSec` | `1800` | Si un worker necesita instalar una herramienta (la versión de ffmpeg congelada en su job) que **otro** ya está instalando, espera su turno como mucho estos segundos; pasado, ese archivo falla y se reintenta más tarde, en vez de pisar la instalación del otro. |
| `requireHashUnattended` | `true` | Un worker **desatendido** (el que abre la cola) solo instala por su cuenta herramientas que el catálogo trae con **SHA256**; si la versión congelada en el job no lo trae, ese archivo falla con el motivo y hay que instalarla desde setup. Con la consola delante se instala avisando, como siempre. |
| `progress` | `true` | En los pasos largos (recodificar **vídeo**/**audio**) muestra una **línea viva** con **% , ETA, velocidad, bitrate** y (en vídeo) el **cuantizador `q`** (`- Procesando Video...  42%  ETA 03:12  1.8x  1234.5kbits/s  q28`) ejecutando ffmpeg **inline** (lee su `-progress`). `false` = clásico: ffmpeg en **ventana aparte** y solo `✓` al terminar. En modo debug no aplica. Convive con `separateWindow` (si `progress` está activo, esos pasos van inline; el multiplexado y las previews no cambian). | — |
| `promptTimeout` | *(objeto)* | **Auto-aceptar** el valor por defecto en las preguntas de PREPARAR (las simples —sync/bordes/animación— y los menús de selección de pista de vídeo/audio/subtítulos) si no tocas el teclado durante *N* segundos, para dejar la preparación desatendida. Contador de **inactividad**: cualquier tecla lo reinicia; si empiezas a escribir, no salta. Es un objeto (ver abajo). | — |
| `promptTimeoutStopOnType` | `true` | Qué hace el auto-timeout **cuando ya has tecleado algo**. `true` (por defecto) = al escribir el **auto se desactiva** y solo **ENTER** envía (no se auto-acepta lo tecleado a medias). `false` = comportamiento clásico: al expirar se **envía lo tecleado** (o el default si no hay nada). Si no tecleas, ambos se comportan igual. | — |

### `behavior.promptTimeout` — timeout granular por pregunta

El timeout es configurable **por tipo de pregunta**, con un genérico de reserva:

| Clave | Def. | Uso |
|---|---|---|
| `default` | `0` | Timeout **genérico** en segundos. `0` = desactivado. |
| `sync` | `5` | Pregunta de silencio de sincronía audio/vídeo. `-1` = hereda de `default`; `≥0` = valor propio (`0` = desactivado solo para esta). |
| `border` | `10` | Preguntas de detección de bordes: reintentar/confirmar recorte **y** las de nº de muestras / inicio / duración del escaneo. `-1` = hereda de `default`. |
| `animation` | `10` | Pregunta «¿es un vídeo de animación?». `-1` = hereda de `default`. |
| `anamorphic` | `10` | Pregunta de **vídeo anamórfico** (mantener SAR / cuadrar por ancho / por alto). Al expirar toma el modo configurado en `encode.video.anamorphic`. `-1` = hereda de `default`. |
| `audioSync` | `15` | Timeout del **paso 1** de la pregunta de **audio adelantado** (`encode.audio.syncThreshold`): al expirar **preselecciona el retardo detectado** (que aún pasa por **preview forzoso + confirmación**, esta **sin timeout**). `-1` = hereda de `default`. |
| `video` | `-1` | Menú de selección de **pista de vídeo** (2+ pistas). Al expirar toma la preseleccionada (`*`). `-1` = hereda de `default` (por defecto `0` = off, para no auto-elegir pista sin querer). |
| `audio` | `-1` | Menús de selección de **pista de audio** (varias del idioma preferido, o fallback sin idioma). Al expirar toma la preseleccionada. `-1` = hereda de `default`. |
| `subtitle` | `-1` | Menú de **subtítulos fallback** (ninguno del idioma preferido). Al expirar **no conserva ninguno**. `-1` = hereda de `default`. |
| `subtitleLang` | `15` | Pregunta del **idioma** de los subtítulos elegidos en ese fallback (para origen mal etiquetado). Al expirar **mantiene el idioma detectado** (el del origen). Clave aparte de `subtitle` porque el menú es elección activa (bloquea) pero esta refinación tiene default seguro. `0` = sin timeout. |

Al expirar, si **no** has tecleado nada se aplica la respuesta por defecto (equivale a pulsar ENTER; se puede fijar otra en código con `-TimeoutDefault`). Si **sí** tecleaste algo, depende de `behavior.promptTimeoutStopOnType` (ver arriba): por defecto (`true`) al teclear el auto se **desactiva** y solo ENTER envía; con `false` (clásico) al expirar se respeta lo tecleado. El prompt avisa del timeout mostrando `[auto Ns]`. Para una pregunta/menú nuevo basta añadir su clave aquí y pasar su nombre a `Read-CvLine`/`Read-CvMenuLine` (vía `Get-CvPromptTimeout`). Solo actúa en consola interactiva real (en modo desatendido/tests con la entrada redirigida no aplica). Ejemplo: `"promptTimeout": { "default": 15, "sync": 5, "animation": 0 }` → 15 s general, 5 s en sync, animación sin timeout, bordes hereda 15 s.

Los marcadores son ficheros vacíos en la raíz del proyecto que fuerzan el comportamiento sin editar el JSON.

> **Editor de `setup.ps1`:** cada opción del editor de configuración (menú **Editar config.json**) muestra, junto a su valor actual, una **descripción de qué hace** (catálogo `Get-CvConfigHelp`), para no tener que consultar esta referencia mientras se edita.

## `debug` — depuración

| Clave | Def. | Uso | Marcador equivalente |
|---|---|---|---|
| `enabled` | `false` | Modo debug: **log detallado** (comandos de ffmpeg, pasos internos, `[INFO]` de audio/subtítulo/vídeo) en vez de la vista compacta; además las codificaciones van a la **ventana principal** (ni inline con progreso ni en ventana aparte), para ver todo el log. | `debug_on` |
| `pausePerCommand` | `true` | En modo debug, antes de **cada ejecución de ffmpeg** imprime el comando y pide **ENTER** para continuar. `false` = ejecuta **sin pausar** (log detallado corrido, sin ir confirmando comando a comando). Solo aplica si `enabled` (o `debug_on`). | — |

## `test` — modo pruebas

Codifica solo un tramo del principio de cada archivo, para validar un perfil/ajuste **rápido** sin procesar el vídeo entero.

| Clave | Def. | Uso | Marcador equivalente |
|---|---|---|---|
| `enabled` | `false` | Activa el modo pruebas: codifica solo los **primeros `minutes` minutos** de cada archivo (el resto se descarta). Se avisa al arrancar y en el resumen (la salida es un **recorte**, no el archivo completo). Funciona con todos los perfiles, incluido `copy` (recorta también el vídeo copiado del original y los subtítulos/capítulos al mismo tramo). | `test_on` |
| `minutes` | `5` | Minutos que se codifican por archivo cuando `enabled` está activo (mínimo 1). | — |
| `betaMkvmergeAvi` | `false` | **🧪 BETA.** Copiar el vídeo de un **AVI con fotogramas B** (H.264/HEVC, `encode.video.copyLossyCodecs`) **exacto**, pasándolo antes por **`mkvmerge`**, que sí reconstruye el instante de cada fotograma (medido con `framemd5`: 480/480 y 901/901 idénticos, primer fotograma en el 0 como el audio). Solo rehace la pista de **vídeo** (`<nombre>_vsrc.mkv` en `Proceso\`); audio, subtítulos y capítulos siguen saliendo del original por ffmpeg. Sin la beta: *quedarse con el original* se queda con lo recodificado y un perfil que copia pierde 1-2 fotogramas (con `[AVISO]`). Con ella: *quedarse con el original* **sí** usa el del AVI, y el perfil que copia lo copia exacto. Necesita `mkvmerge.exe`, que es **opcional** en MKVToolNix: si falta, se avisa y se sigue como sin la beta (reinstala MKVToolNix desde setup). Ver [ref-herramientas.md](ref-herramientas.md) y [ref-gotchas.md](ref-gotchas.md). | — |
| `betaDownmix` | `false` | **🧪 BETA.** Activador del downmix `dialogue` (voz reforzada). **Doble llave**: `encode.audio.downmixMode = "dialogue"` fija el modo, pero solo refuerza la voz si además `betaDownmix = true`. Con `false`, `dialogue` cae al downmix **estándar** de ffmpeg (el worker lo avisa). Ver [explica-audio.md](explica-audio.md). | — |

Se aplica con `-t` en la codificación de vídeo, en la de audio (incluidos el wav de sincronía y la medición de pico) y en el multiplex final. `TestLimit` (segundos) en el contexto.

Con el modo activo, antes de procesar cada archivo se imprime un **resumen del origen** (`Write-SourceSummary`) con toda la info de sus pistas: vídeo (resolución/codec/fps), **todas** las de audio (codec/canales/idioma/título), **todas** las de subtítulo (tipo/idioma/forzado/default/nº de cues/título) y nº de capítulos.

En el **resumen de conversión** (al terminar), la duración es la del fichero **generado**; en modo pruebas se indica también la del origen entre paréntesis (`Duracion: 0:05:00 (origen 0:56:19)`), para que quede claro que la salida es un recorte. Las transiciones se muestran **`origen -> destino`** de forma coherente:

- **Tamaño**: siempre origen → destino con el % de ahorro.
- **Vídeo**: `codec origen -> codec destino`; la **resolución** solo aparece a ambos lados cuando cambia por un resize (si no cambia, una sola vez), p. ej. `h264 1920x1080 -> hevc 1920x800`.
- **Audio**: `codec/canales/bitrate` de **origen -> destino**, p. ej. `eac3 6ch 640k -> aac 2ch 192k (config)`; en modo `copy` (sin recodificar) se muestra una sola vez. El origen es la **pista de audio elegida** (índice congelado en el job); el bitrate de origen se lee de ffprobe (`bit_rate` o tag `BPS`) y el de destino, el medido o el configurado del perfil marcado `(config)` cuando ffprobe no lo reporta (habitual con AAC en MKV).

## `console`

| Clave | Ejemplo | Uso |
|---|---|---|
| `background` / `foreground` | `"DarkBlue"` / `"Yellow"` | Colores (nombres de `ConsoleColor`). |
| `font` | `"Cascadia Code"` | Fuente de la consola (`SetCurrentConsoleFontEx`). Por defecto `Cascadia Code`; si el equipo no la tiene, conhost hace fallback a su fuente (puedes poner `Consolas`, que viene en todo Windows). |
| `fontSize` | `18` | Tamaño de fuente. |
| `windowWidth` / `windowHeight` | `150` / `40` | Tamaño de la ventana (con buffer alto para scroll). |
| `sepWidth` | `64` | Ancho (caracteres) de los separadores de sección `===` / `---` de la UI (cabecera, menús, resúmenes). Fuente única del ancho; los helpers `Get-CvSepLine`/`Get-CvDashLine` lo usan (o un ancho explícito por-llamada). |
| `progressBarWidth` | `20` | Ancho (caracteres) de la barra visual de progreso del worker (`████████░░░░░░░░░░░░`, junto al `%` en vídeo/audio). `0` = sin barra (solo el `%`). Fuente única; `Get-CvProgressBar` la usa. Solo aplica con `behavior.progress = true` y duración conocida. |
| `asciiMarks` | `false` | Usa marcas ASCII (`[OK]`/`[ERROR]`) y corchetes `[ ]` en los avisos, en vez de los símbolos `✓`/`✗` y el badge `▐ … ▌`. Útil si la consola/fuente no tiene esos glifos (se verían como cuadros). Es apariencia de consola (por eso está aquí y no en `behavior`). |

## `gui` — apariencia de las ventanas

Lo que `console` es para el modo consola, pero para `Convert-gui` / `setup-gui`.

| Clave | Ejemplo | Uso |
|---|---|---|
| `theme` | `"system"` | Aspecto de **todas las ventanas**: `system` sigue lo que tenga Windows (Configuración → Personalización → Colores → *Modo de aplicación*), `light` fuerza claro y `dark` fuerza oscuro. Detalle y límites en [ref-gotchas.md](ref-gotchas.md). |
| `rememberLayout` | `true` | Al **cerrar** la ventana de la cola se apunta cómo quedó (tamaño, maximizada, posición del divisor y anchos de columna) y la siguiente vez se abre igual. Con `false` no se escribe nada y siempre se abre con los tamaños de aquí. |
| `bringToFront` | `true` | Traer la ventana **al frente** cuando toca: **al abrirla** —hace falta cuando el programa se lanza desde un **acceso directo minimizado**, porque el proceso nace sin derecho de primer plano y Windows la deja detrás de lo que estuvieras usando (solo parpadea en la barra de tareas)— y **al cerrarse un reproductor** abierto desde ella (ffplay no devuelve el foco a quien lo lanzó, y el editor del job se quedaba debajo de otras aplicaciones). Con `false` no se pelea nunca por el foco. Ver `Set-CvGuiForeground` en [ref-gotchas.md](ref-gotchas.md). |
| `configSearchDelayMs` | `250` | El **buscador** del editor de configuración filtra el árbol cuando dejas de escribir este rato (ms): rehacer el árbol en cada tecla se notaría. |
| `setupTaskPollMs` | `500` | Cada cuánto mira la ventana de **herramientas** si la instalación que lanzó (en su propia consola) ha terminado, para recargar la lista sin quedarse bloqueada esperándola (ms). |
| `askConfigKey` | `shift` | Tecla que, **mantenida mientras arranca** `Convert-gui.cmd` (la cola) o `Convert.cmd` (la consola), hace que **pregunte** con qué `config*.json` trabajar en vez de usar directamente el de siempre: la misma lista que setup, sin cambiar de lanzador. En modo worker (`-WorkerOnly`/`-Unattended`) **nunca** pregunta: ahí no hay nadie delante y un prompt sería un proceso colgado. Hay que aguantarla hasta que salga la pregunta (**~2 s**: medido, soltando a 1,2 s ya no llega). Valores: `shift`, `ctrl`, `any` (cualquiera de las tres) y `off`. No hay «solo Alt» porque con Alt pulsado el doble clic abre las **propiedades** del acceso directo y el programa ni se lanza. Con `-Config <ruta>` no pregunta ni con la tecla. |
| `minimizeToTray` | `false` | Al **minimizar** la ventana de la cola, esconderla en el área de notificación (junto al reloj) en vez de dejarla en la barra de tareas; vuelve con doble clic en su icono. Se puede marcar desde la pestaña *Sesión* de la cola, que lo escribe aquí. |
| `trayBalloonMs` | `3000` | Aviso de *«sigo aquí»* la primera vez que la ventana se esconde, en cada sesión (ms). `0` = nunca. |
| `trayAnimation` | `progress` | Cómo se **mueve** el icono del área de notificación mientras se codifica con la cola escondida: `progress` (el anillo se llena con el avance de la tanda y su punta parpadea), `spin` (la flecha gira), `dot` (un punto verde parpadea en la esquina) u `off` (quieto). A la vista o sin nada en marcha, siempre quieto. Ver [ref-cola.md](ref-cola.md). |
| `trayAnimMs` | `500` | Cada cuánto cambia ese icono (ms; mínimo 50). |
| `taskbarProgress` | `true` | Con la cola **a la vista**, el avance de la tanda en su botón de la barra de tareas: verde codificando, amarillo mientras se para. |
| `singleInstance` | `true` | **Una sola cola por instalación**: volver a lanzar `Convert-gui.cmd` con una ya abierta (aunque esté escondida junto al reloj) la trae al frente en vez de abrir otra. Se mira antes de preguntar la config. Con `false` se pueden abrir varias. No afecta a `Convert.cmd` ni a los workers. |
| `splash` | `true` | **Pantalla de arranque** de la cola y de `setup-gui`: sale nada más lanzarla (a los ~3 s, antes de cargar casi nada) y dice qué se está haciendo; se quita sola en cuanto la lista está pintada. Ver [ref-cola.md](ref-cola.md). |
| `splashTimeoutSec` | `120` | La pantalla de arranque se cierra sola pasados estos segundos, pase lo que pase (mínimo 5). |
| `singleInstancePollMs` | `500` | Cada cuánto mira la cola abierta si otro arranque le pide salir al frente (ms; mínimo 50). |
| `previewCropOnAsk` | `true` | Cuando el **editor del job** se para a **confirmar un recorte** —perfil con `detectBorder: true`, o un archivo que empieza por `_`—, reproduce antes el vídeo **original** y luego **con el recorte**, como hace la consola en ese mismo punto. Una sola vez por archivo: cambiar después de perfil no lo vuelve a lanzar. Con `false` solo pregunta, y los botones *Ver original* / *Ver recorte* siguen ahí. |
| `focusSaveCropPct` | `100` | Si el editor se para a confirmar un recorte que ven **al menos este %** de los puntos del escaneo, y **no hay nada más que revisar** en ese archivo, al terminar de enseñarlo el foco queda en **`Guardar job`**: Intro lo guarda. Con otra pregunta pendiente (el audio, una pista…) el foco no se mueve, para que un Intro no se la salte. `0` = no mover el foco. |
| `prepareAutoClose` | `false` | Valor de partida de la casilla *Cerrar al terminar* de **Preparar pendientes** (la ventana lo reescribe aquí al marcarla). Solo se cierra si **todo** se ha preparado en automático y bien: con algún archivo revisado a mano u omitido, un error o si se cancela, **no** se cierra aunque esté marcada, y dice por qué. |
| `prepareAutoCloseMs` | `1200` | Lo que se ve el resumen antes de que esa ventana se cierre sola (ms). |
| `confirmCloseWithWorkers` | `true` | Al **cerrar** la cola con workers codificando, preguntar qué hacer (dejarlos en segundo plano, parada ordenada o cortarlos). Los workers son **procesos aparte**: cerrar la ventana **no los mata**, así que con `false` se cierra sin avisar y siguen codificando ocultos. Es el equivalente en ventana de `behavior.lockCloseButton`. |
| `queueWidth` / `queueHeight` | `1320` / `760` | Tamaño (px) de la ventana de la cola **la primera vez** (o siempre, con `rememberLayout: false`). Nunca por debajo del mínimo de la ventana (860x560) ni mayor que la pantalla. |
| `queueRefreshMs` | `1000` | Cada cuánto se repinta el **progreso** mientras hay workers. Solo lee lo que publican ellos (`Proceso\*.worker.json`); las carpetas de archivos no se tocan. |
| `queueIdleRefreshMs` | `0` | Cada cuánto se **releen las carpetas** sin nada en marcha. `0` = nunca: la lista se actualiza con *Actualizar*, con cualquier acción de la ventana, al volver a ella, y cuando un worker cambia de archivo o termina. Súbelo (p. ej. `10000`) si quieres un latido automático. |
| `queueRefreshOnActivate` | `true` | Releer las carpetas al volver a la ventana, para recoger lo que hayas dejado en `Original\`. |
| `queueFollowWorker` | `true` | La lista **se mueve sola** para no perder de vista el archivo que se está codificando cuando su fila se sale de la zona visible. Si el scroll lo has movido tú y has dejado esa fila fuera, se suelta (nada de tirones mientras miras otra parte) y vuelve a engancharse cuando la tienes otra vez delante. |
| `queueStartGraceSec` | `20` | Segundos que la cola sigue mirando tras pulsar *Iniciar*, esperando a que un worker recién abierto **publique su estado** (tarda unos segundos en arrancar). En ese hueco no hay workers vivos, pero sí algo que esperar: sin esto la lista se quedaba parada hasta el siguiente *Actualizar*. También es lo que mantiene *Iniciar* apagado para que no se pulse dos veces. |
| `testScreen` | `other` | *(avanzada)* Dónde salen las ventanas de las **pruebas** —las baterías de ventanas y las capturas del manual—, nunca las de la app: `other` = el monitor donde **no** estás trabajando (el de la ventana activa al lanzarlas; con un solo monitor, donde siempre), `mouse` = el del **ratón**, `number` = uno **fijo**, el de `testScreenNumber`. En todos los casos no te quitan el foco. |
| `testScreenNumber` | `0` | *(avanzada)* Con `testScreen = number`, el número del monitor como lo llama Windows (`DISPLAY1` = 1, `DISPLAY2` = 2…); para saber cuál es cuál, **Identificar monitores** en setup. Si no hay ninguno con ese número, se usa el monitor donde no trabajas. |
| `identifyMonitorsSec` | `3` | *(avanzada)* Segundos que se ve el número de cada monitor al pulsar **Identificar monitores** en setup (sección *Pruebas*). Ese número es el de `testScreenNumber`. |
| `jobListRowsMin` | `3` | *(avanzada)* Editor del job: filas que enseñan **como mínimo** las listas de audio y subtítulos, que se ajustan a sus pistas en vez de repartirse media ventana cada una. |
| `jobListRowsMax` | `8` | *(avanzada)* Y **como mucho**: con más pistas sale la barra de scroll. Agrandar la ventana sigue dando más sitio a los subtítulos. |
| `queueFollowHoldSec` | `3` | Segundos que la lista se queda **quieta** después de que la toques (marcar filas, teclas), además de mientras tengas el ratón apretado. Es lo que evita que un salto de la lista en mitad de un *Ctrl/Mayús+clic* acabe seleccionando lo que no era. |
| `queueDoneProbe` | `2` | Un archivo **ya convertido** no tiene job, así que su columna *Bordes* no tendría de dónde salir: se **deduce** comparando la proporción del original con la de la salida (si no cuadran, se quitaron barras). Cuesta dos `ffprobe` por archivo (~300 ms medidos, casi todo arrancar `ffprobe`), así que se analizan **como mucho estos por refresco** —el resultado se guarda y la lista se va rellenando sola— y **solo con la cola parada**, para que el refresco siga siendo barato mientras hay workers. `0` = no deducirlo. |
| `queueQualityProbe` | `4` | Columna **Calidad**: cuántos originales sin job (o con un job de antes de guardar el tamaño) se miran con `ffprobe` por refresco, **solo con la cola parada**. Lo mirado se guarda en `<config>.gui.json`. `0` = no mirarlos (la columna sale solo de los jobs y de los ya convertidos). |
| `queueQualityTolerance` | `0.1` | Margen para encajar un tamaño en su calidad (`0.1` = 10 %, válido 0-0,5): basta con llegar al **ancho o** al **alto** del escalón, así un 1920x1063 o un 1920x800 siguen siendo 1080p. |
| `queueDoneTolerance` | `0.01` | Margen de proporción para decidir que a un convertido se le **quitaron barras** (`0.01` = 1 %). Por debajo caen los redondeos a tamaño **par** del escalado (un píxel en 1080 es un 0,09 %); por encima, los recortes de verdad (quitar 140 px de barras cambia la proporción un 15 %). |
| `setupWidth` / `setupHeight` | `1040` / `800` | Lo mismo para la ventana de **setup**. Además, si el menú de la izquierda **no cabe** en ese alto, la ventana se agranda sola al abrir (sin pasarse de la pantalla): así añadir una opción no deja la última sección cortada detrás de una barra de desplazamiento. Si hay un tamaño recordado, manda ese. |
| `queueSplitPercent` | `52` | Porcentaje del alto para la **lista** de la cola; el resto, para el resumen y el log. Se usa cuando no hay nada recordado. Válido 10-90. |

> **Dónde se apunta.** En `<config>.gui.json`, **junto al config en uso** y con su mismo nombre (`config.json` → `config.gui.json`, `config.debug.json` → `config.debug.gui.json`): cada configuración tiene su `Original\` y su cola, y se mira de otra manera. Es un fichero de **estado, no de configuración**: se puede borrar sin más y las ventanas vuelven a abrir con los valores de aquí. Está cubierto por el `.gitignore` de `config.*json`.

## `paths` — carpetas de trabajo

Permite sacar las carpetas de trabajo fuera de la carpeta del programa. Hay **dos niveles**, y con todo vacío se comporta **como siempre** (las cuatro junto al programa):

1. **`base`** — la casa común: si la pones, las cuatro cuelgan de ahí.
2. **Cada carpeta** — se puede sacar aparte con su propia clave, esté puesta `base` o no.

Cualquiera de las cinco admite **ruta absoluta** (`E:\Media`, `\\servidor\share\video`) o **relativa**; las relativas de las cuatro carpetas cuelgan de `base` (y `base` relativa cuelga del programa). Una carpeta con ruta **absoluta manda sobre `base`**: sacar *una* a otro disco no arrastra a las demás. Las carpetas se crean solas si no existen.

| Clave | Vacío (por defecto) | Uso |
|---|---|---|
| `base` | `<programa>` | Casa común de las cuatro de abajo. |
| `original` | `<base>\Original` | Vídeos de entrada. |
| `proceso` | `<base>\Proceso` | Jobs, lock y temporales. |
| `convertido` | `<base>\Convertido` | Salida. |
| `logs` | `<base>\logs` | Transcript de las ejecuciones. |

```json
"paths": {
  "base": "E:\\Media\\ConvertVideo",
  "convertido": "\\\\nas\\peliculas\\listo"
}
```

Con eso, la entrada, los temporales y los logs viven en `E:\Media\ConvertVideo\…` y **solo** la salida va al NAS. Como el `.job.json` guarda la ruta del archivo, mover las carpetas con trabajo a medias no es buena idea: termina o limpia la cola antes.

> Dos cosas **no** siguen a `paths`: la carpeta `tools\` (los binarios son del programa, no del material) y `<config>.gui.json` (el estado de las ventanas y la caché), que va **junto al config en uso** (ver [`gui`](#gui--apariencia-de-las-ventanas)). Y ojo con el reparto entre varios equipos: si `base` apunta a un share de red compartido, cada máquina verá la misma cola y el **lock atómico** de `Proceso\` es justo lo que evita que dos workers cojan el mismo archivo.

## `profiles` — perfiles de codificación propios

Array **opcional** de perfiles que se **añaden** a los de serie en el menú *USAR PERFIL* (numerados **a continuación** de ellos); no los sustituyen. Cada objeto usa los campos de un perfil en `camelCase`, todos opcionales:

```json
"profiles": [
  { "label": "Anime 1080p", "videoEncoder": "libx265", "crf": 18, "changeSize": "1920:-2" },
  { "videoEncoder": "hevc_nvenc", "videoProfile": "main10", "videoLevel": "5", "qmin": 1, "qmax": 20, "detectBorder": true },
  { "label": "Auto 1080p", "videoEncoder": "auto", "maxWidth": 1920 }
]
```

| Clave | Ejemplo | Uso |
|---|---|---|
| `label` | `"Anime 1080p"` | Texto del menú. Si se omite, se genera un resumen automático. |
| `videoEncoder` | `"libx265"` | `copy` / `hevc_nvenc` / `libx265` / `h264_nvenc` / `libx264` / `libsvtav1` (AV1 CPU, validado) / `av1_nvenc` (AV1 GPU, RTX 40+, **`[SIN PROBAR]`**) / **`auto`**. Con **`"auto"`** el mejor encoder del equipo se resuelve al **preparar** (igual que la opción `A` del menú: sonda de GPU + filtros `encode.video.auto.gpuOnly`/`maxCodec` + control de tasa de `encode.video.auto`), conservando el resto de campos del perfil; el encoder concreto queda congelado en el `.job.json`. En un perfil `auto` **no** hace falta fijar `qmin`/`qmax`/`crf`/`videoProfile`/`videoLevel` (los pone el auto). Ver [ref-perfiles.md](ref-perfiles.md#videoencoder-auto-en-un-perfil-propio). |
| `videoProfile` / `videoLevel` | `"main10"` / `"5"` | `-profile:v` / `-level:v`. |
| `qmin` / `qmax` | `1` / `20` | NVENC. Ausentes = calidad automática. |
| `crf` | `18` | CPU (libx264/libx265). |
| `detectBorder` | `true` | Detección de bordes por archivo. |
| `changeSize` | `"1920:-2"` | `scale=` (altura `-2` = automática **par**). Escala al ancho dado; por defecto **también amplía** salvo que se ponga `noUpscale: true` (ver abajo). Se usa `-2` y **no** `-1` porque `-1` puede dar una altura **impar** (sobre todo combinado con recorte de bordes) y 4:2:0 exige dimensiones pares → la codificación en **CPU** (libx264/libx265) abortaría; `-2` redondea a par. |
| `noUpscale` | `false` | Si `true`, `changeSize` **solo reduce**: cuando el origen ya es ≤ el destino **no** se reescala (se mantiene el tamaño original, no se amplía). En el menú el perfil se muestra como **`RESIZE<= 1920:-2`**. Los perfiles de serie con `RESIZE 1920:-2` lo llevan a `true`. |
| `maxWidth` | `1920` | Reduce a ese ancho **solo si el vídeo es mayor** (manteniendo aspecto; no amplía). Alternativa a `changeSize` (si están los dos, manda `changeSize`). Se compara contra el **ancho mostrado** (`almacenado × SAR`), no el almacenado: en vídeo **anamórfico** (SAR ≠ 1, p. ej. un `1920` que se ve a `2538`) el tope actúa sobre lo que realmente se ve, y el reescalado conserva el aspecto (DAR) del original. Ver [ref-perfiles.md](ref-perfiles.md) y la nota de vídeo anamórfico en [ref-gotchas.md](ref-gotchas.md). |
| `audioEncoder` / `audioCodec` / `audioBitrate` / `audioHz` | `"aac_coder"` / `"aac"` / `"192k"` / `44100` | Audio. `audioCodec` = codec de salida al recodificar (`aac`/`ac3`/`eac3`/`libmp3lame`/`flac`/`libopus`). Ver [explica-audio.md](explica-audio.md). |

**No hace falta escribirlos a mano**: se crean y se mantienen desde el programa — *setup → Configuración → Perfiles* (ventana y consola; ahí también se **duplica** uno de serie para partir de él), el botón *Guardar como perfil* al ajustar un perfil en la cola, o la pregunta del perfil Custom de consola al terminarlo. Se escribe **solo lo que tiene valor** (un campo ausente sigue cayendo al global de `encode.*`) y el `label` es lo que identifica al perfil para editarlo o borrarlo. Detalle en [ref-perfiles.md](ref-perfiles.md#crearlos-desde-el-programa-sin-tocar-el-json). El editor navegable de `config.json` los **muestra** pero no los edita (es un array de objetos).

## `defaultProfile` — el perfil que sale marcado al preparar

Cuál de los perfiles aparece **ya elegido** al abrir el diálogo de perfil (ventana) o el menú *USAR PERFIL* (consola), donde además se marca con un **`*`** y se acepta con **ENTER**. Admite tres formas:

| Valor | Qué elige |
| --- | --- |
| `"Auto"` (por defecto) | *Auto*: el mejor encoder de **este** equipo (GPU si puede, si no CPU). |
| `"Perfil 3"` | El perfil **de serie** número 3, con la misma numeración del menú. |
| `"Series 1080p (CPU)"` | El perfil **propio** de [`profiles`](#profiles--perfiles-de-codificación-propios) con ese `label`. |

Lo que no se reconozca —un perfil propio que se borró, un número que ya no existe— cae en *Auto*, que es como se comportaba antes de que esta clave existiera. **No hace falta escribirlo a mano**: se elige en *setup → Configuración → Perfiles* (botón *Predeterminado* en la ventana, o la opción del mismo nombre en consola), y se lee del **fichero**, así que cambiarlo vale sin reiniciar.

## Fichero de config alternativo (`-Config`)

`Convert.cmd` y `setup.cmd` aceptan `-Config <ruta>` para usar/editar **otro** fichero de configuración en vez del de por defecto (ruta absoluta o relativa al directorio actual). Útil para mantener varios juegos de ajustes/perfiles:

```bat
Convert.cmd -Config perfiles\anime.json
setup.cmd   -Config perfiles\anime.json
```

Las ventanas de worker extra heredan el mismo `-Config`. Si la ruta no existe, se avisa y se usan los valores por defecto.

Sin `-Config`, **setup pregunta** con cuál trabajar en vez de dar por hecho el `config.json`: la misma lista en consola y en ventana (ver [ref-setup.md](ref-setup.md)).
