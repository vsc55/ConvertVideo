<#
    Audio.psm1 - Fase ASK (seleccion de pista + sincronia) y RUN (extraccion + volumen).
    La normalizacion de volumen se hace midiendo el pico con volumedetect de ffmpeg
    (independiente del locale) y aplicando ganancia al recodificar.
#>

function Get-CvChannelLayout {
    <# Nombre de layout de ffmpeg para N canales (para aformat/aevalsrc del audio de salida). #>
    param([int]$Channels)
    switch ($Channels) {
        # Los de por defecto de ffmpeg para cada numero de canales. Con solo 1/2/6/8, un 5.0 o un 6.1
        # caia en 'stereo': se mezclaba a estereo y luego se codificaba con '-ac 5' / '-ac 7'.
        1 { 'mono' }; 2 { 'stereo' }; 3 { '2.1' }; 4 { '4.0' }; 5 { '5.0' }; 6 { '5.1' }; 7 { '6.1' }; 8 { '7.1' }
        default { 'stereo' }
    }
}

function Resolve-CvAudioChannels {
    <#
        Canales de salida: el perfil (AudioChannels) manda si los fija (>=1); si no, el global. <1 -> 2.
        'audioChannels' es un MAXIMO: si SourceChannels>=1 y el objetivo supera al origen, se limita al
        del origen (NO upmix). SourceChannels=0 (desconocido) -> no limita. Devuelve {Channels;Target;
        Capped}: Target = objetivo antes del tope, Channels = final, Capped = $true si se limito.
    #>
    param($ProfChannels, [int]$GlobalChannels, [int]$SourceChannels = 0)
    $t = if ($null -ne $ProfChannels -and [int]$ProfChannels -ge 1) { [int]$ProfChannels } else { [int]$GlobalChannels }
    if ($t -lt 1) { $t = 2 }
    $ch = $t; $capped = $false
    if ($SourceChannels -ge 1 -and $ch -gt $SourceChannels) { $ch = $SourceChannels; $capped = $true }
    [pscustomobject]@{
        Channels = $ch
        Target   = $t
        Capped   = $capped
    }
}

function Resolve-CvDownmixMode {
    <# Modo de downmix 5.1->estereo: el del perfil si lo fija (no vacio), si no el global. En minusculas. #>
    param($ProfMode, $GlobalMode)
    if ("$ProfMode" -ne '') { return "$ProfMode".ToLower() }
    return "$GlobalMode".ToLower()
}

function Resolve-CvAudioTrackPlan {
    <#
        DECISION por pista de audio, compartida por el pipeline por etapas (Invoke-AudioRun) y la
        ejecucion en una pasada (Get-CvOnePassArgs): canales de salida (MAXIMO, sin upmix) + si procede
        el downmix 5.1->estereo con VOZ REFORZADA (beta, doble llave) y su filtro 'pan'. PURA (no ffmpeg,
        no logging): el aviso de canales capados y las lineas de downmix las emite cada llamador con estos
        campos. Devuelve {Channels;Target;Capped;DownmixMode;WantDialogue;Downmix;DownmixPan}.
          - WantDialogue = se pidio voz reforzada (ch=2 + origen 5.1 + downmixMode='dialogue'); Downmix =
            WantDialogue Y el beta activo (Context.BetaDownmix). DownmixPan = filtro 'pan' si Downmix, si no ''.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Prof, [int]$SourceChannels = 0, [bool]$Is51 = $false)
    $chInfo = Resolve-CvAudioChannels -ProfChannels $Prof.AudioChannels -GlobalChannels $Context.AudioChannels -SourceChannels $SourceChannels
    $ch     = $chInfo.Channels
    $dmMode = Resolve-CvDownmixMode $Prof.DownmixMode $Context.DownmixMode
    $coeffs = if ($null -ne $Prof.DownmixCoeffs) { $Prof.DownmixCoeffs } else { $Context.DownmixCoeffs }
    $wantDialogue = ($ch -eq 2) -and $Is51 -and ($dmMode -eq 'dialogue')
    $downmix      = $wantDialogue -and $Context.BetaDownmix
    $pan          = if ($downmix) { Get-CvDownmixPan -Coeffs $coeffs } else { '' }
    [pscustomobject]@{
        Channels     = $ch
        Target       = $chInfo.Target
        Capped       = $chInfo.Capped
        DownmixMode  = $dmMode
        WantDialogue = $wantDialogue
        Downmix      = $downmix
        DownmixPan   = $pan
    }
}

function Measure-CvPeakGain {
    <#
        Mide el pico de UNA pista (volumedetect) y calcula cuanto hay que subirla hasta el objetivo
        del volumen 'peak'. Devuelve @{ Peak; Gain; Filter }: Filter es 'volume=XdB:precision=fixed',
        o '' si no hay que subir nada (solo se AMPLIFICA; si el pico ya supera el objetivo no se toca).
        Pinta el paso "Analizando volumen..." con el pico medido.

        La usan los DOS caminos -por etapas (Invoke-AudioRun) y una pasada (Invoke-CvOnePass)-. Antes
        era la misma cuenta escrita dos veces, y la copia de la una-pasada llevaba ademas los textos en
        castellano a pelo. -Tag es la etiqueta del log de quien llama ('AUDIO' / 'UNA-PASADA').
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string[]]$InputArgs,
        [double]$Target = 0
    )
    # Recorre TODO el audio: puede tardar, y por eso va como paso (con su OK) y no en silencio.
    Start-CvStep $Context $Tag (Get-CvText -Key 'au.vol.an')
    $peak = Get-MaxVolume -Context $Context -InputArgs $InputArgs
    $txt  = if ($null -ne $peak) { (Get-CvText -Key 'au.vol.pico') -f $peak } else { (Get-CvText -Key 'au.vol.nopico') }
    # Sin pico no se sube nada: es un FALLO del paso (antes salia OK y el archivo quedaba sin
    # normalizar sin que se viera).
    Stop-CvStep $Context $Tag ($null -ne $peak) -Extra $txt -OkMsg (Get-CvText -Key 'au.vol.ok' -Values @($txt)) -FailMsg (Get-CvText -Key 'au.vol.fallo' -Values @($txt))
    $gain = 0.0
    if ($null -ne $peak -and $peak -lt $Target) { $gain = [math]::Round($Target - $peak, 1) }
    $filter = ''
    if ($gain -gt 0) {
        $filter = 'volume={0}dB:precision=fixed' -f $gain.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    }
    [pscustomobject]@{
        Peak   = $peak
        Gain   = $gain
        Filter = $filter
    }
}

function Get-CvPeakMultiArgs {
    <#
        PURO. Los argumentos de UNA pasada de ffmpeg que mide el pico (volumedetect) de VARIAS pistas
        de audio a la vez: una rama de filtro por pista ('[0:N]volumedetect[vN]'), todas a 'null'. Para
        -Indexes (indices absolutos). -Limit > 0 corta a esos segundos (modo pruebas).
    #>
    param([Parameter(Mandatory)][string]$File, [int[]]$Indexes = @(), [double]$Limit = 0)
    $ramas = @()
    $maps  = @()
    $k = 0
    foreach ($i in @($Indexes)) {
        $ramas += ('[0:{0}]volumedetect[v{1}]' -f [int]$i, $k)
        $maps  += @('-map', ('[v{0}]' -f $k))
        $k++
    }
    $a = @('-hide_banner', '-i', $File)
    if ($Limit -gt 0) { $a += @('-t', ([double]$Limit).ToString([System.Globalization.CultureInfo]::InvariantCulture)) }
    $a += @('-filter_complex', ($ramas -join ';')) + $maps + @('-f', 'null', '-')
    return ,$a
}

function ConvertTo-CvPeakList {
    <#
        PURO. Los picos de la salida de una medida de varias pistas (Get-CvPeakMultiArgs), en el ORDEN de
        las pistas: cada volumedetect firma su linea como '[Parsed_volumedetect_N @ ...] max_volume: X
        dB', y N es su posicion en el filtro. -Count pistas; una que no aparezca, $null.
    #>
    param([string]$Text = '', [int]$Count = 0)
    $picos = @{}
    foreach ($m in [regex]::Matches("$Text", 'Parsed_volumedetect_(\d+)[^\]]*\]\s*max_volume:\s*(-?\d+(?:\.\d+)?)')) {
        $picos[[int]$m.Groups[1].Value] = ConvertTo-InvDouble $m.Groups[2].Value
    }
    $out = @()
    for ($i = 0; $i -lt $Count; $i++) { $out += , $(if ($picos.ContainsKey($i)) { $picos[$i] } else { $null }) }
    return ,$out
}

function Measure-CvPeakGains {
    <#
        Como Measure-CvPeakGain pero de VARIAS pistas en UNA sola lectura del archivo: antes era una
        pasada de ffmpeg -leer el audio entero- POR pista, y con tres pistas el archivo se leia tres
        veces. Devuelve una fila @{ Peak; Gain; Filter } por pista, en su orden.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string]$File,
        [int[]]$Indexes = @(),
        [double]$Target = 0
    )
    $idx = @($Indexes)
    if ($idx.Count -eq 0) { return @() }
    Start-CvStep $Context $Tag (Get-CvText -Key 'au.vol.an')
    $a = Get-CvPeakMultiArgs -File $File -Indexes $idx -Limit ([double]$Context.TestLimit)
    $r = Invoke-ToolCapture -Exe $Context.FFmpeg -Arguments $a -Context $Context
    $picos = ConvertTo-CvPeakList -Text "$($r.StdErr)" -Count $idx.Count
    # Si ffmpeg fallo (o no salio ningun pico) es un FALLO del paso, no un 'OK sin pico', y no se
    # devuelve nada: por etapas, cada pista se mide entonces por su cuenta (Invoke-AudioRun).
    if ([int]$r.ExitCode -ne 0 -or @($picos | Where-Object { $null -ne $_ }).Count -eq 0) {
        $txt = (Get-CvText -Key 'au.vol.nopico')
        Stop-CvStep $Context $Tag $false -Extra $txt -FailMsg (Get-CvText -Key 'au.vol.fallo' -Values @($txt))
        return @()
    }
    $txts = @()
    $out = @()
    foreach ($peak in $picos) {
        $txts += $(if ($null -ne $peak) { (Get-CvText -Key 'au.vol.pico') -f $peak } else { (Get-CvText -Key 'au.vol.nopico') })
        $gain = 0.0
        if ($null -ne $peak -and $peak -lt $Target) { $gain = [math]::Round($Target - $peak, 1) }
        $out += [pscustomobject]@{
            Peak   = $peak
            Gain   = $gain
            Filter = $(if ($gain -gt 0) { 'volume={0}dB:precision=fixed' -f $gain.ToString([System.Globalization.CultureInfo]::InvariantCulture) } else { '' })
        }
    }
    $txt = ($txts -join ' | ')
    Stop-CvStep $Context $Tag $true -Extra $txt -OkMsg (Get-CvText -Key 'au.vol.ok' -Values @($txt))
    return @($out)
}

