<#
    Config.psm1 - Valores por defecto de config.json, carga y fusion.
    Get-CvConfigDefaults es la FUENTE UNICA de los defaults; Get-CvConfig los fusiona
    (fusion profunda) con el config.json del usuario. Sin dependencias de otros modulos.
#>

function Merge-CvConfig {
    <#
        Fusiona (en sitio) $Override (objeto de JSON) sobre $Default (ordered hashtable),
        recorriendo secciones anidadas. Los escalares y arrays se reemplazan; las
        subsecciones (objetos) se fusionan recursivamente para no perder claves ausentes.
    #>
    param($Default, $Override)
    if ($null -eq $Override) { return }
    # Sobreescribir/fusionar las claves existentes.
    foreach ($key in @($Default.Keys)) {
        if ($Override.PSObject.Properties[$key] -and $null -ne $Override.$key) {
            $dv = $Default[$key]
            $ov = $Override.$key
            if ($dv -is [System.Collections.IDictionary] -and $ov -is [System.Management.Automation.PSCustomObject]) {
                Merge-CvConfig -Default $dv -Override $ov
            } elseif ($dv -is [System.Collections.IDictionary]) {
                # Una SECCION sustituida por un valor suelto ('"auto": ""') no vale: se queda la de
                # serie. Antes los campos de dentro salian $null -> 0 (CRF 0 = sin perdidas, enorme).
                continue
            } else {
                $Default[$key] = ConvertTo-CvConfigValue -Default $dv -Value $ov
            }
        }
    }
    # Anadir claves nuevas que solo estan en el override (ej: versiones de ffmpeg extra).
    foreach ($prop in $Override.PSObject.Properties) {
        if (-not $Default.Contains($prop.Name) -and $null -ne $prop.Value) {
            $Default[$prop.Name] = $prop.Value
        }
    }
}

function ConvertTo-CvConfigValue {
    <#
        PURO. Un valor del config.json del usuario, con el TIPO del de serie cuando se puede: un numero
        escrito como texto ("8", "0,8") pasa a numero, y "true"/"false" a booleano. Lo que no encaja
        con un default NUMERICO se ignora y se queda el de serie: un "abc" hacia que [int] lanzara en
        New-CvContext y no arrancaba nada, ni siquiera el setup con el que se arregla. Un texto sobre
        un booleano que no es true/false se respeta (customProfile.detectBorder admite 'auto').
    #>
    param($Default, $Value)
    if ($null -eq $Value -or $Value -isnot [string]) { return $Value }
    $t = "$Value".Trim()
    if ($Default -is [bool]) {
        if ($t -match '^(?i)true$')  { return $true }
        if ($t -match '^(?i)false$') { return $false }
        return $Value
    }
    if ($Default -is [int] -or $Default -is [long] -or $Default -is [double] -or $Default -is [decimal]) {
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        if ($t -match '^[-+]?\d+,\d+$') { $t = $t.Replace(',', '.') }
        $n = 0.0
        if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, $inv, [ref]$n) -and -not [double]::IsNaN($n) -and -not [double]::IsInfinity($n)) {
            if (($Default -is [int] -or $Default -is [long]) -and $n -eq [math]::Floor($n)) { return [long]$n }
            return $n
        }
        return $Default
    }
    return $Value
}

function Get-CvVolumeMethods {
    <#
        FUENTE UNICA de los metodos de normalizacion de volumen validos (el 1o es el DEFAULT/fallback).
        Forma @{ Value; Text } como el resto de catalogos: el Text lo muestra el editor de setup.
        'peak' se mantiene por compatibilidad (LEGACY): iguala el PICO, no el volumen percibido, asi
        que entre archivos distintos el volumen sigue sonando desigual; 'loudnorm' (EBU R128) es el
        recomendado y el default desde v4.5.5.
    #>
    @(
        @{
            Value = 'loudnorm'
            Text  = (Get-CvText -Key 'cat.vol.loudnorm')
        }
        @{
            Value = 'peak'
            Text  = (Get-CvText -Key 'cat.vol.peak')
        }
        @{
            Value = 'aacgain'
            Text  = (Get-CvText -Key 'cat.vol.aacgain')
        }
    )
}

function Get-CvVolumeMethodValues {
    <# Solo los VALORES de Get-CvVolumeMethods (para validar y para los textos de ayuda). #>
    @(Get-CvVolumeMethods | ForEach-Object { $_.Value })
}

function Get-CvTonemapCurves {
    <#
        FUENTE UNICA de las curvas de tone-mapping de libplacebo mas comunes (la 1a = por defecto).
        La ofrece el editor de setup como menu para encode.video.tonemapCurve; NO es una lista cerrada:
        libplacebo admite mas (y varian por version), asi que el editor deja escribir otra ('custom').
    #>
    @(
        'bt.2390'
        'bt.2446a'
        'spline'
        'reinhard'
        'mobius'
        'hable'
        'gamma'
        'linear'
        'clip'
    )
}

# --- Catálogos de dominio de config (fuente única de los valores válidos de cada opción "enum").
# Los consumen la validación del contexto (Resolve-CvOneOf en New-CvContext) y el editor de setup
# (Get-CvEditorOptions), para no repetir literales. Forma común @{ Value; Text } como los demás catálogos.
function Get-CvOutputContainers {
    <# Contenedores de salida válidos (encode.outputExtension). #>
    @(
        @{ Value = 'mkv'; Text = (Get-CvText -Key 'cat.cont.mkv') }
        @{ Value = 'mp4'; Text = (Get-CvText -Key 'cat.cont.mp4') }
        @{ Value = 'mov'; Text = (Get-CvText -Key 'cat.cont.mov') }
    )
}

function Get-CvTonemapHdrModes {
    <# Modos de tone-mapping HDR->SDR (encode.video.tonemapHdr). El 1o es el default de fábrica. #>
    @(
        @{ Value = 'auto'; Text = (Get-CvText -Key 'cat.hdr.auto') }
        @{ Value = 'off';  Text = (Get-CvText -Key 'cat.hdr.off') }
    )
}

function Get-CvAnamorphicModes {
    <# Tratamiento del vídeo anamórfico SAR!=1 (encode.video.anamorphic). El 1o = default de fábrica. #>
    @(
        @{ Value = 'square';       Text = (Get-CvText -Key 'cat.anam.square') }
        @{ Value = 'squareheight'; Text = (Get-CvText -Key 'cat.anam.height') }
        @{ Value = 'keep';         Text = (Get-CvText -Key 'cat.anam.keep') }
    )
}

function Get-CvQualityCheckModes {
    <# Métricas de control de calidad de la salida vs origen (encode.video.qualityCheck). #>
    @(
        @{ Value = 'off';  Text = (Get-CvText -Key 'cat.qc.off') }
        @{ Value = 'ssim'; Text = (Get-CvText -Key 'cat.qc.ssim') }
        @{ Value = 'vmaf'; Text = (Get-CvText -Key 'cat.qc.vmaf') }
    )
}

function Get-CvMaxCodecOptions {
    <# Tope de códec del perfil Auto (encode.video.auto.maxCodec); '' = sin tope. #>
    @(
        @{ Value = '';     Text = (Get-CvText -Key 'cat.codec.sin') }
        @{ Value = 'h264'; Text = (Get-CvText -Key 'cat.codec.h264') }
        @{ Value = 'h265'; Text = (Get-CvText -Key 'cat.codec.h265') }
        @{ Value = 'av1';  Text = (Get-CvText -Key 'cat.codec.av1') }
    )
}

function Get-CvSubtitleEditorModes {
    <# Como abrir el texto de un subtitulo con 'V N' (preview.subtitleEditor). El 1o = default de fábrica. #>
    @(
        @{ Value = 'start';    Text = (Get-CvText -Key 'cat.subed.start') }
        @{ Value = 'win';      Text = (Get-CvText -Key 'cat.subed.win') }
        @{ Value = 'external'; Text = (Get-CvText -Key 'cat.subed.ext') }
    )
}

function Get-CvGuiThemes {
    <# Aspecto de las ventanas (gui.theme). El 1o = default de fabrica. #>
    @(
        @{ Value = 'system'; Text = (Get-CvText -Key 'cat.tema.system') }
        @{ Value = 'light';  Text = (Get-CvText -Key 'cat.tema.light') }
        @{ Value = 'dark';   Text = (Get-CvText -Key 'cat.tema.dark') }
    )
}

function Get-CvGuiTestScreens {
    <#
        Donde salen las ventanas de las PRUEBAS (gui.testScreen): las baterias de ventanas y las
        capturas del manual (Set-CvGuiTestScreen). El 1o = default de fabrica.
    #>
    @(
        @{ Value = 'other';  Text = (Get-CvText -Key 'cat.testscreen.other') }
        @{ Value = 'mouse';  Text = (Get-CvText -Key 'cat.testscreen.mouse') }
        @{ Value = 'number'; Text = (Get-CvText -Key 'cat.testscreen.number') }
    )
}

function Test-CvWindowsDarkMode {
    <# Windows esta en modo oscuro para las aplicaciones? (AppsUseLightTheme del usuario). #>
    try {
        $v = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' `
            -Name 'AppsUseLightTheme' -ErrorAction Stop
        return ([int]$v -eq 0)
    } catch {
        return $false      # sin esa clave (Windows viejo o politica): claro, como siempre
    }
}

function Resolve-CvGuiTheme {
    <#
        PURO. Convierte lo que diga la config (system / light / dark) en el tema REAL: 'light' o
        'dark'. 'system' sigue a Windows (-SystemDark, que sale de Test-CvWindowsDarkMode; se pasa
        aparte para poder probar esto sin tocar el registro). Cualquier otra cosa = claro.
    #>
    param(
        [string]$Theme = 'system',
        [bool]$SystemDark = $false
    )
    switch ("$Theme".ToLower()) {
        'dark'  { return 'dark' }
        'light' { return 'light' }
        default { return $(if ($SystemDark) { 'dark' } else { 'light' }) }
    }
}

function Get-CvTrayAnimModes {
    <#
        Como se mueve el icono del area de notificacion mientras se codifica con la cola escondida
        (gui.trayAnimation). El 1o = default de fabrica. Con la ventana a la vista, o sin nada
        codificando, el icono se queda quieto en todos.
    #>
    @(
        @{ Value = 'progress'; Text = (Get-CvText -Key 'cat.trayanim.progress') }
        @{ Value = 'spin';     Text = (Get-CvText -Key 'cat.trayanim.spin') }
        @{ Value = 'dot';      Text = (Get-CvText -Key 'cat.trayanim.dot') }
        @{ Value = 'off';      Text = (Get-CvText -Key 'cat.trayanim.off') }
    )
}

function Get-CvAskConfigKeys {
    <#
        Tecla que, MANTENIDA al arrancar, hace que la cola pregunte con que config*.json trabajar en
        vez de abrir la de siempre (gui.askConfigKey). El 1o = default de fabrica.

        No esta 'alt' a secas por una razon de Windows y no del programa: con Alt pulsado, el doble
        clic en el explorador abre las PROPIEDADES del acceso directo y el programa ni se lanza.
    #>
    @(
        @{ Value = 'shift'; Text = (Get-CvText -Key 'cat.askcfg.shift') }
        @{ Value = 'ctrl';  Text = (Get-CvText -Key 'cat.askcfg.ctrl') }
        @{ Value = 'any';   Text = (Get-CvText -Key 'cat.askcfg.any') }
        @{ Value = 'off';   Text = (Get-CvText -Key 'cat.askcfg.off') }
    )
}

function Test-CvAskConfigKey {
    <#
        Con las teclas que habia pulsadas al arrancar (Get-CvModifierKeysDown) y lo que diga
        gui.askConfigKey, hay que preguntar con que configuracion trabajar? Pura: la parte que se
        puede probar sin teclado ni ventanas.

        Un valor fuera del catalogo NO llega aqui desde los arranques: Get-CvStartupPrefs lo lleva
        antes al valor de fabrica, como pasa con cualquier otra opcion de la configuracion. Si aun asi
        llega (una llamada directa), se trata como 'off': ante la duda, no preguntar.
    #>
    param([string]$Setting = 'shift', $Keys = $null)
    if ($null -eq $Keys) { return $false }
    $shift = [bool]$Keys.Shift
    $ctrl  = [bool]$Keys.Ctrl
    $alt   = [bool]$Keys.Alt
    switch ("$Setting".ToLower()) {
        'shift' { return $shift }
        'ctrl'  { return $ctrl }
        'any'   { return ($shift -or $ctrl -or $alt) }
    }
    return $false
}

function Get-CvPlayerModes {
    <# Con que se reproduce un video entero desde la cola (preview.player). El 1o = default. #>
    @(
        @{ Value = 'start';    Text = (Get-CvText -Key 'cat.play.start') }
        @{ Value = 'ffplay';   Text = (Get-CvText -Key 'cat.play.ffplay') }
        @{ Value = 'external'; Text = (Get-CvText -Key 'cat.play.ext') }
    )
}

function Get-CvNvencTiers {
    <# Tier de hevc_nvenc (encode.video.tuning.tier). #>
    @(
        @{ Value = 'main'; Text = 'main' }
        @{ Value = 'high'; Text = 'high' }
    )
}

function Resolve-CvOneOf {
    <#
        Valida una opcion enum: devuelve $Value en minusculas si esta en $Valid (comparacion sin
        distinguir mayusculas); si no, $Default. Se usa para las opciones de config con conjunto
        cerrado de valores (p. ej. multipass, tonemapHdr, downmixMode), cayendo al default si el
        valor de config.json no es valido.
    #>
    param([string]$Value, [string[]]$Valid, [string]$Default)
    $v = "$Value".ToLower()
    foreach ($x in $Valid) { if ($v -eq "$x".ToLower()) { return $v } }
    return $Default
}

function Get-CvDefaultDownmixCoeffs {
    <#
        FUENTE UNICA de los coeficientes por defecto del downmix 'dialogue' (voz reforzada). La usan
        el default de config (encode.downmixCoeffs) y los fallbacks de Context/Profile cuando la
        config/perfil omite alguna subclave, para no repetir los numeros en varios sitios.
        center = canal central (dialogos), front = frontales, surround = surrounds (el LFE se descarta).
    #>
    [ordered]@{
        Center   = 0.5
        Front    = 0.35
        Surround = 0.15
    }
}

function Get-CvConfigDefaultsShared {
    <#
        Los valores de FABRICA (Get-CvConfigDefaults) montados UNA vez por sesion y compartidos: para
        quien solo los LEE. Get-CvConfigDefaults devuelve un arbol nuevo en cada llamada -y hay quien lo
        modifica: la fusion de la config, el editor- y varios sitios la llamaban en bucle solo para
        leer un valor: una vez por opcion del editor de config, cuatro veces por cada perfil de serie
        (los parametros de New-CvProfile), en cada linea de separacion de la consola...

        NO SE MODIFICA lo que devuelve: es el de todos. Quien lo vaya a tocar, Get-CvConfigDefaults.
    #>
    if ($null -eq $script:CvDefaultsShared) { $script:CvDefaultsShared = Get-CvConfigDefaults }
    return $script:CvDefaultsShared
}

