<#
    form\GuiConvertWindow.psm1 - VENTANA de la cola de conversion.

    El panel de mando de lo que antes eran varias consolas negras: una sola ventana con todos los
    archivos de Original\, en que estado esta cada uno, que worker lo esta codificando y por donde
    va, mas el log en vivo. Desde aqui se arrancan y se paran los workers, se preparan los jobs y se
    editan (de uno en uno o en bloque).

    La ventana NO codifica: WinForms es de un solo hilo y se quedaria congelada durante horas. Cada
    worker es un proceso aparte (Convert.ps1 -WorkerOnly -Unattended, ver Start-CvConvertWorker),
    igual que setup-gui lanza 'setup.ps1 -Task ...'. Aqui solo se MIRA y se manda.

    Los DATOS salen de lib\WorkerCore.psm1 y lo que se puede decidir sin pintar nada -las filas, el
    refresco, el seguimiento del archivo en curso, que botones se encienden- de lib\GuiConvert.psm1,
    que se prueba sin abrir ventana. La barra de progreso es la MISMA que pinta la consola
    (Get-CvProgressBar), asi que las dos caras se ven igual.

    Requiere hilo STA, lo normal en powershell.exe. Fail-soft: sin GUI devuelve $false y el llamador
    remite a Convert.cmd (la consola de siempre hace lo mismo).
#>