function Get-CvDownmixPan {
    <#
        Filtro 'pan' del downmix 5.1->estereo con VOZ REFORZADA, de los coeficientes {Center;Front;
        Surround}. c2=central (dialogos), c0/c1=frontales, c4/c5=surrounds (indices validos para 5.1 y
        5.1(side)); el LFE (c3) se descarta. Formato invariante de locale (punto decimal, para ffmpeg).
    #>
    param([Parameter(Mandatory)]$Coeffs)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $cc = ([double]$Coeffs.Center).ToString($inv)
    $cf = ([double]$Coeffs.Front).ToString($inv)
    $cs = ([double]$Coeffs.Surround).ToString($inv)
    'pan=stereo|c0={0}*c2+{1}*c0+{2}*c4|c1={0}*c2+{1}*c1+{2}*c5' -f $cc, $cf, $cs
}

function Resolve-CvVolumeMethod {
    <#
        Metodo de volumen final: si -Method no es valido (Get-CvVolumeMethods) cae al default de config
        (encode.audio.volume.method). 'aacgain' solo aplica a AAC (ReplayGain sobre .m4a): con otro codec
        cae TAMBIEN al default de config ('loudnorm', filtro valido para cualquier codec; antes caia al
        fijo 'peak', hoy LEGACY). Devuelve {Method; AacgainDowngraded} (=$true si se cambio aacgain por
        el codec, para avisar en el worker).
    #>
    param([string]$Method, [string]$Codec)
    $def = "$((Get-CvConfigDefaults).encode.audio.volume.method)"
    # Destino del degradado de aacgain: el default de config, salvo que el propio default fuera
    # 'aacgain' (se caeria sobre si mismo) -> el 1o del catalogo, que nunca es aacgain.
    $fb = if ($def -eq 'aacgain') { (Get-CvVolumeMethodValues)[0] } else { $def }
    $m = "$Method".ToLower()
    if ($m -notin (Get-CvVolumeMethodValues)) { $m = $def }
    $downgraded = $false
    if ($m -eq 'aacgain' -and "$Codec".ToLower() -ne 'aac') { $m = $fb; $downgraded = $true }
    [pscustomobject]@{
        Method            = $m
        AacgainDowngraded = $downgraded
    }
}

function Get-CvAdelayFilter {
    <# Filtro de retardo de la sincronia en una pasada: 'adelay=<ms>:all=1' (ms enteros redondeados). #>
    param([double]$Sync)
    'adelay={0}:all=1' -f [int][math]::Round($Sync * 1000)
}

function Get-CvLoudnormFilter {
    <#
        Filtro 'loudnorm' (normalizacion EBU R128, una pasada) con I/TP/LRA en formato INVARIANTE de
        locale (punto decimal, para ffmpeg). Fuente unica: la usan el pipeline por etapas (Invoke-AudioRun)
        y la ejecucion en una pasada (Get-CvOnePassArgs).
    #>
    param([double]$I, [double]$TP, [double]$LRA)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    'loudnorm=I={0}:TP={1}:LRA={2}' -f $I.ToString($inv), $TP.ToString($inv), $LRA.ToString($inv)
}

function Get-CvAudioAlignFilter {
    <#
        PURO. Filtro que hace EMPEZAR la pista en el 0 del archivo: 'aresample=async=1:first_pts=0'
        rellena con silencio lo que la pista empiece mas tarde (y los huecos de mas de 0,1 s por el
        camino). Vacio si encode.audio.alignStart esta apagado.

        Por que hace falta: por etapas, el audio va a un temporal (.m4a/.mka) que CONSERVA su inicio (p.
        ej. 14,9 s), pero el multiplexado lo mete como OTRA entrada con '-c copy' y ffmpeg pone cada
        entrada a 0 por su cuenta (le resta su propio inicio): el audio salia 14,9 s ADELANTADO. Con el
        silencio ya dentro, la pista empieza en 0 y no hay nada que perder. En una pasada no se perdia
        (una sola entrada), pero se aplica igual: las dos rutas emiten la misma cadena.
    #>
    param($Context)
    if ($null -ne $Context -and [bool]$Context.AudioAlignStart) {
        return 'aresample=async=1:first_pts=0'
    }
    return ''
}

function Get-CvAudioFilterChain {
    <#
        Ensambla, EN ORDEN, la rama de filtros de una pista de audio: alinear el inicio (aresample) ->
        sincronia (adelay) -> downmix (pan voz reforzada) -> volumen (loudnorm/volume). Devuelve un array
        con los filtros no vacios (el llamador lo une con ','); vacio si no hay ninguno. Funcion PURA:
        cada parte se calcula fuera (el metodo de volumen difiere por ruta: loudnorm inline, peak con
        ganancia medida, aacgain post), aqui solo se ordena. Fuente unica del ORDEN, compartida por
        Invoke-AudioRun y Get-CvOnePassArgs. El alineado va PRIMERO: el silencio que pone es el que le
        faltaba a la pista de origen, y el adelay de la sincronia se suma despues.
    #>
    param([string]$AlignFilter = '', [string]$SyncFilter = '', [string]$DownmixPan = '', [string]$VolumeFilter = '')
    $parts = @()
    if ($AlignFilter)  { $parts += $AlignFilter }
    if ($SyncFilter)   { $parts += $SyncFilter }
    if ($DownmixPan)   { $parts += $DownmixPan }
    if ($VolumeFilter) { $parts += $VolumeFilter }
    return ,$parts
}

function Get-CvAudioStartOffset {
    <#
        PURO. Lo que una pista empieza despues que el archivo segun ffprobe (start_time de la pista menos
        el del formato), nunca negativo; $null si falta alguno de los dos (entonces hay que medirlo).

        Tambien $null si los dos son IGUALES: ffprobe solo mira el principio del archivo (5 MB / 5 s;
        en un 4K, menos de un segundo), y a la pista cuyo primer paquete cae mas alla le copia el
        start_time DEL ARCHIVO. Un audio que empezaba en 14,9 s salia con start_time 0 = 'empieza con
        el archivo', no se media y no se veia el desfase. Igual que el del archivo no es un dato: se mide.
    #>
    param($Info, [int]$Index)
    if ($null -eq $Info -or $null -eq $Info.format) { return $null }
    $s = @($Info.streams | Where-Object { [int]$_.index -eq $Index })
    if ($s.Count -eq 0) { return $null }
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $fst = 0.0
    $sst = 0.0
    if (-not [double]::TryParse("$($Info.format.start_time)", [System.Globalization.NumberStyles]::Float, $inv, [ref]$fst)) { return $null }
    if (-not [double]::TryParse("$($s[0].start_time)", [System.Globalization.NumberStyles]::Float, $inv, [ref]$sst)) { return $null }
    # Igual al del archivo: puede ser el relleno de ffprobe (pista no vista al sondear) -> medir.
    if ($sst -eq $fst) { return $null }
    # ffmpeg no da negativos (un audio que empieza ANTES que el archivo cuenta como 0).
    return [double][math]::Max(0.0, [math]::Round($sst - $fst, 6))
}

function Get-AudioInitDelay {
    <#
        Devuelve el pts_time del primer frame de audio (desfase inicial) o 0.

        Con -Info (lo de ffprobe, que ya se tiene) sale de ahi: el start_time de la pista menos el del
        archivo, que es justo el pts_time que da ffmpeg (este resta el inicio del archivo). Medido en
        las 24 pistas de las fixtures y en audios retrasados en MKV y MP4: iguales al milesimo. Ahorra
        lanzar un ffmpeg por pista. Si ffprobe no trae los dos datos, o el de la pista es igual al del
        archivo (puede ser un relleno: ver Get-CvAudioStartOffset), se mide decodificando el 1er frame.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [int]$Index, $Info = $null)
    $desdeInfo = Get-CvAudioStartOffset -Info $Info -Index $Index
    if ($null -ne $desdeInfo) { return $desdeInfo }
    $r = Invoke-ToolCapture -Exe $Context.FFmpeg -Arguments @(
        '-hide_banner','-i',$File,'-map',"0:$Index",'-af','ashowinfo','-f','alaw','-frames:a','1','-y','NUL'
    ) -Context $Context
    $m = [regex]::Match($r.StdErr, 'pts_time:\s*(\d+(\.\d+)?)')
    if ($m.Success) {
        $v = ConvertTo-InvDouble $m.Groups[1].Value
        if ($null -ne $v) { return $v }
    }
    return 0.0
}

function Get-CvAudioStartOffsets {
    <#
        Lo que EMPIEZA cada pista de audio del archivo despues que el archivo (el video), en segundos:
        tabla indice absoluto -> segundos (redondeado al milesimo). TODAS las pistas, sin mirar idioma
        ni cuales se van a conservar: cada una puede empezar tarde por su cuenta (p. ej. el doblaje 14,9 s
        despues y la original en el 0). Con la misma medida que la sincronia (Get-AudioInitDelay: ffprobe
        si el dato es fiable y, si no, el primer frame). Lo ensena el editor del job en su columna
        'Empieza (s)'; es informativo: ese desfase ya lo conserva la cadena de audio (alignStart), no es
        el 'Sync' que se suma. Una pista que no se puede medir no sale en la tabla. Nunca lanza.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, $Info)
    $out = @{}
    foreach ($s in @(Get-AudioStreams -Info $Info)) {
        try {
            $d = Get-AudioInitDelay -Context $Context -File $File -Index ([int]$s.index) -Info $Info
            if ($null -ne $d) { $out[[int]$s.index] = [math]::Round([double]$d, 3) }
        } catch { }
    }
    return $out
}

function Get-CvStreamEndPts {
    <#
        pts_time del ULTIMO paquete de un stream, leyendo solo cerca del final (barato, por indice).
        $Stream = especificador ffprobe ('v:0' o el indice absoluto '1'). $Duration = duracion del
        contenedor (para saber desde donde leer). $What = etiqueta para el mensaje de consola (que se
        esta analizando). Devuelve 0 si no se puede leer. Avisa en consola porque tarda un poco (abre
        el archivo por indice cerca del final) y muestra [OK] con el fin detectado al terminar.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string]$Stream, [double]$Duration = 0, [string]$What = 'pista')
    $from = [int][Math]::Max(0, $Duration - 40)
    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.fin.an' -Values @($What)) -Indent 3
    $r = Invoke-ToolCapture -Exe $Context.FFprobe -Arguments @(
        '-v', 'error'
        '-select_streams', $Stream
        '-show_entries', 'packet=pts_time'
        # Hasta el FINAL ('desde%'), no 'desde%+45': ffprobe cuenta esos 45 s desde el fotograma
        # clave ANTERIOR a 'desde', y con claves espaciadas (cada 25 s) no llegaba al final -paso
        # con un archivo de prueba: fin de video 294,9 s en uno de 300-.
        '-read_intervals', ("{0}%" -f $from)
        '-of', 'csv=p=0'
        $File
    ) -Context $Context
    $vals = @("$($r.StdOut)" -split "`r?`n" | ForEach-Object { ConvertTo-InvDouble ($_.Trim()) } | Where-Object { $null -ne $_ })
    if ($vals.Count) {
        $max = ($vals | Measure-Object -Maximum).Maximum
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.fin.ok' -Values @($What, (Format-CvNumber $max))) -Indent 3
        return $max
    }
    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.fin.no' -Values @($What)) -Indent 3
    return 0.0
}

