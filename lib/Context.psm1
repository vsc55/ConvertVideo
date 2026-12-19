<#
    Context.psm1 - Contexto de ejecucion (rutas, herramientas y opciones desde config.json)
    y helpers de contexto (idiomas, parseo de numeros invariante).
#>

function Get-CvVersion {
    <# Version del proyecto (fuente unica; la usan Convert.ps1 y setup.ps1). #>
    '4.7.7'
}

function Get-CvAppName {
    <# Nombre del proyecto/aplicacion (fuente unica: titulos de ventana, cabecera). #>
    'ConvertVideo'
}

function Get-CvStartupPrefs {
    <#
        Lo que hay que saber ANTES de elegir con que configuracion se va a trabajar -o sea, antes de
        que exista $ctx-: en que IDIOMA se pregunta y con que TECLA se fuerza la pregunta. Sale del
        config por defecto (o del que se diga con -Path).

        Sin montar contexto a proposito: New-CvContext crea de paso las carpetas de trabajo, y aqui
        todavia no se sabe si ese config es el que se va a usar; crearle las carpetas a uno que a lo
        mejor ni se elige es justo lo que dejaba Original\ y compania por ahi sembradas.

        Devuelve @{ Language; AskConfigKey; SingleInstance; Splash; SplashTimeoutSec; Theme; TestScreen;
        TestScreenNumber }, ya resueltos contra sus catalogos.
    #>
    param([Parameter(Mandatory)][string]$Root, [string]$Path = '')
    $cfg  = Get-CvConfig -Root $Root -Path $Path
    $def  = Get-CvConfigDefaults
    $lang = "$($cfg.ui.language)"
    [pscustomobject]@{
        Language     = $(if ([string]::IsNullOrWhiteSpace($lang)) { 'auto' } else { $lang })
        AskConfigKey = (Resolve-CvOneOf "$($cfg.gui.askConfigKey)" @(@(Get-CvAskConfigKeys) | ForEach-Object { "$($_.Value)" }) "$($def.gui.askConfigKey)")
        # Una sola cola por instalacion (gui.singleInstance): hay que saberlo ANTES de preguntar la
        # config, porque si ya hay una abierta lo que toca es traerla, no preguntar nada.
        SingleInstance = $(if ($null -ne $cfg.gui.singleInstance) { [bool]$cfg.gui.singleInstance } else { [bool]$def.gui.singleInstance })
        # La pantalla de arranque de la cola (gui.splash): sale ANTES de cargar casi nada, asi que
        # tambien se decide aqui.
        Splash         = $(if ($null -ne $cfg.gui.splash) { [bool]$cfg.gui.splash } else { [bool]$def.gui.splash })
        # Y con que tema (gui.theme, sin resolver: 'system' se resuelve con Resolve-CvGuiTheme).
        Theme          = (Resolve-CvOneOf "$($cfg.gui.theme)" @(@(Get-CvGuiThemes) | ForEach-Object { "$($_.Value)" }) "$($def.gui.theme)")
        SplashTimeoutSec = $(if ([int]$cfg.gui.splashTimeoutSec -ge 5) { [int]$cfg.gui.splashTimeoutSec } else { [int]$def.gui.splashTimeoutSec })
        # Donde salen las ventanas de las PRUEBAS (gui.testScreen): lo leen las baterias y las capturas
        # antes de abrir ninguna, sin contexto (ver Set-CvGuiTestScreen).
        TestScreen       = (Resolve-CvOneOf "$($cfg.gui.testScreen)" @(@(Get-CvGuiTestScreens) | ForEach-Object { "$($_.Value)" }) "$($def.gui.testScreen)")
        TestScreenNumber = [Math]::Max(0, [int]$cfg.gui.testScreenNumber)
    }
}

function Start-CvSession {
    <#
        Arranque COMUN de Convert.ps1 y setup.ps1 (evita duplicar la secuencia y desincronizar el
        orden): resuelve el -Config (avisa si la ruta indicada no existe), crea el contexto, fija las
        marcas ASCII, arranca el transcript y aplica apariencia (titulo = "<AppName> <Version><Suffix>")
        y cabecera. Devuelve @{ Context; ConfigPath; LogFile }. El bootstrap (encoding + Import-Module)
        se queda en cada script por ser previo a que existan estas funciones.
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Config = '',        # argumento -Config (vacio = Root\config.json)
        [string]$TitleSuffix = '',   # p. ej. ' - Setup' para el titulo de ventana
        [string]$Subtitle = '',      # subtitulo de la cabecera (p. ej. 'Setup')
        [string]$LogPrefix = 'app'   # prefijo del fichero de transcript en logs\
    )
    $cfgPath = Resolve-CvConfigPathArg -Root $Root -Config $Config
    if (-not [string]::IsNullOrWhiteSpace($Config) -and -not (Test-Path -LiteralPath $cfgPath)) {
        Write-Host (Get-CvText -Key 'ctx.cfg.noexiste' -Values @($cfgPath)) -ForegroundColor Yellow
    }
    $ctx = New-CvContext -Root $Root -ConfigPath $cfgPath
    # El idioma, lo PRIMERO: de aqui en adelante ya se escribe texto (la cabecera, los avisos), y
    # va en la SESION y no en $ctx por lo mismo que el tema (ver I18n.psm1).
    [void](Set-CvLanguage -Lang "$($ctx.Language)")
    Set-CvMarkStyle -Ascii $ctx.AsciiMarks     # [OK]/[ERROR] en vez de simbolos si console.asciiMarks
    Set-CvSepWidth -Width $ctx.SepWidth         # ancho de los separadores de seccion (config console.sepWidth)
    Set-CvProgressBarWidth -Width $ctx.ProgressBarWidth   # ancho de la barra de progreso (config console.progressBarWidth)
    Set-CvPromptStopOnType -Value $ctx.PromptStopOnType   # auto-timeout: desactivar al teclear (behavior.promptTimeoutStopOnType)
    $log = Start-CvLog -Context $ctx -Prefix $LogPrefix   # transcript a logs\ (antes de pintar, para capturarlo)
    # Un config que no se pudo leer: se sigue con los valores de serie, pero que quede en el LOG (un
    # worker de la cola no tiene consola a la vista).
    $cfgErr = Get-CvConfigLoadError
    if ($cfgErr -ne '') { Write-CvLog 'GLOBAL' (Get-CvText -Key 'ctx.cfg.roto' -Values @($cfgErr)) }
    Set-CvAppearance -Context $ctx -Title ("{0} {1}{2}" -f $ctx.AppName, $ctx.Version, $TitleSuffix)
    Show-CvHeader -Context $ctx -Subtitle $Subtitle
    [pscustomobject]@{
        Context    = $ctx
        ConfigPath = $cfgPath
        LogFile    = $log
    }
}

