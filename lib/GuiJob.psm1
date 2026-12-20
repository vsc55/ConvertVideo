<#
    GuiJob.psm1 - La logica de las ventanas del JOB que se puede probar SIN ventana.

    Como se ensenan las pistas de audio y de subtitulos en las listas (Get-CvJobAudioRows,
    Get-CvJobSubRows) y como se arma el borrador que se acabara escribiendo con los valores que haya
    en pantalla (ConvertTo-CvJobDraftFromRows).

    Lo que se elige y lo que se elegiria solo sale de lib\JobCore.psm1 (datos, sin interfaz), que se
    apoya en las MISMAS funciones que decide la consola. Ninguna ventana reimplementa una decision.
    Las ventanas: form\GuiJobWindow.psm1 (editor de un job), form\GuiJobBulkWindow.psm1 (editar
    varios a la vez) y form\GuiPrepareWindow.psm1 (preparar los pendientes).
#>

function Get-CvJobListHeights {
    <#
        PURO. Alto de los bloques AUDIO y SUBTITULOS del editor del job ajustado a sus PISTAS (fase A6):
        cada lista ensena tantas filas como pistas, entre -MinRows y -MaxRows (con mas, barra de
        scroll). -RowHeight / -HeaderHeight son los de la lista de verdad (los mide la ventana); -Chrome
        es lo que el bloque anade alrededor (marco, barra de botones, margenes). Devuelve tambien
        -Delta: cuanto cambia el alto de la ventana respecto a -Current (lo que median antes).
    #>
    param(
        [int]$AudioCount = 0,
        [int]$SubCount   = 0,
        [int]$RowHeight  = 18,
        [int]$HeaderHeight = 24,
        [int]$Chrome     = 70,
        [int]$MinRows    = 3,
        [int]$MaxRows    = 8,
        [int]$Current    = 0
    )
    $min = [Math]::Max(1, $MinRows)
    $max = [Math]::Max($min, $MaxRows)
    $alto = {
        param([int]$n)
        $filas = [Math]::Min($max, [Math]::Max($min, $n))
        return ($HeaderHeight + ($filas * $RowHeight) + 4 + $Chrome)
    }
    $a = & $alto $AudioCount
    $s = & $alto $SubCount
    return [pscustomobject]@{
        Audio = [int]$a
        Subs  = [int]$s
        Delta = $(if ($Current -gt 0) { [int](($a + $s) - $Current) } else { 0 })
    }
}

function Get-CvJobScanSummary {
    <#
        PURO. El escaneo de bordes PLEGADO (fase A6): una linea con los tres valores -no se esconde
        ningun dato- y la invitacion a cambiarlos. Los valores vienen tal cual de sus campos.
    #>
    param([string]$Start = '', [string]$Duration = '', [string]$Samples = '')
    return (Get-CvText -Key 'job.escaneo.plegado' -Values @("$Start".Trim(), "$Duration".Trim(), "$Samples".Trim()))
}