function Get-CvAudioAheadCheck {
    <#
        PURA (sin ffmpeg: se le pasan los fines). Detecta un AUDIO ADELANTADO por la cola: si el audio
        ACABA >= $Threshold segundos ANTES que el video (con inicios alineados), va adelantado ~esa
        diferencia y habria que RETRASARLO.

        $Max (encode.audio.syncMaxAhead, 0 = sin tope): una diferencia MAYOR no se toma por desfase.
        Paso de verdad: un Bluray cuyo video sigue 127 s despues de acabar el audio (creditos sin
        sonido); tomarlo por desfase retrasaba TODO el audio dos minutos. Un desfase real son pocos
        segundos (el caso que dio origen a la deteccion: 5,1 s).

        Devuelve @{ Delay; Diff; TooLong }: Delay = retardo sugerido (centesimas) o 0; Diff = cuanto
        acaba antes (0 sin datos); TooLong = acaba antes, pero mas que el tope (no se propone nada).
    #>
    param([double]$VideoEnd, [double]$AudioEnd, [double]$Threshold, [double]$Max = 0)
    $res = @{
        Delay   = 0.0
        Diff    = 0.0
        TooLong = $false
    }
    if ($Threshold -le 0 -or $VideoEnd -le 0 -or $AudioEnd -le 0) { return $res }
    $diff = [Math]::Round($VideoEnd - $AudioEnd, 2)
    $res.Diff = $diff
    if ($diff -lt $Threshold) { return $res }
    if ($Max -gt 0 -and $diff -gt $Max) {
        $res.TooLong = $true
        return $res
    }
    $res.Delay = $diff
    return $res
}

function Resolve-CvAudioAhead {
    <#
        PURA. El retardo sugerido por Get-CvAudioAheadCheck (0 si no aplica: umbral 0, datos
        invalidos, no acaba suficientemente antes, o acaba antes que el tope -Max).
    #>
    param([double]$VideoEnd, [double]$AudioEnd, [double]$Threshold, [double]$Max = 0)
    return [double](Get-CvAudioAheadCheck -VideoEnd $VideoEnd -AudioEnd $AudioEnd -Threshold $Threshold -Max $Max).Delay
}

function Get-CvSyncPreviewAt {
    <#
        PURA. Segundo desde el que se escucha una pista CON RETARDO: pasado el propio retardo (+5 s),
        porque los primeros $Delay segundos de la pista retrasada son silencio -empezar en 0 con un
        retardo grande era oir silencio y creer que la pista estaba muda-, y hacia el 15 % del video
        (sin pasar de 60 s antes del final), donde ya hay dialogo. Fuente UNICA: consola y editor.
    #>
    param([double]$Delay, [double]$Duration = 0)
    $at = [Math]::Max($Delay + 5, [Math]::Min($Duration * 0.15, [Math]::Max(0, $Duration - 60)))
    return [int][Math]::Floor([Math]::Max(0.0, $at))
}

# ---- Comprobacion CRUZADA de la sincronia contra otra pista del mismo archivo ----
# "El audio acaba antes que el video" no distingue una pista DESPLAZADA de una pista solo mas CORTA
# (un doblaje que no trae la musica de los creditos). Paso de verdad: dos Bluray cuyas pistas en
# espanol acababan 127 s y 13 s antes, y la inglesa justo con el video; comparadas, el espanol iba a la
# par con el ingles en toda la pelicula. Doblaje y original comparten musica y efectos, asi que los
# CAMBIOS de energia del sonido coinciden: se busca el desplazamiento con el que mejor encajan.
# El calculo va en C#: en PowerShell son millones de multiplicaciones por punto (minutos).
function Initialize-CvAudioEnvelope {
    <#
        Compila (una vez por sesion) el calculo en C# de la comprobacion cruzada de la sincronia. Al
        cargar el modulo costaba ~0,2 s en cada proceso, y solo se usa cuando una pista de audio acaba
        antes que el video y hay otra con la que compararla.
    #>
    if (-not ('CvAudioEnvelope' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
public static class CvAudioEnvelope
{
    // Envolvente de energia (log RMS) de audio s16le mono, 'perSec' valores por segundo, y su
    // derivada: lo que se compara son los CAMBIOS (golpes, cortes), no el volumen de cada pista.
    public static double[] FromS16(byte[] raw, int rate, int perSec)
    {
        int n = raw.Length / 2;
        int step = Math.Max(1, rate / perSec);
        int bins = n / step;
        if (bins < 2) { return new double[0]; }
        double[] env = new double[bins];
        for (int b = 0; b < bins; b++)
        {
            double s = 0;
            int o = b * step;
            for (int i = 0; i < step; i++)
            {
                int j = 2 * (o + i);
                short v = (short)(raw[j] | (raw[j + 1] << 8));
                s += (double)v * v;
            }
            env[b] = Math.Log(1 + Math.Sqrt(s / step));
        }
        double[] d = new double[bins - 1];
        for (int i = 0; i < bins - 1; i++) { d[i] = env[i + 1] - env[i]; }
        return d;
    }

    // Donde encaja mejor 'reference' dentro de 'other' (correlacion de Pearson en cada
    // desplazamiento). Devuelve { desplazamiento en muestras, correlacion } o { -1, -2 } sin datos.
    public static double[] BestLag(double[] reference, double[] other)
    {
        int n = reference.Length;
        if (n < 2 || other.Length < n) { return new double[] { -1, -2 }; }
        double mr = 0;
        for (int i = 0; i < n; i++) { mr += reference[i]; }
        mr /= n;
        double[] r = new double[n];
        double nr = 0;
        for (int i = 0; i < n; i++) { r[i] = reference[i] - mr; nr += r[i] * r[i]; }
        nr = Math.Sqrt(nr);
        if (nr <= 0) { return new double[] { -1, -2 }; }
        double best = -2;
        int bk = -1;
        for (int k = 0; k + n <= other.Length; k++)
        {
            double sw = 0, sww = 0, num = 0;
            for (int i = 0; i < n; i++)
            {
                double y = other[k + i];
                sw += y;
                sww += y * y;
                num += r[i] * y;   // sum(r) = 0: no hace falta restar la media de la ventana
            }
            double var = sww - sw * sw / n;
            if (var <= 0) { continue; }
            double c = num / (nr * Math.Sqrt(var));
            if (c > best) { best = c; bk = k; }
        }
        return new double[] { bk, best };
    }
}
'@
    }
}

function Resolve-CvAudioCrossCheck {
    <#
        PURA. Veredicto de la comparacion cruzada a partir de los puntos medidos (@{ At; Lag; Corr }).
        Se fia de un punto por DOS caminos:
          - encaja bien por si solo (Corr >= $MinCorr);
          - o coincide con los demas: si la MAYORIA de los puntos (y al menos 2) dan el mismo desfase
            (a menos del umbral entre si), cuentan aunque cada uno encaje flojo. Por azar, varios
            puntos buscando en una ventana de cientos de segundos no caen en el mismo sitio; paso de
            verdad: 5 puntos con encajes de 0,15 a 0,56 y los 5 en -0,02 s / +0,03 s.
        Con los fiables, la MEDIANA del desfase (un punto raro no la mueve). Lag < 0 = el sonido de la
        pista llega ANTES que el de la referencia (va adelantada).
          'aligned' = |desfase| < umbral: va a la par, solo es mas corta -> sin retardo;
          'ahead'   = adelantada: Delay = lo medido (eso es lo que hay que retrasarla);
          'late'    = retrasada: un retardo no lo arregla (habria que adelantarla);
          'unknown' = ningun punto fiable: se decide como antes, solo por el final.
        Devuelve @{ Verdict; Lag; Delay; Reliable; Total }.
    #>
    param($Points, [double]$Threshold, [double]$MinCorr)
    $all = @($Points | Where-Object { $null -ne $_ })
    $res = @{
        Verdict  = 'unknown'
        Lag      = 0.0
        Delay    = 0.0
        Reliable = 0
        Total    = $all.Count
    }
    # El grupo de puntos que mas coinciden entre si (alrededor de cada uno, los que caen a < umbral).
    $grupo = @()
    foreach ($p in $all) {
        $g = @($all | Where-Object { [Math]::Abs([double]$_.Lag - [double]$p.Lag) -lt $Threshold })
        if ($g.Count -gt $grupo.Count) { $grupo = $g }
    }
    $consenso = ($grupo.Count -ge 2 -and $grupo.Count -gt ($all.Count / 2))
    $fiables = @($all | Where-Object { [double]$_.Corr -ge $MinCorr -or ($consenso -and $grupo -contains $_) })
    $ok = @($fiables | ForEach-Object { [double]$_.Lag } | Sort-Object)
    $res.Reliable = $ok.Count
    if ($ok.Count -eq 0) { return $res }
    $mid = [int][Math]::Floor($ok.Count / 2)
    $med = if ($ok.Count % 2) { $ok[$mid] } else { ($ok[$mid - 1] + $ok[$mid]) / 2 }
    $med = [Math]::Round([double]$med, 2)
    $res.Lag = $med
    if ([Math]::Abs($med) -lt $Threshold) {
        $res.Verdict = 'aligned'
    } elseif ($med -lt 0) {
        $res.Verdict = 'ahead'
        $res.Delay   = -$med
    } else {
        $res.Verdict = 'late'
    }
    return $res
}

function Get-CvAudioCrossPoints {
    <#
        PURA. Donde medir: $Count puntos repartidos por la zona en la que AMBAS pistas suenan y cabe la
        ventana de busqueda entera (desde $Pad hasta $AudioEnd - $Window - $Pad). Vacio si no cabe.
    #>
    param([double]$AudioEnd, [double]$Window, [double]$Pad, [int]$Count)
    $lo = $Pad
    $hi = $AudioEnd - $Window - $Pad
    if ($Count -le 0 -or $hi -le $lo) { return @() }
    $out = @()
    for ($i = 1; $i -le $Count; $i++) {
        $out += [Math]::Round($lo + ($hi - $lo) * $i / ($Count + 1), 2)
    }
    return @($out)
}

function Get-CvAudioEnvelope {
    <#
        Envolvente de un tramo de una pista ($Index = indice absoluto): ffmpeg la decodifica a mono 8 kHz
        (calidad telefono: de sobra para la ENERGIA, y poco que leer) en un temporal, y C# la reduce a
        $PerSec valores por segundo.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [int]$Index, [double]$Start, [double]$Seconds, [int]$PerSec)
    $rate = 8000
    $tmp  = Join-Path ([System.IO.Path]::GetTempPath()) ("cv_env_{0}.raw" -f [guid]::NewGuid().ToString('N'))
    $inv  = [System.Globalization.CultureInfo]::InvariantCulture
    try {
        [void](Invoke-ToolCapture -Exe $Context.FFmpeg -Arguments @(
            '-v', 'error'
            '-ss', ([double]$Start).ToString($inv)
            '-t', ([double]$Seconds).ToString($inv)
            '-i', $File
            '-map', ("0:{0}" -f $Index)
            '-ac', '1'
            '-ar', "$rate"
            '-f', 's16le'
            '-y', $tmp
        ) -Context $Context)
        if (-not (Test-Path -LiteralPath $tmp)) { return ,([double[]]@()) }
        Initialize-CvAudioEnvelope
        return ,([CvAudioEnvelope]::FromS16([System.IO.File]::ReadAllBytes($tmp), $rate, $PerSec))
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -Force -LiteralPath $tmp -ErrorAction SilentlyContinue }
    }
}