function Get-CvScriptDir {
    <# La carpeta de los scripts del programa (Convert.ps1, setup.ps1...): <raiz>\bin. #>
    param([Parameter(Mandatory)][string]$Root)
    return (Join-Path $Root 'bin')
}

function Get-CvScriptPath {
    <#
        La ruta de UNO de los scripts del programa. Fuente unica: quien abre un proceso -la cola
        lanzando un worker (Convert.ps1 -WorkerOnly), la ventana de setup lanzando setup.ps1 -Task,
        las baterias montando su root de mentira- pregunta aqui en vez de escribir 'bin' por su
        cuenta. Asi mover la carpeta es cambiar una linea y no salir a buscar por todo el repo.
    #>
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Name)
    return (Join-Path (Get-CvScriptDir -Root $Root) $Name)
}

function Get-CvWorkDirs {
    <# Unica fuente de verdad de las carpetas de trabajo del proyecto (crear/comprobar). #>
    param([Parameter(Mandatory)]$Context)
    @($Context.Original, $Context.Proceso, $Context.Convertido, $Context.Tools, $Context.Logs)
}

function Resolve-CvPathBase {
    <#
        PURO. La CASA COMUN de las carpetas de trabajo (config 'paths.base'):
        - vacio          -> la carpeta del programa ($Root), que es como ha funcionado siempre.
        - ruta absoluta  -> se usa tal cual (otro disco, un share de red...).
        - ruta relativa  -> relativa a la carpeta del programa.

        De aqui cuelgan Original\, Proceso\, Convertido\ y logs\ salvo que alguna se saque por su
        cuenta con su propia clave (Resolve-CvPath). NO afecta a tools\: los binarios son del
        programa, no del material.
    #>
    param([string]$Root, [string]$Base = '')
    if ([string]::IsNullOrWhiteSpace($Base)) { return $Root }
    if ([System.IO.Path]::IsPathRooted($Base)) { return $Base }
    return (Join-Path $Root $Base)
}

function Resolve-CvPath {
    <#
        Resuelve UNA carpeta de trabajo desde config.json (seccion 'paths'). -Base es la casa comun
        ya resuelta (Resolve-CvPathBase), que con 'paths.base' vacio es la carpeta del programa:
        - vacio       -> por defecto dentro de la base ($Base\<DefaultName>).
        - ruta absoluta (C:\..., D:\..., \\servidor\...) -> se usa tal cual, se ponga lo que se
          ponga en 'base': sacar UNA carpeta a otro disco no tiene por que mover las demas.
        - ruta relativa -> relativa a la base.
    #>
    param([string]$Base, [string]$Configured, [string]$DefaultName)
    if ([string]::IsNullOrWhiteSpace($Configured)) { return (Join-Path $Base $DefaultName) }
    if ([System.IO.Path]::IsPathRooted($Configured)) { return $Configured }
    return (Join-Path $Base $Configured)
}