function Copy-CvConfigNode {
    <# PURO. Copia PROFUNDA de un nodo del arbol de fabrica (secciones [ordered] y listas). #>
    param($Node)
    if ($Node -is [System.Collections.IDictionary]) {
        $c = [ordered]@{}
        foreach ($k in @($Node.Keys)) { $c[$k] = Copy-CvConfigNode -Node $Node[$k] }
        return $c
    }
    if ($Node -is [array]) {
        $out = @(foreach ($x in $Node) { , (Copy-CvConfigNode -Node $x) })
        return ,$out
    }
    return $Node
}

function Get-CvConfigDefaults {
    <# Valores por defecto de config.json (fuente unica: los usa Get-CvConfig y el reset). #>
    $langs = @(
        'spa'
        'es'
        'esp'
        'es-es'
        'es_es'
        'castellano'
        'spanish'
    )
    $dmc   = Get-CvDefaultDownmixCoeffs   # coeficientes por defecto del downmix dialogue (fuente unica)
    # NOTA: customProfile es la SEMILLA del builder custom; los campos con equivalente en encode.* NO
    # se re-declaran aqui: se DERIVAN mas abajo (fuente unica), justo antes de devolver el objeto:
    # videoEncoder/videoProfile/videoLevel de encode.video; qmin/qmax/crf de encode.video.auto; multipass
    # de encode.video; encoder/codec/bitrate/hz/channels/downmixMode/downmixCoeffs de encode.audio. El
    # resto (bordes/resize) es propio del builder y no tiene gemelo en encode.*.
    $cfg = [ordered]@{
        downloads = [ordered]@{
            ffmpeg = [ordered]@{
                selected     = '8.1.2'
                type         = 'zip'
                url          = 'https://github.com/GyanD/codexffmpeg/releases/download/{version}/ffmpeg-{version}-full_build.zip'
                binPath      = 'ffmpeg-{version}-full_build/bin'
                files        = @(
                    'ffmpeg.exe'
                    'ffprobe.exe'
                    'ffplay.exe'
                )
                platform     = 'x86_64'
                versionExe   = 'ffmpeg.exe'
                versionArgs  = @('-version')
                versionRegex = 'ffmpeg version (\d+\.\d+(?:\.\d+)?)'
                versions = [ordered]@{
                    '8.1.2' = 'b8cdefab5f50590a076c27c2b56b0294a0e6154faded28ba1ba05ebc4f801f57'
                    '7.1.1' = 'd760e1b3574402ed18b4865851f87d87e73965a982e6453212df8621fed1c508'
                    '5.1.2' = '1f4056c147694228fddaeb925083338e35d952e4b65e3bd3c5a0a2c13c7800d6'
                }
            }
            aacgain = [ordered]@{
                selected     = '2.0.0'
                type         = 'file'
                url          = 'https://github.com/dgilman/aacgain/releases/download/{version}/aacgain-{version}-windows-amd64.exe'
                files        = @('aacgain.exe')
                platform     = 'x86_64'
                versionExe   = 'aacgain.exe'
                versionArgs  = @('/v')
                versionRegex = '[Vv]ersion (\d+\.\d+(?:\.\d+)?)'
                versions     = [ordered]@{
                    '2.0.0' = 'd960cedbd274881badd3dd914475ca23bb31c27b3a5cab881ff0d1515a37371a'
                }
            }
            # 7zr: extractor 7z minimo (un solo .exe). Es el 'bootstrap' que necesita mkvtoolnix
            # (que se distribuye como .7z/LZMA y no lo abre Expand-Archive ni el tar de Windows).
            sevenzip = [ordered]@{
                selected     = '26.02'
                type         = 'file'
                url          = 'https://github.com/ip7z/7zip/releases/download/{version}/7zr.exe'
                files        = @('7zr.exe')
                platform     = 'x86_64'
                versionExe   = '7zr.exe'
                versionArgs  = @()
                versionRegex = '7-Zip.*?(\d+\.\d+)'
                versions     = [ordered]@{
                    '26.02' = '56b8cc9f4971cef253644fafe54063ed7fdca551d4dee0f8c6baa81b855acd72'
                }
            }
            # mkvtoolnix: 'mkvpropedit.exe' limpia las etiquetas DURATION del MKV final; 'mkvextract.exe'
            # rescata subtitulos embebidos que ffmpeg NO puede leer (p.ej. S_TEXT/WEBVTT, que el demuxer
            # de Matroska de ffmpeg marca como codec 'none') extrayendolos a un fichero que luego ffmpeg
            # convierte a .srt. Se distribuye como .7z (se extrae con 7zr). Los exe son autosuficientes.
            mkvtoolnix = [ordered]@{
                selected     = '100.0'
                type         = '7z'
                url          = 'https://mkvtoolnix.download/windows/releases/{version}/mkvtoolnix-64-bit-{version}.7z'
                binPath      = 'mkvtoolnix'
                files        = @('mkvpropedit.exe', 'mkvextract.exe')
                # OPCIONALES: se extraen si vienen en el paquete, pero NO cuentan para darla por instalada
                # (Test-CvToolInstalled): asi una instalacion de antes sigue valida y no se vuelve a
                # descargar sola. mkvmerge.exe lo usa la beta test.betaMkvmergeAvi; para tenerlo, reinstalar.
                optionalFiles = @('mkvmerge.exe')
                dependsOn    = @('sevenzip')   # 7zr para extraer el .7z (LZMA)
                platform     = 'x86_64'
                versionExe   = 'mkvpropedit.exe'
                versionArgs  = @('--version')
                versionRegex = 'mkvpropedit v(\d+\.\d+)'
                versions     = [ordered]@{
                    '100.0' = '061de38bd10e7e28697b897e0b890b78d6f2ec8d668a9c198600ed45c19672ab'
                }
            }
        }
        languages = [ordered]@{
            audio    = $langs
            subtitle = $langs
        }
        # encode: outputExtension = contenedor de salida; extensions = extensiones de ENTRADA que se
        # procesan de Original\ (sin punto); threads = -threads de ffmpeg (0 = auto, usa TODOS los nucleos;
        # N para limitar, util con encoders CPU + varios workers; con NVENC casi no influye). El resto se
        # agrupa en dos subsecciones: encode.VIDEO (fps, forceFps, multipass, tonemapHdr, anamorphic,
        # qualityCheck + auto{} + tuning{}) y encode.AUDIO (hz, channels, downmixMode, downmixCoeffs,
        # syncAdelay, multiAudio, keepTitle, syncThreshold, aacCoder). audio.channels = canales del audio
        # recodificado, tratado como MAXIMO (no hace upmix: si el origen tiene menos canales se conservan
        # los suyos; 2 = estereo, 6 = 5.1, 8 = 7.1). tuning = ajustes finos del encoder de video (preset por
        # familia, rc-lookahead NVENC, refs x26x, tier hevc); aacCoder = coder del AAC nativo (twoloop).
        # forceFps: si $true (por defecto) se fuerza la salida a 'fps' (-r), reajustando (dup/drop)
        #   los videos con otro fps de origen; si $false, se CONSERVA el fps de cada archivo (sin -r).
        # multipass: 2-pass de NVENC (solo hevc_nvenc/h264_nvenc). 'off' (por defecto) | 'qres'
        #   (1a pasada a 1/4 de resolucion) | 'fullres' (a resolucion completa). Mas calidad a costa
        #   de mas tiempo de GPU. No afecta a los encoders de CPU (libx264/libx265).
        # tonemapHdr: convierte el HDR (BT.2020/PQ o HLG) a SDR BT.709 al recodificar, para que no se
        #   vea "lavado" al reproducir en SDR. 'auto' (por defecto) = solo actua si el origen es HDR;
        #   'off' = nunca (deja el video como esta). Usa el filtro libplacebo en la GPU (Vulkan).
        # tonemapping: curva de tone-mapping de libplacebo (parametro 'tonemapping='). 'bt.2390' (por
        #   defecto, recomendada), 'bt.2446a', 'spline', 'reinhard', 'mobius', 'hable', 'gamma', 'linear',
        #   'clip'... Solo aplica cuando tonemapHdr actua.
        # downmixMode: SOLO al bajar 5.1 -> estereo (audio.channels=2). 'default' (por defecto) = downmix
        #   estandar de ffmpeg. 'dialogue' (BETA) = downmix con VOZ REFORZADA (filtro pan que sube el
        #   canal central —dialogos— y baja los surrounds), para que los dialogos no queden bajos frente
        #   al ambiente/efectos. No aplica si la salida no es estereo o el origen no es 5.1. BETA: los
        #   coeficientes del pan son provisionales, pendientes de validar/afinar con mas material.
        # downmixCoeffs: pesos del downmix 'dialogue' (voz reforzada). center = canal central (dialogos),
        #   front = frontales L/R, surround = surrounds; el LFE siempre se descarta. Cada salida =
        #   center*central + front*frontal + surround*surround. Para que sea clip-safe (el pico no supere
        #   al del origen) deben sumar <= 1.0; por encima puede recortar. El filtro pan se construye de
        #   estos valores, asi que se pueden afinar sin tocar codigo. Solo se usan con downmixMode=dialogue.
        # multiAudio: si $true (por defecto), cuando hay 2+ pistas del idioma preferido se ofrece
        #   conservar VARIAS (no solo la mejor) y elegir cual queda como predeterminada. Con $false =
        #   monopista (elige una, como siempre). Con 0-1 pistas del idioma preferido no cambia nada.
        # keepTitle (audio): si $true, la(s) pista(s) de audio de salida CONSERVAN el titulo del origen
        #   (util para distinguir varias del mismo idioma: principal/comentarios/...). Por defecto
        #   $false = titulo en blanco (como el resto de pistas recodificadas).
        # anamorphic: como tratar el video ANAMORFICO (pixeles no cuadrados, SAR != 1, p. ej. un DVD
        #   1920x1072 con SAR 115:87 que se VE a ~2538x1072). Al detectarlo, PREPARAR PREGUNTA que hacer
        #   (preseleccionando este valor); esta clave es el DEFAULT de esa pregunta. 'square' (por defecto)
        #   = cuadra a pixeles cuadrados fijando el ANCHO de almacenamiento (1920 -> 1920x810 SAR 1:1, sin
        #   ampliar); 'squareheight' = cuadra fijando el ALTO (amplia el ancho al mostrado); 'keep' =
        #   conserva el SAR/DAR tal cual (depende de que el reproductor lo respete). En 'square'/'squareheight'
        #   se elimina el SAR (se ve igual en cualquier reproductor) conservando la proporcion; maxWidth capa.
        # syncAdelay: metodo del silencio de sincronia audio/video. $true (por defecto) = filtro 'adelay'
        #   en UNA sola pasada (encadenado con la normalizacion de volumen), sin WAV intermedio. $false =
        #   metodo clasico (genera un WAV silencio+pista y luego lo codifica). Ambos dan el mismo resultado
        #   audible; 'adelay' cuantiza a ms enteros (ver docs/ref-gotchas.md). Antes era la beta test.syncAdelay.
        # alignStart: la pista de audio recodificada EMPIEZA en el 0 del archivo, con silencio delante si
        #   en el origen empezaba mas tarde (filtro 'aresample=async=1:first_pts=0', primero de la cadena;
        #   rellena tambien los huecos de mas de 0,1 s). $true (por defecto). Sin el, por etapas el audio
        #   que empieza tarde salia ADELANTADO: el multiplexado pone cada temporal a 0 por su cuenta.
        # auto: ajustes del perfil 'Auto' (opcion A del menu y videoEncoder:"auto" en un perfil), que
        #   elige solo el mejor encoder soportado. FILTROS: gpuOnly ($false por defecto): si $true, Auto
        #   solo considera encoders por GPU (NVENC); si el equipo no tiene GPU compatible cae a CPU con
        #   aviso. maxCodec (''=sin tope): limita hasta que CODEC sube Auto: 'h264' | 'h265' | 'av1' (ej:
        #   con 'h265', aunque la GPU soporte AV1, Auto no pasa de H.265). Auto escala av1 > h265 > h264,
        #   GPU antes que CPU. CONTROL DE TASA (fuente unica, la usa Get-CvAutoRate): crf = CRF de
        #   libx264/libx265 (0-51, menor = mejor); crfAv1 = CRF de libsvtav1/AV1 (0-63, escala distinta a
        #   H.26x); en NVENC se usan qmin/qmax (control por QP) y level = -level:v de H.264/H.265 (AV1 no
        #   usa level). La profundidad (main10 en h265/av1, high 8-bit en h264) la fija el codec, no config.
        # syncThreshold (audio): detecta un posible AUDIO ADELANTADO comparando cuánto ACABA el audio
        #   antes que el vídeo (con inicios alineados). Si la diferencia supera este umbral en segundos,
        #   PREPARAR avisa y PREGUNTA cuánto retardo aplicar (por defecto el valor detectado; se puede
        #   previsualizar original vs corregido). 0 = desactiva la detección. Timeout de la pregunta:
        #   behavior.promptTimeout.audioSync (15 s). OJO: un audio con cola legítimamente más corta
        #   puede dar un falso positivo; por eso PREGUNTA (y ofrece preview) en vez de aplicarlo a ciegas.
        # syncMaxAhead (audio): TOPE de esa deteccion, en segundos. Si el audio acaba MAS que esto antes
        #   que el video, no se toma por desfase (suele ser video sin sonido al final: creditos, promos)
        #   y no se propone retardo; se avisa. 0 = sin tope.
        # syncCrossCheck (audio): si una pista acaba antes y OTRA del mismo archivo llega hasta el final,
        #   se comparan sus sonidos (musica y efectos son comunes a doblaje y original) en varios puntos
        #   para MEDIR el desfase: a la par = solo es mas corta (sin retardo); desplazada = el retardo
        #   medido, pase o no del tope. syncCrossPoints = cuantos puntos; syncCrossWindow = segundos
        #   que se comparan en cada uno; syncCrossMinCorr = encaje minimo (0-1) para fiarse de un punto.
        #   Sin referencia o sin ningun punto fiable, se decide solo por el final, como antes.
        # qualityCheck: control de calidad de la SALIDA frente al origen tras codificar. 'off' (por
        #   defecto) = no medir; 'ssim' o 'vmaf' = medir esa metrica. Es una pasada extra de ffmpeg que
        #   decodifica AMBOS videos enteros -> LENTO en pelis largas (ssim ~5-9x realtime; vmaf muchisimo
        #   mas, ~0,06x = puede tardar horas), por eso viene desactivado por defecto. El resultado se
        #   registra ([QC]). No se mide en 'copy'. vmaf requiere que el ffmpeg tenga libvmaf; si no, avisa.
        encode    = [ordered]@{
            # UNA SOLA PASADA (RC): funde audio+video+multiplexado en UNA ejecucion de ffmpeg, en vez
            # de tres con temporales entre medias. No se aplica siempre: solo cuando el job es
            # ELEGIBLE (Test-CvOnePassEligible: video y audio se codifican -no copy-, sincronia
            # 'adelay', volumen 'loudnorm' o 'peak', y sin tone-mapping HDR). Lo que no encaja sigue
            # yendo por el pipeline por etapas, sin que haya que decidir nada. Con $false, todo por
            # etapas. RC: activado de serie y en observacion; el log lo marca [rc].
            onePass         = $true
            outputExtension = 'mkv'
            extensions      = @(
                'avi'
                'flv'
                'mp4'
                'mov'
                'mkv'
            )
            threads         = 0
            # --- VIDEO ---
            video = [ordered]@{
                # Codec de video por defecto (fuente unica; la hereda customProfile como semilla del builder).
                # OJO: los perfiles de serie y de profiles[] declaran su PROPIO encoder/profile/level, asi que
                # estos globales NO los sustituyen; solo siembran el constructor CUSTOM (opcion 0). El nivel
                # usa el formato '5.0' (mismo que encode.video.auto.level); ffmpeg trata '5'=='5.0' igual.
                videoEncoder = 'hevc_nvenc'
                videoProfile = 'main10'
                videoLevel   = '5.0'
                fps          = '23.976'
                forceFps     = $true
                multipass    = 'off'
                tonemapHdr   = 'auto'
                tonemapCurve = 'bt.2390'
                anamorphic   = 'square'
                qualityCheck = 'off'
                # Si el video RECODIFICADO sale mas grande que el original, recodificar no ha
                # compensado: se tira lo codificado y se multiplexa con la pista de video ORIGINAL
                # (el audio, los subtitulos y los capitulos ya estan hechos, no se repite nada). Solo
                # se hace cuando la imagen NO se toca: sin recorte, sin escalado, sin tone-mapping
                # HDR y sin forzar fps -si se cambia la imagen, el original ya no vale de sustituto-.
                keepOriginalIfBigger = $false
                # A partir de que proporcion se da por no compensado. 1.00 = solo si el recodificado
                # es MAS grande que el original; 0.95 = si no ahorra ni un 5%.
                keepOriginalRatio    = 1.00
                # COPIAR el video tal cual desde una fuente sin 'pts' (el instante en que se MUESTRA cada
                # fotograma): el AVI solo guarda el orden de decodificacion, y el MKV no admite un paquete
                # sin pts ("Can't write packet with unknown timestamp": la copia fallaba entera). Con
                # estos formatos (format_name de ffprobe) se le pide a ffmpeg que los rellene
                # (-fflags +genpts) en las entradas de las que se copia. Exacto en Xvid/DivX (MPEG-4 ASP).
                # OJO: LISTA, en config.json SUSTITUYE a esta.
                copyGenPtsFormats = @(
                    'avi'
                )
                # ...pero con estos codecs CON fotogramas B dentro de esos formatos, rellenarlos PIERDE
                # fotogramas (medido: H.264 en AVI, 2 de 901, el 3o y el ultimo). Ahi no se copia si
                # se puede evitar: 'si engorda, quedarse con el original' se queda con lo recodificado,
                # y un perfil que copia el video lo hace con un [AVISO]. OJO: LISTA (sustituye).
                copyLossyCodecs = @(
                    'h264'
                    'hevc'
                )
                # Perfil Auto: filtros (gpuOnly/maxCodec) + control de tasa (crf/crfAv1/qmin/qmax/level).
                auto = [ordered]@{
                    gpuOnly  = $false
                    maxCodec = ''
                    crf      = 21
                    crfAv1   = 30
                    qmin     = 1
                    qmax     = 23
                    level    = '5.0'
                }
                # Tuning del encoder de video (fuente unica, la usa Get-VideoArgs): preset por familia
                # (NVENC h264/h265 y libx264/libx265 = 'slow'; SVT-AV1 0-13; AV1 NVENC p1-p7), lookahead
                # de control de tasa (NVENC), refs (x264/x265) y tier (hevc_nvenc).
                tuning = [ordered]@{
                    presetNvenc    = 'slow'
                    presetX26x     = 'slow'
                    presetSvtav1   = '6'
                    presetAv1Nvenc = 'p6'
                    rcLookahead    = 32
                    refs           = 4
                    tier           = 'high'
                }
                # border: deteccion de bordes negros con cropdetect.
                #  - start: segundo del primer punto de escaneo. duration: segundos que escanea CADA punto.
                #  - samples: en cuantos puntos repartidos del video se escanea (1 = solo al inicio, clasico).
                #  - autoAcceptPct: si el recorte mas votado alcanza este % de los puntos que detectaron
                #    borde, se acepta AUTOMATICAMENTE (se descartan los atipicos); por debajo, se pregunta.
                #  - autoAcceptMinMargin: ADEMAS del %, el mas votado debe superar al 2o por al menos estos
                #    votos. Evita auto-aceptar con evidencia debil cuando hay pocas muestras (2/3 = 67% pero
                #    solo 1 de margen -> pregunta; 6/9 = 67% con 3+ de margen -> auto). 0 = sin margen.
                #  - autoSamples/autoDuration: puntos y segundos del PRE-ESCANEO del modo 'auto' del perfil
                #    (DetectBorder='auto'), mas ligero. OJO: el escaneo aplica un minimo de 5 s por punto,
                #    asi que autoDuration < 5 se trata como 5. minCropPct: reduccion minima (%) para
                #    considerar barras de verdad. El modo 'auto' reusa autoAcceptPct/autoAcceptMinMargin.
                border = [ordered]@{
                    start               = 120
                    duration            = 120
                    samples             = 6
                    autoAcceptPct       = 60
                    autoAcceptMinMargin = 2
                    autoSamples         = 3
                    #  - autoMaxCropPct: tope de lo que el modo 'auto' recorta SOLO. Los puntos se
                    #    combinan por UNION (lo que esta negro en todos), asi que el resultado es
                    #    conservador; pero si aun asi sale un recorte enorme -mas de este % de ancho o
                    #    de alto- casi seguro es que ningun punto vio un plano a pantalla completa, asi
                    #    que se propone y se pide confirmacion en vez de aplicarlo a ciegas. Referencia:
                    #    un 2.39:1 dentro de 16:9 se lleva ~22% del alto; un 4:3, ~25% del ancho.
                    autoMaxCropPct      = 40
                    autoDuration        = 15
                    minCropPct          = 2
                    # ZONAS QUE NO SE MIRAN. Al principio hay logos, cabeceras y negros; al final, los
                    # CREDITOS (o la promo de la cadena en una captura de TV), casi siempre a pantalla
                    # completa. Y la decision automatica UNE lo que ve cada tramo -una barra es lo que
                    # esta negro en TODOS-, asi que un solo tramo en los creditos basta para concluir
                    # que no hay barras. 'start' es lo que se salta al principio de un EPISODIO; esto,
                    # lo que se salta al final.
                    endSkip             = 180
                    # Desde estos minutos el video es una PELICULA, con cabecera y creditos mas largos.
                    filmMinutes         = 70
                    startFilm           = 300
                    endSkipFilm         = 600
                    # El escaneo RAPIDO (detectBorder 'auto') salta esto VECES mas al principio y al
                    # final: son pocos tramos y cortos, y uno mal colocado decide por todos.
                    autoSkipFactor      = 2
                }
            }
            # --- AUDIO ---
            audio = [ordered]@{
                hz            = 44100
                channels      = 2
                # Salida de audio por defecto (fuente unica; la hereda customProfile): encoder = recodificar
                # (aac_coder) o 'copy'; codec = codec de recodificacion; bitrate ('copy' = copiar la pista).
                encoder       = 'aac_coder'
                codec         = 'aac'
                bitrate       = '192k'
                downmixMode   = 'default'
                downmixCoeffs = [ordered]@{
                    center   = $dmc.Center
                    front    = $dmc.Front
                    surround = $dmc.Surround
                }
                syncAdelay    = $true
                alignStart    = $true
                multiAudio    = $true
                keepTitle     = $false
                syncThreshold = 2.0
                syncMaxAhead  = 10.0
                syncCrossCheck   = $true
                syncCrossPoints  = 5
                syncCrossWindow  = 60
                syncCrossMinCorr = 0.5
                aacCoder      = 'twoloop'   # coder del encoder AAC nativo (twoloop = mayor calidad)
                # volume: normalizacion de volumen (metodos y textos en Get-CvVolumeMethods).
                #   method = 'loudnorm' (por defecto desde v4.5.5): sonoridad EBU R128, iguala el
                #     volumen PERCIBIDO entre archivos. 'peak' es LEGACY (solo iguala el pico) y
                #     'aacgain' solo aplica a AAC por etapas.
                #   peakTarget = pico objetivo dBFS del metodo 'peak' (0 = maximo sin recorte; -1 deja
                #     headroom contra el clipping inter-sample del AAC).
                volume = [ordered]@{
                    method     = 'loudnorm'
                    peakTarget = 0
                    loudnorm   = [ordered]@{
                        I   = -16
                        TP  = -1.5
                        LRA = 11
                    }
                }
            }
            # subtitles.toSrt: lista de tipos de subtitulo (por codec) a CONVERTIR A SRT. Los de la lista
            # se transcodifican a SubRip; el WEBVTT embebido que ffmpeg NO puede leer (el demuxer de
            # Matroska lo marca como codec 'none') se RESCATA con mkvextract a un temporal y se convierte
            # en la misma ejecucion. Los que NO estan en la lista se copian tal cual. Lista vacia = no
            # convertir nada (un subtitulo ilegible se descarta con aviso). Anade p.ej. 'ass','mov_text'.
            # subtitles.defaultLang: idioma por defecto de la pregunta de idioma del fallback (cuando no
            # hay subtitulo del idioma preferido). Vacio ('') = comportamiento clasico: ENTER mantiene el
            # idioma del subtitulo elegido. Con un codigo (p. ej. 'spa') = ese es el default: ENTER/timeout
            # reetiqueta a ese idioma sin tener que teclearlo cada vez (util cuando siempre vienen mal
            # etiquetados igual). Se puede teclear otro codigo en el momento para sobreescribirlo.
            # subtitles.dropEmpty: descarta al PREPARAR las pistas de subtitulo VACIAS (sin un solo cue;
            # se detecta por los tags de mkvmerge, sin demultiplexar: ver Test-CvSubtitleEmpty). Ademas
            # de no meter en el MKV final una pista que no muestra nada, evita que la barra de progreso
            # se congele: ffmpeg calcula el 'out_time' del '-progress' como el MINIMO de todas las pistas
            # de salida, asi que una pista vacia lo deja en 'N/A' durante toda la codificacion. false =
            # conservarlas (comportamiento anterior).
            subtitles = [ordered]@{
                toSrt       = @('webvtt')
                defaultLang = ''
                dropEmpty   = $true
                # Codecs de subtitulo que son TEXTO: se pueden leer, pasar a .srt y contar sus lineas.
                #   Lo que no este aqui se trata como de IMAGEN (mapas de bits: PGS, VobSub, DVB), que
                #   no tienen texto que ensenar y solo se pueden sacar tal cual y abrir con quien los
                #   entienda (que ademas hace OCR). Si aparece un codec de texto nuevo, se anade aqui
                #   y funciona en todo el programa (visor, resumen, editor de jobs) sin tocar codigo.
                #   OJO: es una LISTA, y en config.json una lista SUSTITUYE a esta (no se suma); para
                #   anadir uno hay que escribirlas todas. El mapa de abajo, en cambio, se fusiona.
                textCodecs  = @(
                    'subrip'
                    'srt'
                    'ass'
                    'ssa'
                    'mov_text'
                    'webvtt'
                    'text'
                    'eia_608'
                    'subviewer'
                )
                # A que FICHERO se saca cada codec de IMAGEN al extraerlo para abrirlo fuera. El
                #   formato es 'codec de ffmpeg' -> 'extension' (con o sin punto, da igual). Lo que
                #   se ponga aqui se SUMA a lo de serie: config.json solo tiene que traer los codecs
                #   nuevos, no repetir estos. Un codec que no este en la lista no se puede extraer.
                imageExtensions = [ordered]@{
                    hdmv_pgs_subtitle = '.sup'
                    pgssub            = '.sup'
                    dvd_subtitle      = '.idx'
                    dvdsub            = '.idx'
                }
            }
        }
        # customProfile: valores por DEFECTO del constructor de perfil CUSTOM interactivo (opcion 0
        #   del menu USAR PERFIL). En cada menu, ENTER acepta el valor por defecto (o eliges otro).
        #   Acepta los MISMOS campos que un perfil del array 'profiles' (paridad), como semilla de cada
        #   pregunta del builder. videoEncoder: libx264|h264_nvenc|libx265|hevc_nvenc|libsvtav1|av1_nvenc|
        #   copy|auto (auto = mejor encoder del equipo, se resuelve al preparar como la opcion 'A').
        #   videoProfile: main|main10|... / videoLevel: 4.0|4.1|5.0|... (segun codec; se ignoran si no aplican).
        #   qmin/qmax: tasa por defecto en NVENC. crf: tasa por defecto en CPU. Rango 0-51; -1 = AUTO.
        #   detectBorder: false|true|'auto' (deteccion de bordes por archivo). changeSize: '' | '1920:-2'
        #     (reescalado fijo). noUpscale: true = changeSize SOLO reduce (no amplia videos mas pequeños que
        #     el destino; p.ej. un 720p no sube a 1080p). maxWidth: 0 (no) | 1920 (reduce a ese ancho solo
        #     si es mayor; no amplia).
        #   audioEncoder: aac_coder (recodificar) | copy. audioCodec: aac|ac3|eac3|libmp3lame|flac|libopus.
        #   audioBitrate: bitrate de audio ('copy' = copiar la pista sin recodificar). audioHz: frecuencia.
        #   audioChannels: 2|6|8 (MAXIMO, no upmix). downmixMode: default|dialogue. downmixCoeffs: pesos
        #   del downmix dialogue (center/front/surround), como en encode.audio.downmixCoeffs.
        customProfile = [ordered]@{
            videoEncoder  = $null   # <- se deriva de encode.video.videoEncoder
            videoProfile  = $null   # <- se deriva de encode.video.videoProfile
            videoLevel    = $null   # <- se deriva de encode.video.videoLevel
            qmin          = $null   # <- se deriva de encode.video.auto.qmin
            qmax          = $null   # <- se deriva de encode.video.auto.qmax
            crf           = $null   # <- se deriva de encode.video.auto.crf
            detectBorder  = $false
            changeSize    = ''
            noUpscale     = $false
            maxWidth      = 0
            multipass     = $null   # <- se deriva de encode.video.multipass (abajo)
            audioEncoder  = $null   # <- se deriva de encode.audio.encoder
            audioCodec    = $null   # <- se deriva de encode.audio.codec
            audioBitrate  = $null   # <- se deriva de encode.audio.bitrate
            audioHz       = $null   # <- se deriva de encode.audio.hz
            audioChannels = $null   # <- se deriva de encode.audio.channels
            downmixMode   = $null   # <- se deriva de encode.audio.downmixMode
            downmixCoeffs = $null   # <- se deriva de encode.audio.downmixCoeffs
        }
        # preview: previsualizacion con ffplay en PREPARAR (pista audio/video, comparacion de bordes).
        #   start = segundo donde empieza (0 = desde el principio). seconds = duracion de la muestra
        #   (0 = SIN limite: reproduce hasta el final o hasta que el usuario cierre con q/ESC). El
        #   comando 'P N <seg>' de los menus fuerza el inicio en ese segundo puntual.
        #   syncSeconds = tope de duracion (seg) de cada preview de la comparacion A/B de sincronia de
        #   audio; 0 = SIN limite (por defecto: reproduce la fuente directa hasta el final o hasta q/ESC).
        #   Se puede acotar (> 0) si se prefiere una muestra corta.
        #   subtitleEditor = como abrir el .srt al usar 'V N' (ver texto del subtitulo) en el menu. Tres
        #   modos: 'start' (por defecto) = el programa asociado de Windows (fallback a Notepad); 'win' =
        #   una ventana propia de PowerShell (WinForms + RichTextBox, modal); 'external' = el programa
        #   definido en subtitleEditorExe (p. ej. Subtitle Edit o VS Code). subtitleEditorExe = ruta al
        #   .exe que usa el modo 'external' (ignorado en los otros modos). Compatibilidad: '' equivale a
        #   'start' y 'ventana' a 'win'. El comando 'V N' admite override puntual: 'V N <modo> [exe]'.
        #   player/playerExe = con que se REPRODUCE un video entero desde la cola (el original o el ya
        #   convertido, con el boton derecho): 'start' (por defecto) = el reproductor asociado de
        #   Windows -el que ya tiene configurado cada uno-, con vuelta a ffplay si no hay ninguno;
        #   'ffplay' = el de tools (siempre esta); 'external' = el .exe de playerExe. Esto NO son las
        #   previews de PREPARAR, que son siempre ffplay con sus filtros.
        preview   = [ordered]@{
            start             = 0
            seconds           = 0
            syncSeconds       = 0
            subtitleEditor    = 'start'
            subtitleEditorExe = ''
            # Los subtitulos sacados a %TEMP% para VERLOS (cv_sub_*) los tiene abiertos el programa
            # con el que se ven, asi que no se pueden borrar al momento: se borran los de mas de estas
            # horas cada vez que se saca otro. 0 = no borrarlos nunca.
            subtitleTempHours = 24
            player            = 'start'
            playerExe         = ''
        }
        # Postproceso del MKV final:
        #  - stripTags: limpiar con mkvpropedit las etiquetas DURATION por pista que anade el
        #    muxer de ffmpeg (mkvpropedit vacio = usar la version descargada en tools\).
        #  - attachments: conservar adjuntos del original, permitiendo/excluyendo por categoria
        #    (keep = interruptor maestro; fonts = fuentes p. ej. para subtitulos ASS; covers =
        #    caratulas/imagenes; other = el resto).
        postprocess = [ordered]@{
            stripTags   = $true
            mkvpropedit = ''
            attachments = [ordered]@{
                keep   = $false
                fonts  = $true
                covers = $false
                other  = $false
            }
        }
        # promptTimeout: auto-aceptar el valor por defecto en las preguntas simples de PREPARAR si no
        #   se teclea nada durante N segundos (contador de inactividad; cualquier tecla lo reinicia).
        #   'default' = timeout GENERICO en segundos (0 = desactivado). El resto son overrides por tipo
        #   de pregunta: -1 = usar el generico; >=0 = valor propio (0 = desactivado solo para esa).
        #   'sync' (silencio de sincronia), 'border' (deteccion de bordes), 'animation' (video de
        #   animacion), y los menus de seleccion 'video'/'audio'/'subtitle' (al expirar toman la opcion
        #   por defecto: la pista preseleccionada, o 'ninguno' en subtitulos). Los menus vienen a -1
        #   (heredan del generico, que por defecto es 0 = off) para no auto-elegir pista sin querer;
        #   sube 'default' o cada menu para dejar PREPARAR desatendido. Para una pregunta/menu nuevo
        #   basta anadir su clave aqui (sin tocar codigo salvo pasar su nombre a Get-CvPromptTimeout).
        # progress: en los pasos largos (recodificar video/audio) muestra una linea VIVA con % y ETA
        #   ( - Procesando Video...  42%  ETA 03:12  1.8x) leyendo el '-progress' de ffmpeg, en vez de
        #   lanzarlo en una ventana aparte y esperar al ✓. $true (por defecto) = progreso inline; $false
        #   = comportamiento clasico (ventana aparte / ✓ al final). En modo debug no aplica (se ve el
        #   log de ffmpeg). Convive con separateWindow: si progress esta activo, esos pasos van inline.
        # promptTimeoutStopOnType: $true (por defecto) = al empezar a teclear en una pregunta con auto,
        #   el auto se DESACTIVA y solo ENTER envia (no se auto-envia lo tecleado a medias). $false =
        #   clasico: al expirar el auto envia lo que haya tecleado (o el default si no hay nada).
        behavior  = [ordered]@{
            cleanTemps      = $true
            separateWindow  = $true
            lockCloseButton = $true
            log             = $true
            workers         = 2
            retries         = 2
            # Si un worker necesita instalar una herramienta que OTRO esta instalando ya, espera su
            # turno como mucho estos segundos (descargar ffmpeg puede tardar). Pasado, ese archivo falla
            # y se reintenta mas tarde, en vez de pisar la instalacion del otro.
            installLockWaitSec = 1800
            # Un worker DESATENDIDO (el que abre la cola) solo instala por su cuenta herramientas que
            # el catalogo trae con SHA256: si no, nadie ve que se esta descargando y ejecutando algo
            # sin verificar. Con alguien delante (consola) se instala avisando, como siempre.
            requireHashUnattended = $true
            progress        = $true
            promptTimeout   = [ordered]@{
                default    = 0
                sync       = 5
                border     = 10
                animation  = 10
                anamorphic = 10
                audioSync  = 15
                video      = -1
                audio      = -1
                subtitle   = -1
                subtitleLang = 15
            }
            promptTimeoutStopOnType = $true
        }
        # Depuracion: enabled = mensajes/log detallados (comandos de ffmpeg, pasos internos) en vez de
        #   la vista compacta; ademas las codificaciones van a la ventana principal (no inline ni en
        #   ventana aparte), para ver todo el log. Tambien se activa con el marcador 'debug_on'.
        #   pausePerCommand ($true por defecto): en modo debug, ANTES de cada ejecucion de ffmpeg se
        #   imprime el comando y se pide ENTER para continuar; con $false se ejecuta sin pausar (util
        #   para ver el log detallado sin ir confirmando comando a comando).
        debug     = [ordered]@{
            enabled         = $false
            pausePerCommand = $true
        }
        # Modo pruebas: si 'enabled', cada archivo se codifica solo hasta 'minutes' minutos (el resto
        #   se descarta). Sirve para validar perfiles/ajustes rapido. Tambien se activa con 'test_on'.
        #   betaDownmix (BETA): activador del downmix 'dialogue' (voz reforzada). Mientras esa mezcla
        #   sea beta hay doble llave: encode.downmixMode='dialogue' fija el modo, pero SOLO refuerza la
        #   voz si betaDownmix=$true. Con $false (por defecto), aunque downmixMode sea 'dialogue' se usa
        #   el downmix estandar de ffmpeg. Al promocionar la mezcla se retira este flag.
        #   betaMkvmergeAvi (BETA): COPIAR el video de un AVI con fotogramas B (H.264/HEVC, ver
        #   encode.video.copyLossyCodecs) pasandolo antes por mkvmerge, que SI reconstruye bien el
        #   instante de cada fotograma (exacto, medido con framemd5), en vez de evitar la copia (con
        #   'quedarse el original') o copiar con -fflags +genpts perdiendo 1-2 fotogramas (perfil que
        #   copia). Necesita mkvmerge.exe (opcional de mkvtoolnix: reinstalarlo desde setup). Sin el
        #   exe, se avisa y se hace como sin la beta.
        test      = [ordered]@{
            enabled        = $false
            minutes        = 5
            betaDownmix    = $false
            betaMkvmergeAvi = $false
        }
        console   = [ordered]@{
            background       = 'DarkBlue'
            foreground       = 'Yellow'
            font             = 'Cascadia Code'
            fontSize         = 18
            windowWidth      = 150
            windowHeight     = 40
            sepWidth         = 64
            progressBarWidth = 20
            # Marcas de estado en ASCII ([OK]/[ERROR]) en vez de simbolos ✓/✗ (util si la fuente no
            # tiene esos glifos). Es apariencia de consola, por eso vive aqui (no en behavior).
            asciiMarks       = $false
        }
        # IDIOMA de la interfaz. OJO, no confundir con 'languages', que son los idiomas de las
        # PISTAS (que audio o que subtitulo se elige): esto es en que idioma te habla el programa.
        # 'auto' = el de Windows si hay traduccion; si no, castellano. Los textos estan en lang\.
        ui        = [ordered]@{
            language = 'auto'
        }
        # Apariencia de las VENTANAS (lo que 'console' es para el modo consola).
        #   rememberLayout: al cerrar la ventana de la COLA se apunta como quedo -tamano, maximizada, reparto
        #   del divisor y anchos de columna- en '<config>.gui.json' (junto al config en uso) y la
        #   siguiente vez se abre igual. Con $false no se escribe nada y siempre se abre con los
        #   tamanos de aqui. El fichero es de estado, no de configuracion: se puede borrar sin mas.
        gui       = [ordered]@{
            theme             = 'system'
            rememberLayout    = $true
            # Los workers son procesos APARTE: cerrar la ventana no los mata, siguen codificando sin
            # nada a la vista (van con la consola oculta). Con esto activado, al cerrar con workers
            # vivos se pregunta que hacer: dejarlos, parada ordenada o cortarlos. Es el equivalente
            # en ventana de behavior.lockCloseButton (que desactiva la X de la consola).
            confirmCloseWithWorkers = $true
            queueWidth        = 1320
            queueHeight       = 760
            # Tamano de partida de la ventana de SETUP (cuando no hay nada recordado, o con
            # rememberLayout en false).
            setupWidth        = 1040
            # 800 y no 720: el menu de setup ya no cabia en 720 (medido: necesita 780) y salia con
            # barra de scroll, con la ultima seccion cortada. Aun asi, la ventana se AJUSTA sola al
            # abrir si el menu no cabe, asi que anadir opciones no vuelve a romperlo.
            setupHeight       = 800
            # Reparto del alto de la cola: % para la lista; el resto, para el resumen y el log.
            queueSplitPercent = 52
            # Un archivo YA CONVERTIDO no tiene job (el worker lo borra al terminar), asi que la
            # columna 'Bordes' se quedaba en blanco. Se puede DEDUCIR comparando la proporcion del
            # original con la de la salida: si no cuadran, se quitaron barras. Cuesta dos ffprobe por
            # archivo (~300 ms medidos; casi todo es ARRANCAR ffprobe, que ocupa 231 MB: leer el
            # tamano de un archivo de 1 GB cuesta lo mismo que el de uno de 3 MB), asi que se
            # analizan como mucho N por refresco -el resultado
            # se cachea, asi que la lista se va rellenando sola en unos segundos- y SOLO con la cola
            # parada: mientras hay workers, el refresco tiene que seguir siendo barato. 0 = no deducir.
            queueDoneProbe     = 2
            # Cada cuanto se REPINTA la cola mientras hay workers: solo se lee el estado que ellos
            # publican (Proceso\*.worker.json), no las carpetas de archivos.
            queueRefreshMs     = 1000
            # Y cada cuanto se RELEEN LAS CARPETAS sin nada en marcha. 0 = nunca: la lista se
            # actualiza cuando la pides (boton Actualizar), cuando la propia ventana hace algo
            # (preparar, iniciar, limpiar), cuando un worker cambia de archivo o termina, y al
            # volver a la ventana. Leer tres carpetas cada pocos segundos para nada solo estorba,
            # y mas si Original\ esta en red.
            queueIdleRefreshMs = 0
            # Releer al volver a la ventana: recoge lo que hayas dejado en Original\ mientras
            # estabas en otra cosa, sin tener que acordarte de pulsar Actualizar.
            queueRefreshOnActivate = $true
            # Que la lista SIGA al archivo que se esta codificando: si se sale de la zona visible,
            # se mueve sola para dejarlo a la vista. Si te has ido tu a mirar otra parte de la
            # lista, no se mueve (vuelve a engancharse cuando vuelves a tenerlo a la vista).
            queueFollowWorker  = $true
            # Cuanto se espera a que un worker recien abierto publique su estado. En ese hueco no
            # hay workers vivos pero SI hay algo que esperar: el temporizador sigue mirando (y el
            # boton Iniciar sigue apagado) hasta que aparezca o se acabe el plazo.
            queueStartGraceSec = 20
            # Cuanto se queda QUIETA la lista despues de que la toques (marcar filas, teclas). Se
            # persigue al archivo en curso, pero no mientras estas eligiendo: moverla bajo el raton
            # a mitad de un Ctrl/Mayus+clic acaba seleccionando lo que no querias.
            queueFollowHoldSec = 3
            # Donde salen las ventanas de las PRUEBAS (baterias de ventanas y capturas del manual),
            # nunca las de la app. 'other' = el monitor donde NO estas trabajando (el de la ventana
            # activa al lanzarlas; con uno solo, donde siempre); 'mouse' = el del raton; 'number' = el
            # monitor testScreenNumber (el numero de Windows: DISPLAY1, DISPLAY2...; si no existe, como
            # 'other'). En todos los casos no te quitan el foco.
            testScreen       = 'other'
            testScreenNumber = 0
            # 'Identificar monitores' (setup): cuantos segundos se ve el numero en cada pantalla.
            identifyMonitorsSec = 3
            # Editor del job: las listas de audio y subtitulos se ajustan a sus pistas (fase A6 del
            # rediseno) en vez de repartirse media ventana cada una. Ensenan al menos jobListRowsMin
            # filas (sitio para marcar sin que parezca rota) y como mucho jobListRowsMax (con mas
            # pistas, barra de scroll). Agrandar la ventana a mano sigue dando mas sitio a los subtitulos.
            jobListRowsMin = 3
            jobListRowsMax = 8
            # Margen de proporcion para decidir que hubo recorte (0.01 = 1%). Por debajo caen los
            # redondeos a tamano PAR del escalado (un pixel en 1080 es un 0,09%); por encima, los
            # recortes de verdad (quitar 140px de barras cambia la proporcion un 15%).
            queueDoneTolerance = 0.01
            # Columna 'Calidad' (1080p, 4K...): sale del job, o de la salida si ya esta hecho; si no
            # hay ni uno ni otro (sin preparar, o un job de antes de guardar el tamano) hay que
            # preguntarle a ffprobe por el original: como mucho estos por refresco y solo con la cola
            # parada, igual que queueDoneProbe. Lo mirado se guarda. 0 = no mirarlo.
            queueQualityProbe  = 4
            # Margen para encajar un tamano en su calidad: con 0.1, un 1920x1063 o un 1920x800 (una
            # pelicula panoramica sin barras) siguen siendo 1080p. Basta con llegar al ANCHO o al ALTO.
            queueQualityTolerance = 0.1
            # La ventana de PREPARAR PENDIENTES se cierra sola al acabar el recorrido. Es el valor
            # de partida de su casilla 'Cerrar al terminar', que la recuerda aqui al cambiarla. Solo
            # se cierra si ha ido TODO bien: con algun error, o cancelado, se queda abierta, porque
            # su resumen es el unico sitio donde se cuenta lo que ha pasado.
            # Traer la ventana al frente al abrirla. Hace falta cuando el programa se lanza desde
            # un acceso directo MINIMIZADO: el proceso nace sin derecho de primer plano y Windows
            # deja la ventana detras de lo que estuvieras usando (solo parpadea en la barra de
            # tareas). Con $false se abre y se queda donde Windows la ponga.
            bringToFront       = $true
            # Al MINIMIZAR la ventana de la cola, esconderla en el area de notificacion (junto al
            # reloj) en vez de dejarla en la barra de tareas. Vuelve con doble clic en su icono.
            minimizeToTray     = $false
            # Aviso de "sigo aqui" la primera vez que se esconde en una sesion (ms; 0 = nunca). Sin
            # el, la primera vez parece que la ventana se ha cerrado sola.
            trayBalloonMs      = 3000
            # Con la cola ESCONDIDA en el area de notificacion y algo codificandose, el icono se
            # MUEVE para que se vea que esta trabajando (catalogo en Get-CvTrayAnimModes): 'progress'
            # el anillo se va llenando con el avance de la tanda, 'spin' la flecha gira, 'dot' un
            # punto parpadea en la esquina, 'off' quieto. Cada fotograma, trayAnimMs ms.
            trayAnimation      = 'progress'
            trayAnimMs         = 500
            # Con la ventana a la vista, el avance de la tanda en el BOTON de la barra de tareas (la
            # barra verde de Windows al copiar ficheros; amarilla mientras se esta parando).
            taskbarProgress    = $true
            # Una sola cola por instalacion: volver a lanzar Convert-gui.cmd con una ya abierta (aunque
            # este escondida junto al reloj) la trae al frente en vez de abrir otra. Con $false se
            # pueden abrir varias, como antes.
            singleInstance     = $true
            # Cada cuanto mira la cola abierta si otro arranque le ha pedido que salga al frente (ms).
            singleInstancePollMs = 500
            # PANTALLA DE ARRANQUE de la cola: sale nada mas lanzarla y dice que se esta haciendo
            # (cargar, leer la config, comprobar herramientas, abrir la ventana). Sin ella pasaban
            # 8-12 s sin nada a la vista. Se cierra sola en cuanto la cola tiene la lista pintada, y
            # pase lo que pase a los splashTimeoutSec segundos.
            splash             = $true
            splashTimeoutSec   = 120
            # Tecla que, MANTENIDA mientras arranca la cola (Convert-gui.cmd), hace que PREGUNTE con
            # que config*.json trabajar en vez de abrir directo el de siempre: es Convert-gui-Config.cmd
            # sin cambiar de lanzador. Catalogo en Get-CvAskConfigKeys ('off' = nunca).
            askConfigKey       = 'shift'
            # El BUSCADOR del editor de config filtra el arbol al dejar de escribir este rato (ms):
            # rehacer el arbol en cada tecla, con 200 claves, se notaria al teclear.
            configSearchDelayMs = 250
            # Cada cuanto mira la ventana de HERRAMIENTAS si la instalacion que lanzo (en su consola)
            # ha terminado, para recargar la lista sin quedarse bloqueada esperando (ms).
            setupTaskPollMs    = 500
            # Cuando el editor del job se para a CONFIRMAR UN RECORTE (perfil con detectBorder 'true', o
            # un archivo que empieza por '_'), reproducir antes el ORIGINAL y luego CON EL RECORTE, como
            # hace la consola en ese mismo punto. Con $false, solo pregunta: los botones 'Ver original'
            # y 'Ver recorte' siguen ahi.
            previewCropOnAsk   = $true
            # ...y si ese recorte lo ven al menos este % de los puntos del escaneo, y no hay nada mas
            # que revisar en ese archivo, el foco queda en 'Guardar job': Intro lo guarda. 0 = no
            # mover el foco.
            focusSaveCropPct   = 100
            prepareAutoClose   = $false
            # Cuanto se ve el resumen antes de que la ventana se cierre sola (ms). Cerrar en el
            # mismo momento en que acaba no deja leer ni el 100% ni lo que se ha preparado.
            prepareAutoCloseMs = 1200
        }
        # Carpetas de trabajo: vacio = junto al programa; admite ruta absoluta o relativa.
        # Carpetas de trabajo. 'base' es la casa comun: si se pone, las cuatro cuelgan de ahi en
        # vez de la carpeta del programa, y cada una se puede sacar aparte igualmente. Vacio todo =
        # como siempre, junto al programa. Una ruta de carpeta puede ser absoluta (E:\Media\In,
        # \\servidor\share\in) o relativa; las relativas de las cuatro cuelgan de 'base'.
        paths     = [ordered]@{
            base       = ''
            original   = ''
            proceso    = ''
            convertido = ''
            logs       = ''
        }
        # Perfiles de codificacion PROPIOS: se ANADEN a los de serie en el menu USAR PERFIL
        # (no los sustituyen). Cada objeto admite: label, videoEncoder, videoProfile, videoLevel,
        # qmin, qmax, crf, detectBorder, changeSize, audioEncoder, audioCodec, audioBitrate, audioHz.
        # Ejemplo: { "label":"Anime 1080p", "videoEncoder":"libx265", "crf":18, "changeSize":"1920:-2" }
        profiles  = @()
        # Perfil que sale MARCADO al preparar (ventana y consola). Vale el NOMBRE de uno propio de
        # 'profiles', 'Perfil N' de los de serie (el mismo numero del menu) o 'Auto'. Se cambia desde
        # setup > Perfiles, sin tocar el fichero a mano.
        defaultProfile = 'Auto'
    }
    # customProfile HEREDA de encode.* (fuente unica) los campos con equivalente global, en vez de
    # repetir el literal: cambiar el default global cambia tambien la semilla del builder custom.
    # videoEncoder/videoProfile/videoLevel salen de encode.video; el nivel usa '5.0' (mismo formato que
    # encode.video.auto.level; ffmpeg trata '5'=='5.0'). El control de tasa (qmin/qmax/crf) se toma del
    # perfil Auto (encode.video.auto). Get-CvConfig lo REPITE tras fusionar el config del usuario.
    Sync-CvCustomProfileSeeds -Cfg $cfg
    return $cfg
}