function Measure-CvAudioTrackLag {
    <#
        Desfase de la pista $Index respecto a la de referencia $RefIndex en el segundo $At: se toma
        $Window s de la referencia y se busca en la otra +-$Pad s. La envolvente va a 20 valores por
        segundo: 0,05 s de precision, de sobra frente a un umbral de segundos. Devuelve
        @{ At; Lag; Corr } o $null si no hay audio que comparar.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [int]$RefIndex, [int]$Index, [double]$At, [double]$Window, [double]$Pad)
    $per  = 20
    $ref  = Get-CvAudioEnvelope -Context $Context -File $File -Index $RefIndex -Start $At -Seconds $Window -PerSec $per
    $oIni = [Math]::Max(0.0, $At - $Pad)
    $oth  = Get-CvAudioEnvelope -Context $Context -File $File -Index $Index -Start $oIni -Seconds (($At - $oIni) + $Window + $Pad) -PerSec $per
    Initialize-CvAudioEnvelope
    $b = [CvAudioEnvelope]::BestLag([double[]]$ref, [double[]]$oth)
    if ($b[0] -lt 0) { return $null }
    return @{
        At   = $At
        Lag  = [Math]::Round($oIni + $b[0] / $per - $At, 2)
        Corr = [Math]::Round($b[1], 2)
    }
}

function Get-CvAudioAheadVerdict {
    <#
        La decision ENTERA del audio adelantado, para la consola (Invoke-AudioAsk) y las ventanas
        (Set-CvJobDraftAudioSync): la regla del final (Get-CvAudioAheadCheck: umbral y tope) y, si la
        pista acaba antes y hay OTRA que llega hasta el final del video, la comprobacion cruzada contra
        ella (encode.audio.syncCrossCheck), que MIDE el desfase en vez de suponerlo:
          - va a la par -> no se retrasa (aunque acabe antes: solo es mas corta);
          - va adelantada -> el retardo es lo medido (aunque pase del tope: ya no es una suposicion);
          - va retrasada -> no se propone retardo (no lo arregla);
          - sin referencia o sin ningun punto fiable -> la regla del final, como siempre.
        $AudioIndexes = indices absolutos de TODAS las pistas de audio (candidatas a referencia).
        $EndCache: hashtable opcional indice -> fin, para no releer la cola de una pista dos veces.
        Devuelve @{ Delay; Diff; TooLong; Cross; Ref } (Cross = Resolve-CvAudioCrossCheck o $null).
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$File,
        $AudioIndexes = @(),
        [int]$Index,
        [double]$VideoEnd,
        [double]$AudioEnd,
        [double]$Duration = 0,
        [hashtable]$EndCache = $null
    )
    $umbral = [double]$Context.AudioSyncThreshold
    $chk = Get-CvAudioAheadCheck -VideoEnd $VideoEnd -AudioEnd $AudioEnd -Threshold $umbral -Max ([double]$Context.AudioSyncMaxAhead)
    $res = @{
        Delay   = [double]$chk.Delay
        Diff    = [double]$chk.Diff
        TooLong = [bool]$chk.TooLong
        Cross   = $null
        Ref     = -1
    }
    if (-not [bool]$Context.AudioSyncCrossCheck -or $umbral -le 0 -or $res.Diff -lt $umbral) { return $res }
    if ($null -eq $EndCache) { $EndCache = @{} }

    # Referencia: otra pista que llegue hasta el final del video (la que mas cerca).
    $ref = -1
    $refEnd = 0.0
    foreach ($i in @($AudioIndexes)) {
        if ([int]$i -eq $Index) { continue }
        if (-not $EndCache.ContainsKey([int]$i)) {
            $EndCache[[int]$i] = Get-CvStreamEndPts -Context $Context -File $File -Stream ("{0}" -f [int]$i) -Duration $Duration -What (Get-CvText -Key 'au.pista.audio' -Values @([int]$i))
        }
        $e = [double]$EndCache[[int]$i]
        if ($e -gt 0 -and ($VideoEnd - $e) -lt $umbral -and $e -gt $refEnd) {
            $ref = [int]$i
            $refEnd = $e
        }
    }
    if ($ref -lt 0) {
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.sinref' -Values @($Index)) -Indent 3
        return $res
    }

    # Se busca +-(lo que acaba antes + 2 umbrales): caben "a la par" (0) y "desplazada". Lo que acaba
    # antes, contra el video O contra la referencia (la mayor): si la pista esta desplazada, lo esta
    # respecto a la referencia, y con el fin del video solo se quedaba corto (paso: 25 s de margen
    # para un desfase de 30, y encontraba otro encaje en 1,4 s).
    $win = [double]$Context.AudioSyncCrossWindow
    $pad = [Math]::Max($res.Diff, $refEnd - $AudioEnd) + 2 * $umbral
    $ats = @(Get-CvAudioCrossPoints -AudioEnd $AudioEnd -Window $win -Pad $pad -Count ([int]$Context.AudioSyncCrossPoints))
    if ($ats.Count -eq 0) {
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.corto' -Values @($Index)) -Indent 3
        return $res
    }
    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.ref' -Values @($Index, $ref, $ats.Count)) -Indent 3
    $pts = @()
    foreach ($at in $ats) {
        $m = Measure-CvAudioTrackLag -Context $Context -File $File -RefIndex $ref -Index $Index -At $at -Window $win -Pad $pad
        if ($null -eq $m) { continue }
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.punto' -Values @([int]$at, (Format-CvNumber $m.Lag), (Format-CvNumber $m.Corr))) -Indent 3
        $pts += $m
    }
    $v = Resolve-CvAudioCrossCheck -Points $pts -Threshold $umbral -MinCorr ([double]$Context.AudioSyncCrossMinCorr)
    $res.Cross = $v
    $res.Ref   = $ref
    switch ($v.Verdict) {
        'aligned' {
            $res.Delay   = 0.0
            $res.TooLong = $false
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.ok' -Values @($ref, (Format-CvNumber $v.Lag), $v.Reliable, $v.Total)) -Indent 3
        }
        'ahead' {
            $res.Delay   = [double]$v.Delay
            $res.TooLong = $false
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.ade' -Values @($ref, (Format-CvNumber $v.Delay), $v.Reliable, $v.Total)) -Indent 3
        }
        'late' {
            $res.Delay = 0.0
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.tarde' -Values @($ref, (Format-CvNumber $v.Lag), $v.Reliable, $v.Total)) -Indent 3
        }
        default {
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.cruce.nada' -Values @((Format-CvNumber $Context.AudioSyncCrossMinCorr))) -Indent 3
        }
    }
    return $res
}

function Show-CvSyncPreview {
    <#
        Previsualiza el desfase de audio reproduciendo la FUENTE directamente con ffplay (no recodifica
        ningun clip ni limita la duracion por defecto: reproduce desde $At hasta el final o hasta que se
        cierra con q/ESC). (1) ORIGINAL: la pista tal cual (se oye el desfase). (2) CORREGIDO (solo si
        $Delay > 0): el MISMO punto con el audio retrasado $Delay s via el filtro 'adelay' -exactamente
        lo que aplica el worker-, de modo que video(W) suena con audio(W-$Delay); los primeros ~$Delay s
        de audio son silencio (la cola previa no forma parte del retardo). Con $Delay = 0 solo se
        reproduce el clip "sin retardo" (util para confirmar un falso positivo). Fail-soft. Un tope de
        duracion opcional sale de -Seconds (>0) o de preview.syncSeconds (0 = sin limite, por defecto).
        $Index = indice absoluto de la pista de audio en el fichero.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [int]$Index, [double]$Delay, [double]$At = 0, [int]$Seconds = 0)
    $fp = "$($Context.FFplay)"
    if ([string]::IsNullOrWhiteSpace($fp) -or -not (Test-Path -LiteralPath $fp)) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.prev.no') -Indent 3; return }
    # Tope de duracion: por defecto SIN limite (preview.syncSeconds = 0); -Seconds (>0) o la config lo
    # pueden acotar puntualmente. 0 => Invoke-CvPreview no pone -t (reproduce hasta el final o hasta q/ESC).
    $secs   = if ($Seconds -gt 0) { $Seconds } else { [int]$Context.PreviewSyncSeconds }
    $start  = [int][Math]::Floor([Math]::Max(0.0, $At))
    $astSel = @('-ast', "$Index")   # selecciona la pista de audio por su indice absoluto
    if ($Delay -gt 0) {
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.prev.1' -Values @($start)) -Indent 3
        Invoke-CvPreview -Context $Context -File $File -ExtraArgs $astSel -Label (Get-CvText -Key 'au.prev.t1') -Start $start -Seconds $secs
        $ms = [int][Math]::Round($Delay * 1000)
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.prev.2' -Values @((Format-CvNumber $Delay))) -Indent 3
        Invoke-CvPreview -Context $Context -File $File -ExtraArgs ($astSel + @('-af', ("adelay={0}:all=1" -f $ms))) -Label (Get-CvText -Key 'au.prev.t2') -Start $start -Seconds $secs
    } else {
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.prev.0' -Values @($start)) -Indent 3
        Invoke-CvPreview -Context $Context -File $File -ExtraArgs $astSel -Label (Get-CvText -Key 'au.prev.t0') -Start $start -Seconds $secs
    }
}

function Show-AudioPreview {
    <#
        Reproduce una pista de audio concreta con FFplay para revisarla (por defecto desde el
        principio y sin limite; inicio/duracion configurables en preview.start/seconds).
        -AudioPos: posicion 0-based entre las pistas de AUDIO (se selecciona con '-ast a:N').
        -AudioOnly: sin ventana de video ('-nodisp'); si no, muestra el video con esa pista.
        -Delay (s, > 0): la pista COMO VA A QUEDAR, retrasada con el MISMO filtro que aplica el
        worker (Get-CvAdelayFilter), para poder comparar con la pista tal cual; sin el, se oye el
        original. Un retardo <= 0 no anade filtro: no hay nada que corregir.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [int]$AudioPos, [string]$Label = 'AUDIO', [switch]$AudioOnly, [int]$Start = -1, [int]$Seconds = -1, [double]$Duration = 0, [double]$Delay = 0
    )
    $extra = @('-ast', ("a:{0}" -f $AudioPos))
    if ($AudioOnly) { $extra += '-nodisp' }
    $modo = if ($AudioOnly) { (Get-CvText -Key 'au.solo') } else { (Get-CvText -Key 'au.video') }
    if ($Delay -gt 0) {
        $extra += @('-af', (Get-CvAdelayFilter -Sync $Delay))
        # Sin un inicio pedido, se empieza donde la pista retrasada ya suena (Get-CvSyncPreviewAt).
        if ($Start -lt 0) { $Start = Get-CvSyncPreviewAt -Delay $Delay -Duration $Duration }
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.repro.ret' -Values @($Label, $modo, (Format-CvNumber $Delay), $Start)) -Indent 3
    } else {
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.repro' -Values @($Label, $modo)) -Indent 3
    }
    Invoke-CvPreview -Context $Context -File $File -ExtraArgs $extra -Label $Label -Start $Start -Seconds $Seconds -Duration $Duration
}