function New-CvContext {
    <# Crea el objeto de contexto con rutas, herramientas y opciones (de config.json). #>
    param(
        [Parameter(Mandatory)][string]$Root,
        # Ruta explicita al config (parametro -Config de Convert/setup). Vacio = Root\config.json.
        [string]$ConfigPath = ''
    )

    $cfgFile = if ([string]::IsNullOrWhiteSpace($ConfigPath)) { Get-CvDefaultConfigPath -Root $Root } else { $ConfigPath }
    $cfg = Get-CvConfig -Root $Root -Path $cfgFile
    # La salida de audio global en vigor, para los perfiles que no la fijan (Get-CvActiveEncodeAudio).
    Set-CvActiveEncodeAudio -Audio $cfg.encode.audio
    # Defaults (fuente unica): se usan como fallback cuando un valor de $cfg es INVALIDO (no cuando
    # falta, que ya lo cubre la fusion de Get-CvConfig). Asi los numeros/opciones por defecto viven
    # SOLO en Get-CvConfigDefaults y no se re-hardcodean aqui.
    $def = Get-CvConfigDefaults
    $plat  = Get-CvPlatform
    $ffSel = "$($cfg.downloads.ffmpeg.selected)"
    $agSel = "$($cfg.downloads.aacgain.selected)"
    # La casa comun de las carpetas de trabajo, una vez (paths.base).
    $baseDir = Resolve-CvPathBase -Root $Root -Base "$($cfg.paths.base)"

    $ctx = [pscustomobject]@{
        Root           = $Root
        # Fichero de config en uso (Root\config.json por defecto, o el pasado con -Config).
        ConfigPath     = $cfgFile
        Version        = Get-CvVersion
        AppName        = Get-CvAppName
        # Carpetas de trabajo (configurables en config.json 'paths'; vacio = junto al programa).
        # Las cuatro cuelgan de la CASA COMUN (paths.base; vacia = la carpeta del programa, o sea
        # como ha funcionado siempre), y cada una puede salirse de ahi con su propia clave.
        Base           = $baseDir
        Original       = Resolve-CvPath $baseDir "$($cfg.paths.original)"   'Original'
        Proceso        = Resolve-CvPath $baseDir "$($cfg.paths.proceso)"    'Proceso'
        Convertido     = Resolve-CvPath $baseDir "$($cfg.paths.convertido)" 'Convertido'
        Logs           = Resolve-CvPath $baseDir "$($cfg.paths.logs)"       'logs'
        Tools          = Join-Path $Root 'tools'
        # Rutas de herramientas: las rellena New-CvToolContext mas abajo (fuente unica de
        # los nombres de exe), apuntando a la version 'selected'.
        FFmpeg         = $null
        FFprobe        = $null
        FFplay         = $null
        AacGain        = $null
        FFmpegVersion  = $ffSel
        AacGainVersion = $agSel
        Platform       = $plat
        Downloads      = $cfg.downloads
        VolumeMethod   = "$($cfg.encode.audio.volume.method)"
        # Pico objetivo (dBFS) del metodo 'peak'; se limita a <= 0 (positivo recortaria).
        PeakTarget     = [Math]::Min(0.0, [double]$cfg.encode.audio.volume.peakTarget)
        LoudnormI      = $cfg.encode.audio.volume.loudnorm.I
        LoudnormTP     = $cfg.encode.audio.volume.loudnorm.TP
        LoudnormLRA    = $cfg.encode.audio.volume.loudnorm.LRA
        OutExt         = "$($cfg.encode.outputExtension)"
        Threads        = [int]$cfg.encode.threads
        Fps            = "$($cfg.encode.video.fps)"
        # Forzar el fps de salida (-r). $true = como hasta ahora; $false = conserva el fps de origen.
        ForceFps       = [bool]$cfg.encode.video.forceFps
        # 2-pass de NVENC (-multipass): 'off'|'qres'|'fullres'. Solo lo usan los encoders NVENC.
        Multipass      = (Resolve-CvOneOf "$($cfg.encode.video.multipass)" @('off','qres','fullres') "$($def.encode.video.multipass)")
        # Tone-mapping HDR->SDR (BT.709): 'auto' = solo si el origen es HDR; 'off' = nunca.
        TonemapHdr     = (Resolve-CvOneOf "$($cfg.encode.video.tonemapHdr)" @(Get-CvTonemapHdrModes | ForEach-Object { $_.Value }) "$($def.encode.video.tonemapHdr)")
        # Curva de tone-mapping de libplacebo (config encode.video.tonemapCurve); si viene vacia, el
        # default de config. La consume Get-CvVideoFilterChain al construir el filtro libplacebo.
        TonemapCurve    = $(if ("$($cfg.encode.video.tonemapCurve)" -ne '') { "$($cfg.encode.video.tonemapCurve)" } else { "$($def.encode.video.tonemapCurve)" })
        # Video anamorfico (SAR!=1): 'keep' = conserva SAR; 'square'/'squareheight' = cuadra a pixeles
        # cuadrados (fijando ancho/alto). Lo consume Get-CvResize al decidir el reescalado.
        Anamorphic     = (Resolve-CvOneOf "$($cfg.encode.video.anamorphic)" @(Get-CvAnamorphicModes | ForEach-Object { $_.Value }) "$($def.encode.video.anamorphic)")
        # Tuning del encoder de video (fuente unica encode.video.tuning; lo consume Get-VideoArgs):
        # preset por familia, rc-lookahead (NVENC), refs (x264/x265) y tier (hevc_nvenc).
        PresetNvenc    = "$($cfg.encode.video.tuning.presetNvenc)"
        PresetX26x     = "$($cfg.encode.video.tuning.presetX26x)"
        PresetSvtav1   = "$($cfg.encode.video.tuning.presetSvtav1)"
        PresetAv1Nvenc = "$($cfg.encode.video.tuning.presetAv1Nvenc)"
        RcLookahead    = [int]$cfg.encode.video.tuning.rcLookahead
        Refs           = [int]$cfg.encode.video.tuning.refs
        Tier           = "$($cfg.encode.video.tuning.tier)"
        # Downmix 5.1->estereo: 'dialogue' = voz reforzada (pan); 'default' = downmix estandar.
        DownmixMode    = (Resolve-CvOneOf "$($cfg.encode.audio.downmixMode)" @('default','dialogue') "$($def.encode.audio.downmixMode)")
        # Pesos del downmix 'dialogue' (center/front/surround); el pan se construye de estos valores.
        # Del JSON llegan como numero; el cast [double] de PowerShell es invariante de locale. Con la
        # clave ausente (null) se usa el default de Get-CvDefaultDownmixCoeffs (fuente unica de los
        # numeros, sin repetirlos aqui). El LFE siempre se descarta.
        DownmixCoeffs  = $(
            $d = Get-CvDefaultDownmixCoeffs
            @{
                Center   = $(if ($null -ne $cfg.encode.audio.downmixCoeffs.center)   { [double]$cfg.encode.audio.downmixCoeffs.center }   else { $d.Center })
                Front    = $(if ($null -ne $cfg.encode.audio.downmixCoeffs.front)    { [double]$cfg.encode.audio.downmixCoeffs.front }    else { $d.Front })
                Surround = $(if ($null -ne $cfg.encode.audio.downmixCoeffs.surround) { [double]$cfg.encode.audio.downmixCoeffs.surround } else { $d.Surround })
            }
        )
        # Coder del encoder AAC nativo (twoloop = mayor calidad). Fuente unica encode.audio.aacCoder.
        AacCoder       = "$($cfg.encode.audio.aacCoder)"
        DefaultAudioHz = [int]$cfg.encode.audio.hz
        BorderStart    = [int]$cfg.encode.video.border.start
        BorderDur      = [int]$cfg.encode.video.border.duration
        # Nº de puntos del video donde se escanean bordes (1 = solo al inicio, clasico).
        BorderSamples  = [int]$cfg.encode.video.border.samples
        # % de votos que debe alcanzar el recorte mas votado para aceptarse sin preguntar (0-100).
        BorderAutoAcceptPct = [Math]::Min(100, [Math]::Max(0, [int]$cfg.encode.video.border.autoAcceptPct))
        # Margen minimo de votos del mas votado sobre el 2o para auto-aceptar (ademas del %).
        BorderAutoAcceptMargin = [Math]::Max(0, [int]$cfg.encode.video.border.autoAcceptMinMargin)
        # Modo DetectBorder='auto': puntos/seg del pre-escaneo y reduccion minima (%) para tomar el
        # recorte como barras reales (por debajo = ruido de borde -> no recorta).
        BorderAutoSamples = [Math]::Max(1, [int]$cfg.encode.video.border.autoSamples)
        # Tope de recorte que el modo 'auto' se atreve a aplicar solo (% de ancho o alto); por
        # encima, Resolve-CvCropAutoDecision lo propone pero pide confirmacion.
        BorderAutoMaxCropPct = [Math]::Min(100, [Math]::Max(1, [int]$cfg.encode.video.border.autoMaxCropPct))
        BorderAutoDuration = [Math]::Max(1, [int]$cfg.encode.video.border.autoDuration)
        BorderMinCropPct  = [Math]::Max(0.0, [double]$cfg.encode.video.border.minCropPct)
        # Lo que NO se mira al buscar bordes, segun el tipo de video (Resolve-CvBorderZone).
        BorderEndSkip     = [Math]::Max(0, [int]$cfg.encode.video.border.endSkip)
        BorderFilmMinutes = [Math]::Max(1, [int]$cfg.encode.video.border.filmMinutes)
        BorderStartFilm   = [Math]::Max(0, [int]$cfg.encode.video.border.startFilm)
        BorderEndSkipFilm = [Math]::Max(0, [int]$cfg.encode.video.border.endSkipFilm)
        BorderAutoSkipFactor = [Math]::Max(1.0, [double]$cfg.encode.video.border.autoSkipFactor)   # 0.0 (no 0) para forzar el overload double y no truncar un valor fraccionario
        # Previsualizacion ffplay: inicio (0 = principio) y duracion de la muestra (0 = sin limite).
        PreviewStart   = [Math]::Max(0, [int]$cfg.preview.start)
        PreviewSeconds = [Math]::Max(0, [int]$cfg.preview.seconds)
        # Tope (seg) de cada preview de la comparacion A/B de sincronia (Show-CvSyncPreview); 0 = SIN
        # limite (reproduce la fuente directa hasta el final o hasta q/ESC), como preview.seconds.
        PreviewSyncSeconds = [Math]::Max(0, [int]$cfg.preview.syncSeconds)
        # Con que se REPRODUCE un video entero desde la cola (el original o el ya convertido);
        # las previews de PREPARAR siguen siendo siempre ffplay con sus filtros.
        PreviewPlayer     = (Resolve-CvOneOf "$($cfg.preview.player)" @(@(Get-CvPlayerModes) | ForEach-Object { "$($_.Value)" }) "$($def.preview.player)")
        PreviewPlayerExe  = "$($cfg.preview.playerExe)"
        # Como abrir el .srt al ver el texto de un subtitulo ('V N'): modo (start/win/external) y, para
        # 'external', el .exe. Se normalizan al usarse (Resolve-CvSubtitleOpen): '' -> start, 'ventana' -> win.
        SubtitleEditor    = "$($cfg.preview.subtitleEditor)"
        SubtitleEditorExe = "$($cfg.preview.subtitleEditorExe)"
        # Horas que se guardan los subtitulos sacados para verlos (ver preview.subtitleTempHours).
        SubtitleTempHours = [Math]::Max(0, [int]$cfg.preview.subtitleTempHours)
        AudioLangs     = @($cfg.languages.audio)
        SubLangs       = @($cfg.languages.subtitle)
        # debug: desde config.json (seccion 'debug') o creando el marcador 'debug_on' (cualquiera lo
        # activa). DebugPausePerCommand: en debug, pedir ENTER antes de cada comando de ffmpeg (lo usa
        # Exec); solo aplica si Debug esta activo.
        Debug          = ([bool]$cfg.debug.enabled -or (Test-Path (Join-Path $Root 'debug_on')))
        DebugPausePerCommand = [bool]$cfg.debug.pausePerCommand
        # cleanTemps/separateWindow salen de config.json; los marcadores 'keep_temp' y
        # 'same_window' los desactivan sobre la marcha sin editar el json.
        CleanTemps     = ([bool]$cfg.behavior.cleanTemps     -and -not (Test-Path (Join-Path $Root 'keep_temp')))
        SeparateWindow = ([bool]$cfg.behavior.separateWindow -and -not (Test-Path (Join-Path $Root 'same_window')))
        LockClose      = [bool]$cfg.behavior.lockCloseButton
        # Workers en paralelo por defecto al terminar PREPARAR (esta ventana + N-1 nuevas).
        Workers        = [int]$cfg.behavior.workers
        # Reintentos por archivo cuando la codificacion falla (antes de abandonarlo).
        Retries        = [int]$cfg.behavior.retries
        # Espera maxima por el turno de instalar una herramienta (ver behavior.installLockWaitSec).
        InstallLockWaitSec = $(if ([int]$cfg.behavior.installLockWaitSec -ge 1) { [int]$cfg.behavior.installLockWaitSec } else { [int]$def.behavior.installLockWaitSec })
        # Desatendido, solo se instalan herramientas con SHA256 en el catalogo (ver behavior.requireHashUnattended).
        RequireHashUnattended = [bool]$cfg.behavior.requireHashUnattended
        # Marcas/avisos en ASCII puro ([OK]/[ERROR]) en vez de simbolos/badge (consolas sin glifos).
        AsciiMarks     = [bool]$cfg.console.asciiMarks
        # Progreso inline (% + ETA) en los pasos largos de recodificacion en vez de ventana aparte.
        Progress       = [bool]$cfg.behavior.progress
        # Timeout de inactividad (seg) en las preguntas simples de PREPARAR: mapa {tipo -> segundos}
        # normalizado desde behavior.promptTimeout. 'default' es el generico; los tipos con -1 heredan
        # de 'default'. Lo resuelve Get-CvPromptTimeout $Context <tipo>. Tolera el formato antiguo
        # (escalar) tratandolo como el generico. 0 = desactivado.
        PromptTimeouts = (ConvertTo-CvPromptTimeouts $cfg.behavior.promptTimeout)
        # Al teclear en una pregunta con auto: $true desactiva el auto (solo ENTER); $false = clasico.
        PromptStopOnType = [bool]$cfg.behavior.promptTimeoutStopOnType
        # Modo pruebas: limite de codificacion por archivo en SEGUNDOS (0 = off = archivo completo).
        # Se activa por config (test.enabled) o con el marcador 'test_on'; los minutos salen de
        # test.minutes (>=1). Lo consumen Invoke-VideoRun/Invoke-AudioRun/Invoke-Multiplex (-t).
        TestLimit      = $(if (([bool]$cfg.test.enabled) -or (Test-Path (Join-Path $Root 'test_on'))) {
                              [int]([Math]::Max(1, [int]$cfg.test.minutes) * 60)
                          } else { 0 })
        # Sincronia con el filtro 'adelay' en una pasada (combinada con el volumen), sin WAV intermedio.
        # $true (por defecto) = adelay; $false = metodo clasico (WAV). Config encode.syncAdelay. Lo
        # consume Invoke-AudioRun.
        SyncAdelay     = [bool]$cfg.encode.audio.syncAdelay
        # La pista de audio recodificada empieza en el 0 del archivo (silencio delante si en el origen
        # empezaba tarde). Config encode.audio.alignStart; lo consume Get-CvAudioAlignFilter (las dos rutas).
        AudioAlignStart = [bool]$cfg.encode.audio.alignStart
        # BETA: activador del downmix 'dialogue' (voz reforzada). Doble llave: DownmixMode='dialogue'
        # fija el modo, pero solo refuerza la voz si BetaDownmix. Config test.betaDownmix; lo usa
        # Invoke-AudioRun junto con DownmixMode.
        BetaDownmix    = [bool]$cfg.test.betaDownmix
        # BETA: copiar el video de un AVI con fotogramas B pasandolo por mkvmerge (exacto) en vez de
        # evitar la copia o perder fotogramas con genpts. Config test.betaMkvmergeAvi; lo usan
        # Resolve-CvVideoCopySource y el worker (Invoke-CvMkvmergeVideo).
        BetaMkvmergeAvi = [bool]$cfg.test.betaMkvmergeAvi
        # RC: ejecucion en UNA sola pasada de ffmpeg (audio+video+mux fundidos). Config encode.onePass;
        # lo consumen Test-CvOnePassEligible/Invoke-CvOnePass (lib/OnePass.psm1) desde el worker. ACTIVADO
        # de serie, pero solo se aplica donde es elegible (encode+encode, adelay, loudnorm/peak, sin HDR):
        # el resto sigue yendo por etapas. En observacion mientras el log lo marque [rc].
        OnePass        = [bool]$cfg.encode.onePass
        # Multipista de audio (conservar varias pistas del idioma preferido + elegir la default).
        # Toggle encode.multiAudio ($true por defecto). Lo consumen Invoke-AudioAsk (seleccion) y el
        # worker/Multiplex (varias pistas). Con $false = monopista (elige una).
        MultiAudio     = [bool]$cfg.encode.audio.multiAudio
        # Filtros del perfil Auto (opcion A de USAR PERFIL). AutoGpuOnly: Auto solo considera encoders
        # GPU. AutoMaxCodec: tope de codec ('' sin tope | h264 | h265 | av1). Los consume New-CvAutoProfile.
        AutoGpuOnly    = [bool]$cfg.encode.video.auto.gpuOnly
        AutoMaxCodec   = (Resolve-CvOneOf "$($cfg.encode.video.auto.maxCodec)" @(Get-CvMaxCodecOptions | ForEach-Object { $_.Value }) '')
        # Control de tasa del perfil Auto (fuente unica en config.json encode.auto; lo consume
        # Get-CvAutoRate): CRF para CPU (H.26x / AV1), Qmin/Qmax + level para NVENC.
        AutoCrf        = [int]$cfg.encode.video.auto.crf
        AutoCrfAv1     = [int]$cfg.encode.video.auto.crfAv1
        AutoQmin       = [int]$cfg.encode.video.auto.qmin
        AutoQmax       = [int]$cfg.encode.video.auto.qmax
        AutoLevel      = "$($cfg.encode.video.auto.level)"
        # Control de calidad de la salida vs origen tras codificar: off | ssim | vmaf. Lo consume el
        # worker (Measure-CvQuality) tras un encode con exito (no en 'copy').
        # Recodificar que ENGORDA: quedarse con la pista original (ver encode.video.keepOriginalIfBigger).
        KeepOriginal      = [bool]$cfg.encode.video.keepOriginalIfBigger
        KeepOriginalRatio = $(
            $kr = [double]$cfg.encode.video.keepOriginalRatio
            if ($kr -gt 0) { $kr } else { [double]$def.encode.video.keepOriginalRatio }
        )
        # Copiar el video desde una fuente sin pts (AVI): formatos a los que se le rellenan
        # (-fflags +genpts) y codecs con los que, si llevan fotogramas B, eso pierde fotogramas.
        # Config encode.video.copyGenPtsFormats / copyLossyCodecs; lo usa Resolve-CvVideoCopySource.
        CopyGenPtsFormats = @(@($cfg.encode.video.copyGenPtsFormats) | ForEach-Object { "$_".Trim().ToLower() } | Where-Object { $_ -ne '' })
        CopyLossyCodecs   = @(@($cfg.encode.video.copyLossyCodecs) | ForEach-Object { "$_".Trim().ToLower() } | Where-Object { $_ -ne '' })
        QualityCheck   = (Resolve-CvOneOf "$($cfg.encode.video.qualityCheck)" @(Get-CvQualityCheckModes | ForEach-Object { $_.Value }) 'off')
        # Umbral (seg) para detectar audio adelantado (acaba antes que el video); 0 = off. Lo usa
        # Invoke-AudioAsk para avisar/preguntar el retardo. Ver encode.audioSyncThreshold.
        AudioSyncThreshold = [double]([Math]::Max(0.0, [double]$cfg.encode.audio.syncThreshold))
        AudioSyncMaxAhead  = [double]([Math]::Max(0.0, [double]$cfg.encode.audio.syncMaxAhead))
        AudioSyncCrossCheck   = [bool]$cfg.encode.audio.syncCrossCheck
        AudioSyncCrossPoints  = [int]([Math]::Max(0, [int]$cfg.encode.audio.syncCrossPoints))
        AudioSyncCrossWindow  = [double]([Math]::Max(5.0, [double]$cfg.encode.audio.syncCrossWindow))
        AudioSyncCrossMinCorr = [double]([Math]::Min(1.0, [Math]::Max(0.0, [double]$cfg.encode.audio.syncCrossMinCorr)))
        # Conservar el titulo del audio de origen en la salida (false = titulo en blanco). Lo aplica
        # Invoke-Multiplex leyendo el titulo del origen por el indice de cada pista.
        AudioKeepTitle = [bool]$cfg.encode.audio.keepTitle
        # Tipos de subtitulo (por codec) a convertir a SRT (encode.subtitles.toSrt); en minusculas para
        # comparar sin distinguir mayusculas. El WEBVTT ilegible de un MKV se rescata con mkvextract.
        SubtitlesToSrt = @($(if ($cfg.encode.subtitles -and $null -ne $cfg.encode.subtitles.toSrt) { @($cfg.encode.subtitles.toSrt) | ForEach-Object { "$_".ToLower() } } else { @() }))
        # Idioma por defecto del fallback de subtitulos (encode.subtitles.defaultLang); '' = mantener el
        # del subtitulo elegido. En minusculas.
        SubtitlesDefaultLang = "$(if ($cfg.encode.subtitles) { $cfg.encode.subtitles.defaultLang })".ToLower()
        # Descartar al preparar las pistas de subtitulo vacias (encode.subtitles.dropEmpty).
        SubtitlesDropEmpty = [bool]$cfg.encode.subtitles.dropEmpty
        # log: transcript de la ejecucion a logs\; el marcador 'no_log' lo desactiva.
        Log            = ([bool]$cfg.behavior.log -and -not (Test-Path (Join-Path $Root 'no_log')))
        # Postproceso: limpiar las etiquetas DURATION del MKV con mkvpropedit.
        # MkvPropEdit lo rellena New-CvToolContext: override de config o la version descargada.
        StripTags           = [bool]$cfg.postprocess.stripTags
        MkvPropEditOverride = "$($cfg.postprocess.mkvpropedit)"
        MkvPropEdit         = ''
        # mkvextract (misma version de mkvtoolnix): rescata subtitulos que ffmpeg no puede leer.
        MkvExtract          = ''
        # mkvmerge (beta test.betaMkvmergeAvi): opcional de mkvtoolnix, misma carpeta. '' = no se sabe.
        MkvMerge            = ''
        # Conservacion de adjuntos (por defecto ninguno). Permitir/excluir por categoria.
        Attachments         = [pscustomobject]@{
            Keep   = [bool]$cfg.postprocess.attachments.keep
            Fonts  = [bool]$cfg.postprocess.attachments.fonts
            Covers = [bool]$cfg.postprocess.attachments.covers
            Other  = [bool]$cfg.postprocess.attachments.other
        }
        ConsoleBackground = "$($cfg.console.background)"
        ConsoleForeground = "$($cfg.console.foreground)"
        ConsoleFont       = "$($cfg.console.font)"
        ConsoleFontSize   = [int]$cfg.console.fontSize
        WindowWidth       = [int]$cfg.console.windowWidth
        WindowHeight      = [int]$cfg.console.windowHeight
        # Ventanas (config 'gui'): si se recuerda como quedo cada una y, si no hay nada recordado,
        # con que tamano y reparto abre la cola. Valores absurdos (0 o negativos) caen al default.
        # Subtitulos: que codecs son de TEXTO y a que fichero se saca cada uno de IMAGEN al
        # extraerlo (config encode.subtitles.textCodecs / imageExtensions, ampliables sin tocar
        # codigo). Se normaliza aqui -minusculas, y el punto de la extension- para que la config
        # admita 'PGSSUB' o 'sup' y el resto del programa compare sin pensar.
        SubtitleTextCodecs = @(@($cfg.encode.subtitles.textCodecs) | ForEach-Object { "$_".Trim().ToLower() } | Where-Object { $_ -ne '' })
        SubtitleFileExts  = (ConvertTo-CvSubtitleExtMap -Source $cfg.encode.subtitles.imageExtensions)
        # Aspecto de las ventanas: 'system' (lo que tenga Windows) / 'light' / 'dark'.
        # OJO con el @() de dentro: Get-CvUiLanguages devuelve ,$array, asi que envolverlo lo deja
        # en UN elemento (el array entero) y entonces 'en' nunca esta en la lista de validos: el
        # idioma caia siempre en 'auto'. Paso de verdad, y solo se vio corriendo el worker.
        Language          = (Resolve-CvOneOf "$($cfg.ui.language)" @((Get-CvUiLanguages) | ForEach-Object { "$($_.Value)" }) "$($def.ui.language)")
        GuiTheme          = (Resolve-CvOneOf "$($cfg.gui.theme)" @(@(Get-CvGuiThemes) | ForEach-Object { "$($_.Value)" }) "$($def.gui.theme)")
        GuiRemember       = [bool]$cfg.gui.rememberLayout
        GuiConfirmClose   = [bool]$cfg.gui.confirmCloseWithWorkers
        GuiQueueWidth     = $(if ([int]$cfg.gui.queueWidth  -gt 0) { [int]$cfg.gui.queueWidth }  else { [int]$def.gui.queueWidth })
        GuiQueueHeight    = $(if ([int]$cfg.gui.queueHeight -gt 0) { [int]$cfg.gui.queueHeight } else { [int]$def.gui.queueHeight })
        GuiSetupWidth     = $(if ([int]$cfg.gui.setupWidth  -gt 0) { [int]$cfg.gui.setupWidth }  else { [int]$def.gui.setupWidth })
        GuiSetupHeight    = $(if ([int]$cfg.gui.setupHeight -gt 0) { [int]$cfg.gui.setupHeight } else { [int]$def.gui.setupHeight })
        # Ritmo de la cola: repintado del progreso, y relectura de carpetas cuando no hay nada
        # en marcha (0 = solo a peticion). Ver gui.queueRefreshMs / queueIdleRefreshMs.
        GuiQueueRefreshMs = $(if ([int]$cfg.gui.queueRefreshMs -ge 200) { [int]$cfg.gui.queueRefreshMs } else { [int]$def.gui.queueRefreshMs })
        GuiQueueIdleMs    = [Math]::Max(0, [int]$cfg.gui.queueIdleRefreshMs)
        GuiQueueOnActivate = [bool]$cfg.gui.queueRefreshOnActivate
        # Minimizar al area de notificacion, y el aviso de la primera vez (ver gui.minimizeToTray).
        GuiMinToTray      = [bool]$cfg.gui.minimizeToTray
        GuiTrayBalloonMs  = $(if ([int]$cfg.gui.trayBalloonMs -ge 0) { [int]$cfg.gui.trayBalloonMs } else { [int]$def.gui.trayBalloonMs })
        # Icono animado mientras se codifica escondida, y el avance en la barra de tareas (ver
        # gui.trayAnimation / gui.taskbarProgress).
        GuiTrayAnim       = (Resolve-CvOneOf "$($cfg.gui.trayAnimation)" @(@(Get-CvTrayAnimModes) | ForEach-Object { "$($_.Value)" }) "$($def.gui.trayAnimation)")
        GuiTrayAnimMs     = $(if ([int]$cfg.gui.trayAnimMs -ge 50) { [int]$cfg.gui.trayAnimMs } else { [int]$def.gui.trayAnimMs })
        GuiTaskbarProgress = [bool]$cfg.gui.taskbarProgress
        # Cada cuanto mira la cola si otro arranque le pide salir al frente (ver gui.singleInstance).
        GuiSingleInstancePollMs = $(if ([int]$cfg.gui.singleInstancePollMs -ge 50) { [int]$cfg.gui.singleInstancePollMs } else { [int]$def.gui.singleInstancePollMs })
        # La ventana principal se pone delante al abrirse (ver gui.bringToFront).
        GuiBringToFront   = [bool]$cfg.gui.bringToFront
        # La ventana de PREPARAR se cierra sola al terminar (ver gui.prepareAutoClose).
        GuiPrepareAutoClose = [bool]$cfg.gui.prepareAutoClose
        # Reproducir original + recorte cuando el editor se para a confirmar un recorte (como la consola).
        GuiPreviewCropOnAsk = [bool]$cfg.gui.previewCropOnAsk
        # % de puntos del escaneo desde el que el foco va a 'Guardar job' (0 = no se mueve).
        GuiFocusSaveCropPct = [Math]::Min(100, [Math]::Max(0, [int]$cfg.gui.focusSaveCropPct))
        GuiPrepareAutoCloseMs = $(if ([int]$cfg.gui.prepareAutoCloseMs -ge 0) { [int]$cfg.gui.prepareAutoCloseMs } else { [int]$def.gui.prepareAutoCloseMs })
        # La lista persigue al archivo en curso (ver gui.queueFollowWorker).
        GuiQueueFollow     = [bool]$cfg.gui.queueFollowWorker
        # Plazo de gracia al arrancar workers (ver gui.queueStartGraceSec).
        GuiQueueStartGrace = $(if ([int]$cfg.gui.queueStartGraceSec -gt 0) { [int]$cfg.gui.queueStartGraceSec } else { [int]$def.gui.queueStartGraceSec })
        # Cuanto se queda quieta la lista tras tocarla (ver gui.queueFollowHoldSec). 0 es valido.
        GuiQueueFollowHold = [Math]::Max(0, [int]$cfg.gui.queueFollowHoldSec)
        # Filas que ensenan las listas del editor del job (ver gui.jobListRowsMin / jobListRowsMax).
        # Lo que dura 'Identificar monitores' en pantalla (ver gui.identifyMonitorsSec).
        GuiIdentifySec    = $(if ([int]$cfg.gui.identifyMonitorsSec -gt 0) { [int]$cfg.gui.identifyMonitorsSec } else { [int]$def.gui.identifyMonitorsSec })
        GuiJobListRowsMin = $(if ([int]$cfg.gui.jobListRowsMin -gt 0) { [int]$cfg.gui.jobListRowsMin } else { [int]$def.gui.jobListRowsMin })
        GuiJobListRowsMax = $(if ([int]$cfg.gui.jobListRowsMax -gt 0) { [int]$cfg.gui.jobListRowsMax } else { [int]$def.gui.jobListRowsMax })
        # Deduccion de bordes en los archivos ya convertidos (ver gui.queueDoneProbe).
        GuiQueueDoneProbe = [Math]::Max(0, [int]$cfg.gui.queueDoneProbe)
        # Columna 'Calidad': cuantos originales se miran por refresco y el margen (ver gui.queueQualityProbe).
        GuiQueueQualityProbe = [Math]::Max(0, [int]$cfg.gui.queueQualityProbe)
        GuiQueueQualityTol   = $(
            $t = [double]$cfg.gui.queueQualityTolerance
            if ($t -ge 0 -and $t -le 0.5) { $t } else { [double]$def.gui.queueQualityTolerance }
        )
        GuiQueueDoneTol   = $(
            $t = [double]$cfg.gui.queueDoneTolerance
            if ($t -gt 0) { $t } else { [double]$def.gui.queueDoneTolerance }
        )
        GuiQueueSplit     = $(
            $p = [int]$cfg.gui.queueSplitPercent
            if ($p -ge 10 -and $p -le 90) { $p } else { [int]$def.gui.queueSplitPercent }
        )
        # Ancho de los separadores de seccion (=== / ---) de la UI; lo aplica Set-CvSepWidth al arrancar.
        SepWidth          = [Math]::Max(1, [int]$cfg.console.sepWidth)
        # Ancho de la barra visual de progreso del worker (0 = sin barra); lo aplica Set-CvProgressBarWidth.
        ProgressBarWidth  = [Math]::Max(0, [int]$cfg.console.progressBarWidth)
        # Extensiones de ENTRADA (config encode.extensions): se normalizan a patron glob '*.ext'
        # (tolera que el usuario las escriba con o sin '*.'/'.').
        Extensions     = @(@($cfg.encode.extensions) | Where-Object { "$_" -ne '' } | ForEach-Object { '*.' + ("$_".TrimStart('*').TrimStart('.')) })
        # Canales del audio recodificado (encode.audioChannels; 2 = estereo por defecto).
        AudioChannels  = $(if ([int]$cfg.encode.audio.channels -ge 1) { [int]$cfg.encode.audio.channels } else { [int]$def.encode.audio.channels })
        # Perfiles de codificacion propios (config 'profiles'); se anaden a los de serie.
        Profiles       = @($cfg.profiles)
        # Perfil que sale marcado al preparar (ver Get-CvDefaultProfileKey).
        DefaultProfile = "$($cfg.defaultProfile)"
        # Valores por defecto del constructor de perfil CUSTOM interactivo (config 'customProfile').
        CustomVideoEncoder = "$($cfg.customProfile.videoEncoder)"
        CustomVideoProfile = "$($cfg.customProfile.videoProfile)"
        CustomVideoLevel   = "$($cfg.customProfile.videoLevel)"
        # Defaults del control de tasa: NEGATIVO (p. ej. -1) => $null = "auto" (sin -qmin/-qmax ni
        # -crf; decide el encoder); el resto se acota a 0-51 (escala QP de H.264/HEVC y CRF x264/x265).
        CustomQmin         = $(if ([int]$cfg.customProfile.qmin -lt 0) { $null } else { [Math]::Min(51, [int]$cfg.customProfile.qmin) })
        CustomQmax         = $(if ([int]$cfg.customProfile.qmax -lt 0) { $null } else { [Math]::Min(51, [int]$cfg.customProfile.qmax) })
        CustomCrf          = $(if ([int]$cfg.customProfile.crf  -lt 0) { $null } else { [Math]::Min(51, [int]$cfg.customProfile.crf) })
        CustomMultipass    = (Resolve-CvOneOf "$($cfg.customProfile.multipass)" @('off','qres','fullres') "$($def.customProfile.multipass)")
        CustomAudioBitrate = "$($cfg.customProfile.audioBitrate)"
        CustomAudioCodec   = "$($cfg.customProfile.audioCodec)"
        # Semillas restantes del builder custom (paridad con profiles[]): deteccion de bordes (false|
        # true|'auto'), reescalado (changeSize/maxWidth), audio (encoder/hz/canales) y downmix (modo +
        # coeficientes). Los consume New-CustomProfile como default de cada pregunta.
        CustomDetectBorder = $(if ("$($cfg.customProfile.detectBorder)".ToLower() -eq 'auto') { 'auto' } else { [bool]$cfg.customProfile.detectBorder })
        CustomChangeSize   = "$($cfg.customProfile.changeSize)"
        CustomNoUpscale    = [bool]$cfg.customProfile.noUpscale
        CustomMaxWidth     = [int]$cfg.customProfile.maxWidth
        CustomAudioEncoder = "$($cfg.customProfile.audioEncoder)"
        CustomAudioHz      = [int]$cfg.customProfile.audioHz
        CustomAudioChannels = [int]$cfg.customProfile.audioChannels
        CustomDownmixMode  = (Resolve-CvOneOf "$($cfg.customProfile.downmixMode)" @('default','dialogue') "$($def.customProfile.downmixMode)")
        CustomDownmixCoeffs = $(
            $dd = Get-CvDefaultDownmixCoeffs
            @{
                Center   = $(if ($null -ne $cfg.customProfile.downmixCoeffs.center)   { [double]$cfg.customProfile.downmixCoeffs.center }   else { $dd.Center })
                Front    = $(if ($null -ne $cfg.customProfile.downmixCoeffs.front)    { [double]$cfg.customProfile.downmixCoeffs.front }    else { $dd.Front })
                Surround = $(if ($null -ne $cfg.customProfile.downmixCoeffs.surround) { [double]$cfg.customProfile.downmixCoeffs.surround } else { $dd.Surround })
            }
        )
    }

    # Rutas de las herramientas para la version 'selected' (fuente unica en New-CvToolContext).
    $ctx = New-CvToolContext -Context $ctx -FFmpegVersion $ffSel -AacGainVersion $agSel

    # Crear las carpetas de trabajo que falten (lista en Get-CvWorkDirs).
    foreach ($d in (Get-CvWorkDirs -Context $ctx)) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
    }
    return $ctx
}


