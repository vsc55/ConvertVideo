<#
    form\GuiJobWindow.psm1 - VENTANA del editor de UN job: verlo, retocarlo o crearlo.

    Ensena lo que se va a congelar en Proceso\<nombre>.job.json: pista de video, recorte de bordes,
    escalado, pistas de audio con su idioma y su retardo, subtitulos y perfil. Lo que se elegiria
    solo sale de lib\JobCore.psm1, y el job se escribe por el mismo sitio que en consola
    (ConvertTo-CvJobRecord + Write-CvJob), asi que sale identico.

    ANALIZAR UN ARCHIVO ES LENTO y eso se nota: contar los cues de un subtitulo sin el tag
    NUMBER_OF_FRAMES DEMULTIPLEXA el fichero entero (por pista), y la deteccion de bordes son varios
    ffmpeg. Por eso la ventana se abre SIEMPRE primero, con una barra en marcha y el paso en curso
    escrito, y el analisis va despues (con DoEvents entre fases para que responda). Nunca al reves:
    abrir despues de analizar es lo que parecia que el programa se habia colgado.
#>

function Show-CvJobWindow {
    <#
        Editor del job de UN archivo. -Name es el nombre base (el mismo que identifica su job y su
        salida). Si ya tiene .job.json se carga para editarlo; si no, se PREGUNTA el perfil (igual que
        hace la consola antes de preparar) y se parte del borrador automatico con ese perfil. Con
        -Draft/-Info (los que trae Get-CvJobAutoPlan) NO se pregunta ni se analiza nada -el recorrido
        de Show-CvPrepareWindow ya pregunto el perfil una vez para todo el lote-, y -Reasons son los
        motivos por los que se para a preguntar, que se ensenan arriba. -Notes son las notas de ese
        mismo analisis (Get-CvJobAutoPlan.Notes: p. ej. 'el audio empieza 14,9 s tarde'), que se
        cuentan abajo como las que saca el editor cuando analiza el solo.

        -ShowNext (al abrirlo desde la cola): boton 'Guardar y siguiente' (y Ctrl+Intro), que guarda igual
        que 'Guardar job' y deja $Result.Next = $true para que quien lo abrio abra el SIGUIENTE archivo.
        -NextName es ese siguiente (lo dice su ayuda emergente); vacio = es el ultimo y el boton sale
        apagado. En 'Preparar pendientes' no se pasa: alli el siguiente ya se abre solo.

        La ventana se abre ANTES de analizar y va diciendo por donde va (ver la cabecera del modulo).

        Devuelve $true si se guardo el job.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$File,
        $Draft = $null,
        $Info = $null,
        $Reasons = @(),
        # Se abre para CONFIRMAR UN RECORTE (Get-CvJobAutoPlan.CropAsk): se ensena antes, como la consola.
        [bool]$CropAsk = $false,
        # ...y el % de los puntos que lo ven (Get-CvJobAutoPlan.CropPct): unanime = el foco a Guardar.
        [int]$CropPct = 0,
        # Notas del analisis de Preparar (Get-CvJobAutoPlan.Notes). Sin pasarlas se perdian: el editor
        # solo contaba las que media el mismo, y con -Draft no mide nada.
        $Notes = @(),
        # 'Guardar y siguiente' (ver arriba): el boton, el nombre del siguiente ('' = no hay) y la tabla
        # donde se dice si se pidio (Next).
        [switch]$ShowNext,
        [string]$NextName = '',
        $Result = $null
    )
    if (-not (Initialize-CvGui)) { return $false }

    # Sin las herramientas no hay nada que analizar: se dice claro (que version falta y cuales hay)
    # en vez de dejar que reviente el primer ffprobe con un "no se encuentra el archivo".
    $ready = Test-CvConvertReady -Context $Context
    if (-not $ready.Ok) {
        Show-CvGuiInfo -Title (Get-CvText -Key 'prep.faltan.tit') -Message (Get-CvText -Key 'prep.faltan.msg' -Values @($ready.Reason))
        return $false
    }

    # Job NUEVO abierto de uno en uno: se pregunta el perfil, como la consola al empezar PREPARAR. No
    # se elige por nuestra cuenta: el perfil decide si se recodifica, con que encoder y a que tamano.
    # Cancelar aqui = no abrir nada. Si el job ya existe, su perfil manda (y se puede cambiar en el
    # desplegable); si viene -Draft, el recorrido ya pregunto el perfil una vez para todo el lote.
    $baseProf = $null
    if ($null -eq $Draft -and -not (Test-CvJob -Context $Context -Name $Name)) {
        $baseProf = Show-CvJobProfileDialog -Context $Context -Info (Get-CvText -Key 'job.perfil.info' -Values @($Name))
        if ($null -eq $baseProf) { return $false }
    }

    $st = @{
        BaseProf = $baseProf
        Draft    = $Draft
        Info     = $Info
        Audio    = @()
        Subs     = @()
        VidOpts  = @()
        ProfOpts = @()
        Saved    = $false
        CropScan = $null      # bordes ya escaneados (el escaneo NO depende del perfil: se reutiliza)
        CropAsk    = $CropAsk # hay un recorte por confirmar (lo dice el recorrido, o el analisis de aqui)
        CropPlayed = $false   # ...y ya se ha ensenado: una sola vez, no a cada cambio de perfil
        CropPct    = $CropPct # % de los puntos del escaneo que ven ese recorte
        CropKind = ''         # con que parametros se escaneo: 'auto' (pre-escaneo) o 'full'
        CropNote = ''         # que se decidio con esos bordes, para contarlo abajo
        AutoResize = $null    # el escalado que salio SOLO (del perfil); si el campo sigue asi, se rehace
        Head     = ''         # la cabecera de cuando acabo el analisis ($restoreHead)
        Leido    = $null      # el job ya leido de disco al analizar (no se lee dos veces)
        CropAuto = ''         # el recorte que puso la deteccion de bordes (no el tecleado)
        ResizeNote = ''       # se corrigio un escalado viejo que ampliaba (Test-CvJobResizeEnlarges)
        AudioStarts = $null   # segundos que empieza cada pista de audio tras el video (Get-CvAudioStartOffsets)
        SyncNotes = @($Notes | Where-Object { "$_" -ne '' })   # retardos de audio detectados (se aplican y se cuentan, como en consola); de Preparar o medidos aqui
        EditA    = $null      # la fila de audio que estan editando los campos de su barra
        EditS    = $null      # idem en subtitulos (ver los manejadores de los campos de texto)
        Loading  = $true      # arranca cargando: los manejadores no tocan nada hasta que se llene
        Closing  = $false
        Ready    = $false
        Abort    = 'cv-job-analisis-cancelado'   # lo que lanza $say al cerrar a mitad del analisis
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text          = (Get-CvText -Key 'job.tit' -Values @($Name))
    $form.StartPosition = 'CenterParent'
    $form.Size          = New-Object System.Drawing.Size(1000, 880)
    $form.MinimumSize   = New-Object System.Drawing.Size(940, 560)   # la barra del audio entera (el alto lo ajustan las listas)

    $grid = New-Object System.Windows.Forms.TableLayoutPanel
    $grid.Dock        = 'Fill'
    $grid.Padding     = New-Object System.Windows.Forms.Padding(10)
    $grid.ColumnCount = 1
    $grid.RowCount    = 7
    [void]$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 68)))   # estado / motivos
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 36)))   # perfil
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 192)))  # video
    # Audio y subtitulos se reparten el alto hasta que hay pistas; entonces se AJUSTAN a ellas
    # ($compactLists): el audio a lo justo y los subtitulos se quedan con lo que sobre.
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 50)))    # audio
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 50)))    # subtitulos
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 26)))   # mensaje
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 44)))   # botones
    $form.Controls.Add($grid)

    # ---------- Estado del analisis / motivos ----------
    $head = New-Object System.Windows.Forms.TableLayoutPanel
    $head.Dock        = 'Fill'
    $head.ColumnCount = 1
    $head.RowCount    = 2
    [void]$head.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    # 46 y no 22: aqui van los MOTIVOS por los que se ha parado a preguntar, que son frases largas
    # y ocupan dos lineas. Con una sola linea de alto el texto se partia igual -una Label ajusta
    # sola- y se veia CORTADO por arriba, con medias letras.
    [void]$head.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 46)))
    [void]$head.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 14)))
    $grid.Controls.Add($head, 0, 0)

    $lblHead = New-Object System.Windows.Forms.Label
    $lblHead.Dock      = 'Fill'
    # Arriba a la izquierda y no centrado: con dos lineas, centrar deja la primera a medias. Y con
    # AutoEllipsis, un motivo larguisimo acaba en '...' en vez de cortarse a mitad de letra (el
    # texto entero se puede leer en la ayuda emergente, ver mas abajo).
    $lblHead.TextAlign    = 'TopLeft'
    $lblHead.AutoEllipsis = $true
    $lblHead.Name      = 'cvJobHead'
    $lblHead.Text      = (Get-CvText -Key 'job.analizando' -Values @($Name))
    $head.Controls.Add($lblHead, 0, 0)
    $tipHead = New-Object System.Windows.Forms.ToolTip
    [void](Register-CvGuiDisposeWith -Control $form -Object $tipHead)
    $tipHead.AutoPopDelay = 20000

    # Barra PINTADA (New-CvGuiProgressPanel) y no la del sistema: esa la dibuja Windows e ignora los
    # colores, asi que en modo oscuro se queda como una franja clara. Esta se mueve sola (-Marquee)
    # mientras se analiza el archivo.
    $bar = New-CvGuiProgressPanel -Marquee -Name 'cvJobBusy'
    $bar.Dock = 'Fill'
    $head.Controls.Add($bar, 0, 1)

    # ---------- Perfil ----------
    $topBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $topBar.Dock          = 'Fill'
    $topBar.FlowDirection = 'LeftToRight'
    $topBar.WrapContents  = $false
    $grid.Controls.Add($topBar, 0, 1)

    $mkLabel = {
        param([string]$Text)
        $l = New-Object System.Windows.Forms.Label
        $l.Text      = $Text
        $l.AutoSize  = $true
        $l.Anchor    = 'Left'
        $l.Margin    = New-Object System.Windows.Forms.Padding(3, 7, 3, 3)
        return $l
    }
    $topBar.Controls.Add((& $mkLabel (Get-CvText -Key 'comun.perfil')))

    $cmbProf = New-Object System.Windows.Forms.ComboBox
    $cmbProf.DropDownStyle = 'DropDownList'
    $cmbProf.Width         = 620
    $cmbProf.Font          = (New-CvGuiFont 9)
    $cmbProf.Name          = 'cvJobProfile'
    $cmbProf.Enabled       = $false
    $topBar.Controls.Add($cmbProf)

    $btnTuneProf = New-Object System.Windows.Forms.Button
    $btnTuneProf.Text    = (Get-CvText -Key 'comun.ajustar')
    $btnTuneProf.Width   = 110
    $btnTuneProf.Height  = 26
    $btnTuneProf.Margin  = New-Object System.Windows.Forms.Padding(10, 2, 3, 3)
    $btnTuneProf.Enabled = $false
    $btnTuneProf.Name    = 'cvJobProfileTune'
    $topBar.Controls.Add($btnTuneProf)

    # ---------- Video ----------
    $gbV = New-Object System.Windows.Forms.GroupBox
    $gbV.Text = (Get-CvText -Key 'job.grupo.video')
    $gbV.Dock = 'Fill'
    $grid.Controls.Add($gbV, 0, 2)

    $vGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $vGrid.Dock        = 'Fill'
    $vGrid.Padding     = New-Object System.Windows.Forms.Padding(8, 4, 8, 4)
    $vGrid.ColumnCount = 5
    $vGrid.RowCount    = 5
    [void]$vGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 70)))
    [void]$vGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$vGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 150)))
    [void]$vGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 120)))
    [void]$vGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 120)))
    $gbV.Controls.Add($vGrid)

    # Las filas no se escriben aqui: salen del CATALOGO (Get-CvJobVideoRows) y las dibuja
    # Add-CvGuiFormRows. Anadir un ajuste de video es anadir una fila alli.
    $vc        = Add-CvGuiFormRows -Grid $vGrid -Rows (Get-CvJobVideoRows)
    $cmbVid    = $vc['cvJobVideo']
    $chkCopy   = $vc['cvJobVideoCopy']
    $chkAnim   = $vc['cvJobAnim']
    $txtCrop   = $vc['cvJobCrop']
    $btnCrop   = $vc['cvJobCropDetect']
    $btnPrev   = $vc['cvJobCropPreview']
    $btnPrevOrg = $vc['cvJobVideoOrig']
    $txtResize = $vc['cvJobResize']
    $lblVInfo  = $vc['cvJobVideoInfo']
    $chkKeep   = $vc['cvJobKeepOriginal']
    # Los tres parametros del escaneo de bordes arrancan con lo que diga la configuracion
    # (encode.video.border.*) y se pueden cambiar para ESTE archivo: lo que se teclee aqui no toca
    # la configuracion, solo el escaneo que se lance con 'Detectar bordes'.
    $txtScanIni = $vc['cvJobScanStart']
    $txtScanDur = $vc['cvJobScanDur']
    $txtScanNum = $vc['cvJobScanSamples']
    # El inicio, el del TIPO de este video (una pelicula salta mas cabecera que un episodio). La
    # ventana puede abrirse SIN la info del video -la lee $analyze, al mostrarse-: hasta entonces la
    # duracion es 0 (episodio), y $analyze lo rehace con la de verdad si nadie ha tocado el campo.
    $durVideo = { if ($null -eq $st.Info) { 0.0 } else { [double](Get-MediaDuration $st.Info) } }
    $st.ScanIniDefault = "$([int](Resolve-CvBorderZone -Context $Context -VideoDuration (& $durVideo)).Head)"
    $txtScanIni.Text = $st.ScanIniDefault
    $txtScanDur.Text = "$([int]$Context.BorderDur)"
    $txtScanNum.Text = "$([int]$Context.BorderSamples)"

    # El escaneo, PLEGADO bajo 'Avanzado' (fase A6): casi nunca se toca, y eran tres cajas en medio
    # del video. En su fila, una linea con los tres valores (no se esconde ningun dato) que al
    # pulsarla despliega las cajas. Va DENTRO de la misma fila (su FlowLayoutPanel): una segunda
    # celda en el mismo sitio del TableLayoutPanel la mandaria a otra posicion.
    $flowScan = @($vGrid.Controls.Find('cvJobScan', $false))[0]
    $cajasScan = @($flowScan.Controls)
    $lnkScan = New-Object System.Windows.Forms.LinkLabel
    $lnkScan.AutoSize = $true
    $lnkScan.Margin   = New-Object System.Windows.Forms.Padding(0, 5, 3, 3)
    $lnkScan.Name     = 'cvJobScanFold'
    $lnkScan.LinkBehavior = 'HoverUnderline'
    $flowScan.Controls.Add($lnkScan)
    $flowScan.Controls.SetChildIndex($lnkScan, 0)
    foreach ($c in $cajasScan) { $c.Visible = $false }
    $pintaScan = { $lnkScan.Text = (Get-CvJobScanSummary -Start $txtScanIni.Text -Duration $txtScanDur.Text -Samples $txtScanNum.Text) }
    & $pintaScan
    foreach ($c in @($txtScanIni, $txtScanDur, $txtScanNum)) { $c.Add_TextChanged({ & $pintaScan }) }
    $lnkScan.Add_LinkClicked({
        $lnkScan.Visible = $false
        foreach ($c in $cajasScan) { $c.Visible = $true }
        [void]$txtScanIni.Focus()
    })

    # ---------- Audio ----------
    $gbA = New-Object System.Windows.Forms.GroupBox
    $gbA.Text = (Get-CvText -Key 'job.grupo.audio')
    $gbA.Dock = 'Fill'
    $grid.Controls.Add($gbA, 0, 3)

    $aGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $aGrid.Dock        = 'Fill'
    $aGrid.Padding     = New-Object System.Windows.Forms.Padding(8, 4, 8, 4)
    $aGrid.ColumnCount = 1
    $aGrid.RowCount    = 2
    [void]$aGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$aGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$aGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 36)))
    $gbA.Controls.Add($aGrid)

    $lvA = New-Object System.Windows.Forms.ListView
    $lvA.Dock          = 'Fill'
    $lvA.View          = 'Details'
    $lvA.CheckBoxes    = $true
    $lvA.FullRowSelect = $true
    $lvA.GridLines     = $true
    $lvA.HideSelection = $false
    $lvA.MultiSelect   = $false
    $lvA.Font          = (New-CvGuiFont 9)
    $lvA.Name          = 'cvJobAudio'
    $colsA = Get-CvJobAudioColumns
    [void](Add-CvGuiListColumns -List $lvA -Columns $colsA)
    # 'Pista' se queda con lo que sobre: es la que lleva el texto largo, y asi no queda un trozo de
    # cabecera sin columna (que el sistema pinta claro y no hay forma de oscurecer).
    [void](Set-CvGuiListFillColumn -List $lvA -Index (Get-CvGuiCatalogIndex -Items $colsA -Key 'track') -Min 240)
    [void](Set-CvGuiDoubleBuffered -Control $lvA)
    $aGrid.Controls.Add($lvA, 0, 0)

    $aBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $aBar.Dock          = 'Fill'
    $aBar.FlowDirection = 'LeftToRight'
    $aBar.WrapContents  = $false
    $aGrid.Controls.Add($aBar, 0, 1)

    $ac      = Add-CvGuiBarItems -Bar $aBar -Items (Get-CvJobAudioBarItems)
    $txtLang = $ac['cvJobAudioLang']
    $txtSync = $ac['cvJobAudioSync']
    $btnDef  = $ac['cvJobAudioDefault']
    $btnPlay = $ac['cvJobAudioPlay']
    $btnPlaySync = $ac['cvJobAudioPlaySync']
    $btnSyncDet  = $ac['cvJobAudioSyncDetect']

    # ---------- Subtitulos ----------
    $gbS = New-Object System.Windows.Forms.GroupBox
    $gbS.Text = (Get-CvText -Key 'job.grupo.subs')
    $gbS.Dock = 'Fill'
    $grid.Controls.Add($gbS, 0, 4)

    $sGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $sGrid.Dock        = 'Fill'
    $sGrid.Padding     = New-Object System.Windows.Forms.Padding(8, 4, 8, 4)
    $sGrid.ColumnCount = 1
    $sGrid.RowCount    = 2
    [void]$sGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$sGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$sGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 36)))
    $gbS.Controls.Add($sGrid)

    $lvS = New-Object System.Windows.Forms.ListView
    $lvS.Dock          = 'Fill'
    $lvS.View          = 'Details'
    $lvS.CheckBoxes    = $true
    $lvS.FullRowSelect = $true
    $lvS.GridLines     = $true
    $lvS.HideSelection = $false
    $lvS.MultiSelect   = $false
    $lvS.Font          = (New-CvGuiFont 9)
    $lvS.Name          = 'cvJobSubs'
    $colsS = Get-CvJobSubColumns
    [void](Add-CvGuiListColumns -List $lvS -Columns $colsS)
    [void](Set-CvGuiListFillColumn -List $lvS -Index (Get-CvGuiCatalogIndex -Items $colsS -Key 'track') -Min 240)
    [void](Set-CvGuiDoubleBuffered -Control $lvS)
    $sGrid.Controls.Add($lvS, 0, 0)

    $sBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $sBar.Dock          = 'Fill'
    $sBar.FlowDirection = 'LeftToRight'
    $sBar.WrapContents  = $false
    $sGrid.Controls.Add($sBar, 0, 1)

    $sc         = Add-CvGuiBarItems -Bar $sBar -Items (Get-CvJobSubBarItems)
    $chkForced  = $sc['cvJobSubForced']
    $chkSubDef  = $sc['cvJobSubDefault']
    $txtSubLang = $sc['cvJobSubLang']
    $btnSubView = $sc['cvJobSubView']
    $btnSubPlay = $sc['cvJobSubPlay']

    # ---------- Pie ----------
    $lblMsg = New-Object System.Windows.Forms.Label
    $lblMsg.Dock         = 'Fill'
    $lblMsg.TextAlign    = 'MiddleLeft'
    $lblMsg.AutoEllipsis = $true
    $lblMsg.Name         = 'cvJobMsg'
    $grid.Controls.Add($lblMsg, 0, 5)

    $btnBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $btnBar.Dock          = 'Fill'
    $btnBar.FlowDirection = 'RightToLeft'
    $btnBar.WrapContents  = $false
    $grid.Controls.Add($btnBar, 0, 6)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text   = (Get-CvText -Key 'comun.cancelar')
    $btnCancel.Width  = 110
    $btnCancel.Height = 30
    $btnCancel.Name   = 'cvJobCancel'
    $btnBar.Controls.Add($btnCancel)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text    = (Get-CvText -Key 'job.btn.guardar')
    $btnSave.Width   = 120
    $btnSave.Height  = 30
    $btnSave.Margin  = New-Object System.Windows.Forms.Padding(8, 3, 3, 3)
    $btnSave.Enabled = $false
    $btnSave.Name    = 'cvJobSave'
    $btnBar.Controls.Add($btnSave)
    # Los atajos se dicen en la ayuda emergente (ver 'Atajos de teclado', mas abajo).
    $tipHead.SetToolTip($btnSave, (Get-CvText -Key 'job.btn.guardar.tip'))
    $tipHead.SetToolTip($btnCancel, (Get-CvText -Key 'job.btn.cancelar.tip'))

    # 'Guardar y siguiente' (solo desde la cola, -ShowNext): a la IZQUIERDA de Guardar (la barra va de
    # derecha a izquierda). Apagado mientras no se pueda guardar, y siempre en el ultimo de la lista.
    $btnNext = $null
    if ($ShowNext) {
        $btnNext = New-Object System.Windows.Forms.Button
        $btnNext.Text         = (Get-CvText -Key 'job.btn.siguiente')
        $btnNext.Height       = 30
        $btnNext.AutoSize     = $true
        $btnNext.AutoSizeMode = 'GrowAndShrink'
        $btnNext.MinimumSize  = New-Object System.Drawing.Size(150, 30)
        $btnNext.Margin       = New-Object System.Windows.Forms.Padding(8, 3, 3, 3)
        $btnNext.Enabled      = $false
        $btnNext.Name         = 'cvJobSaveNext'
        $btnBar.Controls.Add($btnNext)
        $tipHead.SetToolTip($btnNext, $(if ("$NextName" -ne '') { (Get-CvText -Key 'job.btn.siguiente.tip' -Values @($NextName)) } else { (Get-CvText -Key 'job.btn.siguiente.ultimo') }))
    }

    # ---------- Render y edicion ----------
    # El MODELO son $st.Audio / $st.Subs; las listas son solo su pintura.
    #
    # OJO con el ciclo de vida del ListView: las filas se CREAN una vez (build) y despues solo se
    # ACTUALIZAN en su sitio (render). Reconstruirlas con Items.Clear() desde un manejador -y
    # ItemChecked lo es- deja la tabla interna del control inconsistente y al cerrar la ventana
    # .NET revienta con NullReferenceException en ListView.OnHandleDestroyed.
    # Cada celda va a SU columna, buscada por la Key del catalogo (Get-CvGuiCatalogIndex), no por un
    # numero fijo: anadir o mover una columna en Get-CvJobAudioColumns ya no descuadra la tabla.
    $celdasA = {
        param($r)
        @{
            track = "$($r.Text)"
            lang  = "$($r.Lang)"
            ch    = "$($r.Channels)"
            codec = "$($r.Codec)"
            def   = $(if ($r.Default) { (Get-CvText -Key 'comun.si.corto') } else { '' })
            start = $(if ($null -ne $r.Start) { (Format-CvNumber ([double]$r.Start)) } else { '?' })
            sync  = (Format-CvNumber $r.Sync)
        }
    }
    $buildAudio = {
        $st.Loading = $true
        try {
            $lvA.Items.Clear()
            foreach ($r in @($st.Audio)) {
                $it = New-Object System.Windows.Forms.ListViewItem('')
                for ($c = 1; $c -lt @($colsA).Count; $c++) { [void]$it.SubItems.Add('') }
                [void]$lvA.Items.Add($it)
            }
        } finally { $st.Loading = $false }
        & $renderAudio
    }
    $renderAudio = {
        if ($st.Closing) { return }
        $st.Loading = $true
        try {
            $filas = @($st.Audio)
            for ($i = 0; $i -lt $lvA.Items.Count -and $i -lt $filas.Count; $i++) {
                $r  = $filas[$i]
                $it = $lvA.Items[$i]
                $txt = & $celdasA $r
                foreach ($k in @($txt.Keys)) {
                    $ix = Get-CvGuiCatalogIndex -Items $colsA -Key $k
                    if ($ix -ge 0 -and $ix -lt $it.SubItems.Count -and $it.SubItems[$ix].Text -ne $txt[$k]) { $it.SubItems[$ix].Text = $txt[$k] }
                }
                if ($it.Checked -ne [bool]$r.Keep) { $it.Checked = [bool]$r.Keep }
            }
        } finally { $st.Loading = $false }
    }
    $celdasS = {
        param($r)
        @{
            track  = "$($r.Text)"
            lang   = "$($r.Lang)"
            cues   = $(if ($r.Cues -ge 0) { "$($r.Cues)" } else { '?' })
            forced = $(if ($r.Forced)  { (Get-CvText -Key 'comun.si.corto') } else { '' })
            def    = $(if ($r.Default) { (Get-CvText -Key 'comun.si.corto') } else { '' })
        }
    }
    $buildSubs = {
        $st.Loading = $true
        try {
            $lvS.Items.Clear()
            foreach ($r in @($st.Subs)) {
                $it = New-Object System.Windows.Forms.ListViewItem('')
                for ($c = 1; $c -lt @($colsS).Count; $c++) { [void]$it.SubItems.Add('') }
                [void]$lvS.Items.Add($it)
            }
        } finally { $st.Loading = $false }
        & $renderSubs
    }
    $renderSubs = {
        if ($st.Closing) { return }
        $st.Loading = $true
        try {
            $filas = @($st.Subs)
            for ($i = 0; $i -lt $lvS.Items.Count -and $i -lt $filas.Count; $i++) {
                $r  = $filas[$i]
                $it = $lvS.Items[$i]
                $txt = & $celdasS $r
                foreach ($k in @($txt.Keys)) {
                    $ix = Get-CvGuiCatalogIndex -Items $colsS -Key $k
                    if ($ix -ge 0 -and $ix -lt $it.SubItems.Count -and $it.SubItems[$ix].Text -ne $txt[$k]) { $it.SubItems[$ix].Text = $txt[$k] }
                }
                if ($it.Checked -ne [bool]$r.Keep) { $it.Checked = [bool]$r.Keep }
            }
        } finally { $st.Loading = $false }
    }

    # Listas COMPACTAS (fase A6): cada bloque, al alto de sus pistas (Get-CvJobListHeights, entre
    # gui.jobListRowsMin y gui.jobListRowsMax filas). El audio queda fijo y los subtitulos se llevan
    # lo que sobre, asi que agrandar la ventana a mano sigue sirviendo. La ventana encoge (o crece)
    # lo que cambien los dos bloques, sin pasarse de la pantalla ni de su minimo.
    $compactLists = {
        try {
            if ($st.Closing -or $st.Compacted) { return }
            $st.Compacted = $true
            $fila = 18
            if ($lvA.Items.Count -gt 0) { $fila = [Math]::Max(14, $lvA.GetItemRect(0).Height) }
            elseif ($lvS.Items.Count -gt 0) { $fila = [Math]::Max(14, $lvS.GetItemRect(0).Height) }
            $cab = 24
            if ($lvA.Items.Count -gt 0) { $cab = [Math]::Max(18, $lvA.GetItemRect(0).Top) }
            # Lo que el bloque pone alrededor de las FILAS: su margen en la celda (Dock Fill lo resta),
            # el marco, la barra de botones y el borde de la propia lista. Medido, no supuesto: con
            # 'alto del bloque menos alto de la lista' faltaban el margen y el borde, y la tercera
            # pista quedaba cortada.
            $marco = [Math]::Max(40, ($gbA.Height + $gbA.Margin.Vertical - $lvA.ClientSize.Height))
            $alt = Get-CvJobListHeights -AudioCount $lvA.Items.Count -SubCount $lvS.Items.Count -RowHeight $fila -HeaderHeight $cab `
                -Chrome $marco -MinRows ([int]$Context.GuiJobListRowsMin) -MaxRows ([int]$Context.GuiJobListRowsMax) -Current ($gbA.Height + $gbS.Height)
            $grid.SuspendLayout()
            $grid.RowStyles[3] = New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, [single]$alt.Audio)
            $grid.RowStyles[4] = New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)
            $grid.ResumeLayout()
            if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal -and $alt.Delta -ne 0) {
                $pant = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
                $nuevo = [Math]::Max($form.MinimumSize.Height, [Math]::Min($pant.Height, ($form.Height + $alt.Delta)))
                $arriba = [Math]::Max($pant.Top, ($form.Top - [int](($nuevo - $form.Height) / 2)))
                $form.SetBounds($form.Left, $arriba, $form.Width, $nuevo)
            }
        } catch { }
    }

    # EDITAR EN LA CELDA (fase A6): doble clic en el idioma o el retardo de una pista y se escribe ahi
    # mismo. Por debajo es lo MISMO que la barra de abajo -se escribe en su campo y se confirma con su
    # commit-, asi que valida y normaliza igual. La barra sigue ahi. El doble clic en esas columnas no
    # marca ni desmarca la pista (lo que hace el ListView con casillas por su cuenta).
    $editA = @{
        lang = $txtLang
        sync = $txtSync
    }
    $editS = @{
        lang = $txtSubLang
    }
    $claveEn = {
        param($Lista, $Cols, $Punto)
        $h = $Lista.HitTest($Punto)
        if ($null -eq $h.Item -or $null -eq $h.SubItem) { return $null }
        $ix = $h.Item.SubItems.IndexOf($h.SubItem)
        if ($ix -le 0 -or $ix -ge @($Cols).Count) { return $null }
        return [pscustomobject]@{
            Item = $h.Item
            Sub  = $ix
            Key  = "$(@($Cols)[$ix].Key)"
        }
    }
    $editarCelda = {
        param($Lista, $Cols, $Campos, $Punto, [string]$Que)
        $c = & $claveEn $Lista $Cols $Punto
        if ($null -eq $c -or -not $Campos.ContainsKey($c.Key)) { return }
        $c.Item.Selected = $true
        $c.Item.Focused  = $true
        $campo = $Campos[$c.Key]
        if (-not $campo.Enabled) { return }
        $st.CellField = $campo
        $st.CellWhat  = $Que
        [void](Show-CvGuiCellEditor -List $Lista -ItemIndex $c.Item.Index -SubIndex $c.Sub -Text "$($campo.Text)" -OnDone {
            param($Texto, $Ok)
            if (-not $Ok -or $null -eq $st.CellField -or $st.Closing) { return }
            $st.CellField.Text = $Texto
            if ($st.CellWhat -eq 'audio') { & $commitAudio } else { & $commitSubs }
        })
    }
    $noMarcar = {
        param($Lista, $Cols, $Campos, $E)
        if ($E.Clicks -lt 2) { return }
        $c = & $claveEn $Lista $Cols $E.Location
        if ($null -ne $c -and $Campos.ContainsKey($c.Key)) { $st.SkipCheck = $true }
    }

    $curA = { if ($lvA.SelectedIndices.Count -eq 0) { return $null }; $i = $lvA.SelectedIndices[0]; if ($i -lt 0 -or $i -ge @($st.Audio).Count) { return $null }; return @($st.Audio)[$i] }
    $curS = { if ($lvS.SelectedIndices.Count -eq 0) { return $null }; $i = $lvS.SelectedIndices[0]; if ($i -lt 0 -or $i -ge @($st.Subs).Count)  { return $null }; return @($st.Subs)[$i] }

    # ---------- Editar la fila marcada (idioma, retardo, banderas) ----------
    # Los campos de una barra escriben en la fila que se estaba EDITANDO ($st.EditA / $st.EditS), no
    # en "la que este marcada ahora": al pulsar Intro o al salir del campo la marca puede haberse
    # movido o no haber ninguna, y entonces lo tecleado se perdia sin decir nada. La fila se apunta
    # al marcarla, y sin fila los campos se apagan: asi no se puede escribir en el vacio.
    $armAudio = {
        $r = & $curA
        $st.EditA = $r
        $on = ($null -ne $r)
        foreach ($c in @($txtLang, $txtSync, $btnDef, $btnPlay)) { $c.Enabled = $on }
        # Sin retardo, oirlo "con el retardo" seria oir el original: el boton no promete nada.
        $btnPlaySync.Enabled = $(if ($on) { ([double]$r.Sync -gt 0) } else { $false })
    }
    $armSubs = {
        $r = & $curS
        $st.EditS = $r
        $on = ($null -ne $r)
        foreach ($c in @($txtSubLang, $chkForced, $chkSubDef, $btnSubView, $btnSubPlay)) { $c.Enabled = $on }
    }
    # Lo que hay tecleado -> la fila, ya normalizado, y la lista al dia. Se llama al pulsar Intro y
    # al salir del campo; escribir ya habia ido guardando, asi que esto es sobre todo enterar a la
    # lista y devolver al campo lo que ha quedado de verdad (' ES ' -> 'es').
    $commitAudio = {
        $r = $st.EditA
        if ($null -eq $r) { return }
        $r.Lang = (ConvertTo-CvJobLangCode $txtLang.Text)
        $v = ConvertTo-InvDouble (($txtSync.Text.Trim()) -replace ',', '.')
        # Negativo no: el encode solo aplica retardos > 0 (al campo vuelve lo que habia).
        if ($null -ne $v -and $v -ge 0) { $r.Sync = [double]$v }
        $st.Loading = $true
        try {
            $txtLang.Text = "$($r.Lang)"
            $txtSync.Text = (Format-CvNumber $r.Sync)
        } finally { $st.Loading = $false }
        & $renderAudio
        & $armAudio
        & $validate
    }
    $commitSubs = {
        $r = $st.EditS
        if ($null -eq $r) { return }
        $r.Lang = (ConvertTo-CvJobLangCode $txtSubLang.Text)
        $st.Loading = $true
        try { $txtSubLang.Text = "$($r.Lang)" } finally { $st.Loading = $false }
        & $renderSubs
        & $validate
    }

    # Deja en el pie lo que dice la validacion. Nunca modal: un dialogo aqui dejaria la bateria de
    # tests colgada esperando un clic (misma regla que en gui-tests.ps1).
    $validate = {
        if (-not $st.Ready) { return }
        $d = ConvertTo-CvJobDraftFromRows -Draft $st.Draft -AudioRows $st.Audio -SubRows $st.Subs
        $v = Test-CvJobDraft -Draft $d
        if (@($v.Errors).Count -gt 0) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Error
            $lblMsg.Text = (Get-CvText -Key 'job.msg.error' -Values @((@($v.Errors) -join '; ')))
        } elseif (@($v.Warnings).Count -gt 0) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
            $lblMsg.Text = (Get-CvText -Key 'job.msg.aviso' -Values @((@($v.Warnings) -join '; ')))
        } else {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Ok
            $lblMsg.Text = (Get-CvText -Key 'job.msg.listo' -Values @(@($d.Audio).Count, @($d.Subtitles).Count))
        }
        $btnSave.Enabled = [bool]$v.Ok
        if ($null -ne $btnNext) { $btnNext.Enabled = [bool]$v.Ok -and ("$NextName" -ne '') }
    }

    $syncVideoControls = {
        $st.Loading = $true
        try {
            $txtCrop.Text    = "$($st.Draft.Crop)"
            $txtResize.Text  = "$($st.Draft.Resize)"
            $chkAnim.Checked = [bool]$st.Draft.Anim
            $chkCopy.Checked = [bool]$st.Draft.VideoSkip
            $chkKeep.Checked = [bool]$st.Draft.KeepOriginal
            # Con el video en copy no hay nada que recodificar, asi que no hay nada que comparar.
            $chkKeep.Enabled = (-not [bool]$st.Draft.VideoSkip)
            $vo = @($st.VidOpts)
            $i = 0
            for ($k = 0; $k -lt $vo.Count; $k++) { if ([int]$vo[$k].Index -eq [int]$st.Draft.VideoIndex) { $i = $k } }
            if ($cmbVid.Items.Count -gt 0) { $cmbVid.SelectedIndex = $i }
            $v = if ($vo.Count -gt 0) { $vo[$i] } else { $null }
            $lblVInfo.Text = if ($v -and $v.Anamorphic) { (Get-CvText -Key 'job.anamorfico') } else { '' }
            # En copy la pista se copia tal cual: no hay recorte, ni escalado, ni tune de animacion.
            $canEdit = -not [bool]$st.Draft.VideoSkip
            $txtCrop.Enabled   = $canEdit
            $txtResize.Enabled = $canEdit
            $chkAnim.Enabled   = $canEdit
            $btnCrop.Enabled   = $canEdit
            $txtScanIni.Enabled = $canEdit
            $txtScanDur.Enabled = $canEdit
            $txtScanNum.Enabled = $canEdit
            # Sin recorte no hay nada que ver recortado (seria el original otra vez): el boton de al
            # lado, que reproduce el original, funciona siempre -tambien con el video en copy-.
            $btnPrev.Enabled = ($canEdit -and "$($st.Draft.Crop)".Trim() -ne '')
        } finally { $st.Loading = $false }
    }

    # El escalado que sale SOLO del perfil para el recorte y la pista de ahora (Get-CvJobResize: el
    # filtro va 'crop' y despues 'scale', asi que depende del recorte).
    $calcResize = {
        $vo = @(@($st.VidOpts) | Where-Object { [int]$_.Index -eq [int]$st.Draft.VideoIndex })
        if ($vo.Count -eq 0 -or $null -eq $st.Draft.Prof) { return $null }
        return (Get-CvJobResize -Context $Context -Prof $st.Draft.Prof -Video $vo[0] -Crop "$($st.Draft.Crop)")
    }
    # Tras cambiar el recorte o la pista: si el escalado es el automatico (no se ha tecleado otro), se
    # rehace para el recorte nuevo; uno escrito a mano no se toca.
    $reResize = {
        if ($null -eq $st.Draft) { return }
        if ("$($st.Draft.Resize)" -ne "$($st.AutoResize)") { return }
        $nuevo = & $calcResize
        if ($null -eq $nuevo) { return }
        $st.Draft.Resize = "$nuevo"
        $st.AutoResize   = "$nuevo"
    }

    # ---- Manejadores ----
    $cmbProf.Add_SelectedIndexChanged({
        if ($st.Loading -or $st.Closing) { return }
        $po = @($st.ProfOpts)
        $i = $cmbProf.SelectedIndex
        if ($i -lt 0 -or $i -ge $po.Count) { return }
        # Cambiar de perfil rehace lo que DEPENDE del perfil (copy de video/audio, escalado, animacion)
        # sin tirar lo que se haya marcado a mano en las tablas.
        $p = $po[$i].Prof
        $nd = New-CvJobDraft -Context $Context -Prof $p -Info $st.Info -File $File
        $st.Draft.Prof      = $p
        $st.Draft.VideoSkip = $nd.VideoSkip
        $st.Draft.AudioSkip = $nd.AudioSkip
        $st.Draft.Resize    = $nd.Resize
        $st.AutoResize      = $nd.Resize
        $st.Draft.Anim      = $nd.Anim
        # El recorte tambien depende del perfil (AUTO-BORDE): se aplica al cambiarlo. El escaneo solo
        # se hace la primera vez -no depende del perfil-, asi que cambiar de perfil no vuelve a leer
        # el video salvo que se pase de pre-escaneo a escaneo completo.
        # Ventana APAGADA mientras escanea: el DoEvents de $say dejaba pulsar otra vez el desplegable
        # (flecha abajo varias veces) y se anidaban escaneos, y el de fuera acababa decidiendo el
        # recorte con el perfil de ANTES. Al acabar vuelve la cabecera (con sus motivos).
        $form.Cursor  = [System.Windows.Forms.Cursors]::WaitCursor
        $form.Enabled = $false
        try { & $autoCrop $p } finally {
            $form.Enabled = $true
            $form.Cursor  = [System.Windows.Forms.Cursors]::Default
            & $restoreHead
        }
        & $reResize
        & $syncVideoControls
        & $validate
        if ("$($st.CropNote)" -ne '') {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Fore
            $lblMsg.Text = "$($st.CropNote)"
        }
    })
    # Ajustar el perfil de ESTE job: se parte del que tenga y se cambia lo que haga falta. El perfil
    # resultante no suele estar en el catalogo, asi que entra en el desplegable como entrada propia.
    $btnTuneProf.Add_Click({
        if (-not $st.Ready) { return }
        $tuned = Show-CvProfileEditorWindow -Context $Context -Prof $st.Draft.Prof
        if ($null -eq $tuned) { return }
        $nd = New-CvJobDraft -Context $Context -Prof $tuned -Info $st.Info -File $File
        $st.Draft.Prof      = $tuned
        $st.Draft.VideoSkip = $nd.VideoSkip
        $st.Draft.AudioSkip = $nd.AudioSkip
        $st.Draft.Resize    = $nd.Resize
        $st.AutoResize      = $nd.Resize
        $st.Draft.Anim      = $nd.Anim
        $lblTuned = Format-CvProfileLabel -Prof $tuned
        $own = [pscustomobject]@{
            Key    = 'job'
            Text   = (Get-CvText -Key 'job.prof.este' -Values @($lblTuned))
            Group  = 'job'
            Prof   = $tuned
            IsAuto = $false
        }
        # Fuera la entrada 'job' anterior (si la habia) y dentro la nueva, seleccionada.
        $st.ProfOpts = @(@($own) + @(@($st.ProfOpts) | Where-Object { $_.Group -ne 'job' }))
        $st.Loading = $true
        try {
            $cmbProf.Items.Clear()
            foreach ($q in @($st.ProfOpts)) {
                $tag = if ($q.Group -eq 'config.json') { '[config] ' } else { '' }
                [void]$cmbProf.Items.Add(("{0}{1}" -f $tag, $q.Text))
            }
            $cmbProf.SelectedIndex = 0
        } finally { $st.Loading = $false }
        # Si el perfil ajustado pide bordes, se aplican igual que al cambiarlo en el desplegable.
        $form.Cursor  = [System.Windows.Forms.Cursors]::WaitCursor
        $form.Enabled = $false
        try { & $autoCrop $tuned } finally {
            $form.Enabled = $true
            $form.Cursor  = [System.Windows.Forms.Cursors]::Default
            & $restoreHead
        }
        & $reResize
        & $syncVideoControls
        & $validate
        if ("$($st.CropNote)" -ne '') {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Fore
            $lblMsg.Text = "$($st.CropNote)"
        }
    })
    $cmbVid.Add_SelectedIndexChanged({
        if ($st.Loading -or $st.Closing) { return }
        $vo = @($st.VidOpts)
        $i = $cmbVid.SelectedIndex
        if ($i -ge 0 -and $i -lt $vo.Count -and [int]$vo[$i].Index -ne [int]$st.Draft.VideoIndex) {
            $st.Draft.VideoIndex = [int]$vo[$i].Index
            # Los bordes escaneados eran de la OTRA pista, y el escalado se decidio con su tamaño.
            $st.CropScan = $null
            $st.CropKind = ''
            & $reResize
            & $syncVideoControls
        }
        & $validate
    })
    $chkCopy.Add_CheckedChanged({
        if ($st.Loading -or $st.Closing) { return }
        $st.Draft.VideoSkip = $chkCopy.Checked
        & $syncVideoControls
        & $validate
    })
    $chkAnim.Add_CheckedChanged({ if (-not ($st.Loading -or $st.Closing)) { $st.Draft.Anim = $chkAnim.Checked } })
    $chkKeep.Add_CheckedChanged({ if (-not ($st.Loading -or $st.Closing)) { $st.Draft.KeepOriginal = $chkKeep.Checked } })
    $txtCrop.Add_TextChanged({
        if ($st.Loading -or $st.Closing) { return }
        $st.Draft.Crop = $txtCrop.Text.Trim()
        $btnPrev.Enabled = ((-not [bool]$st.Draft.VideoSkip) -and $st.Draft.Crop -ne '')
        $antes = "$($st.Draft.Resize)"
        & $reResize
        if ("$($st.Draft.Resize)" -ne $antes) {
            $st.Loading = $true
            try { $txtResize.Text = "$($st.Draft.Resize)" } finally { $st.Loading = $false }
        }
        & $validate
    })
    $txtResize.Add_TextChanged({
        if ($st.Loading -or $st.Closing) { return }
        $st.Draft.Resize = $txtResize.Text.Trim()
        & $validate      # un escalado mal escrito se dice ya (Test-CvJobDraft), no al codificar
    })

    $btnCrop.Add_Click({
        # Escaneo REAL de bordes (varios ffmpeg): se avisa arriba y se bloquea la ventana con el
        # cursor de espera, en vez de fingir que sigue viva.
        $lblHead.Text = (Get-CvText -Key 'job.paso.bordes.pts')
        $bar.Visible  = $true
        $form.Cursor  = [System.Windows.Forms.Cursors]::WaitCursor
        $form.Enabled = $false
        [System.Windows.Forms.Application]::DoEvents()
        try {
            # Con los parametros que haya en la fila 'Escaneo' -los de la configuracion si no se han
            # tocado-. Se devuelven a los campos ya normalizados: si se ha tecleado algo que no es un
            # numero se ve con que se ha escaneado de verdad, en vez de usar otra cosa a su espalda.
            $sv = Get-CvJobScanValues -Context $Context -Start $txtScanIni.Text -Duration $txtScanDur.Text -Samples $txtScanNum.Text -VideoDuration (& $durVideo)
            $txtScanIni.Text = "$($sv.Start)"
            $txtScanDur.Text = "$($sv.Duration)"
            $txtScanNum.Text = "$($sv.Samples)"
            $c = Get-CvJobCropCandidates -Context $Context -Info $st.Info -Index ([int]$st.Draft.VideoIndex) `
                -Start $sv.Start -Duration $sv.Duration -Samples $sv.Samples
            # Este escaneo es a medida, asi que NO se guarda como el del perfil: si luego se cambia
            # de perfil y vuelve a hacer falta, se escanea con lo que diga la configuracion.
            $st.CropScan = $c
            $st.CropKind = 'manual'
            if (@($c.Groups).Count -eq 0) {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
                $lblMsg.Text = (Get-CvText -Key 'job.recorte.sinbordes.pts' -Values @($sv.Samples, $sv.Duration, $sv.Start))
            } else {
                $st.Draft.Crop = "$($c.Top)"
                $txtCrop.Text  = "$($c.Top)"
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Fore
                $lblMsg.Text = (Get-CvText -Key 'job.recorte.ok' -Values @(
                    $c.Top, $c.TopPct, $c.Margin, $(if ($c.Reliable) { '' } else { (Get-CvText -Key 'job.recorte.nofiable.rev') }),
                    ((@($c.Groups) | ForEach-Object { "{0} ({1})" -f $_.Crop, $_.Count }) -join ' / ')))
            }
        } catch {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Error
            $lblMsg.Text = (Get-CvText -Key 'job.recorte.no' -Values @($_.Exception.Message))
        } finally {
            $form.Enabled = $true
            $form.Cursor  = [System.Windows.Forms.Cursors]::Default
            $bar.Visible  = $false
            & $restoreHead
        }
    })
    # Al cerrarse ffplay, Windows NO devuelve el foco a quien lo lanzo: la ventana se queda DEBAJO
    # de otras aplicaciones y hay que ir a buscarla a la barra de tareas. Se recupera con la misma
    # escalera que usa la cola al abrirse desde un acceso directo minimizado, y se respeta la misma
    # opcion (gui.bringToFront): quien no quiera que el programa pelee por el foco, no lo tendra.
    $volverAlFrente = {
        if ([bool]$Context.GuiBringToFront) { [void](Set-CvGuiForeground -Form $form) }
    }

    # Los dos botones de video llaman a lo MISMO y solo se diferencian en el recorte: con el, se ve
    # como va a quedar; sin el (Show-Preview sin -Crop), el archivo tal cual. Verlos uno detras de
    # otro es la forma de decidir si el recorte se pasa o se queda corto, que es lo que se hacia en
    # consola y esta ventana no dejaba hacer.
    $playVideo = {
        param([string]$Crop)
        # Posicion entre TODAS las pistas de video, caratulas incluidas, que es como cuenta ffplay
        # ('-vst v:N'): la de Get-CvJobVideoOptions salta las caratulas y ensenaba la portada.
        $pos = Get-VideoStreamPos -Info $st.Info -Index ([int]$st.Draft.VideoIndex)
        $form.Enabled = $false
        try { Show-Preview -Context $Context -File $File -Crop $Crop -VideoPos $pos -Duration (Get-MediaDuration $st.Info) }
        catch { $lblMsg.Text = (Get-CvText -Key 'job.noreproducir' -Values @($_.Exception.Message)) }
        finally { $form.Enabled = $true; & $volverAlFrente }
    }
    $btnPrev.Add_Click({    & $playVideo "$($st.Draft.Crop)" })
    $btnPrevOrg.Add_Click({ & $playVideo '' })

    $lvA.Add_MouseDown({ & $noMarcar $lvA $colsA $editA $_ })
    $lvA.Add_MouseUp({ $st.SkipCheck = $false })
    $lvA.Add_ItemCheck({ if ($st.SkipCheck) { $_.NewValue = $_.CurrentValue } })
    $lvA.Add_MouseDoubleClick({ & $editarCelda $lvA $colsA $editA $_.Location 'audio' })
    $lvS.Add_MouseDown({ & $noMarcar $lvS $colsS $editS $_ })
    $lvS.Add_MouseUp({ $st.SkipCheck = $false })
    $lvS.Add_ItemCheck({ if ($st.SkipCheck) { $_.NewValue = $_.CurrentValue } })
    $lvS.Add_MouseDoubleClick({ & $editarCelda $lvS $colsS $editS $_.Location 'subs' })

    $lvA.Add_ItemChecked({
        if ($st.Loading -or $st.Closing) { return }
        $i = $_.Item.Index
        if ($i -lt 0 -or $i -ge @($st.Audio).Count) { return }
        @($st.Audio)[$i].Keep = [bool]$_.Item.Checked
        # Sin predeterminada no hay job valido: al marcar la primera, se marca sola.
        $keep = @(@($st.Audio) | Where-Object { $_.Keep })
        if ($keep.Count -gt 0 -and @($keep | Where-Object { $_.Default }).Count -eq 0) { $keep[0].Default = $true }
        foreach ($r in @($st.Audio)) { if (-not $r.Keep) { $r.Default = $false } }
        & $renderAudio
        & $validate
    })
    $lvA.Add_SelectedIndexChanged({
        if ($st.Loading -or $st.Closing) { return }
        & $armAudio
        $r = $st.EditA
        if ($null -eq $r) { return }
        $st.Loading = $true
        try { $txtLang.Text = "$($r.Lang)"; $txtSync.Text = (Format-CvNumber $r.Sync) } finally { $st.Loading = $false }
    })
    # Los campos de texto actualizan el MODELO al teclear (asi lo que se guarda esta siempre al dia,
    # sin depender de salir del campo) y la lista se repinta al confirmar: con INTRO o al salir del
    # campo. Sin el Intro, Windows solo hacia sonar el pitido del sistema y el valor parecia no
    # haberse cogido -y si mientras tanto se habia perdido la marca de la fila, no se cogia-.
    $txtLang.Add_TextChanged({
        if ($st.Loading -or $st.Closing) { return }
        $r = $st.EditA
        if ($null -eq $r) { return }
        $r.Lang = (ConvertTo-CvJobLangCode $txtLang.Text)
        & $validate
    })
    $txtLang.Add_KeyDown({ if ($_.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $_.SuppressKeyPress = $true; & $commitAudio } })
    $txtLang.Add_Leave({ if (-not ($st.Loading -or $st.Closing)) { & $commitAudio } })
    $txtSync.Add_TextChanged({
        if ($st.Loading -or $st.Closing) { return }
        $r = $st.EditA
        if ($null -eq $r) { return }
        # Decimal independiente del locale: se admite coma (lo natural al teclear en es-ES) y se
        # guarda como numero; al job llega ya numerico, no como texto con coma.
        $v = ConvertTo-InvDouble (($txtSync.Text.Trim()) -replace ',', '.')
        if ($null -ne $v -and $v -ge 0) { $r.Sync = [double]$v }
    })
    $txtSync.Add_KeyDown({ if ($_.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $_.SuppressKeyPress = $true; & $commitAudio } })
    $txtSync.Add_Leave({ if (-not ($st.Loading -or $st.Closing)) { & $commitAudio } })
    $btnDef.Add_Click({
        $r = & $curA
        if ($null -eq $r) { return }
        foreach ($x in @($st.Audio)) { $x.Default = $false }
        $r.Default = $true
        $r.Keep    = $true
        & $renderAudio
        & $validate
    })
    # Igual que en video: la pista TAL CUAL y la pista COMO VA A QUEDAR. La segunda aplica el mismo
    # filtro de retardo que el worker, asi que sirve para dar por bueno un desfase sin convertir.
    $playAudio = {
        param([double]$Delay)
        $r = & $curA
        if ($null -eq $r) { return }
        $form.Enabled = $false
        try {
            Show-AudioPreview -Context $Context -File $File -AudioPos ([int]$r.Pos) -Delay $Delay `
                -Label (Get-CvText -Key 'jw.lbl.audio' -Values @($r.Index, $r.Lang)) -Duration (Get-MediaDuration $st.Info)
        }
        catch { $lblMsg.Text = (Get-CvText -Key 'job.noreproducir' -Values @($_.Exception.Message)) }
        finally { $form.Enabled = $true; & $volverAlFrente }
    }
    $btnPlay.Add_Click({ & $playAudio 0 })
    $btnPlaySync.Add_Click({
        $r = & $curA
        if ($null -eq $r) { return }
        if ([double]$r.Sync -le 0) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Muted
            $lblMsg.Text = (Get-CvText -Key 'job.sync.sinretardo')
            return
        }
        & $playAudio ([double]$r.Sync)
    })
    # Vuelve a medir la sincronia de las pistas MARCADAS, con la misma funcion que el autodescubrimiento
    # (Set-CvJobDraftAudioSync -Force: pisa lo que tuvieran, tambien un 0). Hace falta porque al
    # marcar OTRA pista -la segunda del mismo idioma, p. ej.- esa no se habia medido nunca.
    $btnSyncDet.Add_Click({
        if ($null -eq $st.Info) { return }   # sin analizar no hay pistas que medir
        & $commitAudio
        $marcadas = @($st.Audio | Where-Object { $_.Keep })
        if ($marcadas.Count -eq 0) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
            $lblMsg.Text = (Get-CvText -Key 'job.sync.ninguna')
            return
        }
        $notas = @()
        $form.Enabled = $false
        $form.Cursor  = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Muted
            $lblMsg.Text = (Get-CvText -Key 'job.sync.midiendo' -Values @($marcadas.Count))
            $lblMsg.Refresh()
            $sel = @{
                File       = $File
                AudioSkip  = [bool]$st.Draft.AudioSkip
                Audio      = $marcadas
                VideoIndex = [int]$st.Draft.VideoIndex   # se mide contra la pista de video ELEGIDA
            }
            $notas = @(Set-CvJobDraftAudioSync -Context $Context -Draft $sel -Info $st.Info -Force)
            & $renderAudio
            & $armAudio
            if ($null -ne $st.EditA) {
                $st.Loading = $true
                try { $txtSync.Text = (Format-CvNumber $st.EditA.Sync) } finally { $st.Loading = $false }
            }
        }
        finally {
            $form.Cursor  = [System.Windows.Forms.Cursors]::Default
            $form.Enabled = $true
        }
        # Despues de validar: $validate reescribe el mensaje y se comeria el resultado de la medida.
        & $validate
        $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Muted
        $lblMsg.Text = $(if ($notas.Count -gt 0) { $notas -join ' | ' } else { Get-CvText -Key 'job.sync.nada' -Values @($marcadas.Count) })
    })

    $lvS.Add_ItemChecked({
        if ($st.Loading -or $st.Closing) { return }
        $i = $_.Item.Index
        if ($i -lt 0 -or $i -ge @($st.Subs).Count) { return }
        $r = @($st.Subs)[$i]
        # Un subtitulo que no se puede leer (codec ilegible) no se puede conservar: se desmarca solo.
        if ($_.Item.Checked -and -not $r.Usable) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
            $lblMsg.Text = (Get-CvText -Key 'job.pista.nocopia' -Values @($r.Index))
            $r.Keep = $false
            & $renderSubs
            return
        }
        $r.Keep = [bool]$_.Item.Checked
        if ($r.Keep -and $r.Empty) {
            # Se deja marcar (con dropEmpty=false es lo normal), pero avisando: una pista sin un solo
            # cue no ensena nada y ademas congela la barra de progreso de ffmpeg.
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
            $lblMsg.Text = (Get-CvText -Key 'job.pista.vacia' -Values @($r.Index))
            return
        }
        & $validate
    })
    $lvS.Add_SelectedIndexChanged({
        if ($st.Loading -or $st.Closing) { return }
        & $armSubs
        $r = $st.EditS
        if ($null -eq $r) { return }
        $st.Loading = $true
        try {
            $chkForced.Checked = [bool]$r.Forced
            $chkSubDef.Checked = [bool]$r.Default
            $txtSubLang.Text   = "$($r.Lang)"
            # Las pistas de IMAGEN (PGS, VobSub) no tienen texto que ensenar -son mapas de bits-, pero
            # SI se pueden SACAR a su formato (.sup / .idx) y abrir con el programa asociado, que es
            # quien las lee (y hace OCR). El boton lo dice: 'Ver texto' o 'Extraer y abrir'.
            $btnSubView.Text    = $(if ($r.IsText) { (Get-CvText -Key 'job.vertexto') } else { (Get-CvText -Key 'job.extraerabrir') })
            $btnSubView.Enabled = $true
            if (-not $r.IsText) {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Muted
                $lblMsg.Text = (Get-CvText -Key 'job.pista.imagen' -Values @($r.Index, $r.Codec, (Get-CvSubtitleFileExt -Codec $r.Codec -Context $Context)))
            }
        } finally { $st.Loading = $false }
    })
    $chkForced.Add_CheckedChanged({
        if ($st.Loading -or $st.Closing) { return }
        $r = & $curS
        if ($null -eq $r) { return }
        $r.Forced = $chkForced.Checked
        & $renderSubs
    })
    $chkSubDef.Add_CheckedChanged({
        if ($st.Loading -or $st.Closing) { return }
        $r = & $curS
        if ($null -eq $r) { return }
        $r.Default = $chkSubDef.Checked
        & $renderSubs
    })
    $txtSubLang.Add_TextChanged({
        if ($st.Loading -or $st.Closing) { return }
        $r = $st.EditS
        if ($null -eq $r) { return }
        $r.Lang = (ConvertTo-CvJobLangCode $txtSubLang.Text)
    })
    $txtSubLang.Add_KeyDown({ if ($_.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $_.SuppressKeyPress = $true; & $commitSubs } })
    $txtSubLang.Add_Leave({ if (-not ($st.Loading -or $st.Closing)) { & $commitSubs } })
    $btnSubPlay.Add_Click({
        $r = & $curS
        if ($null -eq $r) { return }
        $form.Enabled = $false
        try { Show-SubtitlePreview -Context $Context -File $File -SubPos ([int]$r.Pos) -Label (Get-CvText -Key 'jw.lbl.sub' -Values @($r.Index, $r.Lang)) -Duration (Get-MediaDuration $st.Info) }
        catch { $lblMsg.Text = (Get-CvText -Key 'job.noreproducir' -Values @($_.Exception.Message)) }
        finally { $form.Enabled = $true; & $volverAlFrente }
    })
    $btnSubView.Add_Click({
        $r = & $curS
        if ($null -eq $r) { return }
        $form.Enabled = $false
        try {
            if ($r.IsText) {
                # Texto: el visor de siempre (respeta preview.subtitleEditor: ventana / asociado / exe).
                Show-SubtitleContent -Context $Context -File $File -Stream $r.Stream
                return
            }
            # Imagen: se saca el fichero y lo abre Windows con su programa. Aqui se hace paso a paso
            # -en vez de delegar en Show-SubtitleContent- para poder CONTAR que ha pasado en el pie:
            # sus avisos van al log, que con la ventana no se ve.
            $lblHead.Text = (Get-CvText -Key 'job.extrayendo' -Values @($r.Index))
            [System.Windows.Forms.Application]::DoEvents()
            $path = Export-CvSubtitleFile -Context $Context -File $File -Stream $r.Stream
            if ($path -eq '') {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
                $lblMsg.Text = (Get-CvText -Key 'job.extraer.no' -Values @($r.Index, $r.Codec))
            } elseif (-not (Open-CvFileDefault -Path $path)) {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Warn
                $lblMsg.Text = (Get-CvText -Key 'job.abrir.no' -Values @([System.IO.Path]::GetExtension($path), $path))
            } else {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Fore
                $lblMsg.Text = (Get-CvText -Key 'job.abierto' -Values @([System.IO.Path]::GetFileName($path)))
            }
        }
        catch { $lblMsg.Text = (Get-CvText -Key 'job.abrir.fallo' -Values @($_.Exception.Message)) }
        finally {
            $form.Enabled = $true
            & $restoreHead
        }
    })

    # Guardar: lo mismo para 'Guardar job' y 'Guardar y siguiente'. $true si quedo guardado (si no,
    # dice por que abajo y la ventana sigue abierta).
    $saveJob = {
        if (-not $st.Ready) { return $false }   # sin analisis terminado no hay borrador que guardar
        $d = ConvertTo-CvJobDraftFromRows -Draft $st.Draft -AudioRows $st.Audio -SubRows $st.Subs
        $v = Test-CvJobDraft -Draft $d
        if (-not $v.Ok) {
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Error
            $lblMsg.Text = (Get-CvText -Key 'job.msg.error' -Values @((@($v.Errors) -join '; ')))
            return $false
        }
        $lblHead.Text = (Get-CvText -Key 'job.guardando')
        [System.Windows.Forms.Application]::DoEvents()
        # Un fallo al guardar (disco, permisos, el perfil Auto sin poder resolverse) se cuenta abajo y
        # la ventana sigue: sin esto se quedaba 'Guardando...' y la excepcion iba suelta a WinForms.
        try {
            [void](Save-CvJobDraft -Context $Context -Draft $d -Info $st.Info)
        } catch {
            & $restoreHead
            $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Error
            $lblMsg.Text = (Get-CvText -Key 'job.guardar.no' -Values @($_.Exception.Message))
            return $false
        }
        $st.Saved = $true
        return $true
    }
    # Solo vale el ULTIMO valor y que sea $true: un scriptblock devuelve todo lo que emite por el camino.
    $btnSave.Add_Click({ if ((@(& $saveJob))[-1] -eq $true) { $form.Close() } })
    if ($null -ne $btnNext) {
        $btnNext.Add_Click({
            if (-not $btnNext.Enabled) { return }
            if ((@(& $saveJob))[-1] -eq $true) {
                if ($null -ne $Result) { $Result['Next'] = $true }
                $form.Close()
            }
        })
    }
    $btnCancel.Add_Click({ $form.Close() })

    # ---------- Atajos de teclado (el catalogo manda: Get-CvJobShortcuts) ----------
    # KeyPreview: la ventana ve la tecla ANTES que el control con el foco. Se pulsa el BOTON del
    # catalogo (si esta apagado, nada). Las entradas 'Yield' (Esc) se ceden cuando la tecla es de otro:
    # una celda en edicion (cvCellEditor) o un desplegable abierto.
    $escEsDeOtro = {
        if (@($form.Controls.Find('cvCellEditor', $true) | Where-Object { -not $_.IsDisposed }).Count -gt 0) { return $true }
        $pend = New-Object System.Collections.Stack
        $pend.Push($form)
        while ($pend.Count -gt 0) {
            $c = $pend.Pop()
            if ($c -is [System.Windows.Forms.ComboBox] -and $c.DroppedDown) { return $true }
            foreach ($h in $c.Controls) { $pend.Push($h) }
        }
        return $false
    }
    $form.KeyPreview = $true
    $form.Add_KeyDown({
        param($s, $e)
        if ($e.Alt) { return }
        $at = Find-CvQueueShortcut -Key "$($e.KeyCode)" -Ctrl $e.Control -InList $false -Items (Get-CvJobShortcuts)
        if ($null -eq $at) { return }
        if ([bool]$at.Yield -and (@(& $escEsDeOtro))[-1] -eq $true) { return }
        $ctl = @($form.Controls.Find("$($at.Button)", $true))
        $e.SuppressKeyPress = $true
        if ($ctl.Count -ne 1 -or -not $ctl[0].Enabled) { return }
        $ctl[0].PerformClick()
    })
    # Y que se sepan: cada boton con atajo lo dice en su ayuda emergente (como en la cola).
    foreach ($at in (Get-CvJobShortcuts)) {
        $ctl = @($form.Controls.Find("$($at.Button)", $true))
        if ($ctl.Count -ne 1) { continue }
        $tipAhora = "$($tipHead.GetToolTip($ctl[0]))"
        if ($tipAhora -notmatch [regex]::Escape("$($at.Label)")) {
            $tipHead.SetToolTip($ctl[0], (Get-CvText -Key 'cola.atajo.tip' -Values @($tipAhora, "$($at.Label)")))
        }
    }

    # La cabecera de cuando se termino de analizar (con los MOTIVOS de revision, si los hay): ver un
    # subtitulo o escanear bordes la cambian mientras trabajan, y al acabar ponian el texto de serie,
    # que borraba por que se habia parado el archivo.
    $restoreHead = {
        $lblHead.Text = if ("$($st.Head)" -ne '') { "$($st.Head)" } else { (Get-CvText -Key 'job.preparando' -Values @($Name)) }
    }

    # ---------- Analisis (con la ventana YA abierta) ----------
    $say = {
        param([string]$Text)
        $lblHead.Text = $Text
        [System.Windows.Forms.Application]::DoEvents()
        # Si se ha cerrado la ventana mientras tanto (el DoEvents de arriba deja pulsar Cancelar o la
        # X), el analisis se corta AQUI, en el siguiente paso: antes seguia hasta el final -minutos con
        # un MKV grande- y encima lanzaba el reproductor del recorte para una ventana ya cerrada.
        if ($st.Closing) { throw $st.Abort }
    }
    # BORDES SEGUN EL PERFIL, lo mismo que hace la consola al preparar (Invoke-VideoAsk) y el
    # recorrido de 'Preparar pendientes' (Get-CvJobAutoPlan). Sin esto, abrir el job de UNO EN UNO con
    # un perfil AUTO-BORDE dejaba el recorte VACIO: la deteccion solo corria en el recorrido, y aqui
    # habia que acordarse de pulsar 'Detectar bordes' a mano.
    #   - 'auto'  -> pre-escaneo rapido y decide Resolve-CvCropAutoDecision (la misma funcion que la
    #                consola); si sale ambiguo se PROPONE el mas votado y se dice que se revise.
    #   - 'true'  -> escaneo completo y se propone el mas votado (la consola tambien lo confirma).
    #   - prefijo '_' en el nombre -> fuerza la deteccion, como en consola.
    # El escaneo no depende del perfil, asi que se guarda y cambiar de perfil no vuelve a escanear.
    $autoCrop = {
        param($Prof)
        $st.CropNote = ''
        if ($null -eq $st.Draft -or $null -eq $st.Info -or [bool]$st.Draft.VideoSkip) { return }
        $dbv   = "$($Prof.DetectBorder)".ToLower()
        $force = "$Name".StartsWith('_')
        $on    = ($dbv -eq 'true') -or $force
        $auto  = ($dbv -eq 'auto') -and -not $force
        if (-not ($on -or $auto)) {
            # Un perfil SIN deteccion: el recorte que puso la deteccion de otro perfil se quita (la
            # consola con este perfil no recortaria). Uno tecleado o elegido a mano se respeta.
            if ("$($st.CropAuto)" -ne '' -and "$($st.Draft.Crop)" -eq "$($st.CropAuto)") {
                $st.Draft.Crop = ''
                $st.CropAsk    = $false
                $st.CropAuto   = ''
                & $reResize
            }
            return
        }
        $kind = if ($auto) { 'auto' } else { 'full' }
        try {
            if ($null -eq $st.CropScan -or $st.CropKind -ne $kind) {
                & $say $(if ($auto) { (Get-CvText -Key 'job.paso.prescan') } else { (Get-CvText -Key 'job.paso.bordes') })
                $st.CropScan = $(if ($auto) {
                    Get-CvJobCropCandidates -Context $Context -Info $st.Info -Index ([int]$st.Draft.VideoIndex) `
                        -Duration ([int]$Context.BorderAutoDuration) -Samples ([int]$Context.BorderAutoSamples) -Quick
                } else {
                    Get-CvJobCropCandidates -Context $Context -Info $st.Info -Index ([int]$st.Draft.VideoIndex)
                })
                $st.CropKind = $kind
            }
            $c  = $st.CropScan
            $vs = @(Get-VideoStreams -Info $st.Info | Where-Object { [int]$_.index -eq [int]$st.Draft.VideoIndex })
            $vw = if ($vs.Count -gt 0) { [int]$vs[0].width }  else { 0 }
            $vh = if ($vs.Count -gt 0) { [int]$vs[0].height } else { 0 }
            if ($auto) {
                $dec = Resolve-CvCropAutoDecision -Groups @($c.Groups) -Width $vw -Height $vh `
                    -MinCropPct ([double]$Context.BorderMinCropPct) -MaxCropPct ([int]$Context.BorderAutoMaxCropPct)
                switch ("$($dec.Decision)") {
                    'crop'   { $st.Draft.Crop = "$($dec.Crop)"; $st.CropNote = "$($dec.Reason)" }
                    'manual' { $st.Draft.Crop = "$($dec.Crop)"; $st.CropNote = (Get-CvText -Key 'job.recorte.votado' -Values @($dec.Reason)); $st.CropAsk = $true }
                    default  { $st.Draft.Crop = ''; $st.CropNote = "$($dec.Reason)" }
                }
            } elseif (@($c.Groups).Count -gt 0) {
                $st.CropAsk = $true   # detectBorder 'true' o '_': la consola lo confirma con preview
                $st.CropPct = [int]$c.TopPct
                $st.Draft.Crop = "$($c.Top)"
                $st.CropNote = (Get-CvText -Key 'job.recorte.prop' -Values @(
                    $c.Top, $c.TopPct, $(if ($c.Reliable) { '' } else { (Get-CvText -Key 'job.recorte.nofiable') })))
            } else {
                $st.Draft.Crop = ''
                $st.CropNote = (Get-CvText -Key 'job.recorte.sinbordes')
            }
            $st.CropAuto = "$($st.Draft.Crop)"   # lo puso la deteccion (ver el caso sin deteccion, arriba)
            & $reResize
        } catch {
            # Cerrar la ventana a mitad (lo que lanza $say) no es un fallo del recorte: se deja pasar
            # para que el analisis se corte de verdad, en vez de seguir con el paso siguiente.
            if ("$($_.Exception.Message)" -eq "$($st.Abort)") { throw }
            $st.CropNote = (Get-CvText -Key 'job.recorte.fallo' -Values @($_.Exception.Message))
        }
    }

    # Mientras se analiza, lo que depende del analisis esta APAGADO: los botones de video (detectar
    # bordes, ver original, ver recorte), el perfil y las listas trabajaban sobre un borrador que aun no
    # existia, y lanzaban trabajo pesado DENTRO del analisis. Se encienden al terminar ($st.Ready).
    $contenido = @($topBar, $gbV, $gbA, $gbS)
    $analyze = {
        foreach ($c in $contenido) { $c.Enabled = $false }
        try {
            if ($null -eq $st.Info) {
                & $say (Get-CvText -Key 'job.paso.leer' -Values @($Name))
                $st.Info = Get-MediaInfo -Context $Context -File $File
            }
            if ($null -eq $st.Info) {
                $lblHead.Text = (Get-CvText -Key 'job.noleido')
                $bar.Visible  = $false
                return
            }
            # Ya hay duracion: el inicio del escaneo, el de su tipo (salvo que se haya tecleado otro).
            if ("$($txtScanIni.Text)" -eq "$($st.ScanIniDefault)") {
                $st.ScanIniDefault = "$([int](Resolve-CvBorderZone -Context $Context -VideoDuration (& $durVideo)).Head)"
                $txtScanIni.Text = $st.ScanIniDefault
            }
            & $say (Get-CvText -Key 'job.paso.perfiles')
            $st.ProfOpts = @(Get-CvJobProfileOptions -Context $Context)
            & $say (Get-CvText -Key 'job.paso.video')
            $st.VidOpts  = @(Get-CvJobVideoOptions -Context $Context -Info $st.Info)
            & $say (Get-CvText -Key 'job.paso.audio')
            $audOpts     = @(Get-CvJobAudioOptions -Context $Context -Info $st.Info)
            # Donde EMPIEZA cada pista (todas, cualquier idioma): la columna 'Empieza (s)'.
            & $say (Get-CvText -Key 'job.paso.inicio')
            $st.AudioStarts = Get-CvAudioStartOffsets -Context $Context -File $File -Info $st.Info
            # Este es el paso que puede tardar de verdad: sin el tag NUMBER_OF_FRAMES, contar los cues
            # demultiplexa el fichero entero por cada pista. Por eso se avisa de que puede tardar.
            & $say (Get-CvText -Key 'job.paso.subs')
            # Lo que ya se conto (el analisis de Preparar, o el job que se edita) no se vuelve a
            # contar: se siembra la cache de recuentos (Set-CvSubtitleCueCache).
            try {
                $sabidas = $null
                if ($null -ne $st.Draft -and $st.Draft.PSObject.Properties['SubCues']) { $sabidas = $st.Draft.SubCues }
                elseif (Test-CvJob -Context $Context -Name $Name) {
                    $st.Leido = Read-CvJobDraft -Context $Context -Name $Name   # se reutiliza abajo
                    $sabidas = $st.Leido.SubCues
                }
                if ($null -ne $sabidas) { [void](Set-CvSubtitleCueCache -File $File -Counts $sabidas) }
            } catch { }
            $subOpts     = @(Get-CvJobSubtitleOptions -Context $Context -Info $st.Info)

            if ($null -eq $st.Draft) {
                & $say (Get-CvText -Key 'job.paso.propuesta')
                if (Test-CvJob -Context $Context -Name $Name) {
                    $st.Draft = if ($null -ne $st.Leido) { $st.Leido } else { Read-CvJobDraft -Context $Context -Name $Name }
                } else {
                    $base = $st.BaseProf
                    if ($null -eq $base) {
                        $auto = @($st.ProfOpts | Where-Object { $_.IsAuto })
                        $base = if ($auto.Count -gt 0) { $auto[0].Prof } else { $st.ProfOpts[0].Prof }
                    }
                    $st.Draft = New-CvJobDraft -Context $Context -Prof $base -Info $st.Info -File $File
                    $st.AutoResize = "$($st.Draft.Resize)"
                    # Job NUEVO: si el perfil pide bordes, se detectan AHORA (con la barra en marcha),
                    # no se deja el recorte vacio. Un job que YA existe trae su recorte congelado y no
                    # se toca: eso se decidio al prepararlo.
                    & $autoCrop $st.Draft.Prof
                    # Y la sincronia del audio, igual que en consola (se aplica y se cuenta abajo).
                    $st.SyncNotes = @(Set-CvJobDraftAudioSync -Context $Context -Draft $st.Draft -Info $st.Info -OnStep $say -AbortMessage "$($st.Abort)")
                }
            }
            # Un job que ya existe (o el borrador de Preparar): su escalado cuenta como automatico si es
            # el que sale del perfil para su recorte; si no, se escribio a mano y se respeta.
            if ($null -eq $st.AutoResize) { $st.AutoResize = "$(& $calcResize)" }
            # Un job de antes con el escalado MAL calculado (amplia la imagen aunque el perfil diga
            # 'solo reducir', Test-CvJobResizeEnlarges): no lo pudo escribir nadie a mano a proposito
            # y no se respeta como tal. Se pone el bueno y se dice (hay que guardar para que valga).
            $voE = @(@($st.VidOpts) | Where-Object { [int]$_.Index -eq [int]$st.Draft.VideoIndex })
            if ($voE.Count -gt 0 -and (Test-CvJobResizeEnlarges -Prof $st.Draft.Prof -Width ([int]$voE[0].Width) -Height ([int]$voE[0].Height) `
                    -Sar "$($voE[0].Sar)" -Crop "$($st.Draft.Crop)" -Resize "$($st.Draft.Resize)" -Anamorphic "$($Context.Anamorphic)")) {
                $viejo = "$($st.Draft.Resize)"
                $bueno = "$(& $calcResize)"
                $st.Draft.Resize = $bueno
                $st.AutoResize   = $bueno
                $st.ResizeNote   = (Get-CvText -Key 'job.escalado.corregido' -Values @($viejo, $(if ($bueno -ne '') { $bueno } else { (Get-CvText -Key 'job.escalado.ninguno') })))
            }
            $st.Audio = @(Get-CvJobAudioRows -Options $audOpts -Tracks $st.Draft.Audio -Starts $st.AudioStarts)
            $st.Subs  = @(Get-CvJobSubRows  -Options $subOpts -Selected $st.Draft.Subtitles)

            # El perfil del job puede NO estar en el catalogo: 'Auto' se guarda YA RESUELTO al mejor
            # encoder de este equipo (p. ej. av1/M10/CRF30), y un perfil de config.json puede haberse
            # editado despues. Si no casa con ninguna entrada, se anade la SUYA -la primera- en vez de
            # caer en el indice 0: si no, el desplegable ensenaba el primero del catalogo (COPY) y
            # guardar convertia el job a copy sin querer.
            $lblProf = Format-CvProfileLabel -Prof $st.Draft.Prof
            $i = -1
            for ($k = 0; $k -lt @($st.ProfOpts).Count; $k++) {
                if ((Format-CvProfileLabel -Prof @($st.ProfOpts)[$k].Prof) -eq $lblProf) { $i = $k; break }
            }
            if ($i -lt 0) {
                $own = [pscustomobject]@{
                    Key    = 'job'
                    Text   = (Get-CvText -Key 'job.prof.este' -Values @($lblProf))
                    Group  = 'job'
                    Prof   = $st.Draft.Prof
                    IsAuto = $false
                }
                $st.ProfOpts = @(@($own) + @($st.ProfOpts))
                $i = 0
            }

            # Rellenar los controles (todo bajo Loading: no son ediciones del usuario).
            $st.Loading = $true
            try {
                $cmbProf.Items.Clear()
                foreach ($p in @($st.ProfOpts)) {
                    $tag = switch ($p.Group) {
                        'config.json' { '[config] ' }
                        'job'         { '' }
                        default       { '' }
                    }
                    [void]$cmbProf.Items.Add(("{0}{1}" -f $tag, $p.Text))
                }
                if ($cmbProf.Items.Count -gt 0) { $cmbProf.SelectedIndex = $i }
                $cmbVid.Items.Clear()
                foreach ($v in @($st.VidOpts)) { [void]$cmbVid.Items.Add($v.Text) }
                if ($cmbVid.Items.Count -eq 0) { [void]$cmbVid.Items.Add((Get-CvText -Key 'job.sinvideo')) }
            } finally { $st.Loading = $false }

            $cmbProf.Enabled = $true
            $btnTuneProf.Enabled = $true
            & $syncVideoControls
            & $buildAudio
            & $buildSubs
            & $compactLists
            # Sin fila marcada todavia: los campos de las dos barras arrancan apagados (ver $armAudio).
            & $armAudio
            & $armSubs
            $st.Ready = $true
            foreach ($c in $contenido) { $c.Enabled = $true }
            & $validate
            # Lo que se ha decidido solo -bordes y sincronia- manda sobre el 'listo para guardar' de
            # $validate: es informacion nueva que el usuario no ha pedido y tiene que ver.
            $avisos = @()
            if ("$($st.CropNote)" -ne '') { $avisos += "$($st.CropNote)" }
            if ("$($st.ResizeNote)" -ne '') { $avisos += "$($st.ResizeNote)" }
            foreach ($n in @($st.SyncNotes)) { if ("$n" -ne '') { $avisos += "$n" } }
            if ($avisos.Count -gt 0) {
                $lblMsg.ForeColor = (Get-CvGuiCurrentPalette).Fore
                $lblMsg.Text = ($avisos -join '   |   ')
            }

            # Cabecera: por que se ha parado a preguntar (si venimos del recorrido) o el nombre.
            $bar.Visible = $false
            $rs = @($Reasons)
            if ($rs.Count -gt 0) {
                # Por ROL y no con un color a pelo: DarkBlue sobre el fondo oscuro no se lee.
                [void](Set-CvGuiRole -Control $lblHead -Role 'warn')
                $lblHead.Text = (Get-CvText -Key 'job.revisa' -Values @(($rs -join '  |  ')))
                # Y entero en la ayuda emergente, uno por linea: en la cabecera caben dos lineas.
                $tipHead.SetToolTip($lblHead, ($rs -join [Environment]::NewLine))
            } else {
                $lblHead.Text = (Get-CvText -Key 'job.preparando' -Values @($Name))
            }
            $st.Head = "$($lblHead.Text)"   # lo que vuelve a la cabecera tras escanear bordes o ver un subtitulo

            # Si se ha parado a CONFIRMAR UN RECORTE, lo mismo que la consola en ese punto: ensenar el
            # ORIGINAL y luego CON EL RECORTE antes de preguntar (gui.previewCropOnAsk). Una sola vez:
            # cambiar despues de perfil no vuelve a lanzar el reproductor. Sin recorte que proponer no
            # hay nada que comparar.
            if ($st.CropAsk -and -not $st.CropPlayed -and -not $st.Closing -and [bool]$Context.GuiPreviewCropOnAsk -and "$($st.Draft.Crop)" -ne '') {
                $st.CropPlayed = $true
                $form.Refresh()        # la ventana, ya pintada detras del reproductor
                & $playVideo ''
                & $playVideo "$($st.Draft.Crop)"
            }
            # Si ese recorte lo ven TODOS los puntos (gui.focusSaveCropPct) y no hay nada mas que
            # revisar en este archivo, el foco a 'Guardar job': lo normal es que lo des por bueno, y
            # asi basta con Intro. Con otra pregunta pendiente (el audio, una pista...) no: guardar de
            # un Intro seria saltarsela.
            $minPct = [int]$Context.GuiFocusSaveCropPct
            if ($st.CropAsk -and $minPct -gt 0 -and [int]$st.CropPct -ge $minPct -and @($Reasons).Count -le 1 -and $btnSave.Enabled) {
                $form.ActiveControl = $btnSave
                [void]$btnSave.Focus()
            }
        } catch {
            # Cerrada a mitad: no es un error, es que ya no hace falta.
            if ("$($_.Exception.Message)" -eq "$($st.Abort)") { return }
            $bar.Visible = $false
            $lblHead.ForeColor = (Get-CvGuiCurrentPalette).Error
            $lblHead.Text = (Get-CvText -Key 'job.error.analizar' -Values @($_.Exception.Message))
        }
    }

    # El analisis arranca con la ventana YA visible (Shown), no antes: asi no hay espera a ciegas.
    $form.Add_Shown({ & $analyze })
    $form.Add_FormClosing({ $st.Closing = $true })

    # Tema de la SESION (lo fija el lanzador con lo que diga la config, y lo cambia el boton
    # "Tema" de la cola): asi una ventana que se abre DESPUES de cambiarlo sale ya con el nuevo.
    [void](Set-CvGuiTheme -Form $form)
    [void]$form.ShowDialog()
    $form.Dispose()
    return [bool]$st.Saved
}

Export-ModuleMember -Function *
