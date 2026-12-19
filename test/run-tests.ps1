<#
    run-tests.ps1 - Bateria de tests de los comandos del conversor.

    Ejecuta el PIPELINE REAL (el script Convert.ps1, fase worker desatendida) sobre las
    fixtures de test\ con un PERFIL TEST, en un area de trabajo AISLADA (carpetas temporales
    via la seccion 'paths' de config.json, restaurada al terminar), y verifica cada salida
    con ffprobe: codec de video recodificado, pistas de audio/subtitulos correctas,
    subtitulo forzado que conserva 'default', y ausencia de etiquetas basura.

    No es interactivo: los .job.json se generan por adelantado (con la seleccion real de
    audio via Select-AudioStream y de subtitulos via ConvertTo-SubSel), de modo que
    Convert.ps1 entra directo como worker y codifica sin preguntar.

    Uso:
      powershell -ExecutionPolicy Bypass -File test\run-tests.ps1                 # GPU (hevc_nvenc)
      powershell -ExecutionPolicy Bypass -File test\run-tests.ps1 -Encoder libx265 # CPU (portable)
      powershell -ExecutionPolicy Bypass -File test\run-tests.ps1 -Keep            # no borra el area temporal
      powershell -ExecutionPolicy Bypass -File test\run-tests.ps1 -BetaMkvmerge    # con la BETA test.betaMkvmergeAvi