function Get-CvLangCanon {
    <#
        Canonicaliza un codigo de idioma a una forma unica, para que las distintas variantes
        (ISO 639-1 de 2 letras, ISO 639-2 de 3 letras y nombres) del MISMO idioma se comparen
        como iguales: 'es', 'spa', 'esp', 'es-ES', 'castellano', 'spanish' -> 'es'.
        Asi basta con tener UN codigo en la lista de preferidos para reconocer cualquier variante.
    #>
    param([string]$Code)
    if ([string]::IsNullOrWhiteSpace($Code)) { return '' }
    $c = ($Code.Trim().ToLower() -split '[-_]')[0]   # parte principal (antes de '-' o '_')
    switch -Regex ($c) {
        '^(es|spa|esp|spanish|castellano|espanol)$'  { return 'es' }
        '^(en|eng|english)$'                         { return 'en' }
        '^(fr|fre|fra|french|frances)$'              { return 'fr' }
        '^(de|ger|deu|german|aleman)$'               { return 'de' }
        '^(it|ita|italian|italiano)$'                { return 'it' }
        '^(pt|por|portuguese|portugues)$'            { return 'pt' }
        '^(ja|jpn|japanese|japones)$'                { return 'ja' }
        '^(zh|chi|zho|chinese|chino)$'               { return 'zh' }
        '^(ko|kor|korean|coreano)$'                  { return 'ko' }
        '^(ru|rus|russian|ruso)$'                    { return 'ru' }
        '^(ca|cat|catalan)$'                         { return 'ca' }
        '^(gl|glg|galician|gallego)$'                { return 'gl' }
        '^(eu|baq|eus|basque|euskera|vasco)$'        { return 'eu' }
        default { return $c }
    }
}