function Sync-CvCustomProfileSeeds {
    <#
        Copia a customProfile los campos que tienen equivalente global (encode.*). Se llama con los
        defaults (Get-CvConfigDefaults) y OTRA VEZ tras fusionar el config.json del usuario
        (Get-CvConfig), con -Except = lo que el usuario fijo a mano en customProfile: antes solo se
        hacia con los de fabrica, y un encode.audio.bitrate cambiado no llegaba a la semilla.
    #>
    param([Parameter(Mandatory)]$Cfg, [string[]]$Except = @())
    $v = $Cfg.encode.video
    $a = $Cfg.encode.audio
    $semillas = [ordered]@{
        videoEncoder  = $v.videoEncoder
        videoProfile  = $v.videoProfile
        videoLevel    = $v.videoLevel
        qmin          = $v.auto.qmin
        qmax          = $v.auto.qmax
        crf           = $v.auto.crf
        multipass     = $v.multipass
        audioEncoder  = $a.encoder
        audioCodec    = $a.codec
        audioBitrate  = $a.bitrate
        audioHz       = $a.hz
        audioChannels = $a.channels
        downmixMode   = $a.downmixMode
        # Se COPIA (nuevo [ordered]) para no compartir referencia con encode.audio.
        downmixCoeffs = [ordered]@{
            center   = $a.downmixCoeffs.center
            front    = $a.downmixCoeffs.front
            surround = $a.downmixCoeffs.surround
        }
    }
    foreach ($k in @($semillas.Keys)) {
        if ($Except -contains $k) { continue }
        $Cfg.customProfile[$k] = $semillas[$k]
    }
}