#>
[CmdletBinding()]
param(
    [ValidateSet('hevc_nvenc','h264_nvenc','libx265','libx264','copy')]
    [string]$Encoder = 'hevc_nvenc',
    [switch]$Keep,
    # Ejecuta la bateria por la ruta de UNA SOLA PASADA: pone encode.onePass en el config
    # aislado (el volumen por defecto, 'loudnorm', ya es elegible). Misma verificacion de salidas.
    [switch]$OnePass,
    # Enciende la BETA test.betaMkvmergeAvi (copiar el video de un AVI con fotogramas B pasandolo por
    # mkvmerge, exacto). Necesita mkvmerge.exe (opcional de mkvtoolnix). Cambia lo que se espera de los
    # dos casos de AVI H.264 con fotogramas B: con ella salen exactos; sin ella, como siempre.
    [switch]$BetaMkvmerge
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$Root = Split-Path -Parent $PSScriptRoot
$Lib  = Join-Path $Root 'lib'
$modules = @(
    'Log'
    'Io'
    'I18n'
    'Config'
    'Context'
    'Console'
    'Gui'
    'Exec'
    'Job'
    'Tools'
    'MediaInfo'
    'Profile'
    'Video'
    'Audio'
    'Subtitle'
    'Multiplex'
    'Render'
    'OnePass'
    # La verificacion mira la marca que deja el multiplex en la salida (Get-CvOutputVideoSource).
    'WorkerCore'
)
foreach ($m in $modules) {
    Import-Module (Join-Path $Lib ("{0}.psm1" -f $m)) -Force
}

# --- Perfil test segun el encoder elegido ---
function New-TestProfile([string]$enc) {
    switch ($enc) {
        'hevc_nvenc' { New-CvProfile -VideoEncoder 'hevc_nvenc' -VideoProfile 'main10' -VideoLevel '5' -Qmin 1 -Qmax 23 -AudioEncoder 'aac_coder' -AudioBitrate '128k' }
        'h264_nvenc' { New-CvProfile -VideoEncoder 'h264_nvenc' -VideoLevel '5' -Qmin 1 -Qmax 23 -AudioEncoder 'aac_coder' -AudioBitrate '128k' }
        'libx265'    { New-CvProfile -VideoEncoder 'libx265' -Crf 30 -AudioEncoder 'aac_coder' -AudioBitrate '128k' }
        'libx264'    { New-CvProfile -VideoEncoder 'libx264' -Crf 30 -AudioEncoder 'aac_coder' -AudioBitrate '128k' }
        'copy'       { New-CvProfile -VideoEncoder 'copy' -AudioEncoder 'copy' }
    }
}
# Una entrada SINTETICA de -Seconds s (tamano pequeno, se codifica rapido) con audio y un subtitulo srt
# con solo DOS lineas: al principio y casi al final. Ese subtitulo 'escaso' es lo que destapaba el mal
# entrelazado (ver Get-InterleaveGap): hace falta que dure lo bastante, en 4 s no se ve.
function New-SparseSubsInput {
    param([string]$Path, [int]$Seconds, [string]$Rate = '24000/1001')
    $srt = [System.IO.Path]::ChangeExtension($Path, '.srt')
    $fin = [TimeSpan]::FromSeconds($Seconds - 5)
    Set-Content -LiteralPath $srt -Encoding ASCII -Value @(
        '1'
        '00:00:01,000 --> 00:00:03,000'
        'Principio'
        ''
        '2'
        ('{0:hh\:mm\:ss},000 --> {0:hh\:mm\:ss},900' -f $fin)
        'Final'
        ''
    )
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & "$($ctx.FFmpeg)" -v quiet -y -f lavfi -t $Seconds -i ("testsrc2=size=320x240:rate={0}" -f $Rate) `
        -f lavfi -t $Seconds -i 'sine=frequency=440:sample_rate=48000' -i $srt `
        -map 0:v -map 1:a -map 2:s -c:v libx264 -crf 20 -preset veryfast -pix_fmt yuv420p -c:a aac -c:s srt `
        -metadata:s:a:0 language=spa -metadata:s:s:0 language=spa $Path 2>&1 | Out-Null
    $ErrorActionPreference = $old
    Remove-Item -LiteralPath $srt -Force -ErrorAction SilentlyContinue
    return (Test-Path -LiteralPath $Path)
}

# Lo peor que se separa del VIDEO un paquete de audio o de subtitulo en el ORDEN DEL ARCHIVO: su tiempo
# menos el del ultimo video escrito antes que el, dentro del tramo con video (un audio que dura mas que
# el video va detras de su ultimo fotograma, y eso es legitimo). Bien entrelazado: decimas de segundo.
# Mal: el reproductor salta al video de un instante, el audio de ese instante esta en otra parte del
# archivo y se queda MUDO (caso real, VLC con las flechas). Pasaba al sacar los subtitulos de la misma
# entrada que el audio (multiplex con audio copiado; cambio de video de 'quedarse el original').
$maxInterleaveGap = 2.0
function Get-InterleaveGap {
    param([string]$File)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $vids = @(@((Get-MediaInfo -Context $ctx -File $File).streams) | Where-Object { $_.codec_type -eq 'video' } | ForEach-Object { [int]$_.index })
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& "$($ctx.FFprobe)" -v error -show_entries packet=stream_index,pts_time -of csv=p=0 $File 2>$null)
    $ErrorActionPreference = $old
    # Dos pasadas sobre las lineas, sin acumular (un '+=' por paquete es cuadratico en PowerShell).
    $vMax = -1.0
    foreach ($l in $lines) {
        $c = "$l".Split(',')
        $t = 0.0
        if ($c.Count -ge 2 -and ($vids -contains [int]$c[0]) -and [double]::TryParse($c[1], [System.Globalization.NumberStyles]::Float, $inv, [ref]$t) -and $t -gt $vMax) { $vMax = $t }
    }
    $gap = 0.0
    $v = $null
    foreach ($l in $lines) {
        $c = "$l".Split(',')
        $t = 0.0
        if ($c.Count -lt 2 -or -not [double]::TryParse($c[1], [System.Globalization.NumberStyles]::Float, $inv, [ref]$t)) { continue }
        if ($vids -contains [int]$c[0]) { $v = $t; continue }
        if ($null -eq $v -or $t -gt $vMax) { continue }
        $d = [math]::Abs($t - $v)
        if ($d -gt $gap) { $gap = $d }
    }
    return $gap
}

# La huella de cada fotograma decodificado del video (framemd5), en orden: dos archivos con la misma
# lista tienen la MISMA imagen fotograma a fotograma (para comprobar que una copia es exacta).
function Get-FrameHashes {
    param([string]$File)
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $h = @(& "$($ctx.FFmpeg)" -v error -i $File -map 0:v:0 -f framemd5 - 2>$null | Where-Object { "$_" -notmatch '^#' } | ForEach-Object { ("$_".Split(',')[-1]).Trim() })
    $ErrorActionPreference = $old
    return ,$h
}

$expectedVCodec = @{
    hevc_nvenc = 'hevc'
    libx265    = 'hevc'
    h264_nvenc = 'h264'
    libx264    = 'h264'
    copy       = $null
}[$Encoder]

# --- Fixtures y lo que se espera de cada salida ---
#   subCount     : nº de subtitulos esperados en la salida
#   forcedDefault: si el (unico) subtitulo debe salir forced=1 default=1
#   audioMin     : nº minimo de pistas de audio esperadas
#   resize       : (opcional) escalado a aplicar en el job (p.ej. '1280:-2')
#   width        : (opcional) ancho esperado en la salida cuando hay resize
$expect = [ordered]@{
    # Muestras base (variedad de entrada): recodifican video, 1 audio, 0 subtitulos.
    'video-1080p-basico.mp4'                 = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'base 1080p h264'
    }
    'video-1080p-60fps-audio51-und.mp4'      = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = '60 fps + audio 5.1'
    }
    'video-4k-2160p-resize.mp4'              = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        resize        = '1280:-2'
        width         = 1280
        note          = 'RESIZE 4K -> 1280 de ancho'
    }
    'entrada-codec-h265.mp4'                 = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'entrada HEVC'
    }
    'entrada-codec-vp9.mp4'                  = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'entrada VP9'
    }
    'entrada-contenedor-avi-720p.avi'        = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'contenedor AVI'
    }
    'entrada-contenedor-mp4-1080p.mp4'       = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'contenedor MP4'
    }
    # Fixtures multipista (seleccion de audio/subtitulos).
    'subs-forzado-predefinido.mkv'           = @{
        subCount      = 1
        forcedDefault = $true
        audioMin      = 1
        note          = 'forzado+predefinido conserva default'
    }
    'audio-y-subs-multiidioma.mkv'           = @{
        subCount      = 2
        forcedDefault = $true
        audioMin      = 1
        note          = 'spa: forzado (1o) + completo'
    }
    'subs-varios-completos-espanol-menu.mkv' = @{
        subCount      = 3
        forcedDefault = $true
        audioMin      = 1
        note          = 'spa: forzado (1o) + 2 completos (se conservan todos)'
    }
    'audio-espanol-estereo-y-51.mkv'         = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'audio spa 5.1 seleccionado'
    }
    'audio-sin-espanol-fallback.mkv'         = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'sin spa -> audio default'
    }
    'subs-sin-espanol-descartar.mkv'         = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        note          = 'subs no preferidos -> ninguno'
    }
    'pistas-orden-aleatorio.mkv'             = @{
        subCount      = 1
        forcedDefault = $true
        audioMin      = 1
        note          = 'orden sub/audio/video/audio/sub'
    }
    # Varias pistas de VIDEO: se elige la 1a real (640x480); width verifica que se codifico esa
    # pista (no la 2a de 320x240) via el mapeo 0:<index> congelado en el job.
    'pistas-video-multiple.mkv'              = @{
        subCount      = 0
        forcedDefault = $false
        audioMin      = 1
        width         = 640
        note          = '2 pistas de video -> elige la 1a (640x480)'
    }
}

$fixtures = @($expect.Keys | Where-Object { Test-Path -LiteralPath (Join-Path $PSScriptRoot $_) })
if ($fixtures.Count -eq 0) {
    Write-Host 'No hay fixtures en test\. Genera con test\generate-fixtures.ps1' -ForegroundColor Red
    exit 1
}

$tempRoot = Join-Path $env:TEMP ('cv-test-' + [guid]::NewGuid().ToString('N'))
$results = @()

Write-Host ''
Write-Host ('=== BATERIA DE TESTS (encoder={0}{1}{2}) ===' -f $Encoder, $(if ($OnePass) { ', UNA SOLA PASADA [rc]' } else { ', POR ETAPAS' }), $(if ($BetaMkvmerge) { ', BETA mkvmerge' } else { '' })) -ForegroundColor Cyan
Write-Host ('Root aislado: {0}' -f $tempRoot)

# --- Root AISLADO: no se toca NADA del proyecto real (ni config.json ni carpetas de trabajo).
#     Se crea un root temporal con JUNCTIONS a lib\ y tools\ del proyecto, y su propio config.json
#     y copia de Convert.ps1. Las carpetas de trabajo quedan bajo el root temporal.
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
New-Item -ItemType Junction  -Path (Join-Path $tempRoot 'lib')   -Target (Join-Path $Root 'lib')   | Out-Null
New-Item -ItemType Junction  -Path (Join-Path $tempRoot 'tools') -Target (Join-Path $Root 'tools') | Out-Null
# El worker se abre desde bin\ (Get-CvScriptPath), asi que en el root aislado va en el mismo sitio.
New-Item -ItemType Directory -Path (Join-Path $tempRoot 'bin') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $Root 'bin\Convert.ps1') -Destination (Join-Path $tempRoot 'bin\Convert.ps1') -Force
try {
    # Config del root aislado: fusionado (para tener todas las secciones aunque config.json sea
    # minimo) + comportamiento contenido. Paths vacios => carpetas de trabajo bajo el root temporal.
    $cfg = Get-CvConfig -Root $Root
    $cfg['behavior']['separateWindow']  = $false   # codificar inline (no ventanas aparte)
    $cfg['behavior']['lockCloseButton'] = $false   # no tocar el boton X de la ventana
    $cfg['behavior']['log']             = $false   # sin transcript
    # La ruta -una sola pasada o por etapas- se FIJA aqui en los dos sentidos, no se hereda. El
    # config base sale del config del USUARIO (Get-CvConfig), asi que si quien lanza la bateria tiene
    # encode.onePass a su gusto, la tanda "por etapas" se iba en realidad por una pasada y nadie se
    # enteraba: los dos caminos pasan los mismos casos. Paso de verdad (27/09/2026), y es el mismo
    # error que ya se arreglo con 'paths': lo que decide el comportamiento se pone, no se hereda.
    # Con -OnePass se usa ademas el volumen POR DEFECTO ('loudnorm'), elegible y resuelto en el propio
    # filtergraph (sin pasada de analisis previa, que solo hace falta con 'peak'). syncAdelay ya es true.
    $cfg['encode']['onePass'] = [bool]$OnePass
    # La beta de mkvmerge tambien se FIJA (no se hereda del config del usuario), por lo mismo.
    $cfg['test']['betaMkvmergeAvi'] = [bool]$BetaMkvmerge
    # Y las CARPETAS DE TRABAJO, siempre bajo el root aislado. Sin esto se heredan las del config
    # del usuario ('paths.base' o cualquiera de las cuatro) y la bateria escribe en SU material:
    # paso de verdad -una corrida dejo las fixtures y sus salidas en la carpeta buena-. Las claves
    # salen de los defaults para que una nueva no se quede fuera por olvido.
    foreach ($kPath in @((Get-CvConfigDefaults).paths.Keys)) { $cfg['paths'][$kPath] = '' }
    Save-CvConfigFile -Path (Join-Path $tempRoot 'config.json') -Config $cfg

    $ctx  = New-CvContext -Root $tempRoot   # Original/Proceso/Convertido bajo el root temporal; las crea
    $prof = New-TestProfile $Encoder
    $expectAudioLang = @{}   # idioma de audio esperado en la salida (idioma de la pista elegida)

    # --- Preparar: copiar fixtures + escribir sus .job.json (seleccion real, sin menus) ---
    Write-Host ''
    Write-Host '--- Preparando jobs ---'
    foreach ($fx in $fixtures) {
        $src  = Join-Path $PSScriptRoot $fx
        $name = [System.IO.Path]::GetFileNameWithoutExtension($fx)
        $exp  = $expect[$fx]
        Copy-Item -LiteralPath $src -Destination (Join-Path $ctx.Original $fx) -Force
        $info = Get-MediaInfo -Context $ctx -File $src

        # Audio: seleccion real (spa > default > 5.1 > primera). Guardamos idioma/is51 para el informe.
        $aSel = Select-AudioStream -Info $info -PrefLangs $ctx.AudioLangs
        $aSkip = ($prof.AudioEncoder -eq 'copy') -or ($null -eq $aSel)
        $aIdx  = if ($aSel) { $aSel.Index } else { 0 }
        $expectAudioLang[$fx] = $(if ($aSel -and $aSel.Language) { "$($aSel.Language)" } else { 'und' })

        # Subtitulos: usa la clasificacion REAL (Split-CvSubtitlesByRole) del idioma preferido y
        # conserva TODOS - forzados primero (default+forced), completos despues (sin flags). El
        # fallback interactivo (sin subs del idioma) no se ejercita aqui (se prueba por stdin).
        $subSel = @()
        $subs = @(Get-SubtitleStreams -Info $info)
        $pref = @($subs | Where-Object { Test-CvLanguage (Get-Tag $_ 'language') $ctx.SubLangs })
        if ($pref.Count -gt 0) {
            $roles = Split-CvSubtitlesByRole -Context $ctx -Info $info -Subs $pref
            foreach ($fs in @($roles.Forced))   { $subSel += (ConvertTo-SubSel $fs -Forced $true  -Default $true) }
            foreach ($cs in @($roles.Complete)) { $subSel += (ConvertTo-SubSel $cs -Forced $false -Default $false) }
        }

        $vSkip = ($prof.VideoEncoder -eq 'copy')
        $vSel  = Get-VideoStream -Info $info
        $vIdx  = if ($vSel) { [int]$vSel.index } else { 0 }
        $job = [ordered]@{
            file           = (Join-Path $ctx.Original $fx)
            profile        = $prof
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = $vSkip
                index  = $vIdx
                crop   = ''
                resize = [string]$exp['resize']
                anim   = $false
            }
            audio          = @{
                skip  = $aSkip
                index = $aIdx
                is51  = [bool]($aSel -and $aSel.Is51)
                sync  = 0
                lang  = $(if ($aSel) { "$($aSel.Language)" } else { '' })
            }
            subtitles      = @($subSel)
        }
        Write-CvJob -Context $ctx -Name $name -Job $job
        Write-Host ('  job: {0}   audio->idx {1} ({2}{3})   subs->{4}' -f `
            $fx, $aIdx, $(if($aSel){$aSel.Language}else{'-'}), $(if($aSel -and $aSel.Is51){' 5.1'}else{''}), $subSel.Count)
    }

    # --- Caso aparte: recodificar que ENGORDA -> se queda la pista de video ORIGINAL ---
    # Se fabrica una entrada A 23.976 fps (el fps que fuerza la config de serie: asi forzarlo NO
    # cambia la imagen y el original sirve de sustituto) y se le pone un job con un perfil casi SIN
    # PERDIDA, que seguro sale mas grande que la entrada. Con keepOriginal en el job, el worker tiene
    # que tirar lo codificado y multiplexar el video original, y marcarlo en la salida.
    # Dura 60 s y lleva un subtitulo con solo dos lineas: en una pasada, ponerle el video original es
    # un remux aparte (Get-CvVideoSwapArgs) que sacaba los subtitulos de la misma entrada que el audio
    # y lo dejaba mal entrelazado (Get-InterleaveGap). Con 4 s y sin subtitulos no se veia.
    $keepName = 'keep-original-subs'
    $keepSrc  = Join-Path $ctx.Original ("{0}.mkv" -f $keepName)
    $keepOk = New-SparseSubsInput -Path $keepSrc -Seconds 60
    if ($keepOk) {
        $keepInfo = Get-MediaInfo -Context $ctx -File $keepSrc
        $keepSubs = @(Get-SubtitleStreams -Info $keepInfo | ForEach-Object { ConvertTo-SubSel $_ -Forced $false -Default $false })
        $keepJob = [ordered]@{
            file           = $keepSrc
            # Audio recodificado a proposito: asi con -OnePass el caso es elegible para la pasada
            # unica y prueba el OTRO camino (cambiarle el video a la salida ya hecha).
            profile        = (New-CvProfile -VideoEncoder 'libx264' -Crf 1 -AudioEncoder 'aac_coder' -AudioBitrate '128k')
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = $false
                index  = 0
                crop   = ''
                resize = ''
                anim   = $false
                hdr    = $false
                keepOriginal = $true
            }
            audio          = @{
                skip   = $false
                tracks = @(@{ index = 1; is51 = $false; sync = 0; lang = 'spa'; default = $true })
            }
            subtitles      = @($keepSubs)
        }
        Write-CvJob -Context $ctx -Name $keepName -Job $keepJob
        Write-Host ('  job: {0}   (perfil casi sin perdida + keepOriginal, 60 s con subtitulos)' -f $keepName)
    } else {
        Write-Host '  [AVISO] no se pudo fabricar la entrada de keepOriginal; ese caso se salta' -ForegroundColor Yellow
    }

    # --- Casos aparte: COPIAR el video de un AVI (sin pts, el instante en que se muestra cada fotograma) ---
    # Copiarlo tal cual a MKV fallaba entero ("Can't write packet with unknown timestamp"). Ahora se le
    # rellenan (-fflags +genpts, Resolve-CvVideoCopySource): en Xvid/DivX, exacto. Con H.264 con
    # fotogramas B eso PIERDE fotogramas, asi que 'si engorda, quedarse con el original' se queda con lo
    # recodificado. No dependen del encoder de la bateria: el Xvid se copia y el otro usa su perfil.
    $axName = 'avi-xvid-copia'
    $axSrc  = Join-Path $ctx.Original ("{0}.avi" -f $axName)
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & "$($ctx.FFmpeg)" -v quiet -y -f lavfi -t 20 -i 'testsrc2=size=640x352:rate=25' -f lavfi -t 20 -i 'sine=frequency=440:sample_rate=48000' `
        -c:v mpeg4 -vtag XVID -bf 2 -q:v 4 -c:a libmp3lame -b:a 128k $axSrc 2>&1 | Out-Null
    $ErrorActionPreference = $old
    $axOk = Test-Path -LiteralPath $axSrc
    if ($axOk) {
        Write-CvJob -Context $ctx -Name $axName -Job ([ordered]@{
            file           = $axSrc
            profile        = (New-CvProfile -VideoEncoder 'copy' -AudioEncoder 'copy')
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = $true
                index  = 0
                crop   = ''
                resize = ''
                anim   = $false
                hdr    = $false
            }
            audio          = @{
                skip  = $true
                index = 1
                is51  = $false
                sync  = 0
                lang  = ''
            }
            subtitles      = @()
        })
        Write-Host ('  job: {0}   (AVI Xvid con fotogramas B, copiado tal cual)' -f $axName)
    }
    # AVI H.264 CON fotogramas B a 23.976 fps, el que fuerza la config de serie: con otro fps la imagen
    # 'cambia' y nunca se elegiria el original, con o sin la proteccion (el caso no probaria nada).
    # Copiada con genpts pierde un fotograma (480 -> 479, medido); con mkvmerge (beta), ninguno.
    $newH264bAvi = {
        param([string]$Path)
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        & "$($ctx.FFmpeg)" -v quiet -y -f lavfi -t 20 -i 'testsrc2=size=640x360:rate=24000/1001' -f lavfi -t 20 -i 'sine=frequency=440:sample_rate=48000' `
            -c:v libx264 -bf 2 -crf 20 -preset veryfast -pix_fmt yuv420p -c:a aac $Path 2>&1 | Out-Null
        $ErrorActionPreference = $old
        return (Test-Path -LiteralPath $Path)
    }
    # El mismo AVI, COPIADO con un perfil de copia: sin la beta sale (con su aviso) perdiendo un
    # fotograma; con ella, exacto.
    $acName = 'avi-h264b-copia'
    $acSrc  = Join-Path $ctx.Original ("{0}.avi" -f $acName)
    $acOk   = & $newH264bAvi $acSrc
    if ($acOk) {
        Write-CvJob -Context $ctx -Name $acName -Job ([ordered]@{
            file           = $acSrc
            profile        = (New-CvProfile -VideoEncoder 'copy' -AudioEncoder 'copy')
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = $true
                index  = 0
                crop   = ''
                resize = ''
                anim   = $false
                hdr    = $false
            }
            audio          = @{
                skip  = $true
                index = 1
                is51  = $false
                sync  = 0
                lang  = ''
            }
            subtitles      = @()
        })
        Write-Host ('  job: {0}   (AVI H.264 con fotogramas B, copiado tal cual)' -f $acName)
    }
    $ahName = 'keep-original-avi-h264b'
    $ahSrc  = Join-Path $ctx.Original ("{0}.avi" -f $ahName)
    $ahOk   = & $newH264bAvi $ahSrc
    if ($ahOk) {
        $ahInfo = Get-MediaInfo -Context $ctx -File $ahSrc
        Write-CvJob -Context $ctx -Name $ahName -Job ([ordered]@{
            file           = $ahSrc
            # Casi sin perdida: sale bastante mas grande que el original, asi que sin la proteccion se
            # quedaria el video del AVI (y perderia 2 fotogramas al copiarlo).
            profile        = (New-CvProfile -VideoEncoder 'libx264' -Crf 1 -AudioEncoder 'aac_coder' -AudioBitrate '128k')
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip         = $false
                index        = 0
                crop         = ''
                resize       = ''
                anim         = $false
                hdr          = $false
                keepOriginal = $true
            }
            audio          = @{
                skip   = $false
                tracks = @(@{ index = 1; is51 = $false; sync = 0; lang = 'und'; default = $true })
            }
            subtitles      = @()
        })
        Write-Host ('  job: {0}   (AVI H.264 con fotogramas B + keepOriginal: no se puede copiar sin perder)' -f $ahName)
    }

    # --- Caso aparte: audio COPIADO + subtitulos, 90 s: el multiplexado tiene que dejarlos bien entrelazados ---
    # Con el audio copiado, audio y subtitulos salian de la MISMA entrada (el original) y ffmpeg, que
    # sigue leyendo la que trae subtitulos por delante de las demas, escribia el audio lejos de su video:
    # 157 s en 3 min (medido). Al saltar en el reproductor, sin sonido. Siempre por etapas (con el audio
    # copiado la una-pasada no es elegible), tambien con -OnePass.
    $ilName = 'entrelazado-audio-copia'
    $ilSrc  = Join-Path $ctx.Original ("{0}.mkv" -f $ilName)
    $ilOk   = New-SparseSubsInput -Path $ilSrc -Seconds 90
    if ($ilOk) {
        $ilInfo = Get-MediaInfo -Context $ctx -File $ilSrc
        $ilProf = $prof.PSObject.Copy()
        $ilProf.AudioEncoder = 'copy'
        $ilJob = [ordered]@{
            file           = $ilSrc
            profile        = $ilProf
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = ($prof.VideoEncoder -eq 'copy')
                index  = 0
                crop   = ''
                resize = ''
                anim   = $false
                hdr    = $false
            }
            audio          = @{
                skip  = $true
                index = 1
                is51  = $false
                sync  = 0
                lang  = 'spa'
            }
            subtitles      = @(Get-SubtitleStreams -Info $ilInfo | ForEach-Object { ConvertTo-SubSel $_ -Forced $false -Default $false })
        }
        Write-CvJob -Context $ctx -Name $ilName -Job $ilJob
        Write-Host ('  job: {0}   (audio COPIADO + subtitulos, 90 s)' -f $ilName)
    } else {
        Write-Host '  [AVISO] no se pudo fabricar la entrada del entrelazado; ese caso se salta' -ForegroundColor Yellow
    }

    # --- Caso aparte: el audio EMPIEZA TARDE (8 s despues que el video) ---
    # Por etapas el audio va a un temporal que conserva su inicio, pero el multiplexado lo mete como
    # OTRA entrada y ffmpeg la pone a 0: la salida llevaba el audio 8 s ADELANTADO (caso real: 14,9 s en
    # un 4K). Y 8 s queda fuera de lo que ffprobe sondea (5 s): le da start_time 0, que es la otra mitad
    # del fallo (la deteccion; la cubre la bateria de caracteristicas). Aqui se mira la SALIDA: el primer
    # sonido tiene que caer en el segundo 8, por la ruta que toque (etapas, o una pasada con -OnePass).
    $lateName  = 'audio-empieza-tarde'
    $lateDelay = 8.0
    $lateSrc   = Join-Path $ctx.Original ("{0}.mkv" -f $lateName)
    $lateOk    = $false
    if ($Encoder -ne 'copy') {
        & "$($ctx.FFmpeg)" -v quiet -y -f lavfi -t 14 -i 'testsrc2=size=640x360:rate=24' `
            -itsoffset $lateDelay -f lavfi -t 6 -i 'sine=frequency=440:sample_rate=48000' `
            -map 0:v -map 1:a -c:v libx264 -pix_fmt yuv420p -preset veryfast -c:a aac $lateSrc 2>&1 | Out-Null
        $lateOk = Test-Path -LiteralPath $lateSrc
    }
    if ($lateOk) {
        $lateJob = [ordered]@{
            file           = $lateSrc
            profile        = $prof
            ffmpegVersion  = $ctx.FFmpegVersion
            aacgainVersion = $ctx.AacGainVersion
            video          = @{
                skip   = $false
                index  = 0
                crop   = ''
                resize = ''
                anim   = $false
                hdr    = $false
            }
            audio          = @{
                skip   = $false
                tracks = @(@{ index = 1; is51 = $false; sync = 0; lang = 'und'; default = $true })
            }
            subtitles      = @()
        }
        Write-CvJob -Context $ctx -Name $lateName -Job $lateJob
        Write-Host ('  job: {0}   (audio que empieza {1} s tarde)' -f $lateName, $lateDelay)
    } elseif ($Encoder -ne 'copy') {
        Write-Host '  [AVISO] no se pudo fabricar la entrada del audio que empieza tarde; ese caso se salta' -ForegroundColor Yellow
    }

    # --- Ejecutar el Convert.ps1 REAL (entra como worker porque todo tiene job) ---
    Write-Host ''
    Write-Host '--- Ejecutando Convert.ps1 (worker) ---' -ForegroundColor Cyan
    $bg = $host.UI.RawUI.BackgroundColor; $fg = $host.UI.RawUI.ForegroundColor
    # ffmpeg/Convert.ps1 escriben progreso a stderr; con ErrorActionPreference=Stop eso se
    # volveria un error terminante en el padre, asi que aislamos la llamada al proceso hijo.
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    # Mostrar solo las lineas de log del conversor (no el volcado de progreso de ffmpeg).
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tempRoot 'bin\Convert.ps1') 2>&1 |
        ForEach-Object {
            $t = "$_"
            # Tambien los AVISOS: Write-CvLog los pinta como etiqueta ('AVISO - ...'), sin el [TAG], y
            # sin esto la bateria no ensenaba ninguno (p. ej. el de copiar un AVI con fotogramas B).
            if ($t -match '\[(WORKER|GLOBAL|AUDIO|VIDEO|MULTIPLEX|SUB)\]' -or $t -match 'Error|ERROR|AVISO|WARN') {
                Write-Host ('   | ' + $t)
            }
        }
    $ErrorActionPreference = $old
    try { $host.UI.RawUI.BackgroundColor = $bg; $host.UI.RawUI.ForegroundColor = $fg } catch {}

    # --- Verificar cada salida ---
    Write-Host ''
    Write-Host '--- Verificando salidas ---' -ForegroundColor Cyan
    foreach ($fx in $fixtures) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($fx)
        $out  = Get-OutputPath $ctx $name
        $exp  = $expect[$fx]
        $errs = @()

        if (-not (Test-Path -LiteralPath $out)) {
            $results += [pscustomobject]@{
                Fixture = $fx
                Estado  = 'FAIL'
                Detalle = 'no se genero la salida'
            }
            continue
        }
        $oi = Get-MediaInfo -Context $ctx -File $out
        $vs = @($oi.streams | Where-Object { $_.codec_type -eq 'video' })
        $as = @($oi.streams | Where-Object { $_.codec_type -eq 'audio' })
        $ss = @($oi.streams | Where-Object { $_.codec_type -eq 'subtitle' })

        # 1) video recodificado al codec esperado (salvo copy)
        if ($expectedVCodec) {
            if ($vs.Count -lt 1)                        { $errs += 'sin pista de video' }
            elseif ($vs[0].codec_name -ne $expectedVCodec) { $errs += ("video={0}!={1}" -f $vs[0].codec_name, $expectedVCodec) }
        }
        # 1b) resize aplicado: el ancho de salida debe coincidir (no aplica en modo copy)
        if ($exp['width'] -and $Encoder -ne 'copy') {
            if ($vs.Count -lt 1 -or [int]$vs[0].width -ne [int]$exp['width']) {
                $errs += ("ancho={0}!={1}" -f $(if ($vs.Count) { $vs[0].width } else { '-' }), $exp['width'])
            }
        }
        # 2) recuentos de audio / subtitulos
        if ($as.Count -lt $exp.audioMin) { $errs += ("audio={0}<{1}" -f $as.Count, $exp.audioMin) }
        if ($ss.Count -ne $exp.subCount) { $errs += ("subs={0}!={1}" -f $ss.Count, $exp.subCount) }
        # 2b) idioma del audio = el de la pista elegida (no fijo a 'spa'). El muxer no escribe
        #     el idioma cuando es 'und' (indeterminado), asi que '' equivale a 'und'.
        if ($as.Count -ge 1) {
            $al = "$($as[0].tags.language)"; if ($al -eq '') { $al = 'und' }
            if ($al -ne $expectAudioLang[$fx]) { $errs += ("audioLang={0}!={1}" -f $al, $expectAudioLang[$fx]) }
        }
        # 3) subtitulo forzado que conserva default (bug #1)
        if ($exp.forcedDefault -and $ss.Count -ge 1) {
            $d = $ss[0].disposition
            if (-not ($d.forced -eq 1 -and $d.default -eq 1)) { $errs += ("sub forced/default={0}/{1}!=1/1" -f $d.forced, $d.default) }
        }
        # 4) sin NINGUNA etiqueta (bug #2 + limpieza mkvpropedit): solo se permite language/title.
        #    Incluye la ausencia del DURATION por pista que quita mkvpropedit --tags all:.
        foreach ($s in $oi.streams) {
            if ($s.PSObject.Properties['tags'] -and $s.tags) {
                $keepTags = @('language', 'title')
                $dirty = @($s.tags.PSObject.Properties.Name | Where-Object { $_ -notin $keepTags })
                if ($dirty.Count -gt 0) { $errs += ("tags[{0}]={1}" -f $s.codec_type, ($dirty -join ',')) }
            }
        }

        # 5) bien ENTRELAZADO: ningun audio/subtitulo lejos de su video en el archivo (Get-InterleaveGap)
        $gap = Get-InterleaveGap -File $out
        if ($gap -gt $maxInterleaveGap) { $errs += ("entrelazado: audio/subs a {0:0.00} s de su video" -f $gap) }

        if ($errs.Count -eq 0) {
            $res = if ($vs.Count) { "{0} {1}x{2}" -f $vs[0].codec_name, $vs[0].width, $vs[0].height } else { '-' }
            $results += [pscustomobject]@{
                Fixture = $fx
                Estado  = 'PASS'
                Detalle = ("v={0} a={1} s={2}  {3}" -f $res, $as.Count, $ss.Count, $exp.note)
            }
        } else {
            $results += [pscustomobject]@{
                Fixture = $fx
                Estado  = 'FAIL'
                Detalle = ($errs -join '; ')
            }
        }
    }
    # --- Y el caso de 'recodificar no compensa': la salida tiene que llevar el video ORIGINAL ---
    if ($keepOk) {
        $keepOut  = Get-OutputPath $ctx $keepName
        $keepErrs = @()
        if (-not (Test-Path -LiteralPath $keepOut)) {
            $keepErrs += 'no se genero la salida'
        } else {
            $ko = Get-MediaInfo -Context $ctx -File $keepOut
            # 1) la marca que deja el multiplex (es lo que luego lee la cola)
            if ((Get-CvOutputVideoSource -Info $ko) -ne 'original') { $keepErrs += 'la salida no esta marcada como video original' }
            # 2) y el tamano lo confirma: con el video casi sin perdida seria varias veces la entrada
            $kIn  = (Get-Item -LiteralPath $keepSrc).Length
            $kOut = (Get-Item -LiteralPath $keepOut).Length
            if ($kOut -gt ($kIn * 1.5)) { $keepErrs += ("la salida ({0}) es mucho mayor que la entrada ({1}): se quedo lo recodificado" -f (Format-CvMb -Bytes $kOut), (Format-CvMb -Bytes $kIn)) }
            # 3) y la imagen sigue siendo la misma (mismo tamano de video que la entrada)
            $kvIn  = @($keepInfo.streams | Where-Object { $_.codec_type -eq 'video' })[0]
            $kvOut = @($ko.streams | Where-Object { $_.codec_type -eq 'video' })[0]
            if ($null -eq $kvOut -or [int]$kvOut.width -ne [int]$kvIn.width -or [int]$kvOut.height -ne [int]$kvIn.height) { $keepErrs += 'la resolucion de salida no coincide con la entrada' }
            # 4) conserva el subtitulo y lo deja todo bien entrelazado (el cambio de video lo rompia)
            if (@($ko.streams | Where-Object { $_.codec_type -eq 'subtitle' }).Count -ne 1) { $keepErrs += 'se perdio el subtitulo' }
            $kGap = Get-InterleaveGap -File $keepOut
            if ($kGap -gt $maxInterleaveGap) { $keepErrs += ("entrelazado: audio/subs a {0:0.00} s de su video" -f $kGap) }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.mkv (recodificar no compensa)" -f $keepName)
            Estado  = $(if ($keepErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($keepErrs.Count -eq 0) { 'se quedo el video ORIGINAL y lo dejo marcado' } else { ($keepErrs -join '; ') })
        }
    }
    # --- Y los del AVI: el Xvid copiado, IDENTICO; el H.264 con B, con lo recodificado ---
    if ($axOk) {
        $axOut  = Get-OutputPath $ctx $axName
        $axErrs = @()
        $axN    = 0
        if (-not (Test-Path -LiteralPath $axOut)) {
            $axErrs += 'no se genero la salida (la copia del video del AVI fallo)'
        } else {
            $axIn  = Get-FrameHashes -File $axSrc
            $axSal = Get-FrameHashes -File $axOut
            $axN   = $axSal.Count
            if ($axSal.Count -ne $axIn.Count)                    { $axErrs += ("fotogramas: {0} en la salida, {1} en el AVI" -f $axSal.Count, $axIn.Count) }
            elseif (($axSal -join ',') -ne ($axIn -join ',')) { $axErrs += 'la imagen no es la del AVI fotograma a fotograma' }
            $axGap = Get-InterleaveGap -File $axOut
            if ($axGap -gt $maxInterleaveGap) { $axErrs += ("entrelazado: audio a {0:0.00} s de su video" -f $axGap) }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.avi (copiar el video de un AVI)" -f $axName)
            Estado  = $(if ($axErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($axErrs.Count -eq 0) { ("copia exacta: {0} fotogramas identicos" -f $axN) } else { ($axErrs -join '; ') })
        }
    }
    if ($ahOk) {
        $ahOut  = Get-OutputPath $ctx $ahName
        $ahErrs = @()
        if (-not (Test-Path -LiteralPath $ahOut)) {
            $ahErrs += 'no se genero la salida'
        } else {
            $ahO = Get-MediaInfo -Context $ctx -File $ahOut
            $ahEsOrig = ((Get-CvOutputVideoSource -Info $ahO) -eq 'original')
            $ahIn  = Get-FrameHashes -File $ahSrc
            $ahSal = Get-FrameHashes -File $ahOut
            if ($BetaMkvmerge) {
                # Con la beta SI se queda el original, y EXACTO (rehecho por mkvmerge).
                if (-not $ahEsOrig) { $ahErrs += 'con la beta tenia que quedarse el video del AVI' }
                elseif (($ahSal -join ',') -ne ($ahIn -join ',')) { $ahErrs += ("el video del AVI no salio exacto: {0} fotogramas de {1}" -f $ahSal.Count, $ahIn.Count) }
            } else {
                if ($ahEsOrig) { $ahErrs += 'se quedo el video del AVI (al copiarlo se pierden fotogramas)' }
                # Lo recodificado NO PIERDE fotogramas (la copia perdia 1-2). Puede llevar alguno MAS: al
                # decodificar un AVI con fotogramas B, ffmpeg pone el primero 2 fotogramas tarde (el retardo
                # de los B) y, con el fps forzado, lo repite para rellenar desde el 0 (482 de 480, medido con
                # una recodificacion sin perdida: el 0 tres veces, el resto todos y en orden). Ver ref-gotchas.
                if ($ahSal.Count -lt $ahIn.Count) { $ahErrs += ("pierde fotogramas: {0} en la salida, {1} en el AVI" -f $ahSal.Count, $ahIn.Count) }
            }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.avi (quedarse con el original, sin poder copiarlo)" -f $ahName)
            Estado  = $(if ($ahErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($ahErrs.Count -gt 0) { ($ahErrs -join '; ') } elseif ($BetaMkvmerge) { 'BETA: se quedo el video del AVI, exacto (mkvmerge)' } else { 'se quedo lo recodificado, con todos sus fotogramas' })
        }
    }
    if ($acOk) {
        $acOut  = Get-OutputPath $ctx $acName
        $acErrs = @()
        $acDet  = ''
        if (-not (Test-Path -LiteralPath $acOut)) {
            $acErrs += 'no se genero la salida (la copia del video del AVI fallo)'
        } else {
            $acIn  = Get-FrameHashes -File $acSrc
            $acSal = Get-FrameHashes -File $acOut
            $acExacta = (($acSal -join ',') -eq ($acIn -join ','))
            if ($BetaMkvmerge -and -not $acExacta) { $acErrs += ("con la beta tenia que salir exacta: {0} fotogramas de {1}" -f $acSal.Count, $acIn.Count) }
            $acDet = $(if ($acExacta) { ("copia exacta: {0} fotogramas identicos{1}" -f $acSal.Count, $(if ($BetaMkvmerge) { ' (BETA mkvmerge)' } else { '' })) } else { ("sale, con su aviso: {0} fotogramas de {1} (sin la beta pierde)" -f $acSal.Count, $acIn.Count) })
            $acGap = Get-InterleaveGap -File $acOut
            if ($acGap -gt $maxInterleaveGap) { $acErrs += ("entrelazado: audio a {0:0.00} s de su video" -f $acGap) }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.avi (copiar un AVI H.264 con fotogramas B)" -f $acName)
            Estado  = $(if ($acErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($acErrs.Count -eq 0) { $acDet } else { ($acErrs -join '; ') })
        }
    }

    # --- Y el del audio copiado + subtitulos: bien entrelazado, con su audio y su subtitulo ---
    if ($ilOk) {
        $ilOut  = Get-OutputPath $ctx $ilName
        $ilErrs = @()
        $ilGap  = 0.0
        if (-not (Test-Path -LiteralPath $ilOut)) {
            $ilErrs += 'no se genero la salida'
        } else {
            $io2 = Get-MediaInfo -Context $ctx -File $ilOut
            if (@($io2.streams | Where-Object { $_.codec_type -eq 'audio' }).Count -ne 1)    { $ilErrs += 'sin su pista de audio' }
            if (@($io2.streams | Where-Object { $_.codec_type -eq 'subtitle' }).Count -ne 1) { $ilErrs += 'sin su subtitulo' }
            $ilGap = Get-InterleaveGap -File $ilOut
            if ($ilGap -gt $maxInterleaveGap) { $ilErrs += ("entrelazado: audio/subs a {0:0.00} s de su video" -f $ilGap) }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.mkv (audio copiado + subtitulos)" -f $ilName)
            Estado  = $(if ($ilErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($ilErrs.Count -eq 0) { ("bien entrelazado: lo mas lejos, {0:0.00} s de su video" -f $ilGap) } else { ($ilErrs -join '; ') })
        }
    }

    # --- Y el del audio que empieza tarde: el primer SONIDO de la salida, en el segundo $lateDelay ---
    if ($lateOk) {
        $lateOut  = Get-OutputPath $ctx $lateName
        $lateErrs = @()
        $lateAt   = $null
        if (-not (Test-Path -LiteralPath $lateOut)) {
            $lateErrs += 'no se genero la salida'
        } else {
            # Primer paquete de audio + el silencio con el que empiece (silencedetect): da igual que la pista
            # empiece en 0 con silencio o en 8 s sin el, lo que cuenta es cuando SUENA.
            $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            $firstPts = "$(& "$($ctx.FFprobe)" -v error -select_streams a:0 -read_intervals '%+#1' -show_entries packet=pts_time -of csv=p=0 $lateOut 2>$null)".Trim()
            $sd = @(& "$($ctx.FFmpeg)" -hide_banner -i $lateOut -map 0:a:0 -af 'silencedetect=n=-50dB:d=0.5' -f null - 2>&1 | ForEach-Object { "$_" })
            $ErrorActionPreference = $old
            $inv = [System.Globalization.CultureInfo]::InvariantCulture
            $p0  = [double]::Parse($(if ($firstPts) { ($firstPts -split ',')[0] } else { '0' }), $inv)
            $mS  = [regex]::Match(($sd -join "`n"), 'silence_start:\s*(-?[\d.]+)')
            $mE  = [regex]::Match(($sd -join "`n"), 'silence_end:\s*(-?[\d.]+)')
            $lateAt = $p0
            if ($mS.Success -and $mE.Success -and [math]::Abs([double]::Parse($mS.Groups[1].Value, $inv) - $p0) -lt 0.1) {
                $lateAt = [double]::Parse($mE.Groups[1].Value, $inv)
            }
            if ([math]::Abs($lateAt - $lateDelay) -gt 0.15) {
                $lateErrs += ("el audio suena en el segundo {0:0.000} y deberia en el {1:0.000}" -f $lateAt, $lateDelay)
            }
        }
        $results += [pscustomobject]@{
            Fixture = ("{0}.mkv (audio {1} s tarde)" -f $lateName, $lateDelay)
            Estado  = $(if ($lateErrs.Count -eq 0) { 'PASS' } else { 'FAIL' })
            Detalle = $(if ($lateErrs.Count -eq 0) { ("el audio suena en el segundo {0:0.000}, en su sitio" -f $lateAt) } else { ($lateErrs -join '; ') })
        }
    }
}
finally {
    # Borrar SIEMPRE las junctions de forma segura (solo el enlace, NUNCA su destino real)
    # antes de tocar el resto, para que un borrado posterior del root no afecte a lib\/tools\.
    foreach ($j in 'lib','tools') {
        $jp = Join-Path $tempRoot $j
        if (Test-Path -LiteralPath $jp) { try { [System.IO.Directory]::Delete($jp, $false) } catch {} }
    }
    if ($Keep) {
        Write-Host ("`nSalidas conservadas en: {0}\Convertido" -f $tempRoot) -ForegroundColor Yellow
    } elseif (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -Recurse -Force -LiteralPath $tempRoot -ErrorAction SilentlyContinue
    }
}

# --- Informe ---
Write-Host ''
Write-Host '================= RESULTADO =================' -ForegroundColor Cyan
foreach ($r in $results) {
    $col = if ($r.Estado -eq 'PASS') { 'Green' } else { 'Red' }
    Write-Host ('  [{0}] {1}' -f $r.Estado, $r.Fixture) -ForegroundColor $col
    Write-Host ('         {0}' -f $r.Detalle) -ForegroundColor DarkGray
}
$pass = @($results | Where-Object { $_.Estado -eq 'PASS' }).Count
$fail = @($results | Where-Object { $_.Estado -eq 'FAIL' }).Count
Write-Host ''
Write-Host ('  TOTAL: {0} PASS / {1} FAIL' -f $pass, $fail) -ForegroundColor $(if ($fail -eq 0) { 'Green' } else { 'Red' })
exit $(if ($fail -eq 0) { 0 } else { 1 })