function Show-CvConvertWindow {
    <#
        Ventana de la cola. Devuelve $true si llego a abrirse, $false si no hay GUI/STA.

        Lo que hace cada boton:
          Iniciar        - comprueba que se puede trabajar desatendido (Test-CvConvertReady: lo unico
                           que Convert.ps1 pregunta al arrancar es la descarga de ffmpeg) y abre N
                           workers, sin pasar de los archivos que hay en cola.
          Parar          - parada ORDENADA (Set-CvWorkerStop): cada worker termina el archivo que
                           tenga y no coge mas. Es la forma buena de parar.
          Cancelar ahora - corta en seco los workers (y su ffmpeg). Deja bloqueo y temporales, que se
                           limpian solos/desde setup; por eso pide confirmacion.
          Preparar       - abre Convert.cmd en consola: las preguntas de PREPARAR siguen siendo cosa
                           de la consola (esta ventana es la fase de CODIFICAR).
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Root,
        [string]$CfgPath = '',
        [string]$CfgName = 'config.json',
        [string]$CurrentLog = '',
        # Evento con nombre por el que OTRO arranque de la cola le pide a esta que salga al frente
        # (Request-CvQueueInstance, gui.singleInstance). Sin el, no se mira nada.
        $Activation = $null,
        # Pantalla de arranque (Start-CvSplashWindow) que se quita en cuanto la lista esta pintada.
        $Splash = $null
    )
    if (-not (Initialize-CvGui)) { return $false }

    $form = New-Object System.Windows.Forms.Form
    $form.Text          = (Get-CvText -Key 'cola.tit' -Values @($Context.AppName, $Context.Version, $CfgName))
    $form.StartPosition = 'CenterScreen'
    $form.MinimumSize   = New-Object System.Drawing.Size(860, 560)

    # Como quedo la ultima vez (config gui.rememberLayout): tamano, maximizada, reparto del divisor y
    # anchos de columna. Sin nada apuntado -o con gui.rememberLayout en false- manda la config.
    $lay = $null
    if ([bool]$Context.GuiRemember) { $lay = Get-CvGuiLayout -Context $Context -Key 'cola' }
    $scr = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $sz  = Resolve-CvGuiWindowSize -Layout $lay `
        -DefaultWidth ([int]$Context.GuiQueueWidth) -DefaultHeight ([int]$Context.GuiQueueHeight) `
        -MinWidth $form.MinimumSize.Width -MinHeight $form.MinimumSize.Height `
        -MaxWidth $scr.Width -MaxHeight $scr.Height
    $form.Size = New-Object System.Drawing.Size([int]$sz.Width, [int]$sz.Height)
    if ([bool]$sz.Maximized) { $form.WindowState = 'Maximized' }

    # Rejilla: barra de botones / lista / resumen / log. Con posiciones absolutas o Dock los controles
    # se salen al redimensionar (ya paso en el editor de configuracion): aqui todo va en la rejilla.
    $grid = New-Object System.Windows.Forms.TableLayoutPanel
    $grid.Dock        = 'Fill'
    # Menos margen ARRIBA que a los lados: la barra no necesita aire por encima (el borde de la
    # ventana ya separa) y cada pixel de ahi es alto que se le quita a la lista.
    $grid.Padding     = New-Object System.Windows.Forms.Padding(8, 3, 8, 8)
    $grid.ColumnCount = 1
    $grid.RowCount    = 2
    [void]$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 34)))
    [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $form.Controls.Add($grid)

    # Divisor ARRASTRABLE: arriba la cola (+ el resumen de una linea), abajo las pestanas. Asi cada
    # uno reparte el alto como quiera -un resumen largo pide sitio, y mirar la cola entera tambien-.
    # OJO: SplitterDistance y los minimos se fijan en Shown, no aqui: antes de que el control tenga
    # tamano real, asignarlos lanza excepcion o se recalculan solos (ya paso en el editor de config).
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock        = 'Fill'
    $split.Orientation = 'Horizontal'
    $split.Name        = 'cvSplit'
    # El agarre del divisor (sin el no se descubre que se puede arrastrar), en Gui.psm1 porque lo
    # usan las dos ventanas que reparten sitio.
    [void](Set-CvGuiSplitGrip -Split $split -Tooltip (Get-CvText -Key 'cola.grip'))
    $grid.Controls.Add($split, 0, 1)

    # Arriba: la lista y, pegada debajo, la linea de totales.
    $topGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $topGrid.Dock        = 'Fill'
    $topGrid.ColumnCount = 1
    $topGrid.RowCount    = 2
    [void]$topGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$topGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$topGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 26)))
    $split.Panel1.Controls.Add($topGrid)

    # ---- Barra superior ----
    # Barra de herramientas: botones PLANOS con icono (New-CvGuiIcon los dibuja, no hay ficheros) y
    # con tooltip, agrupados por lo que hacen: marcha / preparacion / vista.
    # La barra es SOLO acciones, en grupos separados por una linea. Los ajustes de ejecucion
    # (workers, ver consolas) NO estan aqui: viven en la pestana 'Opciones' de abajo, con el resumen
    # y el log. En la barra se salian de la ventana y ademas no son acciones.
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock          = 'Fill'
    $bar.FlowDirection = 'LeftToRight'
    $bar.WrapContents  = $false
    $grid.Controls.Add($bar, 0, 0)

    $tipBar = New-Object System.Windows.Forms.ToolTip
    [void](Register-CvGuiDisposeWith -Control $form -Object $tipBar)
    $tipBar.AutoPopDelay = 10000

    # Separador vertical entre grupos de botones (lo que en una barra de verdad es la linea gris).
    $mkSep = { $bar.Controls.Add((New-CvGuiSeparator)) }

    $numW = New-Object System.Windows.Forms.NumericUpDown
    $numW.Minimum = 1
    $numW.Maximum = 16
    $numW.Width   = 50
    $numW.Name    = 'cvWorkers'
    # Por defecto, los que diga la configuracion (behavior.workers), igual que la pregunta de consola.
    $defW = [int]$Context.Workers
    $numW.Value   = [Math]::Min(16, [Math]::Max(1, $(if ($defW -gt 0) { $defW } else { 1 })))

    $mkBtn = {
        param([string]$Text, [int]$Width, [string]$Name, [string]$Icon = '', [string]$Tip = '', [int]$Gap = 3)
        $b = New-Object System.Windows.Forms.Button
        $b.Text   = $Text
        # AUTO-TAMANO, no un ancho fijo: con el icono delante y otra fuente o DPI, un ancho a ojo
        # corta el texto (paso con el boton de contar lineas) y ademas empuja fuera de la barra lo
        # que va al final. -Width queda como suelo para que los botones no bailen de tamano.
        $b.AutoSize     = $true
        $b.AutoSizeMode = 'GrowAndShrink'
        $b.MinimumSize  = New-Object System.Drawing.Size($Width, 28)
        $b.Height = 28
        $b.Margin = New-Object System.Windows.Forms.Padding($Gap, 2, 3, 2)
        # Plano y sin borde: barra de herramientas, no formulario. El realce al pasar por encima lo
        # pone Windows, asi que se sigue viendo que son botones.
        $b.FlatStyle = 'Flat'
        $b.FlatAppearance.BorderSize = 0
        $b.TextImageRelation = 'ImageBeforeText'
        $b.ImageAlign        = 'MiddleLeft'
        $b.TextAlign         = 'MiddleLeft'
        $b.Padding           = New-Object System.Windows.Forms.Padding(4, 0, 6, 0)
        # Solo icono (sin texto): centrado y sin el hueco que deja sitio al texto.
        if ("$Text" -eq '') {
            $b.ImageAlign = 'MiddleCenter'
            $b.Padding    = New-Object System.Windows.Forms.Padding(0)
        }
        if ($Icon) {
            $img = New-CvGuiIcon -Kind $Icon
            if ($null -ne $img) { $b.Image = $img }
        }
        if ($Name) { $b.Name = $Name }
        if ($Tip)  { $tipBar.SetToolTip($b, $Tip) }
        $bar.Controls.Add($b)
        return $b
    }
    # GRUPO 1 - TODA la cola: arrancar, parar al acabar lo que esta en marcha, o cortarlo todo ya.
    $btnStart   = & $mkBtn (Get-CvText -Key 'cola.btn.iniciar')   90 'cvStart' 'play'   (Get-CvText -Key 'cola.tip.iniciar') 8
    $btnStop    = & $mkBtn (Get-CvText -Key 'cola.btn.parar')     80 'cvStop'  'stop'   (Get-CvText -Key 'cola.tip.parar')
    $btnKill    = & $mkBtn (Get-CvText -Key 'cola.btn.cancelar') 110 'cvKill'  'cancel' (Get-CvText -Key 'cola.tip.cancelar')
    & $mkSep
    # GRUPO 2 - el ARCHIVO MARCADO (o los marcados). Antes parar uno o quitarlo de la cola solo estaba
    # en el boton derecho, y no se encontraba. Sin rotulo (ocupaba sitio y la fila marcada ya se ve en
    # la lista); los botones hacen lo mismo que sus opciones del menu (PerformClick), con su
    # confirmacion y sus comprobaciones.
    $btnEdit    = & $mkBtn (Get-CvText -Key 'cola.btn.editar')    80 'cvPrepareGui' 'edit'   (Get-CvText -Key 'cola.tip.editar')
    $btnKillOne = & $mkBtn (Get-CvText -Key 'cola.btn.pararuno')  80 'cvKillOne'    'stop'   (Get-CvText -Key 'cola.tip.pararuno')
    $btnDropOne = & $mkBtn (Get-CvText -Key 'cola.btn.quitar')   110 'cvDropOne'    'remove' (Get-CvText -Key 'cola.tip.quitar')
    & $mkSep
    # GRUPO 3 - preparar lo que llegue nuevo.
    $btnPrepAll = & $mkBtn (Get-CvText -Key 'cola.btn.preparar') 160 'cvPrepareAll' 'prepare' (Get-CvText -Key 'cola.tip.preparar')
    & $mkSep
    # GRUPO 4 - carpetas y vista: SOLO icono (el nombre y el atajo van en su ayuda emergente). Con texto,
    # la barra no cabia en la ventana, que es donde se quedaban fuera los ultimos botones.
    $btnDirIn   = & $mkBtn '' 32 'cvDirOriginal'   'folder'  (Get-CvText -Key 'cola.tip.original')
    $btnDirOut  = & $mkBtn '' 32 'cvDirConvertido' 'output'  (Get-CvText -Key 'cola.tip.convertido')
    $btnRefresh = & $mkBtn '' 32 'cvRefresh'       'refresh' (Get-CvText -Key 'cola.tip.actualizar')
    $btnTheme   = & $mkBtn '' 32 'cvTheme'         'theme'   (Get-CvText -Key 'cola.tip.tema')
    & $mkSep
    # GRUPO 5 - lo que vive en setup, sin tener que ir a buscarlo (fase A7): la configuracion y las
    # herramientas. Abren la ventana de setup en SU proceso, ya en esa seccion, sobre este mismo
    # config; la cola sigue a lo suyo mientras tanto.
    $btnCfg     = & $mkBtn '' 32 'cvSetupConfig'   'options' (Get-CvText -Key 'cola.tip.config')
    $btnTools   = & $mkBtn '' 32 'cvSetupTools'    'tools'   (Get-CvText -Key 'cola.tip.herr')

    $chkCon = New-Object System.Windows.Forms.CheckBox
    $chkCon.Text     = (Get-CvText -Key 'cola.consolas')
    $chkCon.AutoSize = $true
    $chkCon.Margin   = New-Object System.Windows.Forms.Padding(0, 4, 0, 2)
    $chkCon.Name     = 'cvShowConsoles'

    # (Los ajustes -workers y ver consolas- se colocan mas abajo, en la pestana 'Opciones'.)

    # ---- Lista de la cola ----
    $lv = New-Object System.Windows.Forms.ListView
    $lv.Dock          = 'Fill'
    $lv.View          = 'Details'
    $lv.FullRowSelect = $true
    $lv.GridLines     = $true
    $lv.HideSelection = $false
    $lv.MultiSelect   = $true    # acciones en bloque: quitar varios jobs, liberar varios bloqueos...
    $lv.Font          = (New-CvGuiFont 9)   # monoespaciada: la barra de progreso se pinta con bloques
    $lv.Name          = 'cvQueue'
    # Las columnas salen del CATALOGO (Get-CvQueueColumns) y la de PROGRESO -la que se estira con la
    # ventana, ver $fitCols- se busca por su Key: anadir una columna delante ya no puede descuadrar
    # a quien la maneja por su numero.
    $cols  = Get-CvQueueColumns
    $iProg = Get-CvGuiCatalogIndex -Items $cols -Key 'prog'
    [void](Add-CvGuiListColumns -List $lv -Columns $cols)
    [void](Set-CvGuiDoubleBuffered -Control $lv)   # sin esto, el refresco de cada segundo parpadea
    $topGrid.Controls.Add($lv, 0, 0)

    $lblTot = New-Object System.Windows.Forms.Label
    $lblTot.Dock      = 'Fill'
    $lblTot.TextAlign = 'MiddleLeft'
    $lblTot.Name      = 'cvTotals'
    $topGrid.Controls.Add($lblTot, 0, 1)

    # ---- Zona de abajo: pestanas (log del worker / resumen del archivo elegido) ----
    # Pestanas PROPIAS (New-CvGuiTabs): el TabControl de WinForms pinta su tira y su marco en claro
    # pase lo que pase, y en oscuro eso era un recuadro blanco alrededor del contenido.
    $tabs = New-CvGuiTabs -Name 'cvTabs'
    $split.Panel2.Controls.Add($tabs)

    # El RESUMEN va primero y es el que sale al abrir: al marcar un archivo, lo primero que se quiere
    # saber es que se le va a hacer. El log queda detras, para cuando ya esta codificando.
    $tabSum = Add-CvGuiTab -Tabs $tabs -Text (Get-CvText -Key 'cola.tab.resumen') -Padding 4
    $tabLog = Add-CvGuiTab -Tabs $tabs -Text (Get-CvText -Key 'cola.tab.log') -Padding 4
    # Ajustes de ESTA sesion: no son acciones, asi que no van en la barra. Aqui abajo estan a mano
    # (y no se salen de la ventana, que es lo que pasaba con el desplegable de la barra).
    $tabOpt = Add-CvGuiTab -Tabs $tabs -Text (Get-CvText -Key 'cola.tab.opciones') -Padding 10

    $optFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $optFlow.Dock          = 'Fill'
    $optFlow.FlowDirection = 'TopDown'
    $optFlow.WrapContents  = $false
    $tabOpt.Controls.Add($optFlow)

    $rowW = New-Object System.Windows.Forms.FlowLayoutPanel
    $rowW.FlowDirection = 'LeftToRight'
    $rowW.WrapContents  = $false
    $rowW.AutoSize      = $true
    $rowW.Margin        = New-Object System.Windows.Forms.Padding(0, 0, 0, 2)
    $optFlow.Controls.Add($rowW)

    $lblW = New-Object System.Windows.Forms.Label
    $lblW.Text     = (Get-CvText -Key 'cola.opt.workers')
    $lblW.AutoSize = $true
    $lblW.Margin   = New-Object System.Windows.Forms.Padding(0, 6, 8, 3)
    $rowW.Controls.Add($lblW)
    $rowW.Controls.Add($numW)

    $lblWHelp = New-Object System.Windows.Forms.Label
    $lblWHelp.Text      = (Get-CvText -Key 'cola.opt.workers.h')
    $lblWHelp.Name      = 'cvWorkersHelp'
    [void](Set-CvGuiRole -Control $lblWHelp -Role 'muted')   # con ROL: el tema lo respeta (un ForeColor suelto lo pisaba)
    $lblWHelp.Margin    = New-Object System.Windows.Forms.Padding(2, 0, 0, 12)
    $optFlow.Controls.Add($lblWHelp)
    [void](Set-CvGuiWrapLabel -Label $lblWHelp -Container $optFlow)

    $optFlow.Controls.Add($chkCon)

    $lblCHelp = New-Object System.Windows.Forms.Label
    $lblCHelp.Text      = (Get-CvText -Key 'cola.opt.consolas.h')
    $lblCHelp.Name      = 'cvConsolesHelp'
    [void](Set-CvGuiRole -Control $lblCHelp -Role 'muted')   # con ROL: el tema lo respeta (un ForeColor suelto lo pisaba)
    $lblCHelp.Margin    = New-Object System.Windows.Forms.Padding(2, 0, 0, 12)
    $optFlow.Controls.Add($lblCHelp)
    [void](Set-CvGuiWrapLabel -Label $lblCHelp -Container $optFlow)

    # Recodificar no siempre compensa. Esto es el valor de PARTIDA: cada archivo se lo lleva
    # congelado en su job (y ahi se puede cambiar, uno a uno o en bloque).
    $chkKeep = New-Object System.Windows.Forms.CheckBox
    $chkKeep.Text     = (Get-CvText -Key 'job.keeporiginal')
    $chkKeep.AutoSize = $true
    $chkKeep.Checked  = [bool]$Context.KeepOriginal
    $chkKeep.Name     = 'cvKeepOriginal'
    $optFlow.Controls.Add($chkKeep)

    $lblKHelp = New-Object System.Windows.Forms.Label
    $lblKHelp.Text      = (Get-CvText -Key 'cola.opt.keep.h')
    $lblKHelp.Name      = 'cvKeepHelp'
    [void](Set-CvGuiRole -Control $lblKHelp -Role 'muted')   # con ROL: el tema lo respeta (un ForeColor suelto lo pisaba)
    $lblKHelp.Margin    = New-Object System.Windows.Forms.Padding(2, 0, 0, 0)
    $optFlow.Controls.Add($lblKHelp)
    [void](Set-CvGuiWrapLabel -Label $lblKHelp -Container $optFlow)

    # Minimizar al AREA DE NOTIFICACION en vez de a la barra de tareas.
    $chkTray = New-Object System.Windows.Forms.CheckBox
    $chkTray.Text     = (Get-CvText -Key 'cola.opt.tray')
    $chkTray.AutoSize = $true
    $chkTray.Checked  = [bool]$Context.GuiMinToTray
    $chkTray.Margin   = New-Object System.Windows.Forms.Padding(0, 12, 0, 0)
    $chkTray.Name     = 'cvMinToTray'
    $optFlow.Controls.Add($chkTray)

    $lblTHelp = New-Object System.Windows.Forms.Label
    $lblTHelp.Text      = (Get-CvText -Key 'cola.opt.tray.h')
    $lblTHelp.Name      = 'cvTrayHelp'
    [void](Set-CvGuiRole -Control $lblTHelp -Role 'muted')   # con ROL: el tema lo respeta (un ForeColor suelto lo pisaba)
    $lblTHelp.Margin    = New-Object System.Windows.Forms.Padding(2, 0, 0, 0)
    $optFlow.Controls.Add($lblTHelp)
    [void](Set-CvGuiWrapLabel -Label $lblTHelp -Container $optFlow)

    $chkTray.Add_CheckedChanged({
        try { $Context.GuiMinToTray = [bool]$chkTray.Checked } catch { }
        if ("$CfgPath" -ne '') {
            $r = Set-CvConfigValue -Path $CfgPath -Key 'gui/minimizeToTray' -Value ([bool]$chkTray.Checked)
            if (-not $r.Ok) { Show-CvGuiInfo -Title (Get-CvText -Key 'cola.tab.opciones') -Message (Get-CvText -Key 'cola.opt.noguardado' -Values @($CfgName, $r.Error)) }
        }
    })

    # El icono de la barra se monta SIEMPRE (no cuesta nada y no se ve hasta que hace falta): lo que
    # manda es la casilla, que se consulta en cada minimizado, asi que marcarla vale al momento.
    $tray = Add-CvGuiTrayIcon -Form $form -Text "$($form.Text)" -BalloonMs ([int]$Context.GuiTrayBalloonMs) `
        -Enabled { [bool]$chkTray.Checked }

    $chkKeep.Add_CheckedChanged({
        # Al config (para los jobs que se preparen despues) y al contexto vivo de esta ventana, que
        # es el que usa el editor de jobs que se abra desde aqui.
        try { $Context.KeepOriginal = [bool]$chkKeep.Checked } catch { }
        if ("$CfgPath" -ne '') {
            $r = Set-CvConfigValue -Path $CfgPath -Key 'encode/video/keepOriginalIfBigger' -Value ([bool]$chkKeep.Checked)
            if (-not $r.Ok) { Show-CvGuiInfo -Title (Get-CvText -Key 'cola.tab.opciones') -Message (Get-CvText -Key 'cola.opt.noguardado' -Values @($CfgName, $r.Error)) }
        }
    })

    [void](Select-CvGuiTab -Tabs $tabs -Page $tabSum)

    # Que se le va a hacer al archivo marcado (sale del job, ver Get-CvJobSummaryLines).
    $sumGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $sumGrid.Dock        = 'Fill'
    $sumGrid.ColumnCount = 1
    $sumGrid.RowCount    = 2
    [void]$sumGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$sumGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$sumGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 32)))
    $tabSum.Controls.Add($sumGrid)

    # RichTextBox (fase A3 del rediseno): el MISMO texto, pintado por bloques -VIDEO / AUDIO / SUBS
    # con su cabecera, lo descartado atenuado, lo que QUEDA en verde- con Set-CvGuiSummaryText.
    $txtSum = New-Object System.Windows.Forms.RichTextBox
    $txtSum.Dock       = 'Fill'
    $txtSum.Multiline  = $true
    $txtSum.ReadOnly   = $true
    $txtSum.ScrollBars = 'Both'
    $txtSum.WordWrap   = $false
    $txtSum.DetectUrls = $false
    $txtSum.Font       = (New-CvGuiFont 9)
    $txtSum.Name       = 'cvSummary'
    $sumGrid.Controls.Add($txtSum, 0, 0)

    # Contar las lineas de los subtitulos es LENTO cuando el MKV no trae el tag NUMBER_OF_FRAMES:
    # hay que demultiplexar el fichero entero por cada pista. Por eso no se hace solo: se pide.
    # Va en el BOTON DERECHO sobre el resumen y no en un boton: el texto es largo, y un boton con
    # texto largo acaba cortado segun la fuente y el DPI del equipo (ver ref-gotchas.md). En el menu
    # cabe entero y ademas deja sitio para copiar el resumen. La linea de abajo lo anuncia, que si no
    # un menu contextual no lo encuentra nadie (lo mismo que pasaba con el divisor).
    $sumMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $txtSum.ContextMenuStrip = $sumMenu

    $miCount = New-Object System.Windows.Forms.ToolStripMenuItem
    $miCount.Text        = (Get-CvText -Key 'cola.men.contar')
    $miCount.ToolTipText = (Get-CvText -Key 'cola.men.contar.h')
    $miCount.Name        = 'cvSumCount'
    [void]$sumMenu.Items.Add($miCount)
    [void]$sumMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $miCopy = New-Object System.Windows.Forms.ToolStripMenuItem
    $miCopy.Text = (Get-CvText -Key 'cola.men.copiar')
    $miCopy.Name = 'cvSumCopy'
    [void]$sumMenu.Items.Add($miCopy)

    $lblCount = New-Object System.Windows.Forms.Label
    $lblCount.Dock      = 'Fill'
    $lblCount.TextAlign = 'MiddleLeft'
    $lblCount.Text      = (Get-CvText -Key 'cola.men.pie')
    $lblCount.AutoSize  = $false
    $lblCount.AutoEllipsis = $true
    [void](Set-CvGuiRole -Control $lblCount -Role 'muted')   # con ROL: el tema lo respeta (un ForeColor suelto lo pisaba)
    $lblCount.Name      = 'cvSumHint'
    $sumGrid.Controls.Add($lblCount, 0, 1)

    # ---- Panel del log ----
    $logGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $logGrid.Dock        = 'Fill'
    $logGrid.ColumnCount = 1
    $logGrid.RowCount    = 2
    [void]$logGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$logGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 34)))
    [void]$logGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $tabLog.Controls.Add($logGrid)

    $logBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $logBar.Dock          = 'Fill'
    $logBar.FlowDirection = 'LeftToRight'
    $logBar.WrapContents  = $false
    $logGrid.Controls.Add($logBar, 0, 0)

    $lblL = New-Object System.Windows.Forms.Label
    $lblL.Text     = (Get-CvText -Key 'cola.log.etiqueta')
    $lblL.AutoSize = $true
    $lblL.Margin   = New-Object System.Windows.Forms.Padding(3, 8, 3, 3)
    $logBar.Controls.Add($lblL)

    $cmbLog = New-Object System.Windows.Forms.ComboBox
    $cmbLog.DropDownStyle = 'DropDownList'
    $cmbLog.Width         = 620
    $cmbLog.Font          = (New-CvGuiFont 9)
    $cmbLog.Name          = 'cvLogPick'
    $logBar.Controls.Add($cmbLog)

    $chkFollow = New-Object System.Windows.Forms.CheckBox
    $chkFollow.Text     = (Get-CvText -Key 'cola.log.seguir')
    $chkFollow.Checked  = $true
    $chkFollow.AutoSize = $true
    $chkFollow.Margin   = New-Object System.Windows.Forms.Padding(12, 7, 3, 3)
    $chkFollow.Name     = 'cvFollow'
    $logBar.Controls.Add($chkFollow)

    $btnLogOpen = New-Object System.Windows.Forms.Button
    $btnLogOpen.Text   = (Get-CvText -Key 'comun.abrirfuera')
    $btnLogOpen.Width  = 110
    $btnLogOpen.Height = 26
    $btnLogOpen.Margin = New-Object System.Windows.Forms.Padding(12, 3, 3, 3)
    $btnLogOpen.Name   = 'cvLogOpen'
    $logBar.Controls.Add($btnLogOpen)

    $txtLog = New-Object System.Windows.Forms.TextBox
    $txtLog.Dock       = 'Fill'
    $txtLog.Multiline  = $true
    $txtLog.ReadOnly   = $true
    $txtLog.ScrollBars = 'Both'
    $txtLog.WordWrap   = $false
    $txtLog.Font       = (New-CvGuiFont 9)
    $txtLog.Name       = 'cvLogText'
    $logGrid.Controls.Add($txtLog, 0, 1)

    # Estado mutable de la ventana en un hashtable: asignar dentro de un manejador crea la variable en
    # SU ambito y se perderia (misma trampa que en GuiSetup / Format-CvLogText).
    # El temporizador se crea aqui -antes que $refresh- porque el propio refresco ajusta su ritmo.
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000

    $st = @{
        Rows     = @()
        Names    = ''
        LogPath  = ''
        LogStamp = ''      # ruta + tamano + fecha del log ya volcado: si no cambia, no se toca el panel
        LogChoices = @()   # lo que ofrece el desplegable de logs (Get-CvConvertLogChoices), en su orden
        LogPathsSig = ''   # las rutas de esa lista: si no cambian, el desplegable no se rehace
        LogQuiet = $false  # actualizando solo los textos del desplegable (su evento no recarga)
        StartKey = $null   # el atajo del boton Iniciar (para su ayuda emergente), una vez
        Rebuilding = $false  # rehaciendo la lista: su evento de seleccion no cuenta como toque
        ActPending = $false  # hay un refresco de 'volver a la ventana' pendiente (BeginInvoke)
        Stopping = $false  # hay parada pedida: lo mira el menu contextual
        Running  = $false  # hay workers vivos
        StartedAt = 0      # ticks del ultimo 'Iniciar': el boton se apaga ya, sin esperar al refresco
        StartTarget = 0    # cuantos tiene que haber vivos cuando aparezcan los que abrio ese 'Iniciar'
        Workers  = @()     # ultimo estado de los workers (lo usa la ventana de log de un worker)
        SumName  = ''      # archivo cuyo resumen esta pintado
        SumStamp = ''      # huella de lo pintado (archivo + pestana + fecha del job + si hay cues)
        SumBusy  = $false  # se esta montando un resumen: no re-entrar desde el temporizador
        Infos    = @{}     # ffprobe ya hecho, por archivo: no se repite al volver a marcarlo
        Cues     = @{}     # lineas de subtitulo ya contadas, por archivo (lo lento; solo a peticion)
        Busy     = $false
        Vacios   = 0       # veces SEGUIDAS que Original\ se ha listado vacia teniendo archivos
        LiveSig  = ''      # huella de los workers vivos (pid+archivo+estado): si cambia, algo paso
        Live     = 0       # workers vivos en la ultima vuelta (lo miran los botones)
        Follow   = $true   # la lista persigue al archivo en curso (se suelta si te vas tu a otra parte)
        FollowKey = ''     # archivo(s) en curso que ya se dieron por vistos (solo se mueve si cambian)
        Touch    = 0       # ticks de la ultima vez que tocaste la lista (no se mueve mientras eliges)
        LastTop  = -1      # primera fila visible en el refresco anterior (-1: sin dato)
        InRefresh = $false # hay un refresco completo en curso (no se mete otro dentro)
        ShownDone = $false # ya paso Shown (hasta entonces Activated no refresca)
        LastRefresh = 0L   # ticks del ultimo refresco completo bueno (Activated no repite uno recien hecho)
        Probing  = $false  # quedan archivos por sondear (calidad o bordes): el temporizador sigue
        Opening  = $false  # primer refresco al abrir: sin sondas, para pintar cuanto antes
        SelBulk  = $false  # marcando muchas filas desde aqui (Ctrl+A): el evento de seleccion no actualiza
        Batch    = @()     # la TANDA en curso (Update-CvQueueBatch): sobre ella se mide el avance
        Frame    = 0       # fotograma de la animacion del icono del area de notificacion
        TrayKey  = 'static' # dibujo que tiene puesto ese icono (no se vuelve a poner el mismo)
        TbSig    = ''      # lo ultimo pintado en el boton de la barra de tareas
    }

    # ---- Como se PINTAN el estado y el progreso (fase A2 del rediseno) ----
    # Solo cambia como se VE, no lo que pone: las celdas tienen el mismo texto de siempre
    # (Format-CvQueueRow), y el pintor lo dibuja. El estado, dentro de una etiqueta de su color. En el
    # progreso de lo que se esta codificando, la barra hecha con caracteres se dibuja como una barra
    # de verdad (el porcentaje y la velocidad siguen en el texto). Los avisos (sin preparar, a medias,
    # bloqueo huerfano), en gris. La fila se lee de $st.Rows por su posicion, la misma de la lista.
    $iState     = Get-CvGuiCatalogIndex -Items $cols -Key 'state'
    $tipoEstado = @{
        done    = 'ok'
        working = 'run'
        queued  = 'q'
        pending = 'warn'
        partial = 'err'
        stale   = 'err'
    }
    $pintorCola = {
        param($e, $h, $r)
        $col = $e.ColumnIndex
        if ($col -ne $iState -and $col -ne $iProg) { return $false }
        $filas = $st.Rows
        $i = $e.ItemIndex
        if ($null -eq $filas -or $i -lt 0 -or $i -ge @($filas).Count) { return $false }
        $fila = @($filas)[$i]
        $sel  = [bool]$e.Item.Selected
        $font = $e.Item.ListView.Font
        if ($col -eq $iState) {
            $k = $tipoEstado["$($fila.State)"]
            if (-not $k) { $k = 'q' }
            Write-CvGuiCellChip -Graphics $e.Graphics -Rect $r -Text $e.SubItem.Text -Kind $k -Selected $sel -Tools $h -Font $font
            return $true
        }
        if ("$($fila.State)" -eq 'working' -and [int]$fila.Percent -ge 0) {
            # El mismo texto sin la barra de caracteres ('[####    ]'), que pasa a ser la barra dibujada.
            $txt = (("$($e.SubItem.Text)" -replace '\[[^\]]*\]', ' ') -replace '\s{2,}', '  ').Trim()
            Write-CvGuiCellBar -Graphics $e.Graphics -Rect $r -Percent ([int]$fila.Percent) -Text $txt -Selected $sel -Tools $h -Font $font
            return $true
        }
        if ("$($fila.State)" -in @('pending', 'partial', 'stale')) {
            $rt = [System.Drawing.Rectangle]::new(($r.X + 2), $r.Y, [Math]::Max(0, $r.Width - 4), $r.Height)
            $c  = if ($sel) { [System.Drawing.Color]::White } else { $h.Muted }
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, "$($e.SubItem.Text)", $font, $rt, $c, $h.FlagsLeft)
            return $true
        }
        return $false
    }.GetNewClosure()
    [void](Set-CvGuiListCellPainter -List $lv -Painter $pintorCola)

    # ---- Menu contextual de la lista ----
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $lv.ContextMenuStrip = $menu
    $miStart = $menu.Items.Add((Get-CvText -Key 'cola.men.start'))
    $miKill  = $menu.Items.Add((Get-CvText -Key 'cola.men.kill'))
    $miWorkerLog = $menu.Items.Add((Get-CvText -Key 'cola.men.workerlog'))
    [void]$menu.Items.Add('-')
    $miEdit  = $menu.Items.Add((Get-CvText -Key 'cola.men.edit'))
    $miBulk  = $menu.Items.Add((Get-CvText -Key 'cola.men.bulk'))
    $miJob   = $menu.Items.Add((Get-CvText -Key 'cola.men.job'))
    $miPlayIn  = $menu.Items.Add((Get-CvText -Key 'cola.men.playin'))
    $miPlayOut = $menu.Items.Add((Get-CvText -Key 'cola.men.playout'))
    $miOut   = $menu.Items.Add((Get-CvText -Key 'cola.men.carpeta'))
    $miPurge = $menu.Items.Add((Get-CvText -Key 'cola.men.purge'))
    $miFree  = $menu.Items.Add((Get-CvText -Key 'cola.men.free'))
    $miDrop  = $menu.Items.Add((Get-CvText -Key 'cola.men.drop'))
    # Cada opcion con su icono (los del catalogo Get-CvGuiIconGlyphs). Se ponen al ABRIR el menu, con
    # el tema de ese momento: cambiar el tema con la ventana abierta los repinta (Set-CvGuiMenuIcons).
    $iconosMenu = @(
        @{ Item = $miStart;     Kind = 'play' }
        @{ Item = $miKill;      Kind = 'stop' }
        @{ Item = $miWorkerLog; Kind = 'log' }
        @{ Item = $miEdit;      Kind = 'edit' }
        @{ Item = $miBulk;      Kind = 'bulk' }
        @{ Item = $miJob;       Kind = 'job' }
        @{ Item = $miPlayIn;    Kind = 'video' }
        @{ Item = $miPlayOut;   Kind = 'output' }
        @{ Item = $miOut;       Kind = 'folder' }
        @{ Item = $miPurge;     Kind = 'delete' }
        @{ Item = $miFree;      Kind = 'unlock' }
        @{ Item = $miDrop;      Kind = 'remove' }
    )
    [void](Register-CvGuiDisposeWith -Control $lv -Object $menu)   # el menu (y sus iconos) se va con la lista

    $current = {
        if ($lv.SelectedIndices.Count -eq 0) { return $null }
        $i = $lv.SelectedIndices[0]
        $filas = @($st.Rows)
        if ($i -lt 0 -or $i -ge $filas.Count) { return $null }
        return $filas[$i]
    }
    # TODAS las filas marcadas, para las acciones en bloque. Lo que es por-archivo (editar el job, ver
    # el job, abrir la carpeta) sigue usando $current = la primera.
    $selected = {
        # La lista de filas UNA vez, y lo elegido recogido de la salida del foreach: con '@($st.Rows)'
        # dentro del bucle y '$out +=', marcar 300 filas copiaba el array entero por cada una (y esto se
        # llama en cada refresco). OJO: no una List[object] -> '@($lista)' aqui dentro dispara un fallo
        # interno de PowerShell 5.1 ('Los tipos de argumentos no coinciden', medido).
        $filas = @($st.Rows)
        $out = foreach ($i in @($lv.SelectedIndices)) {
            if ($i -ge 0 -and $i -lt $filas.Count) { $filas[$i] }
        }
        return @($out)
    }
    # Fila cuyo job se puede editar: la SELECCIONADA si su estado lo permite y, si no hay seleccion
    # (o no vale), el primer archivo SIN PREPARAR. Asi el boton hace lo obvio nada mas abrir la
    # ventana, sin obligar a seleccionar antes. No se edita el de un archivo que se esta codificando:
    # el worker ya trabaja con la copia que leyo.
    $editable = {
        $r = & $current
        if (Test-CvQueueRowEditable -Row $r) { return $r }
        $pend = @(@($st.Rows) | Where-Object { $_.State -eq 'pending' })
        if ($pend.Count -gt 0) { return $pend[0] }
        return $null
    }

    # Resumen de lo que se le va a hacer al archivo marcado. Sale del JOB, asi que es instantaneo y
    # es lo que de verdad hara el worker. Los canales y el numero de lineas de cada subtitulo NO estan
    # en el job: eso pide un ffprobe, asi que solo se hace si la pestana esta a la vista (no mientras
    # se mira el log) y se guarda por archivo para no repetirlo.
    # OJO: esto lo llama un manejador de evento de WinForms. Una excepcion que se escape de aqui NO
    # es un error de PowerShell que se vea en el log: es una excepcion no controlada que TUMBA la
    # aplicacion con el cuadro de volcado de Windows. Por eso va todo dentro de un try y el fallo se
    # cuenta en el propio panel.
    $updateSummary = {
        param([bool]$Force)
        # RE-ENTRADA: dentro se llama a DoEvents (para que se vea el 'leyendo el archivo...') y eso
        # deja correr el temporizador, que volveria a entrar aqui con el ffprobe anterior a medias.
        # Pasaba de verdad: durante una codificacion, cambiar de fila dejaba la lista sin responder
        # porque se encadenaban analisis del mismo archivo.
        if ($st.SumBusy) { return }
        $st.SumBusy = $true
        try {
            $r = & $current
            if ($null -eq $r) {
                $st.SumName  = ''
                $st.SumStamp = ''
                if ($txtSum.Text -ne '') { $txtSum.Text = '' }
                return
            }
            # Huella de lo que se esta pintando: archivo + pestana + fecha de su job. Si no cambia, no
            # hay nada que rehacer, y el refresco de cada segundo no cuesta nada (antes rehacia el
            # resumen SIEMPRE, con su ffprobe, aunque no hubiera cambiado ni la seleccion).
            $jobTicks = 0
            try {
                $jp = Get-CvJobPath $Context $r.Name
                if (Test-Path -LiteralPath $jp) { $jobTicks = (Get-Item -LiteralPath $jp).LastWriteTimeUtc.Ticks }
            } catch { }
            $stamp = "{0}|{1}|{2}|{3}" -f $r.Name, $jobTicks, $(if ((Get-CvGuiTabPage -Tabs $tabs) -eq $tabSum) { 'sum' } else { 'log' }), $(if ($st.Cues.ContainsKey($r.Name)) { 'c' } else { '-' })
            if (-not $Force -and $st.SumStamp -eq $stamp) { return }
            $st.SumName  = $r.Name
            $st.SumStamp = $stamp
            $info = $null
            if ((Get-CvGuiTabPage -Tabs $tabs) -eq $tabSum) {
                if ($st.Infos.ContainsKey($r.Name)) {
                    $info = $st.Infos[$r.Name]
                } elseif ($r.HasJob) {
                    # Primero el resumen SIN ffprobe, que se vea ya; luego se enriquece.
                    $lineas = @(Get-CvJobSummaryLines -Context $Context -Name $r.Name -WithKind) + @(
                        [pscustomobject]@{ Text = ''; Kind = 'meta' }
                        [pscustomobject]@{ Text = (Get-CvText -Key 'cola.sum.leyendo'); Kind = 'meta' }
                    )
                    [void](Set-CvGuiSummaryText -Box $txtSum -Lines $lineas)
                    [System.Windows.Forms.Application]::DoEvents()
                    try { $info = Get-MediaInfo -Context $Context -File $r.Path } catch { $info = $null }
                    $st.Infos[$r.Name] = $info
                }
            }
            $cues = $null
            if ($st.Cues.ContainsKey($r.Name)) { $cues = $st.Cues[$r.Name] }
            # Solo repinta si cambia algo (lo mira Set-CvGuiSummaryText).
            [void](Set-CvGuiSummaryText -Box $txtSum -Lines @(Get-CvJobSummaryLines -Context $Context -Name $r.Name -Info $info -CueCounts $cues -WithKind))
            $miCount.Enabled = ($r.HasJob -and -not $st.Cues.ContainsKey($r.Name))
        } catch {
            $txtSum.Text = (Get-CvText -Key 'cola.sum.error' -Values @($_.Exception.Message))
        } finally {
            $st.SumBusy = $false
        }
        # Si durante el DoEvents se marco OTRA fila, lo pintado es del archivo de antes: se repite
        # para el de ahora (la llamada de esa fila se habia saltado por SumBusy).
        $ahora = & $current
        if ($null -ne $r -and $null -ne $ahora -and "$($ahora.Name)" -ne "$($r.Name)") { & $updateSummary $true }
    }
    $miCopy.Add_Click({
        # El RichTextBox guarda los saltos como '\n': al portapapeles van como los de Windows.
        try { if ("$($txtSum.Text)" -ne '') { [System.Windows.Forms.Clipboard]::SetText(("$($txtSum.Text)" -replace "\r?\n", "`r`n")) } } catch { }
    })
    # Contar las lineas del archivo marcado: lo LENTO, a peticion y una sola vez por archivo.
    $miCount.Add_Click({
        try {
            $r = & $current
            if ($null -eq $r) { return }
            $miCount.Enabled = $false
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            try {
                if (-not $st.Infos.ContainsKey($r.Name)) {
                    $txtSum.Text = (Get-CvText -Key 'cola.sum.leyendo2')
                    [System.Windows.Forms.Application]::DoEvents()
                    $st.Infos[$r.Name] = Get-MediaInfo -Context $Context -File $r.Path
                }
                $info = $st.Infos[$r.Name]
                if ($null -eq $info) { $txtSum.Text = (Get-CvText -Key 'cola.sum.noleido'); return }
                $map = @{}
                $subs = @(Get-SubtitleStreams -Info $info)
                for ($i = 0; $i -lt $subs.Count; $i++) {
                    $sub = $subs[$i]
                    $txtSum.Text = (Get-CvText -Key 'cola.sum.contando' -Values @(($i + 1), $subs.Count, $sub.index))
                    [System.Windows.Forms.Application]::DoEvents()
                    $map[[int]$sub.index] = [int](Get-CvSubtitleCueCount -Context $Context -File $r.Path -Index ([int]$sub.index) -Stream $sub)
                }
                $st.Cues[$r.Name] = $map
                & $updateSummary $true
            } finally {
                $form.Cursor = [System.Windows.Forms.Cursors]::Default
            }
        } catch {
            $txtSum.Text = (Get-CvText -Key 'cola.sum.nocontado' -Values @($_.Exception.Message))
        }
    })
    # 'La estas usando': con el raton APRETADO (un Mayus+clic o un arrastre a medias) o durante unos
    # segundos despues de tocarla (gui.queueFollowHoldSec). Mientras, la lista no se mueve sola.
    $tocando = {
        if ([System.Windows.Forms.Control]::MouseButtons -ne [System.Windows.Forms.MouseButtons]::None) { return $true }
        if ([double]$st.Touch -le 0) { return $false }
        return (((([datetime]::UtcNow.Ticks - $st.Touch) / 10000000)) -lt [int]$Context.GuiQueueFollowHold)
    }
    $toque = { $st.Touch = [datetime]::UtcNow.Ticks }
    $lv.Add_MouseDown($toque)
    $lv.Add_MouseUp($toque)
    $lv.Add_KeyDown($toque)

    # 'Arrancando': entre que se pulsa Iniciar y el worker publica su estado pasan unos segundos.
    $arrancando = {
        if ([double]$st.StartedAt -le 0) { return $false }
        # Hasta que aparecen TODOS los que se acaban de abrir (o se agota el margen): con workers ya
        # vivos al pulsar -completando o reanudando-, 'no hay ninguno' ya no sirve de senal.
        if ([int]$st.Live -ge [int]$st.StartTarget) { return $false }
        return (((([datetime]::UtcNow.Ticks - $st.StartedAt) / 10000000)) -lt [int]$Context.GuiQueueStartGrace)
    }

    # ---- Botones: lo que depende de la SELECCION y del estado ya conocido ----
    # No lee el disco: sale de las filas de la ultima vuelta ($st.Rows) y de lo que haya marcado. Va
    # aparte del refresco a proposito -antes estaba dentro, y al dejar la ventana de refrescarse
    # sola el texto de 'Iniciar' no se enteraba de lo que marcabas hasta pulsar Actualizar-.
    $updateButtons = {
        $filas  = @($st.Rows)
        $totals = Get-CvQueueTotals -Rows $filas
        # 'Iniciar' trabaja con lo SELECCIONADO si hay algo en cola marcado; si no, con toda la cola.
        # El texto del boton lo dice, para que no haya sorpresas.
        $selQAll = @(& $selected)
        $selQ = @($selQAll | Where-Object { $_.State -eq 'queued' })
        $btnStart.Text = $(if ($selQ.Count -gt 0) { Get-CvText -Key 'cola.btn.iniciar.n' -Values @($selQ.Count) } else { Get-CvText -Key 'cola.btn.iniciar' })
        # Cuando se puede arrancar (y por que no), en una funcion pura: Get-CvQueueStartState.
        $ss = Get-CvQueueStartState -Queued ([int]$totals.Queued) -Live ([int]$st.Live) `
                                    -Stopping ([bool]$st.Stopping) -JustStarted ([bool](& $arrancando)) -Max ([int]$numW.Value)
        $btnStart.Enabled = [bool]$ss.Enabled
        # Con su atajo (F9) al final, como los demas botones: poniendo solo el motivo, el primer
        # refresco le quitaba el atajo. Y solo si cambia (esto corre en cada tick).
        if ($null -eq $st.StartKey) {
            $st.StartKey = "$(@(Get-CvQueueShortcuts | Where-Object { "$($_.Button)" -eq "$($btnStart.Name)" } | ForEach-Object { $_.Label })[0])"
        }
        $tipStart = "$($ss.Tip)"
        if ("$($st.StartKey)" -ne '') { $tipStart = (Get-CvText -Key 'cola.atajo.tip' -Values @($tipStart, "$($st.StartKey)")) }
        if ("$($tipBar.GetToolTip($btnStart))" -cne $tipStart) { $tipBar.SetToolTip($btnStart, $tipStart) }
        $btnStop.Enabled  = ([int]$st.Live -gt 0) -and (-not [bool]$st.Stopping)
        $btnKill.Enabled  = ([int]$st.Live -gt 0)
        # El grupo del ARCHIVO MARCADO: parar / quitar se encienden con la misma regla que sus
        # opciones del menu (Get-CvQueueBulkActions).
        $accSel = Get-CvQueueBulkActions -Rows $selQAll
        $btnKillOne.Enabled = (@($accSel.Kill).Count -gt 0)
        $btnDropOne.Enabled = (@($accSel.Drop).Count -gt 0)
        # 'Editar job': con una fila elegida vale la suya; sin elegir nada, el primero que este sin
        # preparar. Solo se apaga si no hay ninguno de los dos casos.
        $lote = @((Get-CvQueueBulkActions -Rows $selQAll).Edit)
        $btnEdit.Text     = $(if ($lote.Count -gt 1) { Get-CvText -Key 'cola.btn.editar.n' -Values @($lote.Count) } else { Get-CvText -Key 'cola.btn.editar' })
        $btnEdit.Enabled  = (($lote.Count -gt 1) -or ($null -ne (& $editable)))
        # 'Preparar pendientes' lleva el recuento: es el flujo normal cuando llega material nuevo.
        $btnPrepAll.Text    = $(if ([int]$totals.Pending -gt 0) { Get-CvText -Key 'cola.btn.preparar.n' -Values @($totals.Pending) } else { Get-CvText -Key 'cola.btn.preparar' })
        $btnPrepAll.Enabled = ([int]$totals.Pending -gt 0)
    }
    # Marcar MUCHAS filas de golpe dispara este evento una vez POR FILA. Cada vez se rehacen el resumen
    # y los botones, y con '$selected' copiando la lista por cada fila marcar unos cientos congelaba la
    # ventana segundos: ahora '$selected' la recorre una sola vez, y Ctrl+A (que marca todas desde
    # aqui) apaga el evento mientras marca y actualiza UNA vez al final (SelBulk).
    $lv.Add_SelectedIndexChanged({
        if ([bool]$st.Rebuilding) { return }
        $st.Touch = [datetime]::UtcNow.Ticks
        if ([bool]$st.SelBulk) { return }
        & $updateSummary $false
        & $updateButtons
    })
    # El maximo de workers decide si 'Iniciar' puede completar: subirlo lo enciende al momento.
    $numW.Add_ValueChanged({ & $updateButtons })
    # Al cambiar de pestana se rehace: si se viene del log, ahora si toca el ffprobe.
    # Y si se viene al log, se pone al dia ya (escondido no se recarga, ver el refresco).
    [void](Add-CvGuiTabChanged -Tabs $tabs -Action ({
        & $updateSummary $true
        if ($st.LogPath -and [object]::ReferenceEquals((Get-CvGuiTabPage -Tabs $tabs), $tabLog)) {
            try { [void](Update-CvGuiLogView -TextBox $txtLog -State $st -Path "$($st.LogPath)") } catch { }
        }
    }.GetNewClosure()))

    # Ritmo del temporizador: mientras hay workers -o mientras se espera a los que se acaban de
    # abrir-, el del progreso (gui.queueRefreshMs); sin nada en marcha, lo que diga
    # gui.queueIdleRefreshMs, y con 0 se PARA del todo -la lista se actualiza cuando la pides-.
    # La decision, en una funcion pura: Get-CvQueueTickPlan.
    $ritmo = {
        $plan = Get-CvQueueTickPlan -Live @($st.Workers | Where-Object { $_.Alive }).Count `
                                    -Starting ([bool](& $arrancando)) `
                                    -RefreshMs ([int]$Context.GuiQueueRefreshMs) -IdleMs ([int]$Context.GuiQueueIdleMs) `
                                    -Probing ([bool]$st.Probing)
        if (-not [bool]$plan.Enabled) { $timer.Stop(); return }
        $timer.Interval = [int]$plan.Interval
        if (-not $timer.Enabled) { $timer.Start() }
    }

    # ---- Seguir con la lista al archivo que se esta codificando ----
    # Si la fila en curso se sale de la zona visible, la lista se mueve para dejarla a la vista; si
    # te has ido tu a mirar otra parte, se calla (Get-CvQueueFollowPlan). Cuantas filas caben se
    # MIDE de la propia lista: el alto de fila y el de la cabecera cambian con la fuente y el DPI.
    $followRow = {
        # El resumen de la fila marcada llama a DoEvents mientras lee el archivo, y el temporizador
        # entra AHI. Mover la lista en ese momento es moverla a mitad de tu clic: ni tocarla.
        if ($st.SumBusy) { return }
        if ($lv.Items.Count -eq 0) { $st.LastTop = -1; return }
        $rango = Get-CvQueueWorkingRange -Rows @($st.Rows)
        $idx   = [int]$rango.First
        $top   = -1
        try { if ($null -ne $lv.TopItem) { $top = [int]$lv.TopItem.Index } } catch { $top = -1 }
        if ($top -lt 0 -or $top -ge $lv.Items.Count) { $st.LastTop = -1; return }
        # Que la fila en curso SE VEA se mira en su rectangulo de verdad (el de la cabecera marca
        # donde empieza la zona util). Sin medidas todavia -la ventana aun colocandose- no se decide
        # nada: se vuelve a mirar en la proxima vuelta, que es mejor que apuntar una mentira.
        $b    = $lv.Items[$top].Bounds
        if ([int]$b.Height -le 0) { return }
        $seVe = $false
        if ($idx -ge 0 -and $idx -lt $lv.Items.Count) {
            $rb = $lv.Items[$idx].Bounds
            $seVe = ([int]$rb.Height -gt 0 -and [int]$rb.Top -ge [int]$b.Top -and [int]$rb.Bottom -le [int]$lv.ClientSize.Height)
        }
        $plan = Get-CvQueueFollowPlan -HasRow ($idx -ge 0) -Visible $seVe -Moved ([int]$st.LastTop -ge 0 -and $top -ne [int]$st.LastTop) `
                                      -Following ([bool]$st.Follow) -Changed ("$($rango.Key)" -ne "$($st.FollowKey)") `
                                      -Busy ([bool](& $tocando)) -Enabled ([bool]$Context.GuiQueueFollow)
        if ([bool]$plan.Hold) { return }   # la estas usando: se vuelve a mirar cuando la sueltes
        $st.Follow    = [bool]$plan.Follow
        $st.FollowKey = "$($rango.Key)"
        if ([bool]$plan.Scroll -and $idx -ge 0 -and $idx -lt $lv.Items.Count) {
            # Primero la ULTIMA en curso y luego la primera: con varios workers se ve el bloque
            # entero si cabe, y si no cabe manda la primera (que es la que lleva mas rato).
            $fin = [int]$rango.Last
            if ($fin -ge 0 -and $fin -lt $lv.Items.Count) { $lv.Items[$fin].EnsureVisible() }
            $lv.Items[$idx].EnsureVisible()
        }
        try { $st.LastTop = $(if ($null -ne $lv.TopItem) { [int]$lv.TopItem.Index } else { -1 }) } catch { $st.LastTop = -1 }
    }

    # ---- Se nota que esta trabajando: icono animado y barra de tareas ----
    # Con la ventana ESCONDIDA en el area de notificacion lo unico que se ve es su icono, que se
    # mueve mientras hay workers (gui.trayAnimation, Get-CvTrayAnimFrame); a la vista, el avance de
    # la tanda va en su boton de la barra de tareas (gui.taskbarProgress). Las dos cosas miden lo
    # mismo: la TANDA (Get-CvQueueProgress), no la carpeta entera.
    $animTimer = New-Object System.Windows.Forms.Timer
    $animTimer.Interval = [int]$Context.GuiTrayAnimMs
    $ponerIcono = {
        param($Frame)
        if ($null -eq $tray) { return }
        $k = $(if ($null -ne $Frame) { "$($Frame.Key)" } else { 'static' })
        if ($k -eq "$($st.TrayKey)") { return }
        try {
            $tray.Icon = Get-CvGuiTrayFrameIcon -Frame $Frame
            $st.TrayKey = $k
        } catch { }
    }
    $actividad = {
        $prog = Get-CvQueueProgress -Rows @($st.Rows) -Batch @($st.Batch)
        $anima = Test-CvTrayAnimate -Mode "$($Context.GuiTrayAnim)" -Hidden (-not $form.Visible) -Live ([int]$st.Live)
        if ($anima) {
            if (-not $animTimer.Enabled) { $animTimer.Start() }
        } else {
            if ($animTimer.Enabled) { $animTimer.Stop() }
            & $ponerIcono $null
        }
        if ([bool]$Context.GuiTaskbarProgress -and $form.Visible) {
            $tb = Get-CvTaskbarProgressPlan -Live ([int]$st.Live) -Starting ([bool](& $arrancando)) -Stopping ([bool]$st.Stopping) -Progress $prog
            $sig = "{0}|{1}" -f $tb.State, $tb.Percent
            # Nada que ensenar y nada puesto: ni se toca. Asi el C# de ITaskbarList3 (~250 ms de
            # compilar, medido) no se paga al abrir, sino la primera vez que hay algo codificando.
            if ("$($st.TbSig)" -eq '' -and "$($tb.State)" -eq 'none') { $st.TbSig = $sig }
            if ($sig -ne "$($st.TbSig)") {
                if (Set-CvGuiTaskbarProgress -Form $form -State "$($tb.State)" -Percent ([int]$tb.Percent)) { $st.TbSig = $sig }
            }
        }
    }
    $animTimer.Add_Tick({
        try {
            $st.Frame = ([int]$st.Frame + 1) % 1000
            $prog = Get-CvQueueProgress -Rows @($st.Rows) -Batch @($st.Batch)
            & $ponerIcono (Get-CvTrayAnimFrame -Mode "$($Context.GuiTrayAnim)" -Frame ([int]$st.Frame) -Percent ([int]$prog.Percent))
        } catch { }
    })
    # Al esconderla o volver a mostrarla cambia lo que toca: el icono se pone a moverse o se para, y
    # el boton de la barra de tareas es NUEVO al volver (Windows le ha quitado la barra).
    $form.Add_VisibleChanged({
        # El boton es nuevo: se vuelve a poner lo que toque (si es 'nada', tampoco hace falta tocarlo).
        $st.TbSig = ''
        try { & $actividad } catch { }
    })

    # ---- Refresco (lo dispara el temporizador y el boton Actualizar) ----
    $refreshCore = {
        # Un 'Preparar pendientes' cancelado sigue hasta acabar su archivo: se libera en cuanto acaba,
        # no al abrir el siguiente (eran decenas de MB de runspace esperando).
        try { [void](Clear-CvPrepareOrphans) } catch { }
        # Deducir los bordes de un archivo ya convertido cuesta dos ffprobe (~300 ms medidos), asi que
        # solo se hace con la cola PARADA: mientras hay workers el refresco tiene que seguir siendo
        # barato -la lista dejaba de responder por mucho menos- y ademas el disco esta ocupado. Se
        # mira el recuento de la vuelta ANTERIOR, que para esto vale y no cuesta nada.
        # La calidad de un original sin job es un ffprobe mas: misma regla, solo con la cola parada.
        $vivosAntes = @($st.Workers | Where-Object { $_.Alive }).Count
        $probe  = Get-CvQueueDoneProbeBudget -Configured $Context.GuiQueueDoneProbe -LiveWorkers $vivosAntes
        $probeQ = Get-CvQueueDoneProbeBudget -Configured $Context.GuiQueueQualityProbe -LiveWorkers $vivosAntes
        if ([bool]$st.Opening) { $probe = 0; $probeQ = 0 }
        $workers = @(Get-CvWorkerStates -Context $Context)
        $rows    = @(Get-CvQueueStatus -Context $Context -DoneProbe $probe -DoneTolerance $Context.GuiQueueDoneTol `
                        -QualityProbe $probeQ -QualityTolerance $Context.GuiQueueQualityTol -Workers $workers)
        $live    = @($workers | Where-Object { $_.Alive })
        # Un listado de Original\ que sale VACIO teniendo archivos a la vista es casi siempre un
        # tropiezo, no una carpeta vacia (ver Test-CvQueueKeepRows): se mira la carpeta de otra forma
        # -a lo bruto, sin FileInfo- y, si sigue habiendo VIDEOS, se deja la ventana como estaba.
        # Ojo con el "videos": contando cualquier fichero, un .srt al lado bastaba para no vaciar
        # nunca la lista al borrar el ultimo archivo (por eso se cuenta con los mismos filtros).
        if (@($rows).Count -eq 0 -and $lv.Items.Count -gt 0) {
            $existe = $false
            $reales = 0
            try {
                $dirOrig = "$($Context.Original)"
                $existe = [System.IO.Directory]::Exists($dirOrig)
                if ($existe) {
                    $reales = Get-CvQueueRealCount -Paths ([System.IO.Directory]::EnumerateFiles($dirOrig)) -Filters $Context.Extensions
                }
            } catch { $existe = $true; $reales = 1 }   # si ni eso se puede mirar, mejor no tocar nada
            if (Test-CvQueueKeepRows -Rows 0 -Items $lv.Items.Count -DirExists $existe -RealFiles $reales) {
                $st.Vacios++
                Write-CvLog 'COLA' (Get-CvText -Key 'cw.original.vacia' -Values @($reales, $st.Vacios))
                return
            }
            $st.Vacios = 0
        } else {
            $st.Vacios = 0
        }
        # $st.Rows se cambia DESPUES de repintar la lista (abajo): si el repintado fallaba a mitad, la
        # tabla seguia con las filas viejas y el menu ya miraba las nuevas, y una accion podia caer
        # sobre otro archivo que el marcado.
        $st.Workers = $workers
        # Quedan sondas pendientes: el temporizador sigue pasando (Get-CvQueueTickPlan -Probing) y
        # el siguiente tick hace OTRO refresco completo, hasta que la columna este entera.
        $st.Probing = (@($rows | Where-Object { [bool]$_.Probing }).Count -gt 0)

        # Reconstruir la lista SOLO si cambio el conjunto de archivos; si no, actualizar las celdas en
        # su sitio (si no, la lista parpadea y se pierde la seleccion cada segundo).
        $names = (@($rows | ForEach-Object { $_.Name }) -join '|')
        $lv.BeginUpdate()
        try {
            if ($names -ne $st.Names) {
                # Se montan TODAS las filas primero y solo despues se toca la lista: si el formateo de
                # una fila falla, la lista se queda como estaba en vez de vaciarse. Antes se limpiaba
                # y se iban anadiendo, asi que un fallo a mitad dejaba la tabla EN BLANCO -y como el
                # nombre de la tanda no llegaba a apuntarse, el refresco siguiente repetia el destrozo.
                $nuevos = New-Object System.Collections.Generic.List[System.Windows.Forms.ListViewItem]
                foreach ($r in $rows) {
                    $cells = @(Format-CvQueueRow -Row $r)
                    if (@($cells).Count -eq 0) { $cells = @("$($r.Name)") }
                    $it = New-Object System.Windows.Forms.ListViewItem("$($cells[0])")
                    for ($i = 1; $i -lt $cells.Count; $i++) { [void]$it.SubItems.Add("$($cells[$i])") }
                    $nuevos.Add($it)
                }
                # Rehacer la lista no es un toque TUYO: vaciarla con una fila marcada dispara el evento
                # de seleccion, que paraba el 'seguir al worker' unos segundos tras cada rehacer.
                $st.Rebuilding = $true
                try {
                    $lv.Items.Clear()
                    $lv.Items.AddRange($nuevos.ToArray())
                } finally { $st.Rebuilding = $false }
                $st.Names = $names
                $st.LastTop = -1   # la lista vuelve arriba sola: no cuenta como scroll tuyo
            } else {
                for ($k = 0; $k -lt $rows.Count -and $k -lt $lv.Items.Count; $k++) {
                    $cells = @(Format-CvQueueRow -Row $rows[$k])
                    $it = $lv.Items[$k]
                    for ($i = 0; $i -lt $cells.Count; $i++) {
                        if ($it.SubItems[$i].Text -ne $cells[$i]) { $it.SubItems[$i].Text = $cells[$i] }
                    }
                }
            }
        } finally { $lv.EndUpdate() }
        # La tabla ya muestra estas filas: ahora si, son las de la ventana.
        $st.Rows = $rows

        # El resumen se rehace SOLO si ha cambiado algo (su huella): recien preparado, editado o
        # terminado. Forzarlo en cada refresco disparaba un ffprobe por segundo sobre el archivo
        # marcado y dejaba la ventana sin responder mientras se codificaba.
        & $updateSummary $false

        $stopping = Test-CvWorkerStop -Context $Context
        $st.Stopping = $stopping
        $st.Running  = ($live.Count -gt 0)
        $st.Live     = $live.Count
        # La bandera de parada la retira la ventana cuando ya no queda ningun worker: asi no se queda
        # puesta y mata la siguiente ejecucion sin que se sepa por que. Pero NO mientras hay workers
        # ARRANCANDO (recien abiertos, aun sin publicar su estado): Iniciar y enseguida Parar dejaba
        # que se retirase antes de que llegaran, y esos no la veian y hacian la cola entera.
        if ($stopping -and $live.Count -eq 0 -and -not [bool](& $arrancando)) { Clear-CvWorkerStop -Context $Context; $stopping = $false; $st.Stopping = $false }
        # Fase A5 del rediseno: el mismo texto, con lo que tiene problema en rojo (Get-CvQueueSummaryParts).
        [void](Set-CvGuiPartsLabel -Label $lblTot -Parts @(Get-CvQueueSummaryParts -Totals (Get-CvQueueTotals -Rows $rows) -Workers $live.Count -Stopping $stopping))
        # Escondida en la barra, el rotulo del icono es lo unico que se ve: que diga lo mismo que el
        # pie (cuantos hay, cuantos se estan codificando), recortado a lo que admite.
        [void](Set-CvGuiTrayText -Icon $tray -Text $lblTot.Text)

        # El plazo de gracia del arranque se acaba cuando se ven TODOS los que se abrieron: con
        # 'Iniciar' completando, puede haber workers vivos de antes, y 'ya hay alguno' no basta.
        if ($live.Count -gt 0 -and $live.Count -ge [int]$st.StartTarget) { $st.StartedAt = 0 }
        $st.Batch = @(Update-CvQueueBatch -Batch @($st.Batch) -Rows $rows -Live $live.Count -Starting ([bool](& $arrancando)))
        & $actividad
        & $updateButtons

        # Selector de logs: se rehace solo si cambio la lista (mantiene la eleccion del usuario).
        $choices = @(Get-CvConvertLogChoices -Context $Context -Workers $workers)
        # Antes de tocar el desplegable: rehacerlo dispara su SelectedIndexChanged, que mira esta lista.
        $st.LogChoices = $choices
        $txts    = @($choices | ForEach-Object { $_.Text })
        # Se REHACE solo si cambia la LISTA de logs (por ruta). El texto lleva el tamano, que crece
        # mientras se escribe: rehacerlo por eso cerraba el desplegable si lo tenias abierto y vaciaba
        # el panel. Si solo cambian los textos, se ponen en su sitio, sin tocar la eleccion, el panel
        # ni un desplegable abierto (LogQuiet calla su SelectedIndexChanged mientras tanto).
        $rutas = (@($choices | ForEach-Object { "$($_.Path)" }) -join '|')
        if ($rutas -ne "$($st.LogPathsSig)" -or $cmbLog.Items.Count -ne $txts.Count) {
            $keep = "$($st.LogPath)"
            # Callado mientras se rehace: Clear y SelectedIndex disparan su evento, que vaciaba el
            # panel y leia el log entero (128 KB formateados) cada vez que aparecia un log nuevo, con
            # la pestana del log a la vista o no. Solo se recarga si la eleccion CAMBIA de verdad.
            $st.LogQuiet = $true
            try {
                $cmbLog.Items.Clear()
                foreach ($t in $txts) { [void]$cmbLog.Items.Add($t) }
                $idx = 0
                for ($i = 0; $i -lt $choices.Count; $i++) { if ($choices[$i].Path -eq $keep) { $idx = $i } }
                if ($cmbLog.Items.Count -gt 0) { $cmbLog.SelectedIndex = $idx }
            } finally { $st.LogQuiet = $false }
            $st.LogPathsSig = $rutas
            $nueva = if ($choices.Count -gt 0) { "$($choices[$idx].Path)" } else { '' }
            if ($nueva -ne $keep) {
                $txtLog.Text = ''
                $st.LogStamp = ''
                $st.LogPath  = $nueva
            }
        } elseif (-not $cmbLog.DroppedDown -and (@($cmbLog.Items) -join '|') -ne ($txts -join '|')) {
            $antes = $cmbLog.SelectedIndex
            $st.LogQuiet = $true
            try {
                for ($i = 0; $i -lt $txts.Count; $i++) { if ("$($cmbLog.Items[$i])" -ne "$($txts[$i])") { $cmbLog.Items[$i] = $txts[$i] } }
                if ($cmbLog.SelectedIndex -ne $antes) { $cmbLog.SelectedIndex = $antes }
            } finally { $st.LogQuiet = $false }
        }
        $sel = $cmbLog.SelectedIndex
        if ($sel -ge 0 -and $sel -lt $choices.Count) { $st.LogPath = $choices[$sel].Path }

        # Solo con la pestana del log A LA VISTA: releer 128 KB y formatearlos para un panel que no se ve
        # era trabajo tirado en cada refresco. Al volver a ella se pone al dia (Add-CvGuiTabChanged).
        if ($chkFollow.Checked -and $st.LogPath -and [object]::ReferenceEquals((Get-CvGuiTabPage -Tabs $tabs), $tabLog)) {
            [void](Update-CvGuiLogView -TextBox $txtLog -State $st -Path "$($st.LogPath)")
        }

        $st.LiveSig = Get-CvWorkerSignature -Workers $live
        & $followRow
        & $ritmo
    }
    # El refresco, PROTEGIDO: lo llaman el temporizador, los botones, los menus y el volver a la
    # ventana, y solo los dos primeros lo envolvian en un try. Un fallo desde un boton era una
    # excepcion no controlada (el cuadro de Windows que tumba la aplicacion); ahora se apunta en el
    # log. Y sin meterse uno dentro de otro: el resumen llama a DoEvents, y un clic en ese momento
    # lanzaba un refresco a mitad de otro, que luego pisaba lo nuevo con lo viejo.
    $refresh = {
        if ([bool]$st.InRefresh) { return }
        $st.InRefresh = $true
        try { & $refreshCore; $st.LastRefresh = [datetime]::UtcNow.Ticks }
        catch { Write-CvLog 'COLA' (Get-CvText -Key 'cw.refresco2' -Values @($_)) }
        finally { $st.InRefresh = $false }
    }

    # ---- Refresco LIGERO: lo unico que se mueve solo ----
    # Releer las tres carpetas cada segundo no tiene sentido -la lista de archivos no cambia sola- y
    # ademas se hace justo cuando el disco esta ocupado codificando. Asi que mientras hay workers
    # solo se lee lo que ELLOS publican (Proceso\*.worker.json) y se repintan sus filas. La lista se
    # relee cuando cambia algo de verdad: un worker coge otro archivo, termina o se muere (la huella
    # cambia), o cuando lo pides tu (Actualizar), o al volver a la ventana.
    $refreshLive = {
        $workers = @(Get-CvWorkerStates -Context $Context)
        $live    = @($workers | Where-Object { $_.Alive })
        $sig     = Get-CvWorkerSignature -Workers $live
        if ($sig -ne $st.LiveSig) { & $refresh; return }   # algo cambio de estado: relectura completa
        $st.Workers = $workers
        $st.Live    = $live.Count
        & $updateButtons
        & $actividad
        # Solo las filas que estan codificando: se les mete el avance publicado y se repintan.
        $porArchivo = @{}
        foreach ($w in $live) { if ("$($w.File)" -ne '') { $porArchivo["$($w.File)"] = $w } }
        $lv.BeginUpdate()
        try {
            # La lista UNA vez: '@($st.Rows)' copia el array entero, y hacerlo en la condicion y en
            # cada vuelta eran dos copias por fila en cada tick (cuadratico con cientos de archivos).
            $filas = @($st.Rows)
            for ($k = 0; $k -lt $filas.Count -and $k -lt $lv.Items.Count; $k++) {
                $r = $filas[$k]
                $w = $porArchivo["$($r.Name)"]
                if ($null -eq $w) { continue }
                $r.WorkerPid = [int]$w.Pid
                $r.Step      = "$($w.Step)"
                $r.Percent   = [int]$w.Percent
                $r.Eta       = "$($w.Eta)"
                $r.Speed     = "$($w.Speed)"
                $cells = @(Format-CvQueueRow -Row $r)
                $it = $lv.Items[$k]
                for ($i = 0; $i -lt $cells.Count; $i++) {
                    if ($it.SubItems[$i].Text -ne $cells[$i]) { $it.SubItems[$i].Text = $cells[$i] }
                }
            }
        } finally { $lv.EndUpdate() }
        # El log que se sigue si se va escribiendo (eso tambien se mueve solo).
        # Solo con la pestana del log A LA VISTA: releer 128 KB y formatearlos para un panel que no se ve
        # era trabajo tirado en cada refresco. Al volver a ella se pone al dia (Add-CvGuiTabChanged).
        if ($chkFollow.Checked -and $st.LogPath -and [object]::ReferenceEquals((Get-CvGuiTabPage -Tabs $tabs), $tabLog)) {
            [void](Update-CvGuiLogView -TextBox $txtLog -State $st -Path "$($st.LogPath)")
        }
        & $followRow
        & $ritmo
    }

    # ---- Acciones ----
    # Abre los workers. -Only vacio = toda la cola; con nombres, SOLO esos (van como -Only). Lo usan
    # el boton 'Iniciar' y la opcion 'Codificar solo estos' del menu contextual: una sola rutina.
    $startWorkers = {
        param($Only)
        $only = @($Only)
        $ready = Test-CvConvertReady -Context $Context
        if (-not $ready.Ok) {
            Show-CvGuiInfo -Title (Get-CvText -Key 'cola.nopuede.tit') -Message (Get-CvText -Key 'cola.nopuede.msg' -Values @($ready.Reason))
            return
        }
        $rows = @(Get-CvQueueStatus -Context $Context)
        $pend = $(if ($only.Count -gt 0) { $only.Count } else { @($rows | Where-Object { $_.State -eq 'queued' }).Count })
        if ($pend -le 0) {
            Show-CvGuiInfo -Title (Get-CvText -Key 'cola.nada.tit') -Message (Get-CvText -Key 'cola.nada.msg')
            return
        }
        # Los elegidos viajan en la LINEA DE COMANDOS del worker, y lo que no cabe se pierde sin
        # avisar (Windows corta en 32767): mejor decirlo antes de abrir nada.
        $cabe = Test-CvWorkerOnlyFits -Argv (Get-CvConvertWorkerArgs -Root $Root -CfgPath $CfgPath -Only $only)
        if (-not [bool]$cabe.Ok) {
            Show-CvGuiInfo -Title (Get-CvText -Key 'cola.muchos.tit') -Message (Get-CvText -Key 'cola.muchos.msg' -Values @($only.Count, $cabe.Length, $cabe.Max))
            return
        }
        # Si habia una PARADA pedida, se anula: los workers en marcha siguen con la cola en vez de
        # salir al acabar su archivo (la miran ENTRE archivos, asi que llega a tiempo).
        $eraParada = Test-CvWorkerStop -Context $Context
        Clear-CvWorkerStop -Context $Context
        $st.Stopping = $false
        if ($eraParada) { Write-CvLog 'COLA' (Get-CvText -Key 'cw.reanuda') }
        # Los vivos, AHORA (no los del ultimo refresco): 'Iniciar' COMPLETA hasta el maximo y nunca
        # abre un grupo entero encima. Ni uno mas que archivos por codificar.
        $vivos = @(Get-CvWorkerStates -Context $Context | Where-Object { $_.Alive }).Count
        $n = Get-CvQueueStartCount -Max ([int]$numW.Value) -Live $vivos -Pending $pend
        if ($n -le 0) {
            Write-CvLog 'COLA' (Get-CvText -Key 'cw.workers.max' -Values @($vivos, [int]$numW.Value))
            & $refresh
            return
        }
        # El boton se apaga AQUI, no en el proximo refresco: entre que el worker nace y publica su
        # estado pasan unos segundos, y es justo cuando es facil volver a pulsar sin querer. Sigue
        # apagado hasta que aparezcan todos ($arrancando).
        $st.StartedAt   = [datetime]::UtcNow.Ticks
        $st.StartTarget = $vivos + $n
        # La TANDA de este Iniciar: los elegidos, o todo lo que esta en cola. Si ya habia una en
        # marcha (completar), se le suma.
        $nuevos = $(if ($only.Count -gt 0) { @($only) } else { @($rows | Where-Object { $_.State -eq 'queued' } | ForEach-Object { "$($_.Name)" }) })
        $st.Batch = @(@($st.Batch) + @($nuevos | Where-Object { @($st.Batch) -notcontains "$_" }))
        $btnStart.Enabled = $false
        for ($i = 0; $i -lt $n; $i++) {
            [void](Start-CvConvertWorker -Root $Root -CfgPath $CfgPath -Only $only -ShowConsole:$chkCon.Checked)
        }
        if ($only.Count -gt 0) {
            Write-CvLog 'COLA' (Get-CvText -Key 'cw.workers.only' -Values @($n, $only.Count, (($only | Select-Object -First 8) -join ', ')))
        } elseif ($vivos -gt 0) {
            Write-CvLog 'COLA' (Get-CvText -Key 'cw.workers.mas' -Values @($vivos, $n, [int]$numW.Value))
        } else {
            Write-CvLog 'COLA' (Get-CvText -Key 'cw.workers.n' -Values @($n, $pend))
        }
        & $refresh
    }

    $btnStart.Add_Click({
        # Con filas EN COLA marcadas el boton codifica SOLO esas... pero marcar una fila es tambien
        # como se lee su resumen, asi que antes se pregunta (Get-CvQueueStartScope) en vez de dar por
        # hecho que la seleccion era una orden.
        $sel = @(@(& $selected) | Where-Object { $_.State -eq 'queued' } | ForEach-Object { $_.Name })
        $tot = @(@($st.Rows) | Where-Object { $_.State -eq 'queued' }).Count
        $sc  = Get-CvQueueStartScope -Selected $sel.Count -Total $tot
        if ([bool]$sc.Ask) {
            $pick = Show-CvGuiChoice -Title (Get-CvText -Key 'cola.iniciar.tit') -Name 'cvStartAsk' -Message "$($sc.Message)" -Options $sc.Options
            switch ("$pick") {
                'sel'   { & $startWorkers $sel }
                'all'   { & $startWorkers @() }
                default { }   # 'cancel' o cerrar con la X: no se arranca nada
            }
            return
        }
        # Marcadas TODAS las de la cola (Ctrl+A) es 'la cola entera', no una lista: con cientos de
        # nombres en -Only no cabia en la linea de comandos, y ademas dejaba fuera lo que se anadiera.
        if ($sel.Count -ge $tot) { & $startWorkers @() } else { & $startWorkers $sel }
    })

    $btnStop.Add_Click({
        [void](Set-CvWorkerStop -Context $Context)
        Write-CvLog 'COLA' (Get-CvText -Key 'cw.stop')
        & $refresh
    })

    $btnKill.Add_Click({
        $live = @(Get-CvWorkerStates -Context $Context | Where-Object { $_.Alive })
        if ($live.Count -eq 0) { return }
        $msg = Get-CvText -Key 'cola.killall.msg' -Values @($live.Count)
        if (-not (Show-CvGuiConfirm -Title (Get-CvText -Key 'cola.btn.cancelar') -Message $msg)) { return }
        foreach ($w in $live) { [void](Stop-CvConvertWorker -ProcessId ([int]$w.Pid) -Started $w.Started -StatePath "$($w.Path)") }
        Write-CvLog 'COLA' (Get-CvText -Key 'cw.kill' -Values @($live.Count))
        & $refresh
    })

    # Las carpetas de trabajo, tal cual estan configuradas (paths.* del config): se abren en el
    # explorador. Utiles cuando hay que mirar algo a mano -una salida a medias, un archivo nuevo-.
    $btnDirIn.Add_Click({  [void](Open-CvGuiPath -Path "$($Context.Original)"   -Folder -Create -Title (Get-CvText -Key 'cola.carpeta.tit')) })
    $btnDirOut.Add_Click({ [void](Open-CvGuiPath -Path "$($Context.Convertido)" -Folder -Create -Title (Get-CvText -Key 'cola.carpeta.tit')) })

    # Cambiar de claro a oscuro y al reves sin salir del programa. Se aplica a la ventana abierta y
    # se GUARDA en el config (gui.theme), asi que la proxima vez arranca como lo dejaste; el resto de
    # ventanas lo cogen al abrirse. Si no se puede escribir el config, se avisa pero el cambio se ve.
    # Configuracion / Herramientas: setup-gui.ps1 -Open, en su proceso (Start-CvSetupGui).
    $cfgSetup = $(if ("$CfgPath" -ne '') { "$CfgPath" } else { Get-CvDefaultConfigPath -Root $Root })
    $btnCfg.Add_Click({
        try { [void](Start-CvSetupGui -Root $Root -CfgPath $cfgSetup -Open 'config') }
        catch { Show-CvGuiInfo -Title (Get-CvText -Key 'cola.setup.tit') -Message (Get-CvText -Key 'cola.setup.error' -Values @($_.Exception.Message)) }
    })
    $btnTools.Add_Click({
        try { [void](Start-CvSetupGui -Root $Root -CfgPath $cfgSetup -Open 'tools') }
        catch { Show-CvGuiInfo -Title (Get-CvText -Key 'cola.setup.tit') -Message (Get-CvText -Key 'cola.setup.error' -Values @($_.Exception.Message)) }
    })
    $btnTheme.Add_Click({
        $nuevo = $(if ((Get-CvGuiThemeName) -eq 'dark') { 'light' } else { 'dark' })
        [void](Set-CvGuiTheme -Form $form -Theme $nuevo)
        $form.Refresh()
        if ("$CfgPath" -ne '') {
            $r = Set-CvConfigValue -Path $CfgPath -Key 'gui/theme' -Value $nuevo
            if (-not $r.Ok) { Show-CvGuiInfo -Title (Get-CvText -Key 'cola.btn.tema') -Message (Get-CvText -Key 'cola.tema.noguardado' -Values @($CfgName, $r.Error)) }
        }
    })

    $btnRefresh.Add_Click($refresh)
    # Al volver a la ventana se releen las carpetas: recoge lo que hayas dejado en Original\ mientras
    # estabas en otra cosa (gui.queueRefreshOnActivate). Sin workers el temporizador esta parado, asi
    # que este es el momento natural para mirar.
    $form.Add_Activated({
        if (-not [bool]$Context.GuiQueueOnActivate) { return }
        # La PRIMERA vez llega antes que Shown (WinForms: Load -> Activated -> Shown): ese primer
        # refresco lo hace Shown, sin sondas, para pintar cuanto antes. Si no, este hacia uno completo
        # con sus ffprobe (~0,9 s medido) antes de que la ventana se viera.
        if (-not [bool]$st.ShownDone) { return }
        # Al volver de un dialogo (editar el job, preparar...) el boton que lo abrio YA refresca. Pero
        # WinForms reactiva la ventana DENTRO de ShowDialog, antes de que el boton siga: mirando aqui
        # mismo, el ultimo refresco era el de antes del dialogo y se hacian dos. Se deja para DESPUES
        # del manejador (BeginInvoke) y entonces se salta si el ultimo es de hace menos de un
        # intervalo de refresco (gui.queueRefreshMs).
        if ([bool]$st.ActPending) { return }
        $st.ActPending = $true
        [void]$form.BeginInvoke([System.Action]{
            $st.ActPending = $false
            if (([datetime]::UtcNow.Ticks - [long]$st.LastRefresh) / 10000 -lt [int]$Context.GuiQueueRefreshMs) { return }
            if ($st.Busy -or $form.IsDisposed) { return }
            $st.Busy = $true
            try { & $refresh } catch { Write-CvLog 'COLA' (Get-CvText -Key 'cw.refresco' -Values @($_)) } finally { $st.Busy = $false }
        })
    })
    # Elegir otro log lo carga YA: antes solo vaciaba el panel y la ruta se cambiaba en el refresco
    # COMPLETO, que con workers en marcha puede tardar minutos, asi que volvia el log anterior.
    $cmbLog.Add_SelectedIndexChanged({
        if ([bool]$st.LogQuiet) { return }   # solo se han actualizado los textos (ver el refresco)
        $txtLog.Text = ''
        $st.LogStamp = ''
        $sel = $cmbLog.SelectedIndex
        $lista = @($st.LogChoices)
        if ($sel -lt 0 -or $sel -ge $lista.Count) { return }
        $st.LogPath = "$($lista[$sel].Path)"
        if ($st.LogPath) {
            try { [void](Update-CvGuiLogView -TextBox $txtLog -State $st -Path "$($st.LogPath)") } catch { }
        }
    })
    $btnLogOpen.Add_Click({ [void](Open-CvGuiPath -Path "$($st.LogPath)" -Title (Get-CvText -Key 'logs.tit')) })

    $menu.Add_Opening({
        Set-CvGuiMenuIcons -Items $iconosMenu -State $st
        $r   = & $current
        $sel = @(& $selected)
        # El job se puede editar mientras NADIE lo este codificando: a mitad de conversion el worker
        # ya trabaja con la copia que leyo, y cambiarlo solo confundiria. Editar/ver/abrir son de UNO
        # (van sobre el primero marcado); liberar y quitar van sobre TODOS los marcados que apliquen.
        $miEdit.Enabled = (Test-CvQueueRowEditable -Row $r)
        $miJob.Enabled  = ($null -ne $r -and $r.HasJob)
        $miOut.Enabled  = ($null -ne $r)
        # Reproducir: el original siempre esta; el convertido, solo cuando ya hay algo escrito
        # (tambien si quedo a medias o se esta codificando: mirar como va saliendo es justo para lo
        # que sirve). Se mira el fichero de verdad, no solo el estado.
        $hayOut = ($null -ne $r -and (Test-Path -LiteralPath "$($r.OutPath)"))
        $miPlayIn.Enabled  = ($null -ne $r)
        $miPlayOut.Enabled = $hayOut
        # El aviso de 'a medio hacer' solo cuando de verdad hay algo escrito y se sigue escribiendo:
        # si no, seria una promesa de algo que todavia no existe.
        $miPlayOut.Text    = $(if ($hayOut -and $r.State -in @('working', 'partial')) { (Get-CvText -Key 'cola.men.playout.medias') } else { (Get-CvText -Key 'cola.men.playout') })
        $bulk = Get-CvQueueBulkActions -Rows $sel
        # 'Codificar solo estos' no aparece durante una parada pedida (anularla es cosa del boton
        # 'Iniciar'). Y con la misma regla que el: nunca pasa del maximo de workers, asi que solo
        # se ofrece mientras haya menos que el maximo en marcha (Get-CvQueueStartCount decide cuantos).
        $miStart.Enabled = ((@($bulk.Start).Count -gt 0) -and (-not $st.Stopping) -and ([int]$st.Live -lt [int]$numW.Value))
        # Cortar SOLO lo elegido: mata el worker de ese archivo y deja los demas trabajando.
        $miKill.Enabled  = (@($bulk.Kill).Count -gt 0)
        $miKill.Text     = $bulk.KillText
        # Una sola entrada que se adapta: en marcha ensena el log VIVO de su worker; ya terminado
        # (o a medias), el trozo de log donde se convirtio. En lo demas no hay nada que ensenar.
        $miWorkerLog.Enabled = ($null -ne $r -and ([int]$r.WorkerPid -gt 0 -or $r.State -in @('done', 'partial')))
        $miWorkerLog.Text    = $(if ($null -ne $r -and [int]$r.WorkerPid -gt 0) { (Get-CvText -Key 'cola.men.workerlog.vivo') } else { (Get-CvText -Key 'cola.men.workerlog.archivo') })
        $miStart.Text    = $bulk.StartText
        $miFree.Enabled  = (@($bulk.Free).Count  -gt 0)
        $miDrop.Enabled  = (@($bulk.Drop).Count  -gt 0)
        $miPurge.Enabled = (@($bulk.Purge).Count -gt 0)
        $miFree.Text     = $bulk.FreeText
        $miDrop.Text     = $bulk.DropText
        $miPurge.Text    = $bulk.PurgeText
        # Editar en bloque: cambia lo MISMO en varios jobs y deja intacto lo que es de cada archivo.
        $miBulk.Enabled  = (@($bulk.Edit).Count -gt 0)
        $miBulk.Text     = $bulk.EditText
    })
    # Editor del job en ventana (GuiJob): crea el job de un archivo sin preparar o retoca el que ya
    # tiene. Al volver se refresca: un 'sin preparar' pasa a 'en cola' sin tener que tocar nada mas.
    $openEditor = {
        # Con varias filas marcadas que tengan job, se editan TODAS a la vez (solo lo que marques en
        # el dialogo); con una, el editor de siempre.
        $lote = @((Get-CvQueueBulkActions -Rows (& $selected)).Edit)
        if ($lote.Count -gt 1) {
            $cambio = Show-CvJobBulkWindow -Context $Context -Names @($lote | ForEach-Object { $_.Name })
            if ($cambio) { $st.Infos = @{} }   # el resumen se rehace: el job ya no dice lo mismo
            & $refresh
            return
        }
        $r = & $editable
        if ($null -eq $r) { return }
        # 'Guardar y siguiente': el editor guarda y pide el SIGUIENTE editable por debajo en la lista
        # (Get-CvQueueNextEditable). Entre uno y otro se refresca la cola (el que se acaba de guardar
        # cambia de estado) y se marca el que se abre, para saber por donde se va. Cancelar o cerrar
        # corta la cadena.
        $nombre = "$($r.Name)"
        $ruta   = "$($r.Path)"
        while ($true) {
            $sig = Get-CvQueueNextEditable -Rows @($st.Rows) -After $nombre
            $res = @{ Next = $false }
            [void](Show-CvJobWindow -Context $Context -Name $nombre -File $ruta -ShowNext -NextName $(if ($null -ne $sig) { "$($sig.Name)" } else { '' }) -Result $res)
            & $refresh
            if (-not [bool]$res.Next) { break }
            $sig = Get-CvQueueNextEditable -Rows @($st.Rows) -After $nombre
            if ($null -eq $sig) { break }
            & $selectByName "$($sig.Name)"
            $nombre = "$($sig.Name)"
            $ruta   = "$($sig.Path)"
        }
    }
    # Marca (y deja a la vista) la fila de ese archivo, por nombre: la lista va en el mismo orden que
    # $st.Rows.
    $selectByName = {
        param([string]$Nombre)
        $filas = @($st.Rows)
        for ($i = 0; $i -lt $filas.Count -and $i -lt $lv.Items.Count; $i++) {
            if ("$($filas[$i].Name)" -eq $Nombre) {
                $lv.SelectedItems.Clear()
                $lv.Items[$i].Selected = $true
                $lv.Items[$i].Focused  = $true
                $lv.Items[$i].EnsureVisible()
                break
            }
        }
    }
    $miBulk.Add_Click({
        $lote = @((Get-CvQueueBulkActions -Rows (& $selected)).Edit)
        if ($lote.Count -le 1) { return }
        $cambio = Show-CvJobBulkWindow -Context $Context -Names @($lote | ForEach-Object { $_.Name })
        if ($cambio) { $st.Infos = @{} }
        & $refresh
    })
    $miStart.Add_Click({
        $rows = @((Get-CvQueueBulkActions -Rows (& $selected)).Start)
        if ($rows.Count -eq 0) { return }
        & $startWorkers @($rows | ForEach-Object { $_.Name })
    })
    # Ver lo que esta haciendo un worker, BAJO PETICION: doble clic en una fila que se este
    # codificando (en las demas, el doble clic sigue abriendo el editor del job) o el menu contextual.
    $openWorkerLog = {
        $r = & $current
        if ($null -eq $r) { return }
        if ([int]$r.WorkerPid -gt 0) {
            # EN MARCHA: el log vivo de su worker.
            $wpid = [int]$r.WorkerPid
            $w = @(@($st.Workers) | Where-Object { [int]$_.Pid -eq $wpid })
            $lp = $(if ($w.Count -gt 0) { "$($w[0].Log)" } else { '' })
            [void](Show-CvWorkerLogWindow -Context $Context -WorkerPid $wpid -LogPath $lp -File "$($r.Name)")
            & $refresh
            return
        }
        if ($r.State -notin @('done', 'partial')) { return }
        # YA TERMINADO: se busca en los logs el trozo de ESE archivo (buscar puede tardar un poco si
        # hay logs grandes, asi que se avisa con el cursor).
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $hit = $null
        try { $hit = Find-CvFileLog -Context $Context -Name "$($r.Name)" } finally { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
        [void](Show-CvWorkerLogWindow -Context $Context -File "$($r.Name)" `
            -LogPath $(if ($null -ne $hit) { "$($hit.Path)" } else { '' }) `
            -Text $(if ($null -ne $hit -and [bool]$hit.Found) { "$($hit.Text)" } else { ' ' }))
    }
    $miWorkerLog.Add_Click($openWorkerLog)
    $miEdit.Add_Click($openEditor)
    $btnEdit.Add_Click($openEditor)
    # En una fila que se esta codificando, el doble clic ensena lo que hace su worker; en el resto,
    # abre el editor del job (que es lo que se quiere hacer con un archivo que no esta en marcha).
    $lv.Add_DoubleClick({
        $r = & $current
        if ($null -ne $r -and ([int]$r.WorkerPid -gt 0 -or $r.State -in @('done', 'partial'))) { & $openWorkerLog }
        else { & $openEditor }
    })

    # Preparar TODOS los pendientes de una tacada, como la consola: pregunta el perfil una vez y va
    # archivo por archivo; solo se para donde la consola tambien se pararia.
    $btnPrepAll.Add_Click({
        $pend = @(@($st.Rows) | Where-Object { $_.State -eq 'pending' } | ForEach-Object {
            [pscustomobject]@{
                Name = $_.Name
                Path = $_.Path
            }
        })
        if ($pend.Count -eq 0) { return }
        [void](Show-CvPrepareWindow -Context $Context -Files $pend)
        & $refresh
    })
    $miJob.Add_Click({
        $r = & $current
        if ($null -eq $r) { return }
        $p = Get-CvJobPath $Context $r.Name
        # -ErrorAction Stop: un job que ya no esta (se borro con el menu abierto) no llegaba al catch
        # y se abria una ventana vacia.
        $txt = try { Get-Content -Raw -LiteralPath $p -ErrorAction Stop } catch { (Get-CvText -Key 'cola.job.noleido' -Values @($_.Exception.Message)) }
        [void](Show-CvTextWindow -Title (Get-CvText -Key 'cola.job.tit' -Values @($r.Name)) -Text "$txt")
    })
    # Ver el archivo: con lo que diga preview.player (por defecto, el reproductor asociado de
    # Windows). NO se espera a que se cierre -si no, la cola se quedaria congelada mientras se ve una
    # pelicula-, asi que la ventana sigue refrescandose con el reproductor abierto al lado.
    $play = {
        param([string]$Path, [string]$Que)
        if ("$Path" -eq '') { return }
        $res = Start-CvVideoPlayer -Context $Context -File $Path
        if (-not $res.Ok) {
            Show-CvGuiInfo -Title (Get-CvText -Key 'cola.play.tit') -Message (Get-CvText -Key 'cola.play.no' -Values @($Que, $Path, $res.Error))
        }
    }
    $miPlayIn.Add_Click({
        $r = & $current
        if ($null -eq $r) { return }
        & $play "$($r.Path)" 'original'
    })
    $miPlayOut.Add_Click({
        $r = & $current
        if ($null -eq $r) { return }
        & $play "$($r.OutPath)" 'convertido'
    })
    $miOut.Add_Click({
        $r = & $current
        if ($null -eq $r) { return }
        $sel = if ($r.Done) { $r.OutPath } else { $r.Path }
        [void](Open-CvGuiPath -Path $sel -Select -Title (Get-CvText -Key 'cola.carpeta.tit'))
    })
    # Los botones del archivo marcado (barra) hacen EXACTAMENTE lo de su opcion del menu.
    # PerformClick no hace nada sobre una opcion APAGADA, y el menu se quedo como estaba la ultima vez
    # que se abrio: se enciende antes. La propia accion vuelve a mirar a que filas aplica.
    $btnKillOne.Add_Click({ $miKill.Enabled = $true; $miKill.PerformClick() })
    $btnDropOne.Add_Click({ $miDrop.Enabled = $true; $miDrop.PerformClick() })
    $miKill.Add_Click({
        # Corta la codificacion de UN archivo (o de los que se hayan marcado): se mata SU worker -y
        # con el su ffmpeg-, no todos. El resto de workers sigue a lo suyo. Lo que queda es lo mismo
        # que con 'Cancelar ahora': la salida a medias y un bloqueo caducado, que se limpian desde
        # aqui mismo ('Eliminar la salida a medias' / 'Liberar el bloqueo').
        $rows = @((Get-CvQueueBulkActions -Rows (& $selected)).Kill)
        if ($rows.Count -eq 0) { return }
        $msg = Get-CvText -Key 'cola.kill.msg' -Values @(
            $rows.Count, ((@($rows | Select-Object -First 12 | ForEach-Object { $_.Name }) -join "`n") + $(if ($rows.Count -gt 12) { "`n..." } else { '' })))
        if (-not (Show-CvGuiConfirm -Title (Get-CvText -Key 'cola.kill.tit') -Message $msg)) { return }
        $n = 0
        $porPid = @{}
        foreach ($w in @(Get-CvWorkerStates -Context $Context)) { $porPid[[int]$w.Pid] = $w }
        foreach ($r in $rows) {
            $w = $porPid[[int]$r.WorkerPid]
            # Mientras se leia la confirmacion, ese worker pudo acabar este archivo y coger OTRO: solo
            # se corta si sigue con el que se marco (si no, se mataba la codificacion de otro).
            if ($null -eq $w -or "$($w.File)" -ne "$($r.Name)") {
                Write-CvLog 'COLA' (Get-CvText -Key 'cw.kill.yano' -Values @($r.Name, $r.WorkerPid))
                continue
            }
            $ok = $(if ($null -ne $w) {
                Stop-CvConvertWorker -ProcessId ([int]$r.WorkerPid) -Started $w.Started -StatePath "$($w.Path)"
            } else {
                Stop-CvConvertWorker -ProcessId ([int]$r.WorkerPid)
            })
            if ($ok) { $n++ }
            Write-CvLog 'COLA' (Get-CvText -Key 'cw.kill.uno' -Values @($r.Name, $r.WorkerPid))
        }
        & $refresh
    })
    $miPurge.Add_Click({
        # Borra el fichero de salida a medias para que el worker vuelva a hacerlo: mientras este ahi,
        # lo salta (da por hecho que ya esta convertido).
        $rows = @((Get-CvQueueBulkActions -Rows (& $selected)).Purge)
        if ($rows.Count -eq 0) { return }
        $msg = Get-CvText -Key 'cola.purge.msg' -Values @(
            $rows.Count, ((@($rows | Select-Object -First 12 | ForEach-Object { $_.Name }) -join "`n") + $(if ($rows.Count -gt 12) { "`n..." } else { '' })))
        if (-not (Show-CvGuiConfirm -Title (Get-CvText -Key 'cola.purge.tit') -Message $msg)) { return }
        $n = Remove-CvQueueOutput -Context $Context -Names @($rows | ForEach-Object { $_.Name })
        Write-CvLog 'COLA' (Get-CvText -Key 'cw.purge' -Values @($n))
        & $refresh
    })
    $miFree.Add_Click({
        $rows = @((Get-CvQueueBulkActions -Rows (& $selected)).Free)
        if ($rows.Count -eq 0) { return }
        foreach ($r in $rows) {
            # Solo si sigue caducado: Exit-Lock ya no suelta un lock que no es de quien llama.
            if (Remove-CvStaleLock -Context $Context -Name $r.Name) {
                Write-CvLog 'COLA' (Get-CvText -Key 'cw.lock' -Values @($r.Name))
            }
        }
        & $refresh
    })
    $miDrop.Add_Click({
        $rows = @((Get-CvQueueBulkActions -Rows (& $selected)).Drop)
        if ($rows.Count -eq 0) { return }
        $msg = if ($rows.Count -eq 1) {
            Get-CvText -Key 'cola.drop.msg1' -Values @($rows[0].Name)
        } else {
            Get-CvText -Key 'cola.drop.msgn' -Values @(
                $rows.Count, ((@($rows | Select-Object -First 12 | ForEach-Object { $_.Name }) -join "`n") + $(if ($rows.Count -gt 12) { "`n..." } else { '' })))
        }
        if (-not (Show-CvGuiConfirm -Title (Get-CvText -Key 'cola.drop.tit') -Message $msg)) { return }
        # El que un worker cogio mientras se confirmaba no se quita (lo esta codificando).
        $quitados = 0
        foreach ($r in $rows) {
            $lk = Join-Path $Context.Proceso ("{0}.lock" -f $r.Name)
            if ((Test-Path -LiteralPath $lk) -and -not (Test-CvLockStale $lk)) { continue }
            Remove-CvJob -Context $Context -Name $r.Name
            $quitados++
        }
        Write-CvLog 'COLA' (Get-CvText -Key 'cw.jobs.fuera' -Values @($quitados))
        & $refresh
    })

    # Un segundo mientras hay trabajo es suficiente para que se note vivo y no cuesta nada (los datos
    # salen de ficheros pequenos, sin ffprobe); parado baja a 3 s. -Busy evita solaparse si un
    # refresco tarda mas de un tick.
    $timer.Add_Tick({
        if ($st.Busy) { return }
        $st.Busy = $true
        # Si el refresco falla, se apunta en el log: tragarselo en silencio deja la ventana a medias
        # (la lista de una vuelta y los totales de otra) sin nada que mirar despues.
        # El temporizador hace el refresco LIGERO; ese decide si hace falta el completo.
        # Sin workers y con sondas pendientes (calidad, bordes), el completo: es el que sondea.
        try {
            if ([bool]$st.Probing -and [int]$st.Live -le 0) { & $refresh } else { & $refreshLive }
        } catch { Write-CvLog 'COLA' (Get-CvText -Key 'cw.refresco2' -Values @($_)) } finally { $st.Busy = $false }
    })

    # La columna de progreso ocupa lo que sobre: al abrir, al redimensionar la ventana y al cambiar
    # el ancho de otra columna a mano.
    $fitCols = {
        if ($lv.Columns.Count -le $iProg) { return }
        $others = 0
        for ($i = 0; $i -lt $lv.Columns.Count; $i++) { if ($i -ne $iProg) { $others += $lv.Columns[$i].Width } }
        $w = Get-CvQueueProgressWidth -ClientWidth $lv.ClientSize.Width -OtherWidths $others
        if ($lv.Columns[$iProg].Width -ne $w) { $lv.Columns[$iProg].Width = $w }
    }
    $lv.Add_Resize($fitCols)
    # ...y al cambiar a mano el ancho de OTRA (el comentario lo prometia y no estaba enganchado):
    # ensanchar una columna echaba la de progreso fuera hasta redimensionar la ventana. El de la
    # propia columna de progreso se ignora, que es el que pone $fitCols.
    $lv.Add_ColumnWidthChanged({
        param($s, $e)
        if ($e.ColumnIndex -ne $iProg) { & $fitCols }
    })

    $form.Add_Shown({
        # Lo ya deducido en otras sesiones (bordes de los archivos convertidos): asi la columna sale
        # rellena de entrada en vez de volver a sondear lo mismo cada vez que se abre la ventana.
        if ([int]$Context.GuiQueueDoneProbe -gt 0) { [void](Import-CvDoneBorderCache -Context $Context) }
        # Y el tamano de los originales ya mirados (columna 'Calidad').
        if ([int]$Context.GuiQueueQualityProbe -gt 0) { [void](Import-CvSourceVideoCache -Context $Context) }
        if ($null -ne $Activation) { $actTimer.Start() }

        # Fantasmas: ficheros de estado de workers que ya no existen. No estorban para nada salvo
        # que se releen en CADA refresco (y ahi si: diez fantasmas eran casi medio segundo por
        # vuelta). Se barren al abrir, que es cuando no molesta.
        try {
            $muertos = @(Get-CvWorkerStates -Context $Context | Where-Object { -not $_.Alive })
            if ($muertos.Count -gt 0) {
                $n = Remove-CvWorkerStates -States $muertos
                if ($n -gt 0) { Write-CvLog 'COLA' (Get-CvText -Key 'cw.limpieza' -Values @($n)) }
            }
        } catch { }

        # Reparto del alto: donde se dejo el divisor la ultima vez y, si no hay nada apuntado, el
        # gui.queueSplitPercent de la config (algo mas de la mitad para la cola). Va aqui y no al
        # crear el control: SplitterDistance necesita que la ventana tenga ya su tamano real.
        try {
            $split.Panel1MinSize = 120
            $split.Panel2MinSize = 140
            $split.SplitterDistance = Resolve-CvGuiSplitDistance -Height $split.Height `
                -Percent ([int]$Context.GuiQueueSplit) `
                -Saved ([int](Get-CvGuiLayoutValue -Layout $lay -Name 'split' -Default 0)) `
                -Min1 $split.Panel1MinSize -Min2 $split.Panel2MinSize -SplitterWidth $split.SplitterWidth
        } catch {}
        # Anchos de columna recordados, por la Key de cada columna (la de progreso no: se estira sola,
        # ver $fitCols). Resolve-CvGuiColumnWidths entiende tambien la lista de antes (por posicion).
        try {
            $cw = Resolve-CvGuiColumnWidths -Columns $cols -Saved (Get-CvGuiLayoutValue -Layout $lay -Name 'cols' -Default $null) -Skip @('prog')
            for ($i = 0; $i -lt @($cw).Count -and $i -lt $lv.Columns.Count; $i++) {
                if ($null -ne $cw[$i]) { $lv.Columns[$i].Width = [int]$cw[$i] }
            }
        } catch {}
        # El PRIMER refresco sin sondas (ffprobe de calidad y bordes): la lista sale ya y lo que
        # falte lo rellena el temporizador con la ventana a la vista (Probing). Sondeando aqui, el
        # primer pintado esperaba ~1 s mas (medido) con la ventana en blanco.
        $st.Opening = $true
        try { & $refresh } finally { $st.Opening = $false }
        & $fitCols
        Stop-CvSplashWindow -Splash $Splash
        $st.ShownDone = $true
        $timer.Start()
        # Y AHORA al frente, con la lista ya pintada. Lanzada desde un acceso directo MINIMIZADO,
        # esta ventana se abria DETRAS de lo que estuvieras usando (ver Set-CvGuiForeground).
        if ([bool]$Context.GuiBringToFront) { [void](Set-CvGuiForeground -Form $form) }
    })
    $form.Add_FormClosing({
        param($sender, $e)
        # Cerrar la ventana NO para nada: los workers son procesos aparte (Start-Process) y siguen
        # codificando, ocultos, aunque aqui ya no haya nada. Con gui.confirmCloseWithWorkers se
        # pregunta que hacer; es el equivalente de behavior.lockCloseButton en consola. Cualquier
        # fallo aqui NO puede impedir cerrar: se traga y se cierra.
        try {
            if ([bool]$Context.GuiConfirmClose) {
                $liveW = @(Get-CvWorkerStates -Context $Context | Where-Object { $_.Alive })
                if ($liveW.Count -gt 0) {
                    $pick = Show-CvGuiChoice -Title (Get-CvText -Key 'cola.cerrar.tit') -Name 'cvCloseAsk' `
                        -Message (Get-CvQueueCloseMessage -Workers $liveW.Count) `
                        -Options (Get-CvQueueCloseActions)
                    switch ($pick) {
                        'background' {
                            Write-CvLog 'COLA' (Get-CvText -Key 'cw.cerrar.bg' -Values @($liveW.Count))
                        }
                        'stop' {
                            [void](Set-CvWorkerStop -Context $Context)
                            Write-CvLog 'COLA' (Get-CvText -Key 'cw.cerrar.stop' -Values @($liveW.Count))
                        }
                        'kill' {
                            foreach ($w in $liveW) { [void](Stop-CvConvertWorker -ProcessId ([int]$w.Pid) -Started $w.Started -StatePath "$($w.Path)") }
                            Write-CvLog 'COLA' (Get-CvText -Key 'cw.cerrar.kill' -Values @($liveW.Count))
                        }
                        default {
                            # 'cancel' o cerrar el aviso con la X: no se cierra (lo seguro).
                            $e.Cancel = $true
                        }
                    }
                }
            }
        } catch { }
        if ($e.Cancel) { return }
        $timer.Stop()
        # Se apunta como queda para abrirla igual la proxima vez (config gui.rememberLayout). Si esta
        # maximizada o minimizada, el tamano bueno es el de RestoreBounds, no el de la ventana.
        if ([bool]$Context.GuiRemember) {
            try {
                $max = ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized)
                $rb  = if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $form.Bounds } else { $form.RestoreBounds }
                # Por la Key de cada columna, no por su posicion (ConvertTo-CvGuiColumnWidths).
                $anchos = @()
                foreach ($c in $lv.Columns) { $anchos += [int]$c.Width }
                $cw  = ConvertTo-CvGuiColumnWidths -Columns $cols -Widths $anchos
                [void](Save-CvGuiLayout -Context $Context -Key 'cola' -Layout ([ordered]@{
                    width     = [int]$rb.Width
                    height    = [int]$rb.Height
                    maximized = $max
                    split     = [int]$split.SplitterDistance
                    cols      = $cw
                }))
            } catch { }
        }
        # Y lo deducido de los bordes, para no volver a sondear lo mismo la proxima vez. Al guardarlo
        # se tiran las entradas de archivos que ya no estan (borrados, renombrados o movidos).
        if ([int]$Context.GuiQueueDoneProbe -gt 0) { [void](Save-CvDoneBorderCache -Context $Context) }
        if ([int]$Context.GuiQueueQualityProbe -gt 0) { [void](Save-CvSourceVideoCache -Context $Context) }
        $animTimer.Stop()
        $actTimer.Stop()
        # El boton de la barra de tareas sin barra: si no, Windows la deja un instante tras cerrar. Solo
        # si se llego a poner algo: si no, compilar el C# de ITaskbarList3 (~250 ms) solo para dejarla
        # como estaba era hacer esperar el cierre para nada.
        if ("$($st.TbSig)" -ne '' -and "$($st.TbSig)" -notlike 'none|*') { [void](Set-CvGuiTaskbarProgress -Form $form -State 'none') }
    })

    # ---- Una sola cola: otro arranque pide que salga esta (gui.singleInstance) ----
    # El otro Convert-gui levanta el evento y se cierra; aqui se mira cada gui.singleInstancePollMs.
    # Escondida junto al reloj, sale igual que con doble clic en su icono (lo que guarda su Tag); a
    # la vista o minimizada, al frente (Set-CvGuiForeground la restaura si hace falta).
    $actTimer = New-Object System.Windows.Forms.Timer
    $actTimer.Interval = [int]$Context.GuiSingleInstancePollMs
    $actTimer.Add_Tick({
        try {
            if ($null -eq $Activation -or -not $Activation.WaitOne(0)) { return }
            Write-CvLog 'COLA' (Get-CvText -Key 'cg.abierta')
            if (-not $form.Visible -and $null -ne $tray -and $tray.Tag -is [scriptblock]) { & $tray.Tag }
            else { [void](Set-CvGuiForeground -Form $form) }
        } catch { }
    })

    # ---- Atajos de teclado (el catalogo manda: Get-CvQueueShortcuts) ----
    # KeyPreview: la ventana ve la tecla ANTES que el control que tenga el foco, asi que F5 vale
    # estes donde estes. Lo que un campo de texto necesita para si (Ctrl+A, Intro) esta marcado en
    # el catalogo como 'solo en la lista' y ahi no se le roba.
    $form.KeyPreview = $true
    $form.Add_KeyDown({
        param($sender, $e)
        try {
            # Con el foco EN LA LISTA: se pregunta al control, no al formulario. Form.ActiveControl
            # devuelve el contenedor de arriba (aqui el divisor), no el control que de verdad tiene
            # el foco, asi que comparando con el la lista nunca era "la lista" (medido).
            $enLista = [bool]$lv.Focused
            $at = Find-CvQueueShortcut -Key "$($e.KeyCode)" -Ctrl $e.Control -InList $enLista
            if ($null -eq $at) { return }
            if ("$($at.Action)" -ne '') {
                switch ("$($at.Action)") {
                    'marcar-todas' {
                        $st.SelBulk = $true
                        $lv.BeginUpdate()
                        try { foreach ($it in @($lv.Items)) { $it.Selected = $true } } finally { $lv.EndUpdate(); $st.SelBulk = $false }
                        & $updateSummary $false
                        & $updateButtons
                    }
                    'tab' {
                        $pagina = switch ("$($at.Tab)") {
                            'resumen'  { $tabSum }
                            'log'      { $tabLog }
                            'opciones' { $tabOpt }
                            default    { $null }
                        }
                        if ($null -eq $pagina) { return }
                        [void](Select-CvGuiTab -Tabs $tabs -Page $pagina)
                    }
                    default { return }
                }
                $e.Handled = $true
                $e.SuppressKeyPress = $true
                return
            }
            $ctl = @($form.Controls.Find("$($at.Button)", $true))
            if ($ctl.Count -ne 1) { return }
            # El atajo hace lo MISMO que el boton, incluido no hacer nada si esta apagado.
            if (-not $ctl[0].Enabled) { return }
            $e.Handled = $true
            $e.SuppressKeyPress = $true
            if ([bool]$at.Ask) {
                if (-not (Show-CvGuiConfirm -Title "$($ctl[0].Text)" -Message (Get-CvText -Key 'cola.atajo.seguro' -Values @("$($ctl[0].Text)")))) { return }
            }
            $ctl[0].PerformClick()
        } catch { }
    })
    # Y que se sepan: cada boton con atajo lo dice en su ayuda emergente.
    foreach ($at in (Get-CvQueueShortcuts)) {
        if ("$($at.Button)" -eq '') { continue }
        $ctl = @($form.Controls.Find("$($at.Button)", $true))
        if ($ctl.Count -ne 1) { continue }
        $tipAhora = "$($tipBar.GetToolTip($ctl[0]))"
        if ($tipAhora -notmatch [regex]::Escape("$($at.Label)")) {
            $tipBar.SetToolTip($ctl[0], (Get-CvText -Key 'cola.atajo.tip' -Values @($tipAhora, "$($at.Label)")))
        }
    }
    # ...y a la VISTA en los botones con texto (fase A1 del rediseno): su tecla en una cajita a la
    # derecha. La primera del catalogo para cada boton (Editar: F2, no Intro). Los de solo icono no la
    # llevan: ahi no cabe, y la tienen en la ayuda emergente.
    $conTecla = @{}
    foreach ($at in (Get-CvQueueShortcuts)) {
        $bn = "$($at.Button)"
        if ($bn -eq '' -or $conTecla.ContainsKey($bn)) { continue }
        $ctl = @($form.Controls.Find($bn, $true))
        if ($ctl.Count -ne 1 -or "$($ctl[0].Text)" -eq '') { continue }
        [void](Add-CvGuiButtonKey -Button $ctl[0] -Key "$($at.Label)")
        $conTecla[$bn] = $true
    }

    # Tema de la SESION (lo fija el lanzador con lo que diga la config, y lo cambia el boton
    # "Tema" de la cola): asi una ventana que se abre DESPUES de cambiarlo sale ya con el nuevo.
    [void](Set-CvGuiTheme -Form $form)
    # Application.Run y NO ShowDialog: esta es la ventana PRINCIPAL y tiene que poder ESCONDERSE
    # (en el area de notificacion) sin cerrarse. Sobre un dialogo modal, tanto Hide() como tocar
    # ShowInTaskbar TERMINAN su bucle -medido con la cola de verdad: minimizarla cerraba el
    # programa-. Con Run, el bucle vive hasta que la ventana se CIERRA, que es lo que queremos.
    # Si ya hubiera un bucle en marcha (ventana abierta desde otra), Run no vale y se usa el modal.
    if ([System.Windows.Forms.Application]::MessageLoop) { [void]$form.ShowDialog() }
    else { [System.Windows.Forms.Application]::Run($form) }
    $timer.Dispose()
    $animTimer.Dispose()
    $actTimer.Dispose()
    [void](Clear-CvGuiTrayFrameIcons)
    $form.Dispose()
    return $true
}

Export-ModuleMember -Function *