# Salida de audio GLOBAL en vigor (encode.audio del config ya fusionado). La fija New-CvContext; la
# leen los perfiles (New-CvProfile / ConvertTo-CvProfile) para lo que un perfil no fija. Antes salia
# de los defaults de FABRICA y un encode.audio.bitrate cambiado en config.json no llegaba nunca.
$script:CvActiveEncodeAudio = $null

function Set-CvActiveEncodeAudio {
    param($Audio)
    $script:CvActiveEncodeAudio = $Audio
}

function Get-CvActiveEncodeAudio {
    if ($null -ne $script:CvActiveEncodeAudio) { return $script:CvActiveEncodeAudio }
    return (Get-CvConfigDefaultsShared).encode.audio
}

function ConvertTo-CvSubtitleExtMap {
    <#
        PURO. Normaliza el mapa 'codec -> extension' de encode.subtitles.imageExtensions a una tabla
        con las claves en minusculas y las extensiones con su punto ('PGSSUB' + 'sup' -> 'pgssub' +
        '.sup'): asi la config admite lo que escriba cada uno y el resto del codigo compara sin mas.
        Acepta tanto la tabla de los defaults como el objeto que sale de leer el JSON.
    #>
    param($Source)
    $map = @{}
    if ($null -eq $Source) { return $map }
    $pairs = @()
    if ($Source -is [System.Collections.IDictionary]) {
        foreach ($k in @($Source.Keys)) { $pairs += @{ Name = "$k"; Value = $Source[$k] } }
    } else {
        foreach ($p in @($Source.PSObject.Properties)) { $pairs += @{ Name = "$($p.Name)"; Value = $p.Value } }
    }
    foreach ($p in $pairs) {
        $codec = "$($p.Name)".Trim().ToLower()
        $ext   = "$($p.Value)".Trim().ToLower()
        if ($codec -eq '' -or $ext -eq '') { continue }
        if (-not $ext.StartsWith('.')) { $ext = '.' + $ext }
        $map[$codec] = $ext
    }
    return $map
}