function Get-CvJobVideoRows {
    <#
        Las filas del bloque VIDEO del editor de un job, como DATOS: la ventana solo las dibuja (con
        Add-CvGuiFormRows). La columna 0 es la etiqueta y las celdas se colocan de la 1 en adelante.

        Anadir un ajuste de video a la ventana es anadir una fila aqui.
    #>
    $rows = @(
        @{
            Label = (Get-CvText -Key 'job.fila.pista')
            Cells = @(
                @{ Kind = 'combo'; Name = 'cvJobVideo';     Fill = $true }
                @{ Kind = 'check'; Name = 'cvJobVideoCopy'; Text = (Get-CvText -Key 'job.copiar');    Gap = 6; Top = 6 }
                @{ Kind = 'check'; Name = 'cvJobAnim';      Text = (Get-CvText -Key 'job.animacion'); Gap = 6; Top = 6 }
            )
        }
        @{
            Label = (Get-CvText -Key 'job.fila.recorte')
            Cells = @(
                @{ Kind = 'text';   Name = 'cvJobCrop';        Fill = $true }
                @{ Kind = 'button'; Name = 'cvJobCropDetect';  Text = (Get-CvText -Key 'job.detectar');   Fill = $true }
                @{ Kind = 'button'; Name = 'cvJobCropPreview'; Text = (Get-CvText -Key 'job.verrecorte'); Fill = $true }
                # Ver el ORIGINAL (sin el recorte) es la otra mitad de la comprobacion: lo que la
                # consola hacia reproduciendo el archivo tal cual antes de aceptar unos bordes.
                @{ Kind = 'button'; Name = 'cvJobVideoOrig';   Text = (Get-CvText -Key 'job.veroriginal'); Fill = $true }
            )
        }
        @{
            # Los parametros del escaneo de bordes. Vienen de la configuracion (encode.video.border.*)
            # y aqui se pueden cambiar PARA ESTE ARCHIVO sin tocarla: un video con logos o con un
            # tramo oscuro al principio pide empezar mas tarde, o mirar mas puntos. Es lo que la
            # consola preguntaba y la ventana se habia dejado por el camino.
            Label = (Get-CvText -Key 'job.fila.escaneo')
            Cells = @(
                @{
                    Kind  = 'flow'
                    Name  = 'cvJobScan'
                    Span  = 4
                    Items = @(
                        @{ Kind = 'label'; Text = (Get-CvText -Key 'job.escaneo.inicio');   Gap = 0  }
                        @{ Kind = 'text';  Name = 'cvJobScanStart';   Width = 55 }
                        @{ Kind = 'label'; Text = (Get-CvText -Key 'job.escaneo.duracion'); Gap = 12 }
                        @{ Kind = 'text';  Name = 'cvJobScanDur';     Width = 55 }
                        @{ Kind = 'label'; Text = (Get-CvText -Key 'job.escaneo.muestras'); Gap = 12 }
                        @{ Kind = 'text';  Name = 'cvJobScanSamples'; Width = 45 }
                    )
                }
            )
        }
        @{
            Label = (Get-CvText -Key 'job.fila.escalado')
            Cells = @(
                @{ Kind = 'text';  Name = 'cvJobResize';    Fill = $true }
                @{ Kind = 'label'; Name = 'cvJobVideoInfo'; Text = ''; Span = 3 }
            )
        }
        @{
            # Recodificar no siempre compensa: si la pista recodificada sale MAS GRANDE que la
            # original y la imagen no se toca, se puede dejar la original. Viene marcado segun
            # encode.video, y aqui se decide para ESTE archivo (se congela en su job).
            Label = ''
            Cells = @(
                @{ Kind = 'check'; Name = 'cvJobKeepOriginal'; Text = (Get-CvText -Key 'job.keeporiginal'); Gap = 6; Top = 6; Span = 4 }
            )
        }
    )
    return ,$rows
}

function Get-CvJobAudioColumns {
    <# Columnas de la lista de PISTAS DE AUDIO del editor de un job. #>
    $cols = @(
        @{ Key = 'track'; Text = (Get-CvText -Key 'job.col.pista');   Width = 330 }
        @{ Key = 'lang';  Text = (Get-CvText -Key 'job.col.idioma');  Width = 70  }
        @{ Key = 'ch';    Text = (Get-CvText -Key 'job.col.canales'); Width = 70  }
        @{ Key = 'codec'; Text = (Get-CvText -Key 'job.col.codec');   Width = 90  }
        @{ Key = 'def';   Text = (Get-CvText -Key 'job.col.predet');  Width = 70  }
        # Lo que la pista empieza despues del video (medido, de CADA pista). Al lado de 'Sync' para que se
        # vea que son dos cosas: este ya lo conserva la salida; 'Sync' es el retardo que se SUMA.
        @{ Key = 'start'; Text = (Get-CvText -Key 'job.col.empieza'); Width = 90  }
        @{ Key = 'sync';  Text = (Get-CvText -Key 'job.col.sync');    Width = 80  }
    )
    return ,$cols
}

function Get-CvJobSubColumns {
    <# Columnas de la lista de SUBTITULOS del editor de un job. #>
    $cols = @(
        @{ Key = 'track';  Text = (Get-CvText -Key 'job.col.pista');   Width = 380 }
        @{ Key = 'lang';   Text = (Get-CvText -Key 'job.col.idioma');  Width = 70  }
        @{ Key = 'cues';   Text = (Get-CvText -Key 'job.col.cues');    Width = 70  }
        @{ Key = 'forced'; Text = (Get-CvText -Key 'job.col.forzado'); Width = 80  }
        @{ Key = 'def';    Text = (Get-CvText -Key 'job.col.predet');  Width = 80  }
    )
    return ,$cols
}