function Format-CvAudioLine {
    <#
        Linea de una pista de audio para los menus de seleccion: indice, idioma, codec, canales,
        BITRATE (via Get-CvAudioBitrate: stream.bit_rate o tag BPS) y titulo. $Mark = '*' marca la
        recomendada/por defecto. El bitrate ayuda a decidir entre pistas del mismo idioma.
    #>
    param([Parameter(Mandatory)]$Stream, [string]$Mark = ' ')
    $lang  = Get-Tag $Stream 'language'
    $title = Get-Tag $Stream 'title'
    $br    = Get-CvAudioBitrate $Stream
    $brTxt = if ($null -ne $br) { '{0}k' -f [math]::Round($br / 1000) } else { '?' }
    $titleTxt = if ($title) { "'$title'" } else { '' }
    (Get-CvText -Key 'au.fila' -Values @($Mark, $Stream.index, $lang, $Stream.codec_name, $Stream.channels, $brTxt, $titleTxt))
}

function Select-AudioInteractive {
    <#
        Menu para elegir pista de audio cuando hay ambiguedad (2+ del idioma preferido).
        Permite REPRODUCIR cada una ('P N' = video+audio, 'A N' = solo audio, con segundo de
        inicio opcional) para distinguirlas antes de elegir. Devuelve el objeto de seleccion.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$AudioStreams, [int]$DefaultIndex, [double]$Duration = 0
    )
    $streams = @($AudioStreams)
    # Posicion 0-based de cada pista de audio (para '-ast a:N' en la reproduccion).
    $posByIndex = @{}
    for ($i = 0; $i -lt $streams.Count; $i++) { $posByIndex[[int]$streams[$i].index] = $i }
    $to = Get-CvPromptTimeout $Context 'audio'   # auto-aceptar por inactividad (0 = off)

    $lines = @()
    foreach ($s in $streams) {
        $mark = ' '; if ([int]$s.index -eq $DefaultIndex) { $mark = '*' }
        $lines += (Format-CvAudioLine -Stream $s -Mark $mark)
    }
    Show-Menu -Title (Get-CvText -Key 'au.sel.tit') -Lines $lines -Indent 3
    while ($true) {
        $a = (Read-CvMenuLine ("   [AUDIO] - Indice / 'P N'=video+audio / 'A N'=solo audio (opc. seg inicio: 'P N 300') [{0}]" -f $DefaultIndex) $to).Trim()
        if ($a -eq '') { $a = "$DefaultIndex" }

        # Reproducir para revisar: 'P N' (video+audio) o 'A N' (solo audio); 3er numero opcional.
        $play = ConvertFrom-CvPlayCommand $a -AllowAudioOnly
        if ($play) {
            if ($posByIndex.ContainsKey($play.Index)) {
                Show-AudioPreview -Context $Context -File $File -AudioPos $posByIndex[$play.Index] -Label (Get-CvText -Key 'au.pista.n' -Values @($play.Index)) -AudioOnly:$play.AudioOnly -Start $play.Start -Duration $Duration
            } else { Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow }
            continue
        }

        $n = 0
        if ([int]::TryParse($a, [ref]$n)) {
            $match = $streams | Where-Object { [int]$_.index -eq $n } | Select-Object -First 1
            if ($match) { Write-Host ''; return (ConvertTo-AudioSel $match) }
        }
        Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow
    }
}

function Select-AudioMulti {
    <#
        [multipista] Cuando hay 2+ pistas del idioma preferido: lista SOLO esas, deja
        REPRODUCIR cada una ('P N'=video+audio, 'A N'=solo audio) y elige en UN prompt CUALES
        conservar y CUAL predeterminada. La default se marca con '*' (ej '*3 5' = conservar 3 y 5,
        default = 3). Sin '*', la default es la preseleccionada si esta en el set, si no la 1a
        conservada. ENTER = solo la preseleccionada. T = todas. Devuelve la lista de selecciones
        {Index,Language,Channels,Is51,Default}, con la DEFAULT PRIMERO y el resto en orden de listado.
        -AllStreams = todas las de audio (para la posicion 0-based de la reproduccion); -PrefStreams =
        las del idioma preferido (las que se listan/eligen).
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$AllStreams, [Parameter(Mandatory)]$PrefStreams,
        [int]$DefaultIndex, [double]$Duration = 0
    )
    $all  = @($AllStreams)
    $pref = @($PrefStreams)
    # Posicion 0-based de cada pista de audio entre TODAS (para '-ast a:N' en la reproduccion).
    $posByIndex = @{}
    for ($i = 0; $i -lt $all.Count; $i++) { $posByIndex[[int]$all[$i].index] = $i }
    $prefIdx = @($pref | ForEach-Object { [int]$_.index })
    $to = Get-CvPromptTimeout $Context 'audio'   # auto-aceptar por inactividad (0 = off)

    while ($true) {
        $lines = @()
        foreach ($s in $pref) {
            $mark = ' '; if ([int]$s.index -eq $DefaultIndex) { $mark = '*' }
            $lines += (Format-CvAudioLine -Stream $s -Mark $mark)
        }
        # Ejemplos alineados por columnas con PadRight (no con espacios a mano, que no cuadran).
        $cw = 47   # ancho de la columna del texto antes de 'ej:' (deja hueco tras el texto mas largo)
        $hint = @(
            '',
            (Get-CvText -Key 'au.multi.1'),
            ("  {0}ej: {1}-> conserva la 1 y la 3" -f (Get-CvText -Key 'au.multi.2').PadRight($cw), '1 3'.PadRight(6)),
            ("  {0}ej: {1}-> conserva la 1 y la 3, predeterminada = 3" -f (Get-CvText -Key 'au.multi.3').PadRight($cw), '*3 1'.PadRight(6)),
            "  - [ENTER] = solo la preseleccionada (*)   -   T = todas   -   'P N'/'A N' = previsualizar (video / solo audio)"
        )
        Show-Menu -Title (Get-CvText -Key 'au.multi.tit') -Lines ($lines + $hint) -Indent 3
        $a = (Read-CvMenuLine (Get-CvText -Key 'au.multi.q' -Values @(('*{0}' -f $DefaultIndex))) $to).Trim()

        # Reproducir para revisar.
        $play = ConvertFrom-CvPlayCommand $a -AllowAudioOnly
        if ($play) {
            if ($posByIndex.ContainsKey($play.Index)) {
                Show-AudioPreview -Context $Context -File $File -AudioPos $posByIndex[$play.Index] -Label (Get-CvText -Key 'au.pista.n' -Values @($play.Index)) -AudioOnly:$play.AudioOnly -Start $play.Start -Duration $Duration
            } else { Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow }
            continue
        }

        # ENTER = solo la preseleccionada; T = todas.
        $keep = @(); $defIdx = $DefaultIndex
        if ($a -eq '') {
            $keep = @($DefaultIndex)
        }
        elseif ($a -match '^[Tt]$') {
            $keep = @($prefIdx)
        }
        else {
            # Tokens: '*N' marca la default; 'N' conserva. Solo indices del idioma preferido.
            $markDef = $null; $bad = $false
            foreach ($tok in @($a -split '[,\s]+' | Where-Object { $_ -ne '' })) {
                $m = [regex]::Match($tok, '^(\*?)(\d+)$')
                if (-not $m.Success) { $bad = $true; break }
                $n = [int]$m.Groups[2].Value
                if ($prefIdx -notcontains $n) { $bad = $true; break }
                if ($m.Groups[1].Value -eq '*') { $markDef = $n }
                if ($keep -notcontains $n) { $keep += $n }
            }
            if ($bad -or $keep.Count -eq 0) { Write-Host (Get-CvText -Key 'au.multi.mal') -ForegroundColor Yellow; continue }
            if ($null -ne $markDef) { $defIdx = $markDef }
        }
        # La default debe estar en el set: si no se marco o no esta, cae a la preseleccionada (si se
        # conserva) o a la 1a conservada.
        if ($keep -notcontains $defIdx) { $defIdx = if ($keep -contains $DefaultIndex) { $DefaultIndex } else { $keep[0] } }

        Write-Host ''
        # Construir selecciones: DEFAULT primero, resto en orden de listado del idioma preferido.
        $ordered = @($defIdx) + @($keep | Where-Object { $_ -ne $defIdx })
        $result = @()
        foreach ($idx in $ordered) {
            $s = $pref | Where-Object { [int]$_.index -eq $idx } | Select-Object -First 1
            $sel = ConvertTo-AudioSel $s
            $result += [pscustomobject]@{
                Index    = $sel.Index
                Language = $sel.Language
                Channels = $sel.Channels
                Is51     = $sel.Is51
                Default  = ($idx -eq $defIdx)
            }
        }
        return $result
    }
}

function Select-AudioFallback {
    <#
        Cuando NO hay ninguna pista en el idioma preferido: muestra la lista de pistas,
        deja REPRODUCIR (video+audio o solo audio) para confirmar cual es, y luego pregunta
        que IDIOMA asignar (el que trae la pista, otro codigo, o 'und'), porque el tag de
        idioma puede ser una errata. Devuelve un objeto de seleccion {Index,Language,Channels,Is51}.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$AudioStreams, [int]$DefaultIndex, [double]$Duration = 0
    )
    $streams = @($AudioStreams)
    # Posicion 0-based de cada pista de audio (para '-ast a:N' en la reproduccion).
    $posByIndex = @{}
    for ($i = 0; $i -lt $streams.Count; $i++) { $posByIndex[[int]$streams[$i].index] = $i }
    $to = Get-CvPromptTimeout $Context 'audio'   # auto-aceptar por inactividad (0 = off)

    # ---- 1) Elegir pista (con opcion de reproducir para confirmar) ----
    $chosen = $null
    while ($null -eq $chosen) {
        $lines = @()
        foreach ($s in $streams) {
            $mark = ' '; if ([int]$s.index -eq $DefaultIndex) { $mark = '*' }
            $lines += (Format-CvAudioLine -Stream $s -Mark $mark)
        }
        Show-Menu -Title (Get-CvText -Key 'au.fb.tit') -Lines $lines -Indent 3
        $a = (Read-CvMenuLine ("   [AUDIO] - Indice / 'P N'=video+audio / 'A N'=solo audio (opc. seg inicio: 'P N 300') [{0}]" -f $DefaultIndex) $to).Trim()
        if ($a -eq '') { $a = "$DefaultIndex" }

        # Reproducir para revisar: 'P N' (video+audio) o 'A N' (solo audio); 3er numero = segundo
        # de inicio opcional (para buscar dialogo cuando el punto por defecto no tiene voces).
        $play = ConvertFrom-CvPlayCommand $a -AllowAudioOnly
        if ($play) {
            if ($posByIndex.ContainsKey($play.Index)) {
                Show-AudioPreview -Context $Context -File $File -AudioPos $posByIndex[$play.Index] -Label (Get-CvText -Key 'au.pista.n' -Values @($play.Index)) -AudioOnly:$play.AudioOnly -Start $play.Start -Duration $Duration
            } else { Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow }
            continue
        }

        $n = 0
        if ([int]::TryParse($a, [ref]$n) -and $posByIndex.ContainsKey($n)) {
            $ok = (Read-CvMenuLine (Get-CvText -Key 'au.usar.q' -Values @($n)) $to).Trim()
            if ($ok -match '^[Nn]$') { continue }
            $chosen = $streams | Where-Object { [int]$_.index -eq $n } | Select-Object -First 1
            continue
        }
        Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow
    }

    $sel = ConvertTo-AudioSel $chosen
    # ---- 2) Idioma a asignar (el tag puede ser una errata) ----
    $trackLang = if ($sel.Language) { "$($sel.Language)" } else { '' }
    $lang = 'und'
    while ($true) {
        if ($trackLang) {
            $r = (Read-CvMenuLine ("   [AUDIO] - Idioma a asignar: [ENTER]='{0}' / [O]tro codigo / [U]nd" -f $trackLang) $to).Trim()
        } else {
            $r = (Read-CvMenuLine (Get-CvText -Key 'au.sinidioma') $to).Trim()
        }
        if ($r -eq '')            { $lang = if ($trackLang) { $trackLang } else { 'und' }; break }
        if ($r -match '^[Uu]$')   { $lang = 'und'; break }
        if ($r -match '^[Oo]$') {
            $c = (Read-Host (Get-CvText -Key 'au.iso.q')).Trim()
            if ($c -ne '') { $lang = $c.ToLower(); break }
            continue
        }
        # Permitir teclear el codigo directamente (2-3 letras).
        if ($r -match '^[A-Za-z]{2,3}$') { $lang = $r.ToLower(); break }
        Write-Host (Get-CvText -Key 'con.opcion.mala2') -ForegroundColor Yellow
    }
    Write-Host ''
    # Devolver la seleccion con el idioma ELEGIDO (no el del tag original).
    return [pscustomobject]@{
        Index    = $sel.Index
        Language = $lang
        Channels = $sel.Channels
        Is51     = $sel.Is51
    }
}