function Get-CvConfigHelp {
    <#
        Catalogo de AYUDA de las opciones de config.json: { 'ruta/clave' -> descripcion corta }.
        La ruta usa '/' igual que el navegador del editor (setup.ps1 Edit-Node): claves de raiz
        'seccion'; anidadas 'seccion/clave'; profundas 'seccion/sub/clave'. Lo consume setup.ps1
        para mostrar, junto a cada opcion, que hace. Fuente unica de los textos (los comentarios
        de Get-CvConfigDefaults son la version larga).

        El TEXTO no esta aqui: vive en lang\<idioma>.json con la clave cfg.help.<ruta con puntos>,
        y aqui solo se pide. El marcador de AVANZADA, en cambio, SI se queda en el codigo -se
        concatena con (Get-CvConfigAdvancedMark)-, porque es metadato del editor y no texto: metido
        en la traduccion, un descuido al traducir desmarcaria la opcion sin que nadie lo notara.
    #>
    # CACHEADO por idioma: son ~200 Get-CvText y el editor la pedia una vez POR OPCION (via
    # Test-CvConfigAdvanced): medido, abrir el editor tardaba 12 s, 8 de ellos aqui, y dejaba setup
    # sin responder. Se devuelve una COPIA, para que quien la toque no estropee la de todos.
    $idioma = "$(Get-CvLanguage)"
    if ($null -ne $script:CvConfigHelpCache -and "$($script:CvConfigHelpCache.Lang)" -eq $idioma) {
        return $script:CvConfigHelpCache.Map.Clone()
    }
    $map = @{
        'downloads' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.downloads'))

        'languages' = (Get-CvText -Key 'cfg.help.languages')
        'languages/audio' = (Get-CvText -Key 'cfg.help.languages.audio')
        'languages/subtitle' = (Get-CvText -Key 'cfg.help.languages.subtitle')

        'encode' = (Get-CvText -Key 'cfg.help.encode')
        'encode/onePass' = (Get-CvText -Key 'cfg.help.encode.onePass')
        'encode/outputExtension' = (Get-CvText -Key 'cfg.help.encode.outputExtension')
        'encode/extensions' = (Get-CvText -Key 'cfg.help.encode.extensions')
        'encode/threads' = (Get-CvText -Key 'cfg.help.encode.threads')
        'encode/video' = (Get-CvText -Key 'cfg.help.encode.video')
        'encode/video/videoEncoder' = (Get-CvText -Key 'cfg.help.encode.video.videoEncoder')
        'encode/video/videoProfile' = (Get-CvText -Key 'cfg.help.encode.video.videoProfile')
        'encode/video/videoLevel' = (Get-CvText -Key 'cfg.help.encode.video.videoLevel')
        'encode/video/fps' = (Get-CvText -Key 'cfg.help.encode.video.fps')
        'encode/video/forceFps' = (Get-CvText -Key 'cfg.help.encode.video.forceFps')
        'encode/video/multipass' = (Get-CvText -Key 'cfg.help.encode.video.multipass')
        'encode/video/tonemapHdr' = (Get-CvText -Key 'cfg.help.encode.video.tonemapHdr')
        'encode/video/tonemapCurve' = (Get-CvText -Key 'cfg.help.encode.video.tonemapCurve')
        'encode/video/anamorphic' = (Get-CvText -Key 'cfg.help.encode.video.anamorphic')
        'encode/video/keepOriginalIfBigger' = (Get-CvText -Key 'cfg.help.encode.video.keepOriginalIfBigger')
        'encode/video/keepOriginalRatio' = (Get-CvText -Key 'cfg.help.encode.video.keepOriginalRatio')
        'encode/video/copyGenPtsFormats' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.video.copyGenPtsFormats'))
        'encode/video/copyLossyCodecs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.video.copyLossyCodecs'))
        'encode/video/qualityCheck' = (Get-CvText -Key 'cfg.help.encode.video.qualityCheck')
        'encode/video/auto' = (Get-CvText -Key 'cfg.help.encode.video.auto')
        'encode/video/auto/gpuOnly' = (Get-CvText -Key 'cfg.help.encode.video.auto.gpuOnly')
        'encode/video/auto/maxCodec' = (Get-CvText -Key 'cfg.help.encode.video.auto.maxCodec')
        'encode/video/auto/crf' = (Get-CvText -Key 'cfg.help.encode.video.auto.crf')
        'encode/video/auto/crfAv1' = (Get-CvText -Key 'cfg.help.encode.video.auto.crfAv1')
        'encode/video/auto/qmin' = (Get-CvText -Key 'cfg.help.encode.video.auto.qmin')
        'encode/video/auto/qmax' = (Get-CvText -Key 'cfg.help.encode.video.auto.qmax')
        'encode/video/auto/level' = (Get-CvText -Key 'cfg.help.encode.video.auto.level')
        'encode/video/tuning' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.video.tuning'))
        'encode/video/tuning/presetNvenc' = (Get-CvText -Key 'cfg.help.encode.video.tuning.presetNvenc')
        'encode/video/tuning/presetX26x' = (Get-CvText -Key 'cfg.help.encode.video.tuning.presetX26x')
        'encode/video/tuning/presetSvtav1' = (Get-CvText -Key 'cfg.help.encode.video.tuning.presetSvtav1')
        'encode/video/tuning/presetAv1Nvenc' = (Get-CvText -Key 'cfg.help.encode.video.tuning.presetAv1Nvenc')
        'encode/video/tuning/rcLookahead' = (Get-CvText -Key 'cfg.help.encode.video.tuning.rcLookahead')
        'encode/video/tuning/refs' = (Get-CvText -Key 'cfg.help.encode.video.tuning.refs')
        'encode/video/tuning/tier' = (Get-CvText -Key 'cfg.help.encode.video.tuning.tier')
        'encode/audio' = (Get-CvText -Key 'cfg.help.encode.audio')
        'encode/audio/hz' = (Get-CvText -Key 'cfg.help.encode.audio.hz')
        'encode/audio/channels' = (Get-CvText -Key 'cfg.help.encode.audio.channels')
        'encode/audio/encoder' = (Get-CvText -Key 'cfg.help.encode.audio.encoder')
        'encode/audio/codec' = (Get-CvText -Key 'cfg.help.encode.audio.codec')
        'encode/audio/bitrate' = (Get-CvText -Key 'cfg.help.encode.audio.bitrate')
        'encode/audio/downmixMode' = (Get-CvText -Key 'cfg.help.encode.audio.downmixMode')
        'encode/audio/downmixCoeffs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.downmixCoeffs'))
        'encode/audio/downmixCoeffs/center' = (Get-CvText -Key 'cfg.help.encode.audio.downmixCoeffs.center')
        'encode/audio/downmixCoeffs/front' = (Get-CvText -Key 'cfg.help.encode.audio.downmixCoeffs.front')
        'encode/audio/downmixCoeffs/surround' = (Get-CvText -Key 'cfg.help.encode.audio.downmixCoeffs.surround')
        'encode/audio/syncAdelay' = (Get-CvText -Key 'cfg.help.encode.audio.syncAdelay')
        'encode/audio/alignStart' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.alignStart'))
        'encode/audio/multiAudio' = (Get-CvText -Key 'cfg.help.encode.audio.multiAudio')
        'encode/audio/keepTitle' = (Get-CvText -Key 'cfg.help.encode.audio.keepTitle')
        'encode/audio/syncThreshold' = (Get-CvText -Key 'cfg.help.encode.audio.syncThreshold')
        'encode/audio/syncMaxAhead' = (Get-CvText -Key 'cfg.help.encode.audio.syncMaxAhead')
        'encode/audio/syncCrossCheck' = (Get-CvText -Key 'cfg.help.encode.audio.syncCrossCheck')
        'encode/audio/syncCrossPoints' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.syncCrossPoints'))
        'encode/audio/syncCrossWindow' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.syncCrossWindow'))
        'encode/audio/syncCrossMinCorr' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.syncCrossMinCorr'))
        'encode/audio/aacCoder' = (Get-CvText -Key 'cfg.help.encode.audio.aacCoder')
        'encode/subtitles/toSrt' = (Get-CvText -Key 'cfg.help.encode.subtitles.toSrt')
        'encode/subtitles/defaultLang' = (Get-CvText -Key 'cfg.help.encode.subtitles.defaultLang')
        'encode/subtitles/textCodecs' = (Get-CvText -Key 'cfg.help.encode.subtitles.textCodecs')
        'encode/subtitles/imageExtensions' = (Get-CvText -Key 'cfg.help.encode.subtitles.imageExtensions')
        'encode/subtitles/dropEmpty' = (Get-CvText -Key 'cfg.help.encode.subtitles.dropEmpty')

        'customProfile' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.customProfile'))
        'customProfile/videoEncoder' = (Get-CvText -Key 'cfg.help.customProfile.videoEncoder')
        'customProfile/videoProfile' = (Get-CvText -Key 'cfg.help.customProfile.videoProfile')
        'customProfile/videoLevel' = (Get-CvText -Key 'cfg.help.customProfile.videoLevel')
        'customProfile/qmin' = (Get-CvText -Key 'cfg.help.customProfile.qmin')
        'customProfile/qmax' = (Get-CvText -Key 'cfg.help.customProfile.qmax')
        'customProfile/crf' = (Get-CvText -Key 'cfg.help.customProfile.crf')
        'customProfile/detectBorder' = (Get-CvText -Key 'cfg.help.customProfile.detectBorder')
        'customProfile/changeSize' = (Get-CvText -Key 'cfg.help.customProfile.changeSize')
        'customProfile/noUpscale' = (Get-CvText -Key 'cfg.help.customProfile.noUpscale')
        'customProfile/maxWidth' = (Get-CvText -Key 'cfg.help.customProfile.maxWidth')
        'customProfile/multipass' = (Get-CvText -Key 'cfg.help.customProfile.multipass')
        'customProfile/audioEncoder' = (Get-CvText -Key 'cfg.help.customProfile.audioEncoder')
        'customProfile/audioCodec' = (Get-CvText -Key 'cfg.help.customProfile.audioCodec')
        'customProfile/audioBitrate' = (Get-CvText -Key 'cfg.help.customProfile.audioBitrate')
        'customProfile/audioHz' = (Get-CvText -Key 'cfg.help.customProfile.audioHz')
        'customProfile/audioChannels' = (Get-CvText -Key 'cfg.help.customProfile.audioChannels')
        'customProfile/downmixMode' = (Get-CvText -Key 'cfg.help.customProfile.downmixMode')
        'customProfile/downmixCoeffs' = (Get-CvText -Key 'cfg.help.customProfile.downmixCoeffs')
        'customProfile/downmixCoeffs/center' = (Get-CvText -Key 'cfg.help.customProfile.downmixCoeffs.center')
        'customProfile/downmixCoeffs/front' = (Get-CvText -Key 'cfg.help.customProfile.downmixCoeffs.front')
        'customProfile/downmixCoeffs/surround' = (Get-CvText -Key 'cfg.help.customProfile.downmixCoeffs.surround')

        'encode/video/border' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.video.border'))
        'encode/video/border/start' = (Get-CvText -Key 'cfg.help.encode.video.border.start')
        'encode/video/border/duration' = (Get-CvText -Key 'cfg.help.encode.video.border.duration')
        'encode/video/border/samples' = (Get-CvText -Key 'cfg.help.encode.video.border.samples')
        'encode/video/border/autoAcceptPct' = (Get-CvText -Key 'cfg.help.encode.video.border.autoAcceptPct')
        'encode/video/border/autoAcceptMinMargin' = (Get-CvText -Key 'cfg.help.encode.video.border.autoAcceptMinMargin')
        'encode/video/border/autoSamples' = (Get-CvText -Key 'cfg.help.encode.video.border.autoSamples')
        'encode/video/border/autoMaxCropPct' = (Get-CvText -Key 'cfg.help.encode.video.border.autoMaxCropPct')
        'encode/video/border/autoDuration' = (Get-CvText -Key 'cfg.help.encode.video.border.autoDuration')
        'encode/video/border/minCropPct' = (Get-CvText -Key 'cfg.help.encode.video.border.minCropPct')
        'encode/video/border/endSkip' = (Get-CvText -Key 'cfg.help.encode.video.border.endSkip')
        'encode/video/border/filmMinutes' = (Get-CvText -Key 'cfg.help.encode.video.border.filmMinutes')
        'encode/video/border/startFilm' = (Get-CvText -Key 'cfg.help.encode.video.border.startFilm')
        'encode/video/border/endSkipFilm' = (Get-CvText -Key 'cfg.help.encode.video.border.endSkipFilm')
        'encode/video/border/autoSkipFactor' = (Get-CvText -Key 'cfg.help.encode.video.border.autoSkipFactor')


        'preview' = (Get-CvText -Key 'cfg.help.preview')
        'preview/start' = (Get-CvText -Key 'cfg.help.preview.start')
        'preview/seconds' = (Get-CvText -Key 'cfg.help.preview.seconds')
        'preview/syncSeconds' = (Get-CvText -Key 'cfg.help.preview.syncSeconds')
        'preview/player' = (Get-CvText -Key 'cfg.help.preview.player')
        'preview/playerExe' = (Get-CvText -Key 'cfg.help.preview.playerExe')
        'preview/subtitleEditor' = (Get-CvText -Key 'cfg.help.preview.subtitleEditor')
        'preview/subtitleEditorExe' = (Get-CvText -Key 'cfg.help.preview.subtitleEditorExe')
        'preview/subtitleTempHours' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.preview.subtitleTempHours'))

        'encode/audio/volume' = (Get-CvText -Key 'cfg.help.encode.audio.volume')
        'encode/audio/volume/method' = (Get-CvText -Key 'cfg.help.encode.audio.volume.method' -Values @(((Get-CvVolumeMethodValues) -join ' | ')))
        'encode/audio/volume/peakTarget' = (Get-CvText -Key 'cfg.help.encode.audio.volume.peakTarget')
        'encode/audio/volume/loudnorm' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.encode.audio.volume.loudnorm'))
        'encode/audio/volume/loudnorm/I' = (Get-CvText -Key 'cfg.help.encode.audio.volume.loudnorm.I')
        'encode/audio/volume/loudnorm/TP' = (Get-CvText -Key 'cfg.help.encode.audio.volume.loudnorm.TP')
        'encode/audio/volume/loudnorm/LRA' = (Get-CvText -Key 'cfg.help.encode.audio.volume.loudnorm.LRA')

        'postprocess' = (Get-CvText -Key 'cfg.help.postprocess')
        'postprocess/stripTags' = (Get-CvText -Key 'cfg.help.postprocess.stripTags')
        'postprocess/mkvpropedit' = (Get-CvText -Key 'cfg.help.postprocess.mkvpropedit')
        'postprocess/attachments' = (Get-CvText -Key 'cfg.help.postprocess.attachments')
        'postprocess/attachments/keep' = (Get-CvText -Key 'cfg.help.postprocess.attachments.keep')
        'postprocess/attachments/fonts' = (Get-CvText -Key 'cfg.help.postprocess.attachments.fonts')
        'postprocess/attachments/covers' = (Get-CvText -Key 'cfg.help.postprocess.attachments.covers')
        'postprocess/attachments/other' = (Get-CvText -Key 'cfg.help.postprocess.attachments.other')

        'behavior' = (Get-CvText -Key 'cfg.help.behavior')
        'behavior/cleanTemps' = (Get-CvText -Key 'cfg.help.behavior.cleanTemps')
        'behavior/separateWindow' = (Get-CvText -Key 'cfg.help.behavior.separateWindow')
        'behavior/lockCloseButton' = (Get-CvText -Key 'cfg.help.behavior.lockCloseButton')
        'behavior/log' = (Get-CvText -Key 'cfg.help.behavior.log')
        'behavior/workers' = (Get-CvText -Key 'cfg.help.behavior.workers')
        'behavior/installLockWaitSec' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.behavior.installLockWaitSec'))
        'behavior/requireHashUnattended' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.behavior.requireHashUnattended'))
        'behavior/retries' = (Get-CvText -Key 'cfg.help.behavior.retries')
        'console/asciiMarks' = (Get-CvText -Key 'cfg.help.console.asciiMarks')
        'behavior/progress' = (Get-CvText -Key 'cfg.help.behavior.progress')
        'behavior/promptTimeout' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout')
        'behavior/promptTimeout/default' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.default')
        'behavior/promptTimeout/sync' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.sync')
        'behavior/promptTimeout/border' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.border')
        'behavior/promptTimeout/animation' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.animation')
        'behavior/promptTimeout/anamorphic' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.anamorphic')
        'behavior/promptTimeout/audioSync' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.audioSync')
        'behavior/promptTimeout/video' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.video')
        'behavior/promptTimeout/audio' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.audio')
        'behavior/promptTimeout/subtitle' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.subtitle')
        'behavior/promptTimeout/subtitleLang' = (Get-CvText -Key 'cfg.help.behavior.promptTimeout.subtitleLang')
        'behavior/promptTimeoutStopOnType' = (Get-CvText -Key 'cfg.help.behavior.promptTimeoutStopOnType')

        'debug' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.debug'))
        'debug/enabled' = (Get-CvText -Key 'cfg.help.debug.enabled')
        'debug/pausePerCommand' = (Get-CvText -Key 'cfg.help.debug.pausePerCommand')

        'test' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.test'))
        'test/enabled' = (Get-CvText -Key 'cfg.help.test.enabled')
        'test/minutes' = (Get-CvText -Key 'cfg.help.test.minutes')
        'test/betaDownmix' = (Get-CvText -Key 'cfg.help.test.betaDownmix')
        'test/betaMkvmergeAvi' = (Get-CvText -Key 'cfg.help.test.betaMkvmergeAvi')

        'console' = (Get-CvText -Key 'cfg.help.console')
        'console/background' = (Get-CvText -Key 'cfg.help.console.background')
        'console/foreground' = (Get-CvText -Key 'cfg.help.console.foreground')
        'console/font' = (Get-CvText -Key 'cfg.help.console.font')
        'console/fontSize' = (Get-CvText -Key 'cfg.help.console.fontSize')
        'console/windowWidth' = (Get-CvText -Key 'cfg.help.console.windowWidth')
        'console/windowHeight' = (Get-CvText -Key 'cfg.help.console.windowHeight')
        'console/sepWidth' = (Get-CvText -Key 'cfg.help.console.sepWidth')
        'console/progressBarWidth' = (Get-CvText -Key 'cfg.help.console.progressBarWidth')

        'gui' = (Get-CvText -Key 'cfg.help.gui')
        'ui' = (Get-CvText -Key 'cfg.help.ui')
        'ui/language' = (Get-CvText -Key 'cfg.help.ui.language')

        'gui/theme' = (Get-CvText -Key 'cfg.help.gui.theme')
        'gui/rememberLayout' = (Get-CvText -Key 'cfg.help.gui.rememberLayout')
        'gui/confirmCloseWithWorkers' = (Get-CvText -Key 'cfg.help.gui.confirmCloseWithWorkers')
        'gui/queueWidth' = (Get-CvText -Key 'cfg.help.gui.queueWidth')
        'gui/queueHeight' = (Get-CvText -Key 'cfg.help.gui.queueHeight')
        'gui/queueRefreshMs' = (Get-CvText -Key 'cfg.help.gui.queueRefreshMs')
        'gui/queueIdleRefreshMs' = (Get-CvText -Key 'cfg.help.gui.queueIdleRefreshMs')
        'gui/queueRefreshOnActivate' = (Get-CvText -Key 'cfg.help.gui.queueRefreshOnActivate')
        'gui/queueFollowWorker' = (Get-CvText -Key 'cfg.help.gui.queueFollowWorker')
        'gui/queueStartGraceSec' = (Get-CvText -Key 'cfg.help.gui.queueStartGraceSec')
        'gui/queueFollowHoldSec' = (Get-CvText -Key 'cfg.help.gui.queueFollowHoldSec')
        'gui/testScreen' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.testScreen'))
        'gui/testScreenNumber' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.testScreenNumber'))
        'gui/identifyMonitorsSec' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.identifyMonitorsSec'))
        'gui/jobListRowsMin' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.jobListRowsMin'))
        'gui/jobListRowsMax' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.jobListRowsMax'))
        'gui/queueDoneProbe' = (Get-CvText -Key 'cfg.help.gui.queueDoneProbe')
        'gui/queueDoneTolerance' = (Get-CvText -Key 'cfg.help.gui.queueDoneTolerance')
        'gui/queueQualityProbe' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.queueQualityProbe'))
        'gui/queueQualityTolerance' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.queueQualityTolerance'))
        'gui/bringToFront' = (Get-CvText -Key 'cfg.help.gui.bringToFront')
        'gui/minimizeToTray' = (Get-CvText -Key 'cfg.help.gui.minimizeToTray')
        'gui/trayBalloonMs' = (Get-CvText -Key 'cfg.help.gui.trayBalloonMs')
        'gui/trayAnimation' = (Get-CvText -Key 'cfg.help.gui.trayAnimation')
        'gui/trayAnimMs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.trayAnimMs'))
        'gui/taskbarProgress' = (Get-CvText -Key 'cfg.help.gui.taskbarProgress')
        'gui/singleInstance' = (Get-CvText -Key 'cfg.help.gui.singleInstance')
        'gui/singleInstancePollMs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.singleInstancePollMs'))
        'gui/splash' = (Get-CvText -Key 'cfg.help.gui.splash')
        'gui/splashTimeoutSec' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.splashTimeoutSec'))
        'gui/askConfigKey' = (Get-CvText -Key 'cfg.help.gui.askConfigKey')
        'gui/configSearchDelayMs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.configSearchDelayMs'))
        'gui/setupTaskPollMs' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.gui.setupTaskPollMs'))
        'gui/previewCropOnAsk' = (Get-CvText -Key 'cfg.help.gui.previewCropOnAsk')
        'gui/focusSaveCropPct' = (Get-CvText -Key 'cfg.help.gui.focusSaveCropPct')
        'gui/prepareAutoClose' = (Get-CvText -Key 'cfg.help.gui.prepareAutoClose')
        'gui/prepareAutoCloseMs' = (Get-CvText -Key 'cfg.help.gui.prepareAutoCloseMs')
        'gui/setupWidth' = (Get-CvText -Key 'cfg.help.gui.setupWidth')
        'gui/setupHeight' = (Get-CvText -Key 'cfg.help.gui.setupHeight')
        'gui/queueSplitPercent' = (Get-CvText -Key 'cfg.help.gui.queueSplitPercent')

        'paths' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.paths'))
        'paths/base' = (Get-CvText -Key 'cfg.help.paths.base')
        'paths/original' = (Get-CvText -Key 'cfg.help.paths.original')
        'paths/proceso' = (Get-CvText -Key 'cfg.help.paths.proceso')
        'paths/convertido' = (Get-CvText -Key 'cfg.help.paths.convertido')
        'paths/logs' = (Get-CvText -Key 'cfg.help.paths.logs')

        'profiles' = ((Get-CvConfigAdvancedMark) + (Get-CvText -Key 'cfg.help.profiles'))
        'defaultProfile' = (Get-CvText -Key 'cfg.help.defaultProfile')
    }
    $script:CvConfigHelpCache = @{
        Lang = $idioma
        Map  = $map
    }
    return $map.Clone()
}