function Get-CvJobAudioBarItems {
    <# La barra de debajo de la lista de audio: lo que se le puede hacer a la pista marcada. #>
    $items = @(
        @{ Kind = 'label';  Text = (Get-CvText -Key 'comun.idioma') }
        @{ Kind = 'text';   Name = 'cvJobAudioLang';    Width = 60 }
        @{ Kind = 'label';  Text = (Get-CvText -Key 'job.sync') }
        @{ Kind = 'text';   Name = 'cvJobAudioSync';    Width = 70 }
        @{ Kind = 'button'; Name = 'cvJobAudioDefault'; Text = (Get-CvText -Key 'job.marcardef'); Width = 210; Gap = 12 }
        # Dos botones y no uno porque son dos cosas distintas: la pista TAL CUAL (con su desfase, si
        # lo tiene) y la pista COMO VA A QUEDAR, con el mismo filtro de retardo que aplica el worker.
        # Es la comparacion que la consola ofrecia al detectar un desfase (Show-CvSyncPreview).
        @{ Kind = 'button'; Name = 'cvJobAudioPlay';     Text = (Get-CvText -Key 'job.escuchar');      Width = 130; Gap = 8 }
        @{ Kind = 'button'; Name = 'cvJobAudioPlaySync'; Text = (Get-CvText -Key 'job.escuchar.sync'); Width = 150; Gap = 6 }
        # Vuelve a MEDIR la sincronia de las pistas MARCADAS (no de la seleccionada): al cambiar de
        # pista, la nueva no se habia medido nunca -solo la que eligio el borrador-.
        @{ Kind = 'button'; Name = 'cvJobAudioSyncDetect'; Text = (Get-CvText -Key 'job.sync.detectar'); Width = 150; Gap = 12 }
    )
    return ,$items
}

function Get-CvJobSubBarItems {
    <#
        La barra de debajo de la lista de subtitulos.

        'Reproducir con este' esta porque los subtitulos de IMAGEN (PGS, VobSub) no tienen texto que
        ensenar -son mapas de bits-, pero SI se pueden ver reproduciendo el video con ellos encima
        (ffplay -sst), que es como se distingue un 'normal' de un SDH o de unos forzados. Vale para
        cualquier pista, de texto o de imagen.
    #>
    $items = @(
        @{ Kind = 'check';  Name = 'cvJobSubForced';  Text = (Get-CvText -Key 'job.forzado') }
        @{ Kind = 'check';  Name = 'cvJobSubDefault'; Text = (Get-CvText -Key 'job.predeterminado'); Gap = 12 }
        @{ Kind = 'label';  Text = (Get-CvText -Key 'comun.idioma') }
        @{ Kind = 'text';   Name = 'cvJobSubLang';    Width = 60 }
        @{ Kind = 'button'; Name = 'cvJobSubView';    Text = (Get-CvText -Key 'job.vertexto');       Width = 110; Gap = 12 }
        @{ Kind = 'button'; Name = 'cvJobSubPlay';    Text = (Get-CvText -Key 'job.reproducircon'); Width = 150; Gap = 8  }
    )
    return ,$items
}

function Get-CvJobShortcuts {
    <#
        Los ATAJOS de teclado del editor del job, como DATOS (mismo esquema que Get-CvQueueShortcuts,
        y se resuelven con la misma Find-CvQueueShortcut -Items): la ventana solo los engancha y pulsa
        el BOTON, asi que un atajo no puede hacer lo que el boton no deja (apagado = no pasa nada).

          Ctrl+S      Guardar job
          Ctrl+Intro  Guardar y siguiente (el boton solo existe abierto desde la cola)
          Esc         Cancelar

        Intro SOLO no: ya confirma los campos de idioma y Sync y la edicion en la celda.
        Yield: la tecla se CEDE si es de otro. Esc mientras se edita una celda deshace esa celda, y con
        un desplegable abierto lo cierra: en esos casos el editor sigue abierto. (Con la CancelButton
        de WinForms un Esc dentro de una celda cerraba el editor y se perdia lo hecho.)
    #>
    $items = @(
        @{ Key = 'S';      Ctrl = $true; Label = 'Ctrl+S';     Button = 'cvJobSave' }
        @{ Key = 'Return'; Ctrl = $true; Label = 'Ctrl+Intro'; Button = 'cvJobSaveNext' }
        @{ Key = 'Escape';               Label = 'Esc';        Button = 'cvJobCancel'; Yield = $true }
    )
    return ,$items
}

