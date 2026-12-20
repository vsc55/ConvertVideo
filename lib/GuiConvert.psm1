<#
    GuiConvert.psm1 - La logica de la COLA que se puede probar SIN ventana.

    Aqui vive lo que decide QUE se ve y QUE se puede hacer: como queda cada fila (Format-CvQueueRow),
    el resumen, cuando toca releer las carpetas (Test-CvQueueKeepRows, Get-CvQueueTickPlan), cuando
    la lista debe seguir al archivo en curso (Get-CvQueueWorkingRange, Get-CvQueueFollowPlan), que
    botones se encienden con lo que hay seleccionado (Get-CvQueueBulkActions, Get-CvQueueStartState,
    Get-CvQueueStartScope) y que hacer al cerrar con workers vivos (Get-CvQueueCloseActions).

    Son funciones PURAS: entran datos, salen datos. Ninguna toca un control, y por eso la bateria
    test\gui-convert-tests.ps1 las prueba a cientos sin abrir nada. Los DATOS de la cola salen de
    lib\WorkerCore.psm1; la ventana que pinta todo esto es form\GuiConvertWindow.psm1.
#>

function Get-CvQueueColumns {
    <#
        Las columnas de la cola, como DATOS. La de PROGRESO se estira con la ventana (se busca por
        su Key con Get-CvGuiCatalogIndex, no por el numero: anadir una columna delante no puede
        romperlo) y las demas tienen ancho fijo.

        'Bordes' y 'Audio' salen del job (sin ffprobe): de un vistazo se ve a cuales les ha entrado
        el recorte y cuales llevan algo de audio que conviene revisar DESPUES de codificar (una
        sincronia aplicada, varias pistas, una 5.1 mezclada a estereo).

        'Calidad' (1080p, 4K...) es la del original y, si el job la cambia, tambien la de la salida
        ('1080p -> 720p'): ver Format-CvQueueQualityCell.
    #>
    $cols = @(
        @{ Key = 'file';    Text = (Get-CvText -Key 'cola.col.archivo');  Width = 300 }
        @{ Key = 'size';    Text = (Get-CvText -Key 'cola.col.tamano');   Width = 85  }
        @{ Key = 'quality'; Text = (Get-CvText -Key 'cola.col.calidad');  Width = 105 }
        @{ Key = 'state';   Text = (Get-CvText -Key 'cola.col.estado');   Width = 135 }
        @{ Key = 'borders'; Text = (Get-CvText -Key 'cola.col.bordes');   Width = 55  }
        @{ Key = 'audio';   Text = (Get-CvText -Key 'cola.col.audio');    Width = 150 }
        @{ Key = 'worker';  Text = (Get-CvText -Key 'cola.col.worker');   Width = 70  }
        @{ Key = 'prog';    Text = (Get-CvText -Key 'cola.col.progreso'); Width = 300 }
        @{ Key = 'eta';     Text = (Get-CvText -Key 'cola.col.eta');      Width = 80  }
    )
    return ,$cols
}

function Format-CvQueueQualityCell {
    <#
        PURO. La celda 'Calidad': la del original y, SOLO si la salida queda en otra, las dos
        ('1080p -> 720p', con la flecha de cola.calidad.par). Recortar barras no cambia la calidad
        -un 1920x800 sigue siendo 1080p-, asi que lo normal es ver una sola.
    #>
    param([string]$Source = '', [string]$Output = '', [bool]$Enlarges = $false)
    if ("$Source" -eq '') { return '' }
    if ("$Output" -eq '' -or "$Output" -eq "$Source") { return "$Source" }
    $par = (Get-CvText -Key 'cola.calidad.par' -Values @($Source, $Output))
    # Un job viejo que AMPLIA aunque su perfil diga 'solo reducir' (Test-CvJobResizeEnlarges): se
    # marca para que se vea sin buscarlo. Se arregla abriendo el job (el editor lo corrige solo).
    if ($Enlarges) { return (Get-CvText -Key 'cola.calidad.amplia' -Values @($par)) }
    return $par
}

function Format-CvQueueRow {
    <#
        PURO. Las celdas de una fila de la cola, en el orden del catalogo (Get-CvQueueColumns): se
        arman por la Key de cada columna y Get-CvGuiCatalogCells las coloca, asi que reordenar o anadir
        columnas no descuadra la fila (antes era una lista que SUPONIA ese orden). Separado de la ventana para poder probarlo sin abrir nada (y para que la consola
        pudiera pintar lo mismo el dia que haga falta).

        - 'Codificando': paso + barra + % + velocidad, exactamente lo que publica el worker.
        - 'Hecho': tamano de la salida y cuanto ha quedado respecto al original (el dato que de
          verdad se mira al acabar).
    #>
    param($Row, [int]$BarWidth = 12)
    $prog = ''
    $eta  = ''
    if ($Row.State -eq 'working') {
        $p    = [int]$Row.Percent
        $bits = @()
        # El paso viene del mismo texto que la consola pinta tras " - " y suele acabar en puntos
        # suspensivos ('Una sola pasada (video+audio)...'); en una columna quedan de sobra.
        $step = "$($Row.Step)".TrimEnd('.', ' ')
        if ($step) { $bits += $step }
        if ($p -ge 0) {
            # Entre corchetes: a 9pt el tramo VACIO de la barra casi no se ve y sin el borde no se
            # sabe sobre que total avanza. El relleno es el mismo de la consola (Get-CvProgressBar).
            $bar = Get-CvProgressBar -Percent $p -Width $BarWidth
            if ($bar) { $bits += ('[{0}]' -f $bar) }
            $bits += ('{0,3}%' -f $p)
        }
        if ("$($Row.Speed)") { $bits += "$($Row.Speed)" }
        $prog = ($bits -join '  ')
        $eta  = "$($Row.Eta)"
    }
    elseif ($Row.State -eq 'done') {
        $prog = Format-CvSize -Kb $Row.OutSizeKb
        if ($Row.SizeKb -gt 0 -and $Row.OutSizeKb -gt 0) {
            $prog += (Get-CvText -Key 'cola.pct.original' -Values @((100.0 * $Row.OutSizeKb / $Row.SizeKb)))
        }
        # Si la salida lleva el video ORIGINAL (recodificar lo engordaba), se dice: es justo lo que
        # no se ve mirando el tamano. Sin marca no se pinta nada, que es el caso normal -y en una
        # salida anterior a esta opcion no se puede saber-.
        if ("$($Row.VideoGuess)" -eq 'original') { $prog += (Get-CvText -Key 'cola.videooriginal') }
    }
    elseif ($Row.State -eq 'partial') {
        $prog = (Get-CvText -Key 'cola.amedias' -Values @((Format-CvSize -Kb $Row.OutSizeKb)))
    }
    elseif ($Row.State -eq 'stale') {
        $prog = (Get-CvText -Key 'cola.sinworker')
    }
    elseif ($Row.State -eq 'pending') {
        $prog = (Get-CvText -Key 'cola.faltaprep')
    }
    $celdas = @{
        file    = "$($Row.Name)"
        size    = (Format-CvSize -Kb $Row.SizeKb)
        quality = (Format-CvQueueQualityCell -Source "$($Row.Quality)" -Output "$($Row.QualityOut)" -Enlarges ([bool]$Row.Enlarges))
        state   = "$($Row.StateText)"
        # Salen del JOB; sin job (sin preparar, o ya hecho y borrado) no hay nada que decir -y 'sin
        # audio' ahi seria mentira: es que no se sabe-. En los ya CONVERTIDOS, los bordes se deducen
        # comparando proporciones (BorderGuess, ver Get-CvBorderFromSizes), que es lo unico que se
        # puede saber cuando el job ya no esta.
        borders = $(if ([bool]$Row.HasJob) { Format-CvJobBorderCell -Crop "$($Row.Crop)" -Detect ([bool]$Row.Detect) -Short } else { "$($Row.BorderGuess)" })
        audio   = $(if ([bool]$Row.HasJob) { Format-CvJobAudioCell -Tracks @($Row.AudioTracks) -Skip ([bool]$Row.AudioSkip) } else { '' })
        worker  = $(if ([int]$Row.WorkerPid -gt 0) { '#{0}' -f $Row.WorkerPid } else { '' })
        prog    = $prog
        eta     = $eta
    }
    # Asignacion directa: Get-CvGuiCatalogCells hace 'return ,$out', y envolverla en @() la anidaria.
    $fila = Get-CvGuiCatalogCells -Columns (Get-CvQueueColumns) -Cells $celdas
    return @($fila)
}