function Get-CvConfigPathKeys {
    <#
        Las claves de config.json que son una RUTA, y de que tipo: 'folder' (una carpeta) o 'file'
        (un ejecutable). Catalogo, como el resto: el editor en VENTANA le pone a esas claves un
        boton para buscarla con el explorador en vez de tener que escribirla a mano (y acertar).

        Se escriben con el mismo formato que la ayuda ('seccion/clave').
    #>
    @{
        'paths/base'                = 'folder'
        'paths/original'            = 'folder'
        'paths/proceso'             = 'folder'
        'paths/convertido'          = 'folder'
        'paths/logs'                = 'folder'
        'preview/playerExe'         = 'file'
        'preview/subtitleEditorExe' = 'file'
    }
}

function Get-CvConfigPathKind {
    <# PURO. 'folder', 'file' o '' para una clave ('seccion/clave'), segun Get-CvConfigPathKeys. #>
    param([string]$Path)
    $mapa = Get-CvConfigPathKeys
    $k = "$Path".Trim('/')
    if ($mapa.ContainsKey($k)) { return "$($mapa[$k])" }
    return ''
}

function Get-CvConfigHelpShared {
    <#
        El catalogo de ayuda (Get-CvConfigHelp) SIN copiarlo, para quien solo LEE una entrada: el
        editor pregunta 'es avanzada' y 'que dice la ayuda' una vez por opcion, y copiar ~200 entradas
        en cada pregunta era la mitad de lo que costaba. No se modifica lo que devuelve.
    #>
    # Solo se monta si no esta o es de otro idioma (Get-CvConfigHelp devuelve una COPIA: llamarla
    # siempre 'por si acaso' era volver a copiar en cada pregunta).
    if ($null -eq $script:CvConfigHelpCache -or "$($script:CvConfigHelpCache.Lang)" -ne "$(Get-CvLanguage)") { [void](Get-CvConfigHelp) }
    return $script:CvConfigHelpCache.Map
}