function Get-CvJobAudioRows {
    <#
        PURO. Filas de la tabla de audio: cruza las pistas del archivo (Get-CvJobAudioOptions) con lo
        elegido en el borrador, para saber cuales van marcadas, con que idioma, sincronia y cual es la
        predeterminada. Separado de la ventana para poder probarlo sin abrirla.
        -Starts: tabla indice -> segundos que la pista empieza despues del video
        (Get-CvAudioStartOffsets), de TODAS las pistas, marcadas o no; Start = $null si no se midio.
    #>
    param($Options, $Tracks, $Starts = $null)
    $byIdx = @{}
    foreach ($t in @($Tracks)) { $byIdx[[int]$t.Index] = $t }
    $out = @()
    foreach ($o in @($Options)) {
        $t = $byIdx[[int]$o.Index]
        $out += [pscustomobject]@{
            Index    = [int]$o.Index
            Pos      = [int]$o.Pos
            Text     = "$($o.Text)"
            Channels = [int]$o.Channels
            Is51     = [bool]$o.Is51
            Codec    = "$($o.Codec)"
            Keep     = ($null -ne $t)
            Lang     = $(if ($t) { "$($t.Lang)" } else { "$($o.Lang)" })
            Sync     = $(if ($t) { [double]$t.Sync } else { 0.0 })
            Start    = $(if ($null -ne $Starts -and $Starts.ContainsKey([int]$o.Index)) { [double]$Starts[[int]$o.Index] } else { $null })
            Default  = [bool]($t -and $t.Default)
        }
    }
    return @($out)
}

function Get-CvJobSubRows {
    <#
        PURO. Filas de la tabla de subtitulos: pistas del archivo cruzadas con las elegidas en el
        borrador (marcadas, y con que papel: forzado / predeterminado).
    #>
    param($Options, $Selected)
    $byIdx = @{}
    foreach ($s in @($Selected)) { $byIdx[[int]$s.Index] = $s }
    $out = @()
    foreach ($o in @($Options)) {
        $s = $byIdx[[int]$o.Index]
        $out += [pscustomobject]@{
            Index   = [int]$o.Index
            Pos     = [int]$o.Pos
            Text    = "$($o.Text)"
            Lang    = $(if ($s) { "$($s.Lang)" } else { "$($o.Lang)" })
            Codec   = "$($o.Codec)"
            Cues    = [int]$o.Cues
            Usable  = [bool]$o.Usable
            IsText  = [bool]$o.IsText
            Empty   = [bool]$o.Empty
            Action  = "$($o.Action)"
            Keep    = ($null -ne $s)
            Forced  = [bool]($s -and $s.Forced)
            Default = [bool]($s -and $s.Default)
            Stream  = $o.Stream
        }
    }
    return @($out)
}

function ConvertTo-CvJobDraftFromRows {
    <#
        PURO. Rehace el borrador con lo que hay en las tablas: las pistas de audio MARCADAS (la
        predeterminada primero, como la congela la consola) y los subtitulos marcados (forzados
        primero). Es lo que se guarda.
    #>
    param($Draft, $AudioRows, $SubRows)
    $keep = @(@($AudioRows) | Where-Object { $_.Keep })
    $tracks = @()
    foreach ($r in @($keep | Where-Object { $_.Default })) {
        $tracks += [pscustomobject]@{
            Index   = [int]$r.Index
            Is51    = [bool]$r.Is51
            Sync    = [double]$r.Sync
            Lang    = "$($r.Lang)"
            Default = $true
        }
    }
    foreach ($r in @($keep | Where-Object { -not $_.Default })) {
        $tracks += [pscustomobject]@{
            Index   = [int]$r.Index
            Is51    = [bool]$r.Is51
            Sync    = [double]$r.Sync
            Lang    = "$($r.Lang)"
            Default = $false
        }
    }
    $subs = @()
    # -Cues: la tabla ya sabe cuantas lineas tiene cada subtitulo, asi que se guarda en el job y el
    # resumen de la cola no tiene que volver a contarlas (que es lo lento).
    foreach ($r in @(@($SubRows) | Where-Object { $_.Keep -and $_.Forced })) {
        $subs += (ConvertTo-SubSel $r.Stream -Forced $true -Default ([bool]$r.Default) -Action "$($r.Action)" -Lang "$($r.Lang)" -Cues ([int]$r.Cues))
    }
    foreach ($r in @(@($SubRows) | Where-Object { $_.Keep -and -not $_.Forced })) {
        $subs += (ConvertTo-SubSel $r.Stream -Forced $false -Default ([bool]$r.Default) -Action "$($r.Action)" -Lang "$($r.Lang)" -Cues ([int]$r.Cues))
    }
    # Lineas de TODAS las pistas (la tabla ya las tiene), para que el resumen ensene tambien las de
    # las descartadas sin volver a leer el fichero.
    $cueMap = @{}
    foreach ($r in @($SubRows)) { if ([int]$r.Cues -ge 0) { $cueMap["$($r.Index)"] = [int]$r.Cues } }

    [pscustomobject]@{
        Name       = "$($Draft.Name)"
        File       = "$($Draft.File)"
        Prof       = $Draft.Prof
        SubCues    = $cueMap
        VideoSkip  = [bool]$Draft.VideoSkip
        VideoIndex = [int]$Draft.VideoIndex
        Crop       = "$($Draft.Crop)"
        Resize     = "$($Draft.Resize)"
        Anim       = [bool]$Draft.Anim
        # Lo que no se toca en las tablas pero SI viaja en el borrador: si no se copia aqui, se
        # pierde al guardar (el HDR ya decidido y la opcion de quedarse con el video original).
        Hdr          = $(if ($Draft.PSObject.Properties['Hdr']) { [bool]$Draft.Hdr } else { $false })
        KeepOriginal = $(if ($Draft.PSObject.Properties['KeepOriginal']) { [bool]$Draft.KeepOriginal } else { $false })
        AudioSkip  = [bool]$Draft.AudioSkip
        Audio      = @($tracks)
        Subtitles  = @($subs)
    }
}

