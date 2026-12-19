<#
    Video.psm1 - Fase ASK (deteccion de bordes / resize / animacion) y fase RUN (codificacion).
    Espejo de process_video.cmd.
#>

function Find-CropDetect {
    <#
        Escanea un tramo del video con cropdetect y devuelve el recorte mas frecuente
        (formato W:H:X:Y) o $null si no se detecta nada.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [int]$Start = -1, [int]$Duration = -1, [int]$Index = -1
    )
    if ($Start -lt 0)    { $Start = [int]$Context.BorderStart }
    if ($Duration -lt 0) { $Duration = [int]$Context.BorderDur }
    $stop = $Start + $Duration
    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.scan' -Values @($Duration, $Start)) -Indent 3
    # Si se indica -Index, analizar ESA pista (no la primera): importa con varias pistas de video.
    $mapArg = if ($Index -ge 0) { @('-map', ("0:{0}" -f $Index)) } else { @() }
    $r = Invoke-ToolCapture -Exe $Context.FFmpeg -Arguments (@(
        '-hide_banner','-ss', "$Start", '-to', "$stop", '-i', $File
    ) + $mapArg + @('-vf','cropdetect','-f','null','-')) -Context $Context
    $cropMatches = [regex]::Matches($r.StdErr, 'crop=(\d+:\d+:\d+:\d+)')
    if ($cropMatches.Count -eq 0) { return $null }
    # La ULTIMA linea, no la mas repetida: cropdetect ACUMULA dentro de la ventana analizada -la caja
    # de contenido solo crece- asi que la ultima es la que cubre todo lo que se ha visto en ese tramo.
    # La mas repetida sesga hacia el plano que mas dure (un plano oscuro de 3 s deja su caja pequena
    # repetida 70 veces), y era lo que hacia que un tramo con una escena oscura al principio
    # devolviera un recorte que se comia imagen.
    return $cropMatches[$cropMatches.Count - 1].Groups[1].Value
}

function Test-CvCropSignificant {
    <#
        PURO. Un recorte detectado, es una BARRA de verdad o solo el ruido de borde que cropdetect
        quita casi siempre? Se compara cuanto reduce (ancho o alto, lo que mas) contra -MinPct
        (encode.video.border.minCropPct). Ojo con los tipos: '1 - w/iw' con enteros da 0 ENTERO y
        [math]::Max(int, decimal) truncaria el otro termino, asi que se castea a [double].
    #>
    param([string]$Crop, [int]$Width, [int]$Height, [double]$MinPct)
    if ($Width -le 0 -or $Height -le 0) { return $false }
    $q = "$Crop" -split ':'
    if ($q.Count -lt 2) { return $false }
    $cw = 0; $ch = 0
    if (-not [int]::TryParse($q[0], [ref]$cw)) { return $false }
    if (-not [int]::TryParse($q[1], [ref]$ch)) { return $false }
    $red = [math]::Max([double](1 - $cw / $Width), [double](1 - $ch / $Height)) * 100
    return ($red -ge $MinPct)
}

function Get-CvOutputSize {
    <#
        PURO. Tamano que va a tener la imagen FINAL: se parte del de origen, se aplica el recorte y
        despues el reescalado, que es el orden en que los encadena el filtro (Get-CvVideoFilterChain).
        Sirve para CONTARLO -el resumen dice 'queda 1920x960'-, no para construir el filtro.

        El reescalado admite lo mismo que 'scale=': 'W:H' fijo, o '-1'/'-2' en un eje = automatico
        conservando el aspecto ('-2' ademas obliga a par, que es lo que piden casi todos los codecs).
        Se ignora lo que venga tras una coma ('1920:800,setsar=1'): eso ya no es tamano.

        Devuelve @{ Width; Height; CropWidth; CropHeight; Left; Top; Right; Bottom; Cropped; Scaled },
        todo 0/false si no se sabe el tamano de origen.
    #>
    param(
        [int]$Width,
        [int]$Height,
        [string]$Crop = '',
        [string]$Resize = ''
    )
    $r = @{
        Width      = 0
        Height     = 0
        CropWidth  = 0
        CropHeight = 0
        Left       = 0
        Top        = 0
        Right      = 0
        Bottom     = 0
        Cropped    = $false
        Scaled     = $false
    }
    if ($Width -le 0 -or $Height -le 0) { return $r }
    $w = $Width
    $h = $Height
    if ("$Crop".Trim() -match '^(\d+):(\d+):(\d+):(\d+)$') {
        $cw = [int]$Matches[1]; $ch = [int]$Matches[2]; $cx = [int]$Matches[3]; $cy = [int]$Matches[4]
        if ($cw -gt 0 -and $ch -gt 0 -and ($cw + $cx) -le $Width -and ($ch + $cy) -le $Height) {
            $r.CropWidth  = $cw
            $r.CropHeight = $ch
            $r.Left       = $cx
            $r.Top        = $cy
            $r.Right      = $Width  - $cw - $cx
            $r.Bottom     = $Height - $ch - $cy
            $r.Cropped    = ($cw -ne $Width -or $ch -ne $Height)
            $w = $cw
            $h = $ch
        }
    }
    $spec = (("$Resize" -split ',')[0]).Trim()
    if ($spec -ne '') {
        $p = $spec -split ':'
        if ($p.Count -ge 2) {
            $tw = 0; $th = 0
            [void][int]::TryParse($p[0].Trim(), [ref]$tw)
            [void][int]::TryParse($p[1].Trim(), [ref]$th)
            # <= 0 = token automatico ('-1'/'-2') o expresion: esa dimension la marca el aspecto.
            # OJO con el redondeo: '-2' no trunca, redondea al PAR MAS CERCANO (1920x1080 a '-2:480'
            # da 854, no 852). Se calcula sobre el valor exacto en double; '-1' redondea al entero.
            $par = {
                param([double]$Exact, [bool]$Even)
                if ($Even) { return ([int][math]::Round($Exact / 2.0, [System.MidpointRounding]::AwayFromZero)) * 2 }
                return [int][math]::Round($Exact, [System.MidpointRounding]::AwayFromZero)
            }
            if ($tw -gt 0 -and $th -gt 0) {
                $w = $tw; $h = $th
            } elseif ($tw -gt 0) {
                $h = [Math]::Max(2, (& $par (($h * $tw) / [double]$w) ($p[1].Trim() -eq '-2'))); $w = $tw
            } elseif ($th -gt 0) {
                $w = [Math]::Max(2, (& $par (($w * $th) / [double]$h) ($p[0].Trim() -eq '-2'))); $h = $th
            }
            $r.Scaled = ($w -ne $(if ($r.CropWidth -gt 0) { $r.CropWidth } else { $Width }) -or
                         $h -ne $(if ($r.CropHeight -gt 0) { $r.CropHeight } else { $Height }))
        }
    }
    $r.Width  = $w
    $r.Height = $h
    return $r
}

function Get-CvVideoQualityTiers {
    <#
        Los escalones de CALIDAD por tamano, de mayor a menor, con el tamano de referencia de cada
        uno (16:9). Los nombres no se traducen: '1080p' o '4K' se dicen igual en todas partes.

        Los SD van por su ancho MOSTRADO a 16:9 (576p = 1024, 480p = 854), no por los 720 que se
        almacenan: con 720 de ancho, un DVD NTSC (720x480) llegaba al ancho de 576p y se quedaba en
        un escalon que no es el suyo.
    #>
    $t = @(
        @{ Value = '8K';    Width = 7680; Height = 4320 }
        @{ Value = '4K';    Width = 3840; Height = 2160 }
        @{ Value = '1440p'; Width = 2560; Height = 1440 }
        @{ Value = '1080p'; Width = 1920; Height = 1080 }
        @{ Value = '720p';  Width = 1280; Height = 720 }
        @{ Value = '576p';  Width = 1024; Height = 576 }
        @{ Value = '480p';  Width = 854;  Height = 480 }
        @{ Value = '360p';  Width = 640;  Height = 360 }
        @{ Value = '240p';  Width = 426;  Height = 240 }
    )
    return ,$t
}

function Get-CvVideoQuality {
    <#
        PURO. Calidad ('1080p', '4K'...) de un tamano, SIN ser estricto: un video cae en el primer
        escalon al que llegue por el ANCHO o por el ALTO, con un margen (-Tolerance, 0.1 = 10%).

        - Por el ancho O el alto, y no solo por el alto, porque una pelicula panoramica sin barras
          (1920x800) es 1080p aunque mida 800 de alto: mirando solo el alto saldria 720p, y es
          mentira. Igual 3840x1600 es 4K.
        - El margen es lo que hace que un 1920x1063 o un 1904x1072 (recortes de unos pixeles)
          sigan siendo 1080p.

        Se pasa el ancho MOSTRADO (Get-CvDisplayWidth) en los anamorficos. Sin tamano, ''; por
        debajo del ultimo escalon, '<240p'.
    #>
    param(
        [int]$Width = 0,
        [int]$Height = 0,
        [double]$Tolerance = 0.1,
        $Tiers = $null
    )
    if ($Width -le 0 -or $Height -le 0) { return '' }
    $tol = [Math]::Min(0.5, [Math]::Max(0.0, [Math]::Abs($Tolerance)))
    $lista = $Tiers
    if ($null -eq $lista) { $lista = Get-CvVideoQualityTiers }
    $ultimo = ''
    foreach ($t in $lista) {
        $ultimo = "$($t.Value)"
        $llegaAncho = ($Width  -ge ([double]$t.Width  * (1.0 - $tol)))
        $llegaAlto  = ($Height -ge ([double]$t.Height * (1.0 - $tol)))
        if ($llegaAncho -or $llegaAlto) { return $ultimo }
    }
    if ($ultimo -eq '') { return '' }
    return ('<' + $ultimo)
}

function Get-CvVideoQualityPair {
    <#
        PURO. La calidad del ORIGINAL y la de la SALIDA de un job, a partir del tamano almacenado del
        original (+ su SAR) y de lo que el job le hace: recorte y reescalado (Get-CvOutputSize, el
        mismo calculo que el resumen).

        La salida se mide con el ancho MOSTRADO, como el original: si el reescalado no cuadra los
        pixeles (no lleva 'setsar=1'), el SAR sigue valiendo para la salida.

        -Skip (job sin video) deja la salida en ''. Devuelve @{ Source; Output }.
    #>
    param(
        [int]$Width = 0,
        [int]$Height = 0,
        [string]$Sar = '',
        [string]$Crop = '',
        [string]$Resize = '',
        [bool]$Skip = $false,
        [double]$Tolerance = 0.1
    )
    $res = @{
        Source = ''
        Output = ''
    }
    if ($Width -le 0 -or $Height -le 0) { return $res }
    $res.Source = Get-CvVideoQuality -Width (Get-CvDisplayWidth -Width $Width -Sar $Sar) -Height $Height -Tolerance $Tolerance
    if ($Skip) { return $res }
    $geo = Get-CvOutputSize -Width $Width -Height $Height -Crop $Crop -Resize $Resize
    if ([int]$geo.Width -le 0) { return $res }
    $ow = $(if ("$Resize" -match 'setsar=1') { [int]$geo.Width } else { Get-CvDisplayWidth -Width ([int]$geo.Width) -Sar $Sar })
    # Con un 'W:H' FIJO que cambia la proporcion almacenada, scale reajusta el SAR para conservar la
    # proporcion MOSTRADA: el ancho mostrado sale del de la entrada, no del SAR de origen (un HDV
    # 1440x1080 4:3 a '1280:720' es un 1280x720 cuadrado, no 1707 de ancho).
    $spec = (("$Resize" -split ',')[0]).Trim()
    if ("$Resize" -notmatch 'setsar=1' -and $spec -match '^(\d+):(\d+)$' -and [int]$Matches[1] -gt 0 -and [int]$Matches[2] -gt 0) {
        $iw = if ([bool]$geo.Cropped) { [int]$geo.CropWidth } else { $Width }
        $ih = if ([bool]$geo.Cropped) { [int]$geo.CropHeight } else { $Height }
        if ($ih -gt 0) { $ow = [int][math]::Floor((Get-CvDisplayWidth -Width $iw -Sar $Sar) * [double]$geo.Height / $ih + 0.5) }
    }
    $res.Output = Get-CvVideoQuality -Width $ow -Height ([int]$geo.Height) -Tolerance $Tolerance
    return $res
}