function Get-CvQueueSummaryParts {
    <#
        PURO. La linea de totales bajo la lista, en TROZOS con su rol de color (Get-CvGuiRoleColor):
        lo que tiene un problema -sin terminar, bloqueo huerfano- en 'error'; lo que falta preparar,
        en 'warn' (los mismos colores que sus etiquetas en la lista); la parada pedida, en 'warn'; lo
        demas, normal. Los separadores van como trozos propios, asi que juntar los textos da EXACTAMENTE
        la linea de siempre (Get-CvQueueSummaryLine).
    #>
    param($Totals, [int]$Workers = 0, [bool]$Stopping = $false)
    $p = @()
    $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.total' -Values @([int]$Totals.Total)); Role = 'fore' }
    if ([int]$Totals.Working -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.working' -Values @($Totals.Working)); Role = 'fore' } }
    if ([int]$Totals.Queued  -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.queued'  -Values @($Totals.Queued));  Role = 'fore' } }
    if ([int]$Totals.Pending -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.pending' -Values @($Totals.Pending)); Role = 'warn' } }
    if ([int]$Totals.Done    -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.done'    -Values @($Totals.Done));    Role = 'fore' } }
    if ([int]$Totals.Partial -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.partial' -Values @($Totals.Partial)); Role = 'error' } }
    if ([int]$Totals.Stale   -gt 0) { $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.stale'   -Values @($Totals.Stale));   Role = 'error' } }
    $p += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.workers' -Values @($Workers)); Role = 'fore' }
    $out = @()
    for ($i = 0; $i -lt $p.Count; $i++) {
        if ($i -gt 0) { $out += [pscustomobject]@{ Text = '  -  '; Role = 'muted' } }
        $out += $p[$i]
    }
    if ($Stopping) { $out += [pscustomobject]@{ Text = (Get-CvText -Key 'cola.res.parada'); Role = 'warn' } }
    return $out
}

function Get-CvQueueSummaryLine {
    <# PURO. Resumen de una linea bajo la lista (lo mismo que el recuento de Get-CvQueueTotals). #>
    param($Totals, [int]$Workers = 0, [bool]$Stopping = $false)
    return ((@(Get-CvQueueSummaryParts -Totals $Totals -Workers $Workers -Stopping $Stopping) | ForEach-Object { "$($_.Text)" }) -join '')
}

function Test-CvQueueKeepRows {
    <#
        PURO. $true si hay que CONSERVAR las filas que ya se ven porque el listado que acaba de
        llegar vacio huele a tropiezo y no a carpeta vacia.

        Pasa de verdad: Get-CvFiles se traga los errores del disco (-ErrorAction SilentlyContinue) y
        devuelve @(), asi que un momento malo -dos ffmpeg machacando el disco, el antivirus, una
        unidad de red- vaciaba la ventana entera. La diferencia entre las dos cosas se ve mirando la
        carpeta: si sigue ahi y con ficheros dentro, el listado mintio.
    #>
    param(
        [int]$Rows       = 0,
        [int]$Items      = 0,
        [bool]$DirExists = $true,
        [int]$RealFiles  = 0
    )
    if ($Rows -gt 0)    { return $false }   # hay filas: no hay nada que conservar
    if ($Items -le 0)   { return $false }   # la lista ya estaba vacia
    if (-not $DirExists) { return $false }  # la carpeta ya no esta: vaciar es lo correcto
    return ($RealFiles -gt 0)               # hay ficheros pero el listado no los vio: tropiezo
}

function Get-CvQueueShortcuts {
    <#
        Los ATAJOS de teclado de la ventana de la cola, como DATOS: la ventana solo los engancha.
        Anadir uno es anadir una fila aqui.

        Cada entrada:
          Key    - la tecla (nombre de System.Windows.Forms.Keys: 'F5', 'Escape', 'D1'...)
          Ctrl   - con Control pulsado
          Label  - como se escribe en la ayuda del boton ('F5', 'Ctrl+A'): NO se traduce, son teclas
          Button - nombre del boton que se pulsa (el mismo que si lo pulsaras con el raton, asi que
                   respeta que este APAGADO: un atajo no puede hacer lo que el boton no deja)
          Action - en vez de un boton, algo propio de la ventana ('marcar-todas', 'tab')
          Tab    - con Action 'tab', a QUE pestana se va ('resumen', 'log', 'opciones')
          Ask    - pide confirmacion antes (ver Escape, abajo)
          List   - solo cuando el foco esta en la LISTA. Para las teclas que significan otra cosa
                   dentro de un campo de texto: Ctrl+A ahi es "selecciona el texto" e Intro, un
                   salto de linea; robarselas seria peor que no tener el atajo.

        ESCAPE lleva Ask a proposito. Es la tecla que se pulsa sin pensar para cerrar lo que sea, y
        aqui pararia la cola: se pregunta antes. Si el boton 'Parar' esta apagado (no hay nada en
        marcha), la tecla no hace nada y no pregunta.
    #>
    $items = @(
        @{ Key = 'F5';     Label = 'F5';     Button = 'cvRefresh' }
        @{ Key = 'F2';     Label = 'F2';     Button = 'cvPrepareGui' }
        @{ Key = 'Return'; Label = 'Intro';  Button = 'cvPrepareGui'; List = $true }
        @{ Key = 'F6';     Label = 'F6';     Button = 'cvPrepareAll' }
        @{ Key = 'F9';     Label = 'F9';     Button = 'cvStart' }
        @{ Key = 'Escape'; Label = 'Esc';    Button = 'cvStop'; Ask = $true }
        @{ Key = 'T'; Ctrl = $true; Label = 'Ctrl+T'; Button = 'cvTheme' }
        @{ Key = 'O'; Ctrl = $true; Label = 'Ctrl+O'; Button = 'cvDirOriginal' }
        @{ Key = 'D'; Ctrl = $true; Label = 'Ctrl+D'; Button = 'cvDirConvertido' }
        @{ Key = 'A';  Ctrl = $true; Label = 'Ctrl+A'; Action = 'marcar-todas'; List = $true }
        @{ Key = 'D1'; Ctrl = $true; Label = 'Ctrl+1'; Action = 'tab'; Tab = 'resumen' }
        @{ Key = 'D2'; Ctrl = $true; Label = 'Ctrl+2'; Action = 'tab'; Tab = 'log' }
        @{ Key = 'D3'; Ctrl = $true; Label = 'Ctrl+3'; Action = 'tab'; Tab = 'opciones' }
    )
    return ,$items
}

function Find-CvQueueShortcut {
    <#
        PURO. El atajo que corresponde a una tecla, o $null. -Key es el nombre de la tecla
        (KeyEventArgs.KeyCode) y -Ctrl si estaba Control pulsado; -InList, si el foco esta en la
        lista (las entradas marcadas List solo valen ahi).

        Con Control pulsado NO valen los atajos sin Ctrl, y al reves: si no, F5 y Ctrl+F5 serian lo
        mismo y Ctrl+D dispararia tambien el atajo de 'D' si algun dia lo hubiera.
    #>
    param(
        [string]$Key = '',
        [bool]$Ctrl = $false,
        [bool]$InList = $false,
        $Items = $null
    )
    # Sin @() sobre la llamada: el catalogo devuelve ',$items' y envolverlo lo deja en UN elemento
    # -el array entero- (ver ref-gotchas.md; van cinco veces).
    $lista = $(if ($null -ne $Items) { @($Items) } else { Get-CvQueueShortcuts })
    foreach ($a in $lista) {
        if ("$($a.Key)" -ne "$Key") { continue }
        if ([bool]$a.Ctrl -ne $Ctrl) { continue }
        if ([bool]$a.List -and -not $InList) { continue }
        return $a
    }
    return $null
}

function Get-CvQueueRealCount {
    <#
        PURO. Cuantos de esos ficheros CONTARIA la cola: la misma regla que el listado (-like sobre
        el nombre contra cada filtro, '*.mkv'), no "cuantos ficheros hay".

        Existe por un caso muy concreto. Cuando el listado de Original\ sale vacio hay que decidir si
        la carpeta esta vacia de verdad o el disco tropezo (Test-CvQueueKeepRows), y para eso se
        vuelve a mirar la carpeta a lo bruto. Contando TODO lo que hubiera dentro, un .srt al lado de
        los videos -o un Thumbs.db- bastaba para creer que el listado mentia: al borrar el ULTIMO
        archivo, su fila se quedaba en la lista para siempre y la cola no se vaciaba nunca.
    #>
    param($Paths = @(), [string[]]$Filters = @('*'))
    $n = 0
    foreach ($p in @($Paths)) {
        $nombre = [System.IO.Path]::GetFileName("$p")
        if ("$nombre" -eq '') { continue }
        foreach ($f in @($Filters)) {
            if ($nombre -like $f) { $n++; break }
        }
    }
    return $n
}

function Get-CvQueueDoneProbeBudget {
    <#
        PURO. Cuantos archivos ya convertidos se pueden analizar en ESTE refresco para deducirles los
        bordes: ninguno mientras haya workers vivos -la sonda son dos ffprobe por archivo (~300 ms
        medidos) y el refresco tiene que seguir siendo barato mientras se codifica-, y lo que diga la
        config cuando la cola esta parada.
    #>
    param([int]$Configured = 0, [int]$LiveWorkers = 0)
    if ($LiveWorkers -gt 0) { return 0 }
    return [Math]::Max(0, $Configured)
}

function Get-CvQueueWorkingRange {
    <#
        PURO. Primera y ultima fila que se estan CODIFICANDO (-1 las dos si ninguna). Con varios
        workers hay varias filas en curso y lo que interesa es el bloque entero, no una sola.
    #>
    param($Rows)
    $first = -1
    $last  = -1
    $k = 0
    $nombres = @()
    foreach ($r in @($Rows)) {
        if ("$($r.State)" -eq 'working') {
            if ($first -lt 0) { $first = $k }
            $last = $k
            $nombres += "$($r.Name)"
        }
        $k++
    }
    return @{
        First = $first
        Last  = $last
        # Clave por NOMBRE, no por posicion: es lo que dice si se esta codificando OTRA cosa (que es
        # cuando hay que moverse). Que la fila cambie de sitio al aparecer un archivo nuevo no lo es.
        Key   = ($nombres -join '|')
    }
}

function Get-CvQueueFollowPlan {
    <#
        PURO. Si la lista tiene que moverse sola para no perder de vista la fila que se esta
        codificando, y si sigue enganchada a ella.

        La regla es la del que mira: la lista PERSIGUE al worker mientras no te hayas ido tu a otra
        parte. Lo uno se distingue de lo otro por el SCROLL: si se ha movido y no ha sido la ventana
        (-Moved), has sido tu, y entonces se sigue solo si has dejado la fila en curso a la vista.
        Volver a tenerla delante vuelve a engancharla.

        La lista se mueve POCO a proposito, solo cuando hay un motivo nuevo:
        - -Changed: se esta codificando OTRO archivo (o el primero). Que la fila se salga de la vista
          por cualquier otro motivo no mueve nada: mover la lista por su cuenta mientras la usas es
          peor que no seguir a nadie.
        - -Busy: la estas tocando ahora mismo (raton apretado, o acabas de marcar filas). Entonces no
          se mueve NADA y tampoco se da por visto el archivo: se vuelve a mirar cuando la sueltes.
          Pasaba de verdad: el resumen de la fila marcada llama a DoEvents, el temporizador entraba
          ahi mismo y la lista daba un salto a mitad de un Ctrl/Mayus+clic -seleccionando lo que no
          era-.

        Los HECHOS los mide la ventana y se pasan ya masticados, que aqui no hay controles: -HasRow
        (hay algo codificandose), -Visible (esa fila se ve ENTERA ahora mismo) y -Moved (el scroll
        esta en otro sitio que en la vuelta anterior). Se mide lo que se ve y no cuantas filas caben
        porque esa cuenta miente justo al abrir, mientras la ventana se esta colocando: dio por
        visible una fila que no lo era y la lista se quedaba sin ir a por ella.
    #>
    param(
        [bool]$HasRow    = $false,
        [bool]$Visible   = $false,
        [bool]$Moved     = $false,
        [bool]$Following = $true,
        [bool]$Changed   = $true,
        [bool]$Busy      = $false,
        [bool]$Enabled   = $true
    )
    if (-not $Enabled) {
        return @{
            Follow = $false
            Scroll = $false
            Hold   = $false
        }
    }
    if ($Busy) {
        return @{
            Follow = $Following
            Scroll = $false
            Hold   = $true      # ni se mueve ni se apunta nada: se decide cuando sueltes
        }
    }
    $follow = $Following
    if ($HasRow -and $Moved) { $follow = $Visible }
    return @{
        Follow = $follow
        Scroll = ($follow -and $HasRow -and (-not $Visible) -and $Changed)
        Hold   = $false
    }
}

function Update-CvQueueBatch {
    <#
        PURO. La TANDA en curso: los archivos que se estan codificando ahora o esperan su turno desde
        que se pulso Iniciar. Es sobre lo que se mide el avance del icono y de la barra de tareas
        (Get-CvQueueProgress): 'cuanto falta de lo que mande a hacer', no de toda la carpeta.

        - Sin workers ni arranque en marcha, la tanda se VACIA: la siguiente empieza de cero.
        - Con workers y sin tanda (los abrio otra consola, o la ventana se abrio a mitad), se toma
          lo que hay en cola y en curso.
        - Un archivo que se pone a codificar y no estaba (un worker de otra consola) se suma.
        Devuelve el array de nombres.
    #>
    param(
        [string[]]$Batch = @(),
        $Rows = @(),
        [int]$Live = 0,
        [bool]$Starting = $false
    )
    if ($Live -le 0 -and -not $Starting) { return @() }
    $tanda = @(@($Batch) | Where-Object { "$_" -ne '' })
    if ($tanda.Count -eq 0) {
        $tanda = @(@($Rows) | Where-Object { "$($_.State)" -eq 'queued' -or "$($_.State)" -eq 'working' } | ForEach-Object { "$($_.Name)" })
    }
    foreach ($r in @($Rows)) {
        if ("$($r.State)" -eq 'working' -and $tanda -notcontains "$($r.Name)") { $tanda += "$($r.Name)" }
    }
    return @($tanda)
}

function Get-CvQueueProgress {
    <#
        PURO. Avance de la TANDA (Update-CvQueueBatch) en %: cada archivo hecho cuenta 100, uno que se
        esta codificando lo que diga su worker y uno que espera, 0. Un nombre de la tanda que ya no
        esta en la lista (lo has movido) no cuenta.

        Devuelve @{ Known; Percent; Done; Total }; Known = $false sin tanda.
    #>
    param(
        $Rows = @(),
        [string[]]$Batch = @()
    )
    $porNombre = @{}
    foreach ($r in @($Rows)) { $porNombre["$($r.Name)"] = $r }
    $total = 0
    $hechos = 0
    $suma = 0.0
    foreach ($n in @($Batch)) {
        $r = $porNombre["$n"]
        if ($null -eq $r) { continue }
        $total++
        if ("$($r.State)" -eq 'done') {
            $hechos++
            $suma += 100.0
        } elseif ("$($r.State)" -eq 'working') {
            $suma += [Math]::Max(0, [Math]::Min(100, [int]$r.Percent))
        }
    }
    if ($total -le 0) {
        return @{
            Known   = $false
            Percent = 0
            Done    = 0
            Total   = 0
        }
    }
    return @{
        Known   = $true
        Percent = [int][Math]::Floor($suma / $total)
        Done    = $hechos
        Total   = $total
    }
}

function Get-CvTrayAnimFrame {
    <#
        PURO. Que pintar en el icono del area de notificacion en el fotograma -Frame:

          - 'progress': el anillo lleno hasta -Percent y su punta parpadeando (un fotograma si, otro
            no), para que se MUEVA aunque el % tarde minutos en cambiar;
          - 'spin': la flecha girada 45 grados mas en cada fotograma (8 = vuelta entera);
          - 'dot': un punto en la esquina, encendido y apagado;
          - 'off' (o cualquier otro): el icono de siempre.

        Key identifica el dibujo: dos fotogramas con la misma Key son el MISMO icono (se cachea por
        ella, ver Get-CvGuiTrayFrameIcon). Devuelve @{ Key; Progress; Spin; Dot; Pulse }.
    #>
    param(
        [string]$Mode = 'progress',
        [int]$Frame = 0,
        [int]$Percent = 0
    )
    $par = (([Math]::Abs($Frame) % 2) -eq 0)
    $res = @{
        Key      = 'static'
        Progress = -1
        Spin     = 0
        Dot      = $false
        Pulse    = $false
    }
    switch ("$Mode".ToLower()) {
        'progress' {
            $p = [Math]::Max(0, [Math]::Min(100, $Percent))
            $res.Progress = $p
            $res.Pulse    = $par
            $res.Key      = ('p|{0}|{1}' -f $p, [int]$par)
        }
        'spin' {
            $res.Spin = ([Math]::Abs($Frame) % 8) * 45
            $res.Key  = ('s|{0}' -f $res.Spin)
        }
        'dot' {
            $res.Dot = $par
            $res.Key = ('d|{0}' -f [int]$par)
        }
    }
    return $res
}

function Test-CvTrayAnimate {
    <#
        PURO. Si el icono del area de notificacion tiene que moverse: solo con la ventana ESCONDIDA
        en el (a la vista ya se ve lo que pasa), con algun worker vivo y con una animacion elegida.
    #>
    param(
        [string]$Mode = 'progress',
        [bool]$Hidden = $false,
        [int]$Live = 0
    )
    if ("$Mode".ToLower() -eq 'off') { return $false }
    if (@(Get-CvTrayAnimModes | ForEach-Object { "$($_.Value)" }) -notcontains "$Mode".ToLower()) { return $false }
    return ($Hidden -and $Live -gt 0)
}

function Get-CvTaskbarProgressPlan {
    <#
        PURO. Que ensena el BOTON de la ventana en la barra de tareas (ITaskbarList3):

          - parando (-Stopping) con workers: 'paused' (amarillo), con el % que lleve;
          - codificando con el avance sabido: 'normal' (verde) con su %;
          - con workers, o arrancando, sin avance que dar: 'indeterminate' (la barra que va y viene);
          - sin nada en marcha: 'none' (el boton normal).

        Devuelve @{ State; Percent }.
    #>
    param(
        [int]$Live = 0,
        [bool]$Starting = $false,
        [bool]$Stopping = $false,
        $Progress = $null
    )
    $sabe = ($null -ne $Progress -and [bool]$Progress.Known)
    $pct = $(if ($sabe) { [Math]::Max(0, [Math]::Min(100, [int]$Progress.Percent)) } else { 0 })
    if ($Live -gt 0 -and $Stopping) {
        return @{
            State   = 'paused'
            Percent = $pct
        }
    }
    if ($Live -gt 0 -and $sabe) {
        return @{
            State   = 'normal'
            Percent = $pct
        }
    }
    if ($Live -gt 0 -or $Starting) {
        return @{
            State   = 'indeterminate'
            Percent = 0
        }
    }
    return @{
        State   = 'none'
        Percent = 0
    }
}

function Get-CvQueueInstanceNames {
    <#
        PURO. Nombres del mutex y del evento con los que la cola se asegura de ser UNA por
        instalacion (gui.singleInstance). Salen de la carpeta del PROGRAMA (-Root), normalizada y en
        minusculas: dos copias del programa en carpetas distintas son dos colas distintas, y la misma
        carpeta escrita de otra forma ('D:\X\' / 'd:\x') es la misma.

        'Local\' = por sesion de Windows: otro usuario conectado tiene la suya.
    #>
    param([Parameter(Mandatory)][string]$Root)
    $r = "$Root".Trim().TrimEnd('\', '/')
    try { $r = [System.IO.Path]::GetFullPath($r).TrimEnd('\', '/') } catch { }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($r.ToLowerInvariant())
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try { $h = (-join ($sha.ComputeHash($bytes)[0..7] | ForEach-Object { $_.ToString('x2') })) } finally { $sha.Dispose() }
    return @{
        Mutex = ('Local\ConvertVideo.Cola.{0}' -f $h)
        Event = ('Local\ConvertVideo.Cola.{0}.Mostrar' -f $h)
    }
}

function Request-CvQueueInstance {
    <#
        Se queda con la cola de esta instalacion, o le pide a la que ya esta abierta que salga.

        - Primera: crea el MUTEX (lo tiene mientras viva) y el EVENTO por el que le avisaran.
          Devuelve @{ First = $true; Mutex; Event }: quien llama tiene que pasarle el Event a la
          ventana (que lo mira cada gui.singleInstancePollMs) y soltar las dos cosas al acabar
          (Exit-CvQueueInstance).
        - Ya hay otra: le da permiso para ponerse delante (AllowSetForegroundWindow: Windows no deja
          que un proceso en segundo plano se adelante, y el que tiene el primer plano es ESTE, que
          acaba de lanzar quien sea), le levanta el evento y devuelve @{ First = $false }.

        Un proceso muerto suelta su mutex solo, asi que una cola que se cerro mal no bloquea la
        siguiente. Fail-soft: si algo de esto falla, se abre la ventana como siempre (First = $true).
    #>
    param([Parameter(Mandatory)][string]$Root)
    $n = Get-CvQueueInstanceNames -Root $Root
    $nuevo = $false
    $m = $null
    try {
        $m = New-Object System.Threading.Mutex($true, $n.Mutex, [ref]$nuevo)
    } catch {
        return @{
            First = $true
            Mutex = $null
            Event = $null
        }
    }
    $ev = $null
    $creado = $false
    try { $ev = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $n.Event, [ref]$creado) } catch { $ev = $null }
    if ($nuevo) {
        return @{
            First = $true
            Mutex = $m
            Event = $ev
        }
    }
    # Se declara aqui y no en Gui.psm1: este camino corre ANTES de cargar Gui (que es lo lento), para
    # que un segundo arranque se vaya en cuanto sabe que sobra.
    try {
        if (-not ('CvQueue.Foreground' -as [type])) {
            Add-Type -Namespace CvQueue -Name Foreground -MemberDefinition '[DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);' -ErrorAction Stop
        }
        [void][CvQueue.Foreground]::AllowSetForegroundWindow(-1)
    } catch { }
    try { if ($null -ne $ev) { [void]$ev.Set() } } catch { }
    try { if ($null -ne $ev) { $ev.Dispose() } } catch { }
    try { $m.Dispose() } catch { }
    return @{
        First = $false
        Mutex = $null
        Event = $null
    }
}

function Exit-CvQueueInstance {
    <# Suelta lo que cogio Request-CvQueueInstance. Nunca lanza: se llama al cerrar. #>
    param($Instance)
    if ($null -eq $Instance) { return }
    try { if ($null -ne $Instance.Mutex) { $Instance.Mutex.ReleaseMutex() } } catch { }
    try { if ($null -ne $Instance.Mutex) { $Instance.Mutex.Dispose() } } catch { }
    try { if ($null -ne $Instance.Event) { $Instance.Event.Dispose() } } catch { }
}

function Get-CvQueueTickPlan {
    <#
        PURO. Si el temporizador tiene que estar en marcha y a que ritmo.

        - Con workers vivos: el ritmo del progreso (-RefreshMs).
        - ARRANCANDO: se acaba de pulsar Iniciar y ningun worker ha publicado su estado todavia. En
          ese hueco no hay nadie vivo pero SI hay algo que esperar; sin esto el temporizador se
          paraba justo despues de arrancar y la fila no pasaba a 'Codificando' hasta que se pulsaba
          Actualizar a mano.
        - SONDEANDO: quedan archivos a los que mirarles la calidad o los bordes (-Probing) y no han
          cabido en el refresco anterior. Sin esto, con gui.queueIdleRefreshMs = 0 el temporizador
          estaba parado y la columna se quedaba a medias hasta pulsar Actualizar.
        - Sin nada de lo anterior: lo que diga -IdleMs, y con 0 se PARA (la lista se actualiza a
          peticion, ver Get-CvWorkerSignature).
    #>
    param(
        [int]$Live      = 0,
        [bool]$Starting = $false,
        [int]$RefreshMs = 1000,
        [int]$IdleMs    = 0,
        [bool]$Probing  = $false
    )
    if ($Live -gt 0 -or $Starting -or $Probing) {
        return @{
            Enabled  = $true
            Interval = $RefreshMs
        }
    }
    if ($IdleMs -le 0) {
        return @{
            Enabled  = $false
            Interval = $RefreshMs
        }
    }
    return @{
        Enabled  = $true
        Interval = $IdleMs
    }
}

function Get-CvQueueProgressWidth {
    <#
        PURO. Ancho de la columna de PROGRESO: se queda con todo el espacio que sobra a la derecha
        (es la columna que mas informacion lleva -paso, barra, %, velocidad- y la que peor sienta
        recortar). -ClientWidth es el ancho UTIL de la lista (sin la barra de scroll) y -OtherWidths
        la suma de las demas columnas. Nunca baja de -Min: con la ventana muy estrecha es preferible
        que aparezca scroll horizontal a que la barra de progreso quede en dos caracteres.
    #>
    param([int]$ClientWidth, [int]$OtherWidths, [int]$Min = 220)
    return (Get-CvGuiFillColumnWidth -ClientWidth $ClientWidth -OtherWidths $OtherWidths -Min $Min)
}

function Test-CvQueueRowEditable {
    <#
        PURO. Si el job de esa fila se puede abrir en el editor: sin preparar (se crea), en cola o sin
        worker (se retoca). No lo que se esta codificando, ni lo hecho, ni lo que quedo a medias. Fuente
        unica: el boton/menu Editar, el doble clic y 'Guardar y siguiente' (Get-CvQueueNextEditable).
    #>
    param($Row)
    return ($null -ne $Row -and "$($Row.State)" -in @('pending', 'queued', 'stale'))
}

function Get-CvQueueNextEditable {
    <#
        PURO. 'Guardar y siguiente' del editor del job: la primera fila POR DEBAJO de $After, en el orden
        en que se ven en la cola, que se pueda editar (Test-CvQueueRowEditable); se saltan las que se
        estan codificando, las hechas y las que quedaron a medias. $null si no hay ninguna (o si $After
        ya no esta en la lista): entonces el boton sale apagado. No vuelve a empezar por arriba.
    #>
    param($Rows = @(), [string]$After = '')
    $lista = @($Rows)
    $desde = -1
    for ($i = 0; $i -lt $lista.Count; $i++) {
        if ("$($lista[$i].Name)" -eq $After) { $desde = $i; break }
    }
    if ($desde -lt 0) { return $null }
    for ($i = $desde + 1; $i -lt $lista.Count; $i++) {
        if (Test-CvQueueRowEditable -Row $lista[$i]) { return $lista[$i] }
    }
    return $null
}

function Get-CvQueueBulkActions {
    <#
        PURO. Que acciones EN BLOQUE aplican a las filas seleccionadas, a cuantas, y con que etiqueta.
        Separado de la ventana para poder probarlo sin abrirla (y sin sacar el dialogo de confirmar).

        - Liberar bloqueo: las que tengan un bloqueo CADUCADO (su worker ya no existe).
        - Quitar de la cola: las que TENGAN job y no las este codificando nadie. Quitarle el job a un
          archivo en curso no lo parara -el worker ya lo leyo- y solo dejaria la cola inconsistente.
        - Cortar: las que se esten codificando AHORA (se mata SU worker, no todos).
        - Editar en bloque: las que TENGAN job y nadie este codificando, y solo a partir de DOS (con
          una sola, lo suyo es el editor de siempre, que ensena el archivo entero).
    #>
    param($Rows)
    $sel   = @($Rows)
    # Codificar SOLO los elegidos: los que estan en cola (lo demas no se puede lanzar).
    $start = @($sel | Where-Object { $_.State -eq 'queued' })
    # Cortar la codificacion de UNO: las que tienen un worker trabajandolas ahora mismo.
    $kill  = @($sel | Where-Object { $_.State -eq 'working' -and [int]$_.WorkerPid -gt 0 })
    $free  = @($sel | Where-Object { $_.Stale })
    $drop  = @($sel | Where-Object { $_.HasJob -and $_.State -in @('queued', 'stale', 'partial') })
    # Salidas A MEDIAS: las de los cancelados. Mientras esten, el worker salta el archivo.
    $purge = @($sel | Where-Object { $_.State -eq 'partial' })
    # Editar VARIOS jobs a la vez: los mismos que se pueden quitar de la cola (tienen job y nadie los
    # esta codificando). Con uno solo no es una accion en bloque: se queda vacia.
    $edit  = @($(if ($drop.Count -gt 1) { $drop } else { @() }))
    [pscustomobject]@{
        Start     = @($start)
        Kill      = @($kill)
        Free      = @($free)
        Drop      = @($drop)
        Purge     = @($purge)
        Edit      = @($edit)
        StartText = $(if ($start.Count -gt 1) { Get-CvText -Key 'cola.acc.start.n' -Values @($start.Count) } else { Get-CvText -Key 'cola.acc.start.1' })
        KillText  = $(if ($kill.Count  -gt 1) { Get-CvText -Key 'cola.acc.kill.n'  -Values @($kill.Count)  } else { Get-CvText -Key 'cola.acc.kill.1'  })
        FreeText  = $(if ($free.Count  -gt 1) { Get-CvText -Key 'cola.acc.free.n'  -Values @($free.Count)  } else { Get-CvText -Key 'cola.acc.free.1'  })
        DropText  = $(if ($drop.Count  -gt 1) { Get-CvText -Key 'cola.acc.drop.n'  -Values @($drop.Count)  } else { Get-CvText -Key 'cola.acc.drop.1'  })
        PurgeText = $(if ($purge.Count -gt 1) { Get-CvText -Key 'cola.acc.purge.n' -Values @($purge.Count) } else { Get-CvText -Key 'cola.acc.purge.1' })
        EditText  = $(if ($edit.Count  -gt 1) { Get-CvText -Key 'cola.acc.edit.n'  -Values @($edit.Count)  } else { Get-CvText -Key 'cola.acc.edit.1'  })
    }
}

function Get-CvQueueStartCount {
    <#
        PURO. Cuantos workers NUEVOS abre 'Iniciar': los que falten hasta el maximo (el numero de la
        ventana), y nunca mas que archivos haya por codificar -ventanas de sobra solo se abren para
        cerrarse-. Puede ser 0: con el maximo ya en marcha, 'Iniciar' no abre nada.
        Fuente UNICA: la usan el estado del boton y el propio arranque.
    #>
    param(
        [int]$Max     = 1,
        [int]$Live    = 0,
        [int]$Pending = 0
    )
    $faltan = [Math]::Max(0, $Max - $Live)
    return [int][Math]::Max(0, [Math]::Min($faltan, $Pending))
}

function Get-CvQueueStartState {
    <#
        PURO. Si 'Iniciar' se puede pulsar, que hara, y por que no cuando no.

        'Iniciar' COMPLETA hasta el maximo de workers (Get-CvQueueStartCount): nunca abre un grupo
        entero encima de los que ya hay. Antes si lo hacia, y por eso se apagaba en cuanto hubiera
        uno vivo -era facil doblar los procesos sin querer-; con el tope, ese peligro no existe y el
        boton se puede dejar encendido:
          - con una PARADA pedida, la anula: los workers en marcha siguen con la cola en vez de salir
            al acabar su archivo, y se abren los que falten hasta el maximo (pueden ser ninguno);
          - con workers en marcha y menos que el maximo, abre los que falten;
          - con el maximo ya en marcha (y sin parada), no hay nada que hacer: se apaga.

        Devuelve @{ Enabled; Tip; Open } (Open = cuantos abriria).
    #>
    param(
        [int]$Queued   = 0,
        [int]$Live     = 0,
        [bool]$Stopping = $false,
        # Se acaba de pulsar y los workers nuevos aun no han publicado su estado: hasta que aparecen,
        # -Live no los cuenta y el boton volveria a encenderse justo cuando es mas facil volver a
        # pulsarlo. Ya no depende de que no haya ninguno vivo: completando, si los hay.
        [bool]$JustStarted = $false,
        # El maximo de workers (el numero de la ventana).
        [int]$Max = 1
    )
    if ($JustStarted) {
        return @{ Enabled = $false; Tip = (Get-CvText -Key 'cola.ini.arrancando'); Open = 0 }
    }
    if ($Queued -le 0) {
        return @{ Enabled = $false; Tip = (Get-CvText -Key 'cola.ini.vacia'); Open = 0 }
    }
    $abre = Get-CvQueueStartCount -Max $Max -Live $Live -Pending $Queued
    if ($Stopping) {
        if ($abre -gt 0) {
            return @{ Enabled = $true; Tip = (Get-CvText -Key 'cola.ini.reanudar.mas' -Values @($Live, $abre, $Max)); Open = $abre }
        }
        return @{ Enabled = $true; Tip = (Get-CvText -Key 'cola.ini.reanudar' -Values @($Live, $Max)); Open = 0 }
    }
    if ($Live -le 0) {
        return @{ Enabled = $true; Tip = (Get-CvText -Key 'cola.ini.ok'); Open = $abre }
    }
    if ($abre -le 0) {
        return @{ Enabled = $false; Tip = (Get-CvText -Key 'cola.ini.yahay' -Values @($Live, $Max)); Open = 0 }
    }
    return @{ Enabled = $true; Tip = (Get-CvText -Key 'cola.ini.completa' -Values @($abre, $Max)); Open = $abre }
}

function Get-CvQueueStartScope {
    <#
        PURO. Que hace 'Iniciar' cuando hay filas EN COLA seleccionadas. Es una trampa facil de
        pisar: se marca una fila para leer su resumen y, sin querer, el boton pasa a codificar SOLO
        esa -paso de verdad: un worker, empezando por el archivo 15 de la lista, y desde fuera
        parecia que el reparto estaba roto-. Asi que cuando lo elegido es solo una PARTE de la cola
        se pregunta antes, en vez de decidir por el usuario.

        Devuelve @{ Ask; Message; Options } (Options con Value 'sel'|'all'|'cancel').
    #>
    param(
        [int]$Selected = 0,
        [int]$Total    = 0
    )
    if ($Selected -le 0 -or $Selected -ge $Total) {
        return @{ Ask = $false; Message = ''; Options = @() }
    }
    return @{
        Ask     = $true
        Message = (Get-CvText -Key 'cola.scope.msg' -Values @($Selected, $Total))
        Options = @(
            @{
                Value = 'sel'
                Text  = (Get-CvText -Key 'cola.scope.sel' -Values @($Selected))
                Hint  = (Get-CvText -Key 'cola.scope.sel.h')
            }
            @{
                Value = 'all'
                Text  = (Get-CvText -Key 'cola.scope.all')
                Hint  = (Get-CvText -Key 'cola.scope.all.h' -Values @($Total))
            }
            @{
                Value = 'cancel'
                Text  = (Get-CvText -Key 'cola.scope.no')
                Hint  = (Get-CvText -Key 'cola.scope.no.h')
            }
        )
    }
}

function Get-CvQueueCloseActions {
    <#
        PURO. Las salidas del aviso de CERRAR con workers codificando, en orden de izquierda a
        derecha. Catalogo (@{ Value; Text; Hint }) como los del resto del proyecto: la ventana solo
        lo pinta. 'cancel' (y cerrar el aviso con la X) significa NO cerrar, que es lo seguro.
    #>
    @(
        @{
            Value = 'background'
            Text  = (Get-CvText -Key 'cola.cerrar.bg')
            Hint  = (Get-CvText -Key 'cola.cerrar.bg.h')
        }
        @{
            Value = 'stop'
            Text  = (Get-CvText -Key 'cola.cerrar.stop')
            Hint  = (Get-CvText -Key 'cola.cerrar.stop.h')
        }
        @{
            Value = 'kill'
            Text  = (Get-CvText -Key 'cola.cerrar.kill')
            Hint  = (Get-CvText -Key 'cola.cerrar.kill.h')
        }
        @{
            Value = 'cancel'
            Text  = (Get-CvText -Key 'cola.cerrar.no')
            Hint  = (Get-CvText -Key 'cola.cerrar.no.h')
        }
    )
}

function Get-CvQueueCloseMessage {
    <# PURO. El texto del aviso de cierre: lo primero, que cerrar NO para nada. #>
    param([int]$Workers = 0)
    $q = if ($Workers -eq 1) { Get-CvText -Key 'cola.cerrar.1' } else { Get-CvText -Key 'cola.cerrar.n' -Values @($Workers) }
    return (Get-CvText -Key 'cola.cerrar.msg' -Values @($q))
}

function Get-CvConvertLogChoices {
    <#
        Logs que puede ensenar la ventana: los transcripts de Convert (logs\Convert_*.log), el mas
        reciente primero, marcando los que son de un worker VIVO. Reutiliza Get-CvSetupLogFiles
        (SetupCore) para no tener dos formas de listar logs.
    #>
    param([Parameter(Mandatory)]$Context, $Workers = @())
    $live = @{}
    foreach ($w in @($Workers)) { if ($w.Alive -and "$($w.Log)") { $live["$($w.Log)".ToLower()] = [int]$w.Pid } }
    $out = @()
    foreach ($l in @(Get-CvSetupLogFiles -Context $Context)) {
        if ($l.Name -notlike 'Convert_*') { continue }
        $wpid = 0
        if ($live.ContainsKey($l.Path.ToLower())) { $wpid = [int]$live[$l.Path.ToLower()] }
        $out += [pscustomobject]@{
            Name      = $l.Name
            Path      = $l.Path
            Date      = $l.Date
            SizeKb    = $l.SizeKb
            WorkerPid = $wpid
            Text      = (Get-CvText -Key 'cola.log.fila' -Values @($l.Date, $l.SizeKb, $l.Name, $(if ($wpid) { (Get-CvText -Key 'cola.log.encurso') } else { '' })))
        }
    }
    return @($out)
}

function Get-CvPrepareColumns {
    <#
        Las columnas de PREPARAR PENDIENTES, como DATOS (igual que Get-CvQueueColumns): la ventana las
        monta con Add-CvGuiListColumns y escribe cada celda por su Key (Set-CvGuiListCell), nunca por
        su numero. 'Bordes': en que archivos ha entrado el recorte y con que tamano quedan, sin abrir
        nada. 'Detalle' es la que se estira con la ventana (la ventana la busca por su Key).
    #>
    $cols = @(
        @{ Key = 'file';    Text = (Get-CvText -Key 'prep.col.archivo'); Width = 360 }
        @{ Key = 'state';   Text = (Get-CvText -Key 'prep.col.estado');  Width = 130 }
        @{ Key = 'borders'; Text = (Get-CvText -Key 'prep.col.bordes');  Width = 150 }
        @{ Key = 'detail';  Text = (Get-CvText -Key 'prep.col.detalle'); Width = 300 }
    )
    return ,$cols
}

function Get-CvPrepareEndState {
    <#
        PURO. Como queda la ventana de PREPARAR PENDIENTES cuando el recorrido TERMINA: el resumen
        que se escribe abajo, con que rol de color se pinta y si la ventana se cierra sola.

        Que se cierre sola es la casilla 'Cerrar al terminar' (gui.prepareAutoClose), y solo vale
        cuando TODO ha sido automatico y bien: cada archivo preparado sin preguntar nada. Si alguno
        se ha REVISADO a mano, se ha OMITIDO, ha FALLADO o se ha CANCELADO el recorrido, la ventana se
        queda: es lo que hay que mirar, y ese resumen es el unico sitio donde se cuenta. Y lo DICE:
        con la casilla marcada, -Reason explica por que no se cierra (va detras del resumen, en
        naranja); sin la casilla no hace falta explicar nada.

        Devuelve @{ Text; Role; Close; Reason }.
    #>
    param(
        [int]$Done = 0,
        [int]$Manual = 0,
        [int]$Skipped = 0,
        [int]$Failed = 0,
        [switch]$Cancelled,
        [switch]$AutoClose
    )
    $bien = ((-not $Cancelled) -and ($Failed -le 0))
    $todoAuto = ($bien -and $Manual -le 0 -and $Skipped -le 0)
    # Por que NO se cierra sola, con la casilla marcada (cada motivo, con su cuenta).
    $motivos = @()
    if ($AutoClose -and -not $todoAuto) {
        if ($Manual -gt 0)  { $motivos += (Get-CvText -Key 'prep.motivo.revision' -Values @($Manual)) }
        if ($Skipped -gt 0) { $motivos += (Get-CvText -Key 'prep.motivo.omitido' -Values @($Skipped)) }
        if ($Failed -gt 0)  { $motivos += (Get-CvText -Key 'prep.motivo.error' -Values @($Failed)) }
        if ($Cancelled)     { $motivos += (Get-CvText -Key 'prep.motivo.cancelado') }
    }
    return [pscustomobject]@{
        Text   = (Get-CvText -Key 'prep.hecho' -Values @(
                    $Done, $Manual, $Skipped, $Failed,
                    $(if ($Cancelled) { (Get-CvText -Key 'prep.cancelado') } else { '' })))
        Role   = $(if ($bien -and $motivos.Count -eq 0) { 'ok' } else { 'warn' })
        Close  = [bool]($AutoClose -and $todoAuto)
        Reason = $(if ($motivos.Count -gt 0) { (Get-CvText -Key 'prep.noautocierre' -Values @(($motivos -join ', '))) } else { '' })
    }
}

Export-ModuleMember -Function *