function Get-CvSafeStart {
    <#
        Ajusta un segundo de inicio (scan de bordes, o el inicio explicito de una preview 'P N seg')
        a la duracion real del video: si el inicio configurado (p. ej. border.start = 120) cae fuera
        porque el video es mas corto, lo lleva a ~10% de la duracion para seguir dentro del contenido
        (dejando hueco para una ventana de $Window segundos). Duracion desconocida (<=0) = sin cambios.
    #>
    param([int]$Start, [double]$Duration, [int]$Window = 5)
    if ($Duration -le 0) { return $Start }
    if (($Start + $Window) -lt $Duration) { return $Start }
    return [int]([Math]::Max(0.0, [Math]::Floor($Duration * 0.1)))
}

function Test-CvLanguage {
    <#
        Compara un codigo de idioma con una lista de preferidos. Canonicaliza ambos lados
        (Get-CvLangCanon), de modo que 'es_es', 'es-ES', 'es' y 'spa' se consideran el mismo
        idioma AUNQUE la lista solo tenga uno de ellos. Tambien mantiene la comparacion por
        codigo completo y por parte principal (antes de '-' o '_') como respaldo.
    #>
    param([string]$Lang, [string[]]$Prefs)
    if ([string]::IsNullOrWhiteSpace($Lang) -or $null -eq $Prefs) { return $false }
    $l = $Lang.Trim().ToLower()
    $primary = ($l -split '[-_]')[0]
    $lc = Get-CvLangCanon $l
    foreach ($p in $Prefs) {
        if ($null -eq $p) { continue }
        $pp = $p.Trim().ToLower()
        $pprimary = ($pp -split '[-_]')[0]
        if ($l -eq $pp -or $primary -eq $pp -or $primary -eq $pprimary) { return $true }
        if ($lc -ne '' -and $lc -eq (Get-CvLangCanon $pp)) { return $true }
    }
    return $false
}