function Format-CvCropCut {
    <#
        PURO. El recorte contado en PIXELES y por lados ('quita 60px arriba y 60px abajo'), que es lo
        que se entiende de un vistazo; el 'W:H:X:Y' del filtro no dice cuanto se va por cada lado.
        '' si no se quita nada.
    #>
    param(
        [int]$Left   = 0,
        [int]$Top    = 0,
        [int]$Right  = 0,
        [int]$Bottom = 0
    )
    # Barras simetricas (el caso normal): se dice una vez y se nombra lo que son.
    if ($Top -gt 0 -and $Top -eq $Bottom -and $Left -eq 0 -and $Right -eq 0) {
        return (Get-CvText -Key 'crop.horiz' -Values @($Top))
    }
    if ($Left -gt 0 -and $Left -eq $Right -and $Top -eq 0 -and $Bottom -eq 0) {
        return (Get-CvText -Key 'crop.vert' -Values @($Left))
    }
    $bits = @()
    if ($Top    -gt 0) { $bits += (Get-CvText -Key 'crop.arriba' -Values @($Top)) }
    if ($Bottom -gt 0) { $bits += (Get-CvText -Key 'crop.abajo'  -Values @($Bottom)) }
    if ($Left   -gt 0) { $bits += (Get-CvText -Key 'crop.izq'    -Values @($Left)) }
    if ($Right  -gt 0) { $bits += (Get-CvText -Key 'crop.der'    -Values @($Right)) }
    if ($bits.Count -eq 0) { return '' }
    return (Get-CvText -Key 'crop.quita' -Values @(($bits -join (Get-CvText -Key 'crop.y'))))
}

function Merge-CvCropBoxes {
    <#
        PURO. Convierte los recortes detectados en VARIOS puntos del video en UNO solo, que es el que
        se puede aplicar sin comerse imagen. Tres pasos, y cada uno arregla un error real:

        1. UNION. Una barra negra es lo que esta negro en TODOS los puntos; si en un punto la imagen
           llega mas lejos, ahi hay contenido. Por eso se toma la caja que ENGLOBA a todas y no la mas
           votada: con votos, dos planos oscuros ganaban a la unica muestra que veia el fotograma
           entero, y el recorte resultante cortaba imagen (o no se aplicaba ninguno).
        2. SIMETRIA. Las barras de un letterbox/pillarbox son simetricas: si un lado dice 94px y el
           opuesto 2px, la diferencia es contenido oscuro de un plano, no barra. Se toma el MENOR de
           cada par, que es lo conservador.
        3. RUIDO POR EJE. cropdetect casi siempre quita unos pixeles de borde sucio. Si lo que se
           quitaria en un eje no llega a -MinPct, ese eje no se toca (el otro puede si recortarse).

        -Boxes son cadenas 'W:H:X:Y'. Devuelve 'W:H:X:Y' (o '' si no hay nada que recortar).
    #>
    param(
        $Boxes,
        [int]$Width,
        [int]$Height,
        [double]$MinPct = 2
    )
    if ($Width -le 0 -or $Height -le 0) { return '' }
    $x1 = $Width; $y1 = $Height; $x2 = 0; $y2 = 0
    $n = 0
    foreach ($b in @($Boxes)) {
        if ("$b" -notmatch '^(\d+):(\d+):(\d+):(\d+)$') { continue }
        $w = [int]$Matches[1]; $h = [int]$Matches[2]; $x = [int]$Matches[3]; $y = [int]$Matches[4]
        if ($w -le 0 -or $h -le 0 -or ($x + $w) -gt $Width -or ($y + $h) -gt $Height) { continue }
        $n++
        if ($x -lt $x1) { $x1 = $x }
        if ($y -lt $y1) { $y1 = $y }
        if (($x + $w) -gt $x2) { $x2 = $x + $w }
        if (($y + $h) -gt $y2) { $y2 = $y + $h }
    }
    if ($n -eq 0) { return '' }
    # Simetria: de cada par de margenes opuestos, el menor.
    $left = [Math]::Min($x1, $Width  - $x2)
    $top  = [Math]::Min($y1, $Height - $y2)
    if ($left -lt 0) { $left = 0 }
    if ($top  -lt 0) { $top  = 0 }
    # Ruido por eje: lo que no llegue al minimo, no se recorta en ese eje.
    if ((200.0 * $left / $Width)  -lt $MinPct) { $left = 0 }
    if ((200.0 * $top  / $Height) -lt $MinPct) { $top  = 0 }
    if ($left -eq 0 -and $top -eq 0) { return '' }
    $cw = $Width  - (2 * $left)
    $ch = $Height - (2 * $top)
    if ($cw -le 0 -or $ch -le 0) { return '' }
    return ("{0}:{1}:{2}:{3}" -f $cw, $ch, $left, $top)
}

function Resolve-CvCropAutoDecision {
    <#
        PURO. LA decision del modo AUTO de bordes a partir de los votos de Find-CropDetectSamples:
        hay barras y se recortan, no las hay, o la evidencia es ambigua y lo tiene que ver una
        persona. FUENTE UNICA: la usan la consola (Resolve-VideoChoices) y la ventana
        (Get-CvJobAutoPlan), que antes tenian la formula escrita cada una por su lado.

        Devuelve @{ Decision = 'crop'|'none'|'manual'; Crop; Reason }.

        Como se decide (y por que): los puntos NO se votan, se COMBINAN (Merge-CvCropBoxes: union de
        las cajas + simetria + ruido por eje). Una barra es lo que esta negro en TODOS los puntos, asi
        que la mayoria es el criterio equivocado: en un episodio real, dos planos oscuros ganaban por
        votos a la unica muestra que veia el fotograma entero y el resultado era no recortar nada -o
        peor, recortar la caja de un plano oscuro y comerse imagen-.

        Lo unico que se deja para una persona es el recorte DESPROPORCIONADO (-MaxCropPct): quitar mas
        de eso no es un letterbox normal (un 2.39:1 dentro de 16:9 se lleva ~22% del alto; un 4:3
        dentro de 16:9, un 25% del ancho), y casi siempre significa que ningun punto llego a ver un
        plano a pantalla completa. Se propone, pero se pide confirmacion.
    #>
    param(
        $Groups,
        [int]$Width,
        [int]$Height,
        [double]$MinCropPct = 2,
        [int]$MaxCropPct    = 40
    )
    $g = @($Groups)
    if ($g.Count -eq 0) {
        return @{ Decision = 'none'; Crop = ''; Reason = (Get-CvText -Key 'vd.crop.sinbordes') }
    }
    $crop = Merge-CvCropBoxes -Boxes @($g | ForEach-Object { "$($_.Crop)" }) -Width $Width -Height $Height -MinPct $MinCropPct
    if ("$crop" -eq '') {
        # La UNION dice que no hay barras. Pero si la MAYORIA de los tramos ve unas barras que por si
        # solas pasan el minimo, eso no es ruido: es una CONTRADICCION entre tramos -unos creditos a
        # pantalla completa, un corte publicitario, o al reves, planos oscuros que parecen barras-, y
        # la union no puede saber cual de los dos lados miente. Decidir "sin barras" en silencio era
        # justo el fallo que no se ve: se deja para que lo mire una persona, con el recorte propuesto.
        # Los votos, leidos a mano: si un grupo es una HASHTABLE, '.Count' es su numero de claves (2)
        # y no la clave Count -y Measure-Object -Property Count tambien lee eso-. Con pscustomobject
        # da igual, pero aqui llegan de las dos formas.
        $votos = { param($x) if ($x -is [System.Collections.IDictionary]) { [int]$x['Count'] } else { [int]$x.Count } }
        $tot = 0
        $top = $null
        $topN = -1
        foreach ($x in $g) {
            $n = & $votos $x
            $tot += $n
            if ($n -gt $topN) { $top = $x; $topN = $n }
        }
        $topCrop = Merge-CvCropBoxes -Boxes @("$($top.Crop)") -Width $Width -Height $Height -MinPct $MinCropPct
        if ($g.Count -gt 1 -and "$topCrop" -ne '' -and (2 * $topN) -gt $tot) {
            return @{
                Decision = 'manual'
                Crop     = "$topCrop"
                Reason   = (Get-CvText -Key 'vd.crop.desacuerdo' -Values @($topCrop, $topN, $tot))
            }
        }
        return @{ Decision = 'none'; Crop = ''; Reason = (Get-CvText -Key 'vd.crop.ruido') }
    }
    $q  = "$crop" -split ':'
    $cw = [int]$q[0]; $chh = [int]$q[1]
    $redW = [int][math]::Round(100.0 * ($Width  - $cw)  / $Width)
    $redH = [int][math]::Round(100.0 * ($Height - $chh) / $Height)
    $que  = @()
    if ($redH -gt 0) { $que += (Get-CvText -Key 'vd.pct.alto' -Values @($redH)) }
    if ($redW -gt 0) { $que += (Get-CvText -Key 'vd.pct.ancho' -Values @($redW)) }
    # 'alto y ancho' / 'height and width': la conjuncion tambien cambia de idioma.
    $yy   = ' {0} ' -f (Get-CvText -Key 'comun.y')
    if ($redW -gt $MaxCropPct -or $redH -gt $MaxCropPct) {
        return @{
            Decision = 'manual'
            Crop     = "$crop"
            Reason   = (Get-CvText -Key 'vd.crop.grande' -Values @($crop, ($que -join $yy), $MaxCropPct))
        }
    }
    return @{
        Decision = 'crop'
        Crop     = "$crop"
        Reason   = (Get-CvText -Key 'vd.crop.barras' -Values @($crop, ($que -join $yy), @($g).Count))
    }
}

function Resolve-CvBorderZone {
    <#
        PURO. QUE parte del video se mira al buscar bordes negros: cuantos segundos se saltan al
        PRINCIPIO (Head) y al FINAL (Tail). Fuente unica: la usan la consola, el autodescubrimiento de
        la ventana y el boton 'Detectar bordes' del editor, a traves de Find-CropDetectSamples.

        Hay que saltarse los DOS extremos porque ahi no esta la imagen: al principio, logos, cabeceras
        y negros; al final, los CREDITOS -o la promo de la cadena en una captura de TV-, casi siempre a
        pantalla completa. Y la decision automatica UNE lo que ve cada tramo (Merge-CvCropBoxes), asi
        que un solo tramo en los creditos basta para concluir que no hay barras. Paso de verdad: cinco
        capitulos de una serie en HDTV, con barras de 108 px arriba y abajo, todos con su ultimo tramo
        en la promo final a 16:9 completo, y ninguno se recortaba solo. Antes solo se saltaba el
        principio (border.start); el final se miraba hasta el ultimo segundo.

          - TIPO por duracion: desde border.filmMinutes es una PELICULA (border.startFilm /
            border.endSkipFilm: cabecera y creditos mas largos); por debajo, un EPISODIO (border.start /
            border.endSkip). Duracion desconocida = episodio.
          - El escaneo RAPIDO (-Quick, detectBorder 'auto') salta border.autoSkipFactor veces mas: son
            pocos tramos y cortos, y uno mal colocado decide por todos.

        Devuelve @{ Kind = 'film'|'episode'; Head; Tail } en segundos. Si el video es demasiado corto
        para saltarse todo eso, lo resuelve Get-CvBorderSamplePositions (encoge los saltos).
    #>
    param([Parameter(Mandatory)]$Context, [double]$VideoDuration = 0, [switch]$Quick)
    $film = ($VideoDuration -gt 0) -and ($VideoDuration -ge (60.0 * [double]$Context.BorderFilmMinutes))
    $head = if ($film) { [double]$Context.BorderStartFilm } else { [double]$Context.BorderStart }
    $tail = if ($film) { [double]$Context.BorderEndSkipFilm } else { [double]$Context.BorderEndSkip }
    if ($Quick) {
        $f = [Math]::Max(1.0, [double]$Context.BorderAutoSkipFactor)
        $head = $head * $f
        $tail = $tail * $f
    }
    # Floor(x + 0.5) y no [int]: [int] redondea al par (ref-gotchas).
    [pscustomobject]@{
        Kind = $(if ($film) { 'film' } else { 'episode' })
        Head = [int][Math]::Floor([Math]::Max(0.0, $head) + 0.5)
        Tail = [int][Math]::Floor([Math]::Max(0.0, $tail) + 0.5)
    }
}