function Get-CvSyncVideoSpec {
    <#
        PURO. Que pista de video mirar para saber donde ACABA el video (la sincronia del audio): la
        elegida (-VideoIndex, indice absoluto) y, sin ella, la primera de video REAL (Get-VideoStream:
        sin caratulas). Antes era siempre 'v:0', y con una caratula o una pista de video delante se media
        el final de esa (0, o el que no era) y la deteccion del audio adelantado no servia.
    #>
    param($Info = $null, [int]$VideoIndex = -1)
    if ($VideoIndex -ge 0) { return ("{0}" -f $VideoIndex) }
    if ($null -ne $Info) {
        $v = Get-VideoStream -Info $Info
        if ($null -ne $v -and $null -ne $v.index) { return ("{0}" -f [int]$v.index) }
    }
    return 'v:0'
}

function Invoke-AudioAsk {
    <#
        Devuelve @{ Skip; Tracks=[{Index,Is51,Sync,Lang,Default}]; Manual }. La pista DEFAULT va PRIMERO
        en Tracks. Monopista (encode.multiAudio=$false o <2 pistas del idioma): Tracks tiene 1 elemento.
        Multipista (encode.multiAudio=$true —por defecto— y 2+ pistas del idioma): se eligen varias y cual default.
        En copy (Skip=$true) las Tracks NO se recodifican: el multiplex las copia (o, si Tracks esta
        vacio, cae al comportamiento clasico 0:a:0).
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)]$Prof,
        [Parameter(Mandatory)]$Info,
        # La pista de video ELEGIDA (la de Invoke-VideoAsk): su final es el que cuenta para la sincronia.
        [int]$VideoIndex = -1
    )
    $res    = [ordered]@{
        Skip   = $false
        Tracks = @()
        Manual = $false
    }
    $isCopy = ($Prof.AudioEncoder -eq 'copy')
    $file   = $Info.format.filename
    $adur   = Get-MediaDuration $Info

    $aud = @(Get-AudioStreams -Info $Info)
    if ($aud.Count -eq 0) {
        if ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sinpista') }
        $res.Skip = $true
        return [pscustomobject]$res
    }

    $prefTracks  = @($aud | Where-Object { Test-CvLanguage (Get-Tag $_ 'language') $Context.AudioLangs })
    # Multipista: toggle MultiAudio (encode.multiAudio) y 2+ pistas del idioma preferido.
    $doMulti = ($Context.MultiAudio -and $prefTracks.Count -ge 2)

    # copy SIN multipista -> comportamiento clasico: no se elige nada; el multiplex copia 0:a:0.
    if ($isCopy -and -not $doMulti) {
        if ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.copy') }
        $res.Skip = $true
        return [pscustomobject]$res
    }

    # ---- Seleccion de pista(s) ----
    $sels = @()   # lista de {Index,Language,Channels,Is51,Default}
    if ($doMulti) {
        # MULTIPISTA (beta): conservar varias del idioma preferido + elegir la predeterminada.
        $preDef = Select-CvDefaultAudio $prefTracks
        Write-CvLog 'AUDIO' (Get-CvText -Key 'au.multi.info' -Values @($prefTracks.Count)) -Indent 3
        $sels = @(Select-AudioMulti -Context $Context -File $file -AllStreams $aud -PrefStreams $prefTracks -DefaultIndex ([int]$preDef.index) -Duration $adur)
        $res.Manual = $true
    }
    else {
        # MONOPISTA (como siempre): mejor pista, con menu si hay ambiguedad / fallback si no hay idioma.
        $sel = Select-AudioStream -Info $Info -PrefLangs $Context.AudioLangs
        if ($prefTracks.Count -gt 1) {
            $sel = Select-AudioInteractive -Context $Context -File $file -AudioStreams $aud -DefaultIndex $sel.Index -Duration $adur
            $res.Manual = $true   # varias del idioma preferido
        }
        elseif ($prefTracks.Count -eq 0) {
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sinidioma.av' -Values @(($Context.AudioLangs -join '/'))) -Indent 3
            $sel = Select-AudioFallback -Context $Context -File $file -AudioStreams $aud -DefaultIndex $sel.Index -Duration $adur
            $res.Manual = $true   # no habia idioma preferido
        }
        $lang = if ($sel.Language) { "$($sel.Language)" } else { 'und' }
        $sels = @([pscustomobject]@{
            Index    = $sel.Index
            Language = $lang
            Channels = $sel.Channels
            Is51     = $sel.Is51
            Default  = $true
        })
    }

    # copy CON multipista: se copian las pistas elegidas (no se recodifican).
    if ($isCopy) {
        $res.Skip = $true
        if ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.copy.varias') }
    }

    # ---- Sincronia audio/video POR PISTA (solo si se recodifica; en copy no aplica) ----
    # Fin del video (barato, por indice): sirve para detectar un audio ADELANTADO (acaba antes que el
    # video con inicios alineados). Solo si esta activa la deteccion (encode.audioSyncThreshold > 0).
    $videoEnd = 0.0
    if (-not $isCopy -and $Context.AudioSyncThreshold -gt 0) {
        $videoEnd = Get-CvStreamEndPts -Context $Context -File $file -Stream (Get-CvSyncVideoSpec -Info $Info -VideoIndex $VideoIndex) -Duration $adur -What (Get-CvText -Key 'au.video.pista')
    }
    $tracks = @()
    $finesAudio = @{}   # fin de cada pista de audio, leido una sola vez (la comprobacion cruzada lo reusa)
    foreach ($s in $sels) {
        $lang = if ($s.Language) { "$($s.Language)" } else { 'und' }
        $sync = 0.0
        if (-not $isCopy) {
            $delay = Get-AudioInitDelay -Context $Context -File $file -Index $s.Index -Info $Info
            $lbl = if ($sels.Count -gt 1) { (Get-CvText -Key 'au.pista.par' -Values @($s.Index, $lang)) } else { '' }
            if ($delay -gt 0) {
                # CASO 1: el audio EMPIEZA mas tarde (start_time > 0). NO es una desincronia: los timestamps
                # del origen ya estan alineados (solo no hay sonido en ese primer tramo). Compensarlo con
                # silencio SOLO hace falta si la ruta PIERDE los timestamps al procesar la pista: eso ocurre
                # unicamente en el modo WAV clasico (syncAdelay = false), porque el WAV no guarda marcas de
                # tiempo. Con syncAdelay = true (por defecto, y obligatorio en una-pasada) el offset llega
                # bien a la salida porque la cadena de audio lo convierte en SILENCIO al principio
                # (Get-CvAudioAlignFilter, encode.audio.alignStart): anadir aqui el silencio lo DUPLICARIA y
                # dejaria el audio $delay s tarde. OJO: el temporal .m4a/.mka por etapas SI conserva el offset,
                # pero el multiplexado lo perdia (pone cada entrada a 0): sin el alineado, por etapas, el
                # audio salia $delay s ADELANTADO. Verificado con ffprobe sobre la salida, no solo el temporal.
                if ($Context.SyncAdelay) {
                    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.tarde' -Values @($delay, $lbl)) -Indent 3
                }
                else {
                    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.wav' -Values @($delay, $lbl)) -Indent 3
                    $res.Manual = $true   # se pregunto por el silencio de sincronia
                    # Algo que no es un numero se VUELVE A PREGUNTAR: antes se quedaba en 0 sin decir nada.
                    while ($true) {
                        $ans = (Read-CvLine -Prompt (Get-CvText -Key 'au.sync.sil.q' -Values @($delay)) -TimeoutSec (Get-CvPromptTimeout $Context 'sync')).Trim()
                        if ($ans -eq '') { $sync = $delay; break }
                        $v = ConvertTo-InvDouble $ans
                        if ($null -ne $v) { $sync = $v; break }
                        Write-Host (Get-CvText -Key 'au.sync.nonum' -Values @($ans)) -ForegroundColor Yellow
                    }
                    Write-Host ''
                }
            }
            else {
                # CASO 2: el audio ACABA antes que el video (inicios alineados) -> parece ADELANTADO; se
                # sugiere retrasarlo esa diferencia. Se PREGUNTA (default = detectado, con preview A/B).
                $audioEnd = if ($videoEnd -gt 0) { Get-CvStreamEndPts -Context $Context -File $file -Stream "$($s.Index)" -Duration $adur -What (Get-CvText -Key 'au.pista.audio' -Values @($s.Index)) } else { 0.0 }
                # Apuntado: la comprobacion cruzada de OTRA pista lo reusa en vez de volver a leerlo.
                if ($videoEnd -gt 0) { $finesAudio[[int]$s.Index] = $audioEnd }
                $chk   = Get-CvAudioAheadVerdict -Context $Context -File $file -AudioIndexes @($aud | ForEach-Object { [int]$_.index }) -Index ([int]$s.Index) `
                                                 -VideoEnd $videoEnd -AudioEnd $audioEnd -Duration $adur -EndCache $finesAudio
                $ahead = [double]$chk.Delay
                if ($chk.TooLong) {
                    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.largo' -Values @((Format-CvNumber $chk.Diff), $lbl, (Format-CvNumber $Context.AudioSyncMaxAhead))) -Indent 3
                }
                if ($ahead -gt 0) {
                    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.antes' -Values @($ahead, $lbl)) -Indent 3
                    # Flujo: (1) preguntar el retardo -> ENTER/timeout usa el detectado (o el ultimo tecleado);
                    # (2) PREVIEW FORZOSO del valor definido en (1) -> nunca se acepta sin haberlo visto/oido;
                    # (3) confirmar -> aceptar sigue; rechazar (N) vuelve a (1) a definir otro. El punto de
                    # muestreo del preview se recalcula segun el valor (At >= valor -> audio de origen valido).
                    $timeout = Get-CvPromptTimeout $Context 'audioSync'
                    $cur = $ahead
                    $prevOf = { param($d) Show-CvSyncPreview -Context $Context -File $file -Index ([int]$s.Index) -Delay $d -At (Get-CvSyncPreviewAt -Delay $d -Duration $adur) }
                    $res.Manual = $true
                    $decided = $false
                    while (-not $decided) {
                        # PASO 1: retardo a usar (ENTER/timeout = detectado o ultimo). CUALQUIER valor -incluido
                        # 0 (ninguno)- pasa por preview + confirmacion: no hay atajo que salga del loop sin validar.
                        $ans = (Read-CvLine -Prompt (Get-CvText -Key 'au.sync.ret.q' -Values @((Format-CvNumber $cur))) -TimeoutSec $timeout).Trim()
                        if ($ans -ne '') {
                            $v = ConvertTo-InvDouble $ans
                            if ($null -eq $v) { continue }
                            # Un retardo negativo no se aplica (los dos caminos solo usan Sync > 0): se
                            # guardaba en el job y no hacia nada. Se dice y se vuelve a preguntar.
                            if ($v -lt 0) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.neg') -Indent 3; continue }
                            $cur = $v
                        }
                        # PASO 2: preview forzoso del valor definido (con 0 = "sin retardo", tal cual).
                        & $prevOf $cur
                        # PASO 3: confirmar. SIN timeout (lectura bloqueante): el loop NO sale hasta que se
                        # confirma explicitamente que suena bien -> el preview puede durar mas que el timeout
                        # y no debe auto-aceptar mientras se escucha. ENTER/S = aceptar; N = volver a definir;
                        # P = repetir preview.
                        $confirmed = $false
                        while (-not $confirmed) {
                            $ok = (Read-CvLine -Prompt (Get-CvText -Key 'au.sync.ok.q' -Values @((Format-CvNumber $cur)))).Trim()
                            if ($ok -match '^[Pp]$') { & $prevOf $cur; continue }
                            if ($ok -match '^[Nn]$') { $confirmed = $true }                     # vuelve al paso 2
                            elseif ($ok -eq '' -or $ok -match '^[Ss]$') { $sync = $cur; $decided = $true; $confirmed = $true }   # aceptar
                            # cualquier otra tecla: re-pregunta (no acepta a ciegas)
                        }
                    }
                    Write-Host ''
                }
                elseif ($Context.Debug) {
                    Write-CvLog 'AUDIO' (Get-CvText -Key 'au.sync.ok' -Values @($s.Index))
                }
            }
        }
        $tracks += [pscustomobject]@{
            Index   = [int]$s.Index
            Is51    = [bool]$s.Is51
            Sync    = [double]$sync
            Lang    = $lang
            Default = [bool]$s.Default
        }
        if ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.info.pista' -Values @($s.Index, $lang, $s.Channels, $s.Default)) }
    }
    $res.Tracks = @($tracks)
    return [pscustomobject]$res
}

function Get-MaxVolume {
    <# Mide el pico (max_volume, dB) de una fuente descrita por sus args de entrada. #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string[]]$InputArgs)
    $a = @('-hide_banner') + $InputArgs + @('-af','volumedetect','-f','null','-')
    $r = Invoke-ToolCapture -Exe $Context.FFmpeg -Arguments $a -Context $Context
    $m = [regex]::Match($r.StdErr, 'max_volume:\s*(-?\d+(\.\d+)?)')
    if ($m.Success) { return (ConvertTo-InvDouble $m.Groups[1].Value) }
    return $null
}

function Get-CvAudioEncodeArgs {
    <#
        Construye (PURO: sin ejecutar) el comando ffmpeg del ENCODE final de una pista de audio a su
        temporal, a partir de piezas ya resueltas por Invoke-AudioRun (la medicion de 'peak', el WAV
        clasico de sincronia y el 'aacgain' posterior son I/O y se quedan fuera). $ChainParts = cadena de
        filtros ya montada (sincronia+downmix+volumen, via Get-CvAudioFilterChain); si esta vacia, mapeo
        directo con $MapPre. $FromWav = la fuente es el WAV ya recortado (no se re-aplica -t de pruebas).
        Golden-testeable.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Codec, [Parameter(Mandatory)][int]$Channels,
        [Parameter(Mandatory)]$Ar, [string]$Bitrate = '', [Parameter(Mandatory)][string[]]$SourceInput,
        [string[]]$MapPre = @(), [Parameter(Mandatory)][string]$ALabel, $ChainParts = @(),
        [bool]$FromWav = $false, [Parameter(Mandatory)][string]$OutFile
    )
    $ffArgs = @('-hide_banner','-y','-threads',"$($Context.Threads)") + $SourceInput
    if (@($ChainParts).Count -gt 0) {
        $ffArgs += @('-filter_complex', ("[{0}]{1}[a]" -f $ALabel, (@($ChainParts) -join ',')), '-map','[a]')
    } else {
        $ffArgs += $MapPre
    }
    # Codec de salida. '-aac_coder twoloop' es exclusivo del AAC nativo (coder de mayor calidad).
    # FLAC es sin perdida (el bitrate no aplica). El resto usa el samplerate dado y el bitrate.
    $ffArgs += @('-c:a',$Codec)
    if ($Codec -eq 'aac') { $ffArgs += @('-aac_coder', $(if ("$($Context.AacCoder)") { "$($Context.AacCoder)" } else { 'twoloop' })) }
    $ffArgs += @('-ac',"$Channels",'-ar',"$Ar")
    if ($Bitrate -and $Codec -ne 'flac') { $ffArgs += @('-b:a',"$Bitrate") }
    # Modo pruebas: acotar la salida (si la fuente es el WAV clasico, ya viene recortado).
    if ($Context.TestLimit -gt 0 -and -not $FromWav) { $ffArgs += @('-t',"$($Context.TestLimit)") }
    $ffArgs += $OutFile
    return ,$ffArgs
}

function Invoke-AudioRun {
    <#
        Extrae/recodifica UNA pista de audio a un temporal (AAC -> .m4a; resto -> .mka), con sincronia y
        normalizacion de volumen. -Pos = posicion 0-based de la pista en la salida (para la multipista:
        cada pista va a <name>_aN.*); pos 0 = predeterminada. Devuelve la RUTA del temporal generado, o
        $null si falla.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Prof,
        [Parameter(Mandatory)][string]$File, [double]$Sync = 0, [int]$Index = 0, [bool]$Is51 = $false,
        # Duracion del audio en segundos (para el % y ETA del progreso). 0 = desconocida (sin %/ETA).
        [double]$Duration = 0,
        # Canales de la pista de ORIGEN (para no hacer upmix: audioChannels es un MAXIMO). 0 = desconocido.
        [int]$SourceChannels = 0,
        # Posicion 0-based de la pista en la salida (multipista): define el temporal <name>_aN.*.
        [int]$Pos = 0,
        # Ganancia 'peak' YA medida por quien llama (Measure-CvPeakGains, todas las pistas en una sola
        # lectura del archivo). Sin ella, se mide aqui esta pista; y con la fuente WAV de sincronia
        # tambien, porque entonces lo que se codifica ya no es la pista del original tal cual.
        $PeakGain = $null
    )
    $name   = [System.IO.Path]::GetFileNameWithoutExtension($File)
    $atmp   = Get-CvAudioTempPath -Context $Context -Name $name -Pos $Pos
    # Codec de salida al recodificar (perfil; 'aac' por defecto y para compatibilidad con jobs antiguos).
    # AAC va en .m4a (compatible con aacgain); el resto en .mka (Matroska) que admite cualquier codec.
    $codec  = "$($Prof.AudioCodec)".ToLower(); if (-not $codec) { $codec = 'aac' }
    $outM4a = if ($codec -eq 'aac') { $atmp.M4a } else { $atmp.Mka }
    # Limpiar CUALQUIER temporal de audio previo de ESTA pos (m4a y mka) para no dejar el que no toca.
    $oldTemps = @(
        $atmp.M4a
        $atmp.Mka
    )
    foreach ($old in $oldTemps) {
        if (Test-Path -LiteralPath $old) { Remove-Item -Force -LiteralPath $old -ErrorAction SilentlyContinue }
    }

    $hz = if ($Prof.AudioHz) { $Prof.AudioHz } else { $Context.DefaultAudioHz }
    # Plan por pista (canales sin upmix + decision de downmix voz reforzada + pan), fuente unica
    # Resolve-CvAudioTrackPlan, compartido con la ejecucion en una pasada. El aviso de canales capados
    # y las lineas de downmix se emiten aqui con los campos del plan.
    $plan   = Resolve-CvAudioTrackPlan -Context $Context -Prof $Prof -SourceChannels $SourceChannels -Is51 $Is51
    if ($plan.Capped) { Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.noupmix' -Values @($SourceChannels, $plan.Target)) }
    $ch     = $plan.Channels
    $layout = Get-CvChannelLayout $ch
    # Downmix con VOZ REFORZADA (BETA): solo al bajar 5.1 -> estereo (ch=2) con downmix 'dialogue'.
    # pan por INDICES (vale para 5.1 y 5.1(side)): sube el central (c2 = dialogos) y baja los
    # surrounds (c4/c5); descarta el LFE (c3). Coeficientes clip-safe (suman 1.0), asi el pico del
    # downmix nunca supera el de origen y la normalizacion 'peak' (medida en el origen) sigue valida.
    # BETA: los coeficientes son provisionales, a la espera de validarlos/ajustarlos con mas material.
    # Doble llave mientras sea beta: el modo 'dialogue' solo refuerza la voz si test.betaDownmix ($true).
    $wantDialogue = $plan.WantDialogue
    $downmix      = $plan.Downmix
    $panDown      = $plan.DownmixPan
    # Indicar SIEMPRE el downmix 5.1 -> estereo y con que modo: voz reforzada (beta activo), o estandar
    # de ffmpeg (aformat, que atenua el central). Si se pidio 'dialogue' pero el beta esta desactivado,
    # avisar de que sigue en estandar hasta activar test.betaDownmix. Asi se ve en el worker que se hizo.
    if ($ch -eq 2 -and $Is51) {
        if ($downmix)          { Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.dmx.voz') }
        elseif ($wantDialogue) { Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.dmx.est') }
        else                   { Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.dmx.est2') }
    }

    # Fuente + sincronia (encode.syncAdelay elige el metodo):
    #  - ADELAY (por defecto): el retardo se aplica con el filtro 'adelay' en la MISMA pasada de
    #    codificacion (encadenado con el volumen), sin WAV intermedio.
    #  - CLASICO (syncAdelay=$false): se genera un WAV (silencio + pista) y luego se codifica ese WAV.
    $sourceInput = $null   # args de -i para medir y para codificar
    $mapPre      = @()     # -map (+ -vn/-sn...) cuando NO hay filtro
    $aLabel      = ''      # etiqueta de la pista de audio en el filtro
    $syncFilter  = ''      # filtro de retardo (solo modo adelay)
    $fromWav     = $false  # $true = la fuente es el WAV ya recortado (clasico con sincronia)

    if ($Sync -gt 0 -and $Context.SyncAdelay) {
        # ADELAY: retardo en una pasada con adelay (ms), sin WAV.
        Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.sync.adelay' -Values @($Sync))
        $sourceInput = @('-i',$File)
        $mapPre      = @('-map',"0:$Index",'-vn','-sn','-map_chapters','-1')
        $aLabel      = "0:$Index"
        $syncFilter  = Get-CvAdelayFilter $Sync
    }
    elseif ($Sync -gt 0) {
        # CLASICO: WAV = silencio + pista, en el layout de salida; el índice concreto (0:Index),
        # no 0:a (que seria la PRIMERA pista y podria no ser la seleccionada).
        $wav = $atmp.SyncWav
        if (Test-Path -LiteralPath $wav) { Remove-Item -Force -LiteralPath $wav -ErrorAction SilentlyContinue }
        # La pista (a2) se lleva al layout de salida con aformat; si hay downmix con voz reforzada,
        # el propio pan hace el downmix a estereo (sustituye al aformat). El silencio se genera ya en
        # el layout de salida y se concatena delante.
        $a2f = if ($downmix) { $panDown } else { "aformat=channel_layouts=$layout" }
        # OJO: el silencio 'd=' debe ir con PUNTO decimal (InvariantCulture); "$Sync" en locale ES daria
        # "0,5" y ffmpeg parte el filtro por la coma (aevalsrc=0:d=0,5 -> error). Bug real de locale.
        $syncSec = ([double]$Sync).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $fc = ("[0:{0}]{1}[a2];aevalsrc=0:d={2}:sample_rate={3}:channel_layout={4}[sil];[sil][a2]concat=n=2:v=0:a=1[out]" -f $Index, $a2f, $syncSec, $hz, $layout)
        Start-CvStep $Context 'AUDIO' (Get-CvText -Key 'au.sil.gen' -Values @($Sync))
        $wavArgs = @('-hide_banner','-y','-i',$File,'-filter_complex',$fc,'-map','[out]')
        if ($Context.TestLimit -gt 0) { $wavArgs += @('-t',"$($Context.TestLimit)") }  # modo pruebas
        # RF64 si pasa de 4 GB (un 5.1 de mas de ~2,5 h): la cabecera WAV es de 32 bits y, sin esto, el
        # tamano daba la vuelta y al leerlo el audio se cortaba con ffmpeg diciendo que todo fue bien.
        $wavArgs += @('-rf64', 'auto')
        $wavArgs += $wav
        $wavCode = Invoke-ToolShow -Exe $Context.FFmpeg -Arguments $wavArgs -Context $Context
        # Bien = ffmpeg acabo con 0 Y dejo algo. Mirando solo si existia el .wav, un fallo a mitad de
        # la decodificacion dejaba un WAV valido pero CORTADO, y la salida llevaba el audio truncado.
        $syncOk = (([int]$wavCode -eq 0) -and (Test-Path -LiteralPath $wav) -and ((Get-Item -LiteralPath $wav).Length -gt 0))
        if (-not $syncOk -and (Test-Path -LiteralPath $wav)) { Remove-Item -Force -LiteralPath $wav -ErrorAction SilentlyContinue }
        Stop-CvStep $Context 'AUDIO' $syncOk -FailMsg (Get-CvText -Key 'au.sil.mal')
        if (-not $syncOk) { return $null }
        $sourceInput = @('-i',$wav)
        $mapPre      = @('-map','0:a')
        $aLabel      = '0:a'
        $fromWav     = $true
    }
    else {
        $sourceInput = @('-i',$File)
        $mapPre      = @('-map',"0:$Index",'-vn','-sn','-map_chapters','-1')
        $aLabel      = "0:$Index"
    }

    # Metodo de volumen (invalido->default; aacgain->peak si el codec no es AAC): Resolve-CvVolumeMethod.
    $vm     = Resolve-CvVolumeMethod -Method $Context.VolumeMethod -Codec $codec
    $method = $vm.Method
    if ($vm.AacgainDowngraded) { Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.vol.aacgno' -Values @($codec, $vm.Method)) }

    # Filtro principal de VOLUMEN (se encadenara con $syncFilter en una sola cadena de filtros).
    $mainFilter = ''
    if ($method -eq 'peak') {
        # PEAK: medir el pico (volumedetect) y subirlo hasta el objetivo volume.peakTarget
        # (0 dBFS por defecto; -1 deja margen contra el clipping inter-sample del AAC).
        # Solo se AMPLIFICA (gain > 0): si el pico ya supera el objetivo no se atenua.
        $target = [double]$Context.PeakTarget
        # En modo pruebas medimos solo el tramo que se codifica (-t). Si la fuente es el WAV ya
        # viene recortado, asi que el -t solo se añade cuando la fuente es el archivo original.
        $measureArgs = $sourceInput + $mapPre
        if ($Context.TestLimit -gt 0 -and -not $fromWav) { $measureArgs += @('-t',"$($Context.TestLimit)") }
        # Medir el pico recorre TODO el audio (volumedetect): puede tardar. Paso con ✓ para que
        # no parezca colgado entre "Resolucion" y "Aplicando ganancia".
        $pk = $(if ($null -ne $PeakGain -and -not $fromWav) { $PeakGain } else { Measure-CvPeakGain -Context $Context -Tag 'AUDIO' -InputArgs $measureArgs -Target $target })
        if ($pk.Gain -gt 0) {
            Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.vol.gan' -Values @($pk.Gain))
            $mainFilter = $pk.Filter
        } elseif ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.vol.sin') }
    }
    elseif ($method -eq 'loudnorm') {
        # LOUDNORM: normalizacion de sonoridad EBU R128 (una pasada). I/TP/LRA desde config (fuente unica
        # Get-CvLoudnormFilter, compartida con la ejecucion en una pasada).
        Write-CvInfoStep $Context 'AUDIO' (Get-CvText -Key 'au.vol.norm' -Values @($Context.LoudnormI, $Context.LoudnormTP, $Context.LoudnormLRA))
        $mainFilter = Get-CvLoudnormFilter -I $Context.LoudnormI -TP $Context.LoudnormTP -LRA $Context.LoudnormLRA
    }
    else {
        # AACGAIN: se codifica sin ajuste y despues se aplica la ganancia sin perdida.
        if ($Context.Debug) { Write-CvLog 'AUDIO' (Get-CvText -Key 'au.vol.aacg') }
    }

    # Cadena de filtros = sincronia (adelay, beta) + downmix voz + volumen; si no hay ninguno, mapeo
    # directo. El downmix pan va DESPUES de la sincronia y ANTES del volumen (orden en la fuente unica
    # Get-CvAudioFilterChain). Si la fuente es el WAV clasico, el downmix ya se hizo al generarlo.
    # Cadena de filtros (alinear inicio -> sincronia -> downmix -> volumen; el downmix del WAV clasico ya se hizo al generarlo)
    # y comando de encode final (Get-CvAudioEncodeArgs, puro). Opus fuerza 48 kHz (44,1 falla).
    $panPart    = if ($downmix -and -not $fromWav) { $panDown } else { '' }
    $chainParts = Get-CvAudioFilterChain -AlignFilter (Get-CvAudioAlignFilter $Context) -SyncFilter $syncFilter -DownmixPan $panPart -VolumeFilter $mainFilter
    $arOut      = if ($codec -eq 'libopus') { 48000 } else { $hz }
    $ffArgs     = Get-CvAudioEncodeArgs -Context $Context -Codec $codec -Channels $ch -Ar $arOut -Bitrate "$($Prof.AudioBitrate)" -SourceInput $sourceInput -MapPre $mapPre -ALabel $aLabel -ChainParts $chainParts -FromWav $fromWav -OutFile $outM4a

    # Progreso inline (% + ETA) si esta activo y sabemos la duracion; si no, ventana aparte + ✓.
    # Total aprox. = duracion (+ el silencio de sincronia, que alarga la salida), acotado a TestLimit.
    $progTotal = [double]$Duration
    if ($Sync -gt 0) { $progTotal += [double]$Sync }
    if ($Context.TestLimit -gt 0) { $progTotal = [math]::Min($progTotal, [double]$Context.TestLimit) }
    $global:CvLastToolError = $null   # el modo progreso lo rellena; se vuelca al log si ffmpeg falla
    if ($Context.Progress -and -not $Context.Debug -and $progTotal -gt 0) {
        $code = Invoke-ToolProgress -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context -Label (Get-CvText -Key 'au.recod') -TotalSeconds $progTotal
    } else {
        Start-CvStep $Context 'AUDIO' (Get-CvText -Key 'au.recod')
        $code = Invoke-ToolShow -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context
    }
    if ($code -ne 0) {
        Stop-CvStep $Context 'AUDIO' $false -FailMsg (Get-CvText -Key 'vd.run.codigo' -Values @($code))
        Show-CvToolError -Context $Context -Category 'AUDIO' -Name $name -Tool 'ffmpeg-audio'
        if (Test-Path -LiteralPath $outM4a)       { Remove-Item -Force -LiteralPath $outM4a -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $atmp.SyncWav) { Remove-Item -Force -LiteralPath $atmp.SyncWav -ErrorAction SilentlyContinue }
        return $null
    }
    Stop-CvStep $Context 'AUDIO' $true

    # AACGAIN: aplicar la ganancia ReplayGain sobre el m4a ya codificado (sin recodificar).
    if ($method -eq 'aacgain' -and (Test-Path -LiteralPath $outM4a)) {
        if ("$($Context.AacGain)" -ne '' -and (Test-Path -LiteralPath $Context.AacGain)) {
            Start-CvStep $Context 'AUDIO' (Get-CvText -Key 'au.aacg.apl')
            # Su codigo de salida cuenta: antes se daba por bueno siempre. Un fallo no tira el archivo
            # (aacgain no toca el .m4a si no termina), pero se dice: el audio queda sin ajustar.
            $agCode = Invoke-ToolShow -Exe $Context.AacGain -Arguments @('/r','/c','/q', $outM4a) -Context $Context
            Stop-CvStep $Context 'AUDIO' ([int]$agCode -eq 0) -FailMsg (Get-CvText -Key 'au.aacg.mal' -Values @($agCode))
        } else {
            Write-CvLog 'AUDIO' (Get-CvText -Key 'au.aacg.no')
        }
    }

    # limpieza del wav temporal
    if (Test-Path -LiteralPath $atmp.SyncWav) { Remove-Item -Force -LiteralPath $atmp.SyncWav -ErrorAction SilentlyContinue }

    if (Test-Path -LiteralPath $outM4a) { return $outM4a }
    return $null
}

Export-ModuleMember -Function *