function ConvertTo-CvJobLangCode {
    <#
        El idioma tal y como se teclea en la ventana -> como se guarda en el job: en minusculas y
        sin espacios, ni alrededor ni dentro ('  ES ' -> 'es'). Es lo mismo que escribe la consola,
        y lo que comparan los filtros de idioma: un ' es' con un espacio delante no casaria con
        ninguno y la pista se quedaria fuera sin que nadie dijera por que.

        Vacio se queda vacio: una pista puede no declarar idioma.
    #>
    param([string]$Text = '')
    return (("$Text" -replace '\s', '').ToLowerInvariant())
}

function Get-CvJobScanNumber {
    <#
        UN campo del escaneo de bordes: entero >= $Min, y si no lo es, el valor de la configuracion.
        Devuelve @{ Value; Ok }; Ok = $false cuando ha habido que corregirlo (para poder devolverle
        al usuario el numero que se va a usar de verdad en vez de escanear con otra cosa a su
        espalda).
    #>
    param([string]$Text = '', [int]$Default = 0, [int]$Min = 0)
    $t = "$Text".Trim()
    $n = 0
    if ($t -eq '' -or -not [int]::TryParse($t, [ref]$n)) {
        return [pscustomobject]@{
            Value = [int]$Default
            Ok    = $false
        }
    }
    if ($n -lt $Min) {
        return [pscustomobject]@{
            Value = [int]$Min
            Ok    = $false
        }
    }
    return [pscustomobject]@{
        Value = [int]$n
        Ok    = $true
    }
}

function Get-CvJobScanValues {
    <#
        Los tres parametros con los que escanear bordes EN ESTE ARCHIVO, a partir de lo que haya en
        los campos de la ventana y con los de la configuracion (encode.video.border.*) de red: un
        campo vacio o con algo que no es un numero vuelve a su valor de config, que es mejor que
        dejar el escaneo sin arrancar o mirar 0 puntos.

        Los minimos no son una preferencia: el inicio no puede ser negativo, las muestras no bajan de
        1 (0 muestras no mira nada) y la duracion de cada una tiene el suelo del propio escaneo
        (Get-CvCropSampleWindow), asi que el campo ensena los segundos que se van a escanear de
        verdad y no los que se hayan tecleado. Fixed dice cuales se han corregido, para avisarlo.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [string]$Start = '',
        [string]$Duration = '',
        [string]$Samples = '',
        # Duracion del video: el inicio de red es el de su TIPO (episodio o pelicula).
        [double]$VideoDuration = 0
    )
    $ini = [int](Resolve-CvBorderZone -Context $Context -VideoDuration $VideoDuration).Head
    $s = Get-CvJobScanNumber -Text $Start    -Default $ini   -Min 0
    $d = Get-CvJobScanNumber -Text $Duration -Default ([int]$Context.BorderDur)     -Min (Get-CvCropSampleWindow -Duration 0)
    $m = Get-CvJobScanNumber -Text $Samples  -Default ([int]$Context.BorderSamples) -Min 1
    $fixed = @()
    if (-not $s.Ok) { $fixed += 'start' }
    if (-not $d.Ok) { $fixed += 'duration' }
    if (-not $m.Ok) { $fixed += 'samples' }
    return [pscustomobject]@{
        Start    = [int]$s.Value
        Duration = [int]$d.Value
        Samples  = [int]$m.Value
        Fixed    = @($fixed)
    }
}

# Las ventanas de PERFILES tienen fichero propio porque las usan TAMBIEN las de setup, que no cargan
# el pipeline de jobs: elegir el del lote en form\GuiJobProfileDialog.psm1, ajustar uno en
# form\GuiProfileEditorWindow.psm1 y gestionar los propios en form\GuiProfilesWindow.psm1.

Export-ModuleMember -Function *