function Get-CvBorderSamplePositions {
    <#
        PURO. El segundo donde EMPIEZA cada tramo de un escaneo de bordes: -Samples tramos de -Window
        segundos repartidos por igual entre -Head (lo que se salta al principio) y el final menos -Tail.

        Si el video es demasiado corto para saltarse todo eso, los saltos se ENCOGEN en proporcion
        hasta dejar libre al menos la mitad del video: mejor mirar cerca de los extremos que mirar
        siempre el mismo punto. Duracion desconocida: un tramo en -Head, como siempre.

        Emite los segundos uno a uno (no ',$array'): el llamador los recoge con @().
    #>
    param(
        [double]$VideoDuration = 0,
        [int]$Window = 5,
        [int]$Head = 0,
        [int]$Tail = 0,
        [int]$Samples = 1
    )
    if ($Samples -lt 1) { $Samples = 1 }
    if ($Head -lt 0) { $Head = 0 }
    if ($Tail -lt 0) { $Tail = 0 }
    if ($VideoDuration -le 0) { return [int]$Head }
    # El ultimo segundo en el que puede EMPEZAR un tramo de -Window segundos.
    $room = [double]$VideoDuration - $Window - 1
    if ($room -le 0) { return 0 }
    $h = [double]$Head
    $t = [double]$Tail
    if (($h + $t) -gt ($room / 2)) {
        $k = ($room / 2) / ($h + $t)
        $h = $h * $k
        $t = $t * $k
    }
    $first = [int][Math]::Floor($h)
    $last  = [int][Math]::Floor($room - $t)
    if ($last -lt $first) { $last = $first }
    if ($Samples -eq 1) { return $first }
    for ($i = 0; $i -lt $Samples; $i++) {
        [int][Math]::Floor($first + ($last - $first) * $i / ($Samples - 1))
    }
}

function Get-CvCropSampleWindow {
    <#
        Los segundos que escanea CADA punto de la deteccion de bordes. Tiene suelo: por debajo de 5 s
        cropdetect no ve lo suficiente (un fundido a negro o un plano oscuro mandarian el voto), asi
        que una duracion menor se trata como 5. Esta aparte porque la VENTANA tambien lo necesita:
        el campo del escaneo ensena lo que se va a usar de verdad y no lo que se teclee.
    #>
    param([int]$Duration)
    return [int][Math]::Max(5, [int]$Duration)
}

function Find-CropDetectSamples {
    <#
        Escanea bordes en VARIOS puntos repartidos del video y agrupa los recortes por "votos".
        Cada punto escanea $Duration segundos (NO se reparte: N puntos = N escaneos de $Duration),
        desde $Start hasta cerca del final. Devuelve:
          @{ Groups = @( @{Crop; Count} ordenados por votos desc ); Samples }
        Con 1 punto o duracion desconocida, cae al escaneo unico clasico.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [int]$Start = -1, [int]$Duration = -1, [double]$VideoDuration = 0, [int]$Index = -1, [int]$Samples = -1,
        # Segundos del FINAL que no se miran (-1 = los de la zona). -Quick = el escaneo rapido.
        [int]$Tail = -1,
        [switch]$Quick
    )
    # QUE parte se mira: sin -Start/-Tail explicitos, la zona de este tipo de video y escaneo.
    $zone = Resolve-CvBorderZone -Context $Context -VideoDuration $VideoDuration -Quick:$Quick
    if ($Start -lt 0)    { $Start = [int]$zone.Head }
    if ($Tail -lt 0)     { $Tail = [int]$zone.Tail }
    if ($Duration -lt 0) { $Duration = [int]$Context.BorderDur }
    if ($Samples -lt 1)  { $Samples = [int]$Context.BorderSamples }
    if ($Samples -lt 1)  { $Samples = 1 }

    if ($Samples -le 1 -or $VideoDuration -le 0) {
        # Con el mismo suelo de 5 s que los demas puntos (y que ensena la ventana).
        $win1 = Get-CvCropSampleWindow -Duration $Duration
        $p0 = @(Get-CvBorderSamplePositions -VideoDuration $VideoDuration -Window $win1 -Head $Start -Tail $Tail -Samples 1)[0]
        $c = Find-CropDetect -Context $Context -File $File -Start $p0 -Duration $win1 -Index $Index
        $g = if ($c) {
            @([pscustomobject]@{
                Crop  = $c
                Count = 1
            })
        } else { @() }
        return [pscustomobject]@{
            Groups  = $g
            Samples = 1
        }
    }

    $win = Get-CvCropSampleWindow -Duration $Duration           # cada punto escanea $Duration (no se reparte)
    $crops = @()
    foreach ($p in @(Get-CvBorderSamplePositions -VideoDuration $VideoDuration -Window $win -Head $Start -Tail $Tail -Samples $Samples)) {
        $c = Find-CropDetect -Context $Context -File $File -Start $p -Duration $win -Index $Index
        if ($c) { $crops += $c }
    }
    $groups = @($crops | Group-Object | Sort-Object Count -Descending | ForEach-Object {
        [pscustomobject]@{
            Crop  = $_.Name
            Count = $_.Count
        }
    })
    return [pscustomobject]@{
        Groups  = $groups
        Samples = $Samples
    }
}

function Get-CvPlayerCommand {
    <#
        PURO. Con que se abre un video para VERLO entero (no una preview de PREPARAR): devuelve
        @{ Mode; Exe; Args; Shell } segun el modo pedido (preview.player) y lo que hay a mano.

          start    -> lo abre el ASOCIADO de Windows (Shell = $true; el 'Exe' es el propio fichero).
                      Es el modo por defecto: cada uno ya tiene su reproductor puesto, con sus
                      atajos y su historial, y no hay que configurar nada.
          ffplay   -> el ffplay de tools\\. Siempre esta (lo instala el propio programa), asi que es
                      el PLAN B cuando no hay asociacion o el .exe externo no existe.
          external -> el reproductor de preview.playerExe (VLC, MPC-HC...). Si esa ruta no existe se
                      cae a ffplay -y si tampoco, al asociado-: nunca se lanza un exe que no esta.

        Separado del lanzamiento para poder probar la DECISION sin abrir nada.
    #>
    param(
        [string]$Mode   = 'start',
        [string]$Exe    = '',
        [string]$FFplay = '',
        [Parameter(Mandatory)][string]$File
    )
    $m  = "$Mode".ToLower()
    if ($m -eq '') { $m = 'start' }
    $ff = "$FFplay"
    $ffOk = ($ff -ne '') -and (Test-Path -LiteralPath $ff)

    if ($m -eq 'external') {
        $ex = "$Exe".Trim('"').Trim()
        if ($ex -ne '' -and (Test-Path -LiteralPath $ex)) {
            return @{
                Mode  = 'external'
                Exe   = $ex
                Args  = @($File)
                Shell = $false
            }
        }
        $m = $(if ($ffOk) { 'ffplay' } else { 'start' })   # el externo no esta: no se lanza a ciegas
    }
    if ($m -eq 'ffplay') {
        if ($ffOk) {
            # Sin -autoexit: aqui se viene a VER el archivo, no a echarle un vistazo; se cierra con
            # q/ESC o con la X. -window_title para distinguir el original del convertido de un vistazo.
            return @{
                Mode  = 'ffplay'
                Exe   = $ff
                Args  = @(
                    '-hide_banner'
                    '-loglevel'
                    'error'
                    '-window_title'
                    ([System.IO.Path]::GetFileName($File))
                    $File
                )
                Shell = $false
            }
        }
        $m = 'start'
    }
    return @{
        Mode  = 'start'
        Exe   = $File
        Args  = @()
        Shell = $true
    }
}