function ConvertTo-InvDouble {
    <#
        Parseo de decimales independiente del locale (ffmpeg usa siempre punto). Acepta tambien la COMA
        decimal ('1,5'), que es lo que escribe cualquiera en castellano: antes se rechazaba y, en la
        pregunta de la sincronia, el retardo se quedaba en 0 sin avisar. Solo una coma entre cifras (no
        hay separador de miles que confundir: NumberStyles.Float no los admite).
    #>
    param([string]$Text)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $out = 0.0
    $t = "$Text".Trim()
    if ($t -match '^[-+]?\d+,\d+$') { $t = $t.Replace(',', '.') }
    # NaN / Infinito no son un numero que se pueda usar (y un NaN en el job ni siquiera es JSON valido).
    if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, $inv, [ref]$out) -and
        -not [double]::IsNaN($out) -and -not [double]::IsInfinity($out)) { return $out }
    return $null
}

function Get-CvFiles {
    <#
        Lista los ficheros de $Dir que casen con uno o varios -Filters (p. ej. '*.mkv','*.srt'); con
        -Recurse baja a subcarpetas. Devuelve FileInfo UNICOS ordenados por ruta; @() si el dir no existe.
        Fuente unica del "listar ficheros por extension/patron" (clasificacion de Original, limpieza de
        Proceso, selector de subtitulos).
          -Exact: endurece el match. El `-Filter` del proveedor hereda el comodin 8.3 de Windows
        ('*.mp4' tambien casa '.mp4v', '*.avi' casa '.avix'); con -Exact se re-comprueba cada resultado
        con `-like` (comparacion real de PowerShell, sin la trampa 8.3), asi el llamador no re-filtra.
    #>
    param([Parameter(Mandatory)][string]$Dir, [string[]]$Filters = @('*'), [switch]$Recurse, [switch]$Exact)
    if (-not (Test-Path -LiteralPath $Dir)) { return @() }
    $filtros = @($Filters | Where-Object { "$_" -ne '' })
    if ($filtros.Count -eq 0) { $filtros = @('*') }
    # Con VARIOS patrones, la carpeta se lista UNA vez y se filtra en memoria (-like, que es la
    # comparacion exacta, sin la trampa 8.3): antes era un listado por patron, y la cola lista
    # Original\ con las cinco extensiones en cada refresco -cinco recorridos de la carpeta, con el
    # disco ocupado codificando-. Con uno solo, el -Filter del sistema, que es lo mas rapido.
    if ($filtros.Count -gt 1) {
        $todos = @(Get-ChildItem -LiteralPath $Dir -File -Recurse:$Recurse -ErrorAction SilentlyContinue)
        $out = @($todos | Where-Object {
            $n = $_.Name
            $casa = $false
            foreach ($f in $filtros) { if ($n -like $f) { $casa = $true; break } }
            $casa
        })
        return @($out | Sort-Object -Property FullName -Unique)
    }
    $found = @(Get-ChildItem -LiteralPath $Dir -Filter $filtros[0] -File -Recurse:$Recurse -ErrorAction SilentlyContinue)
    if ($Exact) { $found = @($found | Where-Object { $_.Name -like $filtros[0] }) }
    @($found | Sort-Object -Property FullName -Unique)
}