function Get-CvHelpFor {
    <#
        Ayuda de una opcion por su ruta ('seccion/clave'); '' si no hay entrada. Quita el marcador de
        opcion AVANZADA ('[av] ', ver Get-CvConfigAdvancedMark) si lo lleva: es metadato para el
        editor, no parte del texto que se enseña.
    #>
    param([string]$Path)
    $h = Get-CvConfigHelpShared
    if (-not $h.ContainsKey($Path)) { return '' }
    $t = "$($h[$Path])"
    $m = Get-CvConfigAdvancedMark
    if ($t.StartsWith($m)) { $t = $t.Substring($m.Length) }
    return $t
}

function Get-CvConfigDefaultValue {
    <#
        Valor POR DEFECTO (de Get-CvConfigDefaults) de una opcion, por su ruta con '/' ('seccion/clave',
        'seccion/sub/clave'). Devuelve $null si la ruta no existe. Lo usa el editor de setup para marcar
        el default real (no el valor actual). Los defaults son todo [ordered]@{}, asi que se navega por
        clave nivel a nivel.
    #>
    param([string]$Path)
    # El arbol compartido (solo se lee): esta se llama una vez por OPCION al montar el editor.
    $node = Get-CvConfigDefaultsShared
    foreach ($seg in ($Path -split '/')) {
        if ($node -isnot [System.Collections.IDictionary] -or -not $node.Contains($seg)) { return $null }
        $node = $node[$seg]
    }
    # Coma unaria: sin ella PowerShell DESENVUELVE un array de un solo elemento y el default de, por
    # ejemplo, downloads/ffmpeg/versionArgs (['-version']) salia como la cadena '-version'. Eso hacia
    # que toda lista de 1 elemento pareciera distinta del default (Test-CvCfgIsDefault compara la
    # serializacion JSON). Para un escalar el comportamiento no cambia (la tuberia lo desenvuelve).
    # Una lista o una seccion, COPIADAS: el arbol es el compartido (Get-CvConfigDefaultsShared), y
    # quien la tocara -el editor la mete en la config al 'Volver al valor por defecto'- lo cambiaria
    # para todos.
    if ($node -is [System.Collections.IDictionary] -or $node -is [array]) {
        # Asignada primero: Copy-CvConfigNode ya devuelve la lista con su coma, y ',(...)' encima la
        # envolvia DOS veces (quien la leia recibia una lista dentro de otra).
        $copia = Copy-CvConfigNode -Node $node
        return ,$copia
    }
    return ,$node
}

function ConvertTo-CvPromptTimeouts {
    <#
        Normaliza behavior.promptTimeout a un [ordered]@{ tipo = segundos(int) } con 'default'
        garantizado. Acepta un objeto (ordered/PSCustomObject) o el formato antiguo escalar (que se
        interpreta como el generico 'default'). Los tipos ausentes o -1 heredan de 'default' en
        tiempo de resolucion (Get-CvPromptTimeout), aqui solo se convierte a enteros.
    #>
    param($Node)
    $map = [ordered]@{ default = 0 }
    if ($null -eq $Node) { return $map }
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in @($Node.Keys)) { $map["$k"] = [int]$Node[$k] }
    }
    elseif ($Node -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Node.PSObject.Properties) { $map["$($p.Name)"] = [int]$p.Value }
    }
    else {
        # formato antiguo: un solo numero = timeout generico
        $n = 0; if ([int]::TryParse("$Node", [ref]$n)) { $map['default'] = $n }
    }
    if (-not $map.Contains('default')) { $map['default'] = 0 }
    return $map
}

function Get-CvConfigDir {
    <# La carpeta de las configuraciones: <raiz>\config (ahi van config.json, config.debug.json...). #>
    param([Parameter(Mandatory)][string]$Root)
    return (Join-Path $Root 'config')
}

function Get-CvDefaultConfigPath {
    <#
        El config que se usa cuando no se dice otra cosa: <raiz>\config\config.json.

        Con RESPALDO al de la raiz: hasta la 4.7.3 vivia arriba, asi que si alguien actualiza el
        programa y no ha movido su fichero, se sigue usando el suyo en vez de arrancar con los
        valores de fabrica y dejarle la sensacion de que ha perdido la configuracion. Si no existe
        ninguno de los dos, se devuelve el nuevo: es donde se creara al guardar.
    #>
    param([Parameter(Mandatory)][string]$Root)
    $nuevo = Join-Path (Get-CvConfigDir -Root $Root) 'config.json'
    if (Test-Path -LiteralPath $nuevo) { return $nuevo }
    $viejo = Join-Path $Root 'config.json'
    if (Test-Path -LiteralPath $viejo) { return $viejo }
    return $nuevo
}

function Resolve-CvConfigPathArg {
    <#
        Resuelve el argumento -Config de bin\Convert.ps1 / bin\setup.ps1 a una ruta completa:
        vacio = el de por defecto (Get-CvDefaultConfigPath); relativo = respecto al directorio
        actual; absoluto = tal cual.
    #>
    param([Parameter(Mandatory)][string]$Root, [string]$Config = '')
    if ([string]::IsNullOrWhiteSpace($Config)) { return (Get-CvDefaultConfigPath -Root $Root) }
    if ([System.IO.Path]::IsPathRooted($Config)) { return $Config }
    return (Join-Path (Get-Location).Path $Config)
}

# El ultimo config que no se pudo leer (ruta: motivo), o '' (ver Get-CvConfigLoadError).
$script:CvConfigError = ''

function Get-CvConfigLoadError {
    <# Si el ultimo Get-CvConfig no pudo leer el fichero (y siguio con los valores de serie), por que. #>
    return "$script:CvConfigError"
}

function Get-CvConfig {
    <#
        Carga config.json (si existe) sobre los valores por defecto, por secciones.
        Cualquier clave ausente en el json usa el valor por defecto (fusion profunda).
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        # Ruta explicita al config (parametro -Config de Convert/setup). Vacio = Root\config.json.
        [string]$Path = ''
    )
    $cfg = Get-CvConfigDefaults
    $script:CvConfigError = ''
    $path = if ([string]::IsNullOrWhiteSpace($Path)) { Get-CvDefaultConfigPath -Root $Root } else { $Path }
    # Leido en UTF-8 y con ruta LITERAL (Read-CvJsonFile), como lo escribe Save-CvConfigFile. Con
    # 'Get-Content -Raw' PowerShell 5.1 lo leia en ANSI (el fichero no lleva BOM): 'D:\Videos' con
    # tilde llegaba roto y el programa trabajaba en OTRA carpeta (medido); y una ruta con corchetes
    # se tomaba por un comodin.
    if (Test-Path -LiteralPath $path) {
        try {
            $json = Read-CvJsonFile -Path $path
            Merge-CvConfig -Default $cfg -Override $json
            # La semilla del perfil personalizado sigue al encode.* YA fusionado, salvo lo que el
            # usuario fijo a mano en su customProfile.
            $propios = @()
            if ($null -ne $json -and $json.PSObject.Properties['customProfile'] -and $null -ne $json.customProfile) {
                $propios = @($json.customProfile.PSObject.Properties | ForEach-Object { $_.Name })
            }
            Sync-CvCustomProfileSeeds -Cfg $cfg -Except $propios
        } catch {
            Write-Host (Get-CvText -Key 'cf.malo' -Values @($_.Exception.Message)) -ForegroundColor Yellow
            # Y se apunta: un worker de la cola corre con la consola oculta, y ese aviso no lo veia
            # nadie mientras trabajaba con los valores de serie. Start-CvSession lo deja en el log.
            $script:CvConfigError = ("{0}: {1}" -f $path, $_.Exception.Message)
        }
    }
    return $cfg
}

# ---------- ACCESO GENERICO A NODOS (PSCustomObject de ConvertFrom-Json e IDictionary) ----------

function Get-CvNodeKind($v) {
    if ($null -eq $v)                                        { return 'null' }
    if ($v -is [bool])                                       { return 'bool' }
    if ($v -is [string])                                     { return 'string' }
    if ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [single] -or $v -is [decimal]) { return 'number' }
    if ($v -is [System.Collections.IDictionary])             { return 'object' }
    if ($v -is [System.Management.Automation.PSCustomObject]){ return 'object' }
    if ($v -is [System.Collections.IEnumerable])             { return 'array' }
    return 'string'
}
function Get-CvNodeKeys($node) {
    if ($node -is [System.Collections.IDictionary]) { return @($node.Keys) }
    # Nota: en un PSCustomObject sin propiedades, .Name devuelve $null y @($null) daria una
    # clave fantasma; filtramos nulos/vacios para que un objeto vacio de 0 claves.
    if ($node) { return @($node.PSObject.Properties.Name | Where-Object { -not [string]::IsNullOrEmpty($_) }) }
    return @()
}
function Get-CvNodeVal($node, $key) {
    # La coma unaria evita que PowerShell desenvuelva un array de 1 elemento al retornar.
    if ($node -is [System.Collections.IDictionary]) { return , $node[$key] }
    return , $node.$key
}
function Set-CvNodeVal($node, $key, $value) {
    if ($node -is [System.Collections.IDictionary]) { $node[$key] = $value }
    else { $node.$key = $value }
}

# ---------- SERIALIZADOR JSON PROPIO (4 espacios, arrays de escalares en linea) ----------