function Start-CvVideoPlayer {
    <#
        Abre un video para verlo, con lo que diga preview.player. NO ESPERA a que se cierre: quien
        llama es una ventana (la cola) y bloquearla mientras se ve una pelicula no tendria ningun
        sentido -y ademas dejaria la cola sin refrescar-.

        Devuelve @{ Ok; Mode; Error }. No lanza: un reproductor que no arranca no puede tumbar la
        aplicacion, se cuenta y ya.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$File
    )
    if (-not (Test-Path -LiteralPath $File)) {
        return @{ Ok = $false; Mode = ''; Error = (Get-CvText -Key 'vd.noexiste' -Values @($File)) }
    }
    $cmd = Get-CvPlayerCommand -Mode "$($Context.PreviewPlayer)" -Exe "$($Context.PreviewPlayerExe)" `
        -FFplay "$($Context.FFplay)" -File $File
    try {
        if ([bool]$cmd.Shell) {
            # UseShellExecute: es lo que resuelve la asociacion de Windows (con -FilePath a secas,
            # .NET intentaria EJECUTAR el .mkv). Si no hay programa asociado, Start-Process lanza.
            [void](Start-Process -FilePath "$($cmd.Exe)" -ErrorAction Stop)
        } else {
            [void](Start-Process -FilePath "$($cmd.Exe)" -ArgumentList @($cmd.Args) -ErrorAction Stop)
        }
        return @{ Ok = $true; Mode = "$($cmd.Mode)"; Error = '' }
    } catch {
        # El asociado ha fallado (extension sin programa): se intenta con el ffplay de tools antes
        # de darse por vencido, que es el que seguro esta.
        if ("$($cmd.Mode)" -eq 'start' -and "$($Context.FFplay)" -ne '' -and (Test-Path -LiteralPath "$($Context.FFplay)")) {
            try {
                $alt = Get-CvPlayerCommand -Mode 'ffplay' -FFplay "$($Context.FFplay)" -File $File
                [void](Start-Process -FilePath "$($alt.Exe)" -ArgumentList @($alt.Args) -ErrorAction Stop)
                return @{ Ok = $true; Mode = 'ffplay'; Error = '' }
            } catch { }
        }
        return @{ Ok = $false; Mode = "$($cmd.Mode)"; Error = "$($_.Exception.Message)" }
    }
}

function Show-Preview {
    <#
        Reproduce el video con FFplay para revisarlo visualmente. Si se pasa -Crop, aplica el filtro
        de recorte. Por defecto desde el principio y sin limite (preview.start/seconds); se cierra
        con autoexit al acabar o antes con q/ESC.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [string]$Crop = '', [int]$VideoPos = -1, [int]$Seconds = -1, [double]$Duration = 0
    )
    $title = 'ORIGINAL'
    $extra = @()
    # Si se indica -VideoPos, reproducir ESA pista de video (posicion entre las de video).
    if ($VideoPos -ge 0) { $extra += @('-vst', ("v:{0}" -f $VideoPos)) }
    if ($Crop) { $extra += @('-vf', "crop=$Crop"); $title = "RECORTADO $Crop" }
    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.repro' -Values @($title))
    Invoke-CvPreview -Context $Context -File $File -ExtraArgs $extra -Label $title -Seconds $Seconds -Duration $Duration
}

function Show-VideoPreview {
    <#
        Reproduce una pista de VIDEO concreta con FFplay para revisarla (por defecto desde el
        principio y sin limite; inicio/duracion configurables en preview.start/seconds).
        -VideoPos: posicion 0-based entre las pistas de video (se selecciona con '-vst v:N').
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [int]$VideoPos, [string]$Label = 'VIDEO', [int]$Start = -1, [int]$Seconds = -1, [double]$Duration = 0
    )
    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.repro2' -Values @($Label)) -Indent 3
    Invoke-CvPreview -Context $Context -File $File -ExtraArgs @('-vst', ("v:{0}" -f $VideoPos)) -Label $Label -Start $Start -Seconds $Seconds -Duration $Duration
}

function Select-VideoInteractive {
    <#
        Menu para elegir pista de video cuando hay 2+ pistas reales. Permite REPRODUCIR cada
        una ('P N') para confirmar cual es antes de elegirla. Devuelve el stream elegido.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$Info, [Parameter(Mandatory)]$VideoStreams, [int]$DefaultIndex
    )
    $streams = @($VideoStreams)
    $vdur    = Get-MediaDuration $Info
    $to      = Get-CvPromptTimeout $Context 'video'   # auto-aceptar por inactividad (0 = off)
    $chosen  = $null
    while ($null -eq $chosen) {
        $lines = @()
        foreach ($s in $streams) {
            $lang  = Get-Tag $s 'language'; $title = Get-Tag $s 'title'
            $mark  = ' '; if ([int]$s.index -eq $DefaultIndex) { $mark = '*' }
            $titleTxt = ''; if ($title) { $titleTxt = "'$title'" }
            $lines += (Get-CvText -Key 'vd.pista.fila' -Values @($mark, $s.index, $s.width, $s.height, $s.codec_name, $lang, $titleTxt))
        }
        Show-Menu -Title (Get-CvText -Key 'vd.sel.tit') -Lines $lines -Indent 3
        $a = (Read-CvMenuLine ("   [VIDEO] - Indice / 'P N'=reproducir (opc. seg inicio: 'P N 300') [{0}]" -f $DefaultIndex) $to).Trim()
        if ($a -eq '') { $a = "$DefaultIndex" }

        $play = ConvertFrom-CvPlayCommand $a
        if ($play) {
            $match = $streams | Where-Object { [int]$_.index -eq $play.Index } | Select-Object -First 1
            if ($match) { Show-VideoPreview -Context $Context -File $File -VideoPos (Get-VideoStreamPos -Info $Info -Index $play.Index) -Label (Get-CvText -Key 'vd.pista.n' -Values @($play.Index)) -Start $play.Start -Duration $vdur }
            else { Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow }
            continue
        }

        $n = 0
        if ([int]::TryParse($a, [ref]$n)) {
            $match = $streams | Where-Object { [int]$_.index -eq $n } | Select-Object -First 1
            if ($match) {
                $ok = (Read-CvMenuLine (Get-CvText -Key 'vd.usar.q' -Values @($n)) $to).Trim()
                if ($ok -match '^[Nn]$') { continue }
                $chosen = $match; continue
            }
        }
        Write-Host (Get-CvText -Key 'con.indice.mal') -ForegroundColor Yellow
    }
    Write-Host ''
    return $chosen
}

function Invoke-CvAnamorphicAsk {
    <#
        Pregunta interactiva en PREPARAR al detectar video ANAMORFICO (SAR != 1: el tamaño almacenado
        no es el que se ve). Devuelve el modo elegido ('keep' | 'square' | 'squareheight'), preseleccionando
        el configurado ($Context.Anamorphic): ENTER (o expirar el timeout 'anamorphic') lo acepta. Solo
        se llama al RECODIFICAR (en copy no se puede cambiar el SAR sin recodificar).
    #>
    param([Parameter(Mandatory)]$Context, [int]$Width, [int]$Height, [string]$Sar)
    $dw   = Get-CvDisplayWidth -Width $Width -Sar $Sar
    $cur  = "$($Context.Anamorphic)".ToLower()
    $num = @{
        '1' = 'keep'
        '2' = 'square'
        '3' = 'squareheight'
    }
    $rev = @{
        'keep'         = '1'
        'square'       = '2'
        'squareheight' = '3'
    }
    $lbl = @{
        'keep'         = (Get-CvText -Key 'vd.anam.keep')
        'square'       = (Get-CvText -Key 'vd.anam.w')
        'squareheight' = (Get-CvText -Key 'vd.anam.h')
    }
    $defN = if ($rev.ContainsKey($cur)) { $rev[$cur] } else { '2' }
    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.anam.info' -Values @($Width, $Height, $dw, $Sar)) -Indent 3
    $prompt = (Get-CvText -Key 'vd.anam.q') -f $defN, $lbl[$num[$defN]]
    $ans = (Read-CvLine -Prompt $prompt -TimeoutSec (Get-CvPromptTimeout $Context 'anamorphic') -TimeoutDefault $defN).Trim()
    Write-Host ''
    if (-not $ans) { $ans = $defN }
    if ($num.ContainsKey($ans)) { return $num[$ans] }
    return $cur
}

function Invoke-VideoAsk {
    <#
        Hace las preguntas/detecciones de video y devuelve un objeto:
        @{ Skip; Crop; Resize; Anim }
        $ForceBorder fuerza la deteccion (regla del prefijo '_').
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)]$Prof,
        [Parameter(Mandatory)]$Info,
        [bool]$ForceBorder = $false
    )
    $res = [ordered]@{
        Skip   = $false
        Index  = -1
        Crop   = ''
        Resize = ''
        Anim   = $false
        Manual = $false
    }

    # ---- Seleccion de pista de video ----
    # Se elige SIEMPRE (aunque sea copy) para congelar el indice y usarlo tanto al copiar como
    # al codificar/multiplexar; asi nunca se cuela una caratula ni una pista equivocada.
    $vids = @(Get-VideoStreams -Info $Info)
    if ($vids.Count -eq 0) {
        if ($Context.Debug) { Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.sinpista') }
        $res.Skip = $true
        return [pscustomobject]$res
    }
    $vstream = $vids[0]
    if ($vids.Count -gt 1) {
        # 2+ pistas de video reales: avisar y preguntar cual usar (con reproduccion para confirmar).
        Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.varias' -Values @($vids.Count)) -Indent 3
        $vstream = Select-VideoInteractive -Context $Context -File $Info.format.filename -Info $Info -VideoStreams $vids -DefaultIndex ([int]$vids[0].index)
        $res.Manual = $true   # hubo seleccion manual de pista de video
    }
    $res.Index = [int]$vstream.index
    $vpos      = Get-VideoStreamPos -Info $Info -Index $res.Index

    # Video ANAMORFICO (SAR != 1: el tamaño almacenado no es el que se ve). Se detecta SIEMPRE.
    $vW = [int]$vstream.width; $vH = [int]$vstream.height; $vSar = "$($vstream.sample_aspect_ratio)"
    $isAnam   = ($vW -gt 0 -and (Get-CvDisplayWidth -Width $vW -Sar $vSar) -ne $vW)
    $anamMode = "$($Context.Anamorphic)"

    if ($Prof.VideoEncoder -eq 'copy') {
        # En copy no se recodifica: no se puede cambiar el SAR. Solo avisar del tamaño real.
        if ($isAnam) {
            $w = Get-CvAnamorphicWarning -Width $vW -Height $vH -Sar $vSar -Anamorphic $anamMode
            Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.copy.aviso' -Values @($w)) -Indent 3
        }
        if ($Context.Debug) { Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.copy') }
        $res.Skip = $true
        return [pscustomobject]$res
    }

    # Recodificando: si es anamorfico, preguntar que hacer (default = lo configurado en encode.anamorphic).
    if ($isAnam) {
        $anamMode = Invoke-CvAnamorphicAsk -Context $Context -Width $vW -Height $vH -Sar $vSar
        $res.Manual = $true
    }

    # ---- Deteccion de bordes ----
    # Modo por perfil: $false (nunca) | $true (siempre, interactivo) | 'auto' (pre-escaneo rapido que
    # decide si hay barras: si son claras las aplica solo; si es ambiguo pasa al modo interactivo).
    $dbv        = "$($Prof.DetectBorder)".ToLower()
    $borderOn   = ($dbv -eq 'true')
    $borderAuto = ($dbv -eq 'auto')
    if ($ForceBorder) {
        $borderOn = $true; $borderAuto = $false
        Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.prefijo') -Indent 3
    }
    if ($borderOn -or $borderAuto) {
        # Duracion del video (para repartir los puntos de escaneo entre inicio y final).
        $vdur  = Get-MediaDuration $Info
        # Desde donde se mira en el escaneo completo: depende de si es episodio o pelicula.
        $start = [int](Resolve-CvBorderZone -Context $Context -VideoDuration $vdur).Head
        $dur   = [int]$Context.BorderDur
        $runInteractive = $borderOn

        if ($borderAuto) {
            # AUTO: pre-escaneo rapido (border.autoSamples/autoDuration), sin preguntar. Decide:
            #  - reduccion < border.minCropPct % -> ruido de borde, NO hay barras -> no recorta;
            #  - barras con mayoria fiable (mismo voto que el modo normal) -> aplica el recorte solo;
            #  - ambiguo (sin mayoria) -> pasa al modo interactivo (menu).
            Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.auto.comp') -Indent 3
            $ag = @((Find-CropDetectSamples -Context $Context -File $Info.format.filename -Duration ([int]$Context.BorderAutoDuration) -VideoDuration $vdur -Index $res.Index -Samples ([int]$Context.BorderAutoSamples) -Quick).Groups)
            # La decision es de Resolve-CvCropAutoDecision (fuente unica, la misma que usa la ventana).
            $dec = Resolve-CvCropAutoDecision -Groups $ag -Width ([int]$vstream.width) -Height ([int]$vstream.height) `
                -MinCropPct ([double]$Context.BorderMinCropPct) -MaxCropPct ([int]$Context.BorderAutoMaxCropPct)
            Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.auto.res' -Values @($dec.Reason)) -Indent 3
            switch ("$($dec.Decision)") {
                'crop'  { $res.Crop = "$($dec.Crop)" }
                'none'  { $res.Crop = '' }
                default { $runInteractive = $true }   # ambiguo: lo ve una persona, como siempre
            }
        }

      if ($runInteractive) {
        $res.Manual = $true   # la deteccion de bordes hace preguntas interactivas
        $done  = $false
        # Nº de muestras (puntos de escaneo) ANTES de escanear: por defecto el configurado, editable.
        $samples = Read-IntOrDefault (Get-CvText -Key 'vd.muestras.q') ([int]$Context.BorderSamples) -TimeoutSec (Get-CvPromptTimeout $Context 'border')

        while (-not $done) {
            # Escaneo en varios puntos; agrupa recortes por votos.
            $groups = @((Find-CropDetectSamples -Context $Context -File $Info.format.filename -Start $start -Duration $dur -VideoDuration $vdur -Index $res.Index -Samples $samples).Groups)

            if ($groups.Count -eq 0) {
                Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.sinbordes') -Indent 3
                $a = (Read-CvLine -Prompt (Get-CvText -Key 'vd.reintentar') -TimeoutSec (Get-CvPromptTimeout $Context 'border')).Trim()
                if ($a -match '^[Rr]') {
                    $start   = Read-IntOrDefault (Get-CvText -Key 'vd.inicio.q') $start -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                    $dur     = Read-IntOrDefault (Get-CvText -Key 'vd.dur.q') $dur -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                    $samples = Read-IntOrDefault (Get-CvText -Key 'vd.muestras.q') $samples -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                    continue
                }
                $res.Crop = ''; $done = $true; continue
            }

            # ¿Hay ganador claro por votos? Los grupos vienen ordenados por votos desc. El mas
            # votado se acepta AUTOMATICAMENTE si (a) alcanza el % 'border.autoAcceptPct' de los
            # puntos que detectaron borde Y (b) supera al 2o por al menos 'autoAcceptMinMargin'
            # votos. El % descarta atipicos (escena oscura, creditos con otro encuadre); el margen
            # evita auto-aceptar con evidencia debil cuando hay pocas muestras (2/3=67% pero 1 de
            # margen -> pregunta). Si no se cumplen ambas, se muestra el menu para elegir a mano.
            $tot    = ($groups | Measure-Object -Property Count -Sum).Sum
            $topPct = if ($tot -gt 0) { [int][math]::Round(100 * $groups[0].Count / $tot) } else { 0 }
            $margin = $groups[0].Count - $(if ($groups.Count -ge 2) { $groups[1].Count } else { 0 })
            $autoWin = ($groups.Count -eq 1) -or (($topPct -ge $Context.BorderAutoAcceptPct) -and ($margin -ge $Context.BorderAutoAcceptMargin))

            if ($autoWin) {
                if ($groups.Count -eq 1) {
                    $extra = if ($groups[0].Count -gt 1) { " (coincide en $($groups[0].Count) puntos)" } else { '' }
                    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.crop.det' -Values @($groups[0].Crop, $extra)) -Indent 3
                } else {
                    $disc = (@($groups | Select-Object -Skip 1 | ForEach-Object { "{0} ({1})" -f $_.Crop, $_.Count }) -join ', ')
                    Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.crop.may' -Values @($groups[0].Crop, $groups[0].Count, $tot, $topPct, $margin, $disc)) -Indent 3
                }
            } else {
                $lst = ($groups | ForEach-Object { "{0} ({1})" -f $_.Crop, $_.Count }) -join ' / '
                Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.crop.nomay' -Values @($topPct, $margin, $Context.BorderAutoAcceptPct, $Context.BorderAutoAcceptMargin, $lst)) -Indent 3
            }

            # Seleccion/preview sobre los recortes YA detectados (no re-escanea salvo re-detectar).
            $reScan = $false
            while (-not $done -and -not $reScan) {
                $crop = $null
                if ($autoWin) {
                    # La UNION de lo que vio cada punto (Merge-CvCropBoxes), no el mas votado: con
                    # votos, varios planos oscuros ganaban a la muestra que veia el fotograma entero y
                    # el recorte cortaba imagen (y con la pregunta con tiempo, se aceptaba solo).
                    $crop = $groups[0].Crop
                    if ($groups.Count -gt 1) {
                        $union = Merge-CvCropBoxes -Boxes @($groups | ForEach-Object { "$($_.Crop)" }) `
                            -Width ([int]$vstream.width) -Height ([int]$vstream.height) -MinPct ([double]$Context.BorderMinCropPct)
                        $crop = "$union"   # '' = algun punto ve la imagen entera: no hay barra que quitar
                    }
                } else {
                    # Numero alineado a la derecha (Get-CvMenuNumWidth) para que las etiquetas queden
                    # en columna con indices de 1 y 2+ cifras; 'M'/'R'/'0' se alinean igual.
                    $numW  = Get-CvMenuNumWidth $groups.Count
                    $lines = @()
                    for ($gi = 0; $gi -lt $groups.Count; $gi++) { $lines += (Get-CvText -Key 'vd.op.voto' -Values @((("$($gi + 1)").PadLeft($numW)), $groups[$gi].Crop, $groups[$gi].Count)) }
                    $extra = @(
                        '',
                        (Get-CvText -Key 'vd.op.manual' -Values @(('M'.PadLeft($numW)))),
                        (Get-CvText -Key 'vd.op.rescan' -Values @(('R'.PadLeft($numW)))),
                        (Get-CvText -Key 'vd.op.sincrop' -Values @(('0'.PadLeft($numW))))
                    )
                    Show-Menu -Title (Get-CvText -Key 'vd.crop.tit') -Lines ($lines + $extra) -Indent 3
                    $sel = (Read-Host (Get-CvText -Key 'vd.crop.op')).Trim()
                    if ($sel -match '^0$') { $res.Crop = ''; $done = $true; continue }
                    if ($sel -match '^[Rr]$') {
                        $start   = Read-IntOrDefault (Get-CvText -Key 'vd.inicio.q') $start -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $dur     = Read-IntOrDefault (Get-CvText -Key 'vd.dur.q') $dur -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $samples = Read-IntOrDefault (Get-CvText -Key 'vd.muestras.q') $samples -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $reScan = $true; continue
                    }
                    if ($sel -match '^[Mm]$') { $crop = '__MANUAL__' }
                    else {
                        $gi = 0
                        if ([int]::TryParse($sel, [ref]$gi) -and $gi -ge 1 -and $gi -le $groups.Count) { $crop = $groups[$gi - 1].Crop }
                        else { Write-Host (Get-CvText -Key 'con.opcion.mala2') -ForegroundColor Yellow; continue }
                    }
                }

                # Opcion "M" del menu de varios: pedir valor manual, previsualizar y confirmar.
                if ($crop -eq '__MANUAL__') {
                    $manual = (Read-Host (Get-CvText -Key 'vd.crop.nuevo')).Trim()
                    if ($manual -eq '') { continue }
                    Show-Preview -Context $Context -File $Info.format.filename -Crop $manual -VideoPos $vpos -Duration $vdur
                    $ok = (Read-Host (Get-CvText -Key 'vd.usar.q2' -Values @($manual))).Trim()
                    if ($ok -match '^[Nn]$') { continue }
                    $res.Crop = $manual; $done = $true; continue
                }

                # Preview del candidato (original + recorte) y confirmacion.
                Show-Preview -Context $Context -File $Info.format.filename -VideoPos $vpos -Duration $vdur
                Show-Preview -Context $Context -File $Info.format.filename -Crop $crop -VideoPos $vpos -Duration $vdur
                $volver = if ($autoWin) { (Get-CvText -Key 'vd.volver.det') } else { (Get-CvText -Key 'vd.volver.men') }
                $a = (Read-CvLine -Prompt (Get-CvText -Key 'vd.crop.q' -Values @($volver)) -TimeoutSec (Get-CvPromptTimeout $Context 'border')).Trim()
                if ($a -eq '' -or $a -match '^[SsYy]$') { $res.Crop = $crop; $done = $true }
                elseif ($a -match '^0$') { $res.Crop = ''; $done = $true }
                elseif ($a -match '^[Mm]$') {
                    $manual = (Read-Host (Get-CvText -Key 'vd.crop.nuevo2' -Values @($crop))).Trim()
                    if ($manual -eq '') { $manual = $crop }
                    Show-Preview -Context $Context -File $Info.format.filename -Crop $manual -VideoPos $vpos -Duration $vdur
                    $ok = (Read-Host (Get-CvText -Key 'vd.usar.q2' -Values @($manual))).Trim()
                    if ($ok -match '^[Nn]$') { continue }
                    $res.Crop = $manual; $done = $true
                }
                else {
                    # [N]: si hubo auto-aceptacion, re-escanear (otro tramo); con menu, volver al menu.
                    if ($autoWin) {
                        $start   = Read-IntOrDefault (Get-CvText -Key 'vd.inicio.q') $start -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $dur     = Read-IntOrDefault (Get-CvText -Key 'vd.dur.q') $dur -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $samples = Read-IntOrDefault (Get-CvText -Key 'vd.muestras.q') $samples -TimeoutSec (Get-CvPromptTimeout $Context 'border')
                        $reScan = $true
                    }
                }
            }
        }
        Write-Host ''
      }
    }

    # ---- Resize (se puede combinar con recorte: se aplica crop y luego scale) ----
    # ChangeSize aplica un escalado fijo (valor literal 'W:H'). Con NoUpscale, SOLO reduce: si el origen
    # ya es <= el destino, no se reescala (no se amplia). MaxWidth reduce solo HACIA ABAJO: se decide
    # AQUI comparando el ancho de origen; si es mayor se reescala a ese ancho ('W:-2' = mantiene
    # aspecto y altura par), y si ya es <= no se reescala (Resize vacio). ChangeSize tiene prioridad.
    # Con recorte, el escalado se decide sobre el tamaño RECORTADO (Get-CvCroppedSize): con el de
    # origen, 'square' aplastaba la imagen y maxWidth podia ampliar un recorte mas estrecho.
    $tam = Get-CvCroppedSize -Width ([int]$vstream.width) -Height ([int]$vstream.height) -Crop "$($res.Crop)"
    if ($Prof.ChangeSize) {
        if ([bool]$Prof.NoUpscale) {
            $sw = [int]$tam.Width
            $sh = [int]$tam.Height
            $cs = Get-CvChangeSizeResize -ChangeSize $Prof.ChangeSize -Width $sw -Height $sh
            if ($cs) { $res.Resize = $cs }
            else { Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.noampl' -Values @($sw, $sh, $Prof.ChangeSize)) -Indent 3 }
        } else {
            $res.Resize = $Prof.ChangeSize
        }
    } else {
        # Reescalado por ancho maximo y/o tratamiento anamorfico (Get-CvResize). Se compara contra el
        # ancho MOSTRADO (display = almacenado x SAR): en video anamorfico (SAR != 1) el que importa es
        # el que se ve. Con Anamorphic 'square'/'squareheight' se cuadra a pixeles cuadrados (setsar=1)
        # aunque no haya maxWidth; con 'keep' solo se capa por maxWidth conservando el SAR del origen.
        $mw   = if ($null -ne $Prof.MaxWidth -and [int]$Prof.MaxWidth -gt 0) { [int]$Prof.MaxWidth } else { 0 }
        $sw   = [int]$tam.Width
        $sh   = [int]$tam.Height
        $sar  = "$($vstream.sample_aspect_ratio)"
        $dw   = Get-CvDisplayWidth -Width $sw -Sar $sar
        $anam = $anamMode   # modo elegido en la pregunta anamorfica (o el configurado si no se pregunto)
        $rz   = Get-CvResize -Width $sw -Height $sh -Sar $sar -MaxWidth $mw -Anamorphic $anam
        if ($rz) {
            $res.Resize = $rz
            if ($rz -match 'setsar=1') {
                Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.anam' -Values @($anam, $sar, $dw, $sh, $rz)) -Indent 3
            } elseif ($dw -ne $sw) {
                Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.anam2' -Values @($dw, $sw, $sar, $mw, $rz)) -Indent 3
            } else {
                Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.ancho' -Values @($sw, $mw, $rz)) -Indent 3
            }
        } elseif ($Context.Debug -and $mw -gt 0) {
            Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.no' -Values @($dw, $mw))
        }
    }
    if ($res.Resize -and $Context.Debug) {
        if ($res.Crop -ne '') { Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.crop' -Values @($res.Crop, $res.Resize)) }
        else                  { Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.rs.esc' -Values @($res.Resize)) }
    }

    # ---- Animacion (solo libx264/libx265; -tune animation) ----
    $animEncoders = @(
        'libx264'
        'libx265'
    )
    if ($Prof.VideoEncoder -in $animEncoders) {
        $a = (Read-CvLine -Prompt (Get-CvText -Key 'vd.anim.q') -TimeoutSec (Get-CvPromptTimeout $Context 'animation')).Trim()
        $res.Anim = ($a -match '^[SsYy]')
        $res.Manual = $true   # se pregunto por animacion (intervencion manual)
        Write-Host ''
    }

    return [pscustomobject]$res
}

function Get-VideoArgs {
    <# Construye el array de argumentos ffmpeg de la parte de codec/opciones de video. #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Prof, [bool]$Anim = $false)
    $a = @()
    $enc = $Prof.VideoEncoder
    $qmin = $Prof.Qmin; $qmax = $Prof.Qmax
    $constqp = ($null -ne $qmin -and $null -ne $qmax -and "$qmin" -eq "$qmax")
    # -r solo si encode.forceFps (por defecto). Si no, se conserva el fps de origen (sin -r).
    $fpsArg = if ($Context.ForceFps) { @('-r',"$($Context.Fps)") } else { @() }
    # 2-pass de NVENC (-multipass); solo encoders NVENC. El perfil ('Multipass') tiene prioridad;
    # si el perfil no lo fija ('' ), se usa el global 'encode.multipass' (Context.Multipass).
    $mp = if ("$($Prof.Multipass)" -ne '') { "$($Prof.Multipass)".ToLower() } else { "$($Context.Multipass)" }
    $mpArg = if ($mp -in (Get-CvMultipass2Pass)) { @('-multipass',$mp) } else { @() }

    # Tuning del encoder (preset por familia, rc-lookahead NVENC, refs x26x, tier hevc): fuente unica
    # encode.video.tuning via el Context. Si el Context no lo trae (contextos sinteticos de test), se
    # cae a los defaults de config, para no hardcodear los valores aqui.
    $tune        = (Get-CvConfigDefaultsShared).encode.video.tuning
    $presetNvenc = if ("$($Context.PresetNvenc)")    { "$($Context.PresetNvenc)" }    else { "$($tune.presetNvenc)" }
    $presetX26x  = if ("$($Context.PresetX26x)")     { "$($Context.PresetX26x)" }     else { "$($tune.presetX26x)" }
    $presetSvt   = if ("$($Context.PresetSvtav1)")   { "$($Context.PresetSvtav1)" }   else { "$($tune.presetSvtav1)" }
    $presetAv1N  = if ("$($Context.PresetAv1Nvenc)") { "$($Context.PresetAv1Nvenc)" } else { "$($tune.presetAv1Nvenc)" }
    $rcLook      = if ("$($Context.RcLookahead)" -ne '') { "$($Context.RcLookahead)" } else { "$($tune.rcLookahead)" }
    $refs        = if ("$($Context.Refs)" -ne '')        { "$($Context.Refs)" }        else { "$($tune.refs)" }
    $tier        = if ("$($Context.Tier)")               { "$($Context.Tier)" }        else { "$($tune.tier)" }

    switch ($enc) {
        'hevc_nvenc' {
            $a += @('-c:v','hevc_nvenc','-tier',$tier)
            if ($Prof.VideoProfile -eq 'main10') { $a += @('-pix_fmt','p010le') } else { $a += @('-pix_fmt','yuv420p') }
            $a += @('-preset',$presetNvenc)
            if ($Prof.VideoProfile) { $a += @('-profile:v',$Prof.VideoProfile) }
            if ($Prof.VideoLevel)   { $a += @('-level:v',"$($Prof.VideoLevel)") }
            if ($constqp) { $a += @('-rc','constqp','-qp',"$qmax") }
            else {
                if ($null -ne $qmin) { $a += @('-qmin',"$qmin") }
                if ($null -ne $qmax) { $a += @('-qmax',"$qmax") }
            }
            # NOTA: NVENC no admite -refs (muchas GPUs fallan con "No capable devices found").
            $a += @('-rc-lookahead:v',$rcLook) + $mpArg + $fpsArg + @('-movflags','+faststart')
        }
        'h264_nvenc' {
            $a += @('-c:v','h264_nvenc','-pix_fmt','yuv420p','-preset',$presetNvenc)
            if ($Prof.VideoProfile) { $a += @('-profile:v',$Prof.VideoProfile) }
            if ($Prof.VideoLevel)   { $a += @('-level:v',"$($Prof.VideoLevel)") }
            if ($constqp) { $a += @('-rc','constqp','-qp',"$qmax") }
            else {
                if ($null -ne $qmin) { $a += @('-qmin',"$qmin") }
                if ($null -ne $qmax) { $a += @('-qmax',"$qmax") }
            }
            $a += @('-rc-lookahead:v',$rcLook) + $mpArg + $fpsArg + @('-movflags','+faststart')
        }
        'libx264' {
            # pix_fmt segun profundidad: perfil de 10 bits (high10) -> yuv420p10le; si no, 8 bits. OJO:
            # emitir -profile:v high10 con -pix_fmt yuv420p (8 bits) hace que x264 IGNORE el perfil (sale
            # 8 bits / perfil equivocado); el pix_fmt debe casar con el perfil.
            $px = if ($Prof.VideoProfile -in @('high10','main10')) { 'yuv420p10le' } else { 'yuv420p' }
            $a += @('-c:v','libx264','-pix_fmt',$px)
            if ($null -ne $Prof.Crf) { $a += @('-crf',"$($Prof.Crf)") }
            $a += @('-preset',$presetX26x)
            if ($Prof.VideoProfile) { $a += @('-profile:v',$Prof.VideoProfile) }
            if ($Prof.VideoLevel)   { $a += @('-level:v',"$($Prof.VideoLevel)") }
            if ($Anim) { $a += @('-tune','animation') }
            $a += @('-refs',$refs) + $fpsArg + @('-movflags','+faststart')
        }
        'libx265' {
            # pix_fmt segun profundidad: perfil main10 -> yuv420p10le; si no, 8 bits. Emitir -profile:v
            # main10 con -pix_fmt yuv420p (8 bits) hace que x265 IGNORE el perfil (sale "Main", 8 bits).
            $px = if ($Prof.VideoProfile -in @('main10','high10')) { 'yuv420p10le' } else { 'yuv420p' }
            $a += @('-c:v','libx265','-pix_fmt',$px)
            if ($null -ne $Prof.Crf) { $a += @('-crf',"$($Prof.Crf)") }
            $a += @('-preset',$presetX26x)
            if ($Prof.VideoProfile) { $a += @('-profile:v',$Prof.VideoProfile) }
            if ($Prof.VideoLevel)   { $a += @('-level:v',"$($Prof.VideoLevel)") }
            if ($Anim) { $a += @('-tune','animation') }
            $a += @('-refs',$refs) + $fpsArg + @('-movflags','+faststart')
        }
        'libsvtav1' {
            # SVT-AV1 (CPU). CRF 0-63 (mayor = menos calidad); preset 0-13 (menor = mas lento/mejor).
            # 10 bits = yuv420p10le. No usa -profile:v/-level:v ni -refs.
            $a += @('-c:v','libsvtav1')
            if ($Prof.VideoProfile -eq 'main10') { $a += @('-pix_fmt','yuv420p10le') } else { $a += @('-pix_fmt','yuv420p') }
            if ($null -ne $Prof.Crf) { $a += @('-crf',"$($Prof.Crf)") }
            $a += @('-preset',$presetSvt) + $fpsArg
        }
        'av1_nvenc' {
            # AV1 por NVENC (GPU NVIDIA RTX 40+). Estructura como los demas NVENC: preset pN, constqp o
            # qmin/qmax, lookahead y multipass. 10 bits = p010le. AV1 NVENC no usa -tier/-profile:v/-level:v.
            $a += @('-c:v','av1_nvenc')
            if ($Prof.VideoProfile -eq 'main10') { $a += @('-pix_fmt','p010le') } else { $a += @('-pix_fmt','yuv420p') }
            $a += @('-preset',$presetAv1N)
            if ($constqp) { $a += @('-rc','constqp','-qp',"$qmax") }
            else {
                if ($null -ne $qmin) { $a += @('-qmin',"$qmin") }
                if ($null -ne $qmax) { $a += @('-qmax',"$qmax") }
            }
            $a += @('-rc-lookahead:v',$rcLook) + $mpArg + $fpsArg + @('-movflags','+faststart')
        }
    }
    return ,$a
}

function Get-CvTonemapFormat {
    <#
        Pixel format del tone-mapping HDR->SDR: el MISMO que luego pide el encoder (Get-VideoArgs), para
        que no haya otra conversion entre medias ni se pierdan bits. 10 bits = 'p010le' en NVENC
        (hevc_nvenc/av1_nvenc) y 'yuv420p10le' en CPU (libx265, libx264 high10, libsvtav1); si no,
        'yuv420p'. Antes libx264 high10 salia del tonemap en 8 bits (y se rellenaba a 10: bandas) y
        libx265 en p010le (una conversion de mas).
    #>
    param([string]$VideoProfile, [string]$VideoEncoder)
    $diez = ("$VideoProfile" -in @('main10', 'high10'))
    if (-not $diez) { return 'yuv420p' }
    switch ("$VideoEncoder") {
        'hevc_nvenc' { if ("$VideoProfile" -eq 'main10') { return 'p010le' } }
        'av1_nvenc'  { if ("$VideoProfile" -eq 'main10') { return 'p010le' } }
        'libx265'    { return 'yuv420p10le' }
        'libx264'    { return 'yuv420p10le' }
        'libsvtav1'  { if ("$VideoProfile" -eq 'main10') { return 'yuv420p10le' } }
    }
    return 'yuv420p'
}

function Get-CvVideoCopyRemuxWarning {
    <#
        Aviso (texto o '') cuando COPIAR el vídeo (stream-copy, sin recodificar) de este contenedor a MKV
        es propenso a fallar. Caso conocido: AVI —el vídeo H.264/HEVC en AVI suele traer timestamps que el
        muxer de Matroska rechaza al copiar (ffmpeg aborta con "Error muxing a packet / -22")—. PURA (solo
        mira la extensión). El llamador la usa únicamente cuando el vídeo va en modo copy.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $risky = @('.avi')
    $ext = [System.IO.Path]::GetExtension("$Path").ToLower()
    if ($ext -in $risky) {
        return (Get-CvText -Key 'vd.remux.av' -Values @($ext.TrimStart('.').ToUpper()))
    }
    return ''
}

function Get-CvVideoFilterChain {
    <#
        Cadena de filtros de video (-vf) en ORDEN: crop -> scale -> (tonemap libplacebo + format).
        El tonemap va DESPUES del reescalado. Devuelve un array de filtros (vacio si no hay ninguno);
        el llamador lo une con ','. Funcion PURA (sin logging): los avisos de reescalado/tonemap los
        emite el llamador. -Fmt = pixel format del tonemap (Get-CvTonemapFormat).
    #>
    param([string]$Crop = '', [string]$Resize = '', [bool]$Tonemap = $false, [string]$Fmt = 'yuv420p', [string]$TonemapCurve = 'bt.2390')
    $vf = @()
    if ($Crop)   { $vf += "crop=$Crop" }
    if ($Resize) { $vf += "scale=$Resize" }
    if ($Tonemap) {
        $curve = if ("$TonemapCurve" -ne '') { "$TonemapCurve" } else { 'bt.2390' }
        $vf += ("libplacebo=tonemapping={0}:colorspace=bt709:color_primaries=bt709:color_trc=bt709:range=tv" -f $curve)
        $vf += "format=$Fmt"
    }
    return ,$vf
}

function Get-CvOutputFps {
    <#
        Fps que tendra la SALIDA: el forzado por config ('-r encode.video.fps') si encode.video.forceFps,
        o el del ORIGEN si no (sin '-r' ffmpeg conserva el del fichero). Devuelve [double] (0 = no se
        sabe). Lo usa la linea de progreso para estimar el avance por frames cuando ffmpeg no da
        out_time (ver Resolve-CvProgressSeconds), asi que tiene que ser el fps de SALIDA: 'frame=' del
        '-progress' cuenta frames YA codificados, no los leidos del origen.
    #>
    param([Parameter(Mandatory)]$Context, $Info = $null)
    if ($Context.ForceFps) {
        $f = ConvertTo-InvDouble "$($Context.Fps)"   # config: '23.976' (invariante, nunca coma)
        if ($null -ne $f -and $f -gt 0) { return [double]$f }
    }
    if ($null -ne $Info) { return (Get-CvMediaFps -Info $Info) }
    return 0.0
}

function Get-CvVideoRunArgs {
    <#
        Construye (PURO: sin ejecutar ni tocar disco) el array de argumentos ffmpeg de la codificacion de
        VIDEO a su temporal. crop -> scale -> (tonemap HDR->SDR, si el origen es HDR y tonemapHdr != off) +
        args del encoder (Get-VideoArgs) + mapeo de la pista elegida (0:<Index>, o 0:v:0 si -1). Golden-testeable.
    #>
    param(
        [Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Prof,
        [Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string]$OutTmp,
        [string]$Crop = '', [string]$Resize = '', [bool]$Anim = $false, [int]$Index = -1, [bool]$Hdr = $false
    )
    $tonemap = $Hdr -and ("$($Context.TonemapHdr)".ToLower() -ne 'off')
    $fmt = Get-CvTonemapFormat -VideoProfile $Prof.VideoProfile -VideoEncoder $Prof.VideoEncoder
    $vf  = Get-CvVideoFilterChain -Crop $Crop -Resize $Resize -Tonemap $tonemap -Fmt $fmt -TonemapCurve "$($Context.TonemapCurve)"
    $ffArgs = @('-hide_banner','-y')
    if ($tonemap) { $ffArgs += @('-init_hw_device','vulkan') }   # necesario para el filtro libplacebo
    $ffArgs += @('-threads',"$($Context.Threads)",'-i',$File,'-an','-sn','-map_chapters','-1')
    $ffArgs += @('-metadata','title=', '-metadata:s:v','title=', '-metadata:s:v','language=und')
    if ($vf.Count -gt 0) { $ffArgs += @('-vf', ($vf -join ',')) }
    $ffArgs += (Get-VideoArgs -Context $Context -Prof $Prof -Anim $Anim)
    # Etiquetar la salida como SDR BT.709 (el tonemap ya convirtio el contenido).
    if ($tonemap) { $ffArgs += @('-color_primaries','bt709','-color_trc','bt709','-colorspace','bt709','-color_range','tv') }
    # Mapear explicitamente la PISTA DE VIDEO elegida por su indice absoluto ('0:<Index>'), no el primer
    # stream (0:0) ni '0:v:0' (que incluiria una caratula si va antes). Sin -Index (jobs antiguos) -> '0:v:0'.
    $vmap = if ($Index -ge 0) { "0:$Index" } else { '0:v:0' }
    # Modo pruebas: limitar la salida a los primeros TestLimit segundos (-t como opcion de salida).
    if ($Context.TestLimit -gt 0) { $ffArgs += @('-t',"$($Context.TestLimit)") }
    $ffArgs += @('-map',$vmap,'-f','matroska',$OutTmp)
    return ,$ffArgs
}

function Get-CvVideoStreamBytes {
    <#
        PURO. Cuanto ocupa la PISTA de video de un archivo, sin leer el fichero entero (que en un
        video de varios GB no es una opcion). Se mira, en este orden:

          1. el tag NUMBER_OF_BYTES de la pista (lo escribe mkvmerge, asi que la mayoria de los MKV
             lo traen) - exacto;
          2. su bit_rate por la duracion (MP4, AVI y casi todo lo que no sea MKV lo traen) - bueno;
          3. el tag BPS (MKV sin NUMBER_OF_BYTES) por la duracion;
          4. si no hay nada, el TAMANO DEL ARCHIVO como cota superior: la pista de video nunca ocupa
             mas que el fichero que la contiene, asi que comparar contra el es CONSERVADOR (se dira
             que no compensa solo en los casos flagrantes, nunca de mas).

        Devuelve @{ Bytes; From } con From = tag|bitrate|bps|archivo|'' (para poder contarlo en el log).
    #>
    param(
        $Info,
        [int]$Index = -1,
        [long]$FileBytes = 0
    )
    $nada = @{
        Bytes = 0L
        From  = ''
    }
    if ($null -eq $Info) { return $nada }
    $vs = @(Get-VideoStreams -Info $Info)
    if ($vs.Count -eq 0) { return $nada }
    $v = $vs[0]
    if ($Index -ge 0) {
        $m = @($vs | Where-Object { [int]$_.index -eq $Index })
        if ($m.Count -gt 0) { $v = $m[0] }
    }
    $dur = [double](Get-MediaDuration $Info)
    if ($dur -le 0) { $dur = [double]"$($v.duration)" }
    $tag = ''
    $bps = ''
    if ($v.PSObject.Properties['tags'] -and $null -ne $v.tags) {
        foreach ($p in @($v.tags.PSObject.Properties)) {
            $n = "$($p.Name)".ToUpper()
            if ($n -eq 'NUMBER_OF_BYTES' -or $n -like 'NUMBER_OF_BYTES-*') { if ($tag -eq '') { $tag = "$($p.Value)" } }
            if ($n -eq 'BPS' -or $n -like 'BPS-*')                         { if ($bps -eq '') { $bps = "$($p.Value)" } }
        }
    }
    $n = 0L
    if ($tag -ne '' -and [long]::TryParse($tag, [ref]$n) -and $n -gt 0) {
        return @{
            Bytes = $n
            From  = 'tag'
        }
    }
    $br = 0L
    if ([long]::TryParse("$($v.bit_rate)", [ref]$br) -and $br -gt 0 -and $dur -gt 0) {
        return @{
            Bytes = [long]($br * $dur / 8)
            From  = 'bitrate'
        }
    }
    $br = 0L
    if ($bps -ne '' -and [long]::TryParse($bps, [ref]$br) -and $br -gt 0 -and $dur -gt 0) {
        return @{
            Bytes = [long]($br * $dur / 8)
            From  = 'bps'
        }
    }
    if ($FileBytes -gt 0) {
        return @{
            Bytes = [long]$FileBytes
            From  = 'archivo'
        }
    }
    return $nada
}

function Test-CvResizeNoop {
    <#
        PURO. $true si el escalado pedido deja la imagen DEL MISMO TAMANO (o no hay escalado). Pasa a
        menudo: un perfil con ChangeSize '1920:-2' sobre un video que YA es de 1920 pide un
        'scale=1920:-2' que no escala nada. Sin las medidas del origen (-SrcWidth/-SrcHeight) no se
        puede saber, asi que cualquier escalado cuenta como cambio.

        La comparacion va con el tamano ALMACENADO, que es sobre el que trabaja el filtro scale.
    #>
    param([string]$Resize = '', [int]$SrcWidth = 0, [int]$SrcHeight = 0)
    $r = "$Resize".Trim()
    if ($r -eq '') { return $true }
    if ($SrcWidth -le 0 -or $SrcHeight -le 0) { return $false }
    if ($r -notmatch '^(-?\d+):(-?\d+)$') { return $false }
    $w = [int]$Matches[1]
    $h = [int]$Matches[2]
    if ($w -lt 0 -and $h -lt 0) { return $false }                     # nada fijo: no se sabe
    if ($w -gt 0 -and $w -ne $SrcWidth)  { return $false }
    if ($h -gt 0 -and $h -ne $SrcHeight) { return $false }
    # Con el lado automatico (-1/-2) el calculado sale del otro, que ya es el del origen; solo puede
    # salir distinto si hay que redondearlo a par y el original era impar.
    if ($h -lt 0 -and ($SrcHeight % 2) -ne 0) { return $false }
    if ($w -lt 0 -and ($SrcWidth  % 2) -ne 0) { return $false }
    return $true
}

function Test-CvCropNoop {
    <# PURO. $true si el recorte pedido deja la imagen entera (o no hay recorte). #>
    param([string]$Crop = '', [int]$SrcWidth = 0, [int]$SrcHeight = 0)
    $c = "$Crop".Trim()
    if ($c -eq '') { return $true }
    if ($SrcWidth -le 0 -or $SrcHeight -le 0) { return $false }
    if ($c -notmatch '^(\d+):(\d+):(\d+):(\d+)$') { return $false }
    return ([int]$Matches[1] -eq $SrcWidth -and [int]$Matches[2] -eq $SrcHeight -and [int]$Matches[3] -eq 0 -and [int]$Matches[4] -eq 0)
}

function Get-CvVideoPictureState {
    <#
        PURO. Si la codificacion CAMBIA la imagen o solo la vuelve a comprimir, y que la cambia.
        Mientras no se toque la imagen, la pista ORIGINAL sirve de sustituto si lo recodificado sale
        mas grande; en cuanto cambia (recorte, escalado, tone-mapping HDR o un fps distinto) ya no,
        porque la salida tenia que verse de otra manera.

        Lo que NO cuenta como cambio, y por eso se miran las medidas del origen:
          - un escalado que deja el mismo tamano (ChangeSize 1920:-2 sobre un video de 1920);
          - un recorte que abarca el fotograma entero;
          - forzar un fps que ya es el del origen. OJO: encode.video.forceFps viene PUESTO de serie,
            asi que mirar el flag descartaria casi todos los archivos; lo que cuenta es que el fps de
            SALIDA sea distinto del de ORIGEN (0 en cualquiera de los dos = no se sabe, no cuenta).

        Devuelve @{ Untouched; Reason } (Reason = que la cambia, para poder contarlo en el log).
    #>
    param(
        [string]$Crop = '',
        [string]$Resize = '',
        [bool]$Hdr = $false,
        [string]$TonemapHdr = 'off',
        [double]$SrcFps = 0,
        [double]$OutFps = 0,
        [int]$SrcWidth = 0,
        [int]$SrcHeight = 0,
        # Diferencia de fps que ya no se considera la misma cadencia (23.976 escrito de dos maneras
        # no puede contar como cambio).
        [double]$FpsTolerance = 0.01
    )
    $cambia = @()
    if (-not (Test-CvCropNoop   -Crop $Crop     -SrcWidth $SrcWidth -SrcHeight $SrcHeight)) { $cambia += (Get-CvText -Key 'vd.est.crop' -Values @("$Crop".Trim())) }
    if (-not (Test-CvResizeNoop -Resize $Resize -SrcWidth $SrcWidth -SrcHeight $SrcHeight)) { $cambia += (Get-CvText -Key 'vd.est.esc' -Values @("$Resize".Trim())) }
    if ($Hdr -and ("$TonemapHdr".ToLower() -ne 'off')) { $cambia += (Get-CvText -Key 'vd.est.tm') }
    if ($SrcFps -gt 0 -and $OutFps -gt 0 -and [Math]::Abs($SrcFps - $OutFps) -gt $FpsTolerance) {
        $cambia += (Get-CvText -Key 'vd.est.fps' -Values @((Format-CvNumber ([math]::Round($SrcFps, 3))), (Format-CvNumber ([math]::Round($OutFps, 3)))))
    }
    return @{
        Untouched = ($cambia.Count -eq 0)
        Reason    = ($cambia -join ', ')
    }
}

function Resolve-CvVideoCopySource {
    <#
        PURO. Que hace falta para COPIAR tal cual la pista de video de esta fuente (perfil que copia el
        video, o 'si engorda, quedarse con el original'). Devuelve @{ GenPts; Lossy; Codec }:
          GenPts  la fuente no trae el instante en que se MUESTRA cada fotograma (pts): su formato
                  (format_name de ffprobe) esta en encode.video.copyGenPtsFormats (de serie, AVI).
                  El MKV no admite un paquete sin pts y la copia fallaba entera ("Can't write packet
                  with unknown timestamp"); con -fflags +genpts en esa entrada ffmpeg los rellena.
          Lossy   ...y ademas el codec esta en encode.video.copyLossyCodecs y lleva fotogramas B
                  (has_b_frames > 0): ahi rellenarlos PIERDE fotogramas (medido, H.264 en AVI: 2 de
                  901, el 3o y el ultimo; en Xvid/DivX, ninguno). Se evita copiar donde se pueda.
        $VideoIndex = pista de video del job (-1 = la primera).
    #>
    param([Parameter(Mandatory)]$Context, $Info, [int]$VideoIndex = -1)
    $out = @{
        GenPts   = $false
        Lossy    = $false
        Codec    = ''
        Mkvmerge = $false
    }
    if ($null -eq $Info -or $null -eq $Info.format) { return $out }
    $fmts = @("$($Info.format.format_name)".ToLower().Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    $out.GenPts = (@($fmts | Where-Object { @($Context.CopyGenPtsFormats) -contains $_ }).Count -gt 0)
    $vs = @(@($Info.streams) | Where-Object { $_.codec_type -eq 'video' })
    $v  = @($vs | Where-Object { [int]$_.index -eq $VideoIndex })
    $v  = $(if ($v.Count -gt 0) { $v[0] } elseif ($vs.Count -gt 0) { $vs[0] } else { $null })
    if ($null -ne $v) {
        $out.Codec = "$($v.codec_name)".ToLower()
        $bf = 0
        [void][int]::TryParse("$($v.has_b_frames)", [ref]$bf)
        $out.Lossy = $out.GenPts -and ($bf -gt 0) -and (@($Context.CopyLossyCodecs) -contains $out.Codec)
    }
    # BETA (test.betaMkvmergeAvi): esa copia con perdida se hace pasando antes el video por mkvmerge,
    # que si reconstruye el instante de cada fotograma (exacto). Si mkvmerge.exe esta, lo mira el worker.
    $out.Mkvmerge = $out.Lossy -and [bool]$Context.BetaMkvmergeAvi
    return $out
}

function Get-CvMkvmergeVideoArgs {
    <#
        PURO. mkvmerge que rehace a MKV SOLO la pista de video de $Src (beta test.betaMkvmergeAvi): sin
        audio, subtitulos, capitulos, adjuntos ni etiquetas (todo eso sigue saliendo del original por
        ffmpeg, como siempre). mkvmerge reconstruye bien el instante de cada fotograma de un AVI con
        fotogramas B, que ffmpeg con -fflags +genpts deduce mal (pierde 1-2): medido, 480/480 y 901/901
        fotogramas identicos, primer fotograma en el 0 como el audio, y despues copiable por ffmpeg.
        Golden-testeable.
    #>
    param([Parameter(Mandatory)][string]$Src, [Parameter(Mandatory)][string]$Out)
    $a = @(
        '-q'
        '-o'
        $Out
        '--no-audio'
        '--no-subtitles'
        '--no-chapters'
        '--no-attachments'
        '--no-global-tags'
        '--no-track-tags'
        $Src
    )
    return ,$a
}

function Invoke-CvMkvmergeVideo {
    <#
        BETA (test.betaMkvmergeAvi). Rehace con mkvmerge la pista de video de $File en $OutFile
        (Get-CvMkvmergeVideoArgs). Devuelve $true si queda un fichero valido. mkvmerge acaba con 0
        (bien) o 1 (bien, con avisos); 2 es error. Si falta mkvmerge.exe -es un fichero OPCIONAL de
        mkvtoolnix- lo dice (como reinstalarlo) y devuelve $false: quien llama sigue como sin la beta.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string]$OutFile)
    $exe = "$($Context.MkvMerge)"
    if ($exe -eq '' -or -not (Test-Path -LiteralPath $exe)) {
        Write-CvLog 'VIDEO' (Get-CvText -Key 'vd.mkvmerge.falta')
        return $false
    }
    if (Test-Path -LiteralPath $OutFile) { Remove-Item -Force -LiteralPath $OutFile -ErrorAction SilentlyContinue }
    Start-CvStep $Context 'VIDEO' (Get-CvText -Key 'vd.mkvmerge.paso')
    $r = Invoke-ToolCapture -Exe $exe -Arguments (Get-CvMkvmergeVideoArgs -Src $File -Out $OutFile) -Context $Context
    $ok = ([int]$r.ExitCode -le 1) -and (Test-Path -LiteralPath $OutFile) -and ((Get-Item -LiteralPath $OutFile).Length -gt 0)
    Stop-CvStep $Context 'VIDEO' $ok -FailMsg (Get-CvText -Key 'vd.mkvmerge.mal' -Values @($r.ExitCode))
    if (-not $ok -and (Test-Path -LiteralPath $OutFile)) { Remove-Item -Force -LiteralPath $OutFile -ErrorAction SilentlyContinue }
    return $ok
}

function Get-CvVideoKeepPlan {
    <#
        PURO. Si toca quedarse con la pista de video ORIGINAL en vez de la recien codificada.

        Se compara lo que ha salido con lo que habia: si engorda (o no ahorra lo suficiente, -Ratio)
        y la imagen no se ha tocado (-Untouched), recodificar no ha servido de nada y el original es
        mejor en todo -mas pequeno y sin perdida-. El audio, los subtitulos y los capitulos ya estan
        hechos: solo cambia de donde sale el video al multiplexar.

        -CopyLossy: copiar el video de esta fuente PERDERIA fotogramas (Resolve-CvVideoCopySource.Lossy,
        p. ej. H.264 con fotogramas B en un AVI): entonces nunca se usa el original, aunque engorde.

        Devuelve @{ UseOriginal; Reason }.
    #>
    param(
        [long]$EncodedBytes = 0,
        [long]$OriginalBytes = 0,
        [bool]$Untouched = $true,
        [bool]$Enabled = $false,
        [double]$Ratio = 1.0,
        [bool]$CopyLossy = $false
    )
    if (-not $Enabled) {
        return @{
            UseOriginal = $false
            Reason      = ''
        }
    }
    if (-not $Untouched) {
        return @{
            UseOriginal = $false
            Reason      = (Get-CvText -Key 'vd.keep.imagen')
        }
    }
    if ($CopyLossy) {
        return @{
            UseOriginal = $false
            Reason      = (Get-CvText -Key 'vd.keep.copia')
        }
    }
    if ($EncodedBytes -le 0 -or $OriginalBytes -le 0) {
        return @{
            UseOriginal = $false
            Reason      = (Get-CvText -Key 'vd.keep.nosabe')
        }
    }
    $limite = [double]$OriginalBytes * $(if ($Ratio -gt 0) { [double]$Ratio } else { 1.0 })
    if ([double]$EncodedBytes -le $limite) {
        return @{
            UseOriginal = $false
            Reason      = ''
        }
    }
    return @{
        UseOriginal = $true
        Reason      = (Get-CvText -Key 'vd.keep.no' -Values @((Format-CvSize -Kb ([long]($EncodedBytes / 1024))), (Format-CvSize -Kb ([long]($OriginalBytes / 1024)))))
    }
}

function Invoke-VideoRun {
    <# Codifica el video usando la config del job. Devuelve $true si crea la salida temporal. #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)]$Prof,
        [Parameter(Mandatory)][string]$File,
        [string]$Crop = '', [string]$Resize = '', [bool]$Anim = $false, [int]$Index = -1, [bool]$Hdr = $false,
        # Duracion del video en segundos (para el % y ETA del progreso). 0 = desconocida (sin %/ETA).
        [double]$Duration = 0,
        # Fps de SALIDA (Get-CvOutputFps): red de seguridad del progreso si ffmpeg no da out_time.
        [double]$Fps = 0
    )
    $name = [System.IO.Path]::GetFileNameWithoutExtension($File)
    $outTmp = (Get-CvTempPaths -Context $Context -Name $name).Video
    if (Test-Path -LiteralPath $outTmp) { Remove-Item -Force -LiteralPath $outTmp -ErrorAction SilentlyContinue }

    # Avisos del worker (el comando lo construye Get-CvVideoRunArgs, puro). Tone-mapping HDR->SDR: solo
    # si el origen es HDR y encode.tonemapHdr != 'off' (BT.2020/PQ|HLG -> BT.709 SDR con libplacebo).
    $tonemap = $Hdr -and ("$($Context.TonemapHdr)".ToLower() -ne 'off')
    if ($Resize) {
        $rzTxt = "a $Resize"
        if ($Resize -match '^(\d+):(-?\d+)$') { $rzTxt = if ([int]$Matches[2] -lt 0) { (Get-CvText -Key 'vd.run.ancho') -f $Matches[1] } else { "a {0}x{1}" -f $Matches[1], $Matches[2] } }
        Write-CvInfoStep $Context 'VIDEO' (Get-CvText -Key 'vd.reescalando' -Values @($rzTxt))
    }
    if ($tonemap) { Write-CvInfoStep $Context 'VIDEO' (Get-CvText -Key 'vd.run.tm') }

    $ffArgs = Get-CvVideoRunArgs -Context $Context -Prof $Prof -File $File -OutTmp $outTmp -Crop $Crop -Resize $Resize -Anim $Anim -Index $Index -Hdr $Hdr

    # Progreso inline (% + ETA) si esta activo y sabemos la duracion; si no, ventana aparte + ✓.
    # Total = duracion del video (acotada a TestLimit en modo pruebas). Ambos caminos dejan la linea
    # "abierta" para que Stop-CvStep la cierre con OK/ERROR.
    $global:CvLastToolError = $null   # el modo progreso lo rellena; se vuelca al log si ffmpeg falla
    if ($Context.Progress -and -not $Context.Debug -and $Duration -gt 0) {
        $total = if ($Context.TestLimit -gt 0) { [math]::Min([double]$Duration, [double]$Context.TestLimit) } else { [double]$Duration }
        $code = Invoke-ToolProgress -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context -Label (Get-CvText -Key 'vd.run.proc') -TotalSeconds $total -Fps $Fps -ShowQ
    } else {
        Start-CvStep $Context 'VIDEO' (Get-CvText -Key 'vd.run.proc')
        $code = Invoke-ToolShow -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context
    }
    if ($code -ne 0) {
        Stop-CvStep $Context 'VIDEO' $false -FailMsg (Get-CvText -Key 'vd.run.codigo' -Values @($code))
        Show-CvToolError -Context $Context -Category 'VIDEO' -Name $name -Tool 'ffmpeg-video'
        if (Test-Path -LiteralPath $outTmp) { Remove-Item -Force -LiteralPath $outTmp -ErrorAction SilentlyContinue }
        return $false
    }
    $vOk = ((Test-Path -LiteralPath $outTmp) -and ((Get-Item -LiteralPath $outTmp).Length -gt 0))
    Stop-CvStep $Context 'VIDEO' $vOk -FailMsg (Get-CvText -Key 'vd.run.vacia')
    return $vOk
}

function Get-CvQualityLavfi {
    <#
        Filtro -lavfi para medir la calidad de la SALIDA (input 0) frente al ORIGEN (input 1). Normaliza
        ambos a yuv420p y escala la referencia (origen) al tamaño de la salida (scale2ref), para que
        ssim/libvmaf comparen aunque hubo resize/crop o distinta profundidad de bits (p. ej. main10). La
        alineacion temporal (fps distinto por forceFps) la resuelve el framesync de la propia metrica,
        asi que NO se usa el filtro 'fps' (que ademas dispara una asercion en ffmpeg 7.1 con 2 inputs).
        $Metric: 'vmaf' -> libvmaf; cualquier otro -> ssim.

        La REFERENCIA es la pista de video que se codifico (-VideoIndex, la del job; '[1:v]' seria la
        primera, que puede ser una caratula u otra pista) y con el MISMO recorte que la salida (-Crop,
        'W:H:X:Y' del job): sin el, scale2ref estiraba el original CON sus barras al tamano de la
        salida SIN ellas, y la nota salia mala sin serlo.

        Y con 'shortest=1': la comparacion acaba con el video MAS CORTO. Sin el, si la salida es mas
        corta que el original (modo pruebas, o un recorte de duracion), la metrica repetia su ultimo
        fotograma contra todo lo que quedaba del original: medido, SSIM 0,67 donde era 0,94.
    #>
    param(
        [string]$Metric,
        [string]$Crop = '',
        [int]$VideoIndex = -1
    )
    $m = if ("$Metric".ToLower() -eq 'vmaf') { 'libvmaf' } else { 'ssim' }
    $ref = $(if ($VideoIndex -ge 0) { '[1:{0}]' -f $VideoIndex } else { '[1:v]' })
    $corte = $(if ("$Crop".Trim() -match '^\d+:\d+:\d+:\d+$') { 'crop={0},' -f "$Crop".Trim() } else { '' })
    "[0:v]format=yuv420p[d0];$($ref)$($corte)format=yuv420p[r0];[r0][d0]scale2ref[ref][dist];[dist][ref]$($m)=shortest=1"
}

function Get-CvQualityScore {
    <# Extrae la puntuacion de la salida de ffmpeg del filtro de calidad. ssim -> el valor 'All:'
       (0..1); vmaf -> 'VMAF score:' (0..100). Devuelve [double] (invariante) o $null si no aparece. #>
    param([string]$Metric, [string]$Text)
    $rx = if ("$Metric".ToLower() -eq 'vmaf') { 'VMAF score:\s*([0-9]+(?:\.[0-9]+)?)' } else { '\bAll:\s*([0-9]+(?:\.[0-9]+)?)' }
    $mm = [regex]::Match("$Text", $rx)
    if ($mm.Success) { return [double]::Parse($mm.Groups[1].Value, [System.Globalization.CultureInfo]::InvariantCulture) }
    $null
}

function Measure-CvQuality {
    <#
        Mide la calidad de $Output frente a $Source con $Metric (ssim|vmaf), decodificando ambos en una
        pasada extra de ffmpeg. Muestra PROGRESO EN VIVO (% + ETA + velocidad) via Invoke-ToolProgress:
        como decodifica los dos videos enteros puede tardar, asi el usuario ve que avanza. La salida va
        a NUL (no a stdout) para no chocar con '-progress pipe:1'; la puntuacion la imprime el filtro por
        stderr, que Invoke-ToolProgress deja en $global:CvLastToolError. Devuelve la puntuacion [double]
        o $null si no se puede medir (metrica 'off', sin ffmpeg, ficheros ausentes, ffmpeg falla —p. ej.
        libvmaf no disponible—). FAIL-SOFT: nunca lanza; el llamador decide que hacer con $null.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Output,
        [string]$Metric = 'off',
        # La pista y el recorte del job, para comparar lo mismo con lo mismo (Get-CvQualityLavfi).
        [string]$Crop = '',
        [int]$VideoIndex = -1
    )
    if ("$Metric".ToLower() -in @('', 'off')) { return $null }
    $exe = "$($Context.FFmpeg)"
    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe)) { return $null }
    if (-not (Test-Path -LiteralPath $Output) -or -not (Test-Path -LiteralPath $Source)) { return $null }
    $lavfi = Get-CvQualityLavfi -Metric $Metric -Crop $Crop -VideoIndex $VideoIndex
    # Duracion para el % + ETA: la comparativa acaba con el video mas corto (normalmente la salida).
    $total = 0.0
    try { $total = [double](Get-MediaDuration (Get-MediaInfo -Context $Context -File $Output)) } catch {}
    $code = Invoke-ToolProgress -Exe $exe -Arguments @(
        '-i', $Output
        '-i', $Source
        '-lavfi', $lavfi
        '-an'
        '-f', 'null'
        'NUL'
    ) -Context $Context -Label (Get-CvText -Key 'vd.qc.analiza' -Values @("$Metric".ToUpper())) -TotalSeconds $total
    Write-Host ''   # cerrar la linea viva de progreso antes de que el llamador registre el resultado
    if ($code -ne 0) { return $null }
    Get-CvQualityScore -Metric $Metric -Text "$($global:CvLastToolError)"
}

Export-ModuleMember -Function *