function Format-CvClock {
    <#
        PURO. Segundos -> 'H:MM:SS' (las horas sin rellenar: 0:42:10, 1:05:00). Fuente unica del
        formato de reloj: lo usan la duracion de un archivo (Get-DurationText) y la ETA del worker
        (Format-CvEta) cuando pasa de la hora.

        Se TRUNCAN los segundos a proposito: [int] en PowerShell REDONDEA (0,9 h -> 1), asi que un
        video de 53:56 saldria como '1:MM:SS' si se dejara redondear.
    #>
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $p = Get-CvTimeParts ([math]::Floor($Seconds))
    return ('{0}:{1:00}:{2:00}' -f $p.H, $p.M, $p.S)
}

function Get-CvTimeParts {
    <#
        Descompone unos segundos (double) en @{ H; M; S; MS } (milisegundos redondeados; negativo -> 0).
        Base comun de los formateadores de tiempo (Format-CvEta, ConvertTo-CvSrtStamp), cada uno con su
        propio formato de salida.
    #>
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $ms = [long][math]::Round($Seconds * 1000)
    $h = [math]::Floor($ms / 3600000); $ms -= $h * 3600000
    $m = [math]::Floor($ms / 60000);   $ms -= $m * 60000
    $s = [math]::Floor($ms / 1000);    $ms -= $s * 1000
    @{
        H  = [int]$h
        M  = [int]$m
        S  = [int]$s
        MS = [int]$ms
    }
}


Export-ModuleMember -Function *