function ConvertTo-CvJsonString([string]$s) {
    $e = $s.Replace('\','\\').Replace('"','\"').Replace("`r",'\r').Replace("`n",'\n').Replace("`t",'\t')
    # Cualquier OTRO caracter de control (U+0000-U+001F: un salto de pagina o un caracter raro pegado
    # al copiar una ruta) se escribe como \uXXXX. Tal cual, dejaba un JSON INVALIDO, y al leerlo el
    # programa volvia en silencio a los valores de fabrica.
    if ($e -match '[\x00-\x1F]') {
        $sb = New-Object System.Text.StringBuilder
        foreach ($ch in $e.ToCharArray()) {
            if ([int]$ch -lt 32) { [void]$sb.AppendFormat('\u{0:x4}', [int]$ch) } else { [void]$sb.Append($ch) }
        }
        $e = $sb.ToString()
    }
    return '"' + $e + '"'
}
function Format-CvNumber($n) {
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    if ($n -is [double] -or $n -is [single] -or $n -is [decimal]) { return ([double]$n).ToString($inv) }
    return ([long]$n).ToString($inv)
}
function ConvertTo-CvJson {
    param($Node, [int]$Indent = 0)
    $pad  = '    ' * $Indent
    $pad1 = '    ' * ($Indent + 1)
    switch (Get-CvNodeKind $Node) {
        'object' {
            $keys = @(Get-CvNodeKeys $Node)
            if ($keys.Count -eq 0) { return '{}' }
            $parts = @()
            foreach ($k in $keys) {
                $parts += ('{0}{1}: {2}' -f $pad1, (ConvertTo-CvJsonString "$k"), (ConvertTo-CvJson (Get-CvNodeVal $Node $k) ($Indent + 1)))
            }
            return "{`n" + ($parts -join ",`n") + "`n$pad}"
        }
        'array' {
            $items = @($Node)
            if ($items.Count -eq 0) { return '[]' }
            $allScalar = $true
            $nodeKinds = @(
                'object'
                'array'
            )
            foreach ($it in $items) { if ((Get-CvNodeKind $it) -in $nodeKinds) { $allScalar = $false; break } }
            if ($allScalar) {
                $vals = foreach ($it in $items) { ConvertTo-CvJson $it 0 }
                return '[' + ($vals -join ', ') + ']'
            }
            $parts = foreach ($it in $items) { $pad1 + (ConvertTo-CvJson $it ($Indent + 1)) }
            return "[`n" + ($parts -join ",`n") + "`n$pad]"
        }
        'bool'   { if ($Node) { return 'true' } else { return 'false' } }
        'number' { return (Format-CvNumber $Node) }
        'null'   { return 'null' }
        default  { return (ConvertTo-CvJsonString "$Node") }
    }
}

# ---------- APLICAR SOLO LOS CAMBIOS (para que el editor no reescriba todo config.json) ----------

function Get-CvChildNode {
    <# Devuelve el subnodo objeto $Node[$Key]; si no existe (o no es objeto) lo crea vacio. #>
    param($Node, [string]$Key)
    if ($Node -is [System.Collections.IDictionary]) {
        if (-not $Node.Contains($Key) -or (Get-CvNodeKind $Node[$Key]) -ne 'object') { $Node[$Key] = [ordered]@{} }
        return $Node[$Key]
    }
    if (-not $Node.PSObject.Properties[$Key]) { $Node | Add-Member -NotePropertyName $Key -NotePropertyValue ([pscustomobject]@{}) -Force }
    elseif ((Get-CvNodeKind $Node.$Key) -ne 'object') { $Node.$Key = [pscustomobject]@{} }
    return $Node.$Key
}

function Set-CvChildLeaf {
    <# Fija $Node[$Key] = $Value, creando la propiedad si falta (PSCustomObject o IDictionary). #>
    param($Node, [string]$Key, $Value)
    if ($Node -is [System.Collections.IDictionary]) { $Node[$Key] = $Value; return }
    if ($Node.PSObject.Properties[$Key]) { $Node.$Key = $Value }
    else { $Node | Add-Member -NotePropertyName $Key -NotePropertyValue $Value -Force }
}

function Remove-CvChild {
    <# Elimina la clave $Key de $Node (PSCustomObject o IDictionary). #>
    param($Node, [string]$Key)
    if ($Node -is [System.Collections.IDictionary]) { if ($Node.Contains($Key)) { $Node.Remove($Key) }; return }
    if ($Node.PSObject.Properties[$Key]) { $Node.PSObject.Properties.Remove($Key) }
}

function Get-CvConfigAdvancedMark {
    <#
        Marcador que declara una opcion como AVANZADA. Va al PRINCIPIO de su texto en el catalogo de
        ayuda (Get-CvConfigHelp), que ya es el registro por-opcion: asi el nivel se define JUNTO a la
        opcion y no hace falta una lista paralela de rutas que se desincronice al renombrar algo.
        Get-CvHelpFor lo quita (nadie lo ve) y Test-CvConfigAdvanced lo lee.
    #>
    '[av] '
}

function Test-CvConfigAdvanced {
    <#
        $true si esa ruta del config esta marcada como AVANZADA en el catalogo de ayuda. Comparacion
        EXACTA de la ruta: quien oculta el subarbol entero es el llamador (el editor), que al topar
        con una rama avanzada no baja por ella.
    #>
    param([string]$Path)
    $h = Get-CvConfigHelpShared
    if (-not $h.ContainsKey("$Path")) { return $false }
    return ("$($h["$Path"])").StartsWith((Get-CvConfigAdvancedMark))
}

function Get-CvConfigAdvancedPaths {
    <# Rutas marcadas como avanzadas, DERIVADAS del catalogo de ayuda (no es una segunda lista: se
       calcula). Util para documentar y para los tests. #>
    @(Get-CvConfigHelp).Keys | Where-Object { Test-CvConfigAdvanced -Path $_ } | Sort-Object
}

function Test-CvCfgIsDefault {
    <#
        PURO. $true si el valor de una clave es EL DE FABRICA. Compara por serializacion JSON, la
        MISMA regla con la que Update-CvConfigEdits decide si una clave se guarda en el fichero o se
        borra de el: asi lo que el editor resalta como "editado" es exactamente lo que acabara
        escrito en config.json, sin criterios paralelos que se desincronicen.
        Un valor presente cuyo default es $null (clave que no existe de fabrica) cuenta como NO default.
    #>
    param($Value, $Default)
    # Atajo para lo mas comun -texto, si/no o entero, del MISMO tipo-: ahi comparar directamente da
    # lo mismo que comparar su JSON (que es inyectivo para esos tipos) y cuesta casi nada. El editor
    # lo pregunta una vez por opcion y serializar cada valor era ~1,6 ms por pregunta. Lo demas
    # (decimales, listas, secciones, tipos distintos), por JSON como siempre.
    if ($null -ne $Value -and $null -ne $Default -and $Value.GetType() -eq $Default.GetType()) {
        if ($Value -is [string]) { return [string]::Equals($Value, $Default, [System.StringComparison]::Ordinal) }
        if ($Value -is [bool] -or $Value -is [int] -or $Value -is [long]) { return ($Value -eq $Default) }
    }
    return ((ConvertTo-CvJson $Value 0) -ceq (ConvertTo-CvJson $Default 0))
}

function Update-CvConfigEdits {
    <#
        Aplica en $Target (config.json crudo) SOLO las hojas que cambiaron entre $Before y $Edited:
          - si el nuevo valor es IGUAL al default -> se ELIMINA de $Target (se usara el default).
          - si DIFIERE del default                -> se fija en $Target.
        Las hojas no editadas no se tocan (un config completo conserva lo no editado). Las
        secciones que quedan vacias tras eliminar se podan. Compara por serializacion JSON.
    #>
    param($Edited, $Before, $Default, $Target)
    $bkeys = @(Get-CvNodeKeys $Before)
    $dkeys = @(Get-CvNodeKeys $Default)
    foreach ($key in @(Get-CvNodeKeys $Edited)) {
        $ev = Get-CvNodeVal $Edited $key
        $bv = if ($bkeys -contains $key) { Get-CvNodeVal $Before $key } else { $null }
        # sin cambios respecto al inicio de la edicion -> no tocar
        if (($bkeys -contains $key) -and ((ConvertTo-CvJson $ev 0) -ceq (ConvertTo-CvJson $bv 0))) { continue }

        $dv = if ($dkeys -contains $key) { Get-CvNodeVal $Default $key } else { $null }

        if ((Get-CvNodeKind $ev) -eq 'object' -and (Get-CvNodeKind $bv) -eq 'object') {
            # seccion con cambios dentro: recursar y podar si queda vacia
            $tchild = Get-CvChildNode -Node $Target -Key $key
            Update-CvConfigEdits -Edited $ev -Before $bv -Default $dv -Target $tchild
            if (@(Get-CvNodeKeys $tchild).Count -eq 0) { Remove-CvChild -Node $Target -Key $key }
        }
        elseif (($dkeys -contains $key) -and ((ConvertTo-CvJson $ev 0) -ceq (ConvertTo-CvJson $dv 0))) {
            Remove-CvChild -Node $Target -Key $key      # volvio al default -> quitar del json
        }
        else {
            Set-CvChildLeaf -Node $Target -Key $key -Value $ev   # distinto del default -> guardar
        }
    }
}

# ---------- LECTURA / ESCRITURA DE config.json ----------

function Repair-CvConfigArrays($cfg) {
    <#
        PS 5.1 ConvertFrom-Json desenvuelve los arrays de 1 elemento a escalar (["es"] -> "es").
        Forzamos a array los campos que del esquema deben serlo (se editan como lista / [...] ).
    #>
    if ($cfg.languages) {
        if ($null -ne $cfg.languages.audio)    { $cfg.languages.audio    = @($cfg.languages.audio) }
        if ($null -ne $cfg.languages.subtitle) { $cfg.languages.subtitle = @($cfg.languages.subtitle) }
    }
    if ($cfg.downloads) {
        foreach ($p in $cfg.downloads.PSObject.Properties) {
            $app = $p.Value
            if ($null -ne $app.files)       { $app.files       = @($app.files) }
            if ($app.PSObject.Properties['optionalFiles'] -and $null -ne $app.optionalFiles) { $app.optionalFiles = @($app.optionalFiles) }
            if ($null -ne $app.versionArgs) { $app.versionArgs = @($app.versionArgs) }
            if ($null -ne $app.dependsOn)   { $app.dependsOn   = @($app.dependsOn) }
        }
    }
    if ($cfg.PSObject.Properties['profiles'] -and $null -ne $cfg.profiles) { $cfg.profiles = @($cfg.profiles) }
    if ($cfg.encode -and $null -ne $cfg.encode.extensions) { $cfg.encode.extensions = @($cfg.encode.extensions) }
    if ($cfg.encode -and $cfg.encode.subtitles -and $null -ne $cfg.encode.subtitles.toSrt) { $cfg.encode.subtitles.toSrt = @($cfg.encode.subtitles.toSrt) }
    if ($cfg.encode -and $cfg.encode.video) {
        foreach ($k in @('copyGenPtsFormats', 'copyLossyCodecs')) {
            if ($cfg.encode.video.PSObject.Properties[$k] -and $null -ne $cfg.encode.video.$k) { $cfg.encode.video.$k = @($cfg.encode.video.$k) }
        }
    }
}
function Read-CvConfigFile {
    param([Parameter(Mandatory)][string]$Path)
    $cfg = Read-CvJsonFile -Path $Path
    Repair-CvConfigArrays $cfg
    return $cfg
}
function Save-CvConfigFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Config)
    # El JSON lo monta el formateador propio (ConvertTo-CvJson, que respeta el orden y la sangria
    # del fichero de configuracion); aqui solo se escribe. ATOMICO: si lo hay quien lo lee mientras
    # se guarda -los workers que abre la cola lo cargan al arrancar, y la cola y setup lo reescriben
    # (cache de la GPU, preferencias)-, y un worker que leia medio fichero se quedaba con los valores
    # de fabrica sin decir nada.
    $json = (ConvertTo-CvJson -Node $Config -Indent 0) -replace "`n", "`r`n"
    [void](Save-CvTextFile -Path $Path -Text ($json + "`r`n") -Atomic)
}

function Set-CvConfigValue {
    <#
        Guarda UN valor suelto en el fichero de configuracion, sin tocar nada mas: -Key es la ruta
        con barras ('gui/theme'). Se escribe sobre el config CRUDO, asi que un config minimo sigue
        minimo y lo que no se toca se queda con su formato.

        Es lo que necesita una ventana para recordar una preferencia que se cambia desde ella (el
        tema, por ejemplo) sin montar el editor entero. Devuelve @{ Ok; Error }.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        # AllowEmptyString: una clave vacia se contesta con @{ Ok = $false }, no con una excepcion
        # (esta funcion INFORMA de los fallos, que es lo que espera quien la llama desde una ventana).
        [Parameter(Mandatory)][AllowEmptyString()][string]$Key,
        $Value
    )
    try {
        # Sin fichero se empieza de VACIO, no de los valores de fabrica: escribirlos todos para guardar
        # una sola preferencia congelaba en el config cosas como la version de ffmpeg, y los cambios de
        # fabrica de las versiones siguientes ya no llegaban.
        $cfg = $(if (Test-Path -LiteralPath $Path) { Read-CvConfigFile -Path $Path } else { [pscustomobject]@{} })
        $partes = @("$Key" -split '/' | Where-Object { "$_" -ne '' })
        if ($partes.Count -eq 0) { return @{ Ok = $false; Error = 'clave vacia' } }
        # Get-CvChildNode CREA la seccion si falta, que es lo que hace falta aqui: un config minimo
        # puede no tener 'gui' todavia y aun asi se le puede guardar 'gui/theme'.
        $nodo = $cfg
        for ($i = 0; $i -lt ($partes.Count - 1); $i++) { $nodo = Get-CvChildNode -Node $nodo -Key $partes[$i] }
        Set-CvChildLeaf -Node $nodo -Key $partes[-1] -Value $Value
        Save-CvConfigFile -Path $Path -Config $cfg
        return @{ Ok = $true; Error = '' }
    } catch {
        return @{ Ok = $false; Error = "$($_.Exception.Message)" }
    }
}

function Reset-CvConfig {
    <#
        Restablece config.json a los valores por defecto, CONSERVANDO el catalogo de
        herramientas (seccion 'downloads' del config actual). Hace copia en <Path>.bak.

        Se escribe solo lo que se conserva (downloads), no todos los valores de serie: escritos, se
        quedaban CONGELADOS y un cambio de serie de una version nueva ya no le llegaba a quien hubiera
        restablecido (lo mismo que se arreglo en Set-CvConfigValue). Sin copia no se toca nada:
        devuelve $false si no se pudo hacer la copia, $true si se restablecio.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $cur = $null
    if (Test-Path -LiteralPath $Path) {
        try { Copy-Item -LiteralPath $Path -Destination "$Path.bak" -Force -ErrorAction Stop } catch { return $false }
        try {
            $cur = Read-CvConfigFile -Path $Path
        } catch { $cur = $null }
    }
    $nuevo = [ordered]@{}
    if ($cur -and $cur.PSObject.Properties['downloads'] -and $cur.downloads) { $nuevo['downloads'] = $cur.downloads }   # preservar herramientas
    Save-CvConfigFile -Path $Path -Config $nuevo
    return $true
}

Export-ModuleMember -Function *
